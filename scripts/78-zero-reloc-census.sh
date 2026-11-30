#!/usr/bin/env bash
# Census of zero-relocation functions in librustc_driver: identifies all
# non-trivial functions whose address range contains no .rela.text* entries,
# classified by probable origin (llvm-c++ / jemalloc / libgcc / libstdc++ /
# rust / asm / other). Also prints dynamic dependencies.
set -euo pipefail
. "$(dirname "$0")/env.sh"

D=$(ls "$RUST_SRC/build/host/stage2"/lib/librustc_driver-*.so | head -n 1)
TMP=/tmp/opencode/census
mkdir -p "$TMP"
readelf -sW "$D" > "$TMP/sym.txt"
readelf -r "$D" > "$TMP/rel.txt"
echo "=== dynamic deps (NEEDED) ==="
readelf -d "$D" | grep NEEDED

python3 - "$TMP/sym.txt" "$TMP/rel.txt" <<'PYEOF'
import re, sys
from collections import defaultdict

symf, relf = sys.argv[1], sys.argv[2]
syms = []          # (addr, size, name) FUNC only
order = []         # (kind, addr, name) for FILE tracking
for line in open(symf):
    m = re.match(r"\s*\d+:\s+([0-9a-f]+)\s+(\d+)\s+(\w+)\s+(\w+)\s+(\S+)\s+(\S+)\s+(\S+)", line)
    if not m:
        continue
    addr, size, typ, name = int(m.group(1), 16), int(m.group(2)), m.group(3), m.group(7)
    if typ == "FILE":
        order.append(("FILE", addr, name))
    elif typ == "FUNC":
        order.append(("FUNC", addr, name))
        syms.append((addr, size, name))

relocs = []
cur = None
for line in open(relf):
    m = re.match(r"Relocation section .(\S+)", line)
    if m:
        cur = m.group(1)
    m2 = re.match(r"^([0-9a-f]{6,16})\s", line)
    if m2 and cur and cur.startswith(".rela.text"):
        relocs.append(int(m2.group(1), 16))
relocs.sort()

def src_obj(addr):  # last FILE marker before addr in symtab order
    src = "?"
    for kind, a, n in order:
        if kind == "FILE" and a <= addr:
            src = n
        if kind == "FUNC" and a > addr:
            break
    return src

def classify(name):
    if name.startswith("_ZN4llvm") or name.startswith("_ZN12_GLOBAL__N") or \
       "llvm" in name.lower() or name.startswith("_ZNSt3__1"):
        return "llvm/libstdc++-c++"
    if name.startswith(("je_", "jemalloc", "malloc", "free", "realloc", "calloc")):
        return "jemalloc"
    if name.startswith("__") and ("ti" in name or "div" in name or "mod" in name):
        return "libgcc-intrinsics?"
    if name.startswith("_R") or name.startswith("_ZN"):
        return "rust"
    return "other"

zero = []
reloc_idx = 0
for addr, size, name in syms:
    if size < 64:
        continue
    lo, hi = addr, addr + size
    n = sum(1 for o in relocs if lo <= o < hi)
    if n == 0:
        zero.append((addr, size, name))

print(f"\ntotal FUNC symbols: {len(syms)}   non-trivial (>=64B): analyzed")
print(f"ZERO-RELOC non-trivial functions: {len(zero)}")
byc = defaultdict(lambda: [0, 0])
for addr, size, name in zero:
    c = classify(name)
    byc[c][0] += 1
    byc[c][1] += size
print("\nby origin class:")
for c, (cnt, sz) in sorted(byc.items(), key=lambda kv: -kv[1][1]):
    print(f"  {c:<24} count={cnt:<6} total_size={sz:,}")
print("\ntop-25 largest zero-reloc functions:")
for addr, size, name in sorted(zero, key=lambda z: -z[1])[:25]:
    print(f"  {size:>9,}  0x{addr:x}  {name[:70]}  [src_obj={src_obj(addr)[:40]}]")
PYEOF
