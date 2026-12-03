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

App sources under `apps/` are upstream clones; deliberate manifest edits
(e.g. typst `strip = true` removed for `--emit-relocs`) are documented in
README Caveats, not committed.

## Pipeline

Numbered scripts run in order — each stage depends on the previous:
`10-build-llvm.sh` (~25–45 min) → `20-build-rustc.sh` (~40–90 min) →
`30-fetch-apps.sh` → `40-build-all.sh` → `50-bench.sh` → `python3 60-report.py`.

- Every script sources `scripts/env.sh`; run them by path from anywhere.
- Re-runs are resumable by design: `40` skips variants whose
  `artifacts/<app>/<variant>/<bin>` exists (delete it to force a rebuild);
  `50` skips existing `results/raw/*.json` (delete to re-measure).
  `RUNS`/`WARMUP` override bench defaults (30/2).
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
  (`70-compile-bench.sh`) instead use rustup toolchains `research-base` /
  `research-pgo` / `research-pgo-bolt`, registered in the persistent container
  rustup home `.container-rustup/`.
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
  handled per-app in `build-variant.sh`.
- rustc bootstrap quirks: `profile-generate` only applies at **stage 2**;
  `[target.<triple>] rustflags` **shadows** `[rust] rustflags`. On aarch64,
  `--emit-relocs` is dropped from PGO instrument/use builds (linker
  limitation); `-Wa,--emit-relocs` is invalid for GNU as.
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
  counts (perf). On opi6, single-shot `-Cprofile-use` binds inertly in
  fat-LTO builds (cargo 1.100.1/rustc 1.94.1 aarch64); the **primer
  generate→use sequence in `build-variant.sh` fixes it** (probe B8,
  `results/pgo-relocs-research.md`) — validated at scale for tokei/typst.
  ruff cannot complete the recipe (rustc hangs in per-crate codegen with
  `profile-use` active — structural). See `results/arm64-incidents.md`.
- The PGO training profile for the `pgo`/`lto-pgo` cells is collected on
  this machine by the cell's own instrumented build (`lto-pgo`'s
  instrumented pass is itself fat-LTO) and merged to `app.profdata`, which
  the `lto-pgo-bolt` input then consumes via `-Cprofile-use`. Training
  workload = benchmark workload (train = test), so reported gains are
  best-case, not generalization.
- Study timing/sampling JSONs must never land in `results/raw/` —
  `61-unified-tables.py` Gate 1 expects exactly 33 files there. New studies
  write under `results/raw-perf/<study-dir>/` via explicit `OUTDIR`.
- `82-perf-record.sh` (and new `83-study-timing.sh`) on a new study:
  `OUTDIR` is mandatory and must point at the study dir. The default
  `OUTDIR` (`results/raw-perf/`) holds the committed hotspots/annotate
  artifacts backing the lto-pgo record — a default-path re-record that
  would touch existing artifacts refuses with exit 3 unless `FORCE=1`;
  the OUTDIR rule stays.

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
