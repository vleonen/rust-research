#!/usr/bin/env bash
# 87-bolt-parity-gate.sh — BOLT cell parity verdict for the unified build
# generation.
#
# usage: 87-bolt-parity-gate.sh <app> <variant>
#        (variant: bolt | pgo-bolt | lto-pgo-bolt)
#
# Candidate = the BOLT artifact; parent = its input artifact
# (bolt<-baseline, pgo-bolt<-pgo, lto-pgo-bolt<-lto-pgo). GATE_BIN and
# GATE_PARENT override the paths (fallback runbook).
#
# PASS requires ALL legs:
#   lineage   |.bolt.org.text| == parent |.text| size-EXACT (readelf -S both)
#   parent    parent artifact sha256 unchanged since build.info was written
#   instr     candidate instructions within the D8 asymmetric window
#             [-5%, +2%] of parent, interleaved runs; deviations <=0% down
#             to -5% PASS with a recorded note; 1-2% over-parent stays a
#             warning; beyond either end fails
#   behavior  exit 0 + non-empty output on both, every scenario
#   outputs   byte-identical - determinism check FIRST: parent is run twice;
#             if its own outputs differ, sort and re-compare; if still
#             unstable, the leg is recorded inconclusive and the gate verdict
#             is INCONCLUSIVE (a parity stamp cannot rest on unprovable
#             byte-identity; evidence for all other legs is still recorded)
#   typst PDF: L1 identical sha256 = identical; else L2 same size AND
#             <= 256 differing bytes = metadata-only (/CreationDate, /ID) =
#             VALID + recorded; anything else fails.
#
# PASS -> parity.pass stamped with the BOLT artifact's sha256.
# Exit codes: 0 PASS; 1 FAIL; 2 usage; 3 missing inputs; 4 INCONCLUSIVE.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/env.sh"
. "$SCRIPT_DIR/scenarios.sh"
. "$SCRIPT_DIR/gate-lib.sh"

APP="${1:?usage: 87-bolt-parity-gate.sh <app> <variant>}"
VARIANT="${2:?usage: 87-bolt-parity-gate.sh <app> <variant>}"
case "$VARIANT" in
  bolt|pgo-bolt|lto-pgo-bolt) ;;
  *) echo "usage: 87-bolt-parity-gate.sh <app> <variant>; variant must be a BOLT cell" >&2; exit 2 ;;
esac

BIN=$(app_bin "$APP")
PARENT_V=$(gate_parent_variant "$VARIANT")

# overrides must survive the gate's cd into scenario cwds -> absolutize
case "${GATE_BIN:-}" in "") ;; *) GATE_BIN=$(readlink -f -- "$GATE_BIN") ;; esac
case "${GATE_PARENT:-}" in "") ;; *) GATE_PARENT=$(readlink -f -- "$GATE_PARENT") ;; esac

CAND="${GATE_BIN:-$ARTIFACTS/$APP/$VARIANT/$BIN}"
PARENT="${GATE_PARENT:-$ARTIFACTS/$APP/$PARENT_V/$BIN}"

[ -f "$CAND" ]   || { echo "87 [$APP/$VARIANT] candidate artifact missing: $CAND" >&2; exit 3; }
[ -f "$PARENT" ] || { echo "87 [$APP/$VARIANT] parent artifact missing: $PARENT (cell $PARENT_V)" >&2; exit 3; }

EVDIR=$(gate_evidence_dir "$RESULTS/raw-perf/unified-gates/$APP-$VARIANT-parity")
: > "$EVDIR/summary.txt"
echo "# bolt parity gate $APP/$VARIANT vs parent $PARENT_V (GATE_VERSION=$GATE_VERSION perf_mode=${PERF_MODE:-native})" >> "$EVDIR/summary.txt"
GATE_CELL="$VARIANT" GATE_NAME=parity
INCONCLUSIVE=""

gate87_fail() {
  echo "EVIDENCE VERDICT=FAIL leg=$1" >> "$EVDIR/summary.txt"
  echo "87-FAIL [$APP/$VARIANT] $2" >&2
  exit 1
}

# ------------------------------------------------- leg: lineage (static) ---
BORG=$(gate_elf_section_size "$CAND" .bolt.org.text)
PTEXT=$(gate_elf_section_size "$PARENT" .text)
if [ -z "$BORG" ]; then
  gate87_fail lineage "candidate has no .bolt.org.text section - not a BOLT output: $CAND"
fi
if [ -z "$PTEXT" ]; then
  gate87_fail lineage "parent has no .text section: $PARENT"
fi
if [ "$BORG" != "$PTEXT" ]; then
  gate87_fail lineage "lineage mismatch: |.bolt.org.text|=$BORG != parent $PARENT_V |.text|=$PTEXT (parent file: $PARENT; provenance drift)"
fi
echo "EVIDENCE LEG=lineage state=pass bolt_org_text=$BORG parent_text=$PTEXT" >> "$EVDIR/summary.txt"

