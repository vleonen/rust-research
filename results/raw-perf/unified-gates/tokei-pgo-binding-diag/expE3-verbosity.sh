#!/usr/bin/env bash
# U7 experiment E3: use build with LLVM profile-verbosity=verbose so LLVM
# prints every hash-mismatch warning. If mismatches print, the recorded vs
# expected hashes can be compared directly and the asymmetry localized.
set -euo pipefail
. /work/scripts/env.sh
cd /work/apps/tokei
RUSTC_BIN="$RUST_SRC/build/$RSEARCH_TARGET_TRIPLE/stage1/bin/rustc"
P="$RSEARCH_ROOT/profiles/tokei"
echo "--- use build with -Cllvm-args=-profile-verbosity=verbose (clean profile)"
env CARGO_PROFILE_RELEASE_STRIP=none \
    RUSTC="$RUSTC_BIN" \
    RUSTFLAGS="-Cprofile-use=$P/app-clean.profdata -Cllvm-args=-profile-verbosity=verbose" \
  cargo build --release --bin tokei --ignore-rust-version 2>&1 \
  | tee /work/logs/diag-tokei-e3-verbose.log \
  | grep -iE 'profile|hash|mismatch|warning: \(|not found' | head -30
echo "--- total mismatch-ish lines:"
grep -ciE 'not found|mismatch|stale' /work/logs/diag-tokei-e3-verbose.log || true
readelf -SW target/release/tokei | awk '$2==".text"{print "expE3 .text: 0x"$6}'
