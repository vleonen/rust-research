# rustc as an optimization target — rustc-self-opt-2026-12 (x86_64 Phase A study record)

Study: measure whether optimizing the Rust compiler itself (bootstrap PGO,
BOLT, thin-LTO+PGO) reduces clean-release compile time of the four app
workloads (ripgrep, ruff, tokei, typst). Host: bz-vl (x86_64, 24 threads,
30 GB RAM, 15 GiB swapfile). Date: 2026-12-04/05 batch.

Commit lineage (bz-vl master): `0d4721d` (gates 88/89/90 + study lib) ->
`d8eee5d` (25/26 repairs) -> `f9e1010` (70/71 harness) -> `9e62e5d`
(doubled toolchain-name fix) -> `d5e03c9` (RS-A9 debuginfo-level-rustc
restoration).

Study dir (referenced below simply as "the study dir"):
`results/raw-perf/rustc-self-opt-2026-12/`.

**Status: x86_64 Phase A COMPLETE (3 of 5 cells landed and timed; both BOLT
cells BLOCKED, see below). arm64 / Phase B is DEFERRED — the opi6 phase was
halted by user re-scope and awaits an explicit user-started phase; no arm64
numbers exist in this record (its banked verification inputs are listed in
the batch backlog, not here).**

## Matrix (as designed; NO fat LTO anywhere — user-ruled)

| cell | definition | outcome |
|---|---|---|
| rs-base | stage2 plain (channel=release, debug=false, debuginfo-level-rustc=1, profiler=true) | LANDED |
| rs-pgo | stage2 profile-use, trained on clean release builds of the four apps | LANDED |
| rs-bolt | BOLT of the rs-base driver | BLOCKED |
| rs-pgo-bolt | BOLT of the rs-pgo driver | BLOCKED |
| rs-thin-lto-pgo | `[rust] lto="thin"` + profile-use; own instrumented thin build + own training | LANDED |

## Methodology

- Build flow: `scripts/25-build-rustc-pgo.sh` with `MODE=base|pgo|thin`
  (single script; MODE selects the cell) runs the bootstrap cycle:
  regenerate `bootstrap.toml` -> `x.py build --stage 2 library`
  (instrument -> train -> merge -> use for pgo/thin) -> preserve the
  canonical stage2 to `rust/src/build/<triple>/stage2-<cell>` -> gate 88 ->
  link the `research2-rs-<cell>` toolchain into host rustup (uninstall +
  relink; cargo-ensure copies a cargo binary into the tree, which stage
  trees lack). `scripts/26-bolt-rustc.sh` takes the parent cell as argument
  (`rs-base|rs-pgo`): objcopy strip -> BOLT instrument (jemalloc preload on
  llvm-bolt only) -> ripgrep training via a `-gen` shim toolchain ->
  merge-fdata -> BOLT optimize -> validate -> production
  `research2-rs-bolt` / `research2-rs-pgo-bolt` link. Gates 89 (binding)
  and 90 (parity) run standalone after the relevant legs; gate evidence
  lands under the study dir `gates/`.
- aarch64 branch of 25 is verified by DRYRUN (arm64 rustflags
  `+lse` + lld, NO `--emit-relocs`; tomllib-checked) but never executed —
  Phase B deferred.
- Train = test caveat: PGO/thin training workload IS the benchmark workload
  (clean release builds of the same four apps), so reported gains are a
  best-case bound, not generalization. (rust-lang distribution PGO reports
  single-digit wins — same order as observed here.) Residual
  train-vs-bench parallelism breadth mismatch (-j8 training vs unpinned
  bench) is second-order: profiles are function-keyed.
- Toolchain hygiene trail: pre-existing `research-base` relinked as
  `research-base-stage1` -> `stage1-plain` (rustc-only tree, verified);
  `research-pgo` / `research-pgo-bolt` removed (stale targets: ladder-
  overwritten `stage2`, orphaned Dec-01 `stage2-bolt`); `research` and all
  old trees left in place. Final family in host rustup:
  `research2-rs-base`, `research2-rs-pgo`, `research2-rs-thin-lto-pgo`
  (all verified); `research2-rs-bolt` / `research2-rs-pgo-bolt` correctly
  absent (blocked cells never linked).

