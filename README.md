# rust-research — LTO / PGO / BOLT on real Rust applications

Measures the runtime effect of Full (fat) LTO, PGO (instrumentation-based), and
LLVM-BOLT (instrumentation-based) — individually and combined — on four real
Rust applications, using a purpose-built toolchain:

- **LLVM 21.1.8** built from source (`llvmorg-21.1.8`, projects: clang, lld, bolt)
- **rustc 1.94.1** built from source against that stock LLVM
  (bootstrap `llvm-config` external-LLVM configuration, no rust patches)
- Applications built with the resulting `research` toolchain

Host: `bz-vl` (i7-13700, 24 threads, Ubuntu 26.04), benchmarks pinned to the
8 physical P-cores (`taskset -c 0-7`).

## Targets

| App | Binary | Workload | Scenario |
|---|---|---|---|
| ripgrep | `rg` | regex search | kernel source, literal + regex |
| ruff | `ruff` | Python linting | CPython tree |
| tokei | `tokei` | LOC counting | kernel source |
| typst | `typst` | typesetting | generated PDF compile |

## Variants

| Variant | Build config |
|---|---|
| `baseline` | `--release` defaults |
| `lto` | `CARGO_PROFILE_RELEASE_LTO=fat`, `CODEGEN_UNITS=1` |
| `pgo` | `-Cprofile-generate` → training → `llvm-profdata merge` → `-Cprofile-use` |
| `lto-pgo` | LTO + PGO |
| `bolt` | `--emit-relocs` link → `llvm-bolt --instrument` → training → `merge-fdata` → layout opt |
| `lto-pgo-bolt` | BOLT applied on the LTO+PGO build |

All profile collection uses **instrumentation** (no `perf` sampling needed):
LLVM IR profiling for PGO, BOLT's own instrumentation for layout profiles.
Training runs use a representative subset of the benchmark workloads on the
same corpus (train = test; see Caveats).

## Layout

```
scripts/           numbered pipeline (run on bz-vl)
  env.sh           shared paths + CPU pinning
  10-build-llvm.sh       LLVM 21.1.8 from source
  20-build-rustc.sh      rustc 1.94.1 vs external LLVM, toolchain "research"
  30-fetch-apps.sh       pinned app clones + corpora
  build-variant.sh       one app × one variant (PGO/BOLT pipelines)
  40-build-all.sh        all 4 apps × 6 variants
  50-bench.sh            hyperfine, 30 runs, P-core pinned
  60-report.py           results.csv + summary.md
llvm/              LLVM source / build / install
rust/              rust-lang/rust checkout + build
apps/              pinned app checkouts
corpora/           linux-6.12, cpython, typst-doc
profiles/          *.profdata, *.fdata (small, kept)
artifacts/         final binaries per app × variant
results/           raw hyperfine JSON, results.csv, summary.md
```

## Results (final matrix, median of 30 runs)

Machine: bz-vl (i7-13700, P-core pinned). Toolchain: rustc 1.94.1-dev on stock LLVM 21.1.8.
Baseline = each project's own `release` defaults (several already opt into thin LTO).

| Scenario | lto | pgo | lto-pgo | bolt | lto-pgo-bolt |
|---|---|---|---|---|---|
| rg-literal (ripgrep) | −1.5% | +1.0% | −1.3% | −0.0% | −0.9% |
| rg-regex (ripgrep) | −1.6% | −4.9% | −5.8% | −1.6% | **−6.0%** |
| ruff-check (ruff) | +0.5% | **−23.7%** | −24.0% | −6.8% | **−25.4%** |
| tokei-kernel (tokei) | +2.8% | **−11.7%** | +0.3% | +7.5% | −1.9% |
| typst-compile (typst) | −2.6% | −10.1% | **−11.6%** | −3.2% | −5.2% |

(full medians, CVs, sizes: `results/summary.md`, `results/results.csv`)

### Key findings
- **PGO is the biggest lever for compute-heavy apps**: ruff −24%, typst −10%,
  tokei −12%. ripgrep's literal search (I/O + SIMD memchr bound) sees nothing.
- **Fat LTO on top of project defaults is small or negative**: helps regex-heavy
  ripgrep slightly (−1.6%), hurts tokei (+2.8%). Several projects already ship
  thin LTO, so "baseline" is stronger than a raw `--release`.
- **BOLT on a PGO-optimized build can backfire**: typst lto-pgo-bolt (−5.2%) is
  *slower* than lto-pgo alone (−11.6%); tokei bolt (+7.5%) regresses. BOLT's
  instrumented-layout ordering can conflict with the PGO-shaped layout.
- **Full stack wins where PGO dominates**: ruff −25.4%, ripgrep-regex −6.0%.
- App manifests matter: ruff/tokei/typst already enable thin LTO in their
  release profiles; baseline variants are therefore "project-tuned".

