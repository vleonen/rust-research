> Era tag: SUPERSEDED (2026-12-05) — this Nov-30-era record is superseded by
> `results/rustc-self-opt-2026-12.md` (rustc-self-opt study, research2-*
> toolchain family, x86_64 Phase A). The table below is the archived
> record, kept untouched. ARCHAEOLOGY caveat (RS-A8b): the numbers below
> motivated the original binding-gate threshold, and the tokei -16.6% PGO
> datum is now deemed UNRELIABLE as a gate input — the current `stage2`
> tree is a Dec-1 12:48 rebuild of undecidable identity (unpinned tokei
> wall vs stage1-plain = 1.0174, i.e. parity; control rerun in the study
> dir gates/ shows 1.009150 soft). The archived fast driver survives only
> as the `stage2-bolt` / `stage2-bolt-full` trees (13.59 s tokei compile
> ~= the archived 13.2 s quoted below; bolt/plain unpinned = 0.7878).
> The pinned-era compression claim (bolt/plain = 0.986 pinned) is
> RETRACTED as metric-mixed (see the study record's evidence map) — the
> study's compile-bench legs must run unpinned regardless. The
> archived-era bolt-vs-plain tokei win is unresolved between roughly -9%
> and -21% (persisted controls 0.908772/0.915664 vs the in-session 0.7878
> probe; cross-session unpinned drift is a candidate explanation). See the
> study record's ARCHAEOLOGY section for the full trail. arm64 (Phase B)
> is deferred.

# rustc compile-time comparison (clean release build, median wall time)

Toolchains: research-base = plain rustc 1.94.1/LLVM 21.1.8;
research-pgo = bootstrap PGO (trained on these same four app builds);
research-pgo-bolt = additionally BOLT-optimized librustc_driver.

| app | toolchain | median min | vs base |
|---|---|---|---|
| ripgrep | research-base | 0.15 | +0.0% |
| ripgrep | research-pgo | 0.13 | -7.8% |
| ruff | research-base | 3.83 | +0.0% |
| ruff | research-pgo | 3.76 | -1.9% |
| tokei | research-base | 0.26 | +0.0% |
| tokei | research-pgo | 0.22 | -16.6% |
| typst | research-base | 2.75 | +0.0% |
| typst | research-pgo | 2.64 | -3.9% |