## Rulings trail (RS-A series)

- **RS-A1** (training parallelism): 25's PGO/thin training ran at `-j8` as
  ruled (memory-conservative vs the archived era's -j4-train/-j24-bench
  split); the base cell has no training leg (n/a). The fallback rule fired
  only on the BOLT training strikes (26): rs-base escalated 8 -> 4 -> 2,
  rs-pgo ran 4 -> 4 -> 2 (per-strike record in
  `logs/rustc-self-opt/ladder-journal.md`); parallelism was subsequently
  REFUTED as the cause (identical failure at every level).
- **RS-A2** (script strategy): extend `25` in place with the MODE flow
  (per-cell stage2 preservation + research2-* links inside); rework `26`
  to take the parent cell as argument; rework `70`/`71` into the study
  harness; new gates `88`/`89`/`90` + shared `rustc-self-opt-lib.sh`.
- **RS-A3**: designer dispatch skipped — harness/gates revise existing
  validated patterns (85/86/87 trilogy, archived 25/26, old 70/71).
  Deliberate, recorded.
- **RS-A4**: ruling numbering continues as RS-A<n> (fresh namespace).
- **RS-A5** (bench regime — USER-APPROVED DEVIATION from the app-matrix
  pinning discipline): compile legs run UNPINNED at default -j under
  strict pre-leg quiet checks. Pinned -j2 was evaluated and REJECTED
  (~10x wall; destroys the parallel-efficiency regime in which archived-
  era numbers live). Quiet gate: load1 < 6 (25% of 24 threads) AND no
  cargo/rustc/hyperfine processes; block-wait up to 15 min, else the leg
  fails for requeue. Study sidecar (verbatim, two lines):
  `pin=unpinned` + `cargo_build_jobs=default`; 71 renders the join as
  `pin=unpinned, cargo_build_jobs=default`.
- **RS-A6** (cv gate): per-leg cv% > 5 -> one automatic rerun; still > 5 ->
  record with flag (tokei may sit near 5% legitimately).
- **RS-A7** (descopes): reserved at planning time. The Phase-B BOLT-port
  descope is IMPLEMENTER-INFERRED, pending U6 data — now settled: both BOLT
  cells are blocked, so the Phase-B BOLT port is descoped unless the cells
  are revived.
- **RS-A8 + RS-A8b** (binding-gate redesign): the original 89 design
  (86-style interleaved instruction-count threshold on a fixed compile)
  was REFUTED as a gate signal: the archived driver pair shows instruction
  ratio 0.9967 — near-parity — so an instruction threshold cannot separate
  bound from unbound. The live rs-pgo binding gate's report-only
  instruction ratio (0.904596, `gates/89-stage2-rs-pgo/`) shows the NEW
  driver's PGO reduced instructions by ~9.5%, unlike the archived pair —
  the live gate suggests the new build's win may be partly
  instruction-count-driven; both mechanisms may contribute. The archived
  −16.6% tokei datum (see compile-times.md) is NOT a safe gate input
  either (see ARCHAEOLOGY
  below). Ruling: **Leg A**
  (deterministic `.text` size+sha256 difference vs the rs-base driver) is
  THE binding proof for rs-pgo (see RS-A11 for the thin cell) — inert
  binding means identical codegen, which Leg A
  detects completely; **Leg B** is an UNPINNED wall regression guard:
  FAIL only if median wall ratio > 1.03 after cv extension; ratio in
  (0.95, 1.03] -> stamp binding.pass + `.binding-soft` marker (bound-but-
  unprofitable is a valid study finding, not a gate failure); ratio
  <= 0.95 -> clean pass; cv indeterminate after 8 legs -> treat as soft,
  never block on noise. Instruction counts stay report-only. The
  identity-undecidable current `stage2` tree must not be a control
  baseline; the machinery-validation control in the interim is
  stage2-bolt vs stage1-plain.
