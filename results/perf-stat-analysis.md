# perf-stat counter study: tokei-kernel optimization-stack anomaly (opi6)

Date: 2026-12-02 · Machine: opi6 (hybrid aarch64, Cortex-A720 pair, CPUs 6,7)
Tooling: `/usr/sbin/perf` (vendor build, `perf version 6.6.89.g4f8ec1ee12ef`,
kernel-matched) inside `rust-research-env:aarch64-v1.2` with
`--security-opt seccomp=unconfined` (Docker's default seccomp blocks
`perf_event_open`; host `perf_event_paranoid=-1`).

## Question

The arm64 matrix shows `tokei-kernel` `lto-pgo-bolt` at **+1.0%** while
`lto-pgo` achieves **−20.3%** — the full stack loses to its own prefix.
Why?

## Method

- 6 variants × 10 runs, `perf stat -x, -C 6,7` wrapping the exact matrix
  invocation (`taskset -c 6,7 tokei linux-6.12`), quiet machine.
- Raw CSVs: `results/raw-perf/perf-stat-tokei-<variant>.csv` (111 lines each,
  committed).
- Wall time model: system-wide `-C` mode omits the duration row; the runtime
  column is the counter-enabled time **summed over both pinned CPUs**, so
  wall ≈ runtime/2. Cross-validated: perf-derived wall deltas reproduce the
  committed benchmark within 0.7 pt on every variant (below).
- Script: `scripts/80-perf-stat-tokei.sh` (RUNS env override; skip-existing).

## Metrics (medians; wall from runtime-col/2; bm = branch-miss %; ic/itlb = misses per 1K instr)

| variant | wall s | Δ% | instr G | Δinstr | IPC | ΔIPC | bm % | ic/1K | itlb/1K | cmiss % | cv % |
|---|---|---|---|---|---|---|---|---|---|---|---|
| baseline | 4.764 | +0.0 | 66.60 | +0.0 | 3.07 | +0.0 | 1.26 | 1.06 | 0.35 | 0.47 | 0.3 |
| bolt | 4.283 | −10.1 | 65.81 | −1.2 | 3.39 | +10.2 | 1.73 | 0.78 | 0.16 | 0.47 | 0.6 |
| lto-pgo-bolt ‡ | 4.821 | +1.2 | 68.06 | +2.2 | 3.10 | +1.0 | 1.28 | 0.78 | 0.12 | 0.43 | 0.5 |
| lto-pgo | 3.795 | −20.3 | 58.37 | −12.4 | 3.38 | +10.1 | 2.06 | 0.96 | 0.29 | 0.54 | 0.4 |
| lto | 4.771 | +0.1 | 68.00 | +2.1 | 3.13 | +2.0 | 1.26 | 0.96 | 0.25 | 0.41 | 0.5 |
| pgo | 3.435 | −27.9 | 49.41 | −25.8 | 3.18 | +3.4 | 3.19 | 1.18 | 0.29 | 0.74 | 0.3 |

Cross-validation vs committed matrix (results.csv): bolt −10.1 vs −10.8,
lto-pgo −20.3 vs −20.3, lto-pgo-bolt +1.2 vs +1.0, pgo −27.9 vs −28.2,
lto +0.1 vs −0.2, baseline 4.764 vs 4.743 s. Agreement ≤ 0.7 pt everywhere.

## Decomposition (time = instructions ÷ IPC)

| comparison | time ratio | instr ratio | IPC ratio | verdict |
|---|---|---|---|---|
| lto-pgo-bolt vs lto-pgo | 1.270 | 1.166 | 0.917 | **work +16.6%, efficiency −8.3%** |
| lto-pgo-bolt vs pgo | 1.403 | 1.377 | 0.976 | work +37.7%, efficiency −2.4% |
| bolt vs baseline | 0.899 | 0.988 | 1.102 | work −1.2%, **efficiency +10.2%** |
| lto-pgo vs baseline | 0.797 | 0.876 | 1.101 | work −12.4%, efficiency +10.1% |
| lto-pgo-bolt vs bolt | 1.126 | 1.034 | 0.916 | work +3.4%, efficiency −8.4% |

## Findings

1. **H1 confirmed — the regression is mostly missing work reduction.** The ‡
   input executes **+16.6% more instructions** than true `lto-pgo`. Its
   instruction count (68.06 G) matches plain-LTO exactly (68.00 G) and sits
   far above pgo-class counts (49–58 G): the degraded codegen lacks BOTH
   cross-crate-LTO inlining AND PGO's instruction-level reduction (the two
   are linked — PGO's biggest wins here come from LTO-stage inlining guided
   by the profile, which requires the bitcode cargo declines to embed under
   `RUSTFLAGS=-Cprofile-use`). The ‡ caveat in the README ("PGO applied,
   cross-crate fat-LTO absent") should be read accordingly: the flag was in
   the build line, but the counters show no PGO-class instruction reduction
   in the input binary.
2. **BOLT's layout work is real and visible even in the degraded binary**:
   icache-miss/1K drops 0.96 → 0.78 (−19%) and iTLB-miss/1K 0.29 → 0.12
   (−59%) versus `lto-pgo`. Layout is not the problem.
3. **H3 partially confirmed — BOLT on PGO'd code loses efficiency anyway**:
   despite better cache counters, `lto-pgo-bolt` IPC (3.10) is 8.3% below
   `lto-pgo` (3.38) — consistent with call-boundary-heavy code (no
   cross-crate inlining) whose block-level reordering cannot recover the
   per-call overhead, plus `--split-functions=3` adding entry/exit chatter.
   BOLT on baseline codegen shows the opposite (+10.2% IPC) — the layout win
   is real when the underlying codegen has fat inlining to reorder.
4. **PGO alone trades branch-miss rate for work**: pgo runs at bm 3.19% (worst
   of all variants) yet wins through −25.8% instructions. The stack's
   branch-miss cost is a side effect of aggressive trained codegen, not a
   defect.

## Conclusion

The `tokei-kernel` full-stack anomaly is fully explained: the ‡ cell is not
the full stack. It lacks cross-crate LTO (+16.6% instructions vs real
lto-pgo) and BOLT's genuine layout gains (icache/iTLB improvements) cannot
offset work that was never eliminated. The honest label for these cells is
**within-crate-LTO + PGO-flag + BOLT** — pending the `embed-bitcode` fix
that would make them true lto-pgo-bolt builds.

## Reproduction

```
RUNS=10 scripts/80-perf-stat-tokei.sh          # containerized, v1.2 image
perf stat -x, -C 6,7 -e <events> \
  sh -c 'taskset -c 6,7 tokei linux-6.12 > /dev/null 2>&1'
```
Redirect note: `perf stat` prints its report to stderr — redirect the
workload's streams inside `sh -c`, or the `2>&1` intended for the workload
silences perf's own report.
