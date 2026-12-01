#!/usr/bin/env bash
# Phase S3: BOLT flag-variant test for the instrumented-driver miscompile.
# Each variant re-instruments the pristine driver and compiles memchr;
# PASS = memchr compiles, FAIL = LLVM scalable-vector error.
set -euo pipefail
. "$(dirname "$0")/env.sh"

STAGE2="$RUST_SRC/build/host/stage2"
STAGE2B="$RUST_SRC/build/host/stage2-bolt"
export PATH="$LLVM_BIN:$PATH"
DRIVER="$STAGE2/lib/librustc_driver-745f9a6bd7b38c20.so"
[ -f "$DRIVER" ] || DRIVER=$(ls "$STAGE2"/lib/librustc_driver-*.so | head -n 1)
BDRIVER="$STAGE2B/lib/$(basename "$DRIVER")"
RS=$(ls /home/vleonen/.cargo/registry/src/index.crates.io-*/memchr-2.8.3/src/lib.rs | head -n 1)

run_variant() { # $1=name $2...=extra instrument flags
  local NAME="$1"; shift
  echo "=== variant: $NAME"
  objcopy --strip-debug --keep-file-symbols "$DRIVER" "$BDRIVER"
  local ok=0
  set +e
  LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libjemalloc.so.2 \
    llvm-bolt "$BDRIVER" -o "$BDRIVER.inst" \
    --instrument --instrumentation-file "$PROFILES/rustc-bolt/$NAME" \
    --instrumentation-file-append-pid "$@" \
    > /tmp/opencode/inst-$NAME.log 2>&1
  ok=$?
  set -e
  if [ $ok -ne 0 ]; then echo "  instrument FAILED (exit $ok)"; tail -n 2 /tmp/opencode/inst-$NAME.log; return; fi
  mv "$BDRIVER.inst" "$BDRIVER"

  mkdir -p "/tmp/opencode/sv-$NAME"
  set +e
  RUSTUP_TOOLCHAIN=research-pgo-bolt rustc --edition=2021 --crate-type lib \
    --crate-name memchr "$RS" -C opt-level=3 -C embed-bitcode=no -C debuginfo=1 \
    -o "/tmp/opencode/sv-$NAME/libmemchr.rlib" > "/tmp/opencode/sv-$NAME.log" 2>&1
  local e=$?
  set -e
  if [ $e -eq 0 ]; then
    echo "  memchr compile PASS"
  else
    echo "  memchr compile FAIL (exit $e): $(grep -oE 'LLVM ERROR:.*|signal: [0-9]+' "/tmp/opencode/sv-$NAME.log" | head -n 1)"
  fi
}

run_variant conservative --conservative-instrumentation
run_variant nocalls --no-instrument-calls
run_variant noappend
run_variant noappend-nocalls --no-instrument-calls
echo "=== variant sweep complete"
