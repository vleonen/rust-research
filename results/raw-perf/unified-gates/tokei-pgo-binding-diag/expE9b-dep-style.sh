#!/usr/bin/env bash
# U7 experiment E9b: DEP-style combo — -Cembed-bitcode=no + -Cprofile-use,
# NO -C lto flag (exactly what cargo passes to dependency crates in
# LTO-enabled profile builds; the ucd-trie line that SIGSEGV'd under
# -Cremark is this same combo).
set -euo pipefail
. /work/scripts/env.sh
mkdir -p /tmp/opencode
cd /tmp/opencode
RUSTC_BIN="$RUST_SRC/build/$RSEARCH_TARGET_TRIPLE/stage1/bin/rustc"

cat > pgo_probe.rs <<'EOF'
#[inline(never)]
fn big(x: u64) -> u64 {
    let mut s = x;
    let mut i = 0u64;
    while i < 2_000_000 {
        s = s.wrapping_add(i).rotate_left(7) ^ (s >> 3);
        i += 1;
    }
    s
}
fn main() {
    let n: u64 = std::env::args().nth(1).and_then(|s| s.parse().ok()).unwrap_or(1);
    let mut acc = n;
    for _ in 0..50 { acc = acc.wrapping_add(big(acc | 1)); }
    println!("{}", acc % 7);
}
EOF

rm -rf raw-e9b && mkdir raw-e9b
"$RUSTC_BIN" -Copt-level=3 -Cembed-bitcode=no \
  -Cprofile-generate=/tmp/opencode/raw-e9b pgo_probe.rs -o gen-e9b
for i in 1 2 3; do ./gen-e9b 7 > /dev/null; done
"$LLVM_BIN/llvm-profdata" merge -o prof-e9b.profdata raw-e9b/*.profraw
"$RUSTC_BIN" -Copt-level=3 -Cembed-bitcode=no \
  -Cprofile-use=/tmp/opencode/prof-e9b.profdata pgo_probe.rs -o use-e9b
"$RUSTC_BIN" -Copt-level=3 -Cembed-bitcode=no pgo_probe.rs -o plain-e9b
sha256sum use-e9b plain-e9b
if cmp -s use-e9b plain-e9b; then
  echo "E9b VERDICT: INERT - embed-bitcode=no (no lto flag) neutralizes profile-use: TRIGGER CONFIRMED"
else
  echo "E9b VERDICT: BINDING OK - embed-bitcode=no is not the trigger"
fi
