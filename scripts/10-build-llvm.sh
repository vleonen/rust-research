#!/usr/bin/env bash
# Build stock LLVM 21.1.8 from source (clang, lld, bolt), install under llvm/install.
set -euo pipefail
. "$(dirname "$0")/env.sh"

mkdir -p "$(dirname "$LLVM_SRC")"

if [ ! -d "$LLVM_SRC/llvm" ]; then
  echo "=== Cloning LLVM $LLVM_TAG (shallow) ==="
  git clone --depth 1 --branch "$LLVM_TAG" --single-branch \
    https://github.com/llvm/llvm-project.git "$LLVM_SRC"
fi

mkdir -p "$LLVM_BUILD"

if [ ! -f "$LLVM_BUILD/CMakeCache.txt" ]; then
  echo "=== Configuring LLVM ==="
  cmake -G Ninja -S "$LLVM_SRC/llvm" -B "$LLVM_BUILD" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$LLVM_INSTALL" \
    -DCMAKE_C_COMPILER=gcc \
    -DCMAKE_CXX_COMPILER=g++ \
    -DCMAKE_C_FLAGS="-Wa,--emit-relocs" \
    -DCMAKE_CXX_FLAGS="-Wa,--emit-relocs" \
    -DCMAKE_EXE_LINKER_FLAGS="-Wl,--emit-relocs" \
    -DCMAKE_SHARED_LINKER_FLAGS="-Wl,--emit-relocs" \
    -DCMAKE_MODULE_LINKER_FLAGS="-Wl,--emit-relocs" \
    -DLLVM_ENABLE_PROJECTS="clang;lld;bolt" \
    -DLLVM_TARGETS_TO_BUILD="X86" \
    -DLLVM_ENABLE_ASSERTIONS=OFF \
    -DLLVM_ENABLE_ZSTD=ON \
    -DLLVM_OPTIMIZED_TABLEGEN=ON \
    -DLLVM_BUILD_LLVM_DYLIB=OFF \
    -DLLVM_INCLUDE_TESTS=OFF \
    -DLLVM_INCLUDE_BENCHMARKS=OFF \
    -DLLVM_INCLUDE_DOCS=OFF \
    -DLLVM_INCLUDE_EXAMPLES=OFF \
    -DLLVM_INSTALL_UTILS=ON \
    -DLLVM_PARALLEL_LINK_JOBS=4
fi

echo "=== Building LLVM (jobs=$BUILD_JOBS) ==="
cmake --build "$LLVM_BUILD" -j "$BUILD_JOBS"

echo "=== Installing ==="
cmake --install "$LLVM_BUILD"

echo "=== Versions ==="
"$LLVM_BIN/llvm-config" --version
"$LLVM_BIN/llvm-bolt" --version | head -n 2
"$LLVM_BIN/ld.lld" --version
echo "LLVM build complete."
