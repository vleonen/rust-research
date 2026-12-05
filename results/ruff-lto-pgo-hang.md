# ruff `lto-pgo` hang — re-investigation record (bz-vl, 2026-12-05)

## 1. What this record is

This is the investigation record for the ruff `lto-pgo` cell. A
planner-run protocol on bz-vl rebuilt the cell three times on
2026-12-05 under a process-table watcher. All three legs
completed cleanly. The record supersedes the hang attributions in
`README.md`, `results/pgo-bolt-x86.md`, and
`results/arm64-incidents.md`. The cell STAYS blocked† in the README
tables. This batch does NOT unblock anything. Every claim below cites
a path. The evidence lives on bz-vl under `logs/lto-pgo-probe/` and
the referenced record files. The three legs were investigation
probes authorized by the 2026-12-05 coordinator mission. They
produced no measurement data, did not touch the cell pipeline, and
are not a re-attempt of the blocked cell (README: "Do not re-attempt
without a coordinator ruling").

## 2. Adopted ground truth and corrections

Three corrections are adopted. They replace the reading carried by
the older records.

- **Correction A — log tails were misread.** Cargo `Compiling` lines
  are per-package START markers. They say nothing about completion.
  The older records read log tails as stall positions. That reading
  was wrong. The "last three `Compiling` lines" of the archived logs
  and of the opi6 attempts were open STARTS, not the stall site.
- **Correction B — the "structural" attribution is withdrawn.** The
  claim "the profile-use fat-LTO hang is structural on this
  toolchain" — the old bz-vl TABLE_NOTES † footnote (rendered in the
  README x86_64 table), echoed by `results/pgo-bolt-x86.md`
  "ruff finding" — is refuted. The same toolchain completed the same
  flag shape three times on 2026-12-05 (with the D-1..D-3
  deviations).
- **Correction C — the container is not the discriminator.** All
  historical stalls happened in containerized cell builds. That
  correlation does not make the container the cause. On 2026-12-05 a
  containerized leg and a native leg both completed cleanly, and the
  archived containerized flag shape completed cleanly too (fresh
  scratch target, D10-retrain profile).

Ground truth adopted from the evidence:

- The ruff bin crate is the only true fat-LTO unit in the ruff
  dependency graph. In attempt 6 — the only opi6 launch with
  process-level evidence — the ruff bin crate never started.
  Dependencies were compiled with `-C linker-plugin-lto
  -C codegen-units=1`; the bin unit alone gets `-C lto=fat
  -C codegen-units=1` (`logs/lto-pgo-probe/p1-rec/cargo-v.log`).
- The spinner in the observed hangs was a started-but-unfinished
  dependency crate, not the bin unit. The bz-vl side rests on
  docker-top evidence plus the frozen logs; the opi6 side on
  attempt-6 process evidence (attempts 1, 3–5 have log-tail and
  single-core evidence only).
- Frozen RSS at ~100% single-core pcpu = a real wedge. Growing RSS at
  ~100% pcpu for the bin unit's ~3 min fat-LTO compile = healthy
  codegen. This discriminator is now an opi6 AGENTS.md gotcha.
- Today's `profiles/ruff/app.profdata` is the Dec-04 D10 retrain
  (mtime 2026-12-04 14:04 +0300, as stamped; see
  `results/build-standardization-2026-12.md`). The archived-era
  profile content was different and is not recoverable.

## 3. Isolation matrix — three clean legs on 2026-12-05

All three legs used the same recorded profile
(`profiles/ruff/app.profdata`, the Dec-04 D10 retrain — provenance
above). All three completed. None reproduced the stall.

Protocol deltas, referenced below: D-1 — a fresh scratch target
instead of the archived warm target; D-2 — `cargo -v` so the build
log carries per-crate command/process evidence; D-3 — a `timeout
900` guard on the leg build.

