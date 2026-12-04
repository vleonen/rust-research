# Rust LTO / PGO / BOLT benchmark results

Machine: arm64 (aarch64; this repo's arm64 section documents the exact CPU pair), app builds via research rustc stage1 on LLVM 21.1.8. Median wall time per cell (run counts in results.csv).

## rg-literal
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| ripgrep | baseline | 1334.0 | 1.02 | +0.0% | 52.8 | 2426.8 |
| ripgrep | lto | 1314.2 | 0.54 | -1.5% | 34.5 | 2258.5 |
| ripgrep | pgo | 1290.4 | 0.56 | -3.3% | 46.3 | 2262.8 |
| ripgrep | pgo-bolt | 1272.4 | 0.58 | -4.6% | 14.3 | 4609.2 |
| ripgrep | lto-pgo | 1257.1 | 0.53 | -5.8% | 33.7 | 2009.1 |
| ripgrep | bolt | 1313.4 | 0.45 | -1.6% | 14.5 | 4925.8 |
| ripgrep | lto-pgo-bolt | 1251.4 | 0.6 | -6.2% | 10.2 | 4072.3 |


## rg-regex
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| ripgrep | baseline | 2366.1 | 0.76 | +0.0% | 52.8 | 2426.8 |
| ripgrep | lto | 2339.7 | 0.82 | -1.1% | 34.5 | 2258.5 |
| ripgrep | pgo | 2244.9 | 0.94 | -5.1% | 46.3 | 2262.8 |
| ripgrep | pgo-bolt | 2244.1 | 1.05 | -5.2% | 14.3 | 4609.2 |
| ripgrep | lto-pgo | 2220.9 | 0.67 | -6.1% | 33.7 | 2009.1 |
| ripgrep | bolt | 2302.2 | 0.68 | -2.7% | 14.5 | 4925.8 |
| ripgrep | lto-pgo-bolt | 2224.1 | 0.89 | -6.0% | 10.2 | 4072.3 |


## ruff-check
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| ruff | baseline | 11954.6 | 0.21 | +0.0% | 53.5 | 16626.4 |
| ruff | lto | 11869.1 | 0.3 | -0.7% | 50.1 | 15361.3 |
| ruff | pgo | 9153.3 | 0.09 | -23.4% | 45.2 | 15214.5 |
| ruff | pgo-bolt | 9099.6 | 0.18 | -23.9% | 60.8 | 30866.8 |
| ruff | bolt | 11423.5 | 0.24 | -4.4% | 58.7 | 33626.3 |
| ruff | lto-pgo-bolt | 10760.6 | 2.95 | -10.0% | 55.4 | 35336.2 |


## tokei-kernel
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| tokei | baseline | 4784.9 | 0.67 | +0.0% | 7.5 | 2161.2 |
| tokei | lto | 4783.7 | 0.59 | -0.0% | 5.4 | 1895.2 |
| tokei | pgo | 3513.6 | 0.94 | -26.6% | 7.2 | 1937.6 |
| tokei | pgo-bolt | 3474.3 | 1.33 | -27.4% | 11.0 | 3933.9 |
| tokei | lto-pgo | 3848.0 | 0.54 | -19.6% | 5.2 | 1750.5 |
| tokei | bolt | 4319.0 | 0.82 | -9.7% | 11.0 | 4372.3 |
| tokei | lto-pgo-bolt | 3820.8 | 0.94 | -20.1% | 9.8 | 3538.2 |


## typst-compile
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| typst | baseline | 3936.3 | 0.23 | +0.0% | 73.0 | 20292.6 |
| typst | lto | 3882.6 | 0.37 | -1.4% | 67.3 | 19090.5 |
| typst | pgo | 3230.9 | 0.24 | -17.9% | 68.3 | 16626.2 |
| typst | pgo-bolt | 3206.9 | 0.24 | -18.5% | 81.3 | 33693.4 |
| typst | lto-pgo | 3220.9 | 0.28 | -18.2% | 63.6 | 15953.6 |
| typst | bolt | 3663.7 | 0.25 | -6.9% | 88.8 | 40996.5 |
| typst | lto-pgo-bolt | 3197.4 | 0.29 | -18.8% | 75.7 | 32299.0 |



Note: ruff lto-pgo-bolt is an archived Dec-1 measurement (the raw
JSON was purged during the Phase 6-R rebuild; values are verbatim
from commit a8e27ad). That binary was ‡-caveated — see README.
## Code size (.text section)

| binary | original (.text KB) | full-LTO (.text KB) | Δ |
|---|---|---|---|
| ripgrep | 2,426 | 2,258 | -6.9% |
| ruff | 16,626 | 15,361 | -7.6% |
| tokei | 2,161 | 1,895 | -12.3% |
| typst | 20,292 | 19,090 | -5.9% |
