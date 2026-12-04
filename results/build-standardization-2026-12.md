# Unified build generation — batch record (2026-12-04)

Status: COMPLETE (both machines measured and stamped). Records leg
finished 2026-12-04 ~14:30Z; U12 (review + commits) pending — its wall
is appended at commit time. Every number below is path-cited. Session
plan: `.opencode/plans/backlog.md` (batch frame, Decisions D1–D12, task
notes U1–U10).

## 1. Question and scope

The archived generation built BOLT inputs as separate compilations
(`bolt-src` / `pgo-bolt-src` intermediates). Those recompilations could
carry different codegen than the cell they were compared against. tokei
was the demonstrated case: the `pgo-bolt-src` input executed 51.79 G
instructions/run vs the `pgo` cell's 49.31 G (+5.03% — this batch's
binding-leg pairing, the study's own measurement); the study's
committed counter pairing reads 51.81 vs 49.29 G (+5.1%) — same story,
counter-CSV provenance — because the
primer recipe regenerated the profile instead of reusing the `pgo`
cell's `app.profdata` (results/perf-tokei-pgo-vs-bolt.md, §2 and
Appendix A; previous-batch collapsed record in
`.opencode/plans/backlog.md`). This is a provenance lottery: a cell's
measured value depends on a build lineage invisible in the variant name.

This batch replaced every artifact-producing link with ONE machine-
neutral rule set and made BOLT cells layout passes over their parent's
gated artifact (lineage by construction). Both hosts (arm64 `opi6`,
x86_64 `bz-vl`) rebuilt the full matrix under it, gated every landing,
and re-measured all 33 live cells per host in single sessions.

## 2. The rule set as landed