| leg | leg build | profile | env | exit | wall | spinner identity | RSS verdict |
|-----|--------------|---------|-----|------|------|------------------|-------------|
| P1 | unified, native bz-vl | recorded Dec-04 D10 profile | unified flag set; lld pin; `--emit-relocs` | 0 | 285 s | ruff bin unit — the only true fat-LTO compile | 347 MB → 2.68 GB, monotonic decelerating, completed |
| P2 | unified, containerized (`rust-research-env:x86_64-v1.0` via `docker-run.sh`, `/work` paths) | same recorded profile, `/work` paths | `-Cprofile-use` on all 393 units | 0 | 284 s | ruff bin unit; host-watch.log and watch.log agree | growing RSS, completed |
| P3 | archived flag shape replayed (fresh scratch target, D10-retrain profile); RUSTFLAGS = ONLY `-Cprofile-use`; no lld pin; no `--emit-relocs`; fat + cgu=1 env; default jobs; containerized | same recorded profile | archived-era RUSTFLAGS shape | 0 | 289 s | `pyproject-toml v0.13.5` and `libcst v1.8.6` compiled cleanly (`cargo-v.log`); bin unit completed | growing RSS (`watch.log`) |

Leg records:

- P1: `logs/lto-pgo-probe/p1-rec/`. `watch.log` is a 10 s pid /
  etimes / pcpu / rss / crate trace. The long single rustc is the
  ruff BIN unit's genuine fat-LTO compile. RSS grew 347 MB → 2.68 GB,
  monotonic and decelerating, and the unit completed.
  `stuck-crate-command.txt` records both `--crate-name ruff`
  invocations. `cargo-v.log` shows the per-unit flags quoted above.
  A perf capture exists (`perf.data`, `perf-stack-1.txt`); see the
  tool notes for the parse defect.
- P2: `logs/lto-pgo-probe/p2-container/`. `LEG-RECORD.md` is the leg
  record. `host-watch.log` and `watch.log` agree.
  `cargo-v.log` shows `-Cprofile-use=/work/profiles/ruff/app.profdata`
  on all 393 units.
- P3: `logs/lto-pgo-probe/p3-archived/`. `SUMMARY.md` is the full
  archaeology. `archaeology/` holds 9 log tails plus a matrix log
  copy. The archived era's warm-target policy was replaced by a fresh
  scratch target (D-1). `cargo-v.log` shows `pyproject-toml
  v0.13.5` and `libcst v1.8.6` compiling cleanly — the exact crates
  at the historical freeze point. `watch.log` shows RSS growing
  throughout.

The machine was quiet during the legs (24 cores; load 0.06–0.9 —
per the qa leg reports under `logs/lto-pgo-probe/`).

## 4. Historical evidence — the stalls were real

The hangs happened. The re-investigation withdraws attributions, not
the events.

### bz-vl archived era, ×3 (Dec 3)

- `logs/cargo-ruff-lto-pgo.log` and
  `logs/cargo-ruff-lto-pgo-bolt.log` are frozen. mtime == ctime.
  Same size (11,938 B each), different `Compiling` counts (326 vs
  331), same last-started crate (`pyproject-toml v0.13.5`) — a
  deterministic freeze, not a random failure. Under Correction A
  these final lines are open STARTS; the stall sits in the
  dependency graph around that position.
- `results/container-x86-parity.md` finding (c), lines 218–235
  (bz-vl-local record, not synced to opi6): docker-top showed
  100%-single-core rustc codegen spins. One spin ran ~3 h 45 m.
  Exit codes 124/137. The finding's words: the hang sits in the
  crate graph around `libcst_native`.
- Retry-echo blocks in the session notes have no matching cell-log
  writes. The archived build system never wrote a completion line
  for the frozen region.

### opi6, six launches

`results/arm64-incidents.md` records six launches:

- Four stalls (attempts 1, 3, 4, 5) — real wedges on this board.
  Frozen RSS is recorded for attempt 1 only; attempts 3–5 are
  logged as single-core CPU with no log progress and no RSS trace.
- One external interruption (attempt 2: container restart, no
  marker). The SIGTERM anomaly was anomaly #1 in the ledger and hit
  ruff/pgo on Dec 1 — not attempt 2.
- One coordinator drop (attempt 6). Its log froze 91 s after launch
  at 325 `Compiling` lines. Same last-started crate:
  `pyproject-toml v0.13.5`.

