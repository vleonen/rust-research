# tokei pgo vs pgo-bolt — localisation record (opi6 arm64, 2026-12-03)

Labels: **A** = `artifacts/tokei/pgo/tokei`, **B** = `artifacts/tokei/pgo-bolt-src/tokei`
(the preserved pre-BOLT input), **C** = `artifacts/tokei/pgo-bolt/tokei` (the BOLT
output). This is a localisation study: which functions carry the pgo→pgo-bolt
instruction excess, and what codegen change produces it. It is not a
which-layer study.

Batch labels used below: AC1–AC8 are this batch's acceptance criteria and
S1–S15 are its task ledger. Both live in the batch's uncommitted session
plan; every citation of that plan resolves to Appendix A.

## 1. Question

On opi6/arm64, `pgo-bolt` vs `pgo` is app-dependent (README.md:497-502).
tokei is the largest `pgo-bolt`-vs-`pgo` loss on opi6: +3.44% wall.
ripgrep also loses, less (+2.54% literal / +1.18% regex). typst (−2.15%)
and ruff (−1.05%) win. The committed matrix shows the same tokei loss:
`pgo` −28.36% vs `pgo-bolt` −25.89% vs baseline (results/results.csv:24-25).
B runs ~+5% more instructions than A per run. The questions: where do the
extra instructions live, and what codegen change carries them?

## 2. What committed counters say

- Session-note anchors (uncommitted, Appendix A): B/A wall ×1.0369, instr
  ×1.0510 (+2.515 G/run); branches only +7.6 M/run — the excess is not
  branchy.
- Session-note anchor (uncommitted, Appendix A): C/B wall ×1.0020 — BOLT
  is runtime-neutral on top of B.
- Total committed C/A = +3.44% (README.md:497-502), matrix medians
  3391.8 ms (A) vs 3508.4 ms (C), cv 0.21/0.17% (results/results.csv:24-25,
  raw JSONs results/raw/tokei-pgo-tokei-kernel.json,
  results/raw/tokei-pgo-bolt-tokei-kernel.json).
- Committed-era counter CSVs: A 49.29 G, B 51.81 G, C 51.59 G instr/run
  (results/raw-perf/perf-stat-tokei-tokei-kernel-pgo.csv,
  -pgo-bolt-src.csv, -pgo-bolt.csv; README.md:705-711).
- These come from the committed matrix recorded earlier on 2026-12-03.

## 3. Method

- Timing: `RUNS=30 WARMUP=2
  OUTDIR=$PWD/results/raw-perf/tokei-pgo-bolt
  scripts/83-study-timing.sh tokei pgo pgo-bolt-src pgo-bolt` (two warmup
  runs per cell, hyperfine command verbatim from `scripts/50-bench.sh`;
  run from the repo root so `$PWD` resolves there — a fresh shell has no
  `$RSEARCH_ROOT`. OUTDIR absolute is the recommendation; 83 also
  canonicalizes a relative OUTDIR to absolute by an ancestor walk, so a
  relative path lands where it pointed). Produces the study-timing
  JSONs in the study dir (Appendix A, S5 scope). Per-run walls live inside
  those JSONs; the separate `walls-*.txt` per-rep logs are an 82 artifact
  (below).
- Counters: `VARIANTS="pgo pgo-bolt-src pgo-bolt" RUNS=10
  OUTDIR=$PWD/results/raw-perf/tokei-pgo-bolt
  scripts/80-perf-stat.sh tokei`
  (default event set) plus `STATMODE=task
  EV=task-clock,context-switches,cpu-migrations,page-faults,instructions
  TAG=soft` (10 runs each; study dir `perf-stat-tokei-tokei-kernel-*.csv`
  and `*-soft.csv`).
- Sampling: `scripts/82-perf-record.sh` dual event — cycles `-c 100000`
  REPS=3, instructions `PERIOD=2000000` REPS=5, `PLIMIT=0.1`,
  `DIFFPAIRS="pgo pgo-bolt-src; pgo-bolt-src pgo-bolt; pgo pgo-bolt"`
  (Appendix A, S7 scope). Per-rep `walls-*.txt` were logged alongside
  (then-default behavior; `WALLS=1` opt-in after the skip-existing fix —
  §16, §17).
- Normalisation: `scripts/84-perf-topn.py` rules R1–R7 (offset strip,
  suffix fold, Rust v0+legacy demangle with disambiguator stripping,
  explicit buckets, copy merging, normalized-name cross-variant join,
  loud R7 checks). Golden test reproduces the committed hotspots table
  within 0.01 pt (Appendix A, S4 T3 result note).
- Null band: same-binary cross-session comparison (committed pgo hotspots
  vs in-session pgo hotspots) fixes the method noise floor (§7).

### Quiet-gate methodology (coordinator ruling #2, 2026-12-03)