- **RS-A9** (BOLT FILE-symbol failure, coordinator ruling): leg 4 (26
  rs-base) failed at instrument — the study driver had 0 STT_FILE symbols
  (6051 `*.cold` split syms) because the repaired 25 dropped the archived
  era's `debuginfo-level-rustc = 1` from `[rust]` (the archived
  bootstrap.toml carried it alongside debug=false; BOLT's relocation-mode
  instrument hard-requires FILE symbols for split-function inputs; no CLI
  bypass; objcopy `--keep-file-symbols` preserves them only if the build
  emitted them — the archived era HAD them because the pre-study bz-vl
  `bootstrap.toml` (generated by `scripts/20-build-rustc.sh`) carried
  `debuginfo-level-rustc = 1` alongside `debug = false` and
  `profiler = true`, per the batch recon). RULING: restore `debuginfo-level-rustc = 1` for ALL modes
  (archived-proven config; line-table debuginfo leaves .text effectively
  unchanged — measured +0.003% on rs-base — and the loader-size cost is
  identical across cells so cross-cell deltas stay valid) and REBUILD the
  whole family for comparability (committed as `d5e03c9`; header of 25
  documents why). Rejected alternatives: (b) synthetic FILE symbol
  (untested/unsound for 6051 cold functions); (c) upstream BOLT research
  (out of budget). Post-rebuild FILE-symbol counts: 2650 (rs-base) /
  2652 (rs-pgo) / 2689 (rs-thin-lto-pgo).
