# AGENTS.md

Research pipeline measuring LTO / PGO / BOLT on four real Rust apps (ripgrep,
ruff, tokei, typst) with a from-source toolchain (LLVM 21.1.8 + rustc 1.94.1).
`README.md` is the authoritative methodology + results record — read it before
touching build or bench scripts. Investigation records live in `results/*.md`.

## What git actually tracks

Git tracks only `scripts/`, `README.md`, `docker/`, `AGENTS.md`, `.gitignore`,
and selected `results/*`
files. These top-level dirs are **gitignored** build trees / pinned external
clones / container runtime state — never edit or commit them as repo content:

- `llvm/` (src/build/install), `rust/` (rust-lang/rust checkout + build)
- `apps/` (shallow clones at pinned release tags), `corpora/` (linux-6.12,
  cpython, typst-doc)
- `artifacts/`, `profiles/`, `logs/`
- `.container-rustup/`, `.container-cargo-registry/`, `.container-tools/`,
  `.container-tools-target/` (persistent container state)
- Never add huge or binary files to git history — toolchains, build trees,
  libraries (`*.so`, `*.a`, `*.rlib`, `*.rmeta`), disassembly dumps, perf
  data, cores, or any blob above ~1 MB — unless the user explicitly
  requests it. Build output belongs in the gitignored trees; bulk evidence
  dumps stay on disk untracked or in external archives. (2026-12-04:
  history rewritten with git-filter-repo to purge `.container-rustup/`,
  `llvm/`, and `results/pgo-probe/*.disasm` — `.git` 215 MB → 1.1 MB.
  Full pre-rewrite history bundle:
  `~/rust-research-opi6-history.bundle`. Commit hashes cited in
  `results/*.md` pre-date the rewrite.)

App sources under `apps/` are upstream clones; deliberate manifest edits
(e.g. typst `strip = true` removed for `--emit-relocs`) are documented in
README Caveats, not committed.

## Pipeline

Numbered scripts run in order — each stage depends on the previous:
`10-build-llvm.sh` (~25–45 min) → `20-build-rustc.sh` (~40–90 min) →
`30-fetch-apps.sh` → `40-build-all.sh` → `50-bench.sh` → `python3 60-report.py`.

- Every script sources `scripts/env.sh`; run them by path from anywhere.
- Re-runs are resumable by design: `40` skips variants whose
  `artifacts/<app>/<variant>/<bin>` exists **and** passes the cheap
  `85-artifact-gate.sh` re-check (BOLT cells additionally require the
  recorded `PARENT_SHA256` to match the current parent artifact —
  stale-child protection); delete `artifacts/<app>/<variant>` to force a
  rebuild. `50` skips existing `results/raw/*.json` (delete to
  re-measure) and refuses pgo/lto-pgo cells without a fresh `binding.pass`
  and BOLT cells without a fresh `parity.pass` (stamp sha256 must match
  the artifact). `RUNS`/`WARMUP` override bench defaults (30/2).
- Single rebuild: `scripts/build-variant.sh <app> <variant>` with variants
  `baseline|lto|pgo|pgo-bolt|lto-pgo|bolt|lto-pgo-bolt`.
- The app/scenario registry is two files: `scripts/apps.conf`
  (`name:binary:scenarios`) + `scripts/scenarios.sh` (`cwd|cores|command`
  templates using `$BIN`, expanded by the caller because hyperfine 2.0 execs
  commands without a shell). `train.sh` reuses the same scenarios for PGO/BOLT
  training.

## Hosts and environments

- README results are from `bz-vl` (x86_64, i7-13700). The current host `opi6`
  is **aarch64**; target triple is derived from `uname -m` in `env.sh`, so
  x86_64 assumptions (e.g. bz-vl's P-core pinning: the native era pinned
  `taskset 0-7` for multithreaded scenarios and `0,2,4,6,8,10,12,14` for
  strict single-thread ones; the corrected methodology pins benches to the
  dedicated `12,15` pair) do not transfer.
- opi6 is hybrid big.LITTLE: the only comparable quiet unit is the
  Cortex-A720 pair = CPUs `6,7` (`env.sh`'s aarch64 default; `scenarios.sh`
  applies it per scenario).
  Do not widen pinning across CPU clusters — widths cross frequency bins and
  are not comparable (see `79-scaling-sweep-arm64.sh`).