The original quiet criterion was a pinned-pair IRQ bound of ≤100
non-idle ticks per 5 s on cpus 6,7. It failed in five consecutive windows
on 2026-12-03 (467 → 1376 → 501 → 374/403/789 ticks/5 s) while the parent
session's own probes read the same pair at ~0–15 ticks/5 s in the same
period (uncommitted session note, Appendix A). The traffic was attributed to
the qa session's own container/dispatch infrastructure — retrying cannot
fix a self-defeating gate. The host owner's standing characterization is
that this host is never fully quiet; the loadavg baseline ~1.1–1.5 was
waived by coordinator ruling #1. The amended binding criterion: (1)
non-idle /proc/stat pair-sum (user+system+irq+softirq+steal, cpus 6,7)
≤800 ticks per 5 s; (2) stability recheck ≥2 min later within 2×; (3)
continuous per-leg logging to the committed
`results/raw-perf/tokei-pgo-bolt/irq-log.txt`; (4) retained checks — no
build/bench processes, no containers, governor performance, paranoid −1.

Validity argument: the study's claims are ratio-based same-session
comparisons (A/B/C interleaved legs), which are common-mode robust against
residual background load. Per-cell cv gates (stat instr ≤0.5%, wall ≤2%)
apply with a rerun rule. The AC1 ±0.3 pt anchor vs the committed matrix is
the canary for day-level drift (§6).

Two script fixes are part of the method record. First, this host's perf
6.6 emits no `duration_time` row at all, so the STATMODE gate was amended
to require the task-clock row per run (verified against the committed CSVs;
Appendix A, S2/S6 notes). Second, the host
`perf_event_max_sample_rate` of 40500 throttles small sampling periods,
which invalidated the first T4 negative-control choice and set the working
one (§15).

## 4. In-session measurement conditions

Per-leg D2 gate readings (delta1/delta2 = non-idle pair ticks per 5 s,
first and stability recheck; `results/raw-perf/tokei-pgo-bolt/irq-log.txt`):

- leg1 (timing): 2/1 ticks — PASS.
- leg2 (counters): 0 ticks, stability cited from leg1 recheck (<10 min gap)
  — PASS; leg2 sub-legs 2a=0, 2b=0.
- leg3 (sampling): 2/3 ticks — PASS.

`irq-log.txt` is committed alongside (164 lines, 10 s samples, all legs).
The machine was idle by the amended criterion for every measurement leg.

## 5. Three-way counter table

Medians over 10 runs per cell, from the study dir CSVs
(`results/raw-perf/tokei-pgo-bolt/perf-stat-tokei-tokei-kernel-*.csv`);
walls from the study-timing JSONs (30 runs per cell).

| counter | A pgo | B pgo-bolt-src | C pgo-bolt | B−A | C−B |
|---|---|---|---|---|---|
| instructions/run | 49.31 G | 51.79 G | 51.57 G | +5.03% | −0.41% |
| IPC | 3.122 | 3.189 | 3.197 | +2.15% | +0.25% |
| cycles/run | 15.79 G | 16.24 G | 16.13 G | +2.83% | −0.66% |
| branches/run | 3.941 G | 3.945 G | 2.912 G | +0.11% | −26.2% |
| branch-miss rate | 3.209% | 3.208% | 4.200% | +0.001 pt | +0.99 pt |
| cache-miss rate | 0.731% | 0.643% | 0.640% | −0.088 pt | −0.003 pt |
| L1-icache misses/run | 56.78 M | 53.71 M | 46.53 M | −5.4% | −13.4% |
| iTLB misses/run | 14.55 M | 16.30 M | 11.78 M | +12.1% | −27.7% |
| wall median (cv) | 3441.4 (0.136%) | 3541.1 (0.131%) | 3527.6 (0.136%) | +2.90% | −0.38% |

Counter cv gates: instr cv 0.05–0.06% (≤0.5% PASS), wall proxy cv
1.20/1.59/1.33% (≤2% PASS) (Appendix A, S6 result note).
Σcycles÷wall flatness 0.57% (±1% PASS).

## 6. Decomposition and anchor honesty

Anchor provenance differs by anchor (Appendix A has the full table). The
committed anchor is C/A +3.44% (README.md:497-502; results/results.csv:24-25,
medians 3391.8 vs 3508.4 ms). The B/A wall ×1.0369, instr ×1.0510
(+2.515 G/run) and C/B wall ×1.0020 figures are session-note anchors
(uncommitted) — they trace to the batch's working note, not to any
committed artifact; the committed matrix has no `pgo-bolt-src` row. Note
these B/A and C/B anchors come from different sessions; they do not
multiply exactly to the committed total
(1.0369 × 1.0020 = 1.0390 vs 1.0344 — a 0.46 pt provenance gap).

In-session (this study, interleaved legs): B/A +2.90%, C/B −0.38%, C/A
+2.50% (study-timing JSONs; §5). Composition is exact:
1.0290 × 0.9962 = 1.0250.

The decomposition closes without residue, in-session and per anchor set:

- wall ≈ instr ÷ IPC: +5.03% instr ÷ +2.15% IPC = +2.83% cycles, measured
  cycles +2.83%, wall +2.90% (study CSVs).
- session-note B/A (uncommitted, Appendix A): ×1.0510 instr with the
  note's IPC shift → session-note wall ×1.0369 (same form).
