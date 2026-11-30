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
