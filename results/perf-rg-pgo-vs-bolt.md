# perf study: why standalone PGO beats standalone BOLT on ripgrep (opi6)

Date: 2026-12-03 · Machine: opi6 (hybrid aarch64, Cortex-A720 pair, CPUs 6,7)
Tooling: vendor `perf` (kernel-matched) inside `rust-research-env:aarch64-v1.2`
with `--security-opt seccomp=unconfined`. Governor `performance` throughout.
Committed deltas quoted from the uniform 2026-12-02 re-measure (30 runs/cell,
`results/results.csv`).

## Question

Standalone `pgo` beats standalone `bolt` on ripgrep on both scenarios:
`rg-literal` pgo −4.08% vs bolt −2.45%; `rg-regex` pgo −5.95% vs bolt −2.75%
(results.csv, 2026-12-02 re-measure, 30 runs, cv ≤ 0.76). The two cells share
their codegen ancestry: `pgo` = baseline + `rustc -Cprofile-use`; `bolt` =
baseline + post-link BOLT. PGO removes work at compile time. BOLT rewrites an
existing instruction stream post-link — layout plus its default simplification
passes, not a pure reorder. Why does the work reduction beat the post-link
optimization here?

## Method

- perf-stat matrix: `VARIANTS="baseline pgo bolt" RUNS=10
  scripts/80-perf-stat.sh ripgrep`, quiet machine. Events (A720-verified set):
  `cycles,instructions,branches,branch-misses,cache-references,cache-misses,
  L1-dcache-load-misses,L1-icache-load-misses,dTLB-load-misses,iTLB-load-misses`.
- Wall time model: system-wide `-C 6,7` mode omits the duration row; the
  runtime column is counter-enabled time summed over both pinned CPUs, so
  wall ≈ runtime/2. Raw CSVs:
  `results/raw-perf/perf-stat-ripgrep-<scenario>-<variant>.csv` (committed).
- Hot and annotated profiles: `perf record -e cycles -c 100000`, 3 reps per
  cell (`scripts/82-perf-record.sh` semantics: one container per scenario,
  diff computed inside). 18 committed artifacts in `results/raw-perf/`
  (hotspots/annotate/diff). Sample counts 80–152k per cell. Demangled names in
  the narrative below map from the mangled symbols in the artifacts.
- Two honest caveats. (1) perf-attached absolute levels sit +1.07/+2.19%
  (regex/literal) above the hyperfine medians (counter groups + `sh`
  wrapper). The shift is systematic:
  both scenarios move together, and all RELATIVE deltas agree with the
  committed matrix within 0.6 pt (table below). (2) The first
  `82-perf-record.sh` draft had two output bugs (see Attempt history); the
  committed record artifacts were produced by a corrected one-off runner,
  and the fixes were folded back into the script afterward.

## Metrics (medians over 10 runs; wall from runtime-col/2; bm = branch-miss % of instructions; ic/itlb/dcache = misses per 1K instr)

### rg-literal

| variant | wall s | Δ% | instr G | Δinstr | br G | Δbr | IPC | ΔIPC | bm % | ic/1K | itlb/1K | dcache/1K | cv % |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| baseline | 1.2034 | +0.0 | 4.556 | +0.0 | 0.4153 | +0.0 | 1.636 | +0.0 | 0.16 | 15.78 | 4.36 | 14.83 | 0.45 |
| pgo | 1.1471 | −4.68 | 4.343 | −4.67 | 0.3734 | −10.10 | 1.646 | +0.58 | 0.14 | 11.03 | 2.63 | 15.40 | 0.60 |
| bolt | 1.1743 | −2.42 | 4.544 | −0.26 | 0.3760 | −9.46 | 1.684 | +2.92 | 0.14 | 9.17 | 1.47 | 14.77 | 0.52 |

### rg-regex

| variant | wall s | Δ% | instr G | Δinstr | br G | Δbr | IPC | ΔIPC | bm % | ic/1K | itlb/1K | dcache/1K | cv % |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| baseline | 2.2302 | +0.0 | 9.570 | +0.0 | 0.8091 | +0.0 | 1.864 | +0.0 | 0.25 | 9.28 | 2.42 | 7.85 | 0.98 |
| pgo | 2.0960 | −6.02 | 8.864 | −7.37 | 0.5042 | −37.68 | 1.831 | −1.78 | 0.25 | 6.73 | 1.44 | 8.38 | 0.72 |
| bolt | 2.1595 | −3.17 | 9.519 | −0.53 | 0.5526 | −31.70 | 1.907 | +2.30 | 0.24 | 5.48 | 0.80 | 7.79 | 0.77 |