- C/B: −0.41% instr with +0.25% IPC → −0.38% wall in-session; ×1.0020
  session-note anchor (uncommitted, Appendix A) — BOLT is runtime-neutral
  in both.

**AC1/AC7 honesty block.** The committed wall anchor is NOT reproduced at
±0.3 pt: in-session C/A +2.50% vs committed +3.44%. The gap is an A-cell
environmental day-drift: A +1.46% vs its committed median, C +0.55%
(results.csv:24-25 vs study-timing JSONs; same artifacts, byte-identical
outputs per the S1 census — Appendix A, S1 result note).
The instruction anchor reproduces to 0.04%: A 49.31 vs committed 49.29 G,
B 51.79 vs committed 51.81 G, B−A +2.48 vs +2.515 G. The record never
claims absolute timing precision; the canonical matrix stays
results/results.csv. This study is a same-session internal comparison.

## 7. Flat profiles

Top-20 by share, per event, from `84 --tsv` output
(`results/raw-perf/tokei-pgo-bolt/topn-*.tsv`). Names shortened:
SC:: = `tokei::language::syntax::SyntaxCounter::`,
LT:: = `tokei::language::language_type::LanguageType::`,
aho:: = `aho_corasick::automaton::`.

Cycles event (share %):

| # | name | A | B | C |
|---|---|---|---|---|
| 1 | SC::perform_multi_line_analysis | 41.40 | 43.92 | 44.49 |
| 2 | LT::parse_lines (merged 2 copies) | 15.38 | 14.84 | 14.63 |
| 3 | aho::try_find_fwd | 14.86 | 14.85 | 14.89 |
| 4 | unshown (below PLIMIT) | 11.90 | 11.33 | 11.29 |
| 5 | kernel bucket | 10.70 | 10.06 | 9.82 |
| 6 | other-binary | 2.72 | 2.53 | 2.46 |
| 7 | realloc | 0.50 | 0.37 | 0.35 |
| 8 | __aarch64_cas4_acq | 0.26 | 0.24 | 0.25 |
| 9 | globset::GlobSet::matches_candidate_into | 0.24 | 0.24 | 0.23 |
| 10 | globset::LiteralStrategy::matches_into | 0.19 | 0.19 | 0.17 |
| 11 | cfree | 0.18 | 0.18 | 0.17 |
| 12 | regex_automata::hybrid::search::find_overlapping_fwd | 0.18 | 0.18 | 0.18 |
| 13 | rayon for_each Folder::consume | 0.18 | 0.16 | 0.17 |
| 14 | tokei::utils::fs::get_filename | 0.18 | 0.15 | 0.14 |
| 15 | globset::BasenameLiteralStrategy::matches_into | 0.15 | 0.16 | 0.16 |
| 16 | tokei::language::embedding::RegexCache::build | 0.15 | 0.00 | 0.00 |
| 17 | malloc | 0.15 | 0.15 | 0.14 |
| 18 | ignore::dir::Ignore::matched_dir_entry | 0.13 | 0.13 | 0.12 |
| 19 | ignore::walk::Worker::run | 0.12 | 0.10 | 0.11 |
| 20 | rayon par_bridge UnindexedProducer::fold_with | 0.11 | 0.11 | 0.12 |

Instructions event (share %):

| # | name | A | B | C |
|---|---|---|---|---|
| 1 | SC::perform_multi_line_analysis | 58.58 | 60.78 | 60.75 |
| 2 | LT::parse_lines (merged 2 copies) | 15.36 | 14.59 | 14.33 |
| 3 | aho::try_find_fwd | 14.59 | 13.97 | 13.99 |
| 4 | unshown (below PLIMIT) | 7.13 | 6.89 | 7.25 |
| 5 | kernel bucket | 1.94 | 1.77 | 1.64 |
| 6 | other-binary | 1.02 | 0.85 | 0.85 |
| 7 | realloc | 0.20 | 0.18 | 0.19 |
| 8 | globset::GlobSet::matches_candidate_into | 0.18 | 0.16 | 0.16 |
| 9 | tokei::language::embedding::RegexCache::build | 0.17 | 0.00 | 0.00 |
| 10 | regex_automata::hybrid::search::find_overlapping_fwd | 0.16 | 0.14 | 0.15 |
| 11 | globset::BasenameLiteralStrategy::matches_into | 0.15 | 0.16 | 0.16 |
| 12 | globset::LiteralStrategy::matches_into | 0.14 | 0.14 | 0.15 |
| 13 | __aarch64_cas4_acq | 0.13 | 0.14 | 0.12 |
| 14 | cfree | 0.13 | 0.11 | 0.13 |
| 15 | ignore::dir::Ignore::matched_dir_entry | 0.13 | 0.13 | 0.12 |

