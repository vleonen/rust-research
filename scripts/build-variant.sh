#!/usr/bin/env bash
# Build one app in one optimization variant.
#   usage: build-variant.sh <app> <variant>
#   variants: baseline | lto | pgo | pgo-bolt | lto-pgo | bolt | lto-pgo-bolt
#
# Profile collection is instrumentation-based:
#   PGO:  -Cprofile-generate -> training -> llvm-profdata merge -> -Cprofile-use
#   BOLT: --emit-relocs link -> llvm-bolt --instrument -> training -> merge-fdata -> layout opt
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/env.sh"
. "$SCRIPT_DIR/scenarios.sh"

APP="${1:?app}"; VARIANT="${2:?variant}"
case "$VARIANT" in
  baseline|lto|pgo|pgo-bolt|lto-pgo|bolt|lto-pgo-bolt) ;;
  *) echo "unknown variant $VARIANT" >&2; exit 2;;
esac

# the plain aarch64/x86 rustc (research toolchain); used for ALL app variants
RUSTC_BIN="$RUST_SRC/build/$RSEARCH_TARGET_TRIPLE/stage1/bin/rustc"
BIN=$(app_bin "$APP")
WS="$APPS/$APP"
OUT="$ARTIFACTS/$APP/$VARIANT"
P="$PROFILES/$APP"
mkdir -p "$OUT"
cd "$WS"

# typst's link step OOMs with ld.bfd + --emit-relocs; use our ld.lld for this app
# (all typst variants use the same linker -> internally consistent comparison).
LINKER_FLAGS=""
[ "$APP" = "typst" ] && LINKER_FLAGS=" -Clink-arg=-fuse-ld=lld"

cbuild() { # $1 = RUSTFLAGS string; cargo env vars may be set as prefix assignments by the caller
  echo "--- [$APP/$VARIANT] cargo build --release (rustflags: ${1:-none})"
  # full output to a per-cell log: cbuild must never swallow cargo errors
  # (the | tail -n 3 form hid a fatal link error for two matrix runs)
  mkdir -p "$RSEARCH_ROOT/logs"
  if ! RUSTC="$RUSTC_BIN" RUSTFLAGS="${1:-}${LINKER_FLAGS}" \
      cargo build --release --bin "$BIN" --ignore-rust-version \
      > "$RSEARCH_ROOT/logs/cargo-$APP-$VARIANT.log" 2>&1; then
    echo "--- [$APP/$VARIANT] cargo build FAILED - last 40 lines of logs/cargo-$APP-$VARIANT.log:" >&2
    tail -n 40 "$RSEARCH_ROOT/logs/cargo-$APP-$VARIANT.log" >&2
    return 1
  fi
  tail -n 3 "$RSEARCH_ROOT/logs/cargo-$APP-$VARIANT.log"
  # Instrumented (-Cprofile-generate) builds must NOT reach the artifact dir:
  # a crash after this point would otherwise leave an instrumented binary that
  # 40-build-all.sh skips and 50-bench.sh measures as if it were the real
  # build (the Dec-2026 ruff incident on opi6; see results/arm64-incidents.md).
  # BOLT input builds are skipped too: their output goes to $SRC and the real
  # artifact is written by llvm-bolt afterwards; a crash in between must not
  # leave the pre-BOLT input masquerading as the "bolt" artifact.
  case "${1:-}" in
    *-Cprofile-generate=*) echo "--- [$APP/$VARIANT] instrumented build - no artifact copy"; return 0;;
  esac
  case "$VARIANT" in
    bolt|pgo-bolt|lto-pgo-bolt) echo "--- [$APP/$VARIANT] bolt input build - artifact written by llvm-bolt"; return 0;;
  esac
  cp "target/release/$BIN" "$OUT/$BIN"
}

