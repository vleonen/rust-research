#!/usr/bin/env bash
# Phase 0 harness calibration (U7, opi6): measure the ARCHIVED pre-unified
# tokei cells with the gate's own measurement form (gate_one_stat /
# gate_stats from gate-lib.sh: perf stat -e instructions, 1 warmup + 10
# reps, taskset per scenarios.sh = cpus 6,7, tokei-kernel workload
# "tokei linux-6.12 > /dev/null", cwd = corpora).
#
# Committed anchors (old-generation records):
#   tokei pgo      49.31 G instr/run   (study record)
#   tokei lto-pgo  58.2-58.4 G instr/run (matrix audits)
# Acceptance (D6 compensating control 1): both within +/-2 % of their
# anchor band -> the harness is valid for production gates.
# old baseline / old lto are recorded as harness reference only
# (no committed gate on them).
set -euo pipefail
. "$RSEARCH_ROOT/scripts/env.sh"
. "$RSEARCH_ROOT/scripts/scenarios.sh"
. "$RSEARCH_ROOT/scripts/gate-lib.sh"

APP=tokei
SCN=tokei-kernel
# scenarios.sh helpers resolve apps.conf relative to $0, which here is this
# calibration script, not scripts/ — read the binary name directly instead.
BIN=$(grep '^tokei:' "$RSEARCH_ROOT/scripts/apps.conf" | cut -d: -f2)
OLDTREE="$RSEARCH_ROOT/artifacts-pre-llc-2026-12-04"
EVDIR="$RSEARCH_ROOT/results/raw-perf/unified-gates/phase0-harness-calibration"
mkdir -p "$EVDIR"

IFS='|' read -r cwd cores cmdt <<< "$(scenario_fields "$SCN")"
cmdt=${cmdt# }
perf=$(command -v perf)
echo "perf: $($perf --version 2>&1 | head -n 1)" > "$EVDIR/perf-version.txt"
echo "scenario: cwd=$cwd cores=$cores cmd=$cmdt" >> "$EVDIR/perf-version.txt"

measure() { # <label> <binary> -> "label median cv samples..."
  local label="$1" bin="$2" i s samples=""
  gate_one_stat "$perf" "$cores" "$cwd" "${cmdt//\$BIN/$bin}" >/dev/null # warmup
  for i in $(seq 1 10); do
    s=$(gate_one_stat "$perf" "$cores" "$cwd" "${cmdt//\$BIN/$bin}")
    samples="$samples $s"
  done
  local med cv
  read -r med cv <<< "$(gate_stats $samples)"
  echo "$label $med $cv $samples" | tee -a "$EVDIR/phase0.txt"
}

: > "$EVDIR/phase0.txt"
for V in baseline lto pgo lto-pgo; do
  [ -x "$OLDTREE/$APP/$V/$BIN" ] || { echo "ABORT: archived binary missing: $OLDTREE/$APP/$V/$BIN" >&2; exit 3; }
  measure "old-$V" "$OLDTREE/$APP/$V/$BIN"
done

# verdict against the committed anchors
awk -v pgo="$(grep '^old-pgo ' "$EVDIR/phase0.txt" | cut -d' ' -f2)" \
    -v lpgo="$(grep '^old-lto-pgo ' "$EVDIR/phase0.txt" | cut -d' ' -f2)" '
  BEGIN {
    apgo = 49.31e9; alo = 58.2e9; ahi = 58.4e9
    dpgo = (pgo - apgo) / apgo * 100
    dlo  = (lpgo - alo) / alo * 100
    dhi  = (lpgo - ahi) / ahi * 100
    printf "CAL pgo      median=%.4f G  anchor=49.31 G  delta=%+.2f%%  -> %s\n", pgo/1e9, dpgo, (dpgo >= -2 && dpgo <= 2 ? "WITHIN-2pct" : "OUTSIDE-2pct")
    printf "CAL lto-pgo  median=%.4f G  anchor=58.2-58.4 G  delta vs lo=%+.2f%% vs hi=%+.2f%%  -> %s\n", lpgo/1e9, dlo, dhi, (lpgo >= alo*0.98 && lpgo <= ahi*1.02 ? "WITHIN-2pct" : "OUTSIDE-2pct")
    ok = (dpgo >= -2 && dpgo <= 2 && lpgo >= alo*0.98 && lpgo <= ahi*1.02)
    printf "CAL VERDICT: %s\n", (ok ? "HARNESS-VALID" : "HARNESS-INVALID (STOP the line)")
  }' | tee -a "$EVDIR/phase0.txt"
