# Effective LTO mode of the app-matrix binaries: manifest inventory + cargo probe

Date: 2026-12-05. Question: do the app-matrix cells whose variant names do
not say "lto" (`baseline`, `pgo`, `pgo-bolt`, `bolt`) still run LTO — e.g.
from manifest `[profile.release]` defaults — and do the builder's
`CARGO_PROFILE_RELEASE_*` env overrides suppress those manifest keys?

Short answer: **yes for three of four apps.** ruff's manifest pins fat LTO,
tokei's and typst's pin thin LTO; only ripgrep's release profile has no
`lto` key. The builder passes no LTO env outside the full-LTO family, so
the manifest governs there. The baseline recipe's STRIP env does NOT
suppress the manifest `lto` key. This is also the manifest-level cause of
the D10 classification: "failure isolated to (manifest-LTO apps ×
STRIP=none)" with ripgrep the binding exception
(`build-standardization-2026-12.md`, D10).

## Manifest inventory (`[profile.release]`)

| app | lto | codegen-units |
|---|---|---|
| ripgrep | (none; fat lives in the unused custom `release-lto` profile) | (default 16) |
| ruff | `"fat"` | 16 (3 crates pinned to 1: `ruff_python_parser`, `ruff_python_ast`, `salsa`) |
| tokei | `"thin"` | (default 16) |
| typst | `"thin"` | 1 |

App sources are upstream clones; none of these profile lines are repo
edits (the only deliberate manifest edit on record is typst's
`strip = true` removal — README Caveats).

## Effective mode per variant (recipe × manifest)

| variant | ripgrep | ruff | tokei | typst |
|---|---|---|---|---|
| baseline | — | fat (cgu 16) | thin (cgu 16) | thin (cgu 1) |
| lto | fat (env) | fat (env, cgu 1) | fat (env) | fat (env) |
| pgo | — | fat | thin | thin |
| lto-pgo | fat (env) | fat (env, cgu 1) | fat (env) | fat (env) |
| bolt | — | fat (inherits baseline) | thin | thin |
| pgo-bolt | — | fat (inherits pgo) | thin | thin |
| lto-pgo-bolt | fat (env, inherits lto-pgo) | fat (env, cgu 1) | fat (env) | fat (env) |

`—` = no LTO. BOLT cells are layout passes over the named parent artifact
(lineage by construction), so they inherit the parent's codegen.

## Cargo probe (bz-vl, cargo 1.100.1, 2026-12-05)

Scratch crate `/tmp/lto-probe` (single binary crate, no dependencies),
manifest `[profile.release] lto = "thin"`; each build run as
`cargo build --release -v`, grepping the rustc invocations for `-C lto=`:

| probe | env | `-C lto=` seen |
|---|---|---|
| A | (none — manifest only) | `thin` |
| B | `CARGO_PROFILE_RELEASE_STRIP=none` (baseline recipe) | `thin` — **manifest preserved** |
| C | `CARGO_PROFILE_RELEASE_LTO=off` | `off` — env overrides per-key |
| D | `CARGO_PROFILE_RELEASE_LTO=fat` | `fat` |
| E | `LTO=fat CODEGEN_UNITS=1 STRIP=none` (exact full-LTO recipe) | `fat` |

Conclusion: `CARGO_PROFILE_RELEASE_*` env keys override the manifest
per-key; unspecified keys keep their manifest values. The STRIP env does
not switch the profile to env-only semantics.

Caveat: the probe ran with bz-vl's cargo 1.100.1. The app builds run the
same cargo (bz-vl PATH) against the from-source stage1 rustc; the
container-era aarch64 builds use the same cargo era (1.100.1). Behavior
is expected to be identical across these, and it matches the D10
production observations (ripgrep binds with the override; the three
manifest-LTO apps did not).

## Consequences for reading the README tables

- The `baseline` column is LTO-free only for ripgrep; deltas remain
  internally consistent (each cell vs its own same-config baseline), but
  the full-LTO column means *force fat + cgu 1*, not *add LTO*.
- ruff's full-LTO delta is codegen-unit width (default 16→1), not LTO
  on/off; tokei/typst full-LTO deltas are thin→fat.
- 2026-12-05: the README results tables now carry this mode as a third
  cell field (emitted by `scripts/61-unified-tables.py`, `LTO_MODE` map).

## Related

- `build-standardization-2026-12.md` D10 (binding-breaker probes; upstream
  `-Cstrip`/codegen-option-hash mechanism still OPEN).
- `results/pgo-bolt-x86.md` (archived era; its ripgrep pgo binding
  pre-dates the D10 rebuild).
