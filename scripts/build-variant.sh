#!/usr/bin/env bash
# Build one app in one optimization variant.
#   usage: build-variant.sh <app> <variant>
#   variants: baseline | lto | pgo | lto-pgo | bolt | lto-pgo-bolt
#
# Profile collection is instrumentation-based:
#   PGO:  -Cprofile-generate -> training -> llvm-profdata merge -> -Cprofile-use
#   BOLT: --emit-relocs link -> llvm-bolt --instrument -> training -> merge-fdata -> layout opt
set -euo pipefail
. "$(dirname "$0")/env.sh"
. "$(dirname "$0")/scenarios.sh"

APP="${1:?app}"; VARIANT="${2:?variant}"
case "$VARIANT" in
  baseline|lto|pgo|lto-pgo|bolt|lto-pgo-bolt) ;;
  *) echo "unknown variant $VARIANT" >&2; exit 2;;
esac

# the plain aarch64/x86 rustc (research toolchain); used for ALL app variants
RUSTC_BIN="$RUST_SRC/build/$RSEARCH_TARGET_TRIPLE/stage1/bin/rustc"
# the plain aarch64 rustc (research toolchain); used for ALL app variants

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
  RUSTC="$RUSTC_BIN" RUSTFLAGS="${1:-}${LINKER_FLAGS}" \
    cargo build --release --bin "$BIN" --ignore-rust-version 2>&1 | tail -n 3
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
    env LLVM_PROFILE_FILE="$P/raw/%p-%m.profraw" "$(dirname "$0")/train.sh" "$APP"

    echo "--- [$APP/$VARIANT] merging profraw"
    "$LLVM_BIN/llvm-profdata" merge -o "$P/app.profdata" "$P/raw"/*.profraw

    echo "--- [$APP/$VARIANT] profile-use build"
    if [ "$VARIANT" = lto-pgo ]; then
      CARGO_PROFILE_RELEASE_LTO=fat CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 cbuild "-Cprofile-use=$P/app.profdata"
    else
      cbuild "-Cprofile-use=$P/app.profdata"
    fi
    ;;
  bolt|lto-pgo-bolt)
    SRC="$ARTIFACTS/$APP/bolt-src"
    mkdir -p "$SRC" "$P/bolt"
    rm -f "$P/bolt"/*.fdata "$P/bolt/merged.fdata"

    if [ "$VARIANT" = bolt ]; then
      CARGO_PROFILE_RELEASE_STRIP=none cbuild "-Clink-arg=-Wl,--emit-relocs"
    else
      CARGO_PROFILE_RELEASE_STRIP=none CARGO_PROFILE_RELEASE_LTO=fat CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 \
        cbuild "-Clink-arg=-Wl,--emit-relocs -Cprofile-use=$P/app.profdata"
    fi
    cp "target/release/$BIN" "$SRC/$BIN"

    echo "--- [$APP/$VARIANT] bolt instrument"
    "$LLVM_BIN/llvm-bolt" "$SRC/$BIN" -o "$SRC/$BIN.boltinst" \
      --instrument --instrumentation-file "$P/bolt/train" \
      --instrumentation-file-append-pid 2>&1 | tail -n 3

    echo "--- [$APP/$VARIANT] training (instrumented)"
    "$(dirname "$0")/train.sh" "$APP" "$SRC/$BIN.boltinst" 10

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