From the batch frame (backlog), as implemented in
`scripts/build-variant.sh` (sha at U8c: 694b99e8…; cross-machine
equality check is U12's):

1. `-Clink-arg=-Wl,--emit-relocs` on every artifact link. NEVER on
   instrumented (`-Cprofile-generate`) passes — relocs on generate
   passes break profile binding (arm64 incidents rows 7–8).
2. `CARGO_PROFILE_RELEASE_STRIP=none` — **amended by D10** (see below):
   kept on baseline/lto (and instrumented passes are unaffected);
   REMOVED from the `pgo`/`lto-pgo` use passes.
3. Linker pinned to the from-source LLVM 21.1.8 `ld.lld` on all apps:
   `-Clink-arg=-B$LLVM_BIN -Clink-arg=-fuse-ld=lld`.
4. Lineage unification: `bolt`←`baseline`, `pgo-bolt`←`pgo`,
   `lto-pgo-bolt`←`lto-pgo`, parent artifact as BOLT input; no cargo
   invocation, no `-src` intermediates.
5. Post-build gate per artifact: `85-artifact-gate.sh` (only path that
   lands an artifact); binding gate `86-binding-gate.sh` before any
   BOLT stage consumes a pgo/lto-pgo artifact; parity gate
   `87-bolt-parity-gate.sh` per BOLT output.

Instrumented passes keep their pre-batch flag sets byte-for-byte
(including typst's bare `-fuse-ld=lld` on generate passes — no lld pin
on generate; binding is the scarcest property there).

### D10 — the STRIP amendment and why

First production pass on x86_64 (U8) found pgo binding INERT for 3 of 4
apps under the unified flag set (tokei 1.0735, typst 1.0111, ruff
1.0194 vs anchor; ripgrep PASSED). One-variable probes on tokei/pgo
(U8b, bz-vl, cv ≤0.04% throughout):

| probe | use-pass flag set | instr ratio | verdict | evidence |
|---|---|---|---|---|
| control | relocs + lld + STRIP | 1.073523 (reproduced 0.0014% apart) | inert | `results/raw-perf/unified-gates/tokei-pgo-binding-u8b/summary.txt` |
| P1 | lld, no relocs, STRIP | 1.073566 | inert (85 relocs contract waived via `GATE_BIN` — no relocs by design) | `results/raw-perf/unified-gates/u8b-P1-binding/summary.txt` |
| P2 | relocs, bfd, STRIP | 1.071939 | inert | `results/raw-perf/unified-gates/u8b-P2-binding/summary.txt` |
| P3 | relocs + lld, NO STRIP | 0.846383 | BINDS (~8σ inside pgo-class) | `results/raw-perf/unified-gates/u8b-P3-binding/summary.txt` |

Reading: the lld-pin suspicion is REFUTED (P1 inert with lld, P3 binds
with lld); the cargo-profile strip override is the breaker. D10 ruling:
`CARGO_PROFILE_RELEASE_STRIP=none` is removed from pgo/lto-pgo use
passes on both machines. App-conditional: ripgrep binds even WITH the
override (arm64 production gates 0.952477/0.923248 —
`results/raw-perf/unified-gates/ripgrep-pgo-binding/summary.txt`; x86_64
0.917548/0.908128 with the override, pre-amendment U8 gates, still the
production stamps). Mechanism candidate: `-Cstrip` entering hashed
codegen options → silent-but-inert profile application. Upstream root
cause = OPEN future work (§10). Symtab safety on use passes is carried
by cargo defaults (no app manifest strips; ruff has none; typst's
`strip = true` hand-removed long ago). BOLT-readiness of pgo/lto-pgo
artifacts is carried by `--emit-relocs` (P3 bound WITH relocs).

Opi6's independent E-series diagnostics (before D10 landed) exonerated
lld, relocs, target state, profile content, profraws, embed-bitcode,
and panic strategy; direct-rustc PGO binds in every LTO mode; failure
isolated to (manifest-LTO apps × STRIP=none). Evidence:
`results/raw-perf/unified-gates/tokei-pgo-binding-diag/` (expC–expE12
scripts + outputs).

Every pgo/lto-pgo cell was re-gated under the amended set on both
machines (U7 final sweep, U8c). Eight pre-D10/pre-fix opi6 cells were
discarded and rebuilt; the opi6 quarantine is empty (discarded per
protocol). The bz-vl quarantine retains only the 3 U8b evidence
binaries.

## 3. Pre-flight facts (per machine)

### arm64 (opi6) — U2, read-only, ALL PASS

- `ld.lld --version` = 21.1.8 on host and inside image
  `rust-research-env:aarch64-v1.2`; single candidate in image PATH;
  `.comment` proves resolution ("Linker: LLD 21.1.8").
- Smoke link with the exact universal RUSTFLAGS + STRIP=none: 9
  `.rela.*` sections, binary executes, symtab retained.
- perf 6.6.89 in v1.2 (`results/raw-perf/unified-gates/phase0-harness-calibration/perf-version.txt`);
  hyperfine 2.0.0 via `.container-tools`; governors cpu6/7 =
  `performance`; `perf_event_paranoid` = −1; disk GO (56G free,
  <3G projected need).

### x86_64 (bz-vl) — U3, read-only, ALL PASS

- HEAD 9c5f493; working tree = the rule-10 pair exactly
  (results.csv + summary.md modified-uncommitted).
- Image `rust-research-env:x86_64-v1.0` present; perf 7.0.14 inside it;
  hyperfine 2.0.0 via `.container-tools`; governors cpu12/15 =
  `performance`; `perf_event_paranoid` = 2 (stricter than arm64 — perf
  stat on own processes still permitted; counter gates therefore run in
  a CAP_PERFMON container).
- Linker resolution proven directly: no system `ld.lld` anywhere;
  `gcc -print-prog-name` resolves via the `-B` dir; smoke link: flags
  reached rustc verbatim (cargo `-v` evidence), 9 `.rela.*` sections,
  executes, not stripped; disk GO (179G free, ≤1.8G projected need).

### Calibration (D6 compensating control 1) — PASS both machines

- arm64 (archived artifacts, true UTC log
  `results/raw-perf/unified-gates/phase0-harness-calibration/phase0.txt`):
  archived tokei pgo 49.267 G vs committed 49.31 G anchor = −0.09%
  (WITHIN ±2%); archived tokei lto-pgo 58.222 G vs 58.2–58.4 G band =
  +0.04% vs lo (WITHIN); VERDICT: HARNESS-VALID. Baseline 66.470 G and
  lto 67.846 G recorded from the same archived set.
- x86_64 (`results/raw-perf/unified-gates/calib-tokei-pre-llc/summary.txt`):
  archived tokei pgo 55.9365 G vs committed 55.94 G = −0.006% (PASS);
  baseline 69.9561 G (−0.005% vs study, reference); lto 73.1438 G and
  lto-pgo 64.5964 G recorded (harness references; no committed x86
  anchors). Accounting note: the machine-local perf shim
  (`logs/u8/perf-shim`, gitignored) normalizes `-e instructions` to
  user-only accounting — without it the CAP_PERFMON container counts
  user+kernel (+5.7%); it also renames perf 7.0.14's hybrid event name
  (`cpu_core/instructions/u`) for the gate parser. Form-invariance
  checks (single-core c12/c15 vs pair) recorded in the same dir.

## 4. Gate architecture

- `85-artifact-gate.sh` — install gate; the only path that lands an
  artifact (atomic rename). Asserts `.rela.text` (non-BOLT artifacts),
  BOLT lineage fingerprint (`.bolt.org.text` == parent `.text`,
  size-exact), linker-probe provenance, `--version`, and records sha256
  into `profiles/<app>/<cell>/build.info`. `40-build-all.sh` skip =
  artifact present + the cheap `85 check` re-run (BOLT inputs
  additionally require the recorded PARENT_SHA256 to match the current
  parent — stale-child protection); it does NOT consult the
  binding/parity stamps — refusing unstamped cells is `50-bench.sh`'s
  job.
- `86-binding-gate.sh` — Leg R: interleaved instruction-count ratio,
  candidate pgo/lto-pgo vs its same-generation anchor (pgo→baseline,
  lto-pgo→lto; anchor map DEFECT-C-refuted-correct, verified from
  gate-lib + evidence headers), m = 0.07 (tokei/typst/ruff), 0.03
  (ripgrep). Leg S: `.cold`-symbol census, `LEG_S_MODE=report` per D6
  (recorded, non-binding). FAIL quarantines the artifact; INCONCLUSIVE
  exits 4 and stops the line. Stamps `binding.pass` keyed by artifact
  sha256.
- `87-bolt-parity-gate.sh` — lineage (size-exact), parent-sha
  freshness, behavioral outputs byte-identical to the parent cell
  (typst PDF: content-identical, L2 metadata-only deltas allowed and
  recorded), determinism, instruction parity ≤2% — amended by D8 to the
  asymmetric window [−5%, +2%] (BOLT layout improving the instruction
  count is legitimate; regressions still fail). Stamps `parity.pass`.
- Consumer refusals: `50-bench.sh` refuses pgo/lto-pgo cells without a
  fresh `binding.pass` and BOLT cells without a fresh `parity.pass`
  (stamp sha256 must match the artifact). `87` lacks
  quarantine-on-FAIL — ACCEPTED per D9 (landed-but-unstamped is a safe,
  visible state).

### LEG_S_MODE=report (D6) — compensating controls and outcomes

Basis: nm census of all 16 archived cargo cells = 0 `.cold` symbols
(rustc never enables LLVM hot/cold splitting; `.cold` is a BOLT-output
feature), so the verbatim two-leg gate would be unsatisfiable by
construction. Controls and their outcomes:

1. Calibration leg (§3): PASS on both machines.
2. Tokei hard-anchor cross-check on the new-generation cells: arm64 —
   new pgo 49.283 G vs 49.31 G = −0.06%, new lto-pgo 58.221 G vs
   58.2–58.4 G = within band
   (`results/raw-perf/unified-gates/tokei-pgo-binding/tokei-kernel.json`,
   `.../tokei-lto-pgo-binding/tokei-kernel.json`). x86_64 — new pgo
   58.797 G vs the committed 55.94 G anchor = +5.11%
   (`results/raw-perf/unified-gates/tokei-pgo-binding/summary.txt` on
   the bz-vl tree; anchor source per
   `calib-tokei-pre-llc/summary.txt`). Recorded honestly: the x86_64
   hard anchor does NOT transfer to the new generation — the flag-set
   change (lld pin + no-strip on the use pass) shifts absolute
   instruction counts. Absolute instruction counts are era-quantized;
   x86_64 assurance rests on the gate's relative Leg R (which caught
   the inert phenotype at 1.0735), the calibration leg, and the
   end-to-end closure leg (§5.1).