### Caveats
- Training = benchmark workload (same corpus); measures best-case generalization.
- std is not instrumented (app-level PGO only).
- BOLT binaries are unstripped + carry relocs → their sizes are not comparable.
- typst is linked with `ld.lld` (all its variants) and had `strip = true`
  removed from its manifest (metadata only) to allow `--emit-relocs`.
- tokei numbers retain CV ≈ 5% (syscall-heavy parallel walk); effects
  cross-checked by two independent runs.

## Phase 6 — rustc self-optimization (PGO)

The compiler itself was optimized with bootstrap-managed PGO
(`rust.profile-generate` → training → `rust.profile-use`, stage2 flow) and
registered as the `research-pgo` toolchain next to the plain `research-base`.
Training workload: clean release builds of all four target apps.

`scripts/70-compile-bench.sh` measures clean-release-build wall time of each
app under both toolchains (`results/compile-times.md`).

### Results: PGO'd rustc compiles everything faster

| App build | research-base | research-pgo | Δ |
|---|---|---|---|
| ripgrep | 8.74 s | 7.81 s | **−7.8%** |
| ruff | 229.7 s | 225.4 s | −1.9% |
| tokei | 15.8 s | 13.2 s | **−16.6%** |
| typst | 165.1 s | 158.4 s | −3.9% |

(median clean-release-build wall time, 2 runs, i7-13700)

### Code size (.text section)

Full LTO shrinks the `.text` section by 5–9% across all four apps
(cross-crate dead-code elimination):

| binary | original | full-LTO | Δ |
|---|---|---|---|
| ripgrep | 2,744 KB | 2,515 KB | −8.4% |
| ruff | 20,077 KB | 18,513 KB | −7.8% |
| tokei | 2,547 KB | 2,315 KB | −9.1% |
| typst | 24,085 KB | 22,806 KB | −5.3% |

The rustc executable is a thin launcher (~0.3 KB `.text`); the compiler code
lives in `librustc_driver.so`: research-base 112,396 KB vs research-pgo
112,313 KB `.text` (PGO reshapes layout, size ~unchanged). Per-variant `.text`
values are in `results/summary.md` and `results.csv`.

Caveats: the PGO profile was trained on exactly these four builds
(train = test again), so gains on unseen workloads will be smaller than the
upper bound shown here — rust-lang's own dist PGO reports single-digit
percent wins on general workloads. The instrumented-training step also required
two bootstrap quirks worth knowing: `profile-generate` only applies at
**stage 2**, and `[target.<triple>] rustflags` **shadows** `[rust] rustflags`.

### BOLT of `librustc_driver` — blocked, documented

BOLT-ing the compiler driver on this host (30 GB RAM, no swap) was attempted
three ways and is recorded as infeasible here:

1. **glibc + `llvm-bolt --instrument`**: OOM-killed at **25.2 GB RSS**
   (227,030 functions in the driver; `--no-threads` peak identical — the cost
   is per-function metadata, not thread overhead).
2. **jemalloc `LD_PRELOAD`**: applied **only to the `llvm-bolt` process
   itself** (never to the rustc driver or any instrumented binary at runtime).
   Instrumentation *succeeded* (same 25.3 GB peak), but the instrumented
   driver — running with no `LD_PRELOAD` at all — then **SIGSEGVs** rustc on
   real workloads (small build-script crates profile fine; larger crate graphs
   crash). BOLT instrumentation of a PGO'd shared library with `.cold`
   fragments is not robust here (611 object-hash collisions, 391 functions
   skipped). The allocator choice on the BOLT side therefore did not cause the
   crash.
3. **perf sampling route**: blocked by host policy
   (`kernel.perf_event_paranoid = 4`, requires root to relax).

The full attempt record is preserved in `scripts/26-bolt-rustc.sh`. Revisiting
needs a host with ≥48 GB RAM + swap (or relaxed perf paranoia) — the pipeline
steps are already scripted.

## Caveats & notes (methodology)

- std is not instrumented (app-level PGO only); rustc's own dist PGO
  instruments std too — recorded as a known limitation.
- Training profile is collected from a non-LTO instrumented build and consumed
  by both `pgo` and `lto-pgo` builds (function-name keyed; standard practice).
- BOLT variants are validated (`--version` + a training run) before timing.
- Benchmark commands must keep CV < ~5%; otherwise rerun (script gate: rerun
  manually if `cv_pct` in results.csv exceeds 5).
- Stretch phase: rustc self-optimization via bootstrap `rust.pgo = "all"` +
  `rust.bolt = true`, measured on compile times of the same apps.

## Reproducing

```bash
ssh vleonen@100.123.0.102
cd ~/src/rust-research
scripts/10-build-llvm.sh      # ~25-45 min
scripts/20-build-rustc.sh     # ~40-90 min
scripts/30-fetch-apps.sh
scripts/40-build-all.sh
scripts/50-bench.sh
python3 scripts/60-report.py
```
