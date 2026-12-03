# rust-research — LTO / PGO / BOLT on real Rust applications

Measures the runtime effect of Full (fat) LTO, PGO (instrumentation-based), and
LLVM-BOLT (instrumentation-based) — individually and combined — on four real
Rust applications, using a purpose-built toolchain:

- **LLVM 21.1.8** built from source (`llvmorg-21.1.8`, projects: clang, lld, bolt)
- **rustc 1.94.1** built from source against that stock LLVM
  (bootstrap `llvm-config` external-LLVM configuration, no rust patches)
- Applications built with the resulting `research` toolchain

Hosts: `bz-vl` (x86_64, i7-13700, 24 threads, Ubuntu 26.04; benchmarks pinned
to the 8 physical P-cores, `taskset -c 0-7`) and `opi6` (aarch64 hybrid;
benchmarks pinned to the 2.3 GHz Cortex-A720 pair, `taskset -c 6,7` — see the
arm64 results section). Pinning is host-derived in `scripts/env.sh`.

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
scripts/           numbered pipeline (bz-vl natively; opi6 containerized)
  env.sh           shared paths + host-derived CPU pinning
  10-build-llvm.sh       LLVM 21.1.8 from source
  20-build-rustc.sh      rustc 1.94.1 vs external LLVM, toolchain "research"
  30-fetch-apps.sh       pinned app clones + corpora
  build-variant.sh       one app × one variant (PGO/BOLT pipelines)
  40-build-all.sh        all 4 apps × 7 variants
  50-bench.sh            hyperfine, 30 runs, pinned per env.sh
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

### `.text` size changes (Δ vs baseline `.text`)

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

### Key findings
- **PGO is the biggest lever for compute-heavy apps**: ruff −24%, typst −10%,
  tokei −12%. ripgrep's literal search (I/O + SIMD memchr bound) sees nothing.
- **Fat LTO on top of project defaults is small or negative**: helps regex-heavy
  ripgrep slightly (−1.6%), hurts tokei (+2.8%). Several projects already ship
  thin LTO, so "baseline" is stronger than a raw `--release`.
