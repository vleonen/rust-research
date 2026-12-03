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
# OUTDIR=<dir> overrides the output dir (default: results/raw-perf).
# TAG=<token> appends -<token> to every output filename:
#   perf-stat-<app>-<scen>-<variant>-<TAG>.csv
# (convention: keeps override-run artifacts separate from the default set;
# token must be filename-safe — no whitespace, no '/'. Skip-existing compares
# the tagged name, so a tagged run never collides with untagged files.)
# STATMODE=task switches the event set to
#   task-clock,context-switches,cpu-migrations,page-faults,instructions
# (scheduler counters, no PMU). Every task-mode run's CSV must contain the
# task-clock row (third comma-field exactly task-clock) or the whole cell
# aborts — this host's perf 6.6 emits no duration_time row, event rows only.
# EV=... overrides the event set directly
# (STATMODE=task wins over EV).
set -euo pipefail
. "$(dirname "$0")/env.sh"
. "$(dirname "$0")/scenarios.sh"

APP="${1:-tokei}"
RUNS="${RUNS:-10}"
PERF="/usr/sbin/perf"
IMG="${IMAGE:-rust-research-env:aarch64-v1.2}"
OUT="${OUTDIR:-$RESULTS/raw-perf}"
VARIANTS="${VARIANTS:-baseline lto pgo lto-pgo bolt lto-pgo-bolt}"
# A720 PMU-verified event set (phase-0 probe, 2026-12-02)
EV="${EV:-cycles,instructions,branches,branch-misses,cache-references,cache-misses,L1-dcache-load-misses,L1-icache-load-misses,dTLB-load-misses,iTLB-load-misses}"
# STATMODE=task: scheduler-counterset instead of the PMU set above.
STATMODE="${STATMODE:-}"
case "$STATMODE" in
  "") ;;
  task) EV="task-clock,context-switches,cpu-migrations,page-faults,instructions";;
  *) echo "usage: STATMODE=task (got: \"$STATMODE\")" >&2; exit 2;;
esac
# TAG: filename suffix (empty = legacy untagged names)
TAG="${TAG:-}"
case "$TAG" in
  "") ;;
  *[[:space:]=/]*) echo "usage: TAG must be a filename-safe token (got: \"$TAG\")" >&2; exit 2;;
esac
TAGSUF=""
if [ -n "$TAG" ]; then TAGSUF="-$TAG"; fi

# TAG alias guard: the tagged stem <variant>-<TAG> must not equal a real
# variant name (the full registry below, incl. the -src study cells) —
# TAG=src with VARIANTS="pgo-bolt" would write the pgo-bolt-src artifact
# name and overwrite that variant's untagged CSV.
if [ -n "$TAG" ]; then
  for V in $VARIANTS; do
    for W in baseline lto pgo lto-pgo bolt bolt-src pgo-bolt pgo-bolt-src lto-pgo-bolt; do
      if [ "$V$TAGSUF" = "$W" ]; then
        echo "usage: TAG=\"$TAG\" collides: variant $V + TAG writes the $W artifact name (perf-stat-<app>-<scen>-$W.csv)" >&2
        exit 2
      fi
    done
  done
fi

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
    F="$OUT/perf-stat-$APP-$SCEN-$V$TAGSUF.csv"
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
          if [ \"$STATMODE\" = \"task\" ]; then
            POUT=\$($PERF stat -x, -C $CORES -e '$EV' \
              sh -c \"taskset -c $CORES $BIN ${CMDT//\$BIN/} >/dev/null 2>&1\" \
              2>&1 >/dev/null)
            printf '%s\\n' \"\$POUT\"
            if ! printf '%s\\n' \"\$POUT\" | awk -F, '\$3==\"task-clock\" { f=1 } END { exit !f }'; then
              echo \"perf-stat $APP/$SCEN/$V run=\$i: task-clock row missing - aborting\" >&2
              exit 1
            fi
          else
            $PERF stat -x, -C $CORES -e '$EV' \
              sh -c \"taskset -c $CORES $BIN ${CMDT//\$BIN/} >/dev/null 2>&1\" \
              2>&1 >/dev/null
          fi
        done
      " >> "$F"
  done
done
echo "--- done: $(ls "$OUT"/perf-stat-$APP-*.csv 2>/dev/null | wc -l) files for $APP in $OUT"
