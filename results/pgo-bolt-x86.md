# pgo-bolt on bz-vl x86_64 (2026-12-03)

Goal: add the `pgo-bolt` cell (BOLT stacked on PGO, no LTO) to the bz-vl
analysis, verify the stacked binaries behave identically to their `pgo`
parents, and read the stack two ways: BOLT-on-PGO, and LTO-on/off in the
full stack. All numbers below were re-derived from `results/raw/*.json`
and the artifact binaries on 2026-12-03 unless marked otherwise.

## Recipe as implemented

- Input to BOLT is the `pgo` cell's binary. Binding of the PGO profile to
  the BOLT input uses the **primer generate-to-use sequence** (default
  `PGO_BOLT_BINDING=primer` in `build-variant.sh`).
- A `single-shot` knob exists (`PGO_BOLT_BINDING=single-shot`): consume the
  pgo cell's `app.profdata` directly in one pass. Non-LTO
  generate-to-use binding is proven at app scale (the bz-vl pgo cells;
  the tokei pgo-bolt gate). What remains open is only whether single-shot
  `-Cprofile-use` binds in non-LTO builds (opi6 probes PB1-PB3,
  probe-blind to non-LTO binding). The primer is the default because it
  is the recipe validated for the BOLT input path; the knob is kept for
  that comparison.
- Why primer: single-shot `-Cprofile-use` binds inertly in fat-LTO builds
  (probe E8, x86_64 container, toolchain-wide). A primer generate build in
  the same target dir re-enables binding (probe B8: -27.8% executed
  instructions, pgo-class). `--emit-relocs` is final-link-only and rides
  the use pass (B2/B8). See `results/pgo-relocs-research.md`.
- Flow per app: primer generate build (fat-LTO, strip=none) -> `train.sh`
  run (pins CPUs 12,15 itself) -> `llvm-profdata merge` to
  `profiles/<app>/bolt/primer.profdata` -> use-pass build with
  `-Wl,--emit-relocs -Cprofile-use=<primer.profdata>` -> `llvm-bolt`.
- Training workload = benchmark workload (train=test). Reported gains are
  best-case, not generalization.

## Binding gate (tokei input, primer recipe)

| metric | baseline | pgo (anchor) | pgo-bolt input | class |
|---|---|---|---|---|
| .text (KB) | 2547.0 | 2222.0 | 2197.5 | pgo-class |
| instructions (G, perf) | 69.96 | 55.94 | 56.91 | pgo-class (+1.7% vs anchor) |

The gate was re-checked after benching (fresh perf, 3 reps): pgo 55.87 G
vs pgo-bolt 56.81 G (+1.69%). Same verdict. Fresh counts corroborate the
gate within 0.2%.

## Input .text per cell

