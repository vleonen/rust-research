# perf study: why tokei `lto-pgo` is ~10.7% slower than `pgo` despite smaller code (opi6)

Date: 2026-12-03 · Machine: opi6 (hybrid aarch64, Cortex-A720 pair, CPUs 6,7)
Tooling: vendor `perf` (kernel-matched) inside `rust-research-env:aarch64-v1.2`
with `--security-opt seccomp=unconfined`. Governor `performance` throughout;
quiet-machine gates green; host `perf_event_paranoid=-1`.
Artifacts built Dec 1; measurement session Dec 3. Toolchain: cargo 1.100.1 /
rustc 1.94.1-dev stage1 / LLVM 21.1.8. Committed wall numbers from
`results/results.csv` (30 runs/cell).

## Question

README publishes tokei-kernel `pgo` at **−28.2%** and `lto-pgo` at **−20.3%** —
the original-era row, which implies **+11.0%** for `lto-pgo` over `pgo`. The
current results.csv medians are −28.36% / −20.71% (3,391.8 vs 3,753.7 ms over
a 4,734.2 ms baseline); from these, `lto-pgo` pays **+10.7% wall time over
`pgo`** — the figure this record uses — while carrying **less** code: `.text`
1,756.4 KiB vs 1,949.8 KiB (results.csv), i.e. −9.9%.
Smaller code, slower run. No committed record explained the gap. This study
closes it.

## Confound check: stale artifact / inert PGO — refuted

The known failure mode of this toolchain is a fat-LTO build whose
`-Cprofile-use` binds inertly (results/perf-stat-analysis.md). Before measuring
the gap, the two cells were checked against that hypothesis. It is refuted on
two independent measurement legs — fingerprints and runtime class — with
provenance as supporting context.

Provenance. The binaries were built Dec 1 from the `ba1b2dc` script state
(2026-12-01 15:13:15 +0300, "cleanup stray comment"); artifact mtimes are Dec 1
18:53:19 (`pgo`) and 18:58:54 (`lto-pgo`) +0300. The full diff
`ba1b2dc..HEAD` (HEAD = 77d10e4) does not touch the `pgo|lto-pgo` case body of
`scripts/build-variant.sh` semantically — the only diff line inside the case is
the mechanical `$(dirname "$0")` → `$SCRIPT_DIR` rename of the training-call
path. The `lto-pgo` path in that case is exactly the relocs-free
generate→use same-target recipe that probe A2/B8 proved binds
(results/pgo-relocs-research.md). Primer scoping: at the Dec-1 build-time
commit (`ba1b2dc`) no primer existed anywhere in `build-variant.sh`. At HEAD
the primer lives in the BOLT-input paths (the `bolt|lto-pgo-bolt` case;
introduced by a3160fa Dec 2 22:44, universalized by 0f970d1 Dec 3 11:42) and
NOT in `pgo|lto-pgo` — the `pgo|lto-pgo` case body (lines 70–92) is unchanged
since `ba1b2dc`. The working tree additionally carries a concurrent,
uncommitted `pgo-bolt` case with its own primer (track-4 drift; this record
does not rely on it). a8e27ad (Dec 2 14:07, cbuild logging +
instrumented-copy skip) postdates both builds.

Fingerprints. `size -A` `.text`: baseline 2,217,480 / lto 1,945,176 /
pgo 1,996,644 / lto-pgo 1,798,512 / bolt-src 1,802,488 B. The lto-pgo value is
the results.csv column exactly (1,798,512 B = 1,756.4 KiB). It sits 0.22%
below the runtime-verified primer-bound bolt-src reference (1,802,488 B;
results/pgo-relocs-research.md, Production verdicts) and 9.8% below the
runtime-verified inert fat-LTO class (1,993,124 B; results/perf-stat-analysis.md
Phase-6 section, README ‡ note). An inert build would carry that inert
class's `.text`. It does not.

Runtime class. An inert `lto-pgo` times ≈ `lto` (4.744 s in results.csv) and
executes lto-class ≈68 G instructions. Measured: 3.75–3.77 s wall and 58.24 G
instructions — below the 0.9 × 68 G bound threshold, i.e. bound per the
verdict rule of results/pgo-relocs-research.md.

Verdict: **BOUND**. No rebuild. The gap is a real property of the two measured
binaries.

## Method

