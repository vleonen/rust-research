#!/usr/bin/env bash
# U7 experiment C: replay the OLD-generation tokei/pgo recipe end-to-end in a
# CLEAN target dir (mv the current target aside first). Old-exact flags:
#   generate: RUSTFLAGS="-Cprofile-generate=$P/raw"
#   train:    LLVM_PROFILE_FILE=$P/raw/%p-%m.profraw train.sh tokei  (5 reps)
#   merge:    llvm-profdata merge -o $P/app.profdata $P/raw/*.profraw
#   use:      RUSTFLAGS="-Cprofile-use=$P/app.profdata", STRIP=none env
# Binary copied to logs/diag-tokei-pgo-clean-tokei for measurement.
set -euo pipefail
. /work/scripts/env.sh
cd /work/apps/tokei

if [ -d target ]; then
  echo "--- moving existing target aside: target -> target.u7-preexpC"
  rm -rf target.u7-preexpC
  mv target target.u7-preexpC
fi

RUSTC_BIN="$RUST_SRC/build/$RSEARCH_TARGET_TRIPLE/stage1/bin/rustc"
P="$RSEARCH_ROOT/profiles/tokei"

echo "--- [expC] generate build"
mkdir -p "$P/raw"; rm -f "$P/raw"/*.profraw
env RUSTC="$RUSTC_BIN" RUSTFLAGS="-Cprofile-generate=$P/raw" \
  cargo build --release --bin tokei --ignore-rust-version 2>&1 | tail -2

echo "--- [expC] training x5"
env LLVM_PROFILE_FILE="$P/raw/%p-%m.profraw" /work/scripts/train.sh tokei

echo "--- [expC] merging profraw"
"$LLVM_BIN/llvm-profdata" merge -o "$P/app-expC.profdata" "$P/raw"/*.profraw
ls -la "$P/app-expC.profdata"

echo "--- [expC] use build (old-exact flags)"
env CARGO_PROFILE_RELEASE_STRIP=none \
    RUSTC="$RUSTC_BIN" \
    RUSTFLAGS="-Cprofile-use=$P/app-expC.profdata" \
  cargo build --release --bin tokei --ignore-rust-version 2>&1 | tail -2

cp target/release/tokei /work/logs/diag-tokei-pgo-clean-tokei
sha256sum /work/logs/diag-tokei-pgo-clean-tokei
readelf -SW target/release/tokei | awk '$2==".text"{print "expC .text: 0x"$6}'
