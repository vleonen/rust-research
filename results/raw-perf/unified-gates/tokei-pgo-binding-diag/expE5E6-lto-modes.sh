#!/usr/bin/env bash
# U7 experiments E5/E6: E4's direct-rustc probe plus LTO.
#   E5: -C lto=thin   (mimics tokei manifest thin-local LTO)
#   E6: -C lto=fat
# Verdicts: use==plain (inert) vs use!=plain (binding) per LTO mode.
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

for MODE in thin fat; do
  echo "=== E: lto=$MODE ==="
  rm -rf /tmp/opencode/pgo-probe-raw-$MODE && mkdir -p /tmp/opencode/pgo-probe-raw-$MODE
  "$RUSTC_BIN" -Copt-level=3 -C"lto=$MODE" \
    -Cprofile-generate=/tmp/opencode/pgo-probe-raw-$MODE pgo_probe.rs -o probe-gen-$MODE
  for i in 1 2 3; do ./probe-gen-$MODE 7 > /dev/null; done
  "$LLVM_BIN/llvm-profdata" merge -o /tmp/opencode/pgo-probe-$MODE.profdata \
    /tmp/opencode/pgo-probe-raw-$MODE/*.profraw
  "$RUSTC_BIN" -Copt-level=3 -C"lto=$MODE" \
    -Cprofile-use=/tmp/opencode/pgo-probe-$MODE.profdata pgo_probe.rs -o probe-use-$MODE
  "$RUSTC_BIN" -Copt-level=3 -C"lto=$MODE" pgo_probe.rs -o probe-plain-$MODE
  sha256sum probe-use-$MODE probe-plain-$MODE
  if cmp -s probe-use-$MODE probe-plain-$MODE; then
    echo "E($MODE) VERDICT: INERT — use == plain"
  else
    echo "E($MODE) VERDICT: BINDING OCCURRED — use != plain"
  fi
  readelf -SW probe-use-$MODE  | awk -v m="$MODE" '$2==".text"{print "use-"m" .text: 0x"$6}'
  readelf -SW probe-plain-$MODE | awk -v m="$MODE" '$2==".text"{print "plain-"m" .text: 0x"$6}'
done
