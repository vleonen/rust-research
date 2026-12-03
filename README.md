# rust-research — LTO / PGO / BOLT on real Rust applications

Measures the runtime effect of Full (fat) LTO, PGO (instrumentation-based), and
LLVM-BOLT (instrumentation-based) — individually and combined — on four real
Rust applications, using a purpose-built toolchain:

- **LLVM 21.1.8** built from source (`llvmorg-21.1.8`, projects: clang, lld, bolt)
- **rustc 1.94.1** built from source against that stock LLVM
  (bootstrap `llvm-config` external-LLVM configuration, no rust patches)
- Applications built with the resulting `research` toolchain

Hosts: `bz-vl` (x86_64, i7-13700, 24 threads, Ubuntu 26.04.1; benchmarks
pinned to two distinct physical P-cores, `taskset -c 12,15` — corrected
2026-12-03: the previously documented pin spanned 4 P-cores with both SMT
siblings on the actual CPU map (CPU 7 is core 3's second thread), not 8
physical cores as earlier stated) and `opi6` (aarch64 hybrid;
benchmarks pinned to the 2.3 GHz Cortex-A720 pair, `taskset -c 6,7` — see
the arm64 results section). Pinning is host-derived in `scripts/env.sh`.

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
| `pgo-bolt` | PGO + BOLT (no pipeline LTO; ruff's manifest adds its own fat-LTO — see Caveats) |
| `lto-pgo` | LTO + PGO |
| `bolt` | `--emit-relocs` link → `llvm-bolt --instrument` → training → `merge-fdata` → layout opt |
| `lto-pgo-bolt` | BOLT applied on the LTO+PGO build |

All profile collection uses **instrumentation** (no `perf` sampling needed):
LLVM IR profiling for PGO, BOLT's own instrumentation for layout profiles.
Training runs use a representative subset of the benchmark workloads on the
same corpus (train = test; see Caveats).

## Layout

```
scripts/           numbered pipeline (run natively or containerized per
                    host and era)
  env.sh           shared paths + host-derived CPU pinning
  10-build-llvm.sh       LLVM 21.1.8 from source
  20-build-rustc.sh      rustc 1.94.1 vs external LLVM, toolchain "research"
  30-fetch-apps.sh       pinned app clones + corpora
  build-variant.sh       one app × one variant (PGO/BOLT pipelines)
  40-build-all.sh        all 4 apps × 7 variants
  50-bench.sh            hyperfine, 30 runs, pinned per env.sh
  60-report.py           results.csv + summary.md
  61-unified-tables.py   per-platform README tables (hard-fail gates)
llvm/              LLVM source / build / install
rust/              rust-lang/rust checkout + build
apps/              pinned app checkouts
corpora/           linux-6.12, cpython, typst-doc
profiles/          *.profdata, *.fdata (small, kept)
artifacts/         final binaries per app × variant
results/           raw hyperfine JSON, results.csv, summary.md
```

## Results — bz-vl (x86_64, i7-13700)

Machine: bz-vl (x86_64, i7-13700), container era. Benches run inside the
container image `rust-research-env:x86_64-v1.0`, fenced to the same two
physical P-cores (`--cpuset-cpus 12,15`; per-scenario
`taskset -c 12,15`); 30 hyperfine runs per cell. App builds run in the
container but are not fenced to the pair (cargo uses all cores).
Toolchain: research rustc
1.94.1 on stock LLVM 21.1.8 (both from source). Baseline = each project's
own `release` defaults (several already opt into thin LTO). Each cell:
**Δ wall time vs baseline · binary `.text` size (KB, all `.text*`
sections)**. The `pgo-bolt` cells passed the behavioral-output gate 5/5
VALID (outputs identical to the `pgo` siblings).

| Scenario | baseline | full-LTO | PGO | LTO+PGO | BOLT | PGO+BOLT | LTO+PGO+BOLT |
|---|---|---|---|---|---|---|---|
| rg-literal (ripgrep) | 440 · 2,745 | −1.7% · 2,515 | −2.6% · 2,513 | **−3.1%** · 2,285 | −1.4% · 3,537* | −3.0% · 3,283* | −3.0% · 3,100* |
| rg-regex (ripgrep) | 829 · 2,745 | −0.9% · 2,515 | −6.5% · 2,513 | **−7.4%** · 2,285 | −1.4% · 3,537* | −6.3% · 3,283* | −7.0% · 3,100* |
| ruff-check (ruff) | 5,706 · 20,066 | +2.1% · 18,501 | −23.0% · 18,007 | blocked† | −7.1% · 26,418* | **−23.1%** · 23,828* | blocked† |
| tokei-kernel (tokei) | 2,301 · 2,547 | +6.9% · 2,316 | −21.5% · 2,222 | −15.2% · 2,053 | −8.9% · 3,324* | **−28.1%** · 2,900* | −16.4% · 3,016* |
| typst-compile (typst) | 1,776 · 24,085 | −7.6% · 22,807 | −17.6% · 19,512 | −15.9% · 18,718 | −4.2% · 27,103* | **−18.4%** · 22,811* | −16.3% · 21,571* |

\* BOLT outputs keep the original text (`.bolt.org.text`) plus the
reordered hot code, so their `.text` totals are not directly
comparable to other variants.
\† ruff `lto-pgo` and ruff `lto-pgo-bolt` are condemned: the
profile-use fat-LTO hang is structural on this toolchain (see
results/pgo-bolt-x86.md, "ruff finding"). The csv's "archived"
ruff lto-pgo-bolt row is not container-era data and is not emitted
here.

Matrix state: 35 presented cells — 33 measured from raw + 2 † blocked/condemned (the csv's "archived" ruff lto-pgo-bolt row is not emitted).

pgo-bolt verification source: csv

The table above is generated by `python3 scripts/61-unified-tables.py --platform bz-vl`.

\Era: single container era — all cells from one campaign; the `pgo-bolt`
cells from the same session; behavioral-output gate 5/5 VALID.

Medians: `results/bz-vl-summary.md` + `results/bz-vl-results.csv` are the
native-era archive (the committed snapshots; the live
`results/summary.md`/`results.csv` track the local machine's runs).
Container-era medians for baseline/pgo/lto-pgo/pgo-bolt/lto-pgo-bolt live
in the machine-local regenerated `results.csv` and in
`results/pgo-bolt-x86.md`; container-era full-LTO and BOLT medians are
otherwise unpublished.

### Key findings (container era)
- **PGO is the biggest lever for compute-heavy apps**: ruff −23.0%, typst
  −17.6%, tokei −21.5%. ripgrep's literal search (I/O + SIMD memchr bound)
  sees little (−2.6%).
- **Full LTO on top of project defaults is mixed on x86**: typst −7.6%,
  ruff +2.1%, ripgrep within ±1.7%, tokei +6.9% (its possibly-bimodal
  `lto` cell; see the archived-era caveat below). Several projects already ship thin
  LTO, so "baseline" is stronger than a raw `--release`.
- App manifests matter: tokei/typst enable thin LTO in their release
  profiles; **ruff enables fat LTO** (`lto = "fat"`, `codegen-units = 16` —
  corrected 2026-12-03; earlier wording said thin LTO for ruff, contradicted
  by the pinned manifest). Baseline variants are therefore "project-tuned".

### Archived native-era snapshot (historical)

Pre-container era; superseded methodology. Benchmarks were pinned to the
physical P-core set of the time (see the pin-correction section below for
per-scenario detail); corrected 2026-12-03 to pins 12,15. This subsection
is kept because it holds the ONLY
x86 measurements of ruff `lto-pgo` and ruff `lto-pgo-bolt` (structurally
blocked in the container era).

Machine: bz-vl (i7-13700, P-core pinned). Toolchain: rustc 1.94.1-dev on stock LLVM 21.1.8.
Baseline = each project's own `release` defaults (several already opt into thin LTO).
Each cell: **Δ wall time vs baseline · binary `.text` size (KB, all `.text*` sections)**.

| Scenario | baseline | full-LTO | PGO | LTO+PGO | BOLT | LTO+PGO+BOLT |
|---|---|---|---|---|---|---|
| rg-literal (ripgrep) | 2,745 | −1.5% · 2,515 | +1.0% · 2,495 | −1.3% · 2,404 | −0.0% · 3,612* | −0.9% · 3,311* |
| rg-regex (ripgrep) | 2,745 | −1.6% · 2,515 | −4.9% · 2,495 | −5.8% · 2,404 | −1.6% · 3,612* | −6.0% · 3,311* |
| ruff-check (ruff) | 20,078 | +0.5% · 18,513 | −23.7% · 17,287 | −24.0% · 16,795 | −6.8% · 24,544* | **−25.4%** · 21,837* |
| tokei-kernel (tokei) | 2,547 | +2.8% · 2,316 | **−11.7%** · 2,335 | +0.3% · 2,148 | +7.5% · 3,367* | −1.9% · 3,090* |
| typst-compile (typst) | 24,085 | −2.6% · 22,807 | −10.1% · 19,800 | **−11.6%** · 18,978 | −3.2% · 27,232* | −11.2% · 19,366 |

\* BOLT outputs keep the original text (`.bolt.org.text`) plus the reordered
hot code and relocation/metadata, so their `.text` total is larger than the
baseline's — not directly comparable.

(full medians, CVs, sizes: `results/bz-vl-summary.md`, `results/bz-vl-results.csv`
— the x86 snapshot as archived; `results/summary.md`/`results.csv` now track
the most recent machine's run, see the arm64 section below)

#### `.text` size changes (Δ vs baseline `.text`)

Baseline `.text` sizes: ripgrep 2,745 KB · ruff 20,078 KB · tokei 2,547 KB · typst 24,085 KB.

| App | full-LTO | PGO | LTO+PGO | BOLT | LTO+PGO+BOLT |
|---|---|---|---|---|---|
| ripgrep | −8.4% | −9.1% | −12.4% | +31.6%* | +20.6%* |
| ruff | −7.8% | −13.9% | −16.3% | +22.2%* | +8.8%* |
| tokei | −9.1% | −8.3% | −15.7% | +32.2%* | +21.3%* |
| typst | −5.3% | −17.8% | −21.2% | +13.1%* | −19.7% |

\* BOLT rows are inflated by relocations, metadata and the preserved original
text (`.bolt.org.text`) — not comparable to baseline. The corrected typst
`lto-pgo-bolt` (−19.7%) reflects its own PGO-built input.

(`pgo-bolt` output-`.text` data for x86 lives in `results/pgo-bolt-x86.md`
— no column added to these historical tables.)

Native-era key findings (kept for these tables only):
- native era: **BOLT stacks safely on PGO when the input build is correct**:
  corrected lto-pgo-bolt ties lto-pgo on typst (−11.2% vs −11.6%; the gap is
  the unstripped+reloc binary's loader startup). The earlier apparent
  backfire (−5.2%) was traced to an input build that had silently missed its
  PGO codegen — `perf stat` showed instruction counts at baseline level
  (19.92 G vs the PGO build's 17.36 G) and `.text` at 25.7 MB vs 19.4 MB.
  Rebuilt correctly, BOLT preserves the instruction stream exactly and even
  trims cycles ~2%. tokei remains the one genuine BOLT-on-baseline
  regression (+7.5%).
- native era: **Full stack wins where PGO dominates**: ruff −25.4%,
  ripgrep-regex −6.0%.
- native era: **Code size**: fat LTO trims `.text` 5–9%; PGO compounds the
  reduction when stacked on LTO (−12…−21% — inlining removes code rather
  than moving it). BOLT outputs grow from relocation/metadata and the
  preserved original text, so their `.text` is not directly comparable (see
  table above).

Native-era caveats:
- native era: tokei's `lto` variant is **bimodal across measurement
  sessions** (~960 ms vs ~1,110 ms states; CV up to 6.7%) — the +2.8% figure
  quotes the fast state; treat the lto tokei cell as ±10%.
- native era: tokei's BOLT training ran unpinned in an early attempt; the
  final binary used pinned training. ripgrep/ruff BOLT training ran unpinned
  throughout (profiles are valid either way — train=test held for all).

Legacy native basis (merged from the bz-vl record): the historical native
binaries and raw jsons are preserved under renames: `artifacts/` →
`artifacts-native-x86/` and `results/raw/` → `results/raw-native-x86/`
(both bz-vl-local, untracked). The native medians were measured under the
legacy pin and remain the legacy reference for the archived matrix above.
On bz-vl the working-tree `results/results.csv` and `results/summary.md`
were regenerated on 2026-12-03 (33 valid scenario rows — ripgrep 7 variants
× 2 scenarios, ruff 5, tokei 7, typst 7) from `results/raw/` and are
deliberately left uncommitted; regenerate any time with
`python3 scripts/60-report.py`. Earlier on 2026-12-03 the regeneration also
carried 1 archived condemned ruff/lto-pgo-bolt row; the same-day
platform-conditional fix (archived rows injected only for arm64 data) made
the bz-vl regeneration a clean 33 measured rows. The
committed native-era record is reachable in bz-vl git history (clean at
hash `a2a3f9b6593b0e67c341bf1e232835d279de34f9`). Container results live in
`results/container-x86-parity.md` (bz-vl-local) + `results/raw/`.

## x86 re-measure (2026-12-03): pin correction + containerized workflow

### x86 bench pin correction (2026-12-03)

The historical x86 bench pin was `0-7` (ruff, tokei, typst) and
`0,2,4,6,8,10,12,14` (ripgrep). On the bz-vl CPU map `0-7` is not 8 distinct
physical cores; it is 4 P-cores with both SMT siblings. All scenarios now pin
to CPUs 12,15 (physical P-cores 6,7, no SMT siblings). The container is
fenced with the same cpuset (`--cpuset-cpus 12,15`), so nothing escapes the
pair. The width change (8 CPUs → 2 CPUs) dominates container-vs-native deltas
for the parallel workloads (tokei, ruff-check). Single-thread scenarios
(ripgrep `-j1`) and the single-thread-dominated typst-compile carry the
comparable codegen signal. Container
builds and benches for the current matrix trained/benched under different
pin widths (training pre-correction, benching post-correction); this is a
known asymmetry, recorded in `results/container-x86-parity.md` (bz-vl-local).

### Containerized x86_64 workflow

App builds and benches on bz-vl now run inside the container image
`rust-research-env:x86_64-v1.0` (`docker/Dockerfile.x86_64` in the bz-vl tree documents the
recipe; pinned-digest rust base + build tools). `docker-run.sh`'s IMAGE
default still names the aarch64 tag: x86 runs must pass
`IMAGE=rust-research-env:x86_64-v1.0` explicitly until the default-tag
decision integrates. Bench launch (via the machine-local driver):
`IMAGE=rust-research-env:x86_64-v1.0 CPUSET=12,15 scripts/docker-run.sh
scripts/50-bench.sh`, running per scenario `taskset -c 12,15 hyperfine ...`
(cores from `scripts/scenarios.sh`). Pin topology (`lscpu -p`): CPUs 0-15
are P-cores 0-7 with SMT sibling pairs, CPUs 16-23 are E-cores 8-15; 12,15
are distinct P-cores with no siblings. `scripts/docker-run.sh` mounts the
repo at `/work` (`RSEARCH_ROOT=/work`), passes through `CPUSET` and
`SECURITY_OPT`, and keeps cargo/rustup state in `.container-cargo-registry/`
and `.container-rustup/`. A build or training container must not inherit a
narrow or wrong `CPUSET`: `train.sh` pins `taskset -c 12,15` itself, so a
cpuset excluding those CPUs aborts at the training step: taskset's
affinity error is swallowed by `train.sh`'s stderr redirect
(`$CMD > /dev/null 2>&1`), so the script dies there without naming the
cause. Fencing the whole build into the pair serializes compilation. The
image ships no hyperfine; a
staged binary at `.container-tools/bin/hyperfine` is put on PATH by
`env.sh`. Typst's
`openssl-sys` is satisfied by `OPENSSL_LIB_DIR` in `env.sh`. The scenario
output path for typst is `/tmp/bench.pdf` (container-visible), not
`/tmp/opencode/bench.pdf` (host-only).

### Universal primer recipe (profile binding)

Single-shot `-Cprofile-use` binds inertly on this toolchain (x86_64
observation: probe E8, from the coordinator brief / opi6-side records, not
from this tree; aarch64 precedent probe B1). `build-variant.sh` therefore
runs the primer generate→use sequence unconditionally (probe B8 recipe,
`results/pgo-relocs-research.md`; de-guarded on x86_64). BOLT input builds
are gated on `.text` size: `bolt_src <= 1.15 × lto-pgo`. The
container-relative gate lives in the machine-local driver (gitignored;
machine-local evidence — numbers inlined in `container-x86-parity.md`).
AGENTS.md's per-input verification discipline was applied fully to tokei
(the gate: 2121.0 kB = 1.033× lto-pgo, against 1.178× for the inert
binding); ripgrep and typst are verified per the bolt-input binding
subsection in `container-x86-parity.md`. The `pgo-bolt` inputs are gated
against their `pgo` anchor the same way (all four bind pgo-class code,
`results/pgo-bolt-x86.md`). ruff/lto-pgo and ruff/lto-pgo-bolt are not
buildable under the containerized flow as-is on this toolchain
(profile-use codegen hang, reproduced ×3, matches the arm64 records). The
x86 native-era ruff lto-pgo-bolt measurement (3,784.6 ms, −25.4%) lives
only in the committed snapshots `results/bz-vl-summary.md` +
`results/bz-vl-results.csv` and the archived table above; the arm64
ARCHIVED_ROWS constant is no longer injected into x86 outputs (the
2026-12-03 platform-conditional fix), so bz-vl's working-tree csv holds
only measured rows. The hang is
fat-LTO-specific: ruff/pgo-bolt built cleanly without LTO, so the fault is
localized to fat-LTO × profile-use.

## Results — opi6 (arm64, Cortex-A720)

Machine: opi6 (aarch64 hybrid big.LITTLE). The only comparable quiet unit is
the 2.3 GHz Cortex-A720 pair = CPUs 6,7 (measured ~50–82 IRQs/5 s vs 1,683 on
cpu0). Toolchain: same research stack built for aarch64 (research rustc stage1
on LLVM 21.1.8). PGO/BOLT training and all benchmarks are pinned to CPUs 6,7
(`env.sh` derives the pin from the host; `scenarios.sh` reads it). App builds
themselves run unpinned (cargo uses all cores). Median wall time of 30
hyperfine runs; CVs ≤ 3% across all cells. Each cell: **Δ wall time vs
baseline · binary `.text` size (KB, all `.text*` sections)**. All measured
cells are uniform-era; the archived ‡ cell is the Dec-1 median
re-expressed against the uniform-session baseline. The 28 pre-`pgo-bolt`
cells were re-measured in one uniform session 2026-12 (RUNS=30); the five
`pgo-bolt` cells were measured afterwards in the same conditions
(performance governor, pins 6,7).

| Scenario | baseline | full-LTO | PGO | LTO+PGO | BOLT | PGO+BOLT | LTO+PGO+BOLT |
|---|---|---|---|---|---|---|---|
| rg-literal (ripgrep) | 1,178 · 2,432 | −1.6% · 2,258 | −4.1% · 2,268 | −6.4% · 2,009 | −2.5% · 4,932* | −1.6% · 4,630* | **−6.6%** · 4,072* |
| rg-regex (ripgrep) | 2,206 · 2,432 | −1.8% · 2,258 | −6.0% · 2,268 | −6.1% · 2,009 | −2.8% · 4,932* | −4.8% · 4,630* | **−7.1%** · 4,072* |
| ruff-check (ruff) | 12,087 · 16,620 | −0.7% · 15,379 | −23.3% · 15,224 | blocked† | −4.7% · 33,644* | **−24.1%** · 31,658* | −11.0%‡ · 35,336* |
| tokei-kernel (tokei) | 4,734 · 2,166 | +0.2% · 1,900 | **−28.4%** · 1,950 | −20.7% · 1,756 | −10.9% · 4,377* | −25.9% · 3,965* | −20.8% · 3,554* |
| typst-compile (typst) | 4,162 · 20,292 | −2.2% · 19,097 | −18.1% · 16,815 | −18.9% · 16,116 | −7.4% · 40,996* | **−19.9%** · 34,070* | −19.4% · 32,612* |

\Era note: cells re-measured in the uniform 2026-12 session (superseding
the pre-re-measure table values, which remain in git history); the
cross-era drift disclosure lives in `results/re-measure-2026-12.md`.

\* BOLT outputs keep the original text (`.bolt.org.text`) plus the reordered
hot code, so a BOLT output's `.text` total is roughly the input's `.text`
duplicated — the ~2× ratios here (vs +12–32% in the current x86 table
(BOLT-on-baseline column); +13–32% native era) mean the rewritten copy
covers nearly the whole original. Not directly comparable to baseline.

† ruff `lto-pgo` is blocked on arm64: the profile-use fat-LTO build stalled
>3h49m in the final LTO link (frozen RSS, no progress) and was killed; a
retry with a 3 h hard timeout hit the limit (exit 124); a Phase-6 attempt
(launch 4: the generate→use primer recipe on an isolated **fresh** target)
stalled identically — the cargo log's last
three `Compiling` lines (`ty_module_resolver`, `ruff_python_formatter`,
`tikv-jemallocator`) are byte-identical 2h44m apart, i.e. zero progress: the
hang is in rustc codegen of specific crates with `-Cprofile-use` active
(the Dec-1 "final LTO link" localization was CPU/RSS inference; the
fresh-target log localizes it to crate codegen, believed the same site).
A fifth launch (Dec 2, final per the stop rule) tried the conventional
single-shot use pass on a fresh isolated target with the reused merged
profile — same stall, exit 124 at the 3 h guard, same three-crate
signature. A sixth (Dec 3, extended-resources directive: 6 h timeout,
`CARGO_BUILD_JOBS=16`) froze at the same 325 `Compiling` lines and was
dropped in flight by the coordinator before any stall determination. Six
launches, four stalls + one external interruption + one coordinator-directed
drop — permanently blocked. Single blocked cell — 29/30 cells shipped at
closure (2026-12-03 superseded: 35 presented cells = 33 live-measured +
1 archived (‡) + 1 blocked (†); see the `pgo-bolt` analysis below).

‡ ruff's `lto-pgo-bolt` keeps its historical Dec-1 measurement of a
**pre-fix** binary (archived from commit a8e27ad after the 6-R rebuild; 30
runs, clean pass). That binary was a fat-LTO build whose `-Cprofile-use`
had **no runtime effect** (executed instructions lto-class — the tokei
equivalent measured 68.06 G ≈ plain lto; ruff's binary itself was not
counter-measured, evidence is the `.text` fingerprint plus the shared
build path — while `.text` lands pgo-class), so the cell
measures **fat-LTO + BOLT without effective PGO**, not LTO+PGO+BOLT, and is
not comparable to the x86 full-stack column. tokei and typst
`lto-pgo-bolt` were rebuilt with the **primer recipe** (probe B8; see
`results/pgo-relocs-research.md`) and are true full-stack binaries:
runtime-verified pgo-class instructions (58.16 G / 17.76 G), `.text`
fingerprints matching their `lto-pgo` cells (±0.2%), and full-stack Δ
within 0.8 pt of their `lto-pgo` cells. ruff itself hangs in rustc codegen
of specific crates with `-Cprofile-use` active (six launches: four stalls +
one external interruption + one coordinator-directed drop; attempt #5 was
the conventional single-shot use pass on a fresh isolated target with the
reused merged profile, stalled on the same signature, and hit the 3 h guard
at exit 124) — the recipe cannot complete for ruff on this toolchain; ruff's
`lto-pgo` cell is blocked final; see the † note and
`results/arm64-incidents.md`.
A perf-stat counter study (`results/perf-stat-analysis.md`, raw CSVs in
`results/raw-perf/`) documented the pre-fix state at counter level (the ‡
inputs executed plain-LTO instruction counts — tokei 68.06 G vs 58.37 G for
real lto-pgo — while BOLT's layout gains were real: icache-miss/1K −19%,
iTLB-miss/1K −59%); the rebuilt tokei/typst cells remove that deficit
(58.16 G / 17.76 G). The tokei case study predates the pgo-bolt cells; the
pgo-lineage regression mechanism is now analyzed in
`results/perf-tokei-pgo-vs-bolt.md`, whose wall anchors were re-measured
in a later same-day session (A-cell drift +1.46% vs the committed matrix —
instruction counts reproduce to 0.04%, so the mechanism rows are
era-stable even where wall deltas are not).

Matrix state: 35 presented cells — 33 measured from raw + 1 ‡ archived (csv row, source "archived (a8e27ad)") + 1 † blocked.

pgo-bolt verification source: csv (gates 2–3; the results/pgo-bolt-x86.md cross-check applies to bz-vl only)

The table above is generated by `python3 scripts/61-unified-tables.py --platform opi6`.

### arm64 methodology notes

- Matrix evidence is wall-time + `.text` only: no perf binary matched this
  kernel when the matrix ran. Counter evidence exists from the Phase-5/6
  studies: a kernel-matched vendor perf inside image
  `aarch64-v1.2` (= v1.1 + vendor perf, `--security-opt
  seccomp=unconfined`; Docker's default seccomp blocks `perf_event_open`) —
  see `results/perf-stat-analysis.md`.
- rustc-PGO/BOLT compiler experiments are deferred to the x86 study.
- PGO/BOLT training ran pinned to 6,7 (same mask as the benchmarks; `train.sh`
  reads the pin from the same scenario table). Train = test as on x86.
- The container image was bumped to `rust-research-env:aarch64-v1.1`:
  + `libssl-dev` 3.5.9 and `pkg-config` (typst's `openssl-sys` needs the
    aarch64 headers); `env.sh` now derives the multiarch OpenSSL lib dir from
    `uname -m` instead of hardcoding the x86 path.
- All 28 then-live cells were re-measured in one uniform session 2026-12-02
  23:49 → 2026-12-03 00:48 UTC (30 runs/cell, CPUs 6,7); see
  `results/re-measure-2026-12.md` for the cross-era stability table. The
  uniform session ran host-side under the `performance` governor (the old
  era was containerized under `schedutil`). The published table above shows
  the uniform-session values; per-variant deltas vs the original era moved
  ≤1.64 pp.

### arm64 findings

- **PGO is the dominant lever on the A720 pair**: tokei −28.4% (x86 −21.5%),
  typst −18.1% (x86 −17.6%), ruff −23.3% (x86 −23.0%). ripgrep-literal gains
  modestly (−4.1%) where x86 saw −2.6%.
- **ripgrep's literal scenario gains more here than on x86** (−4.1% PGO,
  −6.6% full stack vs −2.6%/−3.0% on x86). Two-core execution changes the
  bottleneck mix — the corpus no longer fits the same I/O+memchr-dominated
  profile.
- **tokei's BOLT-on-baseline regression flips sign on arm64** (−10.9% here
  vs +7.5% in the native-era x86 snapshot), and the rebuilt `lto-pgo-bolt`
  now ties `lto-pgo` (−20.8% vs −20.7%) where the native-era x86 full stack
  paid ~2 pt vs its lto-pgo (−1.9% vs +0.3%). In the container era the x86
  BOLT-on-baseline tokei cell is −8.9% — the same sign as arm64 — so the
  +7.5% regression is specific to the native-era x86 run.
- **Fat LTO on project-tuned baselines stays ≈neutral** (−2.2…+0.2%),
  consistent with the native-era x86 snapshot (−0.2…−1.5%).
- **The primer recipe fixes the full stack where the toolchain allows it**:
  rebuilt `lto-pgo-bolt` = **−20.8%** (tokei) and **−19.4%** (typst), within
  0.5 pt of their `lto-pgo` cells; BOLT outputs counter-verified pgo-class
  (58.16 G / 17.76 G). ruff cannot complete the recipe — rustc hangs in
  codegen of specific crates with `-Cprofile-use` active (six launches:
  four stalls + one external interruption + one coordinator-directed
  drop, blocked final; see `results/arm64-incidents.md`) — so its
  ‡ cell keeps the archived pre-fix measurement (−11.0%, fat-LTO + BOLT
  without effective PGO). ripgrep's input was audit-valid, and its
  full-stack results (−6.6…−7.1%) are the arm64 equivalent of x86's −7.0%
  full stack.
- **Thread-width scaling (tokei, widths 1→2 on the pair)**: 1.96× speedup for
  all three variants (baseline/bolt/lto-pgo), serial fraction 3.6–4.3% at w=2
  (`results/scaling-sweep-arm64/`, 15 runs per width; script:
  `scripts/79-scaling-sweep-arm64.sh`; w=2 medians cross-check
  the 30-run matrix within noise; the two-point serial-fraction solve has zero
  degrees of freedom — treat ±2 pt as derivation noise). Wider widths are
  skipped deliberately: they would cross CPU clusters/frequency bins on this
  hybrid SoC.
- **BOLT stacks app-dependently on a non-LTO PGO build** (`pgo-bolt`,
  added 2026-12-03): every cell sits within ±3.5% of its `pgo` cell, and
  `pgo-bolt` beats the full `lto-pgo-bolt` triple on tokei (−6.47%) —
  see the `pgo-bolt` section below.

### PGO+BOLT analysis (cross-arch) (`pgo-bolt`, added 2026-12-03)

The `pgo-bolt` variant applies BOLT to a PGO build with no pipeline-injected
LTO. Its input uses the primer generate→use recipe minus all LTO flags
(`build-variant.sh` `pgo-bolt` branch; probe B8 recipe, Phase-6 lineage;
decision of record in the PB-family addendum of
`results/pgo-relocs-research.md`). Every cell shares the codegen universe of
its app's `pgo` cell: the pipeline injects no LTO flags into either, so both
inherit only the app manifest (thin LTO for tokei/typst, fat LTO + CGU=16
for ruff, none for ripgrep). State dirs are isolated
(`profiles/<app>/pgo-bolt/`), and inputs are preserved separately as
`artifacts/<app>/pgo-bolt-src/` so the audited `lto-pgo-bolt` inputs stay
untouched.

Input gates (PB3 — the `pgo-bolt` build-campaign task, not the
`PB3-seq-relocs-nolto` probe tag; 2026-12-03): all four apps bound.
`.text` vs the `pgo` cells: tokei 2,001,628 (+0.25%), typst 17,216,084
(−0.01%), ripgrep 2,330,044 (+0.35%), ruff 15,984,656 (+2.5%). Runtime
instruction counts are pgo-class everywhere. tokei's input executed 51.81
G vs the `pgo` cell's 49.29 G (+5.1%): the profile is bound but not
bit-identical — the primer profile is the `pgo-bolt` cell's own
instrumented build, not the `pgo`
cell's `app.profdata`. This is consistent with the probe's +4.0%
active-but-unexploitable-profile reading.

Cross-arch relay (bz-vl, container era): bz-vl ran the same `pgo-bolt`
recipe (x86_64-v1.0 container era; 30 runs; pins 12,15; cv ≤ 1.39%;
behavioral-output gate 5/5 VALID — outputs identical to the `pgo` siblings:
ripgrep counts, ruff diagnostics and tokei's summary byte-identical;
typst's PDF content-identical, metadata-only delta; exit 0; instruction
counts within ±1.7% of the `pgo` siblings, rg-literal −0.09%). Record:
`results/pgo-bolt-x86.md` (bz-vl commit ceb9f2a) — synced to this tree by
the coordinator.

Recipe: the BOLT input is the app's PGO build with the primer
generate→use binding flow (`PGO_BOLT_BINDING=primer`, the default), then
the standard BOLT pipeline. A `PGO_BOLT_BINDING=single-shot` knob consumes
the `pgo` cell's `app.profdata` in one pass. (Provenance: the `single-shot`
knob exists only in the bz-vl `build-variant.sh` lineage; opi6's
`build-variant.sh` implements the primer generate→use binding directly —
no knob.) Non-LTO generate→use binding
is proven at app scale: the bz-vl `pgo` cells use exactly that sequence,
and every cell's binding is gated by instruction counts. What remains open
is only whether single-shot `-Cprofile-use` binds in non-LTO builds (opi6
probes PB1–PB3 were probe-blind to non-LTO binding). See
`results/pgo-relocs-research.md` for the binding probes.

Decomposition (i) — does BOLT layout stack on PGO without pipeline LTO
(`pgo-bolt` vs `pgo`)? App-dependent, and small: wins on typst (−2.15%) and
ruff (−1.05%); losses on tokei (+3.44%) and ripgrep (+2.54% literal /
+1.18% regex). All five opi6 cells sit within ±3.5% at cv ≤ 0.62%. bz-vl
agrees: `pgo-bolt` never loses to its `pgo` parent beyond noise (ripgrep
−0.5/+0.2%, ruff −0.1%, typst −1.1%) and wins outright on tokei (−8.4%).
On opi6/tokei the loss is localized: the `pgo-bolt` recipe's pre-BOLT
intermediate is a fresh primer-profile recompilation (different crate
lineage), and the dominant loop
`SyntaxCounter::perform_multi_line_analysis` regenerates with spill/bounds
scaffolding — +9.0% dynamic instructions per iteration in that one
function, 104.5% of the measured +2.48 G/run instruction excess — while
BOLT itself is runtime-neutral (every function within 2σ of zero, C/B
wall ×0.9962 in the study's own re-measurement). Mechanism record: `results/perf-tokei-pgo-vs-bolt.md`.

Decomposition (ii) — does LTO help or hurt the stack (`pgo-bolt` vs
`lto-pgo-bolt`)? Not uniformly. `pgo-bolt` beats the full triple on tokei
(3,508.4 vs 3,750.9 ms, −6.47%) and edges typst (3,333.0 vs 3,356.4 ms,
−0.70%). LTO stays ahead on ripgrep (`pgo-bolt` is +5.36% literal / +2.43%
regex vs `lto-pgo-bolt`). On bz-vl, dropping LTO from the full stack helps
tokei (`pgo-bolt` is −14.0% vs `lto-pgo-bolt`, relative) and typst (−2.5%);
ripgrep is unchanged. ruff's sibling comparison runs against the
**archived** pre-fix `lto-pgo-bolt` row (commit a8e27ad: fat-LTO + BOLT
without effective PGO, see ‡ above) — the −14.79% figure carries that
caveat. It is not a comparison against true LTO+PGO+BOLT.

Cross-arch convergence:
- **Tokei:** `pgo-bolt` is the best tokei cell on BOTH machines, and LTO
  hurts the pgo+bolt stack for tokei-class workloads on both. opi6:
  `pgo-bolt` sits 6.47% ahead of `lto-pgo-bolt` (csv cross-check: −25.89%
  vs baseline; the table prints −25.9%). bz-vl: `pgo-bolt` is ~14% better
  than `lto-pgo-bolt` (relative, per results/pgo-bolt-x86.md).
  `pgo-bolt` is also the best container-era bz-vl cell for typst (bolded
  in the table).
- **Ruff localization:** ruff/`pgo-bolt` completed on bz-vl too (~23 min,
  no hang). Together with opi6's completion, the structural ruff hang is
  localized to fat-LTO × profile-use (the `lto-pgo` shape) on both
  architectures. The non-LTO(-env) profile-use shape completes on both.
- **Mechanism correlate:** both arches show a cold-text split footprint win
  at approximately equal instruction counts (bz-vl hot-window shrinks: rg
  2.57→0.57 MB, ruff 18.4→4.7 MB, tokei 2.28→0.40 MB, typst 20.0→2.1 MB —
  an i-cache/ITLB/footprint story, not skipped work; the same shrink occurs
  in ripgrep and ruff without a wall-time change vs `pgo`, so only tokei
  converts it into time).

Context (shared session store, provenance-disclosed, still true): bz-vl's
tokei `pgo-bolt` run reused shared state dirs (`profiles/tokei/bolt/`,
`artifacts/tokei/bolt-src`) and overwrote its bolt input — a deliberate
deviation from opi6's isolated `pgo-bolt-src` layout. `bolt-src` is shared
and overwritten per app, so pgo-bolt builds of the same app must not run in
parallel. tokei's `lto-pgo-bolt` input was overwritten during this work;
the final benched artifacts are unaffected. Profile provenance (bz-vl): all
`app.profdata` and `bolt/primer.profdata` files were regenerated same-day,
so the pgo, lto-pgo, and pgo-bolt cells used same-day profiles.

Matrix state: each platform table presents 35 cells — bz-vl: 33 measured from raw + 2 † blocked; opi6: 33 measured from raw + 1 ‡ archived (a8e27ad) + 1 † blocked.

## Case study: tokei-kernel — why BOLT regressed (+7.5%, native era)

tokei is the one workload where BOLT-on-baseline regresses. Counter and
scaling-sweep evidence (`scripts/72`, `scripts/74`; `results/perfstat-tokei.csv`,
`results/scaling-sweep/`) traces it to a **parallel-efficiency loss, not
codegen**:

**perf stat** (P-cores 0–7, `-r 10`): the BOLT binary is strictly better
on-CPU — cycles −8.9%, instructions −1.5%, IPC +8.0% (2.41 vs 2.23),
L1-icache misses per k-instruction −25%.

**Scaling sweep** (wall time vs CPU width, Amdahl fit `wall(w) = S + P/w`):

| variant | w=1 | w=2 | w=4 | w=8 | w=16 | serial S | serial % @w=8 |
|---|---|---|---|---|---|---|---|
| baseline | 4,711 ms | 2,170 ms | 1,144 ms | 1,086 ms | 751 ms | 246 ms | 22.6% |
| bolt | 3,955 ms | 2,016 ms | 1,118 ms | 1,004 ms | 700 ms | **380 ms** | **37.9%** |
| lto-pgo | 3,637 ms | 1,857 ms | 986 ms | 941 ms | 654 ms | 341 ms | 36.2% |

At width 1 (zero contention possible) BOLT is **16% faster** than baseline —
a pure per-thread codegen win. But its **serial/contended fraction grew +54%**
(246 → 380 ms), and at width 8 that cost dominates: 37.9% of wall is serial,
so the 16%-faster parallel part cannot pay for it. Effective parallelism
(task-clock ÷ wall) drops from 7.4× to 6.4×.

**Mechanism** (source inspection): tokei merges per-file results through a
single global `parking_lot::Mutex` (`utils/fs.rs`) fed by a crossbeam channel.
Baseline workers process files slower → merge arrivals spread out → low
contention. BOLT workers arrive faster → lock contention grows non-linearly,
and the Amdahl fit absorbs that as a larger serial cost. A minor addition: the
12.3 MB unstripped+relocs binary loads slower than the 5.6 MB baseline.

**Contrast with typst**: compute-bound workloads convert faster-per-thread
directly into wall wins (corrected typst BOLT-on-PGO: −2.4% cycles, −11.2%
wall; native era). Serialization-bound workloads (tokei) convert it into
contention. The same BOLT transform, opposite wall outcome — the
discriminator is the workload's serial-fraction structure, not the BOLT
flags (split vs no-split made no measurable difference here).

**What would fix tokei**: shard the per-thread aggregation and merge once at
the end; use a faster hasher for the language maps (SipHash → FxHash/ahash).
Both are app-level changes — BOLT flag tuning cannot address global-mutex
serialization.

## Phase 6 — rustc self-optimization (PGO)

The compiler itself was optimized with bootstrap-managed PGO
(`rust.profile-generate` → training → `rust.profile-use`, stage2 flow) and
registered as the `research-pgo` toolchain next to the plain `research-base`.
Training workload: clean release builds of all four target apps.

`scripts/70-compile-bench.sh` measures clean-release-build wall time of each
app under both toolchains (`results/compile-times.md`).

### Results: rustc compile time — base vs PGO vs PGO+BOLT

| App build | research-base | research-pgo | research-pgo-bolt |
|---|---|---|---|
| ripgrep | 8.74 s | 7.81 s (−7.8%) | 7.67 s (−9.8%) |
| ruff | 229.7 s | 225.4 s (−1.9%) | 222.6 s (−3.1%) |
| tokei | 15.8 s | 13.2 s (**−16.6%**) | 13.7 s (−12.0%) |
| typst | 165.1 s | 158.4 s (−3.9%) | 154.8 s (**−6.3%**) |

(median clean-release-build wall time, 2 runs, i7-13700. BOLT-on-PGO adds a
further −1…−2.5% on three of four apps; tokei is the exception where BOLT
gives back ~4 points of the PGO win — consistent with its
parallel-efficiency sensitivity.)

Note: the rustc executable is a thin launcher (~0.3 KB `.text`); the compiler
code lives in `librustc_driver.so` — research-base 112,396 KB vs research-pgo
112,313 KB `.text` (PGO reshapes layout, size ~unchanged). App `.text` sizes
are in the combined results table above.

Caveats: the PGO profile was trained on exactly these four builds
(train = test again), so gains on unseen workloads will be smaller than the
upper bound shown here — rust-lang's own dist PGO reports single-digit
percent wins on general workloads. The instrumented-training step also required
two bootstrap quirks worth knowing: `profile-generate` only applies at
**stage 2**, and `[target.<triple>] rustflags` **shadows** `[rust] rustflags`.

### Phase 6b: BOLT of `librustc_driver` — completed after root-causing

The first attempts crashed: the instrumented driver **SIGSEGVs rustc**
deterministically (small build-script crates profiled fine; larger compiles
crashed) and later produced a deterministic LLVM mid-end miscompile
(`memchr` → `LLVM ERROR: Invalid size request on a scalable vector` from
`ArgumentPromotionPass`).

**Root cause** (gdb exit-breakpoint backtrace + relocation audit, full record
in `results/segv-investigation.md`): **two independent issues, now separated**:

1. **Training SIGSEGV** (regex-syntax, `-j24`, no swap): memory exhaustion —
   each rustc process maps the ~836 MB instrumented driver plus its own heap;
   24 concurrent processes exceeded the no-swap 30 GB host. Fixed by enabling
   15 GiB swap; the identical training then passed. (An earlier note in this
   file claimed the fix was an "emit-relocs LLVM rebuild" — that rebuild was a
   silent no-op due to a cmake cache-skip bug and is NOT part of the fix.)
2. **memchr miscompile** (`LLVM ERROR: Invalid size request on a scalable
   vector`, deterministic): BOLT-rewrite corruption of this driver — present
   even in a pure rewrite with all transforms disabled — associated with
   degenerate zero-size `.cold` stubs carrying **zero relocations** and data
   objects in their padding regions (611 object-hash collisions). A fresh
   instrument+train cycle (with swap) produced a driver that passes memchr and
   regex-syntax; BOLT rewriting this artifact is therefore *nondeterministically*
   unreliable — validate every output.

**Fix applied**: 15 GiB swap + fresh instrument/train/optimize cycle
(`scripts/26-bolt-rustc.sh`). The aarch64 LLVM build keeps
`-Wl,--emit-relocs` linker flags on LLVM's own tools; note `-Wa,--emit-relocs`
is invalid for GNU as and was removed.

**Results** (median clean-release-build wall time, 2 runs): BOLT on the PGO'd
compiler adds a further −1…−2.5% over PGO alone on three of four apps
(ripgrep −9.8%, ruff −3.1%, typst −6.3% vs baseline); tokei gives back ~4
points (−12.0% vs −16.6%), consistent with its parallel-efficiency
sensitivity. See the Phase 6 results table above.

Operational notes: instrumentation peak ~25.6 GB RSS — run with swap; objcopy
`--strip-debug --keep-file-symbols` avoids the debuginfo OOM while keeping
the FILE symbols BOLT requires; jemalloc `LD_PRELOAD` applies only to
`llvm-bolt`. The full attempt history (including the invalid
memory-pressure theory, refuted by a serial `-j1` reproduction) is preserved
in `results/segv-investigation.md`.

## Input-binary integrity audit

Because the `bolt` / `lto-pgo-bolt` variants each rebuild their BOLT input
(relocs + unstripped), we verified — per the typst incident — that every input
actually carried the codegen it was supposed to have. Method: `.text` section
fingerprint (all `.text*` + `.bolt.org.text`) of every artifact, plus
`perf stat` instruction counts.

1. **`lto-pgo-bolt` inputs vs `lto-pgo` artifacts** — byte-exact `.text` match
   for ripgrep (2,461,421), ruff (17,197,856), tokei (2,199,254): all three
   inputs carried full PGO codegen. typst was the sole offender (input 25.75 MB
   vs expected 19.43 MB — no-PGO build; fixed and re-measured, see below).
2. **`bolt` inputs vs `baseline` artifacts** — BOLT preserves its input's
   `.text` in `.bolt.org.text`, which matched the baseline `.text` byte-exact
   for all four apps (e.g. ripgrep 2,810,582, ruff 20,559,712): no PGO/LTO
   contamination of BOLT-only inputs.
3. **Toolchain-rebuild boundary**: ripgrep's `baseline`/`lto` artifacts predate
   the stage1 rebuild that added the profiler runtime. Closed with data:
   (a) the post-rebuild `bolt` input preserved `.text` byte-identical to the
   pre-rebuild baseline artifact; (b) `perf stat` on ripgrep `lto` (pre) vs
   `lto-pgo` (post) shows only the expected PGO inlining delta
   (instructions −4.4%, L1-icache misses −13.5%) — no unrelated codegen shift.
4. **`perf stat` cross-check on typst** (`lto-pgo` vs `lto-pgo-bolt`): the
   broken input executed 19.92 G instructions ≈ baseline (19.95 G) instead of
   the PGO build's 17.36 G — this counter signature (plus `.text` size) is the
   fast way to detect missing-PGO builds. Saved in
   `results/perfstat-typst.csv`.
5. **`pgo-bolt-src` inputs vs `pgo` artifacts (opi6 arm64, 2026-12-03)** — same
   audit for the new variant: `.text` fingerprints sit at the `pgo` cells
   (tokei 2,001,628 +0.25%; typst 17,216,084 −0.01%; ripgrep 2,330,044
   +0.35%; ruff 15,984,656 +2.5%) and runtime counters are pgo-class (tokei
   51.81 G vs 49.29 G; ruff 83.27 G vs 83.30 G). tokei's +5.1% instruction
   delta shows the profile bound but not bit-identical: the primer profile is
   the cell's own instrumented build, not the `pgo` cell's `app.profdata`.
   (Consequence quantified in `results/perf-tokei-pgo-vs-bolt.md`: the
   rebuild's excess concentrates in one hot function — +9.0% dynamic
   instructions per iteration — and BOLT applied on top is runtime-neutral.)

6. **`pgo-bolt` inputs vs `pgo` artifacts (bz-vl container era,
   2026-12-03, container flow)** — all four inputs bind pgo-class code. The
   perf'd pair per app is the pre-BOLT input
   (`artifacts/<app>/bolt-src/<bin>`) vs the `pgo` artifact. tokei's gate:
   input `.text` 2,197.5 KB vs the pgo anchor's 2,222.0 KB, and 56.91 G
   instructions vs 55.94 G (+1.7%). Per-cell input `.text` table in
   `results/pgo-bolt-x86.md`.

Corrected typst result (native era): `lto-pgo-bolt` = −11.2% (ties
`lto-pgo` at −11.6%; the residual 0.4 pt is the unstripped+reloc binary's
loader startup). Container era: typst `lto-pgo-bolt` = −16.3%. The invalid
artifact is preserved at `artifacts/typst/lto-pgo-bolt-old-invalid/`.

## Caveats & notes (methodology)

- std is not instrumented (app-level PGO only); rustc's own dist PGO
  instruments std too — recorded as a known limitation.
- Training profile is collected from a non-LTO instrumented build and consumed
  by both `pgo` and `lto-pgo` builds (function-name keyed; standard practice).
- Training = benchmark workload (same corpus); measures best-case
  generalization.
- BOLT variants are validated (`--version` + a training run) before timing.
- `pgo-bolt` (added 2026-12-03) applies BOLT to a PGO build with no
  pipeline-injected LTO. Every cell shares the codegen universe of its app's
  `pgo` cell — both inherit only the manifest settings: thin LTO for
  tokei/typst, fat LTO + CGU=16 for ruff (its "no LTO" is manifest-qualified),
  none for ripgrep. Input audits: items 5 and 6 in the Input-binary
  integrity audit section.
- BOLT binaries are unstripped + carry relocs → their sizes are not
  comparable.
- typst is linked with `ld.lld` (all its variants) and had `strip = true`
  removed from its manifest (metadata only) to allow `--emit-relocs`.
- Benchmark commands must keep CV < ~5%; otherwise rerun (script gate: rerun
  manually if `cv_pct` in results.csv exceeds 5).
- tokei numbers retain CV ≈ 5% (syscall-heavy parallel walk; native-era
  x86); effects cross-checked by two independent runs.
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