- **BOLT stacks safely on PGO when the input build is correct**: corrected
  lto-pgo-bolt ties lto-pgo on typst (−11.2% vs −11.6%; the gap is the
  unstripped+reloc binary's loader startup). The earlier apparent backfire
  (−5.2%) was traced to an input build that had silently missed its PGO
  codegen — `perf stat` showed instruction counts at baseline level
  (19.92 G vs the PGO build's 17.36 G) and `.text` at 25.7 MB vs 19.4 MB.
  Rebuilt correctly, BOLT preserves the instruction stream exactly and even
  trims cycles ~2%. tokei remains the one genuine BOLT-on-baseline
  regression (+7.5%).
- **Full stack wins where PGO dominates**: ruff −25.4%, ripgrep-regex −6.0%.
- **Code size**: fat LTO trims `.text` 5–9%; PGO compounds the reduction when
  stacked on LTO (−12…−21% — inlining removes code rather than moving it).
  BOLT outputs grow from relocation/metadata and the preserved original text,
  so their `.text` is not directly comparable (see table above).
- App manifests matter: tokei/typst enable thin LTO in their release
  profiles; **ruff enables fat LTO** (`lto = "fat"`, `codegen-units = 16` —
  corrected 2026-12-03; earlier wording said thin LTO for ruff, contradicted
  by the pinned manifest). Baseline variants are therefore "project-tuned".

### Caveats

- tokei's `lto` variant is **bimodal across measurement sessions**
  (~960 ms vs ~1,110 ms states; CV up to 6.7%) — the +2.8% figure quotes the
  fast state; treat the lto tokei cell as ±10%.
- tokei's BOLT training ran unpinned in an early attempt; the final binary
  used pinned training. ripgrep/ruff BOLT training ran unpinned throughout
  (profiles are valid either way — train=test held for all).
- Training = benchmark workload (same corpus); measures best-case generalization.
- std is not instrumented (app-level PGO only).
- BOLT binaries are unstripped + carry relocs → their sizes are not comparable.
- typst is linked with `ld.lld` (all its variants) and had `strip = true`
  removed from its manifest (metadata only) to allow `--emit-relocs`.
- tokei numbers retain CV ≈ 5% (syscall-heavy parallel walk); effects
  cross-checked by two independent runs.

## Results (arm64, Cortex-A720 pair)

Machine: opi6 (aarch64 hybrid big.LITTLE). The only comparable quiet unit is
the 2.3 GHz Cortex-A720 pair = CPUs 6,7 (measured ~50–82 IRQs/5 s vs 1,683 on
cpu0). Toolchain: same research stack built for aarch64 (research rustc stage1
on LLVM 21.1.8). PGO/BOLT training and all benchmarks are pinned to CPUs 6,7
(`env.sh` derives the pin from the host; `scenarios.sh` reads it). App builds
themselves run unpinned (cargo uses all cores). Median wall time of 30
hyperfine runs; CVs ≤ 3% across all cells. Each cell: **Δ wall time vs
baseline · binary `.text` size (KB, all `.text*` sections)**. The PGO+BOLT
column's Δ% is vs the 2026-12-03 uniform-session baselines in
`results/results.csv` (see the § note below).

| Scenario | baseline | full-LTO | PGO | LTO+PGO | BOLT | PGO+BOLT | LTO+PGO+BOLT |
|---|---|---|---|---|---|---|---|
| rg-literal (ripgrep) | 1,206 · 2,432 | −1.3% · 2,258 | −4.5% · 2,268 | −6.6% · 2,009 | −3.1% · 4,932* | −1.6% · 4,630* | **−7.3%** · 4,072* |
| rg-regex (ripgrep) | 2,241 · 2,432 | −1.5% · 2,258 | −5.2% · 2,268 | −6.7% · 2,009 | −3.4% · 4,932* | −4.8% · 4,630* | **−7.0%** · 4,072* |
| ruff-check (ruff) | 12,044 · 16,620 | −0.4% · 15,379 | −23.3% · 15,224 | blocked† | −4.8% · 33,644* | **−24.1%**§ · 31,658* | −10.7%‡ · 35,336* |
| tokei-kernel (tokei) | 4,743 · 2,166 | −0.2% · 1,900 | **−28.2%** · 1,950 | −20.3% · 1,756 | −10.8% · 4,377* | −25.9% · 3,965* | −20.2% · 3,554* |
| typst-compile (typst) | 3,950 · 20,292 | −1.1% · 19,097 | −17.8% · 16,815 | −18.5% · 16,116 | −6.9% · 40,996* | **−19.9%** · 34,070* | −17.7% · 32,612* |

\* BOLT outputs keep the original text (`.bolt.org.text`) plus the reordered
hot code, so a BOLT output's `.text` total is roughly the input's `.text`
duplicated — the ~2× ratios here (vs +13–32% on x86) mean the rewritten copy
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
closure (2026-12-03 superseded: 35 cells, 34 measured, see the
`pgo-bolt` section below).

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
(58.16 G / 17.76 G).

§ `pgo-bolt` (added 2026-12-03) applies BOLT to a PGO build with no
pipeline-injected LTO. For ruff this is qualified: the upstream manifest
already sets `lto = "fat"` + `codegen-units = 16` in `[profile.release]`, so
ruff's `pgo-bolt` input inherits the app-manifest fat-LTO — the same codegen
universe as ruff's `pgo` cell. The pipeline adds no LTO flags to either
cell. The PGO+BOLT column was measured 2026-12-03; its Δ% is computed
against the uniform-session baselines in `results/results.csv`, not the
older original-era baseline medians printed in the table's first column
(typst's −19.9% is vs the 4161.7 ms uniform-session baseline, not the
3,950 ms figure printed in the original-era row). Deltas are era-stable
(cells measured in both eras agree within ≤1.64 pp) and the best-cell
bolding holds in both eras. See Caveats & notes and the `pgo-bolt`
section below.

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
- All 28 live cells were re-measured in one uniform session 2026-12-02
  23:49 → 2026-12-03 00:48 UTC (30 runs/cell, CPUs 6,7); see
  `results/re-measure-2026-12.md` for the cross-era stability table. The
  uniform session ran host-side under the `performance` governor (the old
  era was containerized under `schedutil`). The published table above keeps
  its original-era numbers; per-variant deltas moved ≤1.64 pp.

### arm64 findings

- **PGO is the dominant lever on the A720 pair**: tokei −28.2% (x86 −11.7%),
  typst −17.8% (x86 −10.1%), ruff −23.3% (x86 −23.7%). ripgrep-literal gains
  modestly (−4.5%) where x86 saw ~0.
- **ripgrep's literal scenario gains here where x86 saw ~0** (−4.5% PGO,
  −7.3% full stack vs +1.0%/−0.9% on x86). Two-core execution changes the
  bottleneck mix — the corpus no longer fits the same I/O+memchr-dominated
  profile.
- **tokei's BOLT-on-baseline regression flips sign on arm64** (−10.8% here
  vs +7.5% on x86), and the rebuilt `lto-pgo-bolt` now ties `lto-pgo`
  (−20.2% vs −20.3%) where x86's full stack paid ~2 pt vs its lto-pgo
  (−1.9% vs +0.3%).