- Counters: `VARIANTS="pgo lto-pgo" RUNS=10 scripts/80-perf-stat.sh tokei`.
  `perf stat -x, -C 6,7` with the A720-verified event set, 10 runs per cell,
  inside the v1.2 container. Scenario `tokei-kernel`:
  `taskset -c 6,7 tokei linux-6.12 > /dev/null` (cwd = corpora root, per
  `scripts/scenarios.sh`). Raw CSVs:
  `results/raw-perf/perf-stat-tokei-tokei-kernel-{pgo,lto-pgo}.csv` (committed).
- Wall time model: system-wide `-C` mode omits the duration row; the runtime
  column is counter-enabled time summed over both pinned CPUs, so
  wall ≈ runtime-col/2.
- Profiles: `DIFFPAIRS="pgo lto-pgo" REPS=3 scripts/82-perf-record.sh tokei pgo
  lto-pgo` — `perf record -e cycles -c 100000`, 3 reps per cell, diff computed
  inside one container. Samples: 477,275 (`pgo`) / 528,562 (`lto-pgo`).
  Flat profiles are authoritative for symbol shares. Kernel rows are separate
  and unsymbolized (4.80% of samples in `pgo`, 3.93% in `lto-pgo` — sums over
  the ≥0.5% rows only; `kptr_restrict=1`, no kallsyms in the container). The
  perf-diff file aggregates kernel symbols into one oddly large row — noted,
  not used.
- Assembly: host `nm -S` + `objdump -d` (the host IS aarch64). Extracts live in
  `logs/tokei-disasm/` — **gitignored**; the committed profile artifacts carry
  the sample evidence, the extracts carry the instruction evidence. Demangled
  names in the narrative map from the mangled symbols in the artifacts.

## Counters (medians over 10 runs; wall from runtime-col/2; bm = branch-miss % of branches; ic/itlb/dcache = misses per 1K instr)

| variant | wall s | Δ% | instr G | Δinstr | br G | Δbr | IPC | ΔIPC | bm % | ic/1K | itlb/1K | dcache/1K | cv % |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| pgo | 3.4027 | +0.0 | 49.29 | +0.0 | 3.940 | +0.0 | 3.171 | +0.0 | 3.20 | 1.138 | 0.281 | 1.882 | 1.02 |
| lto-pgo | 3.7678 | +10.7 | 58.24 | +18.1 | 6.125 | +55.4 | 3.383 | +6.7 | 2.05 | 0.910 | 0.293 | 1.574 | 0.14 |

Branch-miss **counts** are flat: 125.99 M → 125.76 M (−0.2%). The per-branch
rate falls (3.20% → 2.05%) only because the branch count grows +55.4% with
well-predicted branches. lto-pgo's layout counters genuinely win:
icache-miss/1K −20.0%, dcache-miss/1K −16.4%; iTLB/1K is flat noise (below).

### Decomposition (time = instructions ÷ IPC)

time ×1.1073 = instr ×1.1814 ÷ IPC ×1.067 (product 1.1072; direct 1.1073 —
residual 0.01% from wall being runtime-derived). The gap is **work +18.1%**,
offset one-third by **efficiency +6.7%**.

### Cross-validation — the published numbers are confirmed twice

Perf-derived wall sits +0.32% (`pgo`) and +0.38% (`lto-pgo`) above the
results.csv medians (3,391.8 / 3,753.7 ms). Against the committed Dec-2 counter
pass (`results/perf-stat-analysis.md`, `perf-stat-tokei-{pgo,lto-pgo}.csv`),
wall and instruction counts agree within ≤0.94% on both cells (pgo wall
3.435 → 3.4027 s, lto-pgo 3.795 → 3.7678 s; instructions 49.41 → 49.29 G and
58.37 → 58.24 G). Published numbers CONFIRMED.

cv: wall 1.02%/0.14%, instructions 0.059%/0.016% — clean. The exception is
iTLB-load-misses: cv 8.35% (`pgo`) and 14.76% (`lto-pgo`) across the 10 runs.
This is inherent counter noise, not contamination — the instruction-count cv of
±0.06% proves the runs are clean, and four independent datasets (both passes
here plus both Dec-2 cells) scatter around the same ≈0.3/1K level. Treat
iTLB/1K ≈ 0.3 in both cells; no difference. Recorded as a gate exception, not
papered over.

## Flat profiles (user-space rows ≥0.5%)

Source: `results/raw-perf/hotspots-tokei-tokei-kernel-{pgo,lto-pgo}.txt`.