- App builds bypass rustup: `build-variant.sh` calls the stage1 rustc directly
  via `RUSTC=$RUST_SRC/build/$TRIPLE/stage1/bin/rustc`. Compile-time benches
  (`70-compile-bench.sh`) run the rustc-self-opt study harness: `research2-*`
  rustup toolchains (`research2-rs-base` / `-rs-pgo` / `-rs-thin-lto-pgo`;
  both BOLT toolchains absent — blocked cells), registered in the persistent
  container rustup home `.container-rustup/`.
- rustc-self-opt study: `25-build-rustc-pgo.sh` (MODE=base|pgo|thin bootstrap
  flow), `26-bolt-rustc.sh` (parent-arg BOLT), `70`/`71` bench/report
  harness, gates `88`/`89`/`90` + `rustc-self-opt-lib.sh`; study dir
  `results/raw-perf/rustc-self-opt-2026-12/` ONLY (never `results/raw/`);
  compile-bench legs deliberately UNPINNED per RS-A5 (do not pin them);
  BOLT cells blocked on x86_64 (nondeterministic corruption — study
  record); arm64 Phase B deferred.
- aarch64 work runs containerized: `scripts/docker-run.sh <cmd...>` (image
  `rust-research-env:aarch64-v1.1` = pinned-digest base + `libssl-dev` +
  `pkg-config` for typst's openssl-sys; `docker/Dockerfile` documents the
  recipe; override with `IMAGE=`; repo mounted at `/work`, so
  `RSEARCH_ROOT=/work` there). `hyperfine` 2.0.0 (aarch64) lives at
  `.container-tools/bin/hyperfine` (gitignored); `env.sh` puts it on PATH
  when no system hyperfine exists. `perf stat` work uses
  `rust-research-env:aarch64-v1.2` (= v1.1 + vendor kernel-matched perf,
  `--security-opt seccomp=unconfined`).

## Hard-won gotchas (full records: README, `results/segv-investigation.md`)

- CMake cache-skip: rebuilding LLVM with changed flags can silently no-op.
  `10-build-llvm.sh` always reconfigures for exactly this reason — keep that
  when editing it, and verify reconfiguration after flag changes.
- BOLT on `librustc_driver` (`26-bolt-rustc.sh`): needs swap enabled
  (instrumentation peak ~25 GB RSS); `objcopy --strip-debug
  --keep-file-symbols` avoids the debuginfo OOM; jemalloc `LD_PRELOAD` applies
  only to the `llvm-bolt` process. BOLT rewrite of this driver is
  nondeterministically unreliable — validate **every** output (`--version` +
  a training run) before timing or shipping it.
- Detecting a silently missing-PGO build: `perf stat` instruction count ≈
  baseline while `.text` stays large (the typst incident). Verify BOLT input
  binaries carry the intended codegen (`.text` fingerprint comparison).
- typst must link with `-fuse-ld=lld` (ld.bfd OOMs with `--emit-relocs`);
  superseded 2026-12-04 — see the standing-rule bullet below (all apps
  link with the from-source `ld.lld` now).
- rustc bootstrap quirks: `profile-generate` only applies at **stage 2**;
  `[target.<triple>] rustflags` **shadows** `[rust] rustflags`.
  (Superseded 2026-12-04: the old claim "on aarch64, `--emit-relocs` is
  dropped from PGO instrument/use builds" no longer holds — the unified
  build generation links every artifact with the from-source `ld.lld`
  pinned by `-B`, and `85-artifact-gate.sh` asserts `.rela.text` on every
  landing. `-Wa,--emit-relocs` remains invalid for GNU as.)
- Instrumented (`-Cprofile-generate`) app builds must never be copied to the
  artifact dir — a crash later in the cell would leave an instrumented binary
  that `40-build-all.sh` skips and `50-bench.sh` times as if it were the real
  build (the Dec-2026 ruff incident on opi6). `build-variant.sh` cbuild now
  skips the copy for instrumented passes.
- BOLT cells inherit their input's codegen: verify every `lto-pgo-bolt` input
  carries the intended codegen (`.text` fingerprint: `.bolt.org.text` in the
  BOLT output is the input's `.text` size-exact; content-level byte-exactness
  did not reproduce (0.29–0.63% patch clusters — see
  results/pgo-relocs-research.md)) **and** runtime instruction
  counts (perf).
