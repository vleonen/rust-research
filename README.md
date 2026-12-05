# rust-research — LTO / PGO / BOLT on real Rust applications

Measures the runtime effect of Full (fat) LTO, PGO (instrumentation-based), and
LLVM-BOLT (instrumentation-based) — individually and combined — on four real
Rust applications, using a purpose-built toolchain:

- **LLVM 21.1.8** built from source (`llvmorg-21.1.8`, projects: clang, lld, bolt)
- **rustc 1.94.1** built from source against that stock LLVM
  (bootstrap `llvm-config` external-LLVM configuration, no rust patches)
- Applications built with the resulting `research` toolchain

Results come from two hosts — one x86_64, one arm64 — described in the
Environment sub-sections under [Results](#results-unified-build-generation-2026-12-04).
Pinning is host-derived in `scripts/env.sh`.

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
| `baseline` | `--release` defaults + universal artifact flags (see standing rule below); the manifest `[profile.release]` LTO applies (ruff fat, tokei/typst thin — see the results-table footnotes) |
| `lto` | `CARGO_PROFILE_RELEASE_LTO=fat`, `CODEGEN_UNITS=1`, + universal artifact flags |
| `pgo` | `-Cprofile-generate` → training → `llvm-profdata merge` → `-Cprofile-use` + universal artifact flags (use pass omits the STRIP override — see standing rule) |
| `pgo-bolt` | BOLT layout pass over the `pgo` artifact (no pipeline-injected LTO; the parent's manifest LTO is inherited — ruff fat, tokei/typst thin) |
| `lto-pgo` | LTO + PGO + universal artifact flags (use pass omits the STRIP override — see standing rule) |
| `bolt` | BOLT layout pass over the `baseline` artifact |
| `lto-pgo-bolt` | BOLT layout pass over the `lto-pgo` artifact |

**Standing build rule (unified build generation, 2026-12-04).** Every
landed artifact — including `baseline` — links with the research
toolchain's own `ld.lld` (`-Clink-arg=-B$LLVM_BIN
-Clink-arg=-fuse-ld=lld -Clink-arg=-Wl,--emit-relocs`). Baseline/LTO
cells keep `CARGO_PROFILE_RELEASE_STRIP=none`. The `pgo`/`lto-pgo` use
passes OMIT that override (2026-12-04 amendment): with the override set,
single-shot `-Cprofile-use` binds inertly on manifest-LTO apps — the
cargo-profile strip setting is the binding breaker, isolated by one-
variable probes and recorded in
`results/build-standardization-2026-12.md`. Unstripped payload on those
cells is carried by cargo defaults (no app manifest strips). Artifacts
land only through `85-artifact-gate.sh` (reloc-section check, BOLT
lineage fingerprint, linker-probe provenance, `--version`, sha256
record). PGO binding is gated, not forced by a build recipe:
`86-binding-gate.sh` measures it (interleaved instruction-count leg +
`.cold`-symbol leg) and stamps `binding.pass`; BOLT cells consume their
parent's gated artifact directly (`bolt`←`baseline`, `pgo-bolt`←`pgo`,
`lto-pgo-bolt`←`lto-pgo`; no cargo, no `-src` intermediates) and are
stamped by `87-bolt-parity-gate.sh` (`parity.pass`). `50-bench.sh`
refuses to measure unstamped cells. Gate evidence lives under
`results/raw-perf/unified-gates/`. The old primer generate→use recipe is
removed from `build-variant.sh`; it remains reachable in git as the
documented recovery runbook: `git show c5ac09e:scripts/build-variant.sh`
(lines 93–189).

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
  gate-lib.sh            shared gate helpers
  85-artifact-gate.sh    relocs/lineage/provenance gate (only path that lands an artifact)
  86-binding-gate.sh     PGO binding gate (instruction-count leg + .cold leg)
  87-bolt-parity-gate.sh BOLT parity gate (lineage/behavior/instruction/determinism)
  50-bench.sh            hyperfine, 30 runs, pinned per env.sh
  60-report.py           results.csv + summary.md
  61-unified-tables.py   per-platform README table fragments (hard-fail gates)
llvm/              LLVM source / build / install
rust/              rust-lang/rust checkout + build
apps/              pinned app checkouts
corpora/           linux-6.12, cpython, typst-doc
profiles/          *.profdata, *.fdata (small, kept)
artifacts/         final binaries per app × variant
results/           raw hyperfine JSON, results.csv, summary.md
```

## Results (unified build generation, 2026-12-04)

One measurement era, one marked exception. Every measured cell below was
produced by the unified build generation (standing rule above) on
2026-12-04: 33 measured cells per host, RUNS=30, WARMUP=2. One
same-day supplement: the x86_64 ripgrep `pgo`-family cells were rebuilt
under the D10 amendment and re-timed after their session, and the
x86_64 table below carries the re-timed numbers (refresh note there).
The arm64 table's single ‡ row is NOT from this era —
it is the archived pre-standardization cell, carried only for matrix
completeness and marked as archived in its footnote (provenance note
below).
Each cell: **Δ wall time vs baseline · binary `.text` size (KB, all
`.text*` sections) · effective LTO mode** (`—` = no LTO; the third field
is the manifest × recipe result, not a per-cell measurement — see the
footnotes under each table). Gates: every artifact passed `85`; every
pgo/lto-pgo cell passed the `86` binding gate; every BOLT cell passed the
`87` parity gate (behavioral outputs byte-identical to the parent cell,
modulo typst PDF metadata). The full validation-leg scorecard, per-cell
gate evidence, and the cross-era drift analysis live in
`results/build-standardization-2026-12.md` and
`results/raw-perf/unified-gates/`.

> The 2026-12-04 restructure removed every pre-unification measurement
> table from this README; those numbers remain recoverable in git history
> and in the `results/*.md` era records.

<!-- BEGIN results tables: assembled by scripts/61-unified-tables.py --insert-into; do not hand-edit -->
<!-- fragment:arm64 -->
| Scenario | baseline | full-LTO | PGO | LTO+PGO | BOLT | PGO+BOLT | LTO+PGO+BOLT |
|---|---|---|---|---|---|---|---|
| rg-literal (ripgrep) | 1,334 · 2,427 · — | −1.5% · 2,258 · fat | −3.3% · 2,263 · — | −5.8% · 2,009 · fat | −1.6% · 4,926* · — | −4.6% · 4,609* · — | **−6.2%** · 4,072* · fat |
| rg-regex (ripgrep) | 2,366 · 2,427 · — | −1.1% · 2,258 · fat | −5.1% · 2,263 · — | **−6.1%** · 2,009 · fat | −2.7% · 4,926* · — | −5.2% · 4,609* · — | −6.0% · 4,072* · fat |
| ruff-check (ruff) | 11,955 · 16,626 · fat | −0.7% · 15,361 · fat ᵃ | −23.4% · 15,214 · fat | blocked† · fat | −4.4% · 33,626* · fat | **−23.9%** · 30,867* · fat | −10.0%‡ · 35,336* · fat |
| tokei-kernel (tokei) | 4,785 · 2,161 · thin | −0.0% · 1,895 · fat | −26.6% · 1,938 · thin | −19.6% · 1,750 · fat | −9.7% · 4,372* · thin | **−27.4%** · 3,934* · thin | −20.1% · 3,538* · fat |
| typst-compile (typst) | 3,936 · 20,293 · thin | −1.4% · 19,090 · fat | −17.9% · 16,626 · thin | −18.2% · 15,954 · fat | −6.9% · 40,996* · thin | −18.5% · 33,693* · thin | **−18.8%** · 32,299* · fat |

\* BOLT outputs keep the original text (`.bolt.org.text`) plus the
reordered hot code, so their `.text` totals are not directly
comparable to other variants.
\† ruff `lto-pgo` is blocked: the archived-era launches stalled in
rustc codegen (six launches: four stalls, one external interruption,
one coordinator drop; see results/arm64-incidents.md). The 2026-12-05
re-investigation did not reproduce it on bz-vl under three
constructions, including the archived flag shape; the aarch64 wedge
axis is untested; see results/ruff-lto-pgo-hang.md.
\‡ ruff `lto-pgo-bolt` keeps its archived Dec-1 measurement of a
pre-fix binary (csv source: `archived (a8e27ad)`); it measures
fat-LTO + BOLT without effective PGO — see
results/arm64-incidents.md.
\· Third field = effective LTO mode of that binary (manifest
profile × recipe; identical on both hosts); `—` = no LTO. The
full-LTO family forces fat + cgu 1 via env; the STRIP env in the
baseline recipe does not suppress the manifest `lto` key (cargo
1.100.1 flag probe — results/lto-mode-manifest-probe.md). BOLT
binaries inherit their parent's codegen (layout passes); only
ripgrep's baseline is LTO-free.
\ᵃ ruff's full-LTO cell keeps the same fat LTO as its baseline —
that column's ruff delta is codegen-unit width (default 16→1),
not LTO on/off; tokei/typst full-LTO deltas are thin→fat.
ripgrep has no manifest `lto` key — the manifest-level reason it
is the D10 binding exception (results/build-standardization-2026-12.md,
D10).

Matrix state: 35 presented cells — 33 measured from raw + 1 ‡ archived (csv row, source "archived (a8e27ad)") + 1 † blocked.

pgo-bolt verification source: csv (gates 2–3)

Assembled by `python3 scripts/61-unified-tables.py --platform opi6` (hard-fail gates 0–6; every cell cross-checked against results/raw/).
<!-- fragment:x86_64 -->
| Scenario | baseline | full-LTO | PGO | LTO+PGO | BOLT | PGO+BOLT | LTO+PGO+BOLT |
|---|---|---|---|---|---|---|---|
| rg-literal (ripgrep) | 457 · 2,744 · — | −4.9% · 2,515 · fat | −2.0% · 2,512 · — | −5.6% · 2,285 · fat | −5.1% · 3,537* · — | −4.2% · 3,282* · — | **−5.8%** · 3,099* · fat |
| rg-regex (ripgrep) | 828 · 2,744 · — | −0.6% · 2,515 · fat | −4.3% · 2,512 · — | **−5.4%** · 2,285 · fat | −1.2% · 3,537* · — | −4.2% · 3,282* · — | −5.0% · 3,099* · fat |
| ruff-check (ruff) | 5,639 · 20,058 · fat | +1.9% · 18,502 · fat ᵃ | **−22.5%** · 18,014 · fat | blocked† · fat | −0.8% · 26,418* · fat | −22.2% · 24,138* · fat | blocked† · fat |
| tokei-kernel (tokei) | 2,243 · 2,546 · thin | +6.9% · 2,316 · fat | **−20.4%** · 2,229 · thin | −17.3% · 2,058 · fat | −7.9% · 3,323* · thin | −19.4% · 2,944* · thin | −13.1% · 2,907* · fat |
| typst-compile (typst) | 1,648 · 24,086 · thin | +0.6% · 22,718 · fat | −8.1% · 19,777 · thin | −9.6% · 18,951 · fat | −2.6% · 27,103* · thin | −8.7% · 22,812* · thin | **−11.3%** · 21,986* · fat |

\* BOLT outputs keep the original text (`.bolt.org.text`) plus the
reordered hot code, so their `.text` totals are not directly
comparable to other variants.
\† ruff `lto-pgo` and ruff `lto-pgo-bolt` stay blocked/condemned. The
archived-era stall reproduced a 4th time (2026-12-05) in the real cell build
(fresh in-cell profile, native, unified flow); three probe constructions with
the recorded profile stayed clean; the suspected trigger is
the profile-content × codegen-units=1 interaction (hypothesis); lto-pgo-bolt
keeps its separate archived-input basis; see results/ruff-lto-pgo-hang.md.
\· Third field = effective LTO mode of that binary (manifest
profile × recipe; identical on both hosts); `—` = no LTO. The
full-LTO family forces fat + cgu 1 via env; the STRIP env in the
baseline recipe does not suppress the manifest `lto` key (cargo
1.100.1 flag probe — results/lto-mode-manifest-probe.md). BOLT
binaries inherit their parent's codegen (layout passes); only
ripgrep's baseline is LTO-free.
\ᵃ ruff's full-LTO cell keeps the same fat LTO as its baseline —
that column's ruff delta is codegen-unit width (default 16→1),
not LTO on/off; tokei/typst full-LTO deltas are thin→fat.
ripgrep has no manifest `lto` key — the manifest-level reason it
is the D10 binding exception (results/build-standardization-2026-12.md,
D10).

Matrix state: 35 presented cells — 33 measured from raw + 2 † blocked/condemned.

pgo-bolt verification source: csv (gates 2–3)

Assembled by `python3 scripts/61-unified-tables.py --platform bz-vl` (hard-fail gates 0–6; every cell cross-checked against results/raw/).
<!-- END results tables -->

> **2026-12-05 refresh note (x86_64 table).** The ripgrep `pgo`-family
> rows (8 cells: both ripgrep scenarios × `pgo`/`pgo-bolt`/`lto-pgo`/
> `lto-pgo-bolt`) were refreshed from the same-day 2026-12-04 D10
> rebuild of the bz-vl ripgrep family (binaries 17:44–17:50, re-time
> 17:51–17:53, csv 18:38 bz-vl clock) — the originally committed
> fragment predated that re-time. Every other number is unchanged from
> the 2026-12-04 assembly. Backing data: bz-vl `results/raw/` + the
> rule-10 `results.csv` (uncommitted by standing rule); both platforms'
> emissions re-validated by `61-unified-tables.py` gates 0–6 and the
> `--insert-into` self-check.

### Environment — arm64

- Target: aarch64 (arm64). Host SoC: hybrid big.LITTLE; the only
  comparable quiet unit is the 2.3 GHz Cortex-A720 pair = CPUs 6,7
  (`env.sh` derives the pin; `scenarios.sh` applies it per scenario). Do
  not widen pinning across CPU clusters — widths cross frequency bins
  and are not comparable.
- All timing and all PGO/BOLT training pinned to CPUs 6,7; app builds
  run unpinned (cargo uses all cores). Governor: `performance` (both
  bench CPUs). `perf_event_paranoid` = −1.
- Container image: `rust-research-env:aarch64-v1.2` (= v1.1 +
  vendor kernel-matched perf). Bench runs in v1.2 via
  `scripts/docker-run.sh`; the `86`/`87` gates additionally run with
  `--security-opt seccomp=unconfined` (Docker's default seccomp blocks
  `perf_event_open`).
- Toolchain: from-source LLVM 21.1.8 with its `ld.lld` + stage1 rustc
  1.94.1 (both built by `10`/`20`).
- Standing build flags: relocs on every artifact link (`-Wl,--emit-relocs`),
  `-B`-pinned from-source `ld.lld`; `CARGO_PROFILE_RELEASE_STRIP=none`
  except the `pgo`/`lto-pgo` use passes, which omit it (D10 — see the
  standing rule above).
- Bench discipline: RUNS=30, WARMUP=2; rerun any cell whose `cv_pct`
  exceeds 5 in `results/results.csv` (historical-era note: the archived
  native-era tokei sat near ~5% legitimately; the unified generation's
  arm64 tokei cv stayed ≤1.33% by the csv definition).

### Environment — x86_64

- Target: x86_64. Host CPU: i7-13700; benches pin to two distinct
  physical P-cores with no SMT siblings, CPUs 12,15 (corrected
  2026-12-03 — the pre-correction pin history is in the archived-era
  section below). The container is fenced to the same pair
  (`--cpuset-cpus 12,15`).
- Governor: `performance` (both bench CPUs). `perf_event_paranoid` = 2
  on the host; gate counter measurements therefore run in a
  CAP_PERFMON container, with a machine-local perf shim normalizing the
  event to user-only accounting (matching the committed anchors) and
  renaming the hybrid perf event name for the gate parser.
- Container image: `rust-research-env:x86_64-v1.0` (pinned-digest base
  + build tools; `IMAGE=` override required — the `docker-run.sh`
  default names the arm64 tag).
- Toolchain: from-source LLVM 21.1.8 with its `ld.lld` + stage1 rustc
  1.94.1 (same construction as arm64).
- Standing build flags: identical to arm64 (relocs + `-B`-pinned lld;
  STRIP override on baseline/lto, omitted on pgo/lto-pgo use passes).
- Bench discipline: RUNS=30, WARMUP=2; same 5% rerun rule; the
  historical ≤1.39% cross-cell cv bar is aspirational for this host.

### Key findings (unified generation)

- **PGO remains the dominant single lever on all four apps on arm64 and
  on x86_64 for ruff/tokei/typst** (ruff ≈ −23%, tokei −20…−27%, typst
  −8…−18%; ripgrep less, I/O- and memchr-bound). The one x86_64
  exception after the D10 ripgrep rebuild: on rg-literal, full-LTO
  (−4.9%) and BOLT (−5.1%) edge PGO (−2.0%). The per-cell numbers are
  the tables above.
- **BOLT stacks on PGO without perturbing the instruction stream**:
  `pgo-bolt` executes within ±0.6% instructions of its `pgo` parent on
  every cell (gate `87` lineage is size-exact by construction — the
  input IS the parent artifact), and wall deltas stay within ±1.4% on
  9 of 10 cells — the exception is x86_64 rg-literal at −2.3%
  (ripgrep D10-rebuild re-time; refresh note under the x86_64 table).
- **Full LTO on project-tuned baselines is mixed-to-neutral**
  (−4.9…+6.9% across cells and hosts; tokei's `lto` cell sits above
  baseline on the x86_64 host, roughly neutral on arm64).
- Cross-era wall drift vs the archived generation is recorded per cell
  in `results/raw-perf/unified-gates/drift-opi6.txt` and
  `results/raw-perf/unified-gates/drift-bz-vl.txt`; the reading
  (systematic regime shifts vs codegen) is in
  `results/build-standardization-2026-12.md`.

## Historical: x86_64 re-measure (2026-12-03): pin correction + containerized workflow

> Historical methodology record for the archived generation. The
> measurement tables of that era are dropped from this README (see the
> provenance note under Results); the analysis prose stays.

### x86 bench pin correction (2026-12-03)

The historical x86 bench pin was `0-7` (ruff, tokei, typst) and
`0,2,4,6,8,10,12,14` (ripgrep). On the i7-13700 CPU map `0-7` is not 8
distinct physical cores; it is 4 P-cores with both SMT siblings. The
corrected methodology pins all scenarios to CPUs 12,15 (physical P-cores
6,7, no SMT siblings), and the container is fenced with the same cpuset,
so nothing escapes the pair. The width change (8 CPUs → 2 CPUs) dominates
container-vs-native deltas for the parallel workloads (tokei, ruff-check)
of that era. Single-thread scenarios (ripgrep `-j1`) and the
single-thread-dominated typst-compile carry the comparable codegen
signal. Container builds and benches of the archived era trained/benched
under different pin widths (training pre-correction, benching
post-correction); this asymmetry is recorded in
`results/container-x86-parity.md` (bz-vl-local).

Pin topology (`lscpu -p`): CPUs 0-15 are P-cores 0-7 with SMT sibling
pairs, CPUs 16-23 are E-cores 8-15; 12,15 are distinct P-cores with no
siblings.

### Containerized x86_64 workflow (archived era; still the image recipe)

App builds and benches on the x86_64 host run inside the container image
`rust-research-env:x86_64-v1.0` (`docker/Dockerfile.x86_64` in that
tree documents the recipe; pinned-digest rust base + build tools).
`docker-run.sh`'s IMAGE default still names the aarch64 tag: x86 runs
must pass `IMAGE=rust-research-env:x86_64-v1.0` explicitly until the
default-tag decision integrates. Bench launch:
`IMAGE=rust-research-env:x86_64-v1.0 CPUSET=12,15 scripts/docker-run.sh
scripts/50-bench.sh`, running per scenario `taskset -c 12,15 hyperfine
...` (cores from `scripts/scenarios.sh`). `scripts/docker-run.sh` mounts
the repo at `/work` (`RSEARCH_ROOT=/work`) and keeps cargo/rustup state
in `.container-cargo-registry/` and `.container-rustup/`. It forwards NO
host environment beyond that: `CPUSET` and `SECURITY_OPT` are not
docker-run.sh concepts (scenario pins come from `scripts/scenarios.sh`'s
`taskset` forms; `RUNS`/`WARMUP` ride `50-bench.sh`'s own defaults,
30/2). Gate invocations never go through docker-run.sh — the binding and
parity gates need their own `docker run` wrapper flags, shown under
Reproducing below. A build or
training container must not inherit a narrow or wrong `CPUSET`:
`train.sh` pins `taskset -c 12,15` itself, so a cpuset excluding those
CPUs aborts at the training step: taskset's affinity error is swallowed
by `train.sh`'s stderr redirect (`$CMD > /dev/null 2>&1`), so the script
dies there without naming the cause. Fencing the whole build into the
pair serializes compilation. The image ships no hyperfine; a staged
binary at `.container-tools/bin/hyperfine` is put on PATH by `env.sh`.
Typst's `openssl-sys` is satisfied by `OPENSSL_LIB_DIR` in `env.sh`. The
scenario output path for typst is `/tmp/bench.pdf` (container-visible),
not `/tmp/opencode/bench.pdf` (host-only).

### Universal primer recipe (profile binding) — SUPERSEDED

> **HISTORICAL (superseded 2026-12-04 by the unified build generation).**
> The primer generate→use sequence is removed from `build-variant.sh`.
> PGO binding is now gated (`86-binding-gate.sh`), not forced by a primer
> build, and every artifact carries relocs + the `-B`-pinned `ld.lld` from
> a single `use` pass. This section is kept as the record of the
> pre-unified mechanism; the recovery runbook is
> `git show c5ac09e:scripts/build-variant.sh` (lines 93–189). Do not
> reintroduce primer passes without a coordinator ruling.

Single-shot `-Cprofile-use` binds inertly on this toolchain (x86_64
observation: probe E8, from the coordinator brief / opi6-side records, not
from this tree; aarch64 precedent probe B1). The archived
`build-variant.sh` therefore ran the primer generate→use sequence
unconditionally (probe B8 recipe, `results/pgo-relocs-research.md`;
de-guarded on x86_64). BOLT input builds were gated on `.text` size:
`bolt_src <= 1.15 × lto-pgo`. ruff/lto-pgo and ruff/lto-pgo-bolt were
not buildable under the archived containerized flow on this toolchain
(profile-use codegen hang, reproduced ×3, matches the arm64 records).
Both cells stay blocked/condemned (status unchanged). The old isolation
claim was wrong: ruff/pgo-bolt's input is the pgo artifact, sharing the
upstream manifest codegen universe ([profile.release] lto="fat" at
codegen-units 16 — PB3 in `results/arm64-incidents.md`). It lacked the
pipeline-injected fat-LTO + cgu=1 shape, not LTO itself. On 2026-12-05
three reconstructions built cleanly on bz-vl with the recorded
(D10-retrain) profile: the unified shape natively (285 s) and
containerized (284 s), and the archived flag shape with a fresh
scratch target (289 s). The historical stalls — all containerized
cell builds — are therefore attributed to unrecoverable archived-era
state (warm-target fingerprints, the archived-era profile content
that pre-dates the D10 retrain, image vintage), not to the flag
shape or the container.
Isolation matrix and forensics: `results/ruff-lto-pgo-hang.md`.
The 2026-12-04 probe round refined the mechanism picture: with the
unified flag set, the cargo-profile strip override — not the primer's
absence — was what broke binding on manifest-LTO apps; see
`results/build-standardization-2026-12.md`.

Superseding note (2026-12-05, reproduction #4): the real cell build —
native, unified flow, fresh in-cell profile — reproduced the stall.
This refutes the archived-era-profile-content and image-vintage
candidates above as necessary conditions. The warm-target state
remains a live candidate; the profile-content × codegen-units=1
interaction remains the suspected trigger (see the † note and
`results/ruff-lto-pgo-hang.md`). See `results/ruff-lto-pgo-hang.md`
(addendum).

## PGO+BOLT analysis (cross-arch)

### Unified generation (2026-12-04): lineage by construction

Since the unified build generation the `pgo-bolt` input **is** the `pgo`
artifact itself: BOLT cells are layout passes over the parent's gated
artifact (`85`-landed, sha-recorded), verified by `87-bolt-parity-gate.sh`
(`.bolt.org.text` == parent `.text`, size-exact). There are no `-src`
intermediates and no recompilation, so the archived generation's
"provenance lottery" — a re-built primer-profile input executing ~+5%
more instructions than the `pgo` cell it was compared against (tokei,
mechanism record: `results/perf-tokei-pgo-vs-bolt.md`) — is eliminated
by construction.

Instruction-level closure of the tokei study, per machine (`87` parity
leg, BOLT output vs its parent):

- arm64: 49.289 G → 49.028 G instructions/run (−0.53%) —
  `results/raw-perf/unified-gates/tokei-pgo-bolt-parity/summary.txt`.
- x86_64: −0.14% — `results/raw-perf/unified-gates/tokei-pgo-bolt-parity/summary.txt`
  on the x86_64 tree.

**Closure confirmed at instruction level on both machines.** The wall
component moves in-band and its sign vs the archived era flipped on both
machines: arm64 tokei `pgo` 3,513.6 ms → `pgo-bolt` 3,474.3 ms (−1.12%)
vs the archived era's +3.44%; x86_64 `pgo` 1,785.0 ms → `pgo-bolt`
1,808.4 ms (+1.31%) vs the archived era's −8.4%. This is recorded
honestly as era-level wall variance, not a codegen claim: with the
instruction stream closed, the residual wall movement is layout +
measurement regime. Sources: `results/raw-perf/unified-gates/drift-opi6.txt`,
`results/raw-perf/unified-gates/drift-bz-vl.txt`. Cross-refs:
`results/perf-tokei-pgo-vs-bolt.md` (the study whose prediction this
tests) and `results/build-standardization-2026-12.md` (this batch's
record).

`pgo-bolt` vs `pgo` wall, unified generation: arm64 −1.40% (rg-literal),
−0.04% (rg-regex), −0.59% (ruff), −1.12% (tokei), −0.74% (typst);
x86_64 −2.25% (rg-literal), 0.00% (rg-regex), +0.39% (ruff), +1.31%
(tokei), −0.67% (typst). The x86_64 ripgrep pair reflects the D10
rebuild + same-day re-time (refresh note under the x86_64 table); all
other cells sit within ±1.4% on both machines. Same sources as above.

Dropping LTO from the stack (`pgo-bolt` vs `lto-pgo-bolt`) still wins
tokei on both machines (arm64 −9.1%, x86_64 −7.3%, relative), while LTO
stays ahead on ripgrep (arm64 +1.68% literal / +0.90% regex; x86_64
+1.70% / +0.80%) and edges typst toward the full triple (x86_64 +2.96%;
arm64 +0.30%). ruff's sibling comparison runs against the archived ‡ row
on arm64 (pre-fix binary, see the table note) and is blocked† on x86_64.

### Archived generation: mechanism record (pre-2026-12-04 builds)

> Era tag: every build and number in this subsection is from the
> archived generation (primer-recipe `pgo-bolt-src` intermediates), now
> under `artifacts-pre-llc-2026-12-04/` (arm64) / the x86_64 tree's
> equivalent archive. The unified generation's numbers above supersede
> the measurements; the mechanism analysis below stays as the record of
> what the lottery did.

The archived `pgo-bolt` recipe recompiled its input with a fresh
primer-profile generate→use pass (probe B8 lineage; decision of record
in the PB-family addendum of `results/pgo-relocs-research.md`). Every
cell shared the codegen universe of its app's `pgo` cell (both inherit
only the app manifest: thin LTO for tokei/typst, fat LTO + CGU=16 for
ruff, none for ripgrep). Its input gates (PB3 audit, 2026-12-03) bound
pgo-class `.text` everywhere, but tokei's input executed 51.81 G vs the
`pgo` cell's 49.29 G (+5.1%): the profile was bound but not
bit-identical — the primer profile was the cell's own instrumented
build, not the `pgo` cell's `app.profdata`. On arm64/tokei that excess
was localized to one function: the dominant loop
`SyntaxCounter::perform_multi_line_analysis` regenerated with
spill/bounds scaffolding — +9.0% dynamic instructions per iteration in
that one function, 104.5% of the measured +2.48 G/run instruction
excess — while BOLT itself was runtime-neutral (every function within
2σ of zero). Mechanism record: `results/perf-tokei-pgo-vs-bolt.md`.
The unified generation's lineage-by-construction input removes this
entire failure mode (see above); the study's Phase-7-style prediction —
a `pgo-bolt` input bound pgo-class at the instruction level — was tested
and confirmed on both machines.

Cold-text correlate (archived era, x86_64 container era): both arches
showed a cold-text split footprint win at approximately equal
instruction counts (x86_64 hot-window shrinks: rg 2.57→0.57 MB, ruff
18.4→4.7 MB, tokei 2.28→0.40 MB, typst 20.0→2.1 MB — an
i-cache/ITLB/footprint story, not skipped work; the same shrink occurs
in ripgrep and ruff without a wall-time change vs `pgo`, so only tokei
converted it into time).

## Archived generation: arm64 notes (2026-12-02/03 session)

> Era tag: the uniform-session matrix described here (33 measured + 1 ‡
> + 1 †) preceded the unified build generation. Its table is dropped
> from this README (see the provenance note under Results); the
> cross-era stability table lives in `results/re-measure-2026-12.md`.
> The ‡/† markers and their meanings carry over unchanged into the
> current tables.

Methodology notes of that era that still hold:

- Matrix evidence was wall-time + `.text` until the unified generation:
  no perf binary matched this kernel when that matrix ran. Counter
  evidence exists from the Phase-5/6 studies: a kernel-matched vendor
  perf inside image `aarch64-v1.2` (= v1.1 + vendor perf,
  `--security-opt seccomp=unconfined`) — see
  `results/perf-stat-analysis.md`. The unified generation's gates run
  the same way (see Environment — arm64).
- rustc-PGO/BOLT compiler experiments are deferred to the x86 study
  (Phase 6 below).
- PGO/BOLT training ran pinned to 6,7 (same mask as the benchmarks;
  `train.sh` reads the pin from the same scenario table). Train = test
  as on x86_64.
- The container image bump to `aarch64-v1.1` added `libssl-dev` 3.5.9
  and `pkg-config` (typst's `openssl-sys` needs the aarch64 headers);
  `env.sh` derives the multiarch OpenSSL lib dir from `uname -m`.
- The 28 then-live cells were re-measured in one uniform session
  2026-12-02 23:49 → 2026-12-03 00:48 UTC (30 runs/cell, CPUs 6,7);
  per-variant deltas vs the original era moved ≤1.64 pp. The uniform
  session ran host-side under the `performance` governor (the older era
  was containerized under `schedutil`).

Findings of that era (numbers are archived-generation values, kept for
the mechanism record; superseded measurement-wise by the tables above):

- **PGO was the dominant lever on the A720 pair** (tokei −28.4%, typst
  −18.1%, ruff −23.3%; ripgrep-literal −4.1%). ripgrep's literal
  scenario gained more on arm64 than on x86_64 — two-core execution
  changes the bottleneck mix.
- **tokei's BOLT-on-baseline regression flipped sign on arm64** in that
  era (−10.9% vs the native-era x86_64 +7.5%); the native-era x86_64
  regression is analyzed in the case study below.
- **The primer recipe fixed the full stack where the toolchain allows
  it**: rebuilt `lto-pgo-bolt` tied `lto-pgo` on tokei/typst, with
  runtime-verified pgo-class instruction counts (58.16 G / 17.76 G).
  ruff cannot complete any profile-use fat-LTO build (six launches:
  four stalls + one external interruption + one coordinator-directed
  drop, blocked final; see `results/arm64-incidents.md`) — its `lto-pgo`
  cell stays blocked† and its `lto-pgo-bolt` cell keeps the archived ‡
  pre-fix measurement (fat-LTO + BOLT without effective PGO).
- **Thread-width scaling (tokei, widths 1→2 on the pair)**: 1.96×
  speedup for all three variants (baseline/bolt/lto-pgo), serial
  fraction 3.6–4.3% at w=2 (`results/scaling-sweep-arm64/`; script:
  `scripts/79-scaling-sweep-arm64.sh`; the two-point serial-fraction
  solve has zero degrees of freedom — treat ±2 pt as derivation noise).
  Wider widths are skipped deliberately: they would cross CPU
  clusters/frequency bins on this hybrid SoC.

## Archived generation: x86_64 notes (container era, 2026-12-02/03)

> Era tag: numbers below are archived-generation values (container era
> unless marked native era). Tables are dropped; medians live in the
> committed snapshots `results/bz-vl-summary.md` +
> `results/bz-vl-results.csv` and in `results/pgo-bolt-x86.md`.

- **PGO was the biggest lever for compute-heavy apps** (ruff −23.0%,
  typst −17.6%, tokei −21.5%; ripgrep-literal −2.6%, I/O + SIMD
  memchr bound).
- **Full LTO on project defaults was mixed** (typst −7.6%, ruff +2.1%,
  ripgrep within ±1.7%, tokei +6.9% — its possibly-bimodal `lto` cell).
  Several projects already ship thin LTO, so "baseline" is stronger
  than a raw `--release`.
- **App manifests matter**: tokei/typst enable thin LTO in their release
  profiles; **ruff enables fat LTO** (`lto = "fat"`, `codegen-units =
  16` — corrected 2026-12-03; earlier wording said thin LTO for ruff,
  contradicted by the pinned manifest). Baseline variants are therefore
  "project-tuned".
- Native era (pre-container, legacy pins — regime-confounded, kept only
  as history): BOLT-on-baseline tokei regressed +7.5% (case study
  below); corrected typst `lto-pgo-bolt` tied `lto-pgo` (−11.2% vs
  −11.6%; the gap is the unstripped+reloc binary's loader startup); the
  earlier apparent backfire (−5.2%) was traced to an input build that
  had silently missed its PGO codegen — `perf stat` instruction counts
  at baseline level (19.92 G vs the PGO build's 17.36 G) and `.text` at
  25.7 MB vs 19.4 MB. That counter signature (plus `.text` size) is
  still the fast way to detect missing-PGO builds.
- Legacy native binaries and raw jsons are preserved under renames
  (`artifacts/` → `artifacts-native-x86/`, `results/raw/` →
  `results/raw-native-x86/`; x86_64-host-local, untracked). The
  committed native-era record is reachable in that tree's git history
  (clean at hash `a2a3f9b6593b0e67c341bf1e232835d279de34f9`).

## Case study: tokei-kernel — why BOLT-on-baseline regressed (+7.5%, native era)

tokei is the one workload where BOLT-on-baseline regressed (x86_64
native era, legacy pins). Counter and scaling-sweep evidence
(`scripts/72`, `scripts/74`; `results/perfstat-tokei.csv`) traced it to
a **parallel-efficiency loss, not codegen**:

**perf stat** (P-cores 0–7 of that era, `-r 10`): the BOLT binary was
strictly better on-CPU — cycles −8.9%, instructions −1.5%, IPC +8.0%
(2.41 vs 2.23), L1-icache misses per k-instruction −25%.

**Scaling sweep** (wall time vs CPU width, Amdahl fit
`wall(w) = S + P/w`; the per-width medians were tabulated in a README
table dropped by the 2026-12-04 restructure — recoverable via git
history; the underlying counter CSV is `results/perfstat-tokei.csv`,
tracked, and the arm64 sweep lives in `results/scaling-sweep-arm64/`):
at width 1 (zero contention possible) BOLT was **16% faster** than
baseline — a pure per-thread codegen win. But its **serial/contended
fraction grew +54%** (246 → 380 ms serial estimate), and at width 8
that cost dominated: 37.9% of wall was serial, so the 16%-faster
parallel part could not pay for it. Effective parallelism (task-clock ÷
wall) dropped from 7.4× to 6.4×.

**Mechanism** (source inspection): tokei merges per-file results through
a single global `parking_lot::Mutex` (`utils/fs.rs`) fed by a crossbeam
channel. Baseline workers process files slower → merge arrivals spread
out → low contention. BOLT workers arrive faster → lock contention grows
non-linearly, and the Amdahl fit absorbs that as a larger serial cost. A
minor addition: the 12.3 MB unstripped+relocs binary loads slower than
the 5.6 MB baseline.

**Contrast with typst**: compute-bound workloads convert
faster-per-thread directly into wall wins (corrected typst BOLT-on-PGO:
−2.4% cycles, −11.2% wall; native era). Serialization-bound workloads
(tokei) convert it into contention. The same BOLT transform, opposite
wall outcome — the discriminator is the workload's serial-fraction
structure, not the BOLT flags (split vs no-split made no measurable
difference here).

**What would fix tokei**: shard the per-thread aggregation and merge
once at the end; use a faster hasher for the language maps (SipHash →
FxHash/ahash). Both are app-level changes — BOLT flag tuning cannot
address global-mutex serialization. In the unified generation the
BOLT-on-baseline tokei cell is −9.7% (arm64) / −7.9% (x86_64) — no
regression on either host; the archived-era arm64 flip and this study's
native-era x86_64 regression both sit inside the era-variance band
documented in `results/build-standardization-2026-12.md`.

## Phase 6 — rustc self-optimization (rustc-self-opt-2026-12 study)

> Era tag: 2026-12 study. Supersedes the archived-era Phase 6 content
> (kept in `results/compile-times.md`). Full record:
> `results/rustc-self-opt-2026-12.md` (x86_64 Phase A; arm64 Phase B
> DEFERRED pending a user-started phase).

The compiler itself is an optimization target: a 5-cell matrix built by
`scripts/25-build-rustc-pgo.sh` (`MODE=base|pgo|thin`) and
`scripts/26-bolt-rustc.sh`, benched by `scripts/70-compile-bench.sh` +
`scripts/71-compile-report.py`, and admitted only through the gate
trilogy `88` (artifact) / `89` (binding) / `90` (driver parity) — the
same methodology as the app-matrix 85/86/87 trilogy. Toolchain family:
`research2-*`. Compile-bench legs run UNPINNED at default -j under
pre-leg quiet checks (RS-A5; a pinned -j2 leg was evaluated and
rejected: ~10x wall, wrong parallel-efficiency regime).

Landed and stamped: rs-base (plain stage2), rs-pgo (bootstrap PGO,
trained on clean release builds of the four apps), rs-thin-lto-pgo
(thin-LTO + PGO, own instrumented build and training). Headline (RUNS=5
cold builds, unpinned; full table in the record): on the well-resolved
legs (ruff/typst, cv 0.15-1.56%) PGO buys -2.2% to -3.4% and
thin-LTO+PGO -2.4% to -4.6%; the ripgrep/tokei deltas (-7.1% to -11.3%)
are PROVISIONAL (cv 11.9-19.2%), and the thin > pgo ordering is
provisional on those two apps as well (point estimates only: a 0.3-1.3 pp
gap on ruff/typst, ~1.3-1.8 SE).

Binding evidence: gate 89 Leg A (deterministic `.text` size+sha256
difference vs the rs-base driver) proves profile consumption for rs-pgo
(Leg B wall ratio 0.904 for rs-pgo, 0.885 for the thin cell, soft
class on the cv guard); for
rs-thin-lto-pgo, `lto="thin"` alone changes `.text`, so Leg A there
shows thin-LTO codegen, not binding (RS-A11) — the wall ratio remains
that cell's performance signal.

BLOCKED: both BOLT cells (rs-bolt = BOLT of rs-base; rs-pgo-bolt = BOLT
of rs-pgo). Six post-RS-A9 strikes (three per parent: -j8/-j4/-j2 and
-j4/-j4/-j2, 15 GiB swap present) failed identically in the training leg
while the instrument always succeeded; the instrument logs carry the
same degenerate-`.cold` signature the archived audit describes (for its
era: 611 object-hash collisions / 391 functions skipped due to cold
fragments) plus an identical "Failed to analyze 1411 relocations" count
— correlation, not cause. Diagnosis by elimination; input-build
dependence not excluded.
The cells are blocked, not measured; the Phase-B BOLT port is descoped
unless revived (gate 90 was never reached — no BOLT output exists).

RS-A9 note: BOLT's relocation-mode instrument hard-requires FILE
symbols, which the archived era got from `debuginfo-level-rustc = 1` in
`bootstrap.toml` (alongside `debug = false`; line-table debuginfo leaves
`.text` effectively unchanged). The repaired build scripts dropped that
key, so the whole family was rebuilt for comparability before any
timing.

### Phase 6b (archived): BOLT of `librustc_driver` — root-caused 2026-12-01

The archived-era BOLT debugging record is kept for its method, not for a
landed cell: the training SIGSEGV was memory exhaustion (-j24
instrumented builds, no swap; fixed with 15 GiB swap), and a
deterministic memchr miscompile (`Invalid size request on a scalable
vector`) was traced to degenerate zero-size `.cold` stubs carrying zero
relocations in their padding regions — BOLT rewriting this driver is
*nondeterministically* unreliable, so every output must be validated
(`results/segv-investigation.md`). Operational notes that still apply:
instrumentation peak ~25.6 GB RSS (run with swap); objcopy
`--strip-debug --keep-file-symbols`; jemalloc `LD_PRELOAD` on llvm-bolt
only.

## Input-binary integrity audit (archived generation)

> Era tag: pre-2026-12-04 builds, now archived under
> `artifacts-pre-llc-2026-12-04/` (arm64) and the x86_64 tree's
> equivalent archive. The unified build generation subsumes this manual
> audit: `85-artifact-gate.sh` fingerprints every landing, `86` gates
> binding, and `87` asserts BOLT lineage size-exact. The audit below is
> kept as the record of the incidents that motivated the gates.

Because the `bolt` / `lto-pgo-bolt` variants each rebuilt their BOLT input
(relocs + unstripped), the archived generation verified — per the typst
incident — that every input actually carried the codegen it was supposed to
have. Method: `.text` section fingerprint (all `.text*` + `.bolt.org.text`)
of every artifact, plus `perf stat` instruction counts.

1. **`lto-pgo-bolt` inputs vs `lto-pgo` artifacts** — byte-exact `.text` match
   for ripgrep (2,461,421), ruff (17,197,856), tokei (2,199,254): all three
   inputs carried full PGO codegen. typst was the sole offender (input 25.75 MB
   vs expected 19.43 MB — no-PGO build; fixed and re-measured).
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
5. **`pgo-bolt-src` inputs vs `pgo` artifacts (arm64, 2026-12-03)** — same
   audit for the then-new variant: `.text` fingerprints sat at the `pgo`
   cells (tokei 2,001,628 +0.25%; typst 17,216,084 −0.01%; ripgrep 2,330,044
   +0.35%; ruff 15,984,656 +2.5%) and runtime counters were pgo-class (tokei
   51.81 G vs 49.29 G; ruff 83.27 G vs 83.30 G). tokei's +5.1% instruction
   delta showed the profile bound but not bit-identical — the provenance
   lottery the unified generation eliminates (see the PGO+BOLT analysis
   above; consequence quantified in `results/perf-tokei-pgo-vs-bolt.md`).

6. **`pgo-bolt` inputs vs `pgo` artifacts (x86_64 container era,
   2026-12-03)** — all four inputs bound pgo-class code. The perf'd pair
   per app was the pre-BOLT input vs the `pgo` artifact. tokei's gate:
   input `.text` 2,197.5 KB vs the pgo anchor's 2,222.0 KB, and 56.91 G
   instructions vs 55.94 G (+1.7%). Per-cell input `.text` table in
   `results/pgo-bolt-x86.md`.

Corrected typst result (native era): `lto-pgo-bolt` = −11.2% (ties
`lto-pgo` at −11.6%; the residual 0.4 pt is the unstripped+reloc binary's
loader startup). Container era: typst `lto-pgo-bolt` = −16.3%. The invalid
artifact is preserved at `artifacts/typst/lto-pgo-bolt-old-invalid/`
(x86_64 tree).

## Caveats & notes (methodology)

- std is not instrumented (app-level PGO only); rustc's own dist PGO
  instruments std too — recorded as a known limitation.
- Training profiles come from the cell's own instrumented build on the
  measuring machine (unified generation), merged to `app.profdata` and
  consumed via `-Cprofile-use` (function-name keyed; standard practice).
  The `pgo` instrumented pass is non-LTO; the `lto-pgo` instrumented
  pass is itself fat-LTO. The `lto-pgo-bolt` input consumes the same
  `app.profdata`.
- Training = benchmark workload (same corpus); measures best-case
  generalization.
- BOLT variants are validated by `87-bolt-parity-gate.sh` before timing
  (input lineage, parent-sha freshness, behavioral outputs byte-identical,
  instruction parity ≤2% — window D8 [−5%, +2%] since 2026-12-04) — the old
  manual `--version` + training-run validation is subsumed by the gate.
- `pgo-bolt` applies BOLT to a PGO build with no pipeline-injected LTO.
  Every cell shares the codegen universe of its app's `pgo` cell — both
  inherit only the manifest settings: thin LTO for tokei/typst, fat LTO +
  CGU=16 for ruff (its "no LTO" is manifest-qualified), none for ripgrep.
  Input lineage is by construction since the unified generation (parent
  artifact, no rebuild).
- Every artifact carries relocs and links with the from-source `ld.lld`
  (universal artifact flags, 2026-12-04). Baseline/LTO keep the
  `CARGO_PROFILE_RELEASE_STRIP=none` override; the `pgo`/`lto-pgo` use
  passes omit it (D10) and rely on cargo defaults for symtab. Binary
  sizes are therefore not comparable with the archived pre-unified
  artifacts (`artifacts-pre-llc-2026-12-04/`); BOLT outputs are
  additionally ~2× their input's `.text` (`.bolt.org.text` + rewritten
  copy) and not comparable within an era either.
- All apps link with the from-source `ld.lld` (universal artifact flags);
  the historical per-app reason (typst's `ld.bfd` OOM with
  `--emit-relocs`) is now universal policy. Typst's manifest `strip =
  true` removal stays (metadata only) so `--emit-relocs` survives.
- Benchmark commands must keep CV < ~5%; otherwise rerun (script gate:
  rerun manually if `cv_pct` in results.csv exceeds 5). The x86_64
  host's historical ≤1.39% cross-cell bar is aspirational, not a gate.
- tokei numbers may retain CV near 5% (syscall-heavy parallel walk);
  effects cross-checked by two independent runs.
- ruff's `lto-pgo`/`lto-pgo-bolt` cells stay blocked on both
  architectures (six arm64 launches recorded in
  `results/arm64-incidents.md`; condemned on x86_64 per
  `results/pgo-bolt-x86.md`, "ruff finding"). 2026-12-05
  re-investigation: three clean reconstructions, bz-vl stalls
  contingent on archived-era state; the opi6 aarch64 verdict is
  untested; see `results/ruff-lto-pgo-hang.md`. Do not re-attempt
  without a coordinator ruling. Superseded in part 2026-12-05
  (reproduction #4): the user-ruled real cell build — native,
  unified flow, fresh in-cell profile — reproduced the stall; the
  archived-era-profile-content and image-vintage candidates are
  refuted as necessary conditions, and the warm-target state
  remains a live candidate; the profile-content × codegen-units=1
  interaction remains the suspected trigger (see the † note and
  `results/ruff-lto-pgo-hang.md`); see `results/ruff-lto-pgo-hang.md`
  (addendum).
- Stretch phase: rustc self-optimization — EXECUTED as the 2026-12 study
  (bootstrap `scripts/25`/`26` flow rather than `rust.pgo` config; Phase 6
  above; record in `results/rustc-self-opt-2026-12.md`).

## Reproducing

```bash
scripts/10-build-llvm.sh      # ~25-45 min
scripts/20-build-rustc.sh     # ~40-90 min
scripts/30-fetch-apps.sh
scripts/40-build-all.sh       # lands artifacts only through 85-artifact-gate.sh
scripts/50-bench.sh           # aarch64 hosts: IMAGE=rust-research-env:aarch64-v1.2 scripts/docker-run.sh scripts/50-bench.sh
python3 scripts/60-report.py  # results.csv + summary.md
python3 scripts/61-unified-tables.py --platform opi6    # or bz-vl on the x86_64 host
# README tables are script-assembled: on the arm64 host, emit both fragments
# (--out; the x86_64 one via ssh on the x86_64 host) and splice them:
#   python3 scripts/61-unified-tables.py --platform opi6 --out a.md
#   python3 scripts/61-unified-tables.py --platform bz-vl --out x.md  # on bz-vl
#   python3 scripts/61-unified-tables.py --platform opi6 --arm64-fragment a.md \
#     --x86_64-fragment x.md --insert-into README.md
```

`40-build-all.sh` alone cannot complete a from-scratch matrix: every
BOLT cell (`bolt`/`pgo-bolt`/`lto-pgo-bolt`) aborts until its parent
carries a fresh gate stamp — `build-variant.sh` requires the parent
artifact (85-landed) and, for `pgo-bolt`/`lto-pgo-bolt`, a current
`binding.pass`. Build cells one at a time in dependency order and gate
every landing:

```bash
scripts/build-variant.sh <app> <variant>   # baseline, lto, pgo, pgo-bolt, lto-pgo, bolt, lto-pgo-bolt
```

Run the binding gate after every `pgo`/`lto-pgo` landing, and the parity
gate after every BOLT landing, through the machine-local gate wrapper
(gitignored `logs/<line>/gate-run.sh`; the exact `docker run` flags are
machine-specific because perf needs different privileges per host):

```bash
# opi6 (aarch64): v1.2 image + seccomp=unconfined, pins 6,7
logs/u12b/gate-run.sh logs/u12b/gate86.sh <app> pgo    # LEG_S_MODE=report per D6 is set in the payload
logs/u12b/gate-run.sh logs/u12b/gate87.sh <app> pgo-bolt
# bz-vl (x86_64): x86_64-v1.0 image + CAP_PERFMON + the logs/u8/perf-shim payload, pins 12,15
logs/u8/gate-run.sh logs/u8/gate86.sh <app> pgo
logs/u8/gate-run.sh logs/u8/gate87.sh <app> pgo-bolt
```

Wrappers run as root, set the bench-pair pins and the D6
`LEG_S_MODE=report`, and chown results back to the invoking user.
ruff is the exception to the full tail: its `lto-pgo`/`lto-pgo-bolt`
cells are condemned and never built — the ruff line stops after
`pgo` + `pgo-bolt` and `bolt` (over the baseline parent).

Gate roles, precisely: `85-artifact-gate.sh` runs inside
`build-variant.sh` (every landing) and as the cheap `check` behind
`40-build-all.sh`'s skip; `86`/`87` are NOT called by any pipeline
script — they run standalone through the gate wrapper; `50-bench.sh`
only READS the stamps (`binding.pass`/`parity.pass`, sha-matched to the
artifact) and refuses unstamped or stale-stamped cells; `gate-lib.sh`
is the shared harness underneath 85/86/87. Gate evidence lands under
`results/raw-perf/unified-gates/`.
