#!/usr/bin/env bash
# Phase 6b: BOLT the PGO'd rustc (librustc_driver carries the compiler code).
#   instrument -> short training (compile ripgrep + tokei) -> merge -> optimize
# Registers the result as "research-pgo-bolt" (keeps "research-pgo" intact).
set -euo pipefail
. "$(dirname "$0")/env.sh"

STAGE2="$RUST_SRC/build/host/stage2"
STAGE2_BOLT="$RUST_SRC/build/host/stage2-bolt"
BPROF="$PROFILES/rustc-bolt"
DRIVER=$(ls "$STAGE2"/lib/librustc_driver-*.so | head -n 1)
mkdir -p "$BPROF"

if [ ! -d "$STAGE2_BOLT" ]; then
  echo "=== Copying stage2 -> stage2-bolt"
  cp -r "$STAGE2" "$STAGE2_BOLT.tmp" && mv "$STAGE2_BOLT.tmp" "$STAGE2_BOLT"
fi
BDRIVER=$(ls "$STAGE2_BOLT"/lib/librustc_driver-*.so | head -n 1)

echo "=== BOLT-instrumenting $BDRIVER"
"$LLVM_BIN/llvm-bolt" "$DRIVER" -o "$BDRIVER.tmp" \
  --instrument --instrumentation-file "$BPROF/train" \
  --instrumentation-file-append-pid 2>&1 | tail -n 2
mv "$BDRIVER.tmp" "$BDRIVER"

echo "=== Training (compile ripgrep + tokei with instrumented rustc)"
rustup toolchain uninstall research-pgo-bolt >/dev/null 2>&1 || true
rustup toolchain link research-pgo-bolt "$STAGE2_BOLT"
rm -f "$BPROF"/train*.fdata
for APP in ripgrep tokei; do
  cd "$APPS/$APP"
  rm -rf target
  RUSTUP_TOOLCHAIN=research-pgo-bolt cargo build --release --ignore-rust-version 2>&1 | tail -n 1
done

echo "=== Merging fdata"
"$LLVM_BIN/merge-fdata" "$BPROF"/train*.fdata > "$BPROF/merged.fdata"

echo "=== BOLT optimize driver"
mv "$BDRIVER" "$BDRIVER.prebolt"
"$LLVM_BIN/llvm-bolt" "$BDRIVER.prebolt" -o "$BDRIVER" \
  --data "$BPROF/merged.fdata" \
  --reorder-blocks=ext-tsp \
  --reorder-functions=hfsort+ \
  --split-functions=3 2>&1 | tail -n 3

echo "=== Validate"
cd /tmp/opencode/hw && RUSTUP_TOOLCHAIN=research-pgo-bolt cargo build --release 2>&1 | tail -n 1 && ./target/release/hw
rustup toolchain list | grep research
echo "BOLT rustc complete: toolchain research-pgo-bolt"
