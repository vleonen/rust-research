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