Ledger-tail scope: the ledger quotes log tails for attempts 4–6
only. Attempt 1's entry records "stalled in the final fat-LTO
link" — the pre-Correction-A misreading Correction A identifies.

### Cross-host signature

There is no single deterministic cross-host signature. bz-vl's
three archived-era freezes are deterministic with `pyproject-toml
v0.13.5` last-started — two byte-size-identical logs plus one
session-noted reproduction. opi6 attempt 6 — the coordinator drop,
not a counted stall — shows the same pyproject-toml-last tail. The
confirmed opi6 stalls (attempts 4–5) freeze with a different
three-crate tail: `ty_module_resolver`, `ruff_python_formatter`,
`tikv-jemallocator`, byte-identical between the two.
`ruff_python_formatter` is the common element across all tails: the
bz-vl frozen logs show it started immediately before `pyproject-toml`
(`logs/lto-pgo-probe/p3-archived/archaeology/cargo-ruff-lto-pgo.tail`
and `cargo-ruff-lto-pgo-bolt.tail`), and it is the middle crate of
the opi6 attempt-4/5 three-crate tail.

## 5. Interpretation

### Necessary context is not sufficient cause

fat-LTO × profile-use × cgu=1 is the necessary context. It is not
sufficient. Leg P3 replayed the archived flag shape (fresh scratch
target, D10-retrain profile) — the archived RUSTFLAGS, the archived
env, the archived job count — and completed in 289 s. A shape that
completes today cannot be called structurally broken.

### The contingency conclusion

The hang was contingent on unrecoverable archived-era state:

- warm-target fingerprint state in the archived bz-vl build flow —
  a bz-vl-era candidate only: opi6 attempts 4–5 stalled and attempt
  6 was dropped in flight before a stall determination, and all
  three ran on fresh isolated targets, so warm-target state cannot
  explain the opi6 stalls;
- the pre-D10 archived profile content (today's
  `profiles/ruff/app.profdata` is the Dec-04 D10 retrain);
- the container image vintage (~Dec-3 recreation) and the general
  era conditions.

The opi6 contingency set is even less pinned: candidates include
the aarch64 stage1 toolchain itself — the untested wedge axis.

None of these can be reconstructed today. The contingency is
therefore not falsifiable by re-run. That is precisely why the cell
stays blocked† instead of being re-opened on the strength of three
clean legs: a clean re-run proves the stall is not structural, but
it cannot prove the stall is gone under era conditions that no
longer exist.

### The healthy-codegen-vs-wedge discriminator

The working discriminator, now an opi6 AGENTS.md gotcha:

- Watch the process table (pid / etimes / pcpu / rss / crate), not
  the log tail.
- Decide by RSS trend + crate identity + no-exit. A long-lived
  single rustc at ~100% CPU can be legitimate fat-LTO codegen.
  Growing RSS = codegen in progress. Frozen RSS at ~100% pcpu with
  no exit = a wedge.

Leg P1 is the calibration point: the ruff bin unit compiled fat-LTO
for ~3 min with RSS climbing to 2.68 GB and finished. Any future
watcher run should compare against that trace
(`logs/lto-pgo-probe/p1-rec/watch.log`).

## 6. Upstream mapping

No exact upstream issue is known. One candidate class exists:

- llvm#173169 — LoopPeel overflow. Fixed upstream (reviewer-verified
  upstream); no 21.x backport recorded (fix 418177f / PR #195610,
  merged 2026-05-06), so this toolchain's LLVM 21.1.8 does not
  carry it. A codegen loop of this class fits a single-core spin.
- The candidate is UNCONFIRMED. llvm#173169's expected signature is
  a memory balloon. Frozen RSS is recorded for one opi6 stall only
  (attempt 1), so that expectation is untested against most of the
  stalls, and the mapping stays unconfirmed. Where RSS was not
  traced — the remaining opi6 stalls and the bz-vl archived-era
  spins — the class is neither confirmed nor excluded.

The archived `perf.data` files are kept unparsed. bz-vl perf
7.0.14 records but cannot parse its own output (tool notes below).
So no instruction-level confirmation exists, and none is expected
without a new capture.

