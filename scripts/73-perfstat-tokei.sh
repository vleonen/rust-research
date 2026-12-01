#!/usr/bin/env bash
# Phase A: perf-stat hardware counters for tokei variants
# (bolt regression investigation: baseline vs bolt primary; lto/lto-pgo context).
set -euo pipefail
. "$(dirname "$0")/env.sh"

EVENTS="task-clock,cycles,instructions,branches,branch-misses,cache-references,cache-misses,L1-dcache-load-misses,L1-icache-load-misses,dTLB-load-misses,context-switches,page-faults"
RAW="$RESULTS/perfstat-raw-tokei"
mkdir -p "$RAW"

cd "$CORPORA"
for V in baseline lto bolt lto-pgo; do
  BIN="$ARTIFACTS/tokei/$V/tokei"
  [ -x "$BIN" ] || { echo "skip $V (no binary)"; continue; }
  echo "=== perf stat $V"
  LC_ALL=C taskset -c 0-7 perf stat -r 10 -x, -e "$EVENTS" -- \
    "$BIN" linux-6.12 > /dev/null 2> "$RAW/$V.csv" || true
done

python3 - "$RAW" "$RESULTS/perfstat-tokei.csv" <<'PYEOF'
import sys
from collections import defaultdict

raw_dir, out_csv = sys.argv[1], sys.argv[2]
VARIANTS = ["baseline", "lto", "bolt", "lto-pgo"]
data = {}
for v in VARIANTS:
    counts = defaultdict(float)
    try:
        for line in open(f"{raw_dir}/{v}.csv"):
            parts = [p.strip().strip('"') for p in line.split(",")]
            if len(parts) < 3 or not parts[2]:
                continue
            try:
                val = float(parts[0].replace(",", ""))
            except ValueError:
                continue
            ev = parts[2]
            generic = ev.split("/")[1] if "/" in ev else ev.removesuffix(":u").strip()
            counts[generic] += val
    except FileNotFoundError:
        continue
    data[v] = counts

events = ["task-clock", "cycles", "instructions", "branches", "branch-misses",
          "cache-references", "cache-misses", "L1-dcache-load-misses",
          "L1-icache-load-misses", "dTLB-load-misses", "context-switches", "page-faults"]

def fmt(x):
    return f"{x:,.0f}" if x >= 100 else f"{x:.2f}"

rows = []
print(f"{'metric':<24}" + "".join(f"{v:>18}" for v in VARIANTS))
for e in events:
    vals = [data.get(v, {}).get(e, 0.0) for v in VARIANTS]
    print(f"{e:<24}" + "".join(f"{fmt(x):>18}" for x in vals))
    rows.append((e, vals))

def derived(name, fn, pct=False):
    vals = []
    for v in VARIANTS:
        c = data.get(v, {})
        try:
            vals.append(fn(c))
        except (ZeroDivisionError, KeyError):
            vals.append(0.0)
    unit = "%" if pct else ""
    print(f"{name:<24}" + "".join((f"{x:>17.2f}%" if pct else f"{x:>18.3f}") for x in vals))
    rows.append((name, vals))

derived("IPC (inst/cycle)", lambda c: c["instructions"] / c["cycles"])
derived("branch-miss %", lambda c: 100 * c["branch-misses"] / c["branches"], pct=True)
derived("cache-miss % (LLC)", lambda c: 100 * c["cache-misses"] / c["cache-references"], pct=True)
derived("L1-icache miss / k-inst", lambda c: 1000 * c["L1-icache-load-misses"] / c["instructions"])

with open(out_csv, "w") as f:
    f.write("metric," + ",".join(VARIANTS) + "\n")
    for name, vals in rows:
        f.write(name + "," + ",".join(f"{x:.4f}" for x in vals) + "\n")
print(f"\nwrote {out_csv}")
PYEOF
