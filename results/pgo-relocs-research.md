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
   `{txt,csv,disasm,-v.log,-step1-v.log}` (now in git history at 2486e2a —
   removed from disk by the PB run). The pre-A3 A0-lto evidence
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
Retained evidence: `results/pgo-probe/` now holds the within-run PB set —
**A0-lto, T0-thin, PB1-nolto-ss, PB2-seq-nolto, PB3-seq-relocs-nolto**, each
`{csv,txt,disasm,-v.log}` (see the PB-family addendum below). The pre-PB
retained sets (A3-final-only ×5 files; B1-ss-relocs and B8-seq-relocs-strip
×4 files each; the 2026-12-02 A0-lto re-run) were replaced by the PB run and
remain recoverable in git history at commit 2486e2a. The results table above
is the record of record for those families. Caveats: the probe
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

## PB-family addendum (opi6, 2026-12-03)

Question: does single-shot `-Cprofile-use` bind in NON-LTO builds? The A/B
families above probed fat-LTO builds only; the new `pgo-bolt` variant needs a
non-LTO answer before its input recipe is chosen. Same vehicle
(`apps/probe-pgo/`), N=40M, fresh target per tag; verdicts are within-run
against the PB family's own anchor (T0-thin, not A0-lto).

| probe | flags | instr G | Δ% vs T0-thin | verdict |
|---|---|---|---|---|
| T0-thin | no LTO (PB-family anchor) | 9.243 | anchor | — |
| PB1-nolto-ss | `-Cprofile-use`, single-shot, no LTO | 9.241 | −0.02% | **inert** |
| PB2-seq-nolto | generate → use, same target, no LTO | 9.617 | +4.0% | **inert** |
| PB3-seq-relocs-nolto | B2-shape + relocs on the use pass, no LTO | 9.616 | +4.0% | **inert** |

Gates: cv ≤ 0.012%; checksums identical, dyn==direct PASS; devirt NONE
(expected — caveat 6 above). Flags verified in the `-v` logs: PB3's use pass
carries relocs ×3 + profile-use ×3 with no LTO, strip parity vs the retained
B8 log (the B8 evidence set is now in git history at 2486e2a, not on
disk). Secondary observation: non-LTO executes fewer instructions than
fat-LTO on this vehicle (T0-thin 9.243 G vs A0-lto 11.063 G), consistent with
the historical T0/A0 rows. Display nit: T0-thin's console "BOUND" cell is a
family-anchor artifact (no PB prefix ⇒ judged against A0-lto); PB-family
comparisons run against T0-thin.

Probe-blindness interpretation (decision of record): the probe is
structurally blind to non-LTO binding. Its discriminating signal (A2/B8's
−27.7%) is profile-guided cross-crate inlining/splitting, which cannot exist
without LTO. On this vehicle the hot work lives in other crates
(hotlib→midlib→app via `&dyn`), so a bound non-LTO build would still score
≈anchor; the +4.0% is a real, active-but-unexploitable profile. This mirrors
the x86 addendum caveat ("the probe cannot expose the binding stage").
App-level truth: non-LTO generate→use binds at scale — every `pgo` matrix
cell is a non-LTO generate→use build and binds (tokei pgo 49.4 G, −28.36%
wall, counter-verified twice; ruff pgo −23.3%, re-benched). PB1's −0.02%
matches the single-shot defect family (A1/B1 inert), so single-shot is
rejected for the input build.

Recipe decision: the `pgo-bolt` input build = the primer generate→use flow of
`build-variant.sh`'s `lto-pgo-bolt` branch, flag-for-flag, MINUS all LTO
flags. Primer generate: non-LTO, STRIP=none, no relocs → `train.sh` → merge
to `profiles/<app>/pgo-bolt/primer.profdata`. Use pass: non-LTO, STRIP=none,
`-Clink-arg=-Wl,--emit-relocs -Cprofile-use=<primer>`. Binding arbiter = the
tokei-first app-level counter gate, not the probe. State dirs isolated
(`profiles/<app>/pgo-bolt/`; inputs preserved as
`artifacts/<app>/pgo-bolt-src/`, leaving the audited `lto-pgo-bolt` inputs
untouched).

Outcome (PB3 — the build-campaign task, not the `PB3-seq-relocs-nolto`
probe tag above; 2026-12-03, ~91 min, exclusive): 4/4 apps BOUND
at app scale, all gates green. tokei: input .text 2,001,628 (+0.25% vs pgo),
runtime instr 49.2941 G (pgo) → 51.8087 G (input, +5.1%, pgo-class) →
51.5855 G (BOLT, −0.4%) — bound but not bit-identical to the `pgo` cell: the
primer profile is the cell's own instrumented build, not the `pgo` cell's
`app.profdata` (consistent with the probe's +4.0% active-profile reading).
typst: input 17,216,084 (−0.01% vs pgo); 17.4277 → 17.4040 → 17.3950 G.
ripgrep: input 2,330,044 (+0.35%); literal 4.3432 → 4.3506 → 4.3567 G; regex
8.8641 → 8.9733 → 8.9511 G. ruff: **completed its input build with no hang**
(~43 min; see `results/arm64-incidents.md`) — input .text 15,984,656 (+2.5%
vs pgo; not the baseline 17,018,832 class); 83.2953 → 83.2729 → 82.9676 G.
The known hang universe narrows accordingly: it requires fat + pipeline-injected
CGU=1 + `-Cprofile-use` together (the `lto-pgo` shape, attempts 5–6 logs);
manifest-level fat-LTO (ruff, CGU=16) with profile-use does not hang.
Benched cells (PB4, the bench-pass task, 30 runs, cv ≤ 0.62%): tokei
−25.89%, ripgrep −1.64% literal / −4.84% regex, typst −19.91%, ruff
−24.14% vs baseline
(`results/results.csv`).