## 7. Remedy options and recommendation

**Recommended — option (a): keep blocked† + this record.** The stall
is contingent, not structural. Keeping the cell blocked costs
nothing: the scientifically meaningful LTO+PGO point for ruff is
already measured by the `pgo` cell (−22.5% x86). The ruff manifest
`[profile.release]` is already fat-LTO
(`results/lto-mode-manifest-probe.md`), so `pgo` measures
manifest-fat + PGO at the manifest's 16 codegen units. Any future
rebuild attempt MUST run under the process-table watcher with
archival perf capture.

**Option (b′) — diagnostic rebuild-for-cause under the watcher
harness.** This is a USER-RULED item. It is build activity beyond
investigation, so it needs an explicit user ruling before anyone
runs it. It would NOT touch Gate 1 (the 33-raw-file inventory stays
as is under this option).

**Option (d1) — flag-level workaround, only if the hang is ever
reproduced live.** Per-package codegen-units relaxation for
whatever dependency region a live reproduction identifies (the
historical freeze region — `pyproject-toml`/`libcst_native` — is
provisionally indicative only), while keeping the bin unit at
cgu=1. This changes cell semantics, so it would be a new cell
definition, not a patch to `lto-pgo`. USER-RULED item.

USER RULINGS PENDING, and NOT requested by this batch:

1. Gate 1 amendment (33 → 34 raw files) — not requested; the
   re-investigation produced no new timing data.
2. Remedy choice among (a) / (b′) / (d1).

## 8. Evidence map

Protocol legs (bz-vl, `logs/lto-pgo-probe/`):

- `p1-rec/` — native unified leg. `watch.log` (10 s process-table
  trace), `cargo-v.log`, `stuck-crate-command.txt`, `perf.data`,
  `perf-stack-1.txt`, `target/`.
- `p2-container/` — containerized unified leg. `LEG-RECORD.md`,
  `watch.log`, `host-watch.log`, `cargo-v.log`, `docker-ps.txt`,
  `host-perf.data`, `target/`.
- `p3-archived/` — archived flag-shape replay (D-1 fresh scratch
  target, D10-retrain profile). `SUMMARY.md`
  (full archaeology), `archaeology/` (9 log tails + matrix log
  copy), `cargo-v.log`, `watch.log` (tail listing), `host-perf.data`,
  `cargo-lock.before` / `cargo-lock.after` / `Cargo.lock.backup`.
- `host-watch.sh`, `p1-inner.sh` (+ `.orig`),
  `*.launcher.log` — harness scripts and launch records.
- `cargo-home/` — the isolated cargo home used by the legs.

Historical bz-vl:

- `logs/cargo-ruff-lto-pgo.log`,
  `logs/cargo-ruff-lto-pgo-bolt.log` — frozen twins, 326/331 lines,
  mtime == ctime.
- `results/container-x86-parity.md` finding (c), lines 218–235 —
  docker-top spins, ~3 h 45 m, rc=124/137, `libcst_native` region
  (bz-vl-local record, not synced to opi6).

Historical opi6:

- `results/arm64-incidents.md` — the six-launch ledger: four
  stalls; frozen RSS recorded for attempt 1 only (see §4), one
  external interruption, one coordinator drop; attempt-6 froze 91 s
  after launch at 325 lines.

Related records:

- `results/bz-vl-summary.md` line 32 — native-era ruff `lto-pgo`
  success: 3,854.1 ms, −24.0%.
- `results/lto-mode-manifest-probe.md` — ruff manifest
  `[profile.release]` is already fat-LTO.
