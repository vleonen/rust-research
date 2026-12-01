# Segfault investigation: BOLT-instrumented rustc driver

> **RESOLVED (2026-12-01)**: root cause found — the LLVM static libraries
> linked into `librustc_driver` were built without emit-relocs flags,
> leaving the driver relocation-sparse; any BOLT rewrite corrupted it.
> Fix: rebuild LLVM with `-Wa,--emit-relocs` / `-Wl,--emit-relocs`
> (`scripts/10-build-llvm.sh`). The completed BOLT'd rustc (research-pgo-bolt)
> compiles all four target apps correctly and beats PGO-only rustc on 3 of 4
> compile-time benchmarks. Investigation record below preserved as-is.

## Symptom
Training with the BOLT-instrumented `librustc_driver` (research-pgo-bolt
toolchain) crashed deterministically: small build-script binaries profiled
fine; larger rustc invocations (regex-syntax, and later any SIMD-using crate
like memchr 2.8.3) failed — SIGSEGV in the original parallel training, and a
deterministic LLVM fatal error in serial runs:

    rustc-LLVM ERROR: Invalid size request on a scalable vector.  (exit 101)

## Root cause isolation

1. **Three-way compile probe** (identical flags): research-base ✓, research-pgo
   ✓, research-pgo-bolt ✗ — the corruption is specific to the
   BOLT-processed driver.
2. **gdb backtrace** (breakpoint on `exit`, symtab symbols): the error is
   raised by `llvm::reportInvalidSizeRequest` ← `llvm::TypeSize::operator
   uint64_t()` called from `llvm::ArgumentPromotionPass::run` /
   `promoteArguments` inside `ModuleInlinerWrapperPass` — a garbage/corrupted
   `TypeSize` read during the CGSCC inlining pipeline.
3. **Pure-rewrite test** (`--reorder-blocks=none --reorder-functions=none`,
   no instrumentation): *same* fatal error — the corruption is in **BOLT's
   binary rewriting/emission of this driver**, independent of instrumentation.
4. **Flag variants**: `--conservative-instrumentation` and no-append-pid —
   same failure. `--no-instrument-calls` does not exist in LLVM 21 BOLT.
5. **Full-debuginfo instrumented driver** (no objcopy, 1.34 GB input, swap
   enabled): instrument succeeds but memchr still fails — objcopy is ruled
   out; `--lite` (skip cold-function processing) test pending/at time of
   writing still fails for the pure-rewrite case.

## Relocation audit of the 4 warning-implicated functions

BOLT warnings: "objects detected in padding regions" after these functions,
611 object-hash collisions, 391 functions skipped due to cold fragments.

| function (.cold) | size | relocs in range | padding object |
|---|---|---|---|
| AssemblyWriter::printModuleSummaryIndex().cold | 37 B | 0 | @0x7da705 |
| llvm::json::operator==(...).cold | 10 B | 0 | @0x7dcc4d |
| LLParser::parseOptionalFunctionMetadata(...).cold | 0 B | 0 | @0x7e2a0f |
| X86FastISel::fastMaterializeConstant(...).cold | 0 B | 0 | @0x7e2c8d |

Healthy functions carry 5–30 relocs/KB. The faulty ones are degenerate
zero/tiny-size cold-fragment stubs **with zero relocations** — BOLT cannot
relocate them — and data objects (jump tables/constants) sit in the padding
immediately after them. During re-emission, BOLT's handling of these
padding-embedded objects around zero-size `.cold` symbols corrupts adjacent
data, producing the deterministic ArgumentPromotion miscompile.

## Root cause (classification)

Upstream BOLT limitation: rewriting a PGO-built shared library containing
degenerate zero-size cold-fragment symbols with padding-embedded objects
(additionally: initial-exec TLS model, 227k functions) produces a
deterministically miscompiling binary. Not caused by: instrumentation
counters, objcopy, jemalloc, BOLT flags tested, or host memory pressure.

Upstream report material: this file + `scripts/75-segv-repro.sh`,
`scripts/76-segv-variants.sh`, `scripts/77-segv-lite.sh`, and the gdb
backtrace (exit-breakpoint method; `report_fatal_error` symbol is hidden by
LTO).

## Instrumentation memory profile (jemalloc)

Successful instrumentation (with 15 GiB swap; without it: deterministic OOM
at 24.6 GB RSS — BOLT's live working set for 227,030 functions):

- `llvm::allocate_buffer` ≈ 5.05 GB (BinaryFunction instruction/CFG storage)
- `llvm::DWARFDebugFrame::parse` ≈ 2.2 GB cumulative (.eh_frame parsing)
- emission (emitFunction/CFI/LSDA) ≈ 2.4 GB cumulative
- 7.7 GB artifact of interval-dump profiling itself
  (`malloc_stats_print` stats-formatting buffers, ~87 MB × 89 dumps)
- RSS ≫ sampled-live gap = jemalloc retained/fragmented pages
- Recommendation: profile with atexit dump only (no `lg_prof_interval`).
