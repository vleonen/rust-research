#!/usr/bin/env bash
# Phase 6a: PGO the rustc compiler itself (bootstrap manual flow, rustc 1.94.1).
#   1. preserve plain stage1 as toolchain "research-base"
#   2. rust.profile-generate -> instrumented stage1
#   3. train on our four app builds (real workloads)
#   4. rust.profile-use -> optimized stage1, registered as "research-pgo"
set -euo pipefail
. "$(dirname "$0")/env.sh"

case "$(uname -m)" in
  aarch64|arm64) TARGET_TRIPLE="aarch64-unknown-linux-gnu" ;;
  *)             TARGET_TRIPLE="x86_64-unknown-linux-gnu" ;;
esac

STAGE1="$RUST_SRC/build/$TARGET_TRIPLE/stage1"
BASE_COPY="$RUST_SRC/build/$TARGET_TRIPLE/stage1-plain"
RPROF="$PROFILES/rustc-pgo"
mkdir -p "$RPROF/raw"

boot_toml() { # keep [rust] section consistent; $1 = profile-generate value or empty
  local PG="$1"
  cat > "$RUST_SRC/bootstrap.toml" <<EOF
# managed by scripts/25-build-rustc-pgo.sh
change-id = "ignore"

[llvm]
download-ci-llvm = false

[target.$TARGET_TRIPLE]
llvm-config = "$LLVM_INSTALL/bin/llvm-config"
llvm-has-rust-patches = false
optimized-compiler-builtins = false
# aarch64: +lse removes out-of-line atomic stub calls (CALL26 range fix);
# NO --emit-relocs here — the PGO-instrumented driver is too large for
# veneer-resolvable static relocs (see results/segv-investigation.md)
rustflags = ["-Ctarget-feature=+lse", "-Clink-arg=-fuse-ld=lld"]
rustflags = ["-Clink-arg=-Wl,--emit-relocs", "-Ctarget-feature=+lse"]

[rust]
channel = "release"
debug = false
$( [ -n "$PG" ] && echo "profile-generate = \"$PG\"" || true )
$( [ -z "$PG" ] && echo "profile-use = \"$RPROF/rustc.profdata\"" || true )

[build]
profiler = true
EOF
}

echo "=== Preserving plain stage1 (baseline 'research-base')"
if [ ! -d "$BASE_COPY" ]; then cp -r "$STAGE1" "$BASE_COPY"; fi
rustup toolchain uninstall research-base >/dev/null 2>&1 || true
rustup toolchain link research-base "$BASE_COPY"

echo "=== Step 1/4: instrumented rustc build (stage2 — bootstrap applies -Cprofile-generate only for stage2)"
boot_toml "$RPROF/raw"
cd "$RUST_SRC"
./x.py build --stage 2 library 2>&1 | tail -n 3

echo "=== Step 2/4: training on app workloads (instrumented stage2 rustc)"
rm -f "$RPROF"/raw/*.profraw
rustup toolchain uninstall research-pgo-gen >/dev/null 2>&1 || true
rustup toolchain link research-pgo-gen "$RUST_SRC/build/$TARGET_TRIPLE/stage2"
for APP in ripgrep ruff tokei typst; do
  echo "    training: $APP (clean build)"
  cd "$APPS/$APP"
  rm -rf target
  LLVM_PROFILE_FILE="$RPROF/raw/%p-%m.profraw" \
    RUSTUP_TOOLCHAIN=research-pgo-gen cargo build -j 4 --release --ignore-rust-version \
    2>&1 | tail -n 1
done

echo "=== Step 3/4: merging profile"
"$LLVM_BIN/llvm-profdata" merge -o "$RPROF/rustc.profdata" "$RPROF/raw"/*.profraw

echo "=== Step 4/4: optimized rustc build (profile-use)"
boot_toml ""
cd "$RUST_SRC"
./x.py build --stage 2 library 2>&1 | tail -n 3

rustup toolchain uninstall research-pgo >/dev/null 2>&1 || true
rustup toolchain link research-pgo "$RUST_SRC/build/$TARGET_TRIPLE/stage2"
"$RUST_SRC/build/$TARGET_TRIPLE/stage2/bin/rustc" --version --verbose
echo "PGO rustc build complete. Run 26-bolt-rustc.sh for the BOLT step."
