# PGO + relocs fix research (probe project, opi6)

Date: 2026-12-02 · Machine: opi6 (hybrid aarch64) · Toolchain: cargo 1.100.1 /
rustc 1.94.1-dev (stage1, from-source), LLVM 21.1.8 binutils
Question: can `-Cprofile-use` and `--emit-relocs` be combined in one binary on
aarch64? (Needed for true LTO+PGO+BOLT inputs; counter study showed the ‡
bolt inputs build inertly — lto-class instructions despite silent profile
load.)

## Vehicle

`apps/probe-pgo/` (gitignored under apps/, like all external clones): a
3-crate workspace (hotlib → midlib → app) whose hot loop calls through
`&dyn Step` with **two constructed impls selected via argv at runtime**
(`midlib::make_impl("hot"|"decoy")`). Neither static provability nor plain
fat LTO can devirtualize that call — only ICP value-profile data from a
bound profile can. Correctness gate: the dyn path must agree with a
static-call twin (`dyn_sum == dir_sum`); checksum gate across all variants.

Verdict engine (static + counters, `scripts/81-pgo-relocs-probe.sh`):
- PGO bound ⇔ executed instructions < 0.9 × no-profile anchor (A0-lto)
- blr count (`llvm-objdump -d | grep blr`), `.cold` symbols, `.text`,
  `llvm-nm` symbol counts as auxiliary static evidence
- probes: fresh `CARGO_TARGET_DIR` per tag (the defect is a fresh-deps
  behavior), `cargo build -v` logs kept, RUNS×perf on CPU 6

## Results (N=40M, RUNS=3–5, cv ≤ 0.6%, checksums identical everywhere)

| probe | flags | instr G | Δ% | verdict |
|---|---|---|---|---|
| T0-thin | no LTO | 3.70 | −28.1 vs A0* | (no-LTO anchor; *label n/a) |
| A0-lto | fat LTO, CGU=1, no profile | 2.89/11.06/4.426† | anchor | inert |
| A1-use-ss | + `-Cprofile-use`, single-shot | =A0 ±0.7 | **inert** |
| A2-seq | generate → use, same target | −27.7 | **BOUND** |
| B1-ss-relocs | use + relocs, single-shot | −0.0..−2.9 | **inert** (‡ status quo) |
| B2-seq-relocs | generate (no relocs) → use (+relocs) | −27.8 | **BOUND** |
| B3-lldfeat-ss | use+relocs+lld (`-Clinker-features`) | −2.9 | inert |
| B4-lld-linkprof | + `-Wl,--profile-use=` (linker-side) | −2.9 | inert |
| B5-lplto | + `-Clinker-plugin-lto` | build fail (link) | refuted |
| B6-fuseld-ss | `-fuse-ld=lld` variant of B1 | −2.9 | inert |
| B8-seq-relocs-strip | **B2 + STRIP=none (exact production flags)** | **−27.7** | **BOUND — the fix** |
| A3-final-only | deps plain (no profile flags), then cargo rustc -- -Cprofile-use at the fat-LTO bin crate (same target, deps Fresh) | 4.30 | −2.8 | **inert** |

† A0 anchor differs between runs because N differed (design refinement
mid-research); the third value is the 2026-12-02 re-run (N=40M, RUNS=5,
cv 0.0%) — the same-run anchor for the A3-final-only comparison. Verdicts
are within-run relative to that run's A0.

Earlier probe generations also refuted: manifest/config-layer `lto` (L1),
target-scoped rustflags via `--config` (L2a/L2b), clean target dirs alone
(P1–P4 — degraded reproduced in fresh targets), and `-Cembed-bitcode=yes`
(1,993,124 degraded .text exactly). The "91 embed-bitcode=no units" signal
was a parse artifact (cargo's `no` precedes the user's trailing `yes`;
last-wins ⇒ all target deps carried bitcode).

## Conclusions

