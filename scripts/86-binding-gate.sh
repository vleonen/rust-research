#!/usr/bin/env bash
# 86-binding-gate.sh — PGO binding verdict for the unified build generation.
#
# usage: 86-binding-gate.sh <app> <variant>        (variant: pgo | lto-pgo)
#
# Anchor = the same session's no-profile artifact (baseline for pgo, lto for
# lto-pgo); candidate = the cell's artifact. GATE_BIN / GATE_PARENT override
# the paths (fallback runbook against archived trees).
#
# Leg R (instruction counts, interleaved 10 reps + 1 warmup per arm):
#   median candidate/anchor ratio <= 1-m on the best scenario AND no scenario
#   above 1.00. m = 0.07 for tokei/typst/ruff; m = 0.03 for ripgrep, where
#   rg-regex is the R leg and rg-literal is report-only.
# Leg S (.cold symbols, nm): present in candidate AND absent in anchor.
#
# Verdict:
#   PASS  (both legs)             -> binding.pass stamped with the artifact
#                                    sha256; exit 0.
#   FAIL  (S absent AND R inert)  -> artifact moved to
#                                    artifacts/_quarantine/<app>/<variant>/;
#                                    loud exit 1.
#   INCONCLUSIVE (disagreeing legs, or perf leg unavailable)
#                                 -> nothing stamped; exit 4 (the machine
#                                    line stops that variant's line and
#                                    reports; for lto-pgo the batch
#                                    pre-authorizes the primer fallback —
#                                    implemented by the machine line, NOT
#                                    here).
#
# KNOWN LIMITATION (measured, see U4 report): rustc never enables LLVM
# hot-cold splitting (hidden cl::opt, default off), so `.cold` symbols come
# only from BOLT's --split-functions=3. All archived pre-unified pgo/lto-pgo
# cells have 0 .cold symbols. Under the default LEG_S_MODE=gate this makes
# leg S structurally "absent" for PGO cells, so a passing R leg yields
# INCONCLUSIVE, not PASS. LEG_S_MODE=report demotes S to report-only
# (coordinator ruling required before use in production lines).
#
# Exit codes: 0 PASS; 1 FAIL (quarantined); 2 usage; 3 missing inputs;
#             4 INCONCLUSIVE.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/env.sh"
. "$SCRIPT_DIR/scenarios.sh"
. "$SCRIPT_DIR/gate-lib.sh"

APP="${1:?usage: 86-binding-gate.sh <app> <variant>}"
VARIANT="${2:?usage: 86-binding-gate.sh <app> <variant>}"
case "$VARIANT" in
  pgo|lto-pgo) ;;
  *) echo "usage: 86-binding-gate.sh <app> <variant>; variant must be pgo|lto-pgo" >&2; exit 2 ;;
esac

BIN=$(app_bin "$APP")
ANCHOR_V=$(gate_anchor_variant "$VARIANT")

# overrides must survive the gate's cd into scenario cwds -> absolutize
case "${GATE_BIN:-}" in "") ;; *) GATE_BIN=$(readlink -f -- "$GATE_BIN") ;; esac
case "${GATE_PARENT:-}" in "") ;; *) GATE_PARENT=$(readlink -f -- "$GATE_PARENT") ;; esac

CAND="${GATE_BIN:-$ARTIFACTS/$APP/$VARIANT/$BIN}"
ANCHOR="${GATE_PARENT:-$ARTIFACTS/$APP/$ANCHOR_V/$BIN}"

[ -f "$CAND" ]    || { echo "86 [$APP/$VARIANT] candidate artifact missing: $CAND" >&2; exit 3; }
[ -f "$ANCHOR" ]  || { echo "86 [$APP/$VARIANT] anchor artifact missing: $ANCHOR (cell $ANCHOR_V)" >&2; exit 3; }

# m per app (adjudicated thresholds)
case "$APP" in
  ripgrep) M=0.03; DECISION_SCEN="rg-regex" ;;
  tokei|typst|ruff) M=0.07; DECISION_SCEN="" ;;
  *) echo "86: unknown app $APP" >&2; exit 2 ;;