| symbol (demangled) | pgo | lto-pgo | reading |
|---|---|---|---|
| `SyntaxCounter::perform_multi_line_analysis` | 42.58% (203,233) | — absent | inlined into `parse_lines` |
| `LanguageType::parse_lines` | 9.89% (47,222) + 5.73% (27,364) — two hot copies (a third copy sits below the row cut) | 56.31% (297,614) — one copy | 3 copies → 1 under fat-LTO |
| `aho_corasick` `try_find_fwd` (DFA) | 15.40% (73,493) | 12.59% (66,554) | shared, both cells |
| libc `memcmp` | — | 6.95% (36,749) | new: per-compare callout |
| `bcmp@plt` | — (sites carry 0% heat) | 0.90% (4,763) | call overhead visible |
| libc `0x8f1ec` | 0.89% (4,268) | 0.81% (4,293) | shared libc helper |

Classification: the absorbed function (vanished/merged), the triplicated
function (shifted to one copy), the shared DFA search, and the new
memcmp/bcmp rows. The sub-0.5% tail is nearly equal: 20.7% of samples in
`pgo` vs 18.5% in `lto-pgo` (user-space remainder after the ≥0.5% rows and
kernel rows). Top-5 concentration: 74.5% / 77.6%. The bloat is in the head,
not the tail.

## Assembly

The pgo multi-line counter and the lto-pgo fused `parse_lines` execute the same
workload logic. They differ in how a token equality is compiled.

- **Static code size is refuted as the cause.** Hot-region size:
  lto-pgo = 12,980 B (single `parse_lines`, nm 0x139c58 sz 0x32b4) vs
  pgo = 20,172 B (`perform_multi_line_analysis` 10,004 + `parse_lines` clones
  4,520 / 4,372 / 1,276). Less code executes more instructions.
- **The pgo clones are duplicates, not specializations.** The two hot
  `parse_lines` copies share an identical call profile (10 `bl bcmp@plt` each;
  the small third copy has none) and differ in 226 + 212 of their ~2,237
  instruction lines (sorted-unique diff: 481 shapes shared) —
  register-allocation, branch-inversion, and block-order micro-variance from
  multi-CGU duplication. Fat-LTO deduplicates them. The "PGO lost a trained
  clone specialization" reading is refuted: there was nothing specialized to
  lose.
- **pgo: inline equality expansion.** `perform_multi_line_analysis` carries 10
  `bl bcmp@plt` sites with **0% annotate heat**. Length dispatch is inline
  immediates: `cmp #1..#4` series route short lengths to inline load-compare
  chains — byte/halfword pairs (`ldrh`+`ldrb`) with `ccmp` links for len ≤3,
  32-bit register loads on the len-4 paths, plus constant-token compares
  (e.g. the comma `#0x2c` / backslash `#0x5c` checks). Essentially all
  multi-line delimiters are short, so the hot path never calls out.
- **lto-pgo: per-compare libc callouts.** The fused `parse_lines` carries
  **21 `bl bcmp@plt` sites**. The two hot-zone sites at +0x798 and +0x840 —
  under the 5.59% loop head at +0x7a8 and the 5.28% head at +0x7ec — each do:
  `ldur` length → compare guard → 3 argument `mov`s → `bl bcmp@plt` →
  `ldp`×2 spill-reloads (+0x79c/+0x7a0 and +0x844/+0x84c — +0x848 is
  `mov x8, x24` — fed by the `stp`×2 spills earlier in the frame) →
  `cbnz w0, 7ec`. The inline ladder survives only
  on cold or constant-length paths — e.g. the backslash check at the
  `mov w9, #0x5c5c` site reads 0.05% (0.35% on its ladder entry).
- **Whitespace-scan loops are identical**: ~9 instructions per iteration in
  both cells (extracts: `pgo-perform_multi_line_analysis.txt`,
  `lto-pgo-parse_lines-139c58.txt`). The scans are not the difference.
- **Annotate zones** (zonesum3.awk over the committed annotate files; method:
  last-address attribution; percents are per-symbol local shares,
  `[percent: local period]`): lto-pgo token-compare/bcmp zone
  [+0x724, +0x860] = 35.4% of `parse_lines` samples ≈ 105 K (independently
  recomputed for this record: 35.46%), scans 20.1% ≈ 60 K, diffuse remainder
  44.5% ≈ 132 K. pgo compare machinery = 50.2% of `perform_multi_line_analysis`
  samples ≈ 102 K, scans 34.3% ≈ 70 K. Heat sits on the same logical compares
  in both cells; lto-pgo pays more instructions per compare.