1. **Defect**: cargo 1.100.1 / rustc 1.94.1-dev aarch64 applies
   `-Cprofile-use` silently but inertly to fresh-compiled deps in fat-LTO
   builds — codegen shifts (± few %, direction varies) but profile guidance
   (inlining, ICP, splitting) never applies. Present on the probe for BOTH
   single-shot builds and generate→use sequences whose generate pass
   carries relocs (the original M1 primer, rows 7–8 of the incidents
   table); the relocs-free generate→use sequence binds (A2/B2 BOUND).
2. **Fix**: a primer generate build in the same target dir re-enables
   binding; `--emit-relocs` rides the use pass (link-only). Production
   recipe = probe B8 (STRIP=none matches the cells). Implemented in
   `scripts/build-variant.sh` (aarch64-only, bolt branch).
3. **M1's earlier refutation was a design flaw**: it carried relocs in the
   generate pass, where they are useless and (on arm64) harmful.
4. **Implication for the arm64 study**: the ‡ cells' degraded codegen is
   explained; rebuilding tokei/ruff/typst bolt cells with the primer recipe
   produces true LTO+PGO+BOLT binaries for the first time on aarch64
   (execution: Phase 6-R, see arm64-incidents.md and the README ‡ section).
5. **x86 replication (bz-vl, same probe)**: no binding on x86 either
   (A1/A2/B* ≈ A0). Combined with x86 real-app cells showing consistent
   large PGO gains, this indicates the probe's minimal workload is
   insensitive to whatever mechanism binds profiles on x86 — or that x86
   binds at a stage the probe cannot expose. The aarch64 defect stands
   regardless: arm64 single-shot builds are inert where x86 real cells
   gain consistently.
6. **Devirtualization gate caveat**: B8's `blr` count (135) is ≥ A0's (129)
   — the probe's ICP-dependent dyn call is **not** devirtualized by B8. The
   −27.7% comes from profile-guided inlining/splitting/codegen, not ICP
   devirtualization; the dyn call served as a binding *detector*, not the
   win source.
7. **Final-crate-only application refuted (A3-final-only, 2026-12-02)**:
   the flag verifiably reached the bin crate's rustc line (`-C lto=fat -C
   codegen-units=1 … -Cprofile-use`; step-2 `-v` log) with deps carrying no
   profile flags (step-1 log), yet codegen stayed lto-class (−2.8%, no
   `.cold`, blr unreduced; N=40M, RUNS=5, cv 0.0%, within-run A0 anchor
   4.426 G; checksum identical to A0). Absolute G differs from older rows
   (workload/anchor drift — see the † footnote); the verdict is within-run.
   Binding still requires the primer generate→use sequence (B8); no
   single-point construction binds on cargo 1.100.1 / rustc 1.94.1-dev
   aarch64. Evidence (`results/pgo-probe/`): A0-lto has
   `{txt,csv,disasm,-v.log}`; A3-final-only has
   `{txt,csv,disasm,-v.log,-step1-v.log}`. The pre-A3 A0-lto evidence
   survives in git history, e.g.
   `git show a3160fa:results/pgo-probe/A0-lto.csv`.

## Production verdicts (Phase 6-R)

Rebuilt at scale with the B8 recipe via `build-variant.sh` (fingerprint +
runtime gates; details in `results/arm64-incidents.md`):

- **tokei**: input .text 1,802,488 (lto-pgo class), 58.23–58.25 G instr;
  BOLT output 58.16 G; re-benched **−20.2%** (30 runs, CV 0.56%) vs the
  pre-fix +1.0%‡ — the full-stack anomaly is closed.
- **typst**: input .text 16,496,824 (lto-pgo class −0.04%), 17.77–17.80 G
  instr; BOLT output 17.76 G; re-benched **−17.7%** (CV 0.41%) vs the
  pre-fix −7.8%‡.
- **ruff**: recipe cannot complete — the use pass hangs in per-crate
  codegen with `-Cprofile-use` active (`ruff_python_formatter` +
  `tikv-jemallocator` signature; 4th launch, 3rd stall + 1 identical hang).
  The ‡ archived cell stands; ruff `lto-pgo` (†) also remains blocked.

## Reproduction

```
RUNS=5 scripts/81-pgo-relocs-probe.sh              # full matrix
STRIP=1 TAGS="A0-lto B1-ss-relocs B8-seq-relocs-strip" \
  RUNS=5 scripts/81-pgo-relocs-probe.sh            # minimal fix demonstration