esac
LEG_S_MODE="${LEG_S_MODE:-gate}"
case "$LEG_S_MODE" in
  gate|report) ;;
  *) echo "86 [$APP/$VARIANT] invalid LEG_S_MODE='$LEG_S_MODE' (must be gate|report)" >&2; exit 2 ;;
esac

EVDIR=$(gate_evidence_dir "$RESULTS/raw-perf/unified-gates/$APP-$VARIANT-binding")
: > "$EVDIR/summary.txt"
echo "# binding gate $APP/$VARIANT vs anchor $ANCHOR_V (GATE_VERSION=$GATE_VERSION m=$M leg_s_mode=$LEG_S_MODE perf_mode=${PERF_MODE:-native})" >> "$EVDIR/summary.txt"
GATE_CELL="$VARIANT" GATE_NAME=binding

# ------------------------------------------------------------- leg R -------
R_STATE="unknown"
R_BEST_SCEN=""; R_BEST_RATIO=""; RATIOS=""
for SCN in $(scenario_list "$APP"); do
  if OUT=$(gate_perf_pair "$ANCHOR" "$CAND" "$APP" "$SCN" "$EVDIR"); then
    rc=0
  else
    rc=$?
  fi
  if [ $rc -eq 9 ]; then
    echo "EVIDENCE LEG=R state=unknown reason=perf-unavailable" >> "$EVDIR/summary.txt"
    R_STATE="unknown"
    break
  elif [ $rc -ne 0 ]; then
    echo "86 [$APP/$VARIANT] perf leg workload failed for $SCN - aborting" >&2
    exit 3
  fi
  RATIO=${OUT#RATIO=}; RATIO=${RATIO%% *}
  echo "EVIDENCE LEG=R scenario=$SCN ratio=$RATIO $OUT" >> "$EVDIR/summary.txt"
  RATIOS="$RATIOS $SCN:$RATIO"
  # success path: mark R as measured so the decision block below runs
  # (fix 2026-12-04: without this, a fully-measured R leg stayed "unknown"
  # and every verdict degraded to INCONCLUSIVE reason=R-unknown)
  R_STATE="measured"
  if [ -z "$R_BEST_RATIO" ] || awk -v a="$RATIO" -v b="$R_BEST_RATIO" 'BEGIN{exit !(a<b)}'; then
    R_BEST_RATIO="$RATIO"; R_BEST_SCEN="$SCN"
  fi
done

if [ "$R_STATE" != "unknown" ]; then
  # decision ratios: rg uses its decision scenario only; every other app is
  # judged on the best scenario with an all-scenarios <= 1.00 ceiling.
  DECIDE=1
  if [ -n "$DECISION_SCEN" ]; then
    D=$(printf '%s\n' $RATIOS | grep "^$DECISION_SCEN:" | cut -d: -f2 || true)
    if [ -z "$D" ]; then
      echo "86 [$APP/$VARIANT] decision scenario $DECISION_SCEN missing from measurements - marking R inert" >&2
      R_STATE="inert"; DECIDE=0
    fi
    D_ALL="$D"
  else
    D="$R_BEST_RATIO"
    D_ALL="$RATIOS"
  fi
  if [ "$DECIDE" = 1 ]; then
    if awk -v d="$D" -v m="$M" 'BEGIN{exit !(d <= 1-m)}'; then
      OVER=0
      for pair in $D_ALL; do
        r=${pair#*:}
        awk -v r="$r" 'BEGIN{exit !(r > 1.00)}' && OVER=1
      done
      if [ "$OVER" = 0 ]; then R_STATE="pass"; else R_STATE="inert"; fi
    else
      R_STATE="inert"
    fi
  fi
  echo "EVIDENCE LEG=R state=$R_STATE best_scenario=$R_BEST_SCEN best_ratio=$R_BEST_RATIO m=$M ratios:$RATIOS" >> "$EVDIR/summary.txt"
fi

# ------------------------------------------------------------- leg S -------
cand_cold=$(nm --defined-only "$CAND" 2>/dev/null | grep -c '\.cold' || true)
anchor_cold=$(nm --defined-only "$ANCHOR" 2>/dev/null | grep -c '\.cold' || true)
if [ "$cand_cold" -gt 0 ] && [ "$anchor_cold" -eq 0 ]; then
  S_STATE="present"
else
  S_STATE="absent"
fi
echo "EVIDENCE LEG=S state=$S_STATE cand_cold=$cand_cold anchor_cold=$anchor_cold mode=$LEG_S_MODE" >> "$EVDIR/summary.txt"

# ------------------------------------------------------------ verdict ------
CAND_SHA=$(gate_sha "$CAND")
if [ "$LEG_S_MODE" = gate ]; then
  case "$R_STATE:$S_STATE" in
    pass:present)
      STAMP=$(gate_stamp_write "$APP" "$VARIANT" binding "$CAND_SHA" \
        "R_BEST_SCENARIO=$R_BEST_SCEN" "R_BEST_RATIO=$R_BEST_RATIO" "R_M=$M" \
        "S_CAND_COLD=$cand_cold" "S_ANCHOR_COLD=$anchor_cold")
      echo "EVIDENCE VERDICT=PASS" >> "$EVDIR/summary.txt"
      echo "86-PASS [$APP/$VARIANT] binding demonstrated (R=$R_STATE best=$R_BEST_SCEN $R_BEST_RATIO, S=$S_STATE cand_cold=$cand_cold) -> $STAMP"
      exit 0
      ;;
    inert:absent)
      QUAR="$ARTIFACTS/_quarantine/$APP/$VARIANT"
      mkdir -p "$QUAR"
      mv -f "$CAND" "$QUAR/$BIN"
      echo "EVIDENCE VERDICT=FAIL artifact=$QUAR/$BIN" >> "$EVDIR/summary.txt"
      echo "86-FAIL [$APP/$VARIANT] binding NOT demonstrated (R=$R_STATE best=$R_BEST_SCEN $R_BEST_RATIO, S=$S_STATE cand_cold=$cand_cold anchor_cold=$anchor_cold)" >&2
      echo "86-FAIL artifact quarantined: $QUAR/$BIN (was: $CAND)" >&2
      exit 1
      ;;
    *)
      echo "EVIDENCE VERDICT=INCONCLUSIVE legs=R:$R_STATE/S:$S_STATE" >> "$EVDIR/summary.txt"
      echo "86-INCONCLUSIVE [$APP/$VARIANT] disagreeing legs (R=$R_STATE S=$S_STATE; cand_cold=$cand_cold anchor_cold=$anchor_cold best_ratio=$R_BEST_RATIO m=$M) - nothing stamped" >&2
      exit 4
      ;;
  esac