## Instruction arithmetic

Observed: +8.94 G instructions per run (49.29 → 58.24 G) and +2.19 G branches
(3.940 → 6.125 G) at a flat branch-miss count. The added branches are predicted
dispatch/compare branches, not new loop work.

Loop-head cycle volumes, computed per symbol (annotate-local share × that
symbol's own samples; the fixed 100 K-cycle period; samples ∝ cycles is the
standing assumption): pgo 0.0521 × 203,233 ≈ 10.6 K samples ≈ 1.06 G cycles;
lto-pgo 0.0528 × 297,614 ≈ 15.7 K ≈ 1.57 G cycles — ratio ≈ 1.48×. The fused
lto-pgo loop head is not time-equivalent to pgo's. The work-count inference
(N) below does not lean on head equivalence.

Per compare (stated assumptions, counted from the extracts): the inline ladder
costs ~9–11 instructions with no spills; the call path costs ~17–22 —
3 argument moves + `bl` + PLT thunk + glibc length dispatch inside memcmp +
4 spill-reloads behind the 2 `stp` spills — plus the post-call test/cset.
The per-compare delta is +6–13 instructions. Compare count N is not directly
measurable; the +2.19 G extra branches per run at ~2–4 extra branches per
callout put N ≈ 0.5–1.1 G compares per run. The band +6–13 × N gives
+3–14 G instructions per run — the observed +8.94 G/run sits in its mid-band.
Independently: the 36,749 memcmp samples cover the 3 reps, so the memcmp body
alone costs ≈ 1.22 G cycles per run; at assumed memcmp-class IPC 1–2 that is
≈ 0.6–2.5 G instructions inside libc per run, roughly 15–30% of the
+8.94 G/run delta — the majority of the callout cost is caller-side (argument
moves, spill-reloads, PLT, return test). The instruction delta is real
executed work, not a sampling artifact.

## Verdict

Fat-LTO fuses tokei's hottest function. `parse_lines` absorbs the inlined
`SyntaxCounter::perform_multi_line_analysis` (3 `parse_lines` copies dedup to
1; the distinct crate hashes in the two cells' symbols prove different
codegen universes). Under the fat-LTO codegen universe, the hot
variable-length context-token equality flips. In pgo it is LLVM's inline
memcmp-equality expansion: a runtime length ladder, fully inline for lengths
1–4, which covers essentially all multi-line delimiters
(perform_multi_line_analysis's 10 `bcmp` sites show 0% heat; the
`parse_lines` copies' 20 sites carry ≈0.01% total — 0.05%/0.03% local on two
sites). In lto-pgo it is per-compare libc callouts: 21 `bl bcmp@plt` sites;
the hot zone pays 3 argument moves + `bl` + PLT thunk + glibc length dispatch
+ 4 spill-reloads behind 2 `stp` spills. Result: branches +55.4% (3.94 →
6.13 G) at a flat branch-miss count (126.0 → 125.8 M — predicted dispatch
branches, not new work); instructions +18.1% (49.29 → 58.24 G); only
one-third offset by +6.7% IPC — lto-pgo's layout genuinely wins
(icache-miss/1K −20%, dcache-miss/1K −16%, branch-miss rate −36%) — for a net
wall of **+10.7%**.

## Scope

App-specific, and stated as such. Ripgrep does not regress (rg-literal:
lto-pgo −6.43% vs pgo −4.08%; results.csv). Typst does not regress
(−18.94% vs −18.15%). Tokei's hot pattern — a fused parse loop whose hottest
operation is variable-length token equality — is what triggers the flip.
This is not a general "LTO hurts PGO" law; it is a codegen-universe interaction
on one workload shape. The original-era x86 table (README.md:74) shows the
same tokei ordering with a larger gap (`pgo` −11.7% vs `lto-pgo` +0.3%) —
supporting the workload-shape framing.

## Attempt history (refuted theories, kept on purpose)

1. **Stale artifact / inert PGO** — refuted. Provenance (build-time script
   `ba1b2dc`, no semantic `pgo|lto-pgo` diff to HEAD), `.text` fingerprints
   (0.22% below the primer-bound reference, 9.8% below the runtime-verified
   inert fat-LTO class), and runtime class (58.24 G instructions, 3.75–3.77 s
   — bound, not lto-class) all confirmed the measured binaries. See the
   confound check above.