- **RS-A11** (binding-claim scoping): Leg A vs rs-base proves profile
  consumption FOR RS-PGO ONLY; for rs-thin-lto-pgo, `lto="thin"` alone
  changes `.text`, so Leg A there shows thin-LTO codegen, not PGO binding
  (the Leg B wall ratio remains that cell's performance signal). Future
  work: thin-no-pgo anchor. Also mirrored in the 89 header.

## Results (12/12 landed cells measured; RUNS=5 cold builds; unpinned per RS-A5)

Provenance: the bench ran 2026-12-04T22:10:47Z -> 2026-12-05T00:12:31Z
(journal `logs/rustc-self-opt/bench.log`; first/last leg-JSON timestamps
22:13:23Z / 00:12:31Z), entirely AFTER the RS-A9 rebuild family completed
(last rebuild stamp `GATED_AT=2026-12-04T21:47:24Z`). These 12 JSONs are
the ONLY bench JSONs ever produced for this study — the pre-RS-A9 cells
were never benched.

Median wall clock in seconds (hyperfine); cv% = sample stddev/mean;
delta vs rs-base. Source: `compile-<app>-<tc>.json` in the study dir;
rendered fragment: `tables-x86_64.md` (same dir; minutes-rounded view with
per-cell gate/stamp columns). The 8 BOLT legs (4 apps x rs-bolt/rs-pgo-
bolt) were refused by design (stamp-empty cells; named
`.leg-failed-*` markers kept in the study dir).

| app | toolchain | median s | cv% | vs base |
|---|---|---|---|---|
| ripgrep | research2-rs-base | 11.672 | 11.92 | +0.0% |
| ripgrep | research2-rs-pgo | 10.847 | 14.40 | -7.1% |
| ripgrep | research2-rs-thin-lto-pgo | 10.585 | 19.18 | -9.3% |
| ruff | research2-rs-base | 233.693 | 0.15 | +0.0% |
| ruff | research2-rs-pgo | 228.654 | 0.26 | -2.2% |
| ruff | research2-rs-thin-lto-pgo | 228.043 | 0.37 | -2.4% |
| tokei | research2-rs-base | 17.137 | 12.99 | +0.0% |
| tokei | research2-rs-pgo | 15.699 | 13.09 | -8.4% |
| tokei | research2-rs-thin-lto-pgo | 15.200 | 13.45 | -11.3% |
| typst | research2-rs-base | 164.576 | 1.56 | +0.0% |
| typst | research2-rs-pgo | 158.972 | 1.31 | -3.4% |
| typst | research2-rs-thin-lto-pgo | 156.963 | 0.85 | -4.6% |

Headline: on the well-resolved legs (ruff/typst, cv 0.15-1.56%) PGO buys
-2.2% to -3.4% and thin-LTO+PGO -2.4% to -4.6%; the ripgrep/tokei deltas
(-7.1% to -11.3%) are PROVISIONAL (cv 11.9-19.2%), and the thin > pgo
ordering is provisional on those two apps as well (point estimates only:
a 0.3-1.3 pp gap on ruff/typst, ~1.3-1.8 SE).

### Measurement quality

- RS-A6 fired on all six short legs (ripgrep x3, tokei x3 — cv above 5%
  triggered the rerun; still above 5% after -> 6 `.cv-flag-*` markers
  stand per the ruling). Short-leg noise datum: ripgrep/tokei cv
  11.9-19.2% UNPINNED — these flags stand on the numbers above.
- ruff/typst legs are clean (cv 0.15-1.56%); their deltas
  (-2.2% to -4.6%) are well-resolved and both optimizations help there.
  The ripgrep/tokei deltas are PROVISIONAL: cv 11.9-19.2% at n=5 puts the
  standard error at ~5-9%, so those deltas sit within ~1-1.5 SE of zero —
  directionally consistent with the clean legs, but the flags qualify
  precision, not proven wins.

## Binding evidence (gate 89, RS-A8b verdict matrix)

| cell | Leg A text delta (Leg A: profile-consumption evidence; rs-pgo only, see RS-A11) | Leg B wall ratio | class |
|---|---|---|---|
| rs-pgo | 0.001046 (.text 114,995,264 vs 114,875,104) | 0.904743 (pre-RS-A9) -> 0.904020 (RS-A9 rebuild) | soft (wall cv after extension) |
| rs-thin-lto-pgo | 0.033412 (.text 118,713,296 vs 114,875,104) | 0.879802 (pre-RS-A9) -> 0.885173 (RS-A9 rebuild) | soft (wall cv after extension) |

Soft-class explanation (finding 1): both RS-A9-rebuild wall ratios
(0.904020, 0.885173) are INSIDE the clean band (<= 0.95) — the soft class
came from the cv guard, not the ratio. The RS-A8b rule: clean pass needs
ratio <= 0.95 AND both wall cvs <= 3% (`RSO_WALL_CV_MAX`); when either cv
is still above 3% after the one-shot 8-leg extension, the cell stamps
`binding.pass` with `LEG_B_CLASS=soft` + the `.binding-soft` marker (in
the evidence dir `gates/89-<cell>/`, not in the stamp). Quoted from the
stamps: rs-pgo `LEG_B_WALL_ANCHOR_CV=5.9401`, `LEG_B_WALL_CAND_CV=7.8143`;
rs-thin-lto-pgo `LEG_B_WALL_ANCHOR_CV=6.6288`, `LEG_B_WALL_CAND_CV=4.3503`.
Binding is proven by Leg A for rs-pgo (deterministic; RS-A11 scopes the
thin cell); Leg B confirms a large real speedup; the soft class qualifies
the wall measurement's precision.
Stamps: `profiles/rustc/<cell>/binding.pass`.

RS-A11 scoping: Leg A vs the rs-base driver proves profile consumption
FOR RS-PGO ONLY. For rs-thin-lto-pgo, `lto="thin"` alone changes `.text`
(+3.34% vs rs-base, +3.23% vs the rs-pgo cell — attributable to
thin-LTO), so Leg A there shows thin-LTO codegen, not PGO binding —
the Leg B wall ratio remains the performance signal for that cell.
Future work: a thin-no-pgo anchor cell would make Leg A a binding proof
for thin-LTO+PGO too.

## BOLTED CELLS — BLOCKED (rs-bolt, rs-pgo-bolt)

Diagnosis by elimination: six failed BOLT TRAINING cycles across BOTH
parents in the post-RS-A9 rebuild family (3 strikes per cell: -j8/-j4/-j2
on rs-base [leg4b/leg4b2/leg4b3], -j4/-j4/-j2 on rs-pgo
[leg5b/leg5b2/leg5b3]; 15 GiB swap present throughout; each strike a fresh
instrument/train cycle). The pre-RS-A9 original leg4 was a different,
earlier failure — instrument-level (no FILE symbols), one attempt, never
reached training — and is covered by RS-A9 above, not counted here.

- **Signature**: the BOLT-instrumented driver (training shim) SIGSEGVs /
  SIGABRTs rustc during training compiles of the same crate set every time
  (`libc` SIGABRT; `memchr`, `regex-syntax`, `aho-corasick` SIGSEGV).
  In the post-RS-A9 rebuild family the instrument itself ALWAYS succeeds
  (zero instrument failures across all six strikes); the training leg
  dies 35-120 s in.
- **Memory EXPLICITLY refuted**: identical failure at every parallelism
  (even `-j2`), swap enabled, trivial crates crash. Host deltas ruled out:
  kernel unchanged since Sep (boot 2026-09-24); binutils upgrade 2026-11-28
  PREDATES the working 2026-12-01 cycle; the same llvm-bolt binary
  (LLVM 21.1.8, BOLT 2078da43) ran the archived era successfully; config
  and flags are identical to the archived recipe post-RS-A9.
- **Correlation, not cause**: every strike's instrument log carries the
  four degenerate `.cold` padding-region functions
  (X86FastISel::fastMaterializeConstant.cold,
  AssemblyWriter::printModuleSummaryIndex.cold, llvm::json::operator==.cold,
  LLParser::parseOptionalFunctionMetadata.cold) and "Failed to analyze 1411
  relocations" — the identical 1411 count, persisted in five instrument
  logs (`26-inst.log` [unsuffixed rs-base strike], `26-inst.rs-bolt-strike3.log`,
  `26-inst.rs-pgo-bolt-strike{1,2,3}.log`; the remaining rs-base strike's
  instrument output lives inside its `leg4b*` leg log).
  These warnings are a STATIC property of the input driver: the archived
  audit describes the same degenerate-`.cold` signature (for its era it
  records 611 object-hash collisions / 391 functions skipped due to cold
  fragments — zero relocations was demonstrated for four functions —
  different counts), so the warnings alone do not date or cause the
  failure. The identical 1411 count across today's strikes correlates with
  the corruption class but is not a smoking gun.
- **Conclusion**: the evidence is consistent with the archived
  nondeterministic-corruption class (`results/segv-investigation.md`:
  BOLT-rewrite corruption independent of instrumentation; zero-reloc
  degenerate cold stubs with data objects in padding regions) — the
  archived Dec-01 cycle was healthy, the current six were not.
  Input-build dependence is NOT excluded: these are new driver builds
  (fresh RS-A9 family), and the archived success BOLT'd a PGO driver only
  — the rs-base parent has no archived-success counterpart.
- **Hygiene held throughout**: no partial toolchains (gen shims + stale
  production names unlinked on every failure), half-built trees removed,
  `research2-rs-bolt*` never linked, gate 90 never reached (no BOLT output
  to validate).
- **Evidence** (all three strikes per cell):
  `logs/rustc-self-opt/leg4b{,2,3}-rs-bolt.log/.status` (rs-base strikes
  1-3), `leg5b{,2,3}-rs-pgo-bolt.log/.status` (rs-pgo strikes 1-3),
  `logs/rustc-self-opt/26-inst.log` (unsuffixed strike instrument log),
  `26-inst.rs-bolt-strike3.log`,
  `26-train.rs-bolt-strike3.log`,
  `26-{inst,train}.rs-pgo-bolt-strike{1,2,3}.log`,
  `logs/rustc-self-opt/ladder-journal.md` (per-strike entries), partial
  `train*.fdata` under `profiles/rustc-bolt-rs-base/` and
  `profiles/rustc-bolt-rs-pgo/` (kept as evidence; unusable as profiles).

## Driver inventory (RS-A9 family; gate-88 stamps under profiles/rustc/<cell>/)

| cell | driver sha256 | .text bytes | STT_FILE symbols |
|---|---|---|---|
| stage2-rs-base | 8bf64656e7c92cbd2fbca220812cbee35b35cf0efa0d542a4712ea38c40fb0e9 | 114,875,104 | 2650 |
| stage2-rs-pgo | 7d0c18f1600d9c0127f680e8253589491437ad2ec4a61918ea95cb7c7b14cc92 | 114,995,264 | 2652 |
| stage2-rs-thin-lto-pgo | 38625e4e0373fac10770b1513018b33f4a3196a68edebb17c45bba6c7049c697 | 118,713,296 | 2689 |

Superseded pre-RS-A9 drivers (debug=false, 0 FILE symbols — reason for the
rebuild): rs-base 4207e7c9..., rs-pgo c63e6b11..., rs-thin-lto-pgo
a2c5916f... (.text 114,871,264 / 115,005,360 / 118,720,208 — within 0.02%
of the RS-A9 family, so the rebuild preserved cross-cell codegen
comparability).

## Gate evidence inventory

- Cell stamps (`profiles/rustc/<cell>/`): artifact.pass x3; binding.pass x2
  (both `LEG_B_CLASS=soft`). Bolt cells: stamp dirs exist, empty.
- Study-dir `gates/` validation scorecard (controls first, then live):
  - 88 positive on archived stage2 (sha 0b6689b2, .text 114,165,248,
    `.rela.text` present) and archived stage2-bolt (lineage
    `.bolt.org.text` size-exact at 114,165,248) — PASS.
  - 88 negatives: tampered byte-flip copy FAIL (smoke leg SIGSEGV);
    missing-input tree FAIL (`88-nope`).
  - 90 positive on archived stage2-bolt: instruction ratio 0.995687
    (dev -0.43%, window D8[-5pct,+2pct]), 4/4 behavior streams identical —
    PASS.
  - 89 trio (RS-A8b machinery + negatives): machinery control
    stage2-bolt vs stage1-plain UNPINNED wall 0.915664 clean (cv
    1.79/1.45%); stage2 vs stage1-plain UNPINNED wall 1.009150 soft (the
    identity-undecidable tree, see ARCHAEOLOGY); inert-binding negative
    (`89-view-stage2`) FAIL leg=A as designed.
  - Live: 88 PASS x3 (rs-base/rs-pgo/rs-thin-lto-pgo); 89 PASS soft x2
    (evidence dirs `89-stage2-rs-pgo`, `89-stage2-rs-thin-lto-pgo` with
    binding.json + tokei-compile.json legs).
- Gate file names: stamps live at
  `profiles/rustc/<cell>/{artifact,binding,parity}.pass`; per-run gate
  evidence (summary.txt, binding.json, tokei-compile.json, `.binding-soft`
  markers) lives at `<study dir>/gates/89-<cell>/` and
  `<study dir>/gates/{88,90}-<cell>/`.
- Evidence map (number -> source artifact):
  - 0.9967 instruction parity (archived pair) ->
    `gates/89-view-stage2/tokei-compile.json` (ratio_median 0.996746).
  - 1.009150 soft (stage2 vs stage1-plain unpinned control rerun) ->
    `gates/89-control-stage2-vs-stage1plain-UNPINNED/`.
  - 1.0174 / 13.59 s / 0.7878 (unpinned tokei probes, 2026-12-04 session:
    stage2-vs-stage1-plain parity; stage2-bolt compile time; bolt/base
    ratio) -> unpinned hyperfine probes run in-session; not persisted as
    study artifacts (the persisted successor is the 1.009150 control dir
    above; bolt/base was later re-measured clean at 0.908772 in
    `gates/89-control-bolt-vs-stage1plain-UNPINNED/`). The archived-era
    bolt-vs-plain tokei win is therefore UNRESOLVED between roughly -9%
    and -21% (persisted controls 0.908772/0.915664 vs the in-session
    0.7878 probe; cross-session unpinned drift is a candidate
    explanation).
  - 0.986 pinned bolt/plain -> RETRACTED as a wall datum: it was an
    in-session estimate that MIXED METRICS (gate-90 instruction ratio
    0.995687 from `gates/90-view-stage2-bolt/tokei-compile.json` x the
    0.990691 PINNED WALL ratio from `gates/89-view-stage2/` — control iii
    of the RS-A8 wave, stage2 vs stage1-plain). A direct pinned
    bolt-vs-plain wall ratio was never persisted; do not cite 0.986.
  - 6051 degenerate `.cold` symbols (pre-RS-A9 driver) -> from the
    ORIGINAL leg4 instrument failure (pre-RS-A9, no-FILE-symbols era):
    `logs/rustc-self-opt/ladder-journal.md` leg4 entry ("readelf on
    stage2-rs-base driver: STT_FILE=0, *.cold FUNC syms=6051"); the
    driver is since superseded (sha 4207e7c9...).
  - bench window 22:10:47Z -> 00:12:31Z -> `logs/rustc-self-opt/bench.log`
    + first/last leg-JSON mtimes (22:13:23Z / 00:12:31Z).

## Harness notes

- hyperfine commands are env-assignment forms
  (`RUSTUP_TOOLCHAIN=... cargo build ...`); hyperfine cannot exec those
  directly, so 70 wraps them: `sh -c '...'` (visible in every JSON's
  command field).
- Known minor (future fix): the RS-A6 cv-flag exit path returns before the
  sidecar write, so the 6 flagged cells render driver-sha `n/a` in the 71
  fragment (`tables-x86_64.md`); the stamps carry the shas — the record's
  driver inventory above is authoritative.
- Study sidecar (verbatim, two lines): `pin=unpinned` +
  `cargo_build_jobs=default`; 71 renders the join as
  `pin=unpinned, cargo_build_jobs=default` (RS-A5).

## ARCHAEOLOGY (compile-times.md supersession)

`results/compile-times.md` is a Nov-30-era record of the OLD research-*
toolchains. Its tokei -16.6% PGO datum motivated the original binding-gate
threshold and is now deemed UNRELIABLE as a gate input (RS-A8b): the
current `stage2` tree is a Dec-1 12:48 rebuild of undecidable identity
(unpinned tokei wall vs stage1-plain = 1.0174, i.e. parity; the later
control rerun in `gates/89-control-stage2-vs-stage1plain-UNPINNED/` shows
1.009150 soft). The archived fast driver survives only as the
`stage2-bolt` / `stage2-bolt-full` trees (13.59 s tokei compile ≈ the
archived 13.2 s; bolt/plain unpinned = 0.7878). Pinned-leg wall ratios
— the pinned-era compression claim is RETRACTED as metric-mixed (see the
evidence map); the unpinned band stands (-9%..-21% unresolved) — one more
reason Leg B runs unpinned (RS-A5).

## Future work

- Upstream BOLT investigation: degenerate-`.cold` padding-region handling
  (zero-reloc cold stubs with adjacent data objects) in LLVM 21 BOLT
  (2078da43) — an investigation that might clarify the blocked rs-bolt /
  rs-pgo-bolt cells and possibly revive them.
- arm64 / Phase B: DEFERRED (user re-scope). The opi6 verification inputs
  banked during the halted port (aarch64 DRYRUN suite green; v1.3 image;
  privileged-swap probe) are recorded in the batch backlog, not here.