- Standing build rule — unified build generation (2026-12-04, adjudicated):
  every artifact links with
  `-Clink-arg=-B$LLVM_BIN -Clink-arg=-fuse-ld=lld -Clink-arg=-Wl,--emit-relocs`;
  baseline/lto cells (and instrumented passes, unaffected either way) keep
  `CARGO_PROFILE_RELEASE_STRIP=none`, while the `pgo`/`lto-pgo` USE passes
  OMIT it (D10, 2026-12-04: the cargo-profile strip override makes
  single-shot `-Cprofile-use` bind inertly on manifest-LTO apps — probe
  table in `results/build-standardization-2026-12.md` §2; ripgrep is the
  exception and binds either way). Artifacts land only via
  `85-artifact-gate.sh` (`.rela.text` assert / BOLT lineage fingerprint,
  linker-probe provenance, `--version`, sha256 record into
  `profiles/<app>/<cell>/build.info`). PGO binding is gated, not forced:
  `86-binding-gate.sh` (interleaved instruction-count leg + `.cold`
  symbol leg, `LEG_S_MODE=report` for cargo cells per D6) stamps
  `binding.pass`; run it after every pgo/lto-pgo landing. BOLT cells are
  layout passes over
  the parent's gated artifact (`bolt`←`baseline`, `pgo-bolt`←`pgo`,
  `lto-pgo-bolt`←`lto-pgo`; no cargo invocation, no `-src` intermediates)
  and are stamped by `87-bolt-parity-gate.sh` (instruction window D8
  [−5%, +2%]; TRUE on opi6 since the 2026-12-04 U12b sync of bz-vl's 87
  plus the re-stamp of all 11 opi6 BOLT cells under the D8 window).
  `50-bench.sh` refuses
  unstamped cells. The old primer generate→use recipe is REMOVED from
  `build-variant.sh`; it stays reachable as the documented recovery
  runbook: `git show c5ac09e:scripts/build-variant.sh` (lines 93–189).
  Gate evidence goes to `results/raw-perf/unified-gates/` (never
  `results/raw/`). Batch record:
  `results/build-standardization-2026-12.md`. Gate placement: 85 runs
  inside build-variant.sh (and as 40's cheap skip re-check); 86/87 are
  never called by pipeline scripts — they run standalone through a
  machine-local gitignored gate wrapper (exact wrapper commands in
  README Reproducing).
- Unified build generation batch — incident trail (2026-12-04, full
  detail in `results/build-standardization-2026-12.md`): (1) gate
  history — first x86_64 production pass found pgo binding INERT on 3/4
  apps under the unified flag set (tokei 1.0735); U8b one-variable
  probes isolated the cargo strip override (P3 no-STRIP binds 0.8464);
  D10 removed it from use passes; arm64 E-series diagnostics converged
  on the same culprit independently. (2) DEFECT-A: `$STRIP_ENV`
  unquoted-assignment invalid bash, found independently on both
  machines; DEFECT-B: 86 never set R_STATE on the leg-R success path
  (all gates exit 4); DEFECT-C refuted — the 86 anchor map was correct,
  U8's 'lto anchor' phrasing was report wording. (3) HAZARD-H1: synced
  gate scripts carried mode 664 while exec'd directly — chmod 755 on
  both machines pre-impact. (4) ruff/bolt omission on bz-vl: planner
  dispatch spec truncated ruff's tail past pgo-bolt; caught by bench
  Gate 1 FAIL at 32/33; closed by U8d (build + 87 + single-cell retime);
  corrected preemptively in the arm64 ladder. (5) Gate-1 events: 32/33
  FAIL (above) → PASS 33/33 after U8d; stale-csv Gate 2/3 rc=1 on
  bz-vl was expected until csv regeneration. Lesson: dispatch specs
  carry the full variant tail per app; Gate 1 is the net.
- The PGO training profile for the `pgo`/`lto-pgo` cells is collected on
  this machine by the cell's own instrumented build (`lto-pgo`'s
  instrumented pass is itself fat-LTO) and merged to `app.profdata`, which
  the `lto-pgo-bolt` input then consumes via `-Cprofile-use`. Training
  workload = benchmark workload (train = test), so reported gains are
  best-case, not generalization.
