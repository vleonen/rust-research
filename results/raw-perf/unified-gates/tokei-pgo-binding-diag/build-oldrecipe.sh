#!/usr/bin/env bash
# U7 diagnostic build A: tokei use pass with OLD-EXACT flags
# (RUSTFLAGS="-Cprofile-use=..." only, STRIP=none env) in the same target
# dir. Output copied to logs/ (gitignored) for measurement.
set -euo pipefail
. /work/scripts/env.sh
cd /work/apps/tokei
echo "--- rebuild use pass with OLD-EXACT flags (no link-args)"
env CARGO_PROFILE_RELEASE_STRIP=none \
    RUSTC="$RUST_SRC/build/$RSEARCH_TARGET_TRIPLE/stage1/bin/rustc" \
    RUSTFLAGS="-Cprofile-use=/work/profiles/tokei/app.profdata" \
    cargo build --release --bin tokei --ignore-rust-version 2>&1 | tail -2
cp target/release/tokei /work/logs/diag-tokei-pgo-oldrecipe-tokei
sha256sum /work/logs/diag-tokei-pgo-oldrecipe-tokei
