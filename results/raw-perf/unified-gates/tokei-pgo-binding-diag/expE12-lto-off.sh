#!/usr/bin/env bash
# U7 experiment E12: tokei use build with LTO forced OFF via env override
# (env beats manifest - proven in lto-precedence-probe.sh), profile = the
# line's merged profile. Discriminates:
#   binds  -> tokei can bind through cargo; inertness = LTO-mode-specific
#   inert  -> tokei cannot bind today in any cargo configuration
set -euo pipefail
. /work/scripts/env.sh
cd /work/apps/tokei
RUSTC_BIN="$RUST_SRC/build/$RSEARCH_TARGET_TRIPLE/stage1/bin/rustc"
P="$RSEARCH_ROOT/profiles/tokei"
echo "--- tokei use build: LTO=off (env) + profile-use"
env CARGO_PROFILE_RELEASE_LTO=off CARGO_PROFILE_RELEASE_STRIP=none \
    RUSTC="$RUSTC_BIN" \
    RUSTFLAGS="-Cprofile-use=$P/app.profdata" \
  cargo build --release --bin tokei --ignore-rust-version 2>&1 | tail -2
cp target/release/tokei /work/logs/diag-tokei-ltooff-tokei
sha256sum /work/logs/diag-tokei-ltooff-tokei
readelf -SW target/release/tokei | awk '$2==".text"{print "expE12 .text: 0x"$6}'