Note: `bm` here is normalized per instruction, not per branch (the tokei study
used per-branch). Per-branch rates are 1.6–1.8% (literal) and 2.9–4.4%
(regex); PGO and BOLT both shift the branch mix, so the per-instruction
normalization is the comparable one for the work-vs-efficiency question.
Branch retirement: BOLT keeps the instruction count flat (−0.26%/−0.53%) yet
retires 9.4% (literal) / 31.7% (regex) fewer branches than baseline — and
mispredicts more of the remaining ones (per-branch bm 2.95% → ≈4.1% in
regex). `build-variant.sh` passes only reorder/split flags
(`--reorder-blocks=ext-tsp --reorder-functions=hfsort+ --split-functions=3`),
so LLVM-BOLT's default passes (e.g. simplify-conditional-jumps, peepholes)
remain active — branch simplification is a plausible contributor to BOLT's
IPC gain (hypothesis, not separately measured here).

Cross-validation: perf-derived wall deltas vs the committed matrix
(results.csv, 2026-12-02 re-measure):

| cell | perf-derived Δ% | committed Δ% | gap pt |
|---|---|---|---|
| rg-literal pgo | −4.68 | −4.08 | 0.60 |
| rg-literal bolt | −2.42 | −2.45 | 0.03 |
| rg-regex pgo | −6.02 | −5.95 | 0.07 |
| rg-regex bolt | −3.17 | −2.75 | 0.42 |

Absolute baselines sit +2.19% (literal) and +1.07% (regex) above the committed
ones — the systematic perf-attachment overhead from Method.

## Decomposition (time = instructions ÷ IPC)

| comparison | time ratio | instr ratio | IPC ratio | verdict |
|---|---|---|---|---|
| rg-literal bolt vs pgo | 1.0237 | 1.0463 | 1.0232 | **work +4.6%**, efficiency +2.3% |
| rg-regex bolt vs pgo | 1.0303 | 1.0739 | 1.0415 | **work +7.4%**, efficiency +4.2% |

BOLT runs 4.6% (literal) / 7.4% (regex) more instructions than PGO, and its
efficiency edge (higher IPC) recovers only part of the difference. Time gaps:
2.4% (literal) and 3.0% (regex) — work beats layout.

Residual check: instr-ratio ÷ IPC-ratio gives 1.0226 (literal) / 1.0311
(regex) vs the direct time ratios 1.0237 / 1.0303 — wall is runtime-derived,
and effective cycle counts drift ≤0.7% between the compared cells.

## Findings — hotspots and assembly

Source: `results/raw-perf/hotspots-ripgrep-*.txt`, `annotate-ripgrep-*.txt`,
`hotspots-diff-ripgrep-*.txt`. objdump extracts behind the assembly claims
live in `logs/rg-pgo-bolt-disasm/` (gitignored); the committed artifacts carry
the sample evidence. The perf-diff files collapse unresolved kernel symbols
into a single `[unknown] [k] 0xffff…` row (66.37% literal / 39.89% regex) —
not a hotspot; the hotspots files are authoritative for symbol shares.

- **Profile shapes match closely across the two cells.** The literal scenario
  is topped by the `memchr::memmem` NEON searcher (9.27% pgo / 9.82% bolt).
  The regex scenario is dominated by `aho_corasick` SlimNeon<4> teddy `find`
  (28.66% / 28.88%) plus `regex_automata` DFA `find_fwd` (8.57% in both) plus
  `grep_searcher` `match_by_line` (7.27% / 3.46%). Attributed user-space
  shares are small and similar: literal ~16.5–18.1%, regex ~49.3–50.2%.
  Kernel rows are excluded (the container lacks kallsyms); they reach up to
  ~9% for a single row and ~37% summed in the literal files.
- **Zero byte-identical bodies across all 7 compared hot pairs.** The bolt
  cell's input is baseline codegen by build recipe, so the "pure layout on
  identical code" class is empty BY EVIDENCE in this scope. Only
  `lto-pgo-bolt` could isolate layout on PGO'd code; that is out of scope for
  this study. The closest pair is SlimNeon `find` (shape-Jaccard 0.749) —
  close, but not identical. BOLT's annotate is assembly-only (the BOLT output
  carries no debuginfo); that is expected, not a bug.
