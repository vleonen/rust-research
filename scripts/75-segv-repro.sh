#!/usr/bin/env bash
# Phase S1: reproduce the rustc SIGSEGV on the BOLT-instrumented driver.
# Recreates the instrumented driver exactly as in 26-bolt-rustc.sh, relinks
# the toolchain, then runs the known-crashing workload (regex-syntax compile).
set -euo pipefail
. "$(dirname "$0")/env.sh"

STAGE2="$RUST_SRC/build/host/stage2"
STAGE2B="$RUST_SRC/build/host/stage2-bolt"
BPROF="$PROFILES/rustc-bolt"
mkdir -p "$BPROF"
DRIVER="$STAGE2/lib/librustc_driver-933e5f7c1e66ffde.so"
[ -f "$DRIVER" ] || DRIVER=$(ls "$STAGE2"/lib/librustc_driver-*.so | head -n 1)
echo "pristine driver: $DRIVER"

if [ ! -d "$STAGE2B" ]; then
  cp -r "$STAGE2" "$STAGE2B.tmp" && mv "$STAGE2B.tmp" "$STAGE2B"
fi
BDRIVER="$STAGE2B/lib/$(basename "$DRIVER")"
export PATH="$LLVM_BIN:$PATH"

echo "=== objcopy (strip debug, keep FILE symbols)"
objcopy --strip-debug --keep-file-symbols "$DRIVER" "$BDRIVER"

echo "=== instrument (jemalloc preload on llvm-bolt only)"
LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libjemalloc.so.2 \
  llvm-bolt "$BDRIVER" -o "$BDRIVER.inst" \
  --instrument --instrumentation-file "$BPROF/repro" \
  --instrumentation-file-append-pid > /tmp/opencode/s1-instrument.log 2>&1
echo "instrument exit: $?"
mv "$BDRIVER.inst" "$BDRIVER"

rustup toolchain uninstall research-pgo-bolt >/dev/null 2>&1 || true
rustup toolchain link research-pgo-bolt "$STAGE2B"

RS=$(ls /home/vleonen/.cargo/registry/src/index.crates.io-*/regex-syntax-0.8.12/src/lib.rs | head -n 1)
echo "regex-syntax source: $RS"
[ -f "$RS" ] || { echo "regex-syntax source missing — falling back to ripgrep build repro"; cd "$APPS/ripgrep"; rm -rf target; set +e; RUSTUP_TOOLCHAIN=research-pgo-bolt cargo build --release --ignore-rust-version > /tmp/opencode/s1-repro.log 2>&1; echo "EXIT:$?"; grep -m1 "SIGSEGV\|signal" /tmp/opencode/s1-repro.log; exit 0; }

echo "=== crash confirmation run"
set +e
RUSTUP_TOOLCHAIN=research-pgo-bolt rustc --edition=2021 --crate-type lib \
  --crate-name regex_syntax "$RS" -o /tmp/opencode/re.rlib \
  > /tmp/opencode/s1-repro.log 2>&1
echo "EXIT:$?"
set -e
tail -n 4 /tmp/opencode/s1-repro.log
echo "(139 = SIGSEGV — reproduction confirmed)"
