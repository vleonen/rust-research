#!/usr/bin/env bash
# U7 diagnostic: measure ONE binary against the NEW baseline with the gate's
# own interleaved pair form (gate_perf_pair), WITHOUT any gating side
# effects (no stamp, no quarantine). Evidence only.
#   usage: diag-pair.sh <app> <label> <anchor-path> <cand-path> <scen...>
set -euo pipefail
. "$RSEARCH_ROOT/scripts/env.sh"
. "$RSEARCH_ROOT/scripts/scenarios.sh"
. "$RSEARCH_ROOT/scripts/gate-lib.sh"

APP="$1"; LABEL="$2"; ANCHOR="$3"; CAND="$4"; shift 4
EVDIR="$RSEARCH_ROOT/results/raw-perf/unified-gates/tokei-pgo-binding-diag"
mkdir -p "$EVDIR"
OUT_FILE="$EVDIR/diag-$LABEL.txt"
: > "$OUT_FILE"

for SCN in "$@"; do
  echo "--- diag[$LABEL] scenario $SCN"
  OUT=$(GATE_CELL="$LABEL" GATE_NAME=diag gate_perf_pair "$ANCHOR" "$CAND" "$APP" "$SCN" "$EVDIR/diag-$LABEL-json") \
    || { echo "MEASURE FAILED rc=$?" | tee -a "$OUT_FILE"; exit 1; }
  echo "$SCN $OUT" | tee -a "$OUT_FILE"
done