- **PGO's inlining is concretely visible.** The `grep_searcher` glue
  `ReadByLine::run` is 4.8 KB in pgo vs 0.6 KB in bolt; 182/241 of bolt
  `LineBuffer::fill`'s instruction shapes sit inside the pgo `run` body —
  profile-guided inlining absorbed the line-buffer logic. The sample
  attribution swap follows: literal `run` 5.43% → 0.18% and `fill`
  0.00% → 4.72%; regex `run` 2.97% → 0.09% and `fill` 0.00% → 2.55%.
  Two more traces: `aho_corasick` `find_in_slow` is a 16-byte stub
  tail-calling `find_at` in bolt (PGO inlined/routed it), and
  `ignore::dir::Ignore::matched_ignore` exists as a `.llvm` clone in bolt vs
  absorbed in pgo.
- **BOLT's layout work is real and visible at block level.** The regex hot
  cluster is packed into the first ~6 KB of `.text`: `find_fwd` sits 1.5 KB
  from SlimNeon `find` in bolt (annotate headers 0x8003c0 → 0x8009c0) vs
  ≈47.7 KB in pgo, and `run`↔`fill` are 1 KB apart vs
  ~1.4 MB. This matches the counters: bolt cuts ic/1K 15.78 → 9.17 (literal)
  and itlb/1K 4.36 → 1.47; regex itlb/1K 2.42 → 0.80. Inside functions:
  rustc's NEON memchr loop is rotated (conditional backedge, epilogue at
  front); BOLT keeps the loop tail-positioned and contiguous but unrotated
  (58.2% of samples take an unconditional backedge). BOLT also splits the
  bounds-fail/verify tails to `.cold.0` (SlimNeon body 0x5e4 → 0x498) and
  removes an extra exit hop in the teddy loop.

## Hypotheses

1. **H1 (work) confirmed.** PGO's edge is instruction reduction (−4.67%
   literal, −7.37% regex), delivered by profile-guided inlining. The
   mechanism is directly evidenced: the `run`↔`fill` absorption, the
   `find_in_slow` stub, and the clone absorption. Bolt/pgo instruction ratio:
   1.046 (literal) / 1.074 (regex).
2. **H2 (efficiency ceiling) confirmed.** BOLT's efficiency gains are real —
   IPC +2.92% / +2.30%, the biggest icache/iTLB cuts of any cell — but
   bounded, and the attribution is layout plus branch simplification, not
   layout alone: BOLT retires 9.4%/31.7% fewer branches at a flat instruction
   count, and its default simplification passes stay active (only reorder/
   split flags are passed explicitly). Ripgrep's hot core is compact NEON
   kernels: one teddy loop takes ~29% of all samples in the regex scenario,
   and the top-5 user symbols concentrate 16–19% (literal). Block reordering
   and clustering have little surface to recover there, and no layout pass
   removes the instructions PGO eliminates. Net: work beats post-link
   optimization, a 2.4/3.0% time gap (perf-derived).
3. **H3 (identical-instructions layout) not answerable in this scope.** Zero
   identical bodies exist (bolt input = baseline codegen). Recorded as an
   evidence-based empty class; the block-level layout evidence above is the
   closest available observation.

## Attempt history

- The first `82-perf-record.sh` draft had two output bugs, found live:
  scenario-collision in output filenames, and kernel-hex symbols passed to
  `perf annotate`. A corrected one-off runner (`logs/perf-record-rg-r3-outer.sh`)
  produced the 18 committed record artifacts. Both fixes were folded back into
  `scripts/82-perf-record.sh` afterward, validated by a byte-level
  differential on the awk filter.
- Refuted framing, recorded on purpose: "shared hot symbols are pure-layout
  territory" is FALSE for this pair. Every shared body differs, because the
  cells differ in codegen generation (baseline ancestry vs PGO ancestry).

## Reproduction

```
VARIANTS="baseline pgo bolt" RUNS=10 scripts/80-perf-stat.sh ripgrep
REPS=3 scripts/82-perf-record.sh ripgrep pgo bolt
```

- Delete the ripgrep artifacts in `results/raw-perf/` first: both scripts
  skip existing artifacts, so an uncleaned directory no-ops.
- Container `rust-research-env:aarch64-v1.2` with `--security-opt
  seccomp=unconfined`; workload pinned to CPUs 6,7 via `scripts/scenarios.sh`.
- `perf.data` is ephemeral (container `/tmp`); only the committed text
  artifacts remain.
- Artifact list (24 files, all in `results/raw-perf/`): 6 perf-stat CSVs
  (`perf-stat-ripgrep-<scenario>-<variant>.csv`), 4 hotspots, 2 hotspots-diff,
  12 annotate (top-3 symbols × 4 cells).
