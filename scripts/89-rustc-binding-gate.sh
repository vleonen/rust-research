#!/usr/bin/env bash
# 89-rustc-binding-gate.sh — PGO binding verdict for the rustc-self-opt-2026-12
# study. RS-A8 (2026-12-04) refuted the 86-style instruction threshold for
# the rustc driver — the archived era's wall win is unresolved (-9%..-21%
# band; see results/rustc-self-opt-2026-12.md evidence map) — and the
# mechanism attribution is open (archived pair: per-instruction efficiency;
# live rs-pgo gate: instructions -9.5% — both recorded). EXTENDED by RS-A8b:
#
#   Leg A (THE binding proof, deterministic): the use-driver's .text size
#     AND sha256 must BOTH differ from the base-driver's. Identical codegen
#     is the D10 inert-binding failure signature, and Leg A detects it
#     completely. `.cold` counts stay REPORT-mode (no signal for rustc).
#     RS-A11 caveat: Leg A vs the rs-base driver proves profile consumption
#     FOR RS-PGO ONLY; for rs-thin-lto-pgo, lto="thin" alone changes .text,
#     so Leg A there shows thin-LTO codegen (the wall ratio remains the
#     performance signal).
#   Leg B (regression guard, UNPINNED legs): interleaved perf-stat legs on
#     the fixed cheap compile (clean release tokei build, cwd $APPS/tokei,
#     cargo default -j, NO cpuset pinning — the RS-A5 bench regime; the
#     pinned-era compression claim is RETRACTED as metric-mixed (see the
#     record's evidence map); the unpinned band (-9%..-21%) stands).
#     Verdict on the median wall use/base ratio AFTER the one-shot cv
#     extension (either wall cv > RSO_WALL_CV_MAX, default 3%, extends 5
#     legs to 8):
#       ratio > 1.03            -> FAIL (exit 1, no stamp): regression
#                                  beyond the 3% noise band
#       ratio <= 0.95, cv ok    -> clean pass (stamp binding.pass, no marker)
#       (0.95, 1.03], or ratio
#       <= 0.95 with cv still
#       indeterminate after 8   -> soft pass: stamp binding.pass AND write
#       legs                      .binding-soft (bound-but-unprofitable is a
#                                 valid study finding, flagged for the
#                                 record — never a gate failure; NEVER block
#                                 or fail on noise)
#     The RS-A8 exit-5 NO-DECISION path is SUPERSEDED by the soft band and
#     was removed together with its .binding-nodecision marker.
#   Instruction counts remain REPORT-ONLY context (printed + recorded,
#     citing RS-A8 and the 0.9967 control datum).
#
# Archived-number caveat (RS-A8b): the archived -16.6% tokei wall win is
# UNRELIABLE as gate input — compile-times.md was committed Nov 30 20:44,
# the stage2 tree was rebuilt Dec 1 12:48 without a refreshed profdata
# (rebuild identity undecidable), and the archived fast driver survives only
# as stage2-bolt (unpinned 13.59 s vs current stage2 17.55 s). Interim
# machinery-validation control: use = stage2-bolt view, base = stage1-plain
# view (unpinned wall ratio — the archived-era probe suggested a larger
# win; persisted controls show 0.909-0.916). Future positive controls use
# U4's own gated rs-base/rs-pgo pair.
#
# usage: 89-rustc-binding-gate.sh <use-tree> [base-tree]
#   <use-tree>   profile-use driver tree (e.g. .../stage2-rs-pgo)
#   [base-tree]  anchor tree; default: stage2-rs-base
#
# Toolchains: RSO_USE_TC / RSO_BASE_TC env overrides win (controls point
#   them at scratch views under logs/rustc-self-opt/controls/); otherwise a
#   temporary rso-auto-* toolchain is linked idempotently and unlinked on
#   EVERY exit path (EXIT trap over the per-PID mint registry). The gate
#   writes only bin/cargo into a tree via cargo-ensure (no other tree
#   writes).
#
# Evidence: results/raw-perf/rustc-self-opt-2026-12/gates/89-<cell>/
# (binding.json + tokei-compile.json + summary.txt; never results/raw/).
# RSO_EVDIR=<name> renames the evidence dir (controls use scratch-named
# dirs). PASS stamps profiles/rustc/<cell>/binding.pass; soft passes
# additionally leave .binding-soft in the evidence dir. No quarantine on
# FAIL: toolchain trees are not artifact-registry slots.
#
# Exit codes: 0 PASS (clean or soft — check .binding-soft); 1 FAIL (Leg A
#             inert, or Leg B wall regression > 1.03); 2 usage;
#             3 missing inputs / workload failure; 4 INCONCLUSIVE (perf
#             unavailable).
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/env.sh"
. "$SCRIPT_DIR/gate-lib.sh"
. "$SCRIPT_DIR/rustc-self-opt-lib.sh"