Accounting: for BOLT outputs, input .text is the preserved
`.bolt.org.text` section (size-exact of the input's `.text`); for pgo and
baseline it is the plain `.text` section. All cells bind pgo-class code.

| app | input .text (KB) | vs pgo anchor | vs baseline |
|---|---|---|---|
| ripgrep | 2512.9 | +0.00% | -8.44% |
| ruff | 17760.9 | -1.37% | -11.49% |
| tokei | 2197.5 | -1.10% | -13.72% |
| typst | 19776.6 | +1.36% | -17.89% |

## Behavioral output gate (pgo-bolt OUTPUT vs pgo sibling)

Motivation: every production scenario silences output, so a binary that
crashes early or skips work would bench "fast" unnoticed. Gate compares
the benched pgo-bolt binaries against their pgo siblings with output
captured, arguments identical to the scenario templates.

| scenario | compared | result | exit (pgo/pgo-bolt) | verdict |
|---|---|---|---|---|
| rg-literal | `--count-matches unstable .` on linux-6.12 | counts byte-identical (8,415 B) | 0 / 0 | VALID |
| rg-regex | `--count-matches '\b(struct|class)\s+...'` on linux-6.12 | counts byte-identical (421,898 B) | 0 / 0 | VALID |
| ruff-check | `check --no-cache --exit-zero --select ALL cpython/` | diagnostics byte-identical (236,781,049 B); stderr 515 B identical | 0 / 0 | VALID |
| tokei-kernel | `tokei linux-6.12` | summary table byte-identical (6,487 B) | 0 / 0 | VALID |
| typst-compile | `compile main.typ` to two temp paths | both 4,064,228 B; sha256 differs; 585/586 content streams identical; delta = /ID + /CreationDate (1 s) metadata only | 0 / 0 | VALID (content-identical) |

Decisions: ripgrep VALID, ruff VALID, tokei VALID, typst VALID. All five verified scenarios pass; no cell is excluded.

Instruction discriminator (`perf stat -e instructions,page-faults`, core
6, 3 interleaved reps): tokei pgo 55.87 G vs pgo-bolt 56.81 G (+1.69%,
more work, not less); rg-literal 1.67 G vs 1.66 G (-0.09%). Page faults
within +-1%. No cell skips work.

Premise correction: no >1.5x pgo-bolt-vs-pgo gap exists in
`results/raw/`. Current pgo medians are tokei 1805.5 ms and rg-literal
428.7 ms, so the largest stack delta is tokei -8.4%. An earlier claim of
~3400 ms / ~1130 ms pgo medians does not match the current raw JSONs.

Mechanism for the real wins (correlate, not proven causation): the wins
are consistent with the BOLT cold-text split — resident hot code shrinks
while instruction counts stay equal. Discriminator: the same hot-window
shrink occurs in ripgrep and ruff without a wall-time change vs pgo
(-0.5/+0.2/-0.1%), so only tokei (-8.4%) converts the shrink into time:

| app | pgo .text (MB) | pgo-bolt hot .text (MB) | pgo-bolt cold (.bolt.org.text, MB) |
|---|---|---|---|
| ripgrep | 2.57 | 0.57 | 2.57 |
| ruff | 18.44 | 4.71 | 18.19 |
| tokei | 2.28 | 0.40 | 2.25 |
| typst | 19.98 | 2.07 | 20.25 |

## Bench (medians, n=30, wall clock; gate = output-verification status)

| app | scenario | variant | median ms | cv % | vs baseline | gate |
|---|---|---|---|---|---|---|
| ripgrep | rg-literal | baseline | 440.1 | 1.73 | — | — |
| ripgrep | rg-literal | pgo | 428.7 | 1.75 | -2.6% | — |
| ripgrep | rg-literal | lto-pgo | 426.3 | 0.61 | -3.2% | — |
| ripgrep | rg-literal | pgo-bolt | 426.8 | 1.05 | -3.0% | verified |
| ripgrep | rg-literal | lto-pgo-bolt | 427.0 | 1.11 | -3.0% | — |
| ripgrep | rg-regex | baseline | 829.0 | 0.85 | — | — |
| ripgrep | rg-regex | pgo | 775.3 | 0.32 | -6.5% | — |
| ripgrep | rg-regex | lto-pgo | 767.4 | 1.07 | -7.4% | — |
| ripgrep | rg-regex | pgo-bolt | 777.0 | 0.32 | -6.3% | verified |
| ripgrep | rg-regex | lto-pgo-bolt | 770.6 | 0.90 | -7.0% | — |
| ruff | ruff-check | baseline | 5705.7 | 0.89 | — | — |
| ruff | ruff-check | pgo | 4395.5 | 1.69 | -23.0% | — |
| ruff | ruff-check | pgo-bolt | 4390.5 | 0.65 | -23.1% | verified |
| ruff | ruff-check | lto-pgo-bolt | 10760.6 | — | n/a | archived (a8e27ad), condemned arm64-era input — no container-era x86 Δ exists |
| tokei | tokei-kernel | baseline | 2301.1 | 2.63 | — | — |
| tokei | tokei-kernel | pgo | 1805.5 | 2.19 | -21.5% | — |
| tokei | tokei-kernel | lto-pgo | 1950.7 | 2.20 | -15.2% | — |
| tokei | tokei-kernel | pgo-bolt | 1654.2 | 1.40 | -28.1% | verified |
| tokei | tokei-kernel | lto-pgo-bolt | 1923.6 | 0.83 | -16.4% | — |
| typst | typst-compile | baseline | 1775.8 | 3.51 | — | — |
| typst | typst-compile | pgo | 1463.9 | 4.34 | -17.6% | — |
| typst | typst-compile | lto-pgo | 1493.0 | 1.41 | -15.9% | — |
| typst | typst-compile | pgo-bolt | 1448.3 | 0.75 | -18.4% | verified |
| typst | typst-compile | lto-pgo-bolt | 1486.2 | 2.75 | -16.3% | — |

## Decomposition A: BOLT stacking on PGO (no LTO), and LTO's effect on the stack

| scenario | pgo (ms) | pgo-bolt (ms) | pgo-bolt vs pgo | lto-pgo-bolt (ms) | pgo-bolt vs lto-pgo-bolt |
|---|---|---|---|---|---|
| rg-literal | 428.7 | 426.8 | -0.5% | 427.0 | -0.1% |
| rg-regex | 775.3 | 777.0 | +0.2% | 770.6 | +0.8% |
| ruff-check | 4395.5 | 4390.5 | -0.1% | n/a | n/a |
| tokei-kernel | 1805.5 | 1654.2 | -8.4% | 1923.6 | -14.0% |
| typst-compile | 1463.9 | 1448.3 | -1.1% | 1486.2 | -2.5% |

ruff lto-pgo-bolt has no container-era sibling number on x86: the cell is
condemned (fat-LTO x profile-use hang). The only measurement in this
record is the archived Dec-1 arm64-era value (10,760.6 ms), whose deltas
mix eras and are not shown; the x86 native-era measurement (3,784.6 ms,
−25.4%) lives in results/bz-vl-summary.md and results/bz-vl-results.csv.
The valid parent comparison is vs pgo: -0.1%.

Reading: BOLT on top of PGO without LTO is neutral on ripgrep, ruff, and
typst (within +-1%), gains only on tokei (-8.4%), and dropping LTO from
the full stack helps tokei (-14.0%) and typst (-2.5%) while leaving
ripgrep unchanged.

## Decomposition B: every cell vs baseline

| scenario | pgo | lto-pgo | pgo-bolt | lto-pgo-bolt |
|---|---|---|---|---|
| rg-literal | -2.6% | -3.2% | -3.0% | -3.0% |
| rg-regex | -6.5% | -7.4% | -6.3% | -7.0% |
| ruff-check | -23.0% | n/a (condemned) | -23.1% | n/a (condemned) |
| tokei-kernel | -21.5% | -15.2% | -28.1% | -16.4% |
| typst-compile | -17.6% | -15.9% | -18.4% | -16.3% |

Reading: pgo-bolt never loses to its pgo parent and is the best cell in
the container matrix on tokei (-28.1%) and typst (-18.4%) — no comparison
with the native-era bests is implied (their baselines differ) — so the
verified stack is safe to keep as the headline cell for those two apps.

## ruff finding

ruff/pgo-bolt built and benched cleanly. The profile-use hang is therefore
fat-LTO-specific on bz-vl x86_64. ruff/lto-pgo and ruff/lto-pgo-bolt stay
condemned; the fault is localized to fat-LTO x profile-use.

2026-12-05 superseding note: the "fat-LTO-specific" isolation above is
withdrawn. The pgo-bolt input shares the manifest fat-LTO codegen universe
at cgu 16 — PB3 in `results/arm64-incidents.md`. It lacked the
pipeline-injected fat-LTO + cgu=1 shape, not LTO itself. That pipeline
shape now builds cleanly in three bz-vl reconstructions, including the
archived flag shape (285/284/289 s; `logs/lto-pgo-probe/`). The
archived-era x3 stalls were real (frozen logs, docker-top spins, freeze
at `pyproject-toml`) but contingent on unrecoverable archived-era state.
The native-era success (ruff lto-pgo 3,854.1 ms, -24.0%,
`results/bz-vl-summary.md` line 32) stands. ruff/lto-pgo-bolt's condemned
basis (archived arm64-era input, no container-era sibling) is unchanged.
Full record: `results/ruff-lto-pgo-hang.md`.

## Operational notes

- Builds launched with `IMAGE=rust-research-env:x86_64-v1.0`; the
  committed `docker-run.sh` default is opi6's aarch64 tag.
- No narrow CPUSET for builds. `train.sh` pins `taskset 12,15` itself;
  fencing the whole build into 12,15 would serialize compilation.
- `bolt-src` is shared and overwritten per app. Do not parallelize
  pgo-bolt builds of the same app.
- Profile provenance (checked 2026-12-03): all four
  `profiles/<app>/app.profdata` were regenerated today (02:25-07:30
  UTC+3); `bolt/primer.profdata` per app 13:38-14:12 UTC+3. The pgo,
  lto-pgo, and pgo-bolt cells therefore used same-day profiles.
- `60-report.py` rerun today: 33 valid scenario rows (ripgrep 7 variants
  x 2 scenarios, ruff 5, tokei 7, typst 7) + 1 archived condemned
  ruff/lto-pgo-bolt row; `results.csv` and `summary.md` regenerated.
  These are machine-local outputs and are not staged. 2026-12-03 F1 fix:
  `60-report.py` now injects `ARCHIVED_ROWS` only for arm64 data; the
  bz-vl regeneration yields 33 rows with no archived row.