2. **Static code bloat** — refuted. The lto-pgo hot region is *smaller*
   (12,980 B vs 20,172 B) and `.text` is smaller overall (−9.9% vs pgo). Less
   code, more instructions.
3. **Lost PGO clone specialization** — refuted. The pgo `parse_lines` clones
   are duplicates (identical call profile, micro-variance only), not trained
   specializations; fat-LTO deduplicated redundancy, not value.
4. **Sub-0.5% tail effects** — refuted. Tails are nearly equal (20.7% vs
   18.5% of samples). The difference lives in the head.
5. **Cache/layout pressure as primary cause** — refuted. lto-pgo's cache
   counters are *better* (icache/1K −20%, dcache/1K −16%). Layout is the
   partial offset (IPC +6.7%), not the cause.

Investigation warts, recorded honestly: the planner-prescribed smoke command
for the record run carried a cwd defect — the scenario cwd is the corpora root
(`$CORPORA`), not `$CORPORA/linux-6.12`. Attempt 1 failed within ~5 ms, and the
failure was silenced by the output redirect. qa re-ran with the scenario-true
cwd. There is no defect in `scripts/80-perf-stat.sh` or
`scripts/82-perf-record.sh`; the record script needed zero fixes and is now
proven end-to-end (its first exercise after the ripgrep record).

## README / results.csv correction check

Published numbers are CONFIRMED by two independent counter passes (this Dec-3
pass and the committed Dec-2 pass; agreement ≤0.94% on wall and instructions).
**No correction required** to README or results.csv. Proposal, not applied:
an optional one-line README pointer to this record near the tokei results
table/notes. Left to the reviewer/commit task.

## Reproduction

```
VARIANTS="pgo lto-pgo" RUNS=10 scripts/80-perf-stat.sh tokei
DIFFPAIRS="pgo lto-pgo" REPS=3 scripts/82-perf-record.sh tokei pgo lto-pgo
# assembly, on the aarch64 host (or via scripts/docker-run.sh ...):
nm -S artifacts/tokei/{pgo,lto-pgo}/tokei
objdump -d artifacts/tokei/{pgo,lto-pgo}/tokei
```

- Both scripts skip existing artifacts; delete the tokei files below to re-run.
- Container `rust-research-env:aarch64-v1.2` with `--security-opt
  seccomp=unconfined`; workload pinned to CPUs 6,7 via `scripts/scenarios.sh`.
- `perf.data` is ephemeral (container `/tmp`); only the committed text
  artifacts remain.

Committed evidence (`results/raw-perf/`): `perf-stat-tokei-tokei-kernel-{pgo,
lto-pgo}.csv`, `hotspots-tokei-tokei-kernel-{pgo,lto-pgo}.txt`,
`hotspots-diff-tokei-tokei-kernel-pgo-lto-pgo.txt`,
`annotate-tokei-tokei-kernel-{pgo,lto-pgo}-{1,2,3}.txt` — 11 files.

Gitignored evidence: `logs/tokei-disasm/` (`nm-hot-pgo.txt`,
`nm-hot-lto-pgo.txt`, `pgo-perform_multi_line_analysis.txt`,
`pgo-parse_lines-hotA-1982ec.txt`, `pgo-parse_lines-hotB-23e6e8.txt`,
`pgo-parse_lines-small-1304b4.txt`, `lto-pgo-parse_lines-139c58.txt`,
`pgo-try_find_fwd-dfa.txt`, `lto-pgo-try_find_fwd-dfa.txt`) and
`logs/k3-82-perf-record.log`.

## Caveats

- Training profile = benchmark workload (train = test), so the cell gains are
  best-case, not generalization — the standing house caveat.
- tokei is multithreaded; pinning to the 2-core A720 pair makes the cells
  comparable, not absolutely fast.
- Kernel rows are unsymbolized (`kptr_restrict=1`, no kallsyms in the
  container) but present in both cells (4.80% / 3.93% — the ≥0.5% rows only);
  the comparison is user-space.
- Annotate zone percents are per-symbol local shares; zone attribution is by
  last address (zonesum3.awk). The lto-pgo compare zone was independently
  recomputed for this record (35.46% vs 35.4%).
- Compare count N is a stated band (0.5–1.1 G, from extra branches per run ÷
  extra branches per callout), not a measurement; the instruction arithmetic
  holds across the whole band.
