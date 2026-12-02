# Rust LTO / PGO / BOLT benchmark results

Machine: arm64 (aarch64; this repo's arm64 section documents the exact CPU pair), app builds via research rustc stage1 on LLVM 21.1.8. Median wall time per cell (run counts in results.csv).

## rg-literal
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| ripgrep | baseline | 1206.4 | 0.9 | +0.0% | 27.3 | 2431.6 |
| ripgrep | lto | 1190.3 | 0.62 | -1.3% | 19.3 | 2258.5 |
| ripgrep | pgo | 1152.0 | 0.68 | -4.5% | 25.1 | 2267.6 |
| ripgrep | lto-pgo | 1126.3 | 0.42 | -6.6% | 18.9 | 2009.1 |
| ripgrep | bolt | 1169.6 | 1.01 | -3.1% | 14.2 | 4932.0 |
| ripgrep | lto-pgo-bolt | 1118.4 | 0.56 | -7.3% | 10.2 | 4071.9 |


## rg-regex
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| ripgrep | baseline | 2241.3 | 1.1 | +0.0% | 27.3 | 2431.6 |
| ripgrep | lto | 2208.0 | 0.98 | -1.5% | 19.3 | 2258.5 |
| ripgrep | pgo | 2123.9 | 0.88 | -5.2% | 25.1 | 2267.6 |
| ripgrep | lto-pgo | 2092.0 | 0.69 | -6.7% | 18.9 | 2009.1 |
| ripgrep | bolt | 2165.7 | 0.85 | -3.4% | 14.2 | 4932.0 |
| ripgrep | lto-pgo-bolt | 2085.2 | 0.86 | -7.0% | 10.2 | 4071.9 |


## ruff-check
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| ruff | baseline | 12043.6 | 0.21 | +0.0% | 30.9 | 16620.0 |
| ruff | lto | 11994.7 | 0.52 | -0.4% | 28.5 | 15379.4 |
| ruff | pgo | 9238.4 | 0.19 | -23.3% | 32.4 | 15224.3 |
| ruff | bolt | 11461.8 | 0.35 | -4.8% | 58.5 | 33643.6 |
| ruff | lto-pgo-bolt | 10760.6 | 2.95 | -10.7% | 55.4 | 35336.2 |


## tokei-kernel
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| tokei | baseline | 4742.9 | 0.4 | +0.0% | 5.5 | 2165.5 |
| tokei | lto | 4732.0 | 0.51 | -0.2% | 3.8 | 1899.6 |
| tokei | pgo | 3405.0 | 0.72 | -28.2% | 5.3 | 1949.8 |
| tokei | lto-pgo | 3778.0 | 0.46 | -20.3% | 3.8 | 1756.4 |
| tokei | bolt | 4231.8 | 0.61 | -10.8% | 11.0 | 4376.9 |
| tokei | lto-pgo-bolt | 3784.2 | 0.56 | -20.2% | 9.7 | 3554.0 |


## typst-compile
| app | variant | median ms | CV % | vs baseline | size MB | .text KB |
|---|---|---|---|---|---|---|
| typst | baseline | 3950.1 | 0.22 | +0.0% | 46.4 | 20292.2 |
| typst | lto | 3905.9 | 0.26 | -1.1% | 44.0 | 19096.9 |
| typst | pgo | 3247.9 | 0.18 | -17.8% | 42.8 | 16814.6 |
| typst | lto-pgo | 3218.0 | 0.14 | -18.5% | 41.0 | 16116.1 |
| typst | bolt | 3676.8 | 0.26 | -6.9% | 88.8 | 40996.3 |
| typst | lto-pgo-bolt | 3250.6 | 0.41 | -17.7% | 75.8 | 32612.4 |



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
