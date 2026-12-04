#!/usr/bin/env bash
# U7 experiment E4: DIRECT rustc generate->use binding probe (no cargo).
# A hot loop whose inlining/codegen changes measurably under PGO guidance.
# Verdict: sha256(use-bin) vs sha256(plain-bin) — identical => -Cprofile-use
# is inert even at direct-rustc level (toolchain-level break).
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

rm -rf /tmp/opencode/pgo-probe-raw && mkdir -p /tmp/opencode/pgo-probe-raw

echo "--- [E4] generate build + 3 training runs"
"$RUSTC_BIN" -Copt-level=3 -Cprofile-generate=/tmp/opencode/pgo-probe-raw pgo_probe.rs -o probe-gen
for i in 1 2 3; do ./probe-gen 7 > /dev/null; done
"$LLVM_BIN/llvm-profdata" merge -o /tmp/opencode/pgo-probe.profdata /tmp/opencode/pgo-probe-raw/*.profraw
"$LLVM_BIN/llvm-profdata" show --topn 2 /tmp/opencode/pgo-probe.profdata | head -5

echo "--- [E4] use build vs plain build"
"$RUSTC_BIN" -Copt-level=3 -Cprofile-use=/tmp/opencode/pgo-probe.profdata pgo_probe.rs -o probe-use
"$RUSTC_BIN" -Copt-level=3 pgo_probe.rs -o probe-plain
sha256sum probe-use probe-plain
if cmp -s probe-use probe-plain; then
  echo "E4 VERDICT: INERT — use binary byte-identical to plain (profile-use had no effect)"
else
  echo "E4 VERDICT: BINDING OCCURRED at rustc level — use != plain (break is above rustc)"
fi
readelf -SW probe-use | awk '$2==".text"{print "probe-use .text: 0x"$6}'
readelf -SW probe-plain | awk '$2==".text"{print "probe-plain .text: 0x"$6}'