- **Fat LTO on project-tuned baselines stays ≈neutral** (−0.2…−1.5%),
  consistent with x86.
- **The primer recipe fixes the full stack where the toolchain allows it**:
  rebuilt `lto-pgo-bolt` = **−20.2%** (tokei) and **−17.7%** (typst), within
  0.82 pt of their `lto-pgo` cells; BOLT outputs counter-verified pgo-class
  (58.16 G / 17.76 G). ruff cannot complete the recipe — rustc hangs in
  codegen of specific crates with `-Cprofile-use` active (six launches:
  four stalls + one external interruption + one coordinator-directed
  drop, blocked final; see `results/arm64-incidents.md`) — so its
  ‡ cell keeps the archived pre-fix measurement (−10.7%, fat-LTO + BOLT
  without effective PGO). ripgrep's input was audit-valid, and its
  full-stack results (−7.0…−7.3%) are the arm64 equivalent of x86's −6.0%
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

### PGO+BOLT without pipeline LTO (`pgo-bolt`, added 2026-12-03)

The `pgo-bolt` variant applies BOLT to a PGO build with no pipeline-injected
LTO. Its input uses the primer generate→use recipe minus all LTO flags
(`build-variant.sh` `pgo-bolt` branch; decision of record in the PB-family
addendum of `results/pgo-relocs-research.md`). Every cell shares the codegen
universe of its app's `pgo` cell: the pipeline injects no LTO flags into
either, so both inherit only the app manifest (thin LTO for tokei/typst,
fat LTO + CGU=16 for ruff, none for ripgrep). State dirs are isolated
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

Decomposition (i) — does BOLT layout stack on PGO without pipeline LTO
(`pgo-bolt` vs `pgo`)? App-dependent, and small: wins on typst (−2.15%) and
ruff (−1.05%); losses on tokei (+3.44%) and ripgrep (+2.54% literal /
+1.18% regex). All five cells sit within ±3.5% at cv ≤ 0.62%.

Decomposition (ii) — does LTO help or hurt the stack (`pgo-bolt` vs
`lto-pgo-bolt`)? Not uniformly. `pgo-bolt` beats the full triple on tokei
(3,508.4 vs 3,750.9 ms, −6.47%) and edges typst (3,333.0 vs 3,356.4 ms,
−0.70%). LTO stays ahead on ripgrep (`pgo-bolt` is +5.36% literal / +2.43%
regex vs `lto-pgo-bolt`). ruff's sibling comparison runs against the
**archived** pre-fix `lto-pgo-bolt` row (commit a8e27ad: fat-LTO + BOLT
without effective PGO, see ‡ above) — the −14.79% figure carries that
caveat. It is not a comparison against true LTO+PGO+BOLT.

