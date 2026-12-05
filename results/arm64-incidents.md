# arm64 (opi6) pipeline incident log

Attempt history for the arm64 benchmark phase, newest last. Machine anomalies
are counted per the two-strike rule (stop after two same-class machine
failures); deterministic build/config bugs are not strikes.

## 2026-12-01 16:46 MSK — mystery SIGTERM during ruff/pgo profile-use build (anomaly #1, machine-level)

`rustc` (ruff profile-use codegen) received SIGTERM mid-build.
Cargo exited 101. The run wrapper (`bash -ec`) aborted before writing the
MATRIX-EXIT marker, so the failure surfaced only as a vanished container.

- Exonerated by evidence: kernel OOM (sar: ~22 GB available, zero swap, no OOM
  kernel lines), docker daemon restart, `docker stop` (no kill events in
  `docker events`), systemd-oomd (no records), cron (the OrangePi
  log-truncation job fired at 16:45 but only truncates logs — it also explains
  the wtmp reset and the 5 MB journal vacuum that destroyed earlier evidence).
- Never root-caused. Possibilities left open: an external `pkill` from the
  bz-vl SSH session (would leave no local trace), or a transient SoC-level
  fault. Machine stayed up (uptime continuous >32 h).
- One of two consequences: the killed `rustc` was ruff/pgo's profile-use
  build; `cbuild` had already copied the **instrumented** intermediate
  (`-Cprofile-generate`) to `artifacts/ruff/pgo/ruff`, so the artifact tree
  kept a poisoned binary that the `exists → skip` resume logic then preserved.
  Root cause fixed 2026-12-02 (build-variant.sh skips the copy for
  instrumented passes; AGENTS.md gotcha). Closure: ruff/pgo was deleted,
  rebuilt (PGO-EXIT:0, 32.4 MB), re-benched Dec 2 12:33 MSK (30 runs,
  CV 0.19%, −23.3%), and its input was symbol-audited (0 `__llvm_profile`
  symbols).
## 2026-12-01 17:42 MSK — hardware watchdog reset of the whole board (anomaly #2, machine-level)

Kernel: `last hw reboot reason: 0x8 (CSU_SE WDT 2ND TIME-OUT)` (CIX SoC
security-engine watchdog). Container died uncleanly (exit 255, no marker —
PID 1 itself was killed by the reset). Post-reboot checks were clean
(84 GB disk, thermals 40–46 °C, no fs errors; the 42 dmesg error/fail lines
were boot-time device noise).

- Second consequence: ruff/lto-pgo's profile-use build was in flight and died
  with the board; its instrumented intermediate had already been copied, so
  `artifacts/ruff/lto-pgo/ruff` held a second poisoned binary.
- Strike count after this: 2/2 machine-level anomalies → a third one ends the
  phase (none occurred; the Phase-6 docker daemon wedge is ruled
  non-strike — monitoring-side only, no workload lost to it).
## 2026-12-01 ~19:45 MSK — typst/baseline: openssl-sys probe fails (config bug, not a strike)

`OpenSSL library directory does not exist: ["/usr/lib/x86_64-linux-gnu"]` —
`env.sh` hardcoded the x86 multiarch path, and the pinned image lacked
`libssl-dev` (only the runtime lib). Fix: `env.sh` derives the multiarch lib
dir from `uname -m`; `libssl-dev` 3.5.9 + `pkg-config` baked into image tag
`rust-research-env:aarch64-v1.1` (docker commit; `docker/Dockerfile` updated
to match).
## 2026-12-01 ~20:15 MSK — typst/bolt + typst/lto-pgo-bolt: ld.lld rejects --strip-all + --emit-relocs (config bug, not a strike)

typst upstream ships `[profile.release.package."typst-cli"] strip = true`.
The x86 study had removed it in its `apps/` clone; the arm64 clone had not.
Per-package overrides beat `CARGO_PROFILE_RELEASE_STRIP=none`, so only the
BOLT cells (which add `--emit-relocs`) failed. Fix: manifest edit + comment
(see README Caveats). Diagnosis had been delayed twice because `cbuild`
piped cargo through `tail -n 3`; build-variant.sh now captures the full log
per cell and dumps the last 40 lines on failure.
## 2026-12-01 22:45 MSK → 2026-12-02 — ruff/lto-pgo profile-use fat-LTO link stalls, then times out (blocked cell, not a strike)