else
  # LEG_S_MODE=report: S recorded, R alone decides (fallback; see header)
  case "$R_STATE" in
    pass)
      STAMP=$(gate_stamp_write "$APP" "$VARIANT" binding "$CAND_SHA" \
        "R_BEST_SCENARIO=$R_BEST_SCEN" "R_BEST_RATIO=$R_BEST_RATIO" "R_M=$M" \
        "S_CAND_COLD=$cand_cold" "S_ANCHOR_COLD=$anchor_cold" "LEG_S_MODE=report")
      echo "EVIDENCE VERDICT=PASS leg_s_mode=report" >> "$EVDIR/summary.txt"
      echo "86-PASS [$APP/$VARIANT] binding demonstrated (R=$R_STATE best=$R_BEST_SCEN $R_BEST_RATIO; S report-only: $S_STATE cand_cold=$cand_cold) -> $STAMP"
      exit 0
      ;;
    inert)
      QUAR="$ARTIFACTS/_quarantine/$APP/$VARIANT"
      mkdir -p "$QUAR"
      mv -f "$CAND" "$QUAR/$BIN"
      echo "EVIDENCE VERDICT=FAIL artifact=$QUAR/$BIN" >> "$EVDIR/summary.txt"
      echo "86-FAIL [$APP/$VARIANT] binding NOT demonstrated (R=inert; S report-only: $S_STATE) - artifact quarantined: $QUAR/$BIN" >&2
      exit 1
      ;;
    *)
      echo "EVIDENCE VERDICT=INCONCLUSIVE reason=R-unknown" >> "$EVDIR/summary.txt"
      echo "86-INCONCLUSIVE [$APP/$VARIANT] perf leg unavailable - nothing stamped" >&2
      exit 4
      ;;
  esac
fi
