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
  rebuilt (PGO-EXIT:0, 32.4 MB), re-benched Dec 2 09:33 MSK (30 runs,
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
  phase (none occurred).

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
earlier the same evening (its link did not stall because, per the audit
below, cross-crate fat-LTO was absent from it: a much smaller link). That
input failed the codegen audit for the separate reason recorded in the final
entry.

## 2026-12-02 — lto-pgo-bolt input-codegen audit: 3 of 4 inputs did not carry LTO+PGO

Pre-commit `.text` fingerprint audit (`.bolt.org.text` in a BOLT output is
the input's `.text` byte-exact):

| app | lto-pgo-bolt input .text | expected (lto-pgo .text) | verdict |
|---|---|---|---|
| ripgrep | 2,057,360 | 2,057,360 | **valid** |
| ruff | 17,933,360 | ~15.2–15.7 MB (pgo/lto class) | **invalid** — above baseline |
| tokei | 1,993,124 | 1,798,512 | **invalid** — pgo-class (1,996,644), LTO missing |
| typst | 21,833,016 | 16,502,912 | **invalid** — above baseline, matches the x86 invalid-artifact signature |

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
  investigation budget (nine controlled builds). Hard stop per the
  two-strikes-equivalent rule for fix loops.
- ripgrep `lto-pgo-bolt` is audit-valid and stands as a true full-stack cell.
  ruff/tokei/typst `lto-pgo-bolt` cells are shipped as measured but are
  **PGO+BOLT, not LTO+PGO+BOLT** (README arm64 table, footnote ‡); their
  inputs are deterministic (tokei reproduced byte-exact across a clean
  target rebuild), so the measurements are internally consistent.
- The `.text` fingerprint audit is a standing pre-commit step for every BOLT
  cell (AGENTS.md gotcha), per the x86 "typst incident" precedent.

## 2026-12-02 12:50 MSK — perf-stat counters refine the lto-pgo-bolt ‡ audit (no strike)

The `embed-bitcode` incident above was verified at counter level
(`results/perf-stat-analysis.md`, `results/raw-perf/*.csv`): the three ‡
bolt inputs execute plain-LTO-class instruction counts (tokei: 68.06 G ≈
lto 68.00 G) with **no PGO-class instruction reduction** (pgo 49.41 G,
lto-pgo 58.37 G). The README's "PGO applied" reads as: flag present in the
build line; profile-guided *codegen benefit* absent — PGO's wins here come
from LTO-stage inlining, which needs the bitcode cargo declines to embed.
BOLT's layout work is confirmed real (icache-miss/1K −19%, iTLB-miss/1K −59%
vs lto-pgo) but cannot offset +16.6% executed instructions. Honest cell
label: within-crate-LTO + PGO-flag + BOLT.