- Study timing/sampling JSONs must never land in `results/raw/` —
  `61-unified-tables.py` Gate 1 expects exactly 33 files there. New studies
  write under `results/raw-perf/<study-dir>/` via explicit `OUTDIR`.
  61-unified-tables.py's multi-batch FROZEN ruling is AMENDED as of
  2026-12-04 (D12): the emit template was reworked (per-platform
  fragments + `--insert-into` producing the adjacent arm64/x86_64
  README tables; stale ARCHIVED_ROWS comment fixed; gate-4 md
  cross-check narrowed to md-fallback cells). Gate 1 itself is
  UNCHANGED (exactly 33 raw files per platform) — keep it that way.
  (2026-12-05, user-directed: emit template gained the LTO_MODE map —
  effective LTO mode as the third results-cell field; fragments
  re-inserted, which also refreshed the x86_64 ripgrep pgo-family rows
  that the 2026-12-04 commit had carried stale, pre-dating the bz-vl
  D10 rebuild/re-time. Probe record:
  `results/lto-mode-manifest-probe.md`.)
  (2026-12-05: a bz-vl 35-file amendment was provisionally landed and
  reverted uncommitted the same day — shelved with the ruff unblock
  attempt; see results/ruff-lto-pgo-hang.md.)
- `82-perf-record.sh` (and new `83-study-timing.sh`) on a new study:
  `OUTDIR` is mandatory and must point at the study dir. The default
  `OUTDIR` (`results/raw-perf/`) holds the committed hotspots/annotate
  artifacts backing the lto-pgo record — a default-path re-record that
  would touch existing artifacts refuses with exit 3 unless `FORCE=1`;
  the OUTDIR rule stays.
- Cargo `Compiling` lines are per-package start markers; capture the
  process table (pid/etimes/pcpu/rss/crate), not the log tail, to find a
  stuck unit — a long-lived single rustc at ~100% CPU can be legitimate
  fat-LTO codegen, so decide by RSS trend + crate identity + no-exit, not
  log silence. (2026-12-05, ruff lto-pgo investigation:
  `results/ruff-lto-pgo-hang.md`.)

## Measurement discipline

- The host is the instrument: run timings on a quiet machine, keep benchmarks
  pinned per `scenarios.sh`, and rerun any measurement whose `cv_pct` exceeds
  5 in `results/results.csv` (tokei sits near ~5% legitimately).
- Quiet-gate loadavg criteria are waived on this host by coordinator ruling (2026-12-03): loadavg sits at a ~1.1–1.5 baseline from sibling tooling; the binding quietness check is now a pair-sum of non-idle /proc/stat ticks (user+system+irq+softirq+steal, cpus 6,7) ≤800 ticks/5 s plus a 2-minute stability recheck within 2× (coordinator ruling #2, 2026-12-03) — the original pinned-pair IRQ gate (≤100 ticks/5 s on the bench pair) is unattainable while agent infrastructure runs on the host. (Non-idle pair readings during the tokei pgo-bolt study ran 0–12 ticks/5 s — `results/raw-perf/tokei-pgo-bolt/irq-log.txt`.)
- When a published number turns out wrong, correct README in place with a
  note; keep attempt history — including refuted theories — in `results/*.md`
  (e.g. `segv-investigation.md` records the disproven memory-pressure theory
  on purpose).
- Scripts convention: `set -euo pipefail` + `. "$(dirname "$0")/env.sh"`. Long
  build/bench output is manually redirected to `logs/` (gitignored).

## Language

- All records (README, `results/*.md`, commit messages) and all messages:
  English only. Use simple sentence constructions — one statement per
  sentence where possible.

## Subagents (opencode-agents)

- The global opencode-agents setup applies to this repo (configured in
  `~/.config/opencode/opencode-agents.json`; no repo-local config needed).
- Map agents to repo work: `@qa` for benchmark runs and verification (timings
  are this repo's core output — exclusive-workload rules matter here);
  `@reviewer` before committing script changes; `@designer` before
  restructuring the pipeline or build/bench flow.
- `@planner` and `@security`: explicit request only, never automatic.
