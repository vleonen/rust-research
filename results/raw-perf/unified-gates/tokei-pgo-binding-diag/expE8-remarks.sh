#!/usr/bin/env bash
# U7 experiment E8: -Cremark=all on the tokei use build (final crate only)
# vs the ripgrep use build. Count LLVM remarks that indicate profile
# application vs missing profile data.
set -euo pipefail
. /work/scripts/env.sh
cd /work/apps/tokei
RUSTC_BIN="$RUST_SRC/build/$RSEARCH_TARGET_TRIPLE/stage1/bin/rustc"
P="$RSEARCH_ROOT/profiles/tokei"

echo "--- tokei final crate rebuild with -Cremark=all"
touch src/main.rs
env CARGO_PROFILE_RELEASE_STRIP=none \
    RUSTC="$RUSTC_BIN" \
    RUSTFLAGS="-Cprofile-use=$P/app-clean.profdata -Cremark=all" \
  cargo build --release --bin tokei --ignore-rust-version -v \
  > /work/logs/diag-tokei-e8-remarks.log 2>&1 || true
grep -c "remark" /work/logs/diag-tokei-e8-remarks.log || echo "0 remarks"
grep -iE "profile|pgo" /work/logs/diag-tokei-e8-remarks.log | head -8
echo "--- sample remarks:"
grep "remark" /work/logs/diag-tokei-e8-remarks.log | head -6

echo "--- ripgrep final crate rebuild with -Cremark=all"
cd /work/apps/ripgrep
touch src/main.rs
PR="$RSEARCH_ROOT/profiles/ripgrep"
env CARGO_PROFILE_RELEASE_STRIP=none \
    RUSTC="$RUSTC_BIN" \
    RUSTFLAGS="-Cprofile-use=$PR/app.profdata -Cremark=all" \
  cargo build --release --bin rg --ignore-rust-version -v \
  > /work/logs/diag-ripgrep-e8-remarks.log 2>&1 || true
grep -c "remark" /work/logs/diag-ripgrep-e8-remarks.log || echo "0 remarks"
grep -iE "profile|pgo" /work/logs/diag-ripgrep-e8-remarks.log | head -8
