# Uniform re-measurement of the arm64 matrix (opi6)

Date: 2026-12-02 23:49 UTC → 2026-12-03 00:48 UTC · Machine: opi6 (hybrid
aarch64) · Toolchain: cargo 1.100.1 / rustc 1.94.1-dev (stage1, from-source),
LLVM 21.1.8 binutils · One session, all 28 live cells, 30 runs/cell, pinned
to CPUs 6,7 (Cortex-A720 pair).

Purpose: the old raw JSONs spanned eras. 25 cells were measured in the Dec-1
matrix (2026-12-01 18–19 UTC), ruff/pgo was re-benched 2026-12-02 09:33 UTC
after the poisoned-artifact fix, and the two Phase 6-R cells (tokei and typst
`lto-pgo-bolt`) were re-benched 2026-12-02 19:27–19:29 UTC. Deltas computed
across those eras mix machine states. This session re-measured every live
cell in one hour, so all within-era deltas are internally consistent.

Governor note: two environment differences separate the eras. The new
session ran host-side (its raw JSONs record `/home/vleonen/...` command
paths; the old era's record `/work/...` from inside the container flow)
with the CPU governor set to `performance` for the duration of the run
(restored to `schedutil` afterwards). The old era ran under `schedutil`.
Both are real environment differences between the eras and are disclosed
here.

The binaries did not change between eras as far as the recorded evidence
goes: `size_mb` and `.text` KB are equal in the old and new CSVs for every
non-archived cell. Only the timing environment differs. Old raws are
preserved at `results/raw-pre-uniform-2026-12-02/`.

## Per-cell cross-era comparison

Old = previous per-era table (in-tree `results/results.csv`, identical to
`git show a3160fa:results/results.csv`). New = the uniform session. Δ% =
(new/old − 1) × 100 on medians. Flag = the median moved by more than 2× its
old CV.

| cell | old median ms | new median ms | Δ% | old cv % | new cv % | flag |
|---|---|---|---|---|---|---|
| ripgrep/rg-literal/baseline | 1206.4 | 1177.6 | -2.39 | 0.90 | 0.73 | yes |
| ripgrep/rg-literal/lto | 1190.3 | 1158.6 | -2.66 | 0.62 | 0.58 | yes |
| ripgrep/rg-literal/pgo | 1152.0 | 1129.6 | -1.94 | 0.68 | 0.62 | yes |
| ripgrep/rg-literal/lto-pgo | 1126.3 | 1101.9 | -2.17 | 0.42 | 0.63 | yes |
| ripgrep/rg-literal/bolt | 1169.6 | 1148.8 | -1.78 | 1.01 | 0.69 | no |
| ripgrep/rg-literal/lto-pgo-bolt | 1118.4 | 1099.4 | -1.70 | 0.56 | 0.76 | yes |
| ripgrep/rg-regex/baseline | 2241.3 | 2206.5 | -1.55 | 1.10 | 0.32 | no |
| ripgrep/rg-regex/lto | 2208.0 | 2167.2 | -1.85 | 0.98 | 0.45 | no |
| ripgrep/rg-regex/pgo | 2123.9 | 2075.3 | -2.29 | 0.88 | 0.41 | yes |
| ripgrep/rg-regex/lto-pgo | 2092.0 | 2072.0 | -0.96 | 0.69 | 0.61 | no |
| ripgrep/rg-regex/bolt | 2165.7 | 2145.9 | -0.91 | 0.85 | 0.54 | no |
| ripgrep/rg-regex/lto-pgo-bolt | 2085.2 | 2050.0 | -1.69 | 0.86 | 0.48 | no |
| ruff/ruff-check/baseline | 12043.6 | 12086.6 | +0.36 | 0.21 | 0.44 | no |
| ruff/ruff-check/lto | 11994.7 | 12003.9 | +0.08 | 0.52 | 1.81 | no |
| ruff/ruff-check/pgo | 9238.4 | 9265.9 | +0.30 | 0.19 | 0.20 | no |
| ruff/ruff-check/bolt | 11461.8 | 11524.1 | +0.54 | 0.35 | 2.05 | no |
| ruff/ruff-check/lto-pgo-bolt | 10760.6 | 10760.6 | 0.00 | 2.95 | 2.95 | unchanged (archived) |
| tokei/tokei-kernel/baseline | 4742.9 | 4734.2 | -0.18 | 0.40 | 0.56 | no |
| tokei/tokei-kernel/lto | 4732.0 | 4743.6 | +0.25 | 0.51 | 0.49 | no |
| tokei/tokei-kernel/pgo | 3405.0 | 3391.8 | -0.39 | 0.72 | 0.21 | no |
| tokei/tokei-kernel/lto-pgo | 3778.0 | 3753.7 | -0.64 | 0.46 | 0.90 | no |
| tokei/tokei-kernel/bolt | 4231.8 | 4217.7 | -0.33 | 0.61 | 0.18 | no |
| tokei/tokei-kernel/lto-pgo-bolt | 3784.2 | 3750.9 | -0.88 | 0.56 | 0.14 | no |
| typst/typst-compile/baseline | 3950.1 | 4161.7 | +5.36 | 0.22 | 0.14 | yes |
| typst/typst-compile/lto | 3905.9 | 4069.2 | +4.18 | 0.26 | 0.37 | yes |
| typst/typst-compile/pgo | 3247.9 | 3406.4 | +4.88 | 0.18 | 0.17 | yes |
| typst/typst-compile/lto-pgo | 3218.0 | 3373.5 | +4.83 | 0.14 | 0.36 | yes |
| typst/typst-compile/bolt | 3676.8 | 3853.4 | +4.80 | 0.26 | 0.36 | yes |
| typst/typst-compile/lto-pgo-bolt | 3250.6 | 3356.4 | +3.25 | 0.41 | 0.20 | yes |

The ruff `lto-pgo-bolt` old and new values are the same `ARCHIVED_ROWS`
record in `scripts/60-report.py` (values verbatim from commit a8e27ad). The
cell was not re-measured; its binary was purged during the Phase 6-R rebuild.
The ruff `lto-pgo` row is absent from both eras (blocked-final). The −11.0%
delta `summary.md` shows for the archived row is cross-era by construction
(archived Dec-1 median ÷ uniform baseline); the README ‡ cell publishes
−10.7% (both sides Dec-1).

## Interpretation

Twelve cells exceed the 2×-CV move rule: five in `rg-literal`, one in
`rg-regex`, and all six typst cells. The flags are app-wide shifts, not
per-variant ones — in `rg-regex` only some variants flag because the others
sit just under the 2×-CV threshold (`lto-pgo-bolt` 0.985×, `lto` 0.947× of
it). All six typst cells moved together by +3.3 to +5.4%; all six
`rg-literal` cells moved together by -1.7 to -2.7%. A codegen regression
cannot look like this — the artifacts are the same binaries by the recorded
evidence (identical `size_mb` and `.text` in both CSVs). The shifts record
machine/era state: the governor difference (`performance` vs `schedutil`),
the host-vs-container difference, and thermal/firmware state. One caveat
applies to typst specifically: it is the only binary in the matrix with a
dynamic OpenSSL dependency, and the container image carries its own
libssl — a host-vs-image libssl difference is an unexamined alternative to
the thermal/order attribution for typst's +3 to +5% shift.

The drift also follows measurement order within the session. `rg-literal`
was measured first (23:49) and shows the largest ripgrep shift. `rg-regex`
followed four minutes later and shows less. ruff and tokei sat mid-session
and are unchanged. typst was measured last (00:36–00:48) and shows +3 to
+5%. The machine state drifted slowly across the one-hour session, and the
old-era numbers sat elsewhere on that continuum. No single cell stands out
from its app; the typst baseline +5.36% and the ripgrep -1.6 to -2.4% moves
are the endpoints of this drift, not per-variant regressions.

Within-era (same-session) deltas are the comparable ones. Cross-era absolute
shifts are recorded here as machine/era drift, not as corrections. README
keeps the original-era table per the measurement-discipline rule; readers
wanting era-consistent numbers should use the uniform session recorded here.

Per-variant deltas vs baseline shift far less than the absolutes, because
baseline and variant share the drift. Examples: tokei `lto-pgo-bolt` vs
baseline was -20.21% in the old era and -20.77% in the new one (0.56 pp);
typst `lto-pgo` vs baseline was -18.53% and is now -18.94% (0.41 pp). The
largest delta move is typst `lto-pgo-bolt` vs baseline: -17.71% old, -19.35%
new (1.64 pp). In `rg-literal` every cell moved ~-2% and no delta moved by
more than 0.66 pp.

CV changes: some tokei cells tightened under the `performance` governor
(bolt 0.61 → 0.18, `lto-pgo-bolt` 0.56 → 0.14, pgo 0.72 → 0.21) while
others widened (baseline 0.40 → 0.56, `lto-pgo` 0.46 → 0.90). The ruff
cells widened (bolt 0.35 → 2.05, lto 0.52 → 1.81); its medians moved less
than 0.6%, so this is same-session variance, not a code change. Every new CV
is ≤ 2.95%, well under the 5% re-measure rule (measurement discipline in
`AGENTS.md`).

## ruff/lto-pgo outcome

The cell stays blocked-final on rustc 1.94.1-dev aarch64. The A3 probe
(final-crate-only `profile-use` application) came back INERT at -2.8%,
refuting the last cheap fix; binding requires the primer generate→use
sequence (`results/pgo-probe/`, analysis in
`results/pgo-relocs-research.md`; B1/B8 evidence is committed there, and
the pre-A3 A0-lto evidence survives in git history, e.g.
`git show a3160fa:results/pgo-probe/A0-lto.csv`). Attempt #5 then tried the one remaining
shape — the conventional single-shot use pass on a fresh isolated target —
and hit the identical stall: rustc froze in late per-crate codegen on the
same three-crate signature as every prior attempt, exit 124 at the 3 h
guard. Attempt #6 then re-ran that same single-shot shape under extended
resources (6 h timeout, `CARGO_BUILD_JOBS=16`). The coordinator dropped
it while in flight at 1 h 53 min, before any gate was reached and
before the stall-determination process ran, so it is counted as a
coordinator-directed drop, not a stall. The launch ledger is closed at
six launches (four stalls, one external interruption, one
coordinator-directed drop). Full record: `results/arm64-incidents.md`.

## Recorded decision

The ruff `lto-pgo-bolt` row is the a8e27ad restoration via `ARCHIVED_ROWS`
in `scripts/60-report.py`. The disclosure in `summary.md` is preserved. No
raw JSON was fabricated for that cell.
