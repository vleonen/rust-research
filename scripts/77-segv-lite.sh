#!/usr/bin/env bash
# Phase S3b: test whether skipping cold-function processing (--lite) or using
# the full-debuginfo instrumented driver fixes the driver corruption.
set -euo pipefail
. "$(dirname "$0")/env.sh"

STAGE2="$RUST_SRC/build/host/stage2"
STAGE2B="$RUST_SRC/build/host/stage2-bolt"
BPROF="$PROFILES/rustc-bolt"
export PATH="$LLVM_BIN:$PATH"
DRIVER="$STAGE2/lib/librustc_driver-745f9a6bd7b38c20.so"
[ -f "$DRIVER" ] || DRIVER=$(ls "$STAGE2"/lib/librustc_driver-*.so | head -n 1)
BASENAME=$(basename "$DRIVER")
RS=$(ls /home/vleonen/.cargo/registry/src/index.crates.io-*/memchr-2.8.3/src/lib.rs | head -n 1)

memchr_test() { # $1 = label ; assumes driver installed in STAGE2B/lib
  rustup toolchain uninstall research-pgo-bolt >/dev/null 2>&1 || true
  rustup toolchain link research-pgo-bolt "$STAGE2B"
  mkdir -p "/tmp/opencode/sv-$1"
  set +e
  RUSTUP_TOOLCHAIN=research-pgo-bolt rustc --edition=2021 --crate-type lib \
    --crate-name memchr "$RS" -C opt-level=3 -C embed-bitcode=no -C debuginfo=1 \
    -o "/tmp/opencode/sv-$1/libmemchr.rlib" > "/tmp/opencode/sv-$1.log" 2>&1
  local e=$?
  set -e
  if [ $e -eq 0 ]; then
    echo "TEST $1: memchr PASS"
  else
    echo "TEST $1: memchr FAIL (exit $e) $(grep -oE 'LLVM ERROR:.*|signal: [0-9]+' "/tmp/opencode/sv-$1.log" | head -n 1)"
  fi
}

# --- Test A: full-debuginfo instrumented driver (no objcopy) -----------------
echo "=== Test A: full-debuginfo instrumented driver"
if [ ! -d "$STAGE2B-full" ]; then
  cp -r "$STAGE2" "$STAGE2B-full.tmp" && mv "$STAGE2B-full.tmp" "$STAGE2B-full"
fi
cp /tmp/opencode/driver-full.inst "$STAGE2B-full/lib/$BASENAME"
STAGE2B="$STAGE2B-full" memchr_test A-fulldebug

# --- Test B: --lite pure rewrite (no instrumentation) ------------------------
STAGE2B="$RUST_SRC/build/host/stage2-bolt"
echo "=== Test B: --lite pure rewrite"
objcopy --strip-debug --keep-file-symbols "$DRIVER" "$BDRIVER"
llvm-bolt "$BDRIVER" -o "$BDRIVER.literw" --lite \
  --reorder-blocks=none --reorder-functions=none \
  > /tmp/opencode/lite-rw.log 2>&1
echo "lite rewrite exit: $?"
mv "$BDRIVER.literw" "$BDRIVER"
memchr_test B-lite-rw

# --- Test C: --lite + instrumentation ----------------------------------------
echo "=== Test C: --lite + instrument"
objcopy --strip-debug --keep-file-symbols "$DRIVER" "$BDRIVER"
set +e
LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libjemalloc.so.2 \
  llvm-bolt "$BDRIVER" -o "$BDRIVER.inst" --lite \
  --instrument --instrumentation-file "$BPROF/lite" \
  --instrumentation-file-append-pid > /tmp/opencode/lite-inst.log 2>&1
local_e=$?
set -e
if [ $local_e -ne 0 ]; then
  echo "  --lite instrument FAILED (exit $local_e)"; tail -n 2 /tmp/opencode/lite-inst.log
else
  mv "$BDRIVER.inst" "$BDRIVER"
  memchr_test C-lite-instrument
fi
echo "=== all tests complete"
