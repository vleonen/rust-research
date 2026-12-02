#!/usr/bin/env bash
# Shared environment for the rust-research pipeline.
# Host-specific values (target triple, benchmark pinning, OpenSSL paths) are
# derived from uname -m so the same scripts run on bz-vl (x86_64) and opi6
# (aarch64). See README for per-machine methodology.
# Source this file from every script:  . "$(dirname "$0")/env.sh"

export RSEARCH_ROOT="${RSEARCH_ROOT:-/home/vleonen/src/rust-research}"

# target triple for rust builds (host-derived; override via env)
case "$(uname -m)" in
  aarch64|arm64) RSEARCH_TARGET_TRIPLE="aarch64-unknown-linux-gnu" ;;
  *)             RSEARCH_TARGET_TRIPLE="x86_64-unknown-linux-gnu" ;;
esac
export RSEARCH_TARGET_TRIPLE

# LLVM 21.1.8 baseline (built from source)
export LLVM_SRC="$RSEARCH_ROOT/llvm/src"
export LLVM_BUILD="$RSEARCH_ROOT/llvm/build"
export LLVM_INSTALL="$RSEARCH_ROOT/llvm/install"
export LLVM_BIN="$LLVM_INSTALL/bin"

# rustc 1.94.1 built against the LLVM above
export RUST_SRC="$RSEARCH_ROOT/rust/src"
export RUST_BUILD="$RSEARCH_ROOT/rust/build"
export RESEARCH_TOOLCHAIN_NAME="research"

# Targets / artifacts
export APPS="$RSEARCH_ROOT/apps"
export CORPORA="$RSEARCH_ROOT/corpora"
export PROFILES="$RSEARCH_ROOT/profiles"
export ARTIFACTS="$RSEARCH_ROOT/artifacts"
export RESULTS="$RSEARCH_ROOT/results"

# Pinning, host-derived:
#   x86_64 (i7-13700): P-cores = CPUs 0-15 (SMT pairs of cores 0-7), E-cores 16-23.
#     BENCH_CPUSET       = 0-7                     (one thread per physical P-core; multithreaded apps)
#     BENCH_CORES_STRICT = 0,2,4,6,8,10,12,14      (no SMT siblings; single-threaded scenarios)
#   aarch64 (opi6 hybrid): the only comparable quiet unit is the 2.3 GHz
#     Cortex-A720 pair = CPUs 6,7 (~50-82 IRQs/5 s vs 1,683 on cpu0); both
#     values are the same pair — do not widen across clusters (frequency bins
#     differ; see scripts/79-scaling-sweep-arm64.sh).
case "$(uname -m)" in
  aarch64|arm64)
    export BENCH_CPUSET="${BENCH_CPUSET:-6,7}"
    export BENCH_CORES_STRICT="${BENCH_CORES_STRICT:-6,7}" ;;
  *)
    export BENCH_CPUSET="${BENCH_CPUSET:-0-7}"
    export BENCH_CORES_STRICT="${BENCH_CORES_STRICT:-0,2,4,6,8,10,12,14}" ;;
esac
export BUILD_JOBS="${BUILD_JOBS:-$(nproc)}"

# hyperfine ships in .container-tools (gitignored) for containerized hosts;
# put it on PATH only when it is not installed system-wide.
if ! command -v hyperfine >/dev/null 2>&1 && [ -x "$RSEARCH_ROOT/.container-tools/bin/hyperfine" ]; then
  export PATH="$RSEARCH_ROOT/.container-tools/bin:$PATH"
fi

# Toolchain paths
export PATH="$HOME/.cargo/bin:$LLVM_BIN:$PATH"

# openssl-sys fallback (typst CLI dep): pkg-config is not installed on the
# x86 host, point the build script at the system OpenSSL directly. Library
# dir is multiarch-qualified; derive it from the machine arch.
case "$(uname -m)" in
  aarch64|arm64) OPENSSL_LIBDIR_DEFAULT="/usr/lib/aarch64-linux-gnu" ;;
  *)             OPENSSL_LIBDIR_DEFAULT="/usr/lib/x86_64-linux-gnu" ;;
esac
export OPENSSL_LIB_DIR="${OPENSSL_LIB_DIR:-$OPENSSL_LIBDIR_DEFAULT}"
export OPENSSL_INCLUDE_DIR="${OPENSSL_INCLUDE_DIR:-/usr/include}"

# Reproducibility: record what we built with
export LLVM_TAG="llvmorg-21.1.8"
export RUSTC_TAG="1.94.1"