# ------------------------------------------- leg: parent sha unchanged -----
BUILD_INFO="$PROFILES/$APP/$VARIANT/build.info"
[ -f "$BUILD_INFO" ] || gate87_fail parent-sha "no build.info at $BUILD_INFO (BOLT cells are built by build-variant.sh)"
PSHA=$(gate_stamp_field "$BUILD_INFO" PARENT_SHA256)
[ -n "$PSHA" ] || gate87_fail parent-sha "build.info has no PARENT_SHA256: $BUILD_INFO"
CSHA=$(gate_sha "$PARENT")
[ "$PSHA" = "$CSHA" ] || gate87_fail parent-sha "stale child: recorded PARENT_SHA256=$PSHA but parent artifact sha256=$CSHA (parent rebuilt after this BOLT cell)"
echo "EVIDENCE LEG=parent-sha state=pass sha=$CSHA" >> "$EVDIR/summary.txt"

# ----------------------------- legs per scenario: behavior + outputs -------
# Determinism check FIRST: run parent twice, compare its own outputs.
# Every run must exit 0 and produce non-empty comparable output (behavior
# leg); the comparison representation is fixed here for the outputs leg.
DET_MODE=""   # empty = parent unstable even sorted (leg inconclusive)
              # raw | sorted | pdf-l1 | pdf-l2
for SCN in $(scenario_list "$APP"); do
  RUNDIR="$EVDIR/behavior/$SCN"
  gate_behavior_run "$APP" "$SCN" "$PARENT" "$RUNDIR" p1
  gate_behavior_run "$APP" "$SCN" "$PARENT" "$RUNDIR" p2
  gate_behavior_run "$APP" "$SCN" "$CAND"   "$RUNDIR" c1
  # behavior leg: exit 0 + non-empty comparable output on both binaries
  BEH_OK=1
  for tag in p1 p2 c1; do
    rc=$(cat "$RUNDIR/$tag.rc")
    [ "$rc" = "0" ] || BEH_OK=0
    case "$APP" in
      typst) comp="$RUNDIR/$tag.pdf" ;;
      *)     comp="$RUNDIR/$tag.out" ;;
    esac
    gate_output_nonempty "$comp" || BEH_OK=0
  done
  if [ "$BEH_OK" = 1 ]; then
    echo "EVIDENCE LEG=behavior scenario=$SCN state=pass outputs=$RUNDIR" >> "$EVDIR/summary.txt"
  else
    gate87_fail behavior "behavior run failed (nonzero exit or empty output) for $SCN - see $RUNDIR"
  fi

  # determinism leg (parent self-comparison)
  if [ "$APP" = typst ]; then
    if gate_pdf_compare "$RUNDIR/p1.pdf" "$RUNDIR/p2.pdf"; then
      DET_MODE=pdf-l1
    elif [ $? -eq 3 ]; then
      DET_MODE=pdf-l2
    else
      DET_MODE=""
    fi
  else
    if gate_text_compare "$RUNDIR/p1.out" "$RUNDIR/p2.out" "$RUNDIR/sorted"; then
      DET_MODE=$GATE_TEXT_MODE
    else
      DET_MODE=""
    fi
  fi
  if [ -z "$DET_MODE" ]; then
    echo "EVIDENCE LEG=determinism scenario=$SCN state=inconclusive reason=parent-unstable" >> "$EVDIR/summary.txt"
    INCONCLUSIVE="parent outputs unstable for $SCN even after sorting - byte-identity cannot be proven"
  else
    echo "EVIDENCE LEG=determinism scenario=$SCN state=pass mode=$DET_MODE" >> "$EVDIR/summary.txt"
  fi
done

# ---------------------------------------------------- verdict assembly -----
CAND_SHA=$(gate_sha "$CAND")

if [ -n "$INCONCLUSIVE" ]; then
  echo "EVIDENCE VERDICT=INCONCLUSIVE reason=determinism" >> "$EVDIR/summary.txt"
  echo "87-INCONCLUSIVE [$APP/$VARIANT] $INCONCLUSIVE - nothing stamped (other-leg evidence in $EVDIR)" >&2
  exit 4
fi

# outputs leg: candidate vs parent on the stable representation
for SCN in $(scenario_list "$APP"); do
  RUNDIR="$EVDIR/behavior/$SCN"
  if [ "$APP" = typst ]; then
    if gate_pdf_compare "$RUNDIR/p1.pdf" "$RUNDIR/c1.pdf"; then
      echo "EVIDENCE LEG=outputs scenario=$SCN state=pass mode=pdf-l1" >> "$EVDIR/summary.txt"
    else
      rc=$?
      if [ $rc -eq 3 ]; then
        echo "EVIDENCE LEG=outputs scenario=$SCN state=pass mode=pdf-l2 metadata_only_bytes=$GATE_PDF_DIFFBYTES" >> "$EVDIR/summary.txt"
        PDF_NOTE="PDF_COMPARISON=L2-metadata-only-diffbytes=$GATE_PDF_DIFFBYTES"
      else
        gate87_fail outputs "typst PDF differs beyond metadata (scenario $SCN): diffbytes=${GATE_PDF_DIFFBYTES:-size-mismatch}"
      fi
    fi
  else
    if gate_text_compare "$RUNDIR/p1.out" "$RUNDIR/c1.out" "$RUNDIR/sorted"; then
      echo "EVIDENCE LEG=outputs scenario=$SCN state=pass mode=$GATE_TEXT_MODE" >> "$EVDIR/summary.txt"
    else
      gate87_fail outputs "candidate output not byte-identical to parent (scenario $SCN, mode=$DET_MODE): $RUNDIR/p1.out vs $RUNDIR/c1.out"
    fi
  fi