3. m thresholds unchanged (0.07 / 0.03).
4. Causal-closure leg (§5.1): provides end-to-end confirmation.

Leg S observation worth the record: the new-generation x86_64 ruff/pgo
build DOES carry `.cold` symbols (cand 22, anchor 22 —
`results/raw-perf/unified-gates/ruff-pgo-binding/summary.txt` on bz-vl),
unlike all 16 archived cargo cells. Leg S stays report-mode per D6;
the counts are recorded in the gate ledger. All arm64 legs show 0/0.

## 5. Validation-leg scorecard (per machine)

Matrix state: 33 measured cells per machine. Presented tables: arm64
33 measured + 1 ‡ archived + 1 † blocked; x86_64 33 measured + 2 †
condemned (61 gate 5 asserts this composition; README tables are script
emissions).

### 5.1 Tokei causal closure (leg 1)

The new `pgo-bolt` input IS the `pgo` artifact; its instruction count
must land pgo-class.

- arm64: binding leg new pgo 49.283 G (ratio 0.741532 vs baseline) →
  parity leg pgo-bolt, dev −0.43% vs parent. Citation note (anchor
  consistency): the −0.43% dev is measured against the parity gate's OWN
  anchor median of the parent — 49.322 → 49.108 G in the current stamp
  (D8 re-stamp 2026-12-04, U12b); the original U7 stamp read
  49.289 → 49.028 G, −0.53%, and is preserved verbatim in
  `results/raw-perf/unified-gates/pre-d8-restamp-backup/`
  (`results/raw-perf/unified-gates/tokei-pgo-bolt-parity/summary.txt`).
  Both legs land within 0.6% of the committed 49.31 G pgo anchor
  (pgo −0.06%; pgo-bolt −0.41% in the re-stamp, was −0.57%) — the Dec-1
  behavior is restored. Wall: pgo 3,513.6 ms →
  pgo-bolt 3,474.3 ms (−1.12%)
  (`results/raw-perf/unified-gates/drift-opi6.txt`).