usage() {
  cat >&2 <<'EOF'
usage: 89-rustc-binding-gate.sh <use-tree> [base-tree]
  <use-tree>   profile-use stage2 tree (e.g. .../stage2-rs-pgo)
  [base-tree]  anchor tree; default .../stage2-rs-base
env:
  RSO_USE_TC=<name>      toolchain for the use tree (override; else rso-auto-use)
  RSO_BASE_TC=<name>     toolchain for the base tree (override; else rso-auto-base)
  RSO_REPS=<n>           interleavings (default 5; minimum 3)
  RSO_WALL_CV_MAX=<pct>  wall cv guard (default 3.0; > guard extends once to 8 legs)
  RSO_LEG_CORES=<cpus>   pin the Leg B legs (default UNPINNED per RS-A8b;
                         pinned compression claim RETRACTED as metric-mixed
                         — experiments only)
  RSO_EVDIR=<name>       evidence dir name under gates/ (controls use scratch names)
  RSO_STAMP=0            skip stamp writing (controls/scratch runs)
  PERF_MODE              native (default) | skip | <perf-binary-path>  [gate-lib]
EOF
}

[ $# -ge 1 ] && [ $# -le 2 ] || { usage; exit 2; }
USE_TREE=$(readlink -f "$1") || { echo "89: cannot resolve use tree: $1" >&2; exit 3; }
if [ $# -eq 2 ]; then
  BASE_TREE=$(readlink -f "$2") || { echo "89: cannot resolve base tree: $2" >&2; exit 3; }
else
  BASE_TREE=$(rso_cell_tree rs-base)
fi
USE_CELL=$(basename "$USE_TREE")
BASE_CELL=$(basename "$BASE_TREE")
REPS="${RSO_REPS:-5}"
WALL_CV_MAX="${RSO_WALL_CV_MAX:-3.0}"
EXTEND_TO=8
LEG_CORES="${RSO_LEG_CORES:-}"   # empty = UNPINNED (RS-A8b)

# ---- evidence dir (early: every exit path records its verdict) --------------
EVNAME="${RSO_EVDIR:-89-$USE_CELL}"
case "$EVNAME" in
  */*|.|..|.[.]*) echo "89: RSO_EVDIR must be a plain directory name (no '/', no pure-dot names): '$EVNAME'" >&2; exit 2 ;;
esac
EVDIR=$(rso_gate_evdir "$EVNAME")
rm -f "$EVDIR/tokei-compile.json"   # fresh run: clear the gate's stale leg JSON
: > "$EVDIR/summary.txt"   # fresh summary; verdict lines from failed inputs persist per run
verdict_line() { echo "EVIDENCE VERDICT=$1" >> "$EVDIR/summary.txt"; }
# shim hygiene (finding 27): drop this PID's stale tracking file and uninstall
# any minted rso-auto-* shims on EVERY exit path (EXIT trap; idempotent on the
# success path)
rm -f "$RSEARCH_ROOT/logs/rustc-self-opt/.minted-tcs-$$"
trap rso_minted_cleanup EXIT

# ---- inputs (exit 3 = missing inputs) ---------------------------------------
[ -d "$USE_TREE" ]  || { verdict_line "FAIL reason=missing-input use-tree=$USE_TREE"
  echo "89 [$USE_CELL] use tree missing: $USE_TREE" >&2; exit 3; }
[ -d "$BASE_TREE" ] || { verdict_line "FAIL reason=missing-input base-tree=$BASE_TREE"
  echo "89 [$USE_CELL] base tree missing: $BASE_TREE" >&2; exit 3; }
UDRIVER=$(rso_driver "$USE_TREE")   || { verdict_line "FAIL reason=missing-input use-driver"
  echo "89 [$USE_CELL] driver missing in $USE_TREE/lib" >&2; exit 3; }
BDRIVER=$(rso_driver "$BASE_TREE")  || { verdict_line "FAIL reason=missing-input base-driver"
  echo "89 [$USE_CELL] base driver missing in $BASE_TREE/lib" >&2; exit 3; }
[ -d "$APPS/tokei" ] || { verdict_line "FAIL reason=missing-input tokei-dir"
  echo "89: app dir missing: $APPS/tokei" >&2; exit 3; }

# inputs OK: fresh run — clear this gate's own stale artifacts
STAMP_DIR="$PROFILES/rustc/$USE_CELL"
if [ "${RSO_STAMP:-1}" = 1 ]; then
  rm -f "$STAMP_DIR/binding.pass"
fi
rm -f "$EVDIR/.binding-soft" "$EVDIR/binding.json"
echo "# rustc binding gate 89 (RS-A8b): use=$USE_TREE base=$BASE_TREE leg_a=binding-proof leg_b=unpinned-regression-guard fail_band=>1.03 clean_band=<=0.95 wall_cv_max=$WALL_CV_MAX leg_s=report reps=$REPS pin=${LEG_CORES:-unpinned} perf_mode=${PERF_MODE:-native} (GATE_VERSION=$GATE_VERSION)" >> "$EVDIR/summary.txt"

# ---- toolchains -------------------------------------------------------------
USE_TC=$(rso_ensure_toolchain "$USE_TREE" USE)
BASE_TC=$(rso_ensure_toolchain "$BASE_TREE" BASE)
echo "EVIDENCE TOOLCHAIN use=$USE_TC ($USE_TREE) base=$BASE_TC ($BASE_TREE)" >> "$EVDIR/summary.txt"

# ---- Leg S (report-only): .cold symbols -------------------------------------
U_COLD=$(nm --defined-only "$UDRIVER" 2>/dev/null | grep -c '\.cold' || true)
B_COLD=$(nm --defined-only "$BDRIVER" 2>/dev/null | grep -c '\.cold' || true)
echo "EVIDENCE LEG=S state=report use_cold=$U_COLD base_cold=$B_COLD note=rustc-never-splits-hot-cold" >> "$EVDIR/summary.txt"

# ---- Leg A (THE binding proof): structural distinctness ---------------------
U_TEXT=$(gate_elf_section_size "$UDRIVER" .text)
B_TEXT=$(gate_elf_section_size "$BDRIVER" .text)
U_SHA=$(gate_sha "$UDRIVER")
B_SHA=$(gate_sha "$BDRIVER")
[ -n "$U_TEXT" ] || { echo "EVIDENCE VERDICT=FAIL reason=missing-input use-driver-text" >> "$EVDIR/summary.txt"
  echo "89 [$USE_CELL] no .text in $UDRIVER" >&2; exit 3; }
[ -n "$B_TEXT" ] || { echo "EVIDENCE VERDICT=FAIL reason=missing-input base-driver-text" >> "$EVDIR/summary.txt"
  echo "89 [$USE_CELL] no .text in $BDRIVER" >&2; exit 3; }
echo "EVIDENCE LEG=A use_text=$U_TEXT base_text=$B_TEXT use_sha=$U_SHA base_sha=$B_SHA" >> "$EVDIR/summary.txt"
if [ "$U_TEXT" = "$B_TEXT" ] || [ "$U_SHA" = "$B_SHA" ]; then
  echo "EVIDENCE VERDICT=FAIL leg=A reason=inert-binding" >> "$EVDIR/summary.txt"
  echo "89-FAIL [$USE_CELL] inert binding: use driver is IDENTICAL to base driver (text match: $([ "$U_TEXT" = "$B_TEXT" ] && echo yes || echo no); sha256 match: $([ "$U_SHA" = "$B_SHA" ] && echo yes || echo no)) - identical codegen is the D10 failure signature; the profile never reached codegen (RS-A8b Leg A)" >&2
  exit 1
fi
TEXT_DELTA=$(awk -v u="$U_TEXT" -v b="$B_TEXT" 'BEGIN{printf "%.6f", (u-b)/b}')
echo "EVIDENCE LEG=A state=pass text_delta=$TEXT_DELTA (THE binding proof: profile consumed -> distinct codegen)" >> "$EVDIR/summary.txt"

# ---- Leg B (regression guard): interleaved UNPINNED wall ratio --------------
LEG_CWD="$APPS/tokei"   # the COMPILE runs in the app dir; legs are unpinned (RS-A8b)
# RS-A5 quiet check (shared helpers with 70) + the study-dir compile lock so
# a concurrent 70 leg can never share $APPS/tokei/target
rso_wait_quiet "89 Leg B ($USE_CELL)" || { verdict_line "FAIL reason=not-quiet"
  echo "89-FAIL [$USE_CELL] quiet check failed after 15 min - nothing stamped" >&2; exit 3; }
rso_app_lock tokei 3600 || { verdict_line "FAIL reason=compile-lock-busy"
  echo "89-FAIL [$USE_CELL] tokei compile lock busy - nothing stamped" >&2; exit 3; }
CMD_USE=$(rso_compile_cmd "$USE_TC")
CMD_BASE=$(rso_compile_cmd "$BASE_TC")

if OUT=$(rso_perf_pair "$CMD_BASE" "$CMD_USE" "$LEG_CWD" "$LEG_CORES" "tokei-compile" "$EVDIR" "$REPS" "$EXTEND_TO" "$WALL_CV_MAX"); then
  PERF_RC=0
else
  PERF_RC=$?
fi
if [ "$PERF_RC" -eq 9 ]; then
  echo "EVIDENCE VERDICT=INCONCLUSIVE reason=perf-unavailable" >> "$EVDIR/summary.txt"
  echo "89-INCONCLUSIVE [$USE_CELL] perf unavailable - regression guard cannot run - nothing stamped" >&2
  exit 4
elif [ "$PERF_RC" -ne 0 ]; then
  rso_app_unlock
  echo "EVIDENCE VERDICT=FAIL reason=workload-failed" >> "$EVDIR/summary.txt"
  echo "89-FAIL [$USE_CELL] compile workload failed under perf stat (see $EVDIR/summary.txt)" >&2
  exit 3
fi
rso_app_unlock
get() { printf '%s\n' "$OUT" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -n 1; }
RATIO_INSTR=$(get RATIO)              # report-only context (RS-A8)
RATIO_WALL=$(get RATIO_WALL)
EXTENDED=$(get EXTENDED)
W_ANCHOR=$(get WALL_ANCHOR_MEDIAN); W_ANCHOR_CV=$(get WALL_ANCHOR_CV)
W_CAND=$(get WALL_CAND_MEDIAN);     W_CAND_CV=$(get WALL_CAND_CV)

# zero/empty wall median = failed measurement: no clean pass is possible
# (rso_perf_pair already guards this; defensive second layer per ruling)
if [ -z "$W_ANCHOR" ] || [ -z "$W_CAND" ] || \
   [ "$(awk -v a="$W_ANCHOR" -v c="$W_CAND" 'BEGIN{print (a > 0 && c > 0) ? 0 : 1}')" = 1 ]; then
  verdict_line "FAIL reason=measurement-failed"
  echo "89-FAIL [$USE_CELL] measurement failed (zero/empty wall median: anchor=$W_ANCHOR cand=$W_CAND) - no clean pass possible" >&2
  exit 1
fi

echo "EVIDENCE LEG=B wall_ratio=$RATIO_WALL fail_band=>1.03 clean_band=<=0.95 wall_anchor_median=${W_ANCHOR}s wall_anchor_cv=$W_ANCHOR_CV wall_cand_median=${W_CAND}s wall_cand_cv=$W_CAND_CV extended=$EXTENDED pin=${LEG_CORES:-unpinned}" >> "$EVDIR/summary.txt"
echo "EVIDENCE INSTR-CONTEXT ratio=$RATIO_INSTR report_only=true rs_a8_refuted_instruction_threshold (archived-binding-class reference, unresolved -9%..-21%)" >> "$EVDIR/summary.txt"

# ---- verdict (RS-A8b matrix) -------------------------------------------------
if awk -v r="$RATIO_WALL" 'BEGIN{exit !(r > 1.03)}'; then
  echo "EVIDENCE VERDICT=FAIL leg=B reason=wall-regression" >> "$EVDIR/summary.txt"
  echo "89-FAIL [$USE_CELL] wall regression: use/base=$RATIO_WALL > 1.03 (RS-A8b Leg B fail band; beyond the 3% noise allowance) - nothing stamped" >&2
  exit 1
fi
CV_BAD=$(awk -v a="$W_ANCHOR_CV" -v c="$W_CAND_CV" -v m="$WALL_CV_MAX" 'BEGIN{print (a > m || c > m) ? 1 : 0}')
if [ "$(awk -v r="$RATIO_WALL" 'BEGIN{print (r <= 0.95) ? 1 : 0}')" = 1 ] && [ "$CV_BAD" = 0 ]; then
  CLASS="clean"
else
  CLASS="soft"
  echo ".binding-soft" > "$EVDIR/.binding-soft"
fi
if [ "${RSO_STAMP:-1}" = 1 ]; then
  STAMP=$(gate_stamp_write rustc "$USE_CELL" binding "$U_SHA" \
    "RULING=RS-A8b" "USE_TREE=$USE_TREE" "BASE_TREE=$BASE_TREE" \
    "LEG_A_TEXT_DELTA=$TEXT_DELTA" "LEG_B_WALL_RATIO=$RATIO_WALL" \
    "LEG_B_WALL_ANCHOR_CV=$W_ANCHOR_CV" "LEG_B_WALL_CAND_CV=$W_CAND_CV" \
    "LEG_B_EXTENDED=$EXTENDED" "LEG_B_CLASS=$CLASS" \
    "INSTR_RATIO_REPORT_ONLY=$RATIO_INSTR")
  STAMP_MSG="-> $STAMP"
else
  STAMP="(stamping disabled by RSO_STAMP=0)"
  STAMP_MSG="-> $STAMP"
fi
{
  printf '{\n  "gate": "89-rustc-binding-gate", "ruling": "RS-A8b", "cell": "%s",\n' "$USE_CELL"
  printf '  "use_tree": "%s", "base_tree": "%s",\n' "$USE_TREE" "$BASE_TREE"
  printf '  "leg_a": {"use_text": %s, "base_text": %s, "text_delta": %s, "use_sha256": "%s", "base_sha256": "%s", "state": "pass", "role": "binding-proof"},\n' \
    "$U_TEXT" "$B_TEXT" "$TEXT_DELTA" "$U_SHA" "$B_SHA"
  printf '  "leg_b": {"wall_ratio": %s, "fail_band": ">1.03", "clean_band": "<=0.95", "wall_anchor_median": %s, "wall_anchor_cv_pct": %s, "wall_cand_median": %s, "wall_cand_cv_pct": %s, "extended": %s, "pin": "%s", "class": "%s", "state": "pass"},\n' \
    "$RATIO_WALL" "$W_ANCHOR" "$W_ANCHOR_CV" "$W_CAND" "$W_CAND_CV" "$EXTENDED" "${LEG_CORES:-unpinned}" "$CLASS"
  printf '  "instr_context_report_only": {"ratio": %s, "rs_a8": "instruction threshold refuted; archived-binding-class reference; archived pair 0.9967 instructions; archived wall win unresolved — see results/rustc-self-opt-2026-12.md evidence map", "details": "tokei-compile.json"},\n' "$RATIO_INSTR"
  printf '  "leg_s_report_only": {"use_cold": %s, "base_cold": %s}\n}\n' "$U_COLD" "$B_COLD"
} > "$EVDIR/binding.json"
echo "EVIDENCE VERDICT=PASS class=$CLASS" >> "$EVDIR/summary.txt"
rso_minted_cleanup   # unlink per-invocation rso-auto-* shims on success
if [ "$CLASS" = soft ]; then
  echo "89-PASS [$USE_CELL] binding demonstrated (RS-A8b Leg A text_delta=$TEXT_DELTA; Leg B soft band: wall use/base=$RATIO_WALL, cv $W_ANCHOR_CV%/$W_CAND_CV%, extended=$EXTENDED) $STAMP_MSG; marker .binding-soft written (flagged for the record)"
else
  echo "89-PASS [$USE_CELL] binding demonstrated (RS-A8b Leg A text_delta=$TEXT_DELTA; Leg B clean: wall use/base=$RATIO_WALL <= 0.95, cv $W_ANCHOR_CV%/$W_CAND_CV%) $STAMP_MSG"
fi
exit 0