First attempt (inside the matrix container) stalled in the final fat-LTO link
for >3h49m (single-core CPU, frozen RSS, no log progress) and was killed.
Two coordinator relaunches: attempt #2 was externally interrupted (container
restart, no marker); attempt #3 ran with `timeout 10800` and hit the limit
(exit 124). `ruff/lto-pgo` is recorded as **blocked on arm64**: no plausible
path to a 30-run measurement. The stale instrumented artifact was deleted
(poison guard). 29/30 cells shipped.

Note the contrast, now resolved: ruff **lto-pgo-bolt**'s input build — the
same flag set plus `--emit-relocs` and `strip=none` — completed normally
earlier the same evening (its link did not stall because `-Cprofile-use`
never bound in that build shape — the Phase-6 root cause below — so there
was no pgo-class fat-LTO link to perform). That input failed the codegen
audit for the separate reason recorded in the final entry.
## 2026-12-02 12:50 MSK — perf-stat counters refine the lto-pgo-bolt ‡ audit (no strike)

The `embed-bitcode` incident above was verified at counter level
(`results/perf-stat-analysis.md`, `results/raw-perf/*.csv`): the three ‡
bolt inputs execute plain-LTO-class instruction counts (tokei: 68.06 G ≈
lto 68.00 G) with **no PGO-class instruction reduction** (pgo 49.41 G,
lto-pgo 58.37 G). The README's "PGO applied" reads as: flag present in the
build line; profile-guided *codegen benefit* absent — PGO's wins here come
from LTO-stage inlining. BOLT's layout work is confirmed real (icache-miss/
1K −19%, iTLB-miss/1K −59% vs lto-pgo) but cannot offset +16.6% executed
instructions. Honest cell label (superseded by the Phase-6 entry below,
which corrects the bitcode-based mechanism): within-crate-LTO +
PGO-flag + BOLT.
## 2026-12-02 — lto-pgo-bolt input-codegen audit: 3 of 4 inputs did not carry LTO+PGO