```
Retained evidence: `results/pgo-probe/<tag>.{txt,csv,disasm,-v.log}` for
**A0-lto, B1-ss-relocs, B8-seq-relocs-strip**, plus
`A3-final-only.{txt,csv,disasm,-v.log,-step1-v.log}` (the other tags'
files were not retained; the table above is the record of record). The
committed A0-lto files are the 2026-12-02 re-run — the same-run anchor
for the A3 comparison. Caveats: the probe
CSV headers omit N/SEED (N=40M was passed as the workload argument); the
probe vehicle lives in the gitignored `apps/probe-pgo/` (3 crates plus
`.probe-inner.sh`, which holds the flag matrix) — recreate that workspace
per the Vehicle description to reproduce. `81-pgo-relocs-probe.sh` clears
`results/pgo-probe/` at run start (`rm -rf "$OUT"`), so re-running the
matrix deletes the retained evidence — archive it first.

## Notes

- perf redirect gotcha (twice): `perf stat` writes its report to stderr —
  redirect the workload's streams inside `sh -c`; `2>&1 >/dev/null >> f`
  silences the report, `>> f 2>&1` captures it.
- aarch64 objdump byte format is contiguous (`f946ee11`), not
  space-separated pairs — strip addresses with
  `sed -E 's/^[[:space:]]*[0-9a-f]+:[[:space:]]+([0-9a-f]{2,8}[[:space:]]+)+//'`.
- `-Clinker-features=+lld` is unstable on this toolchain: needs
  `RUSTC_BOOTSTRAP=1` **and** `-Zunstable-options`.

## x86_64 addendum (bz-vl replication, 2026-12-03)

The probe matrix was replicated on bz-vl (x86_64, i7-13700) natively and in
the new `rust-research-env:x86_64-v1.0` container
(`scripts/81-pgo-relocs-probe.sh` ports verbatim; a bz-vl-native wrapper
variant was used for the E8 pass):

- **E8 (native x86_64)**: A1/A2/B* ≈ A0 — the probe shows no binding on
  x86_64 either. The defect is **toolchain-wide** (cargo 1.100.1 /
  rustc 1.94.1-dev), not aarch64-specific.
- **Container gate (production tokei bolt-input, bz-vl x86_64-v1.0)**:
  attempt-1 single-shot reproduced the degraded class (bolt-src `.text`
  2417.9 kB = 1.179× lto-pgo, DEGRADED stop); attempt-2 with the **primer
  recipe** landed 2121.0 kB = **1.034×, PASS** — the primer binds on
  x86_64-in-container too. `build-variant.sh`'s primer flow is therefore
  **universal** (the `uname -m` guard was removed on both machines).
- **Container-vs-native `.text` parity**: container baseline is
  byte-identical to native, LTO +16 B, container lto-pgo *smaller* than
  native while dynamically identical (64.49 vs 64.50 G instr on the probe
  corpus; tokei cell .text class consistent). The only content-level
  divergence found was the bolt-input inertness itself.

Precision note carried from the bz-vl gate audit: `.bolt.org.text` is
**size-exact** vs its input everywhere, but content-level byte-exactness did
not reproduce (small patch clusters, 0.29–0.63%) — earlier records' wording
"byte-exact" meant size-exact; wording corrected in AGENTS.md and the
incidents file.
