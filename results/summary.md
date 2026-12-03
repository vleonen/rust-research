# Rust LTO / PGO / BOLT benchmark results

Machine: arm64 (aarch64; this repo's arm64 section documents the exact CPU pair), app builds via research rustc stage1 on LLVM 21.1.8. Median wall time per cell (run counts in results.csv).

## rg-literal
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| ripgrep | baseline | 1177.6 | 0.73 | +0.0% | 27.3 | 2431.6 |
| ripgrep | lto | 1158.6 | 0.58 | -1.6% | 19.3 | 2258.5 |
| ripgrep | pgo | 1129.6 | 0.62 | -4.1% | 25.1 | 2267.6 |
| ripgrep | pgo-bolt | 1158.3 | 0.62 | -1.6% | 13.9 | 4630.0 |
| ripgrep | lto-pgo | 1101.9 | 0.63 | -6.4% | 18.9 | 2009.1 |
| ripgrep | bolt | 1148.8 | 0.69 | -2.5% | 14.2 | 4932.0 |
| ripgrep | lto-pgo-bolt | 1099.4 | 0.76 | -6.6% | 10.2 | 4071.9 |


## rg-regex
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| ripgrep | baseline | 2206.5 | 0.32 | +0.0% | 27.3 | 2431.6 |
| ripgrep | lto | 2167.2 | 0.45 | -1.8% | 19.3 | 2258.5 |
| ripgrep | pgo | 2075.3 | 0.41 | -6.0% | 25.1 | 2267.6 |
| ripgrep | pgo-bolt | 2099.8 | 0.29 | -4.8% | 13.9 | 4630.0 |
| ripgrep | lto-pgo | 2072.0 | 0.61 | -6.1% | 18.9 | 2009.1 |
| ripgrep | bolt | 2145.9 | 0.54 | -2.8% | 14.2 | 4932.0 |
| ripgrep | lto-pgo-bolt | 2050.0 | 0.48 | -7.1% | 10.2 | 4071.9 |


## ruff-check
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| ruff | baseline | 12086.6 | 0.44 | +0.0% | 30.9 | 16620.0 |
| ruff | lto | 12003.9 | 1.81 | -0.7% | 28.5 | 15379.4 |
| ruff | pgo | 9265.9 | 0.2 | -23.3% | 32.4 | 15224.3 |
| ruff | pgo-bolt | 9169.1 | 0.17 | -24.1% | 60.8 | 31658.2 |
| ruff | bolt | 11524.1 | 2.05 | -4.7% | 58.5 | 33643.6 |
| ruff | lto-pgo-bolt | 10760.6 | 2.95 | -11.0% | 55.4 | 35336.2 |


## tokei-kernel
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| tokei | baseline | 4734.2 | 0.56 | +0.0% | 5.5 | 2165.5 |
| tokei | lto | 4743.6 | 0.49 | +0.2% | 3.8 | 1899.6 |
| tokei | pgo | 3391.8 | 0.21 | -28.4% | 5.3 | 1949.8 |
| tokei | pgo-bolt | 3508.4 | 0.17 | -25.9% | 10.9 | 3964.9 |
| tokei | lto-pgo | 3753.7 | 0.9 | -20.7% | 3.8 | 1756.4 |
| tokei | bolt | 4217.7 | 0.18 | -10.9% | 11.0 | 4376.9 |
| tokei | lto-pgo-bolt | 3750.9 | 0.14 | -20.8% | 9.7 | 3554.0 |


## typst-compile
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| typst | baseline | 4161.7 | 0.14 | +0.0% | 46.4 | 20292.2 |
| typst | lto | 4069.2 | 0.37 | -2.2% | 44.0 | 19096.9 |
| typst | pgo | 3406.4 | 0.17 | -18.1% | 42.8 | 16814.6 |
| typst | pgo-bolt | 3333.0 | 0.15 | -19.9% | 81.4 | 34069.6 |
| typst | lto-pgo | 3373.5 | 0.36 | -18.9% | 41.0 | 16116.1 |
| typst | bolt | 3853.4 | 0.36 | -7.4% | 88.8 | 40996.3 |
| typst | lto-pgo-bolt | 3356.4 | 0.2 | -19.4% | 75.8 | 32612.4 |



Note: ruff lto-pgo-bolt is an archived Dec-1 measurement (the raw
JSON was purged during the Phase 6-R rebuild; values are verbatim
from commit a8e27ad). That binary was ‡-caveated — see README.
## Code size (.text section)

| binary | original (.text KB) | full-LTO (.text KB) | Δ |
|---|---|---|---|
| ripgrep | 2,431 | 2,258 | -7.1% |
| ruff | 16,619 | 15,379 | -7.5% |
| tokei | 2,165 | 1,899 | -12.3% |
| typst | 20,292 | 19,096 | -5.9% |
