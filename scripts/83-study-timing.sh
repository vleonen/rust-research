#!/usr/bin/env bash
# study-timing: targeted hyperfine cells for ad-hoc variant comparisons
# (e.g. the tokei pgo vs pgo-bolt-src vs pgo-bolt regression study).
# Usage: OUTDIR=<dir> scripts/83-study-timing.sh <app> <variants...>
#   e.g. OUTDIR=results/raw-perf/study scripts/83-study-timing.sh tokei pgo pgo-bolt-src pgo-bolt
# OUTDIR is MANDATORY (exit 2 if unset): there is deliberately no default, so
# the study can never write into results/raw or the shared default dirs by
# accident. Pointing OUTDIR at results/raw (or under it) hard-fails —
# 61 Gate 1 expects exactly 33 files there. OUTDIR is resolved to an
# absolute path before any cd, so relative paths land where they pointed
# on invocation.
# Runs hyperfine exactly like 50-bench.sh per app/scenario/variant, with
# one difference: -src variants are legal study cells here (pgo-bolt-src is
# NOT skipped). WARMUP/RUNS env overrides (defaults 2/30).
# Files: <OUTDIR>/study-timing-<app>-<scenario>-<variant>.json,
# skip-existing per file. A hyperfine failure removes the partial JSON and
# exits 1. A missing variant binary aborts (study cells must not silently
# vanish from the grid, unlike 50-bench.sh's dir-driven iteration).
set -euo pipefail
. "$(dirname "$0")/env.sh"
. "$(dirname "$0")/scenarios.sh"

APP="${1:?usage: OUTDIR=<dir> scripts/83-study-timing.sh <app> <variants...> (OUTDIR mandatory)}"
shift
if [ "$#" -lt 1 ]; then
  echo "usage: OUTDIR=<dir> scripts/83-study-timing.sh <app> <variants...> (at least one variant)" >&2
  exit 2
fi
if [ -z "${OUTDIR:-}" ]; then
  echo "usage: OUTDIR=<dir> is mandatory (refusing to guess an output dir)" >&2
  exit 2
fi

# hard guard: never write into results/raw or under it. The check must run
# before mkdir (OUTDIR may not exist yet), so canonicalize by walking up to
# the first existing ancestor and prepending the non-existing tail — the
# old `cd "$OUTDIR" 2>/dev/null || echo "$OUTDIR"` fallback left relative
# paths unresolved, so OUTDIR=results/raw/study passed the prefix check and
# mkdir then created it under results/raw.
RAW_CANON=$(cd "$RESULTS/raw" 2>/dev/null && pwd -P || printf '%s' "$RESULTS/raw")
OUT_TAIL=""
OUT_WALK="$OUTDIR"
while [ ! -d "$OUT_WALK" ]; do
  OUT_TAIL="/$(basename "$OUT_WALK")$OUT_TAIL"
  OUT_WALK=$(dirname "$OUT_WALK")
done
OUT_CANON="$(cd "$OUT_WALK" && pwd -P)$OUT_TAIL"
case "$OUT_CANON" in
  "$RAW_CANON"|"$RAW_CANON"/*)
    echo "refusing OUTDIR=$OUTDIR: resolves into $RESULTS/raw (61 Gate 1 expects exactly 33 files there)" >&2
    exit 2;;
esac
OUTDIR="$OUT_CANON"   # absolute from here on: the per-scenario cd must not move it
mkdir -p "$OUTDIR"

RUNS="${RUNS:-30}"
WARMUP="${WARMUP:-2}"

BINNAME=$(app_bin "$APP")

for V in "$@"; do
  BIN="$ARTIFACTS/$APP/$V/$BINNAME"
  if [ ! -x "$BIN" ]; then
    echo "83-study-timing: missing binary for $APP/$V: $BIN" >&2
    exit 1
  fi
  for SCN in $(scenario_list "$APP"); do
    IFS='|' read -r CWD CORES CMD_TPL <<< "$(scenario_fields "$SCN")"
    JSON="$OUTDIR/study-timing-$APP-$SCN-$V.json"
    [ -f "$JSON" ] && { echo "skip $JSON (exists)"; continue; }
    echo "=== study $APP/$V/$SCN"
    # expand $BIN in the template before invoking hyperfine (hyperfine 2.0
    # direct-execs metachar-free commands without a shell)
    CMD=${CMD_TPL//\$BIN/$BIN}
    if ! (cd "$CWD" && taskset -c "$CORES" hyperfine \
        -S \
        -w "$WARMUP" -r "$RUNS" --style basic \
        --export-json "$JSON" \
        "$CMD"); then
      rm -f "$JSON"
      echo "study bench failed for $APP/$V/$SCN" >&2
      exit 1
    fi
  done
done
echo "study timing complete: $OUTDIR"