- x86_64: parity dev −0.14% vs parent
  (`results/raw-perf/unified-gates/tokei-pgo-bolt-parity/summary.txt`,
  bz-vl tree; stamp carries the D8 window). Wall: pgo 1,785.0 ms →
  pgo-bolt 1,808.4 ms (+1.31%)
  (`results/raw-perf/unified-gates/drift-bz-vl.txt`).

**Closure confirmed at instruction level on both machines.** The wall
component varies in-band and its sign vs the archived era FLIPPED on
both machines: x86_64 +1.31% today vs archived −8.4% (archived medians
1,805.5 → 1,654.2 ms, derivable from the pre-uni columns of
`drift-bz-vl.txt`); arm64 −1.11% today vs archived +3.44% (archived csv
medians 3,391.8 → 3,508.4 ms; results/perf-tokei-pgo-vs-bolt.md §2 and
Appendix A). Recorded as era-level wall variance, not a codegen claim:
with the instruction stream closed (±0.5%), residual wall movement is
layout + measurement regime. The study record's forward pointer
(Phase-7 closure-build option, "out of scope" there) is exactly what
this generation implemented — see the closure note appended to
results/perf-tokei-pgo-vs-bolt.md.

### 5.2 lto-pgo binding gate (leg 2) — the uncertain shape, resolved

The one genuinely uncertain shape (lto-pgo + relocs binding) PASSED on
both machines under D10:

- arm64: tokei 0.858085, typst 0.857733, ripgrep best-scenario 0.915536
  (`results/raw-perf/unified-gates/{tokei,typst,ripgrep}-lto-pgo-binding/summary.txt`).
