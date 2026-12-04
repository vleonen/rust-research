#!/usr/bin/env bash
# U7 experiment D: use pass built TODAY against the ARCHIVED Dec-1 profile.
# Discriminates which side of today's generate->use pairing drifted:
#   binds (ratio ~0.74) -> today's USE-build IR matches Dec-1 hashes; the
#                          GENERATE build context changed since Dec 1.
#   inert (ratio ~1.04) -> today's USE-build IR matches nothing; the USE
#                          side drifted too (global compile-context change).
set -euo pipefail
. /work/scripts/env.sh
cd /work/apps/tokei
RUSTC_BIN="$RUST_SRC/build/$RSEARCH_TARGET_TRIPLE/stage1/bin/rustc"
echo "--- use build against ARCHIVED Dec-1 profile"
env CARGO_PROFILE_RELEASE_STRIP=none \
    RUSTC="$RUSTC_BIN" \
    RUSTFLAGS="-Cprofile-use=/work/profiles-pre-llc-2026-12-04/tokei/app.profdata" \
  cargo build --release --bin tokei --ignore-rust-version 2>&1 | tail -2
cp target/release/tokei /work/logs/diag-tokei-pgo-oldprofile-tokei
sha256sum /work/logs/diag-tokei-pgo-oldprofile-tokei
readelf -SW target/release/tokei | awk '$2==".text"{print "expD .text: 0x"$6}'