Cross-arch relay (bz-vl): bz-vl ran the same `pgo-bolt` recipe (x86_64-v1.0
container era; 30 runs; pins 12,15; cv ≤ 1.39%; behavioral-output gate 5/5
VALID — outputs identical to the `pgo` siblings, exit 0, instruction counts
within ±1.7% of the `pgo` siblings). Record: `results/pgo-bolt-x86.md`
(bz-vl commit ceb9f2a) — synced to this tree by the coordinator.

bz-vl medians, Δ vs each cell's own baseline. Cross-arch comparisons are
percent-vs-own-baseline only — never compare raw ms across machines.
rg-literal 426.8 ms (−3.0%); rg-regex 777.0 ms (−6.3%); ruff-check
4390.5 ms (−23.1%); tokei-kernel 1654.2 ms (−28.1%); typst-compile
1448.3 ms (−18.4%).

- **Tokei convergence:** `pgo-bolt` is the best tokei cell on BOTH
  machines. opi6: −25.89% vs baseline, and 6.47% ahead of
  `lto-pgo-bolt`. bz-vl: −28.1%, with `lto-pgo-bolt` ~14% worse than
  `pgo-bolt`. The cross-arch direction agrees: LTO hurts the pgo+bolt
  stack for tokei-class workloads.
- **Ruff localization:** ruff/`pgo-bolt` completed on bz-vl too (~23 min,
  no hang). Together with opi6's completion, the structural ruff hang is
  localized to fat-LTO × profile-use (the `lto-pgo` shape) on both
  architectures. The non-LTO(-env) profile-use shape completes on both.
- **Mechanism correlate:** both arches show a cold-text split footprint
  win at approximately equal instruction counts.

Context (shared session store, provenance-disclosed, still true): bz-vl's
tokei `pgo-bolt` run reused shared state dirs (`profiles/tokei/bolt/`,
`artifacts/tokei/bolt-src`) and overwrote its bolt input — a deliberate
deviation from opi6's isolated `pgo-bolt-src` layout.

Matrix state: 35 cells (5 scenarios × 7 variants): 33 live + 1 archived
(ruff `lto-pgo-bolt` ‡); 34 measured rows ship in `results.csv`, and only
ruff/`lto-pgo` remains blocked (†).

## Case study: tokei-kernel — why BOLT regressed (+7.5%)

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
wall). Serialization-bound workloads (tokei) convert it into contention. The
same BOLT transform, opposite wall outcome — the discriminator is the
workload's serial-fraction structure, not the BOLT flags (split vs no-split
made no measurable difference here).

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
5. **`pgo-bolt-src` inputs vs `pgo` artifacts (opi6, 2026-12-03)** — same
   audit for the new variant: `.text` fingerprints sit at the `pgo` cells
   (tokei 2,001,628 +0.25%; typst 17,216,084 −0.01%; ripgrep 2,330,044
   +0.35%; ruff 15,984,656 +2.5%) and runtime counters are pgo-class (tokei
   51.81 G vs 49.29 G; ruff 83.27 G vs 83.30 G). tokei's +5.1% instruction
   delta shows the profile bound but not bit-identical: the primer profile is
   the cell's own instrumented build, not the `pgo` cell's `app.profdata`.

Corrected typst result: `lto-pgo-bolt` = −11.2% (ties `lto-pgo` at −11.6%;
the residual 0.4 pt is the unstripped+reloc binary's loader startup). The
invalid artifact is preserved at `artifacts/typst/lto-pgo-bolt-old-invalid/`.

## Caveats & notes (methodology)

- std is not instrumented (app-level PGO only); rustc's own dist PGO
  instruments std too — recorded as a known limitation.
- Training profile is collected from a non-LTO instrumented build and consumed
  by both `pgo` and `lto-pgo` builds (function-name keyed; standard practice).
- BOLT variants are validated (`--version` + a training run) before timing.
- `pgo-bolt` (added 2026-12-03) applies BOLT to a PGO build with no
  pipeline-injected LTO. Every cell shares the codegen universe of its app's
  `pgo` cell — both inherit only the manifest settings: thin LTO for
  tokei/typst, fat LTO + CGU=16 for ruff (its "no LTO" is manifest-qualified),
  none for ripgrep. Input audits: item 5 in the Input-binary integrity audit
  section.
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