done

# --------------------------------- leg: instr (D8 asymmetric window) -------
# D8 amendment (2026-12-04): the instruction-deviation window is asymmetric
# [-5%, +2%]. A BOLT layout may legitimately REDUCE executed instructions
# relative to its parent: signed deviations <=0% down to -5% PASS with a
# recorded note. Beyond -5% (suspiciously fast) and anything >+2% still fail.
INSTR_STATE="unknown"; MAX_POS_DEV=0; MAX_NEG_DEV=0
for SCN in $(scenario_list "$APP"); do
  if OUT=$(gate_perf_pair "$PARENT" "$CAND" "$APP" "$SCN" "$EVDIR"); then
    rc=0
  else
    rc=$?
  fi
  if [ $rc -eq 9 ]; then
    echo "EVIDENCE LEG=instr state=unknown reason=perf-unavailable scenario=$SCN" >> "$EVDIR/summary.txt"
    INSTR_STATE="unknown"
    break
  elif [ $rc -ne 0 ]; then
    echo "87 [$APP/$VARIANT] instr leg workload failed for $SCN" >&2
    exit 3
  fi
  RATIO=${OUT#RATIO=}; RATIO=${RATIO%% *}
  DEV=$(awk -v r="$RATIO" 'BEGIN{printf "%.6f", r-1}')
  echo "EVIDENCE LEG=instr scenario=$SCN ratio=$RATIO dev=$DEV $OUT" >> "$EVDIR/summary.txt"
  if awk -v d="$DEV" 'BEGIN{exit !(d > 0)}'; then
    MAX_POS_DEV=$(awk -v a="$DEV" -v b="$MAX_POS_DEV" 'BEGIN{printf "%.6f", (a>b)?a:b}')
  else
    MAX_NEG_DEV=$(awk -v a="$DEV" -v b="$MAX_NEG_DEV" 'BEGIN{printf "%.6f", (a<b)?a:b}')
  fi
  INSTR_STATE="pass"
done
if [ "$INSTR_STATE" = unknown ]; then
  echo "EVIDENCE VERDICT=INCONCLUSIVE reason=perf-unavailable" >> "$EVDIR/summary.txt"
  echo "87-INCONCLUSIVE [$APP/$VARIANT] perf unavailable - instruction-parity leg cannot run - nothing stamped" >&2
  exit 4
fi
if awk -v p="$MAX_POS_DEV" 'BEGIN{exit !(p > 0.02)}'; then
  gate87_fail instr "candidate instructions exceed +2% over parent (max_pos_dev=+$MAX_POS_DEV)"
fi
if awk -v n="$MAX_NEG_DEV" 'BEGIN{exit !(n < -0.05)}'; then
  gate87_fail instr "candidate instructions more than 5% below parent (max_neg_dev=$MAX_NEG_DEV, outside the D8 [-5%,+2%] window)"
fi
WARN=""
if awk -v p="$MAX_POS_DEV" 'BEGIN{exit !(p > 0.01)}'; then
  WARN="INSTR_NOTE=dev-in-warning-band-1-2pct"
  echo "87-WARN [$APP/$VARIANT] instruction deviation in the 1-2% over-parent warning band (max_pos_dev=+$MAX_POS_DEV)"
fi
NOTE=""
if awk -v n="$MAX_NEG_DEV" 'BEGIN{exit !(n < 0)}'; then
  NOTE="INSTR_NOTE=faster-than-parent-in-D8-window max_neg_dev=$MAX_NEG_DEV"
  echo "87-NOTE [$APP/$VARIANT] candidate faster than parent, within the D8 window (max_neg_dev=$MAX_NEG_DEV)"
fi
echo "EVIDENCE LEG=instr state=pass max_pos_dev=$MAX_POS_DEV max_neg_dev=$MAX_NEG_DEV window=D8[-5pct,+2pct]" >> "$EVDIR/summary.txt"

# ---------------------------------------------------------------- PASS -----
STAMP=$(gate_stamp_write "$APP" "$VARIANT" parity "$CAND_SHA" \
  "PARENT_VARIANT=$PARENT_V" "PARENT_SHA=$CSHA" \
  "INSTR_MAX_POS_DEV=$MAX_POS_DEV" "INSTR_MAX_NEG_DEV=$MAX_NEG_DEV" \
  "INSTR_WINDOW=D8[-5pct,+2pct]" \
  ${PDF_NOTE:+"$PDF_NOTE"} ${WARN:+"$WARN"} ${NOTE:+"$NOTE"})
echo "EVIDENCE VERDICT=PASS" >> "$EVDIR/summary.txt"
echo "87-PASS [$APP/$VARIANT] BOLT parity demonstrated -> $STAMP"
exit 0
