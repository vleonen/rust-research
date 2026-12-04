#!/usr/bin/env bash
# U7 experiment E10: extract cargo's exact final-crate (tokei) rustc line
# from the lto-pgo use build (deps stay Fresh; only the bin crate rebuilds).
set -euo pipefail
. /work/scripts/env.sh
cd /work/apps/tokei
RUSTC_BIN="$RUST_SRC/build/$RSEARCH_TARGET_TRIPLE/stage1/bin/rustc"
P="$RSEARCH_ROOT/profiles/tokei"
touch src/main.rs
CARGO_PROFILE_RELEASE_LTO=fat CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 \
CARGO_PROFILE_RELEASE_STRIP=none \
env RUSTC="$RUSTC_BIN" \
    RUSTFLAGS="-Cprofile-use=$P/app.profdata -Clink-arg=-B$LLVM_BIN -Clink-arg=-fuse-ld=lld -Clink-arg=-Wl,--emit-relocs" \
  cargo build --release --bin tokei --ignore-rust-version -v 2>&1 \
  | grep -E 'Running.*crate-name tokei' | head -1 > /work/logs/diag-tokei-bin-line.txt
echo "--- bin-crate rustc line captured: $(wc -l < /work/logs/diag-tokei-bin-line.txt) line(s)"
sed 's/.*rustc/rustc/' /work/logs/diag-tokei-bin-line.txt | tr ' ' '\n' \
  | grep -E '^-C|^--edition|^--emit|^--crate-type' | head -14