- x86_64: tokei 0.871564, typst 0.876998, ripgrep best-scenario 0.890420
  (same dirs, bz-vl tree).

No primer fallback was needed anywhere; the pre-authorized deviation
(D5-iv) never fired.

All binding stamps, both machines (best-scenario ratios): arm64 —
rg/pgo 0.923248, rg/lto-pgo 0.915536, ruff/pgo 0.754060, tokei/pgo
0.741532, tokei/lto-pgo 0.858085, typst/pgo 0.869754, typst/lto-pgo
0.857733. x86_64 — rg/pgo 0.908128, rg/lto-pgo 0.890420, ruff/pgo
0.765685, tokei/pgo 0.836404, tokei/lto-pgo 0.871564, typst/pgo
0.874614, typst/lto-pgo 0.876998. (Paths: `results/raw-perf/unified-gates/<app>-{pgo,lto-pgo}-binding/summary.txt` per tree.)

### 5.3 BOLT parity (leg 3) — all legs PASS

Instruction deviation of each BOLT output vs its parent (D8 window
[−5%, +2%]; both machines re-stamped under it on 2026-12-04 — bz-vl at
the D8 ruling, opi6 at the U12b 87 sync; sources:
`results/raw-perf/unified-gates/<app>-<variant>-parity/summary.txt`):

arm64 (opi6), D8 re-stamp values (U12b; signed — negative = BOLT
layout improved the instruction count):

| cell | instr dev | note |
|---|---|---|
| ripgrep/bolt | −0.20% / −0.47% | |
| ripgrep/pgo-bolt | −0.18% / −0.05% | |
| ripgrep/lto-pgo-bolt | −0.09% / −0.07% | |
| tokei/bolt | −1.21% | former WARN-band cell — IMPROVEMENT, PASS note under D8 [−5%, 0) |
| tokei/pgo-bolt | −0.43% | the closure leg (§5.1) |
| tokei/lto-pgo-bolt | −0.16% | |
| ruff/bolt | −1.67% | former WARN-band cell — IMPROVEMENT, PASS note under D8 [−5%, 0) |
| ruff/pgo-bolt | −0.37% | |
| typst/bolt | −0.35% | PDF L2 metadata-only, 92 B |
| typst/pgo-bolt | +0.02% | PDF L2 metadata-only, 96 B |
| typst/lto-pgo-bolt | −0.09% | PDF L2 metadata-only, 96 B |

x86_64 (bz-vl), D8 window on all legs:

| cell | instr dev | note |
|---|---|---|
| ripgrep/bolt | −3.20% / −1.73% | restamped under D8 after the U8 FAIL |
| ripgrep/pgo-bolt | −0.28% / −0.17% | rebuilt under D10 (U12b C4), re-stamped |
| ripgrep/lto-pgo-bolt | −1.48% / −0.48% | rebuilt under D10 (U12b C4), re-stamped |
| tokei/bolt | −1.56% | |
| tokei/pgo-bolt | −0.14% | the closure leg (§5.1) |
| tokei/lto-pgo-bolt | −0.24% | |
| ruff/bolt | −1.59% | built in U8d (§8) |
| ruff/pgo-bolt | −0.47% | |
| typst/bolt | −0.92% | PDF L2 metadata-only, 92 B |
| typst/pgo-bolt | −0.06% | PDF L2 metadata-only, 88 B |
| typst/lto-pgo-bolt | −0.24% | PDF L2 metadata-only, 88 B |

Values are the D8 re-stamps (2026-12-04, U12b 87 sync on opi6; the
original U7-era stamps carried unsigned magnitudes and are preserved
verbatim in `results/raw-perf/unified-gates/pre-d8-restamp-backup/`).
Signed, most arm64 BOLT cells IMPROVED the instruction count: 10 of 11
cells are negative; the one positive cell (typst/pgo-bolt +0.02%) sits
inside the +2% regression bound. The two former WARN-band cells
(tokei/bolt, ruff/bolt — recorded +1.16%/+1.65% under the old
symmetric window) are instruction-count IMPROVEMENTS and pass with a
recorded note under D8's [−5%, 0) band. Behavioral legs: byte-identical
outputs everywhere (typst: content-identical PDF, L2 metadata-only
deltas as listed). Determinism legs PASS. The uniformly negative
x86_64 devs are what motivated D8's asymmetric window.

