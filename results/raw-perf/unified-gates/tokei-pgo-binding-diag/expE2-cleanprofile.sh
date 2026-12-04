#!/usr/bin/env bash
# U7 experiment E2: merge ONLY the 5 training profraws (exclude the stray
# default_* profraws that cargo emits from instrumented build
# scripts/proc-macros), then a use build against the CLEAN profile.
#   binds (ratio ~0.74)  -> the glob-merged profile (with strays) poisons
#                           LLVM's profile loader
#   inert (ratio ~1.044) -> hash matching itself is broken today
set -euo pipefail
. /work/scripts/env.sh
cd /work/apps/tokei
RUSTC_BIN="$RUST_SRC/build/$RSEARCH_TARGET_TRIPLE/stage1/bin/rustc"
P="$RSEARCH_ROOT/profiles/tokei"

echo "--- clean merge (only %p-%m training files)"
"$LLVM_BIN/llvm-profdata" merge -o "$P/app-clean.profdata" \
  $(ls "$P"/raw/*-*_*.profraw | grep -v '/default_' ) || true
ls -la "$P/app-clean.profdata"
"$LLVM_BIN/llvm-profdata" show --topn 3 "$P/app-clean.profdata" 2>&1 | head -6

echo "--- use build against CLEAN profile"
env CARGO_PROFILE_RELEASE_STRIP=none \
    RUSTC="$RUSTC_BIN" \
    RUSTFLAGS="-Cprofile-use=$P/app-clean.profdata" \
  cargo build --release --bin tokei --ignore-rust-version 2>&1 | tail -2
cp target/release/tokei /work/logs/diag-tokei-cleanprofile-tokei
sha256sum /work/logs/diag-tokei-cleanprofile-tokei
readelf -SW target/release/tokei | awk '$2==".text"{print "expE2 .text: 0x"$6}'