case "$VARIANT" in
  baseline)
    cbuild ""
    ;;
  lto)
    CARGO_PROFILE_RELEASE_LTO=fat CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 cbuild ""
    ;;
  pgo|lto-pgo)
    mkdir -p "$P/raw"; rm -f "$P/raw"/*.profraw

    echo "--- [$APP/$VARIANT] instrumented build"
    if [ "$VARIANT" = lto-pgo ]; then
      CARGO_PROFILE_RELEASE_LTO=fat CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 cbuild "-Cprofile-generate=$P/raw"
    else
      cbuild "-Cprofile-generate=$P/raw"
    fi

    echo "--- [$APP/$VARIANT] training"
    env LLVM_PROFILE_FILE="$P/raw/%p-%m.profraw" "$SCRIPT_DIR/train.sh" "$APP"

    echo "--- [$APP/$VARIANT] merging profraw"
    "$LLVM_BIN/llvm-profdata" merge -o "$P/app.profdata" "$P/raw"/*.profraw

    echo "--- [$APP/$VARIANT] profile-use build"
    if [ "$VARIANT" = lto-pgo ]; then
      CARGO_PROFILE_RELEASE_LTO=fat CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 cbuild "-Cprofile-use=$P/app.profdata"
    else
      cbuild "-Cprofile-use=$P/app.profdata"
    fi
    ;;
  pgo-bolt)
    # PB probes inert: the probe is blind to non-LTO binding (its fat-LTO
    # signal was cross-crate inlining, absent in non-LTO); the pgo cells
    # prove non-LTO generate->use binds at app scale. Fat-LTO analog:
    # probe B8 / Phase 6-R. Binding is arbitrated by the app-level counter
    # gate (the build-variant caller's gate, not here).
    # See results/pgo-relocs-research.md.
    SRC="$ARTIFACTS/$APP/pgo-bolt-src"
    PB="$P/pgo-bolt"
    mkdir -p "$SRC" "$PB"
    rm -f "$PB"/*.fdata "$PB"/merged.fdata

    PRIMER_RAW="$PB/primer-raw"
    rm -rf "$PRIMER_RAW"; mkdir -p "$PRIMER_RAW"
    echo "--- [$APP/$VARIANT] primer generate build (profile binding)"
    CARGO_PROFILE_RELEASE_STRIP=none cbuild "-Cprofile-generate=$PRIMER_RAW"
    echo "--- [$APP/$VARIANT] primer training run"
    LLVM_PROFILE_FILE="$PRIMER_RAW/app-%p-%m.profraw" \
      "$SCRIPT_DIR/train.sh" "$APP"
    "$LLVM_BIN/llvm-profdata" merge -o "$PB/primer.profdata" "$PRIMER_RAW"/*.profraw
    echo "--- [$APP/$VARIANT] primer done: $PB/primer.profdata"
    # relocs ride the use pass only (carrying them in the generate pass was
    # M1's design flaw; see results/pgo-relocs-research.md)
    CARGO_PROFILE_RELEASE_STRIP=none \
      cbuild "-Clink-arg=-Wl,--emit-relocs -Cprofile-use=$PB/primer.profdata"
    cp "target/release/$BIN" "$SRC/$BIN"

    echo "--- [$APP/$VARIANT] bolt instrument"
    "$LLVM_BIN/llvm-bolt" "$SRC/$BIN" -o "$SRC/$BIN.boltinst" \
      --instrument --instrumentation-file "$PB/train" \
      --instrumentation-file-append-pid 2>&1 | tail -n 3

    echo "--- [$APP/$VARIANT] training (instrumented)"
    "$SCRIPT_DIR/train.sh" "$APP" "$SRC/$BIN.boltinst" 10

    echo "--- [$APP/$VARIANT] merging fdata"
    "$LLVM_BIN/merge-fdata" "$PB"/train*.fdata > "$PB/merged.fdata"

    echo "--- [$APP/$VARIANT] bolt optimize"
    "$LLVM_BIN/llvm-bolt" "$SRC/$BIN" -o "$OUT/$BIN" \
      --data "$PB/merged.fdata" \
      --reorder-blocks=ext-tsp \
      --reorder-functions=hfsort+ \
      --split-functions=3 2>&1 | tail -n 5
    rm -f "$SRC/$BIN.boltinst"
    ;;
  bolt|lto-pgo-bolt)
    SRC="$ARTIFACTS/$APP/bolt-src"
    mkdir -p "$SRC" "$P/bolt"
    rm -f "$P/bolt"/*.fdata "$P/bolt/merged.fdata"

    if [ "$VARIANT" = bolt ]; then
      CARGO_PROFILE_RELEASE_STRIP=none cbuild "-Clink-arg=-Wl,--emit-relocs"
    else
      # single-shot -Cprofile-use binds INERTLY on fresh deps in fat-LTO
      # builds: the profile loads silently but codegen stays lto-class.
      # Toolchain-wide, not aarch64-only (x86_64 bz-vl container; probe E8),
      # so the primer recipe below runs unconditionally. A primer generate
      # build in the same target dir re-enables binding
      # (probe B8: -27.8% executed instructions, pgo-class) — see
      # results/pgo-relocs-research.md. Relocs are NOT carried in the primer
      # pass (arm64 linker limitation); they are final-link-only and ride
      # the use pass freely (probe B2/B8).
      PRIMER_RAW="$P/bolt/primer-raw"
      rm -rf "$PRIMER_RAW"; mkdir -p "$PRIMER_RAW"
      echo "--- [$APP/$VARIANT] primer generate build (profile binding)"
      CARGO_PROFILE_RELEASE_STRIP=none CARGO_PROFILE_RELEASE_LTO=fat CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 \
        cbuild "-Cprofile-generate=$PRIMER_RAW"
      echo "--- [$APP/$VARIANT] primer training run"
      LLVM_PROFILE_FILE="$PRIMER_RAW/app-%p-%m.profraw" \
        "$SCRIPT_DIR/train.sh" "$APP"
      "$LLVM_BIN/llvm-profdata" merge -o "$P/bolt/primer.profdata" "$PRIMER_RAW"/*.profraw
      echo "--- [$APP/$VARIANT] primer done: $P/bolt/primer.profdata"
      CARGO_PROFILE_RELEASE_STRIP=none CARGO_PROFILE_RELEASE_LTO=fat CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 \
        cbuild "-Clink-arg=-Wl,--emit-relocs -Cprofile-use=$P/bolt/primer.profdata"
    fi
    cp "target/release/$BIN" "$SRC/$BIN"

    echo "--- [$APP/$VARIANT] bolt instrument"
    "$LLVM_BIN/llvm-bolt" "$SRC/$BIN" -o "$SRC/$BIN.boltinst" \
      --instrument --instrumentation-file "$P/bolt/train" \
      --instrumentation-file-append-pid 2>&1 | tail -n 3

    echo "--- [$APP/$VARIANT] training (instrumented)"
    "$SCRIPT_DIR/train.sh" "$APP" "$SRC/$BIN.boltinst" 10

    echo "--- [$APP/$VARIANT] merging fdata"
    "$LLVM_BIN/merge-fdata" "$P/bolt"/train*.fdata > "$P/bolt/merged.fdata"

    echo "--- [$APP/$VARIANT] bolt optimize"
    "$LLVM_BIN/llvm-bolt" "$SRC/$BIN" -o "$OUT/$BIN" \
      --data "$P/bolt/merged.fdata" \
      --reorder-blocks=ext-tsp \
      --reorder-functions=hfsort+ \
      --split-functions=3 2>&1 | tail -n 5
    rm -f "$SRC/$BIN.boltinst"
    ;;
esac

# sanity check
"$OUT/$BIN" --version >/dev/null
echo "--- [$APP/$VARIANT] done: $OUT/$BIN ($(du -h "$OUT/$BIN" | cut -f1))"
