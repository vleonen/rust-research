# Rust LTO / PGO / BOLT benchmark results

Machine: bz-vl (i7-13700), rustc 1.94.1 on stock LLVM 21.1.8.
Median wall time of 30 hyperfine runs, pinned to P-cores.

## rg-literal
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| ripgrep | baseline | 398.9 | 1.18 | +0.0% | 26.3 | 2744.7 |
| ripgrep | lto | 393.0 | 1.15 | -1.5% | 18.3 | 2515.2 |
| ripgrep | pgo | 403.0 | 4.54 | +1.0% | 23.9 | 2495.2 |
| ripgrep | lto-pgo | 393.7 | 1.25 | -1.3% | 18.5 | 2403.7 |
| ripgrep | bolt | 398.8 | 5.23 | -0.0% | 12.7 | 3612.2 |
| ripgrep | lto-pgo-bolt | 395.5 | 5.2 | -0.9% | 9.6 | 3310.8 |

## rg-regex
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| ripgrep | baseline | 779.1 | 3.37 | +0.0% | 26.3 | 2744.7 |
| ripgrep | lto | 766.8 | 3.37 | -1.6% | 18.3 | 2515.2 |
| ripgrep | pgo | 741.2 | 3.8 | -4.9% | 23.9 | 2495.2 |
| ripgrep | lto-pgo | 734.3 | 3.5 | -5.8% | 18.5 | 2403.7 |
| ripgrep | bolt | 767.1 | 3.09 | -1.6% | 12.7 | 3612.2 |
| ripgrep | lto-pgo-bolt | 732.4 | 3.74 | -6.0% | 9.6 | 3310.8 |

## ruff-check
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| ruff | baseline | 5073.5 | 1.91 | +0.0% | 33.1 | 20077.8 |
| ruff | lto | 5098.7 | 1.82 | +0.5% | 30.4 | 18513.1 |
| ruff | pgo | 3869.8 | 2.62 | -23.7% | 33.0 | 17287.0 |
| ruff | lto-pgo | 3854.1 | 2.71 | -24.0% | 28.3 | 16794.8 |
| ruff | bolt | 4727.9 | 2.16 | -6.8% | 45.8 | 24543.6 |
| ruff | lto-pgo-bolt | 3784.6 | 2.83 | -25.4% | 41.5 | 21837.3 |

## tokei-kernel
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| tokei | baseline | 935.2 | 1.32 | +0.0% | 5.6 | 2547.0 |
| tokei | lto | 961.8 | 1.08 | +2.8% | 4.0 | 2316.0 |
| tokei | pgo | 825.9 | 5.15 | -11.7% | 5.4 | 2334.8 |
| tokei | lto-pgo | 938.3 | 3.85 | +0.3% | 3.9 | 2147.7 |
| tokei | bolt | 1005.7 | 4.77 | +7.5% | 12.3 | 3367.1 |
| tokei | lto-pgo-bolt | 917.6 | 4.56 | -1.9% | 9.3 | 3089.7 |

## typst-compile
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| typst | baseline | 1683.6 | 4.44 | +0.0% | 50.6 | 24085.4 |
| typst | lto | 1640.5 | 3.55 | -2.6% | 48.0 | 22806.8 |
| typst | pgo | 1513.1 | 2.55 | -10.1% | 46.3 | 19799.8 |
| typst | lto-pgo | 1487.9 | 4.5 | -11.6% | 44.1 | 18977.7 |
| typst | bolt | 1629.7 | 2.77 | -3.2% | 70.6 | 27231.6 |
| typst | lto-pgo-bolt | 1494.9 | 2.76 | -11.2% | 60.0 | 19365.8 |

## Code size (.text section)

| binary | original (.text KB) | full-LTO (.text KB) | Δ |
|---|---|---|---|
| ripgrep | 2,744 | 2,515 | -8.4% |
| ruff | 20,077 | 18,513 | -7.8% |
| tokei | 2,547 | 2,315 | -9.1% |
| typst | 24,085 | 22,806 | -5.3% |
| rustc (research-base) — bin/rustc | 0 | — | — |
| rustc (research-base) — librustc_driver | — | 112,396 | — |
| rustc (research-pgo) — bin/rustc | 0 | — | — |
| rustc (research-pgo) — librustc_driver | — | 112,313 | — |

Note: the rustc executable is a thin launcher (~0.3 KB .text); all
compiler code lives in librustc_driver.so. BOLT/unstripped variants
carry relocation + symbol data, so their file sizes are not comparable.
