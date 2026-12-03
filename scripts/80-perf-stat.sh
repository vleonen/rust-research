#!/usr/bin/env bash
# perf-stat counter study: <app> across all 6 variants, matrix scenario.
# Purpose: decompose optimization-stack deltas into instruction-count (work)
# vs IPC/layout (efficiency) — see results/perf-stat-analysis.md (tokei case).
#
# Usage: scripts/80-perf-stat.sh [app]      (default: tokei)
# Requires rust-research-env:aarch64-v1.2 (perf + host libs baked in) and
# --security-opt seccomp=unconfined (Docker's default seccomp blocks
# perf_event_open; host perf_event_paranoid=-1).
#
# Output: results/raw-perf/perf-stat-<app>-<scenario>-<variant>.csv
# (tokei files predate the scenario-name suffix: perf-stat-tokei-<variant>.csv)
# RUNS=N overrides run count. Skip-existing per CSV file.
# VARIANTS="baseline pgo ..." overrides the variant list (default: all six).
set -euo pipefail
. "$(dirname "$0")/env.sh"
. "$(dirname "$0")/scenarios.sh"

APP="${1:-tokei}"
RUNS="${RUNS:-10}"
PERF="/usr/sbin/perf"
IMG="${IMAGE:-rust-research-env:aarch64-v1.2}"
OUT="$RESULTS/raw-perf"
VARIANTS="${VARIANTS:-baseline lto pgo lto-pgo bolt lto-pgo-bolt}"
# A720 PMU-verified event set (phase-0 probe, 2026-12-02)
EV="cycles,instructions,branches,branch-misses,cache-references,cache-misses,L1-dcache-load-misses,L1-icache-load-misses,dTLB-load-misses,iTLB-load-misses"

BINNAME=$(app_bin "$APP")
SCENS=$(scenario_list "$APP")

mkdir -p "$OUT"

for SCEN in $SCENS; do
  FIELDS=$(scenario_fields "$SCEN")   # cwd|cores|command($BIN)
  CWD=$(echo "$FIELDS" | cut -d'|' -f1)
  CORES=$(echo "$FIELDS" | cut -d'|' -f2)
  CMDT=$(echo "$FIELDS" | cut -d'|' -f3-)  # f3 to END: regex pipes must stay in CMDT
  # host cwd -> container cwd (repo mounted at /work)
  CCWD="/work${CWD#"$RSEARCH_ROOT"}"

  for V in $VARIANTS; do
    F="$OUT/perf-stat-$APP-$SCEN-$V.csv"
    if [ -f "$F" ]; then
      echo "--- skip $APP/$V/$SCEN (exists: $F)"
      continue
    fi
    BIN="/work/artifacts/$APP/$V/$BINNAME"
    # workload streams silenced inside sh -c; perf's own report (stderr)
    # must stay uncaptured by the workload redirect — hence the subshell
    echo "--- perf-stat $APP/$SCEN/$V x$RUNS"
    echo "# app=$APP scenario=$SCEN variant=$V runs=$RUNS pin=$CORES events=$EV" > "$F"
    docker run --rm --security-opt seccomp=unconfined \
      -v "$RSEARCH_ROOT:/work" -w "$CCWD" \
      "$IMG" bash -ec "
        for i in \$(seq 1 $RUNS); do
          echo \"# run=\$i\"
          $PERF stat -x, -C $CORES -e '$EV' \
            sh -c \"taskset -c $CORES $BIN ${CMDT//\$BIN/} >/dev/null 2>&1\" \
            2>&1 >/dev/null
        done
      " >> "$F"
  done
done
echo "--- done: $(ls "$OUT"/perf-stat-$APP-*.csv 2>/dev/null | wc -l) files for $APP in $OUT"