The top-3 trio (perform / try_find_fwd / parse_lines) is identical in
every cell and both events (Appendix A, S7 result note).
The excess concentrates in rank 1. The kernel bucket is ~10% of cycles and
environment-driven. Its headline swing needs a like-for-like caveat: the
committed hotspots file is cut at 0.5% (perf PLIMIT 0.5), while the
in-session bucket aggregates rows ≥0.1% (PLIMIT 0.1). Compared at the
mismatched thresholds the swing reads +5.9 pt (4.80% vs 10.70%); at the
same ≥0.5% cut in both sessions it is +2.0 pt (4.80% vs 6.75%), and the
two dominant kernel symbols are stable (3.74% → 4.04%). The cross-session
null band on shares is ±1.2 pt, while same-session 2σ is 0.15–0.20 pt
(§8 controls; 84 null-band run, committed vs in-session pgo hotspots).
Same-session share deltas below ~0.3 pt stay unresolved.

## 8. Instruction-excess attribution (A→B, instructions event)

`84 topn --instr-gb 49.31 51.79` on the instructions-event hotspots
(`results/raw-perf/tokei-pgo-bolt/topn-a-vs-b-instructions.tsv`). Δinstr
per function = share_B·51.79 − share_A·49.31, G/run, 2σ binomial errors
from per-cell sample counts.

| rank | function | share A→B | Δshare ±2σ | Δinstr G ±2σ |
|---|---|---|---|---|
| 1 | SC::perform_multi_line_analysis | 58.58→60.78 | +2.20±0.39 | **+2.592 ± 0.197** |
| 2 | tokei::language::embedding::RegexCache::build (A-only) | 0.17→0.00 | −0.17±0.02 | −0.084 ± 0.012 |
| 3 | aho::try_find_fwd | 14.59→13.97 | −0.62±0.28 | +0.041 ± 0.141 |
| 4 | LT::parse_lines (merged) | 15.36→14.59 | −0.77±0.28 | −0.018 ± 0.144 |

Every other matched function is ≤0.010 G (realloc, globset×3,
regex_automata, cfree, cas4_acq, ignore::dir). Closure: named functions
+2.530, kernel −0.040, other-binary −0.063, unshown residual +0.052 →
**+2.479 G (table sum) ≈ counter +2.48 G** (unshown residual uncertainty ±0.20 pt ≈
±0.10 G). Cross-ref: the session-note anchor is +2.515 G (uncommitted,
Appendix A); the committed counter pair is 51.81 vs 49.29 G
(README.md:705-711). The excess is a
one-function story.

## 9. Annotate/assembly — the codegen change

Annotate artifacts: `results/raw-perf/tokei-pgo-bolt/annotate-tokei-tokei-kernel-{pgo,pgo-bolt-src,pgo-bolt}-evinstructions-{1,2,3}.txt`
(top-3 trio per cell). Static instruction counts per annotated function:

| function (static instr) | A | B | C |
|---|---|---|---|
| perform_multi_line_analysis | 1705 | 2034 (+329, +19.3%) | 961 |
| try_find_fwd | 623 | 623 (identical) | 346 |
| parse_lines (both copies) | 683+663 = 1346 | 675+655 = 1330 | 428+401 = 829 |

**B is a full lineage rebuild, not a BOLT rewrite of A.** B is the
preserved BOLT input (primer generate→use PGO + `--emit-relocs`,
`scripts/build-variant.sh` pgo-bolt recipe). The crate disambiguators
differ: A = Cs6YDVrnr93K7, B = C = Csf67V95n9PEl, and the whole dep tree
is re-hashed (log, once_cell, regex, aho_corasick, alloc all carry new
hashes; Appendix A, S1 result note). 84's R3
disambiguator stripping is what makes the cross-variant name join valid.

What changed inside `perform_multi_line_analysis` (A → B):

- Frame grows 0x290 → 0x2d0: **+64 B = +8 spill slots**.
- Hot region (lines with sampled share > 0) grows 150 → 170 lines:
  +5 stp, +4 ldr, +3 cmp, +2 each ldp/adrp/b.eq/b.cc/cbnz — spill/reload
  and bounds-test scaffolding inside the loop.
- Hot mix shifts: memory ops 36%→42%, tests 32%→35%, ALU 10%→2% of the
  hot-region sampled weight.
- The +329 static instructions are mostly **cold**: panic sites
  (`slice_index_fail`) 12→14, `free@plt` 11→13, +5 `embedding::save_captures`
  and +5 `once_cell` call sites — every new call site samples 0.00.
- The core hot blocks are identical: 16-bit `ldrh` class-table loads,
  `lsl`, `cmp #0x20` space scans — the same algorithm, same iteration
  count.

**Per-iteration arithmetic.** perform's dynamic instructions grow
28.88 G → 31.48 G = **+2.59 G = +9.0% per iteration** (the input fixes the
iteration count). +20 hot static lines on a 150-line hot body ≈ +13% hot
size, consistent with the measured +9% (some added instructions sit on
cold branches inside the loop). The codegen change is named: the
primer-profile recompilation changes register allocation and spill
scaffolding in the one dominant loop — not new computation, not BOLT.

