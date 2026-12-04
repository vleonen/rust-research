#!/usr/bin/env bash
# U7 experiment E1: PLAIN tokei release build today (no profile flags, no
# unified link args, bfd linker, STRIP=none). Discriminates:
#   .text ~0x227188 / ~69.4G instr -> -Cprofile-use is a silent no-op today
#   .text ~0x21c4d8 / ~66.5G instr -> -Cprofile-use actively degrades codegen
set -euo pipefail
. /work/scripts/env.sh
cd /work/apps/tokei
RUSTC_BIN="$RUST_SRC/build/$RSEARCH_TARGET_TRIPLE/stage1/bin/rustc"
echo "--- plain release build (no profile flags)"
env CARGO_PROFILE_RELEASE_STRIP=none \
    RUSTC="$RUSTC_BIN" RUSTFLAGS="" \
  cargo build --release --bin tokei --ignore-rust-version 2>&1 | tail -2
cp target/release/tokei /work/logs/diag-tokei-plain-tokei
sha256sum /work/logs/diag-tokei-plain-tokei
readelf -SW target/release/tokei | awk '$2==".text"{print "expE1 .text: 0x"$6}'