- `results/pgo-bolt-x86.md` — the "ruff finding" being superseded
  (see this record's section 9).
- README primer section (`git show` history for the removed primer
  recipe) and the results-table † notes.

Machine notes (bz-vl):

- 24 cores; load 0.06–0.9 during the legs (per the qa leg reports
  under `logs/lto-pgo-probe/`) — quiet enough for the probe legs,
  which are not timings.
- perf 7.0.14 records but cannot parse its own output (observed on
  the legs: the `perf.data` files under `logs/lto-pgo-probe/p1-rec/`
  and `p2-container/` were written but never parsed). The archived
  `perf.data` files are kept unparsed on purpose.
- yama `ptrace_scope=1` blocks gdb and eu-stack attach. The
  process-table watcher (`host-watch.sh`) is the chosen observability
  tool for that reason.
- Filesystem stamps run +3 h vs true UTC. All times above are as
  stamped; subtract 3 h for true UTC.
- The CPU governor was left at `performance` by the archived-replay
  leg (`logs/lto-pgo-probe/p3-archived/`). As of
  this record's writing all 24 CPUs still read `performance`. The
  restore requires sudo; `sudo -n` is unavailable on this host, so
  the restore was NOT forced. The governor remains at
  `performance` until a sudo-capable session restores the prior
  state (schedutil). This is a host-state change to revert, not an
  evidence item.
- `c5ac09e` (cited in AGENTS.md for the primer runbook) is an
  opi6-lineage hash. It is absent on bz-vl — hash divergence from
  the git-filter-repo rewrite. bz-vl readers cannot resolve it.

## 9. Corrections applied to other records

All edits are part of this same wave. Uncommitted at authoring
time; committed separately after review.

- `README.md` primer section — the two replaced sentences ("this
  block remains structural in the unified generation …" and "The
  hang is fat-LTO-specific: ruff/pgo-bolt built cleanly without
  LTO …"), replaced with the three-reconstruction wording, the PB3
  codegen-universe correction, and the contingency attribution.
  Outside the results-table markers.
- `README.md` Caveats (~line 766) — the ruff blocked-cells bullet:
  "structurally blocked" and the mechanism claim dropped, pointer to
  this record added, and the attribution scoped ("bz-vl stalls
  contingent on archived-era state; the opi6 aarch64 verdict is
  untested").
- `scripts/61-unified-tables.py` TABLE_NOTES — the opi6 † and bz-vl †
  strings replaced. Current strings, verbatim. opi6 †: "ruff
  `lto-pgo` is blocked: the archived-era launches stalled in rustc
  codegen (six launches: four stalls, one external interruption,
  one coordinator drop; see results/arm64-incidents.md). The
  2026-12-05 re-investigation did not reproduce it on bz-vl under
  three constructions, including the archived flag shape; the
  aarch64 wedge axis is untested; see results/ruff-lto-pgo-hang.md."
  bz-vl †: "ruff `lto-pgo` and ruff `lto-pgo-bolt` stay
  blocked/condemned. The archived-era stall (three reproductions)
  did not reproduce on 2026-12-05 under three constructions,
  including the archived flag shape; lto-pgo-bolt keeps its
  separate archived-input basis; see results/ruff-lto-pgo-hang.md."
  Fragments re-emitted and re-spliced into README by the script's
  own `--insert-into` self-check.
- `results/arm64-incidents.md` — dated addendum appended (newest
  last): Correction A, the cross-host signature, the three clean
  reconstructions, the withdrawn "structural" attribution, the
  untested aarch64 wedge axis, blocked status retained.
- `results/pgo-bolt-x86.md` — dated superseding paragraph appended to
  the "ruff finding" section: the "fat-LTO-specific" isolation is
  withdrawn; the original paragraph is kept verbatim above it.

Places still carrying refuted wording, left in place without a
pointer:

- `README.md` ~line 508 — "ruff cannot complete any profile-use
  fat-LTO build" (era-tagged wording, kept verbatim).
- `results/pgo-relocs-research.md:114` — the per-crate-hang recipe
  wording, kept verbatim.

## Addendum — reproduction #4 in the real cell build (2026-12-05)

A user ruling on 2026-12-05 authorized one real-cell unblock
attempt: `scripts/build-variant.sh ruff lto-pgo` on bz-vl, under a
10 s process-table watcher. It reproduced the wedge. The run was
NATIVE (not containerized) and ran on the WARM pipeline target
`apps/ruff/target`, while the three clean §3 probes each used a
fresh scratch target (probe delta D-1); these are #4-vs-probe
evidence deltas and back the README footnote's 'native'. The repo
stayed at 44c96a3 (`phases.log`, orchestrator-start head);
`results/raw/` was untouched. Evidence lives on bz-vl under
`logs/ruff-unblock/`. The instrumented pass was healthy: it
finished in 5m 17s, the fat-LTO bin unit (profile-generate) peaked
at 3.20 GiB RSS and exited, and the output was NOT copied to
artifacts (`cargo-lto-pgo.log`; `SUMMARY.txt`,
peak_rss_kib=3353756). Training (`train[ruff-check]` ×5, cpus
12,15 — the ×5 line is printed in `cargo-lto-pgo.log`) plus the
profraw merge took 41 s (`phases.log`, training → use-start).

The use pass WEDGED. Its flags were the full cell shape — fat +
codegen-units=1 + profile-use + universal link flags
(`profiles/ruff/lto-pgo/build.info`; empty `ARTIFACT_SHA256` — the
cell never landed). The only live codegen rustc was `libcst_native`
at 99.9% CPU. Its RSS froze at 1,370,376 KiB from the etimes≈651 s
sample onward and never moved again. Killed at the 1800 s cap:
wall 1801 s, rc=143, and the ruff bin unit never started
(`watch-lto-pgo.log`, 495 samples; an awk over it finds no
`crate=ruff` `mode=use` row; `phases.log`, USE-CAP-EXPIRED
use_wall_s=1801; `TERMINATED`; `FAILED`; `SUMMARY.txt`). The
teardown evidence is the `kill_tree` code path (`orchestrate.sh`:
TERM then KILL over every descendant, then the root) plus
`phases.log` showing build-exited rc=143 in the same second as the
cap marker; no post-kill survivor sweep was logged, so survivor
absence is not a separately recorded fact.

The narrowing: the three §3 legs all consumed the recorded profile
(`profiles/ruff/app.profdata`, the Dec-04 D10 retrain). The real
cell consumed its OWN fresh profile, regenerated by this very
cell's instrumented pass — 69 fresh profraws under
`profiles/ruff/raw/` merged into `profiles/ruff/app.profdata`
(49,220,592 → 38,459,784 B; pre-attempt size as stamped in
`logs/lto-pgo-probe/p3-archived/SUMMARY.md`). The overwrite was in
place: the Dec-04 recorded profile — the three clean legs' input —
is gone, and its content is not preserved; the size provenance
remains at `logs/lto-pgo-probe/p3-archived/SUMMARY.md:137`; no
49,220,592-byte `*.profdata` exists under the repo
(find -xdev -size, 2026-12-05). The profile-content axis is
REOPENED; the protocol's dropped self-generated-profile leg was
dropped prematurely.

Working hypothesis — HYPOTHESIS, NOT VERIFIED: full profile binding
× codegen-units=1 whole-crate-as-one-module codegen = the wedge.
Consistent: binding at cgu 16 is fine (ruff `pgo` ratio 0.7657 —
`profiles/ruff/pgo/binding.pass`, R_BEST_RATIO=0.765685); a
non-binding profile at cgu 1 is fine (the §3 probes, 285 / 284 /
289 s). Stuck-crate attribution stays PROVISIONAL — archived-era
tails differed (§4); the fresh wedge's identity is `libcst_native`
(`watch-lto-pgo.log`).

Disposition: REMEDY (a) — keep the cell blocked† — was CHOSEN by
user ruling 2026-12-05; no re-attempt without a new coordinator
ruling. Remedies (d1) per-package codegen-units relaxation — its
§7 precondition (a live reproduction that names the crate) is now
met, because the wedge crate has a name: `libcst_native`; e.g.
`profile.release.package.libcst_native.codegen-units` via
`--config` — and (b′) diagnostic rebuild-for-cause under the
watcher harness stay DOCUMENTED OPEN for a hypothetical future
ruled batch, NOT scheduled. Gate-1 amendment SHELVED: the
provisional bz-vl-35 edit was reverted uncommitted the same day;
the patch text is archived in the batch planner state. Footnote
sync: the bz-vl † footnote (README x86_64 slot;
`scripts/61-unified-tables.py` TABLE_NOTES) was reworded to the
reproduction-#4 wording in this same wave, superseding §9's
'Current strings, verbatim' quote of that string.