**C (BOLT `--split-functions=3`) is neutral by construction.** BOLT moves
~44% of each function's static body into `.cold` split fragments
(perform 961, try_find 346, parse_lines 829), dynamic instructions stay at
B's level (all C/B per-function deltas within 2σ of 0, §8 pair B/C),
matching the session-note anchor ×1.0020 (uncommitted, Appendix A) and the
in-session −0.38%. AC4 satisfied.

## 10. Parallel-efficiency check (H2)

- Zone shares (84 `zones`, cycles event): parking_lot, crossbeam, regex,
  token_store = 0.00 in all three cells; aho_corasick flat
  (14.86/14.85/14.89); the tokei crate group holds the shift
  (57.11/58.91/59.26).
- task-clock÷wall ratio, recomputed from the committed artifacts
  (formula: perf task-clock median over 10 runs, `*-soft.csv`, ÷ hyperfine
  wall median over 30 runs, study-timing JSONs): A 2.0236, B 2.0045,
  C 2.0199 — spread 0.0191, under the 0.02 trigger but close to it.
  Mean basis (mean task-clock ÷ mean wall): 2.0245 / 2.0179 / 2.0249,
  spread 0.0070. Hyperfine's own `time_cpu`÷`time_wall_clock` summary is
  flat: 1.9763/1.9773/1.9771 median basis (spread 0.0010) and
  1.9764/1.9772/1.9772 mean basis (spread 0.0008). Verdict: borderline —
  the median-basis spread sits just under the trigger, the mean basis and
  hyperfine's own CPU÷wall ratio sit well under it. Not fired, but the
  margin is thin, not clean (S8 follow-up re-derivation; Appendix A,
  S6/S9 notes).
- ctx-switches/run is a bimodal two-regime metric: A = 5/10 high-cluster
  runs, B = 3/10, C = 5/10; per-run spread 7.4–9.4× (min/max 1381–10248,
  1418–13343, 1305–10951; `*-soft.csv`). Mean basis −15.0%, median basis
  −46.0% — both faithful summaries of the same file, neither eligible as
  codegen evidence: the shift is cluster-membership (3/10 vs 5/10 high
  runs), within binomial noise at n=10 (S8 follow-up re-derivation,
  Appendix A, S9 skip note).
- **H2 verdict: mechanism absent, contribution ≈ 0, bounded well under the
  hypothesized 0.5 pt.**

## 11. BOLT footprint census (P0)

From the S1 static census (Appendix A, S1 result note,
2026-12-03T20:25:02Z):

| binary | .text | notes |
|---|---|---|
| A | 1,997,156 B | matches matrix text_kb class (results/results.csv:24) |
| B | 2,000,092 B | +2,936 B vs A — the instruction excess is NOT size-additive |
| C | hot 387,556 + .text.cold 1,677,760 B | over `.bolt.org.text` 2,000,092 B — size-exact vs B |

- `.cold.0` symbols ×965 in C, 0 in A/B. `.eh_frame` 637,048 B in C with
  originals preserved. `.debug_*` absent in all three.
- Behavioral gate: tokei outputs byte-identical across A/B/C on the
  linux-6.12 corpus (6,487 B outputs).
- Consequence: B's +2.48 G dynamic-instruction excess lives in code-shape
  (spill scaffolding inside one loop), not in code volume.

## 12. H1–H4 verdicts

