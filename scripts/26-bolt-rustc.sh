#!/usr/bin/env bash
# Phase 6b: BOLT the PGO'd rustc driver (librustc_driver).
#
# WORKING RECIPE (validated Dec 2026) — prerequisites and gotchas:
#   1. The LLVM static libraries MUST be built with emit-relocs flags
#      (scripts/10-build-llvm.sh: -Wa,--emit-relocs + -Wl,--emit-relocs).
#      A driver linked against reloc-less LLVM libs produces a BOLT-processed
#      binary that deterministically miscompiles SIMD-using crates
#      (memchr: "Invalid size request on a scalable vector") — see
#      results/segv-investigation.md.
#   2. objcopy --strip-debug --keep-file-symbols on the driver avoids the
#      1.34 GB debuginfo OOM during instrumentation (peak ~25 GB RSS:
#      run with swap enabled).
#   3. jemalloc LD_PRELOAD applies ONLY to the llvm-bolt process.
#   4. Training: full clean cargo build of ripgrep (one app suffices;
#      the training fdata is keyed by function name+block, collected from
#      every rustc process exit).  Keep cargo parallelism moderate (-j4..-j8)
#      if the host is memory-constrained: each rustc process maps the
#      instrumented driver (~836 MB).
#   5. Do NOT execute the instrumented .so directly — it is a library.
set -euo pipefail
. "$(dirname "$0")/env.sh"

STAGE2="$RUST_SRC/build/host/stage2"
STAGE2B="$RUST_SRC/build/host/stage2-bolt"
BPROF="$PROFILES/rustc-bolt"
DRIVER="$STAGE2/lib/librustc_driver-745f9a6bd7b38c20.so"
[ -f "$DRIVER" ] || DRIVER=$(ls "$STAGE2"/lib/librustc_driver-*.so | head -n 1)
BDRIVER="$STAGE2B/lib/$(basename "$DRIVER")"
mkdir -p "$BPROF"

# fresh stripped copy per run
objcopy --strip-debug --keep-file-symbols "$DRIVER" "$BDRIVER"

echo "=== instrument (jemalloc preload on llvm-bolt only)"
LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libjemalloc.so.2 \
  llvm-bolt "$BDRIVER" -o "$BDRIVER.inst" \
  --instrument --instrumentation-file "$BPROF/train" \
  --instrumentation-file-append-pid > /tmp/opencode/bolt-inst.log 2>&1
mv "$BDRIVER.inst" "$BDRIVER"

rustup toolchain uninstall research-pgo-bolt >/dev/null 2>&1 || true
rustup toolchain link research-pgo-bolt "$STAGE2B"

echo "=== training (compile ripgrep, moderate parallelism)"
cd "$APPS/ripgrep"
rm -rf target
RUSTUP_TOOLCHAIN=research-pgo-bolt cargo build -j 8 --release --ignore-rust-version \
  > /tmp/opencode/bolt-train.log 2>&1
echo "training build exit: $?"

echo "=== merging fdata"
cd "$BPROF"
merge-fdata train*.fdata > train-merged.fdata

echo "=== BOLT optimize (from pristine driver)"
cd /tmp/opencode
LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libjemalloc.so.2 \
  llvm-bolt "$DRIVER" -o "$BDRIVER.final" \
  --data "$BPROF/train-merged.fdata" \
  --reorder-blocks=ext-tsp \
  --reorder-functions=hfsort+ > /tmp/opencode/bolt-opt.log 2>&1
mv "$BDRIVER.final" "$BDRIVER"

echo "=== validate: memchr + regex-syntax + ripgrep"
mkdir -p /tmp/opencode/final-val && cd /tmp/opencode/final-val
RS=$(ls /home/vleonen/.cargo/registry/src/index.crates.io-*/memchr-2.8.3/src/lib.rs | head -n 1)
RUSTUP_TOOLCHAIN=research-pgo-bolt rustc --edition=2021 --crate-type lib \
  --crate-name memchr "$RS" -C opt-level=3 -o libmemchr.rlib
RS2=$(ls /home/vleonen/.cargo/registry/src/index.crates.io-*/regex-syntax-0.8.12/src/lib.rs 2>/dev/null | head -n 1)
[ -n "$RS2" ] && RUSTUP_TOOLCHAIN=research-pgo-bolt rustc --edition=2021 \
  --crate-type lib --crate-name regex_syntax "$RS2" -C opt-level=3 -o libregex.rlib
echo "validation compile exit: $?"

rustup toolchain list | grep research
echo "BOLT rustc complete: toolchain research-pgo-bolt"