### 5.4 Linker perturbation bound (leg 4)

Same-session new-era wall vs the archived generation, per cell. The
rule: drift beyond the noise bound gets scrutiny; cv gates govern
reruns (none were needed — max cv 4.05% x86_64, 1.32% arm64). cv
definition note: `cv_pct` in `results/results.csv` (written by
60-report.py) is hyperfine's reported stddev divided by the MEDIAN;
session notes quoting stddev/mean differ in the last digit (the same
tokei/pgo-bolt cell reads 1.32% by stddev/mean, 1.33% by the csv
definition). The csv definition is the one the rerun rule keys on.

arm64 (`results/raw-perf/unified-gates/drift-opi6.txt`):
- ripgrep: +6.87…+14.33% — systematic and uniform across all 14 cells
  (direction constant, magnitude ordered), i.e. a regime-level shift of
  the scenario on this host, not per-cell codegen noise.
- typst: −3.78…−5.42% (unified faster). tokei: −0.97…+3.59%
  (tokei/pgo-bolt −0.97% is inside the range; the earlier note dropped
  it). ruff: −0.76…−1.22%.
- 24 of 33 cells cross the 3×cv noise-bound flag; class-wrong cells: 0.

x86_64 (`results/raw-perf/unified-gates/drift-bz-vl.txt`, two
baselines): the native-era CSV column is regime-confounded (no
container, old pins) — its tokei column (+97.7…+149.4%) is a REGIME
SHIFT, not codegen, and is excluded from the reading. Against the
same-regime pre-unified archive: 20/25 comparable cells within ±5%;
largest moves: tokei/pgo-bolt +9.32% (cv 4.05%, so the ×3 rule does not
flag), typst/baseline −7.17% and typst/bolt −5.61% (unified faster).
U8d addendum: ruff/bolt +5.53% vs archived 5,302.8 ms — FLAG (≥5%
same-regime); recorded as a flagged observation, not a defect,
consistent with the same-day BOLT-vs-parent instruction deltas.
Rerun treatment: none required by the cv gates; U9 ran one
drift-confirmation rerun of ripgrep/baseline (attempt2 1,334.0 ms kept;
`results/raw-perf/unified-llc-2026-12-04/irq-log.txt`).

U12b addendum (era note): the eight x86_64 ripgrep pgo-family cells
(rg/pgo, rg/pgo-bolt, rg/lto-pgo, rg/lto-pgo-bolt × rg-literal,
rg-regex) were REBUILT and RE-MEASURED on 2026-12-04, later the same
day, after the pre-amendment (STRIP=none use-pass) ripgrep cells were
purged and rebuilt under D10 with the canonical build-variant.sh —
their earlier bench rows pre-dated the D10 amendment. The re-time is a
same-day confirmation session (same container image, same pins, same
RUNS/WARMUP); both attempts' provenance is the U10 rows (old cells) and
the U12b addendum rows in `drift-bz-vl.txt` (new cells), compared
against the same pre-unified-archive baselines.

Quiet-gate evidence: arm64 legs logged non-idle pair-sum ticks per D2
(`results/raw-perf/unified-llc-2026-12-04/irq-log.txt`); x86_64 used
pre-leg process/pin checks (no loadavg criterion; cv gates the arbiter).

## 6. Defect and hazard ledger

- DEFECT-A: `build-variant.sh` used `$STRIP_ENV` as an unquoted
  assignment prefix — invalid bash; every artifact build died with
  `CARGO_PROFILE_RELEASE_STRIP=none: command not found`. Found
  INDEPENDENTLY on both machines (bz-vl U8, arm64 U7 at first cell).
  Fix: run cargo via `env RUSTC=… RUSTFLAGS=… $STRIP_ENV`.
- DEFECT-B: `86-binding-gate.sh` never set R_STATE on the leg-R success
  path → every gate exited 4 (INCONCLUSIVE). Fix: `R_STATE="measured"`
  on the R success path.