Pre-commit `.text` fingerprint audit (`.bolt.org.text` in a BOLT output is
the input's `.text` byte-exact):

| app | lto-pgo-bolt input .text | expected (lto-pgo .text) | verdict |
|---|---|---|---|
| ripgrep | 2,057,360 | 2,057,360 | **valid** |
| ruff | 17,933,360 | ~15.2–15.7 MB (pgo/lto class) | **invalid** — above baseline |
| tokei | 1,993,124 | 1,798,512 | **invalid** — pgo-class (1,996,644), LTO missing |
| typst | 21,833,016 | 16,502,912 | **invalid** — above baseline, matches the x86 invalid-artifact signature |

(The table's "LTO?" column is a static-`.text`-size inference; the Phase-6
section below re-verdicts it with runtime instruction counts — same
conclusion, corrected mechanism.)

### Root-cause investigation (tokei as the control app; all builds byte-reproducible)

| # | config (all: `CARGO_PROFILE_RELEASE_LTO=fat`, CUG=1) | .text | LTO? |
|---|---|---|---|
| 1 | fat only | 1,945,176 | yes (= matrix `lto` cell) |
| 2 | fat + STRIP=none | 1,940,760 | yes |
| 3 | fat + STRIP=none + relocs | 1,940,760 | yes |
| 4 | fat + use | 1,993,124 | **no** |
| 5 | fat + STRIP=none + relocs + use (= the cell input build) | 1,993,124 | **no** |
| 6 | generate→use sequence, clean target, no relocs/strip | 1,798,512 | **yes** (= Dec-1 `lto-pgo` cell) |
| 7 | primer: relocs+generate → relocs+use, no strip | 1,986,476 | no |
| 8 | as 7, with STRIP=none | 1,986,476 | no |
| 9 | as 5 + `-Cembed-bitcode=yes` | 1,993,124 | no |

Findings:

- `-Cprofile-use` in RUSTFLAGS makes cargo compile dependency rlibs with
  `-C embed-bitcode=no` (confirmed via `cargo build -v`). The bin crate still
  receives `-C lto=fat`, so fat-LTO runs over the bin crate alone; the result
  is pgo-class codegen (`.text` ≈ the `pgo` cell) with profile-use applied.
- A generate→use sequence in the same target restores true fat-LTO **only
  when the two builds carry no other RUSTFLAGS flags** (row 6). Adding
  `--emit-relocs` to both steps breaks the restoration (rows 7–8) — the
  reuse mechanism does not tolerate the extra link flag, and BOLT requires
  it. `-Cembed-bitcode=yes` is overridden by cargo's own decision (row 9).
- The Dec-1 `lto-pgo` cells are valid because their profile-use build
  directly followed their own generate build (row-6 shape). The
  `lto-pgo-bolt` input builds had no such predecessor: under `40-build-all.sh`
  ordering the `bolt` cell (non-LTO, no bitcode) runs between `lto-pgo` and
  `lto-pgo-bolt`, so the input build's most recent fingerprint-matching
  dependency rlibs came from a non-LTO build. Why ripgrep's input escaped is
  not established (its `bolt` cell also intervenes); "fingerprint-matching
  rlib reuse" below is our working hypothesis, not a verified mechanism —
  cargo does hash RUSTFLAGS into `-C metadata`, and the `cargo build -v`
  capture only shows the resulting embed-bitcode decisions, not the reuse
  bookkeeping. Why x86's inputs matched byte-exact under the same script is
  likewise unestablished from opi6; host-dependent cargo behavior is the
  recorded hypothesis.
- Refuted along the way: stale target-dir contamination (a clean target
  reproduces the same binary byte-exact); a cargo-version difference between
  hosts (both 1.100.1); tool shadowing via PATH (none); an x86-derived
  profile (all four `app.profdata` regenerated on opi6 from pinned arm64
  training — mtimes match their cells' merges).

### Disposition

- Root cause is a cargo/rustc (1.100.1 / 1.94.1-dev aarch64) interaction;
  no remediation that preserves `--emit-relocs` was found within the
  investigation budget (nine controlled builds; Phase 6 added five more,
  runtime-verified — see the Phase-6 entry below). Hard stop per the
  two-strikes-equivalent rule for fix loops.
- ripgrep `lto-pgo-bolt` is audit-valid and stands as a true full-stack cell.
  ruff/tokei/typst `lto-pgo-bolt` cells were shipped as measured with their
  `-Cprofile-use` having no runtime effect (lto-class executed instructions,
  pgo-class `.text`) — **fat-LTO + BOLT without effective PGO, not
  LTO+PGO+BOLT** (README arm64 table, footnote ‡); their inputs are
  deterministic (tokei reproduced byte-exact across a clean target rebuild),
  so the measurements were internally consistent.
  **Superseded (Phase 6-R)**: tokei and typst were rebuilt with the primer
  recipe and are now true full-stack cells (−20.2% / −17.7%); ruff's ‡ cell
  keeps the archived pre-fix measurement (see the Phase 6-R entry below).
  The "PGO+BOLT" label here and the "bitcode absent" mechanism in the audit
  above are kept for attempt history per the refuted-theory rule.
- The `.text` fingerprint audit is a standing pre-commit step for every BOLT
  cell (AGENTS.md gotcha), per the x86 "typst incident" precedent.
## 2026-12-02 (Phase 6) — fix attempts for the ‡ inputs: all refuted; mechanism corrected

Phase 6 attempted to repair the three invalid `lto-pgo-bolt` inputs.
First action: re-analyze the Phase-5 verbose capture. The original
classification ("91 units with embed-bitcode=no") was a **parse bug** —
units carrying both cargo's `-Cembed-bitcode=no` and the user's trailing
`-Cembed-bitcode=yes` (last wins) had been bucketed as "no". Reparsed: zero
`no-only` units; all 66 target lib deps carried embedded bitcode. **The
bitcode-absence hypothesis is refuted** — the earlier embed-bitcode fix
attempts were aimed at a non-mechanism.

Ten further controlled builds (six distinct flag configurations, each on a
fresh target, plus a runtime-verification rerun; verdicts by `.text` class
and by runtime instruction counts on the host vendor perf):

- `-Cembed-bitcode=yes` (RUSTFLAGS), manifest `lto="fat"` via `--config`,
  target-scoped rustflags via `--config` (with/without embed flag), and
  `-Clto=fat` moved into RUSTFLAGS: all fail. The last produces a hard
  rustc error on host units (`embed-bitcode=no and -C lto are
  incompatible`) because cargo emits its `no` before RUSTFLAGS regardless.
- `cargo rustc` final-crate-only flags: refuted on arrival (deps must carry
  bitcode for cross-crate LTO).
- Runtime verification (host perf, CPUs 6,7): a fresh-target fat+use build
  with any flag channel executes **68.00 G instructions — lto-class**, not
  pgo-class (49–58 G), matching the matrix ‡ inputs (68.06 G).
  `-Cprofile-use` loads without warnings but has **no runtime effect** in
  one-shot fat-LTO builds on this toolchain.
  (Phase-6-R supersede note: the tokei/typst part of this finding is
  historical — the primer recipe now produces pgo-class binaries for both,
  58.16 G / 17.76 G; only ruff remains in this regime, via a codegen hang
  instead of inert binding.)

**Corrected mechanism**: cargo 1.100.1 applies `-Cprofile-use` silently but
inertly to fresh-compiled dependencies in fat-LTO builds; `profile-use`
only produces its documented effect through the generate→use
fingerprint-reuse path (the cell sequence), which cannot carry
`--emit-relocs` (BOLT requirement). Valid inputs are unobtainable via
`cargo build` here; the arm64 `lto-pgo-bolt` cells stand as measured
(PGO+BOLT-class), labeled ‡. Records: `results/perf-stat-analysis.md`
(Phase-6 section, runtime numbers). Upstream-worthy: a minimal repro is
tokei + `-Cprofile-use` in RUSTFLAGS + `-C lto=fat` via profile env on
aarch64.

**Superseded (Phase 6-R)**: the coordinator's probe project found the
working primer recipe — a generate build with NO other RUSTFLAGS flags,
then the relocs-carrying use build (`--emit-relocs` is link-only and rides
the use pass; carrying it in the generate pass was M1's design flaw).
tokei and typst `lto-pgo-bolt` were rebuilt with it and are now true
full-stack cells (−20.2% / −17.7%, runtime-verified pgo-class); only ruff
remains blocked (its use pass hangs in per-crate codegen with
`profile-use` active — see the Phase 6-R entry below).
## 2026-12-02 (Phase 6) — ruff/lto-pgo fourth launch, third stall: hangs in rustc codegen, permanently blocked

Phase 6 retried ruff/lto-pgo on an isolated **fresh** target (prior stalls
had happened in warm/contaminated targets — target state was the last
untested variable), `timeout 10800` guard. Outcome: the cargo log's last
three `Compiling` lines (`ty_module_resolver`, `ruff_python_formatter`,
`tikv-jemallocator`) are byte-identical at +16 min and at +3 h — **zero
progress for 2h44m**, exit 124 at the guard. Launch ledger: (1) Dec-1 warm
target, >3h49m stall, killed; (2) coordinator relaunch, interrupted
externally by a container restart; (3) same container's third run on the
warm target, `timeout 10800`, exit 124 at 12:31; (4) this Phase-6 launch on
an isolated fresh target, exit 124 at the 3 h guard — three stalls (1, 3,
4) and one external interruption (2). The
hang is intrinsic: **rustc 1.94.1-dev aarch64 hangs compiling specific ruff
crates while `-Cprofile-use` is active** — the same `profile-use` pathology
family as the ‡ input builds (where it is silently inert instead of
hanging). ruff/lto-pgo stays permanently blocked; the matrix stands at
29/30. Separately, the docker daemon wedged (~18:55, `docker ps` hung
>120 s) and self-recovered — monitoring-side only, no workload lost to it.
(Note: the tokei `lto-pgo-bolt` artifact's `.text` reads 3,922.0 KB in the
current CSV vs 3,921.7 KB in the Dec-1 CSV — the artifact was re-BOLTed by
the clean-target rebuild after its timing run; the perf study measured the
replacement, consistent with the +1.2 vs +1.0 cross-check.)
## 2026-12-02 (Phase 6-R) — primer recipe validated at scale; tokei + typst ‡ cells fixed; ruff structural

The coordinator's probe project found the working recipe (B8 in
`results/pgo-relocs-research.md`): a **primer generate build** (fat-LTO,
STRIP=none, `--emit-relocs` NOT carried — relocs in the generate pass were
M1's design flaw) followed by the real input build (fat-LTO, STRIP=none,
relocs, `-Cprofile-use=primer.profdata`) re-enables profile binding.
`build-variant.sh` implements it for aarch64 `lto-pgo-bolt` (primer build →
primer training via `train.sh` → merge to `primer.profdata` → input build).

Production verdicts (fingerprint + runtime gates before acceptance):

| app | input .text | runtime instr (input) | runtime instr (BOLT output) | verdict |
|---|---|---|---|---|
| tokei | 1,802,488 (lto-pgo class +0.2%) | 58.23–58.25 G (pgo-class; lto-pgo cell 58.37 G) | 58.16 G | **fixed** |
| typst | 16,496,824 (lto-pgo class −0.04%) | 17.77–17.80 G (pgo-class; lto-pgo cell 17.31 G) | 17.76 G | **fixed** |
| ruff | — (killed per directive) | — | — | **structural hang** |

- tokei/typst rebuilt end-to-end (exit 0), re-benched (30 runs, CV ≤ 0.56%):
  tokei **−20.2%** (was +1.0%‡ — the full-stack anomaly is gone; matches
  lto-pgo −20.3%), typst **−17.7%** (was −7.8%‡; lto-pgo −18.5%).
- ruff: primer sequence ran (generate → training → merge → use pass), then
  the use pass froze at 21:01:19 on the same three-crate signature as every
  prior stall (`ruff_python_formatter`, `tikv-jemallocator` — the hang is
  per-crate codegen with `-Cprofile-use` active, which the primer cannot
  bypass). Killed on directive (~21:05, 4th launch, 3rd stall + 1
  signature-identical hang); poison-guarded; **structural for ruff**.
- ruff `lto-pgo-bolt` measurement: the pre-fix (‡) raw JSON had been purged
  and `results/raw/` is gitignored, so the row is **archived** in the
  report pipeline (`ARCHIVED_ROWS` in `scripts/60-report.py`, values
  verbatim from commit a8e27ad, disclosed in summary.md) — the published
  −10.7% stands with the corrected caveat.
- Matrix state: **28 live cells re-measured + 1 archived row = 29/30
  cells shipped** — the archived ruff
  `lto-pgo-bolt` row restores that cell's number (pre-fix binary), and ruff
  `lto-pgo` (†) remains the single unmeasured cell, both structural on this
  toolchain.
## 2026-12-02 23:45 MSK — ruff/lto-pgo fifth launch (final per the stop rule): identical stall, cell stays blocked

Attempt #5 (launched 2026-12-02 23:45:14 MSK) was the one construction
never tried for ruff: the conventional
cell recipe as a **single-shot use pass on a fresh isolated target**
(`rm -rf apps/ruff/target`, container-internal
`CARGO_TARGET_DIR=/tmp/t-ruff-a5`), fat-LTO + CGU=1 +
`-Cprofile-use`, `timeout 10800` guard, image
`rust-research-env:aarch64-v1.2` (a mirror of `build-variant.sh`'s lto-pgo
use pass; the script was not modified). The branch was decided by probe
A3-final-only's INERT verdict (final-crate-only application refuted;
`results/pgo-relocs-research.md`), which left the conventional construction
as the last untried shape.

Recorded deviation: the profile was **reused**, not regenerated —
`profiles/ruff/app.profdata` is the launch-4 generate-pass merge from this
machine, same toolchain, train = test. This spends the 3 h box on the stall
site instead of on a generate pass whose outcome would be identical. A first
launcher invocation died in 1 s on a docker-run argument-quoting bug before
any compile started (tooling, not counted as a launch; log line
`A5 docker/cargo exit: 1 at 20:44:21Z`, i.e. 23:44:21 MSK).

Outcome: identical stall. Cargo compiled 325 dependency/crate lines, then
froze in late per-crate codegen — the log's last `Compiling` lines at the
kill are the same three-crate signature as launches 3–4
(`ty_module_resolver`, `ruff_python_formatter`, `tikv-jemallocator`;
launch 4's freeze was verified zero-progress at +16 min and +3 h). Exit 124
at exactly the 3 h guard (02:45:16 MSK, 2026-12-03). Poison guard
confirmed: nothing
exists at `artifacts/ruff/lto-pgo`.

Launch ledger: five launches — four stalls (1, 3, 4, 5) and one external
interruption (2). This was the final attempt per the stop rule. A
fresh-target single-shot use pass is now also excluded: the fresh-deps
inert-binding defect (Phase 6) and the codegen hang (this entry) are the
same `profile-use` pathology family, and ruff hits the hang on every
recipe shape tried. ruff `lto-pgo` stays permanently blocked on
rustc 1.94.1-dev aarch64. Log: `logs/cargo-ruff-lto-pgo-attempt5.log`
(markers `logs/A5-STARTED`, `logs/A5-EXIT-124`).
## 2026-12-03 10:02 MSK — ruff/lto-pgo sixth launch (final attempt): dropped by coordinator while in flight; ledger closed, 29/30 stands

Attempt #6 (launched 2026-12-03 08:08:21 MSK) ran under the
extended-resources directive. It was a coordinator-directed exception
to the #5 stop rule, not a stall-based retry. The recipe was attempt
#5's conventional single-shot use pass on a fresh isolated target
(container-internal `CARGO_TARGET_DIR=/tmp/t-ruff-a6`), fat-LTO
+ CGU=1 + `-Cprofile-use`, with two changes: `timeout 21600`
(6 h) and `CARGO_BUILD_JOBS=16` on the 12-core box (directed,
mild oversubscription). The profile was reused again —
`profiles/ruff/app.profdata`, the launch-4 generate-pass merge, same
toolchain, train = test.

The coordinator dropped the attempt while it was in flight. The 6 h
timeout never fired — the drop came first. Extended wall time (6 h
timeout) + `CARGO_BUILD_JOBS=16` did not reach a conclusion.

Evidence at the drop (kill at 10:02:02 MSK; launch-to-kill 1 h 53 min):
the cargo log held 325 `Compiling` lines. The last crate line was
`pyproject-toml v0.13.5`. The log had stopped growing at 08:09:52 MSK.
The attempt-#5 signature crates (`ty_module_resolver`,
`ruff_python_formatter`, `tikv-jemallocator`) appeared as open
`Compiling` lines. No stall determination was made before the drop —
the attempt was terminated in flight, before that process ran. No gates
were reached. No binary was produced. Poison guard confirmed: nothing
exists at `artifacts/ruff/lto-pgo`.

Post-drop evidence (the build agent's exit report): the cargo log froze
91 s after launch at 325 `Compiling` lines — the same count as attempt
#5 — and showed zero progress for the final 1 h 52 m. Over the 1 h 53 m
41 s launch-to-kill window the container consumed 2 h 08 m 25 s of CPU
(≈1.13 cores average). The 16 jobs ran in parallel for only the first
91 s, so the frozen remainder is single-rustc-spin class (≈1 core), not
an idle wait — the same class as stalls 1, 3, 4 and 5 (single-core CPU,
no log progress). The drop preempted the formal stall-determination
process, so launch 6 is not re-counted as a stall in the ledger. The
objective freeze and spin evidence places it in the same pathology
family. The last three `Compiling` lines were `ty_site_packages`,
`ruff_python_formatter`, `pyproject-toml` — not byte-identical to
attempt #5's tail (`ty_module_resolver`, `ruff_python_formatter`,
`tikv-jemallocator`). The differing tail is attributable to the 16-way
job count reordering tail emissions; `ruff_python_formatter` is the
common element of both tails. The extended resources did not move the
freeze point.

Launch ledger: SIX launches total — four stalls (1, 3, 4, 5) + one
external interruption (2) + one coordinator-directed drop (6). The ledger
is CLOSED permanently. ruff `lto-pgo` final: blocked, cell skipped by
directive. The opi6 final dataset stands at 28 live cells + 1 archived
row = 29/30 shipped. Log:
`logs/cargo-ruff-lto-pgo-attempt6.log` (markers `logs/A6-STARTED`,
`logs/A6-EXIT-DROPPED`) (`logs/A6-EXIT-DROPPED` is a hand-written marker
— the launcher died with the container, so the log carries no exit line;
launcher scripts `logs/a6-launch.sh` + `logs/a6-inner.sh`).

## 2026-12-03 (PB3, the build-campaign task — opi6 pgo-bolt track) — ruff/pgo-bolt: completed, no hang

The `pgo-bolt` build campaign (primer generate→use minus all LTO flags;
decision of record in the PB-family addendum of
`results/pgo-relocs-research.md`) ran 2026-12-03 10:56:08–12:26:57 UTC,
exclusive, tokei-first, ruff last under the structural playbook (kill on
signature, no retry on signature). Outcome: **ruff/pgo-bolt COMPLETED in
~43 min on the first launch — zero stalls, zero retries**, no poison guard
needed.

The use pass (manifest fat-LTO + CGU=16 + `-Cprofile-use` + relocs) built
normally. This narrows the known hang universe: the hang requires fat-LTO +
**pipeline-injected** CGU=1 + `-Cprofile-use` together (the `lto-pgo` shape —
attempts 5–6 logs above). Manifest-level fat-LTO (ruff, CGU=16) with
profile-use does not hang.

Gates (all green): input .text 15,984,656 (+2.5% vs the `pgo` cell; vs `lto`
15,748,528; not the baseline 17,018,832 class); runtime instr 83.2953 G
(pgo) → 83.2729 G (input, −0.03%) → 82.9676 G (BOLT output, −0.37%) —
pgo-class throughout; `ruff check` smoke PASS; BOLT output `.bolt.org.text`
size-exact vs input. Provenance: all ruff cells inherit app-level fat-LTO
from the upstream manifest (`[profile.release] lto = "fat"`, CGU=16); the
pipeline injects no LTO into `pgo-bolt`, so it shares the `pgo` cell's
codegen universe (benched −24.14% vs baseline, −1.05% vs pgo; PB4, the
bench-pass task).

Matrix state after the PB4 bench pass: 35 cells (5 scenarios × 7 variants):
33 live + 1 archived (ruff `lto-pgo-bolt` ‡) + 1 blocked — 34 measured
rows in `results.csv`; `ruff/lto-pgo` remains the single blocked cell
(ledger above, closed at six launches). The "29/30 shipped" statements in
the earlier entries described the 6-variant matrix and stand as history.
Bench log: `logs/pb4-bench-123023.log`; counter CSVs
`results/raw-perf/perf-stat-ruff-ruff-check-{pgo-bolt,pgo-bolt-src}.csv`.

## 2026-12-05 (bz-vl protocol) — the lto-pgo stall re-investigated: log-tail misattribution corrected; bz-vl stalls contingent; opi6 verdict untested

A three-leg protocol on bz-vl rebuilt the ruff `lto-pgo` cell three
times on 2026-12-05 under a process-table watcher. All three legs
exited 0: the unified shape natively (285 s), the unified shape
containerized (284 s), and the archived flag shape replayed on a
fresh scratch target with the D10-retrain profile (289 s). Records:
`logs/lto-pgo-probe/` on bz-vl. Full record:
`results/ruff-lto-pgo-hang.md`.

Correction A — log-tail misattribution: cargo `Compiling` lines are
per-package START markers, not completion markers. The "last three
`Compiling` lines" quoted for attempts 1–6 above were open STARTS,
not the stall site. The ruff bin crate — the graph's only true
fat-LTO unit — never started in the observed hangs: opi6 attempt 6
(process-level evidence), the bz-vl frozen logs, and the docker-top
spins; opi6 attempts 1, 3–5 carry log-tail and single-core evidence
only. The spinner was one
started-but-unfinished dependency crate. Reading a cargo log tail as
the stall position was wrong; the discriminator is the process table
(RSS trend + crate identity + no-exit), not the log.

The bz-vl reproductions freeze deterministically with `pyproject-toml
v0.13.5` last-started: two frozen-log reproductions (mtime == ctime,
326/331 `Compiling` lines) and one session-noted reproduction. On
opi6 only attempt 6 — the coordinator drop, not a counted stall
(frozen 91 s after launch, 325 lines) — shows that tail; the
confirmed opi6 stalls (attempts 4–5) freeze with a different
three-crate tail (`ty_module_resolver`, `ruff_python_formatter`,
`tikv-jemallocator`). `ruff_python_formatter` is the common element
across the tails. `results/container-x86-parity.md` (bz-vl-local
record) finding (c) adds docker-top evidence: 100%-single-core rustc
codegen spins, one ~3 h 45 m, rc=124/137.

The bz-vl stalls were real but contingent on unrecoverable
archived-era state (warm-target fingerprint state, the pre-D10
archived profile content, image vintage). They are not structural
on x86_64 and not container-coupled. On opi6 the contingency set is
less pinned: attempts 5–6 ran on fresh isolated targets, and the
aarch64 stage1 toolchain itself is the untested wedge candidate.
The blanket "structural" attribution carried by the entries above
is withdrawn on bz-vl evidence; the opi6 aarch64 verdict is
downgraded to untested (opi6 builds were out of scope for that
batch).

Status unchanged: ruff `lto-pgo` stays blocked. The launch ledger
stays closed. Nothing in this entry reopens the cell.
