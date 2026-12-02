#!/usr/bin/env bash
# perf-stat counter study: tokei-kernel across all 6 variants.
# Goal: decompose the lto-pgo-bolt anomaly (+1.0% vs lto-pgo's -20.3%) into
# instruction-count (work) vs IPC/layout (efficiency) using PMU counters.
#
# Requires rust-research-env:aarch64-v1.2 (perf + host libs baked in) and
# --security-opt seccomp=unconfined (Docker's default seccomp blocks
# perf_event_open; host perf_event_paranoid=-1).
#
# Usage: scripts/80-perf-stat-tokei.sh   (RUNS=N overrides run count)
# Output: results/raw-perf/perf-stat-tokei-<variant>.csv (perf -x, CSV)
set -euo pipefail
. "$(dirname "$0")/env.sh"

RUNS="${RUNS:-10}"
PERF="/usr/sbin/perf"
IMG="${IMAGE:-rust-research-env:aarch64-v1.2}"
OUT="$RESULTS/raw-perf"
VARIANTS="baseline lto pgo lto-pgo bolt lto-pgo-bolt"
# A720 PMU-verified event set (phase-0 probe, 2026-12-02)
EV="cycles,instructions,branches,branch-misses,cache-references,cache-misses,L1-dcache-load-misses,L1-icache-load-misses,dTLB-load-misses,iTLB-load-misses"

mkdir -p "$OUT"

for V in $VARIANTS; do
  F="$OUT/perf-stat-tokei-$V.csv"
  if [ -f "$F" ]; then
    echo "--- skip tokei/$V (exists: $F)"
    continue
  fi
  echo "--- perf-stat tokei/$V x$RUNS"
  echo "# variant=$V runs=$RUNS pin=6,7 events=$EV" > "$F"
  docker run --rm --security-opt seccomp=unconfined \
    -v "$RSEARCH_ROOT:/work" -w /work \
    "$IMG" bash -ec "
      for i in \$(seq 1 $RUNS); do
        echo \"# run=\$i\"
        $PERF stat -x, -C 6,7 -e '$EV' \
          sh -c 'taskset -c 6,7 /work/artifacts/tokei/$V/tokei /work/corpora/linux-6.12 > /dev/null 2>&1' \
          2>&1 >/dev/null
      done
    " >> "$F"
done
echo "--- done: $(ls "$OUT"/perf-stat-tokei-*.csv | wc -l) variant files in $OUT"