- DEFECT-C (REFUTED): U8's report wording implied a wrong 86 anchor map
  ('lto anchor' for pgo cells). U8b verified the map (pgo→baseline,
  lto-pgo→lto) from gate-lib + all evidence headers. No code change;
  report-wording only.
- HAZARD-H1: gate scripts synced with mode 664 while exec'd directly;
  chmod 755 applied on both machines before impact.
- Watch item (bz-vl): driver line-46 stop-gate semantics; 25 error
  lines total across legs; NO timing impact; byte-exact fix synced into
  the machine-local driver after exit (gitignored `logs/u8/`).

## 7. Ruling trail (D1–D12)

- D1/D2 (2026-12-03, carried): quiet-gate loadavg waived on arm64;
  binding quietness = pair-sum non-idle ticks ≤800/5 s + 2-min
  stability recheck (opi6); bz-vl uses process/pin checks + cv gates.
- D3: profiles archived via preserve-rename too
  (`profiles-pre-llc-2026-12-04/`, both machines) — planner extension.
- D4: gate placement = machine-neutral scripts invoked per machine line
  between parent cells and BOLT children; instruction COUNTS, not wall.
- D5 (U1 adjudication): record filename (this file); calibration scoped
  to tokei + nm census on all four apps; CELL_RUNNER host-driver mode
  descoped; lto-pgo binding FAIL pre-maps to primer fallback (never
  fired); docs split U4/U11.
- D6 (DEV-1): Leg S demoted to report for cargo cells; compensating
  controls §4. Leg S is not implemented in 87; `.cold` remains recorded
  evidence in 86 under D6 (the `.cold`-symbol census legs in 86 stay
  report-mode for cargo cells and live only where `.cold` genuinely
  exists: BOLT outputs).
- D7 (DEV-2): 87 determinism-inconclusive ⇒ overall INCONCLUSIVE
  (conservative). Never fired in production.
- D8: 87 instruction window amended to [−5%, +2%] after
  ripgrep/bolt-on-x86 FAIL (−3.22%/−1.74%); restamped at the fix round.
- D9: 87 lacking quarantine-on-FAIL accepted as-is (landed-but-
  unstamped is safe; 50 refuses unstamped cells).
- D10: STRIP=none removed from pgo/lto-pgo use passes (§2, probe
  table); every production pgo/lto-pgo cell re-gated under it.
- D11 (coordinator, ~11:40Z): budget overrun AUTHORIZED — continue to
  full completion; no boundary check-ins for budget alone; a NEW
  scientific unknown, an opi6 structural failure on ruff/typst legs, or
  a cv pathology still stops the affected leg. None of those fired.
- D12 (user directive, for U11): README restructure (ONE Results
  section, adjacent arm64/x86_64 tables, environment sub-sections,
  arm64/x86_64 naming, no archived-era tables, one-line provenance
  note) and `scripts/61-unified-tables.py` SANCTIONED to touch (amends
  the multi-batch FROZEN ruling) — emit-template reworked (fragment +
  insert-into modes), stale ARCHIVED_ROWS comment fixed, Gate 1
  UNCHANGED (33 raw files per platform), gate-4 md cross-check narrowed
  to md-fallback cells only (cross-checking csv-backed cells against
  the archived md compared two eras and would fail by construction).

## 8. The ruff/bolt omission (process lesson)

U8c's dispatch spec truncated ruff's tail past pgo-bolt on x86_64; the
`bolt` cell (BOLT over the BASELINE artifact) is independent of the
condemned lto-pgo line and should have been built. Caught by U10's bench
Gate-1 FAIL at 32/33 (ruff had 4 raw files, expected 5). Closed by U8d:
ruff/bolt built from the baseline parent, 87 PASS (lineage size-exact
20,539,724 B; instr dev −1.59% inside D8; behavior byte-identical),
re-timed 5,595.8 ms cv 1.39%, drift row appended (+5.53% FLAG, §5.4).
The same correction was sent to U7 preemptively — arm64 built ruff/bolt
in its main ladder. Lesson: dispatch specs must carry the full variant
tail per app; Gate 1 (33 raw files) is the net that catches it.

