#!/usr/bin/env bash
# Shared environment for the rust-research pipeline (host: bz-vl, x86_64).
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

# Pinning (i7-13700: P-cores = CPUs 0-15 (SMT pairs of cores 0-7), E-cores = 16-23)
export BUILD_JOBS="${BUILD_JOBS:-$(nproc)}"
export BENCH_CPUSET="0-7"                  # one thread per physical P-core, siblings allowed for multithreaded apps
export BENCH_CORES_STRICT="0,2,4,6,8,10,12,14"  # no SMT siblings (single-threaded scenarios)

# Toolchain paths
export PATH="$HOME/.cargo/bin:$LLVM_BIN:$PATH"

# openssl-sys fallback (typst CLI dep): pkg-config is not installed on this host,
# point the build script at the system OpenSSL directly (Ubuntu multiarch libdir).
export OPENSSL_LIB_DIR="${OPENSSL_LIB_DIR:-/usr/lib/x86_64-linux-gnu}"
export OPENSSL_INCLUDE_DIR="${OPENSSL_INCLUDE_DIR:-/usr/include}"

# Reproducibility: record what we built with
export LLVM_TAG="llvmorg-21.1.8"
export RUSTC_TAG="1.94.1"
