#!/usr/bin/env bash
# U7 verification probe: do CARGO_PROFILE_* env overrides beat a manifest
# [profile.release]? The unified build generation relies on env overrides
# (CARGO_PROFILE_RELEASE_LTO=fat / CODEGEN_UNITS=1 / STRIP=none), while
# tokei/typst manifests set lto="thin" and ruff sets codegen-units=16.
# Decisive check: cargo build -v rustc line for -C lto / -C codegen-units /
# -C strip.
set -euo pipefail
rm -rf /tmp/lp
cargo new /tmp/lp --bin -q
cd /tmp/lp
printf '[profile.release]\nlto = "thin"\ncodegen-units = 16\n' >> Cargo.toml

probe() { # <label> [ENV=...]
  local label="$1"; shift
  echo "=== $label ==="
  cargo clean -q
  if [ "$#" -gt 0 ]; then
    env "$@" cargo build --release -v 2>&1 | grep -E '^\s+Running' | head -n 1
  else
    cargo build --release -v 2>&1 | grep -E '^\s+Running' | head -n 1
  fi | grep -oE -- '-C lto=[a-z-]+|-C codegen-units=[0-9]+|-C strip=[a-z]+' | sort -u || true
}

probe "A: manifest=thin/16, env=fat/1/strip=none" \
  CARGO_PROFILE_RELEASE_LTO=fat CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 \
  CARGO_PROFILE_RELEASE_STRIP=none
probe "B: manifest=thin/16, no env (control)"