## 9. Machine-line timings and actual-vs-budget

Batch opened ~06:05Z (first shell timestamp 06:07:31Z, U2). Machine
lines ran concurrently. NOTE on stamp provenance: U7's session-note
stamps follow the opi6 local clock (UTC+3) labeled "Z"; true-UTC stamps
exist in the irq log. Durations below are clock-independent.

- arm64 line (≈7.8 h total, 06:07→13:58Z): U2 preflight 79 s; U6
  archives 36 s; U4 refactor 49 min; U7 build+gates ≈5.5 h wall
  (10:09→15:38 by its own stamps); U9 bench 12:45:47→13:56:04Z plus
  drift rerun to 13:58:06Z (≈1.2 h; true UTC,
  `results/raw-perf/unified-llc-2026-12-04/irq-log.txt`); drift table
  written immediately after (`drift-opi6.txt`).
- x86_64 line (≈6.5 h total, 06:08→12:39Z): U3 preflight 4 min; U5 sync
  6 min; U8 build 97 min; U8b diagnosis 37 min; U8c rebuild ≈2 h
  (driver exit 11:25:17Z); U10 bench 11:31:53→12:00:35Z (29 min); U8d
  gap closure 34 min.
- Budget: 5–5.5 h wall from open. D11 authorized the overrun at
  ~11:40Z. Actual at records-finish: measurement complete on both lines
  by 13:58Z (≈7.9 h after open); records leg (U11) finished 14:15Z
  (≈8.2 h). Batch close (U12c, filled at commit time): opened
  2026-12-04T06:07Z, budget 5–5.5 h (outer edge ~11:35Z), overrun
  authorized by D11; ACTUAL close ≈ 2026-12-04T15:20Z (≈9.2 h after
  open), ACTUAL overrun ≈ 3.75 h past the budget's outer edge.

## 10. Recovery runbook and open follow-ups

- Primer generate→use recipe (removed from `build-variant.sh`):
  `git show 518f871:scripts/build-variant.sh` lines 93–189. Do not
  reintroduce without a coordinator ruling.
- Gate overrides used by the probes: `LEG_S_MODE` (86; `gate|report` —
  anything else exits 2 naming the value; validation added U12b after
  the C7 fail-open review), `GATE_BIN` (alternate gate binary path —
  used by U8b P1, whose no-relocs build intentionally fails 85's relocs
  contract).
- OPEN follow-up (explicitly future work, not batch scope): the D10
  mechanism question — the cargo strip↔profile-use interaction.
  Known facts: single-shot `-Cprofile-use` with the strip override is
  inert on manifest-LTO apps (both machines, deterministic); ripgrep
  (no manifest LTO) binds regardless; direct-rustc PGO binds in every
  LTO mode (arm64 E-series); `-Cstrip` presumably enters hashed codegen
  options and silently disables profile application. Upstream
  root-cause (rust-lang/cargo or rust-lang/rust) is unresolved.
- Watch: absolute instruction counts are era-quantized (§4 control 2,
  x86_64 +5.11% vs the committed anchor). Cross-era instruction
  comparisons are informative only within a codegen regime; binding
  gates correctly judge relative to same-generation anchors.
- `results/raw/` must keep exactly 33 files per platform (61 Gate 1);
  study artifacts go under `results/raw-perf/<study>/` with explicit
  OUTDIR. The unified-gates evidence dirs are the gate ledger for this
  batch and stay in place (untracked until U12 commits the tracked set
  per repo convention).
- Recorded follow-ups from the U12 review (not batch scope, no code
  churn in U12b): (a) M3 — make gate-lib's perf-event matching tolerant
  of qualified event names beyond the `cpu_core/instructions` hybrid
  form it renames today; (b) 50-bench PARENT_SHA hardening — tighten
  the BOLT stamp re-check against a parent rebuilt between stamping and
  benching (the build-side stale-child guard covers the build path;
  the bench-side check could carry the same key).
