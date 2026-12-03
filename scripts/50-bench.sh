#!/usr/bin/env bash
# Benchmark every artifact: app x variant x scenario via hyperfine.
set -euo pipefail
. "$(dirname "$0")/env.sh"
. "$(dirname "$0")/scenarios.sh"

RUNS="${RUNS:-30}"
WARMUP="${WARMUP:-2}"
mkdir -p "$RESULTS/raw" /tmp/opencode

for APP in $(cut -d: -f1 "$(dirname "$0")/apps.conf" | grep -v '^#'); do
  BIN_NAME=$(app_bin "$APP")
  for SCN in $(scenario_list "$APP"); do
    IFS='|' read -r CWD CORES CMD_TPL <<< "$(scenario_fields "$SCN")"
    for ART in "$ARTIFACTS/$APP"/*/; do
      VARIANT=$(basename "$ART")
      [ "$VARIANT" = "bolt-src" ] && continue
      [ "$VARIANT" = "pgo-bolt-src" ] && continue
      EXE="$ART/$BIN_NAME"
      [ -x "$EXE" ] || continue
      JSON="$RESULTS/raw/$APP-$VARIANT-$SCN.json"
      [ -f "$JSON" ] && { echo "skip $JSON (exists)"; continue; }
      echo "=== bench $APP/$VARIANT/$SCN"
      # expand $BIN in the template before invoking hyperfine (hyperfine 2.0
      # direct-execs metachar-free commands without a shell)
      CMD=${CMD_TPL//\$BIN/$EXE}
      (cd "$CWD" && taskset -c "$CORES" hyperfine \
          -S \
          -w "$WARMUP" -r "$RUNS" --style basic \
          --export-json "$JSON" \
          "$CMD")
    done
  done
done
echo "benchmarking complete"
