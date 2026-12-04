#!/usr/bin/env bash
# U7 experiment E7: E5 (thin LTO, direct rustc) plus -C panic=abort
# (tokei's manifest [profile.release] carries panic="abort").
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

MODE=thin-pa
rm -rf pgo-probe-raw-$MODE && mkdir -p pgo-probe-raw-$MODE
"$RUSTC_BIN" -Copt-level=3 -Clto=thin -Cpanic=abort \
  -Cprofile-generate=/tmp/opencode/pgo-probe-raw-$MODE pgo_probe.rs -o probe-gen-$MODE
for i in 1 2 3; do ./probe-gen-$MODE 7 > /dev/null; done
"$LLVM_BIN/llvm-profdata" merge -o pgo-probe-$MODE.profdata pgo-probe-raw-$MODE/*.profraw
"$RUSTC_BIN" -Copt-level=3 -Clto=thin -Cpanic=abort \
  -Cprofile-use=/tmp/opencode/pgo-probe-$MODE.profdata pgo_probe.rs -o probe-use-$MODE
"$RUSTC_BIN" -Copt-level=3 -Clto=thin -Cpanic=abort pgo_probe.rs -o probe-plain-$MODE
sha256sum probe-use-$MODE probe-plain-$MODE
if cmp -s probe-use-$MODE probe-plain-$MODE; then
  echo "E7 VERDICT: INERT — thin + panic=abort breaks binding (REPRODUCED)"
else
  echo "E7 VERDICT: BINDING OK — panic=abort is not the trigger"
fi
