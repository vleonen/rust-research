#!/usr/bin/env bash
# Benchmark every artifact: app x variant x scenario via hyperfine.
# Cell admission (unified build generation, 2026-12-04): pgo/lto-pgo cells
# require a binding.pass stamp (86) and BOLT cells require parity.pass (87);
# the stamp's recorded sha256 must match the artifact being timed. Refusals
# are loud skips, never silent, and never measured.
set -euo pipefail
. "$(dirname "$0")/env.sh"
. "$(dirname "$0")/scenarios.sh"
. "$(dirname "$0")/gate-lib.sh"

RUNS="${RUNS:-30}"
WARMUP="${WARMUP:-2}"
mkdir -p "$RESULTS/raw" /tmp/opencode

VARIANTS=(baseline lto pgo pgo-bolt lto-pgo bolt lto-pgo-bolt)

for APP in $(cut -d: -f1 "$(dirname "$0")/apps.conf" | grep -v '^#'); do
  BIN_NAME=$(app_bin "$APP")
  for SCN in $(scenario_list "$APP"); do
    IFS='|' read -r CWD CORES CMD_TPL <<< "$(scenario_fields "$SCN")"
    for V in "${VARIANTS[@]}"; do
      ART="$ARTIFACTS/$APP/$V"
      EXE="$ART/$BIN_NAME"
      JSON="$RESULTS/raw/$APP-$V-$SCN.json"
      [ -f "$JSON" ] && { echo "skip $JSON (exists)"; continue; }
      if [ ! -x "$EXE" ]; then
        echo "SKIP $APP/$V/$SCN: no artifact at $EXE (not built)"
        continue
      fi
      # gate-stamp admission: refuse unstamped or stale-stamped cells
      STAMP=""; KIND=""
      case "$V" in
        baseline|lto) ;;
        pgo|lto-pgo) STAMP="$PROFILES/$APP/$V/binding.pass"; KIND=binding ;;
        *) STAMP="$PROFILES/$APP/$V/parity.pass"; KIND=parity ;;
      esac
      if [ -n "${STAMP:-}" ]; then
        if [ ! -f "$STAMP" ]; then
          echo "REFUSE $APP/$V/$SCN: missing $KIND stamp at $STAMP - run scripts/8[67]-* gate first (cell is NOT measured)"
          continue
        fi
        STAMP_SHA=$(gate_stamp_field "$STAMP" ARTIFACT_SHA256)
        ART_SHA=$(gate_sha "$EXE")
        if [ "$STAMP_SHA" != "$ART_SHA" ]; then
          echo "REFUSE $APP/$V/$SCN: $KIND stamp sha256 ($STAMP_SHA) does not match artifact ($ART_SHA) - re-run the gate (cell is NOT measured)"
          continue
        fi
      fi
      echo "=== bench $APP/$V/$SCN"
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
