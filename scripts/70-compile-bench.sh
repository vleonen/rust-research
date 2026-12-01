#!/usr/bin/env bash
# Phase 6 measurement: compiler wall-time on clean app builds,
# comparing research-base vs research-pgo vs research-pgo-bolt toolchains.
set -euo pipefail
. "$(dirname "$0")/env.sh"
. "$(dirname "$0")/scenarios.sh"

RUNS="${RUNS:-2}"
mkdir -p "$RESULTS"

for APP in $(cut -d: -f1 "$(dirname "$0")/apps.conf" | grep -v '^#'); do
  BIN_NAME=$(app_bin "$APP")
  for TC in research-base research-pgo research-pgo-bolt; do
    rustup run "$TC" rustc --version >/dev/null 2>&1 || { echo "skip $TC (broken/missing)"; continue; }
    JSON="$RESULTS/raw/compile-$APP-$TC.json"
    [ -f "$JSON" ] && { echo "skip $JSON"; continue; }
    echo "=== compile-bench $APP with $TC"
    (cd "$APPS/$APP" && hyperfine \
        -S \
        -r "$RUNS" --style basic \
        --prepare "rm -rf target" \
        --export-json "$JSON" \
        "RUSTUP_TOOLCHAIN=$TC cargo build --release --bin $BIN_NAME --ignore-rust-version")
  done
done
python3 "$(dirname "$0")/71-compile-report.py"
