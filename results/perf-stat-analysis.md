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
| lto-pgo-bolt ‡ (pre-fix binary) | 4.821 | +1.2 | 68.06 | +2.2 | 3.10 | +1.0 | 1.28 | 0.78 | 0.12 | 0.43 | 0.5 |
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
   by the profile. **(Phase-6 correction: the "bitcode cargo declines to
   embed" attribution was refuted — all deps carried bitcode; the corrected
   statement is that `-Cprofile-use` had no runtime effect in this build
   shape at all. See below.)** The ‡ caveat in the README ("PGO applied,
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
the full stack. Its binary executes lto-class instructions (68.06 G ≈ plain
lto's 68.00 G) instead of pgo-class (~49–58 G) — the +16.6% work vs real
lto-pgo — and BOLT's genuine layout gains (icache/iTLB improvements) cannot
offset work that was never eliminated. The honest label for these cells,
superseding the earlier "within-crate-LTO" reading: **fat-LTO builds whose
`-Cprofile-use` had no runtime effect, + BOLT** (see the Phase-6 section
below for the refutation of the bitcode-based mechanism).

## typst-compile counter study (cross-app confirmation)

Same method (10 runs, `perf stat -x, -C 6,7`, quiet machine, vendor perf in
`aarch64-v1.2`), typst scenario (`taskset -c 6,7 typst compile main.typ
bench.pdf`). Raw CSVs: `results/raw-perf/perf-stat-typst-*.csv`. cmiss/cv
not recorded for this pass.

| variant | wall s | Δ% | instr G | Δinstr | IPC | ΔIPC | bm % | ic/1K | itlb/1K |
|---|---|---|---|---|---|---|---|---|---|
| baseline | 3.851 | +0.0 | 20.20 | +0.0 | 2.18 | +0.0 | 2.57 | 7.07 | 1.44 |
| bolt | 3.573 | −7.2 | 20.12 | −0.4 | 2.33 | +6.9 | 2.51 | 3.89 | 0.51 |
| lto-pgo-bolt ‡ | 3.554 | −7.7 | 20.03 | −0.8 | 2.34 | +7.3 | 2.60 | 3.93 | 0.54 |
| lto-pgo | 3.108 | −19.3 | 17.31 | −14.3 | 2.29 | +5.0 | 2.67 | 4.66 | 0.47 |
| lto | 3.801 | −1.3 | 20.13 | +0.3 | 2.20 | +0.9 | 2.54 | 7.06 | 1.23 |
| pgo | 3.135 | −18.6 | 17.43 | −13.7 | 2.30 | +5.5 | 2.67 | 4.59 | 0.46 |

Decomposition: `lto-pgo-bolt` vs `lto-pgo` — work **+15.7%**, efficiency
+1.9%; vs `pgo` — work +14.9%, efficiency +1.8%; vs `bolt` — work −0.4%,
efficiency +0.4%. Wall cross-checks against `results.csv` agree within
0.8 pt on every variant.

**Cross-app confirmation (H1):** typst reproduces the tokei signature with
one difference. The ‡ input executes baseline-class instructions
(20.03–20.12 G vs 20.20 G baseline; pgo-class would be ~17.4 G) — on typst
fat-LTO itself barely moves instruction count (lto = +0.3%), so the operative
deficit is **PGO's instruction reduction being absent** (−13.7…−14.3% in the
real pgo cells), while on tokei both LTO-dead-code and PGO effects are
missing. BOLT's layout gains are again real and large (icache/1K −45%,
iTLB/1K −63% vs baseline) but cannot compensate. IPC is typst's difference:
the ‡ input is IPC-neutral vs lto-pgo (+1.9% decomposition; tokei paid
−8.3%), so typst's ‡ deficit is pure work, tokei's was work plus efficiency.

## Phase-6 fix attempts — all refuted (runtime-verified)

The ‡ inputs were re-probed on tokei (fresh targets, byte-reproducible
1,993,124 B) with runtime instruction counts as the verdict metric:

- `-Cembed-bitcode=yes` via RUSTFLAGS — **refuted**. Reparse of the verbose
  log (the first classification was a parse bug): cargo emits
  `-Cembed-bitcode=no` on every dependency unit and the user flag lands last
  (last-wins), so all 66 target lib deps DID carry embedded bitcode. Bitcode
  absence is not the mechanism. Runtime: 68.00 G instructions (lto-class).
- manifest `[profile.release] lto = "fat"` via `--config` (env RUSTFLAGS
  unchanged) — refuted (1,993,124 B; 68.00 G).
- target-scoped rustflags via `--config target.<triple>.rustflags`
  (relocs+use±embed, env RUSTFLAGS unset) — refuted (1,993,124 B).
- `-Clto=fat` moved INTO RUSTFLAGS — hard error: cargo still emits
  `-Cembed-bitcode=no` first and rustc rejects the combination
  (`embed-bitcode=no and -C lto are incompatible`) on host units.
- `cargo rustc` final-crate-only flags — refuted on arrival: deps must
  carry bitcode for cross-crate LTO; final-crate-only flags cannot supply it.
- **Runtime verification**: a fresh-target fat+use build with every flag
  channel tried executes **68.00 G instructions — lto-class, not pgo-class**
  (49–58 G). `-Cprofile-use` loads silently (no warnings) but has **no
  runtime effect** in one-shot fat-LTO builds; it only binds via the
  generate→use fingerprint-reuse path, which cannot carry `--emit-relocs`
  (BOLT requirement). Valid inputs are therefore unobtainable via
  `cargo build` on this toolchain; the ‡ labeling stands, with the mechanism
  corrected from "bitcode absent" to "profile-use inert".

## Reproduction

```
RUNS=10 scripts/80-perf-stat-tokei.sh          # containerized, v1.2 image
perf stat -x, -C 6,7 -e <events> \
  sh -c 'taskset -c 6,7 tokei linux-6.12 > /dev/null 2>&1'
```
Redirect note: `perf stat` prints its report to stderr — redirect the
workload's streams inside `sh -c`, or the `2>&1` intended for the workload
silences perf's own report.
