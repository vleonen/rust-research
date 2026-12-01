#!/usr/bin/env bash
# Run training workloads (used for PGO profraw collection and BOLT fdata).
#   usage: train.sh <app> [binary] [reps]
# binary defaults to the just-built instrumented binary in apps/<app>/target/release.
set -euo pipefail
. "$(dirname "$0")/env.sh"
. "$(dirname "$0")/scenarios.sh"

APP="${1:?app}"
BIN_PATH="${2:-$APPS/$APP/target/release/$(app_bin "$APP")}"
REPS="${3:-5}"

for SCN in $(scenario_list "$APP"); do
  IFS='|' read -r CWD CORES CMD <<< "$(scenario_fields "$SCN")"
  echo "    train[$SCN] x$REPS (cpus $CORES)"
  export BIN="$BIN_PATH"
  bash -c "set -e; cd '$CWD'; for i in \$(seq $REPS); do taskset -c '$CORES' $CMD > /dev/null 2>&1; done"
done