- **H1 (where the excess lives): CONFIRMED, form H1a — concentrated.**
  perform_multi_line_analysis carries 104.5% of the +2.48 G excess (96.6%
  at −2σ, threshold 60%); the mechanism is a profile-provenance rebuild
  (primer profile from B's own instrumented build) changing register
  allocation and spill scaffolding in the dominant loop. H1b (diffuse)
  rejected: every other function is within 2σ of 0.
- **H2 (parallel/lock efficiency): REFUTED.** Dep shares 0.00 everywhere;
  task-clock÷wall spread 0.0191 median basis (under the 0.02 trigger,
  §10); ctx nominal fire disqualified as cluster
  noise (§10).
- **H3 (cache/TLB/branch locality): BOUNDED, 0.1–0.4 pt.** icache misses
  −5.4% ≈ 0.39 pt of cycles, iTLB +12.1% ≈ 0.22 pt; branch-miss rate flat
  (3.209→3.208%); cache-miss rate improves (0.731→0.643%). Real but
  second-order; it does not carry the +2.9% wall shift.
- **H4 (method controls): PASS.** Controls: A-vs-A null band ±1.2 pt
  cross-session / 2σ 0.15–0.20 pt same-session; kernel bucket tracked
  per-cell (10.70/10.06/9.82); per-rep wall logging
  (`walls-tokei-tokei-kernel-*.txt` in the study dir — the study ran with
  walls enabled; `WALLS=1` is opt-in after the skip-existing fix);
  unmatched list =
  RegexCache::build 0.17% A-only (below the noise floor); Σshares
  100.01/100.01/99.99 (R7 band); sampled Δinstr +2.478 G (sampled Δ) vs
  counter +2.48 G = 0.1%.

## 13. Conditional phases

- **P5 (callers report): SKIPPED** — all three H2 triggers not fired
  (borderline, §10): task-clock÷wall spread 0.0191 median basis, shares
  0.00, ctx nominal fire disqualified as cluster noise
  (Appendix A, S9 skip note, 2026-12-03T23:01Z).
- **P6 (width sweep): SKIPPED** — same evidence line; the sweep would
  bound SE(S) for a hypothesis with 0.00 mechanism shares
  (Appendix A, S10 skip note).
- **Phase 7 (closure build): no evidence — out of scope.** No Phase-7
  trigger fired. Record-only: "Phase 7 recommended: none at this time."

## 14. Cross-arch evidence table (AC8)

Every row carries its source. bz-vl x86 rows cite committed records only;
this study's mechanism rows are opi6-only.

| claim | opi6 (arm64) | bz-vl (x86) | source |
|---|---|---|---|
| committed pgo-bolt vs pgo | tokei +3.44% loss | tokei −8.4% win | README.md:497-502 |
| decomposition-(i) app pattern | typst −2.15%, ruff −1.05%, ripgrep +2.54/+1.18 | typst −1.1%, ruff −0.1%, ripgrep −0.5/+0.2% | README.md:497-502 |
| pgo-bolt-src input binds pgo-class | tokei 51.81 vs 49.29 G (+5.1%) | not measured | README.md:705-711 |
| bz-vl input audit item 6 | not measured | tokei input .text 2,197.5 KB vs 2,222.0 KB anchor; 56.91 vs 55.94 G (+1.7%) | README.md:716-722 |
| committed matrix tokei row | pgo −28.36%, pgo-bolt −25.89% | n/a (matrix is opi6) | results/results.csv:24-25 |
| rebuild-codegen excess in perform (H1a) | measured (this study) | no bz-vl counterpart | results/raw-perf/tokei-pgo-bolt/topn-a-vs-b-instructions.tsv |
| BOLT runtime-neutral on B (C/B) | ×0.9962 in-session / ×1.0020 session-note anchor (uncommitted) | not measured for this cell pair | study-timing JSONs; Appendix A |
| earlier native-era tokei BOLT loss (+7.5%) | background context | n/a | README.md:554 |

## 15. Attempt history (including refuted theories)

- **Quiet-gate saga.** Five failed windows (467 → 1376 → 501 → 374/403/789
  ticks/5 s) against a ≤100-tick criterion, while parent-session probes
  read 0–15 ticks/5 s in the same period. Diagnosis: self-defeating gate —
  the qa session's own container/dispatch traffic trips it. Ruling #1
  waived the loadavg baseline (~1.1–1.5); ruling #2 replaced the criterion
  with ≤800 ticks/5 s pair-sum + 2-min stability recheck + continuous
  logging (§3; uncommitted session note, Appendix A; irq-log.txt).
- **T4 negative-gate control.** PERIOD=200 was invalid as a negative
  control: kernel throttling at `perf_event_max_sample_rate` = 40500 keeps
  ~414K samples, which passes the ≥10K gate. PERIOD=2e6 (the working
  instructions-event choice, REPS=5) yields ~123K samples per cell —
  ~24.6K per rep at ~4.9e10 instructions/run (committed headers:
  `# Samples: 123K/129K/128K of event 'instructions'`) — and passes
  because every cell stays above the gate. The ~24K figure is the
  cycles-event control arithmetic: 15.8 G cycles × 3 reps ÷ 2e6 — what a
  cycles record at that period would have yielded. PERIOD=8e6 fires the
  gate — recorded as the working negative control (irq-log.txt legs
  `leg0-t4` exit=0,
  `leg0-t4-corrected` exit=0, `leg0-t4-attempt3` exit=1).
- **duration_time gate fix.** perf 6.6 on this host emits no
  `duration_time` row; the STATMODE gate was re-defined to the task-clock
  row and a re-run aborts deterministically naming the cell
  (irq-log.txt: `leg0b-rerun-b exit=1 - deterministic duration_time abort`).
- **skip-existing hazard.** Extending 82's skip-existing gate to walls
  files would have let a default-path re-record overwrite committed
  hotspots/annotate artifacts. Fixed the same session: walls opportunistic,
  gate restored to the exact HEAD artifact set
  (Appendix A, S2 verification finding). The overwrite protection is the
  FORCE guard, not skip-existing: a re-record refuses with exit 3 when any
  target already exists, unless FORCE=1. Walls stay ungated by
  skip-existing — that remains true, but it is not the overwrite
  protection.
- **mean-vs-median ctx resolution.** S6 published means (−15.0%), S8
  published medians (−46.0%); both faithful extractions of the same
  -soft CSVs; resolved as bimodal two-regime metric, neither eligible
  (§10, S8 follow-up).
- **AC1 wall-anchor miss explained.** In-session C/A +2.50% vs committed
  +3.44%: A-cell day-drift +1.46%, C +0.55%; Δinstr reproduces to 0.04%;
  B's in-session IPC +2.15% vs A offsets part of its instruction excess
  (wall ≈ +5.03% instr ÷ +2.15% IPC ≈ +2.8% cycles; measured cycles
  +2.83%, measured wall +2.90%)
  (Appendix A, S5 result note).
- **REFUTED: branch-density excess.** Committed branches B−A only
  +7.6 M/run (+0.11% in-session) — the excess is not branchy.
- **REFUTED: cache/TLB locality.** Bounded ≤0.4 pt (H3, §12).
- **REFUTED: lock/dep contention.** parking_lot/crossbeam/regex/
  token_store shares 0.00 in all cells (§10).
- **REFUTED: BOLT-layout harm.** C/B neutral: every per-function Δinstr
  within 2σ of 0, wall −0.38% in-session, ×1.0020 session-note anchor
  (uncommitted, Appendix A).

## 16. Reproduction

All commands run from the repo root. Open the block with
`cd /home/vleonen/src/rust-research`; the commands use `$PWD`, because a
fresh shell has no `$RSEARCH_ROOT` (env.sh sets it inside the scripts, so
a bare `$RSEARCH_ROOT/...` prefix on the command line expands to an empty
prefix). The study dir
`results/raw-perf/tokei-pgo-bolt/` must be deleted (or the study-timing
JSONs removed) before a re-run: the scripts skip existing outputs.
OUTDIR is absolute everywhere; absolute stays the recommendation, and the
two scripts differ on relative paths: 82 rejects a relative OUTDIR
outright (it must sit under `$RSEARCH_ROOT` for the /work mount), while
83 canonicalizes a relative OUTDIR to absolute by an ancestor walk, so a
relative path lands where it pointed. 82's per-rep wall logs need
`WALLS=1` (opt-in after the skip-existing fix); this study ran with walls
enabled — the committed `walls-*` files prove it.

```sh
cd /home/vleonen/src/rust-research

# P1 timing (30 runs/cell, WARMUP=2)
RUNS=30 WARMUP=2 OUTDIR=$PWD/results/raw-perf/tokei-pgo-bolt \
  scripts/83-study-timing.sh tokei pgo pgo-bolt-src pgo-bolt

# P2 counters (default set, 10 runs/cell)
VARIANTS="pgo pgo-bolt-src pgo-bolt" RUNS=10 \
  OUTDIR=$PWD/results/raw-perf/tokei-pgo-bolt scripts/80-perf-stat.sh tokei
# P2 counters (task mode)
VARIANTS="pgo pgo-bolt-src pgo-bolt" RUNS=10 STATMODE=task TAG=soft \
  EV=task-clock,context-switches,cpu-migrations,page-faults,instructions \
  OUTDIR=$PWD/results/raw-perf/tokei-pgo-bolt scripts/80-perf-stat.sh tokei

# P3 sampling (cycles then instructions, three diff pairs)
WALLS=1 OUTDIR=$PWD/results/raw-perf/tokei-pgo-bolt PLIMIT=0.1 \
  DIFFPAIRS="pgo pgo-bolt-src; pgo-bolt-src pgo-bolt; pgo pgo-bolt" \
  scripts/82-perf-record.sh tokei pgo pgo-bolt-src pgo-bolt
WALLS=1 OUTDIR=$PWD/results/raw-perf/tokei-pgo-bolt PLIMIT=0.1 \
  EVENT=instructions PERIOD=2000000 REPS=5 \
  DIFFPAIRS="pgo pgo-bolt-src; pgo-bolt-src pgo-bolt; pgo pgo-bolt" \
  scripts/82-perf-record.sh tokei pgo pgo-bolt-src pgo-bolt

# P4 attribution (84; instruction anchors 49.31/51.79/51.57 G; from repo root)
python3 scripts/84-perf-topn.py topn \
  results/raw-perf/tokei-pgo-bolt/hotspots-tokei-tokei-kernel-pgo-evinstructions.txt \
  results/raw-perf/tokei-pgo-bolt/hotspots-tokei-tokei-kernel-pgo-bolt-src-evinstructions.txt \
  --variant pgo,pgo-bolt-src --instr-gb 49.31 51.79 \
  --tsv results/raw-perf/tokei-pgo-bolt/topn-a-vs-b-instructions.tsv
python3 scripts/84-perf-topn.py zones \
  results/raw-perf/tokei-pgo-bolt/hotspots-tokei-tokei-kernel-pgo.txt \
  results/raw-perf/tokei-pgo-bolt/hotspots-tokei-tokei-kernel-pgo-bolt-src.txt \
  --variant pgo,pgo-bolt-src

# null band + golden (S3/S4)
python3 scripts/84-perf-topn.py topn \
  results/raw-perf/hotspots-tokei-tokei-kernel-pgo.txt \
  results/raw-perf/tokei-pgo-bolt/hotspots-tokei-tokei-kernel-pgo.txt \
  --variant committed-pgo,today-pgo
python3 scripts/84-perf-topn.py topn \
  results/raw-perf/hotspots-tokei-tokei-kernel-pgo.txt \
  results/raw-perf/hotspots-tokei-tokei-kernel-lto-pgo.txt
```

Artifacts this record reads: study dir (46 files incl. `irq-log.txt`,
164 lines), `results/results.csv`, `results/raw/tokei-pgo*.json`,
`results/raw-perf/perf-stat-tokei-tokei-kernel-{pgo,pgo-bolt-src,pgo-bolt}.csv`,
`README.md`. The batch's task-result notes are uncommitted session notes
(Appendix A); every number taken from them is either re-derived above from
committed artifacts or flagged as a session-note anchor.

## 17. Caveats & limits

- Training workload = benchmark workload (train=test): the PGO profile is
  best-case for this scenario, not a generalization claim.
- Committed-matrix numbers come from the earlier 2026-12-03 run. The
  machine state differed; A drifted +1.46% by wall between runs. This
  record never claims absolute timing precision (AC1 honesty block, §6);
  results/results.csv stays canonical.
- The ctx-switches counter is bimodal; mean and median are both reported
  and neither carries codegen evidence (§10).
- The unshown residual (perf `--percent-limit 0.1`) carries ±0.10 G
  uncertainty on the attribution closure (§8).
- Cross-session share null band is ±1.2 pt; same-session 2σ is
  0.15–0.20 pt on top functions; deltas below ~0.3 pt same-session stay
  unresolved (§7).
- Single app (tokei), single scenario (tokei-kernel), single host (opi6
  arm64). The x86 counterpart of the rebuild-codegen mechanism was NOT
  measured — those rows are opi6-only (§14).
- B is a different compilation lineage than A by construction; the
  study localises the excess to that rebuild's codegen, it does not
  attribute it to a specific primer-profile property.
- Wall logging in 82 is `WALLS=1` opt-in after the fix round. This study
  ran with walls enabled; the committed `walls-*` files in the study dir
  prove it (§12, §16).
- Perf sampling shares carry binomial 2σ only; skid on aarch64 is not
  modelled (same instrument across cells, so ratios are affected
  common-mode).

## Appendix A — anchor provenance

The batch's working note (the session-store plan file) is
uncommitted. Every citation of it above resolves to this table, and the
AC1–AC8 / S1–S15 labels referenced above are that note's acceptance
criteria and task ledger. The committed matrix has no `pgo-bolt-src` row,
so no committed artifact carries B/A or C/B wall anchors.

| anchor | value | source status |
|---|---|---|
| C/A wall, committed matrix | +3.44% | committed: results/results.csv:24-25 — medians 3391.8 vs 3508.4 ms, cv 0.21/0.17% |
| B/A wall | ×1.0369 | uncommitted session note (batch brief) |
| B/A instructions | ×1.0510 (+2.515 G/run) | uncommitted session note (batch brief) |
| C/B wall | ×1.0020 | uncommitted session note (batch brief) |
| B/A wall, this study | +2.90% | in-session re-measurement: walls 3441.4/3541.1/3527.6 ms (A/B/C), committed in the study dir (study-timing JSONs) |
| C/B wall, this study | −0.38% | in-session re-measurement, same walls |

The uncommitted B/A and C/B anchors come from different sessions and do
not multiply exactly to the committed total
(1.0369 × 1.0020 = 1.0390 vs 1.0344). Where both exist, this record
quotes the in-session measurement as the checked value and the
session-note anchor as provenance-disclosed context. Numbers cited from
S-result notes elsewhere in the record (census timestamps, cv gates,
scope notes) come from the same uncommitted note; the underlying
measurements they describe are the committed study-dir artifacts named
alongside each citation — except the S1 census numbers, which trace to
the on-disk gitignored `artifacts/` binaries (record §11).

## 18. Closure (2026-12-04) — prediction tested by the unified build generation

This record's forward pointer (§13, "Phase 7 (closure build): no
evidence — out of scope") implied the test this batch ran: rebuild the
`pgo-bolt` input so that it IS the `pgo` artifact (no recompilation, no
fresh primer profile), and the +5.03% instruction excess should
disappear. The unified build generation (2026-12-04) implements exactly
that — BOLT cells are layout passes over the parent's gated artifact,
lineage by construction — and the prediction is CONFIRMED on both
machines:

- arm64 (opi6): `pgo-bolt` output executes 49.028 G instructions/run vs
  its parent's 49.289 G (−0.53%) — both within 0.6% of this record's
  committed A-anchor 49.31 G
  (`results/raw-perf/unified-gates/tokei-pgo-bolt-parity/summary.txt`).
- x86_64 (bz-vl): −0.14% vs parent
  (`results/raw-perf/unified-gates/tokei-pgo-bolt-parity/summary.txt`
  on the bz-vl tree).

The +5.03% provenance drift mechanism is eliminated by construction:
there is no recompiled input left to drift. The wall component is a
different story, recorded honestly: `pgo-bolt` vs `pgo` wall flipped
sign vs this record's committed era on both machines (arm64 −1.11%
today vs +3.44% committed; x86_64 +1.31% today vs −8.4% committed) —
era-level wall variance with the instruction stream closed, not a
codegen change. Full scorecard and the ruling trail:
`results/build-standardization-2026-12.md` (§5.1 and §2).
