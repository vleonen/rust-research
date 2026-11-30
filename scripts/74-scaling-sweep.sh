#!/usr/bin/env bash
# Phase P3: tokei thread-width scaling sweep — wall time vs CPU width per
# binary; fits wall(w) = S + P/w to extract the serial fraction per variant.
set -euo pipefail
. "$(dirname "$0")/env.sh"

RAW="$RESULTS/scaling-sweep"
mkdir -p "$RAW"
cd "$CORPORA"

for VAR in baseline bolt lto-pgo; do
  BIN="$ARTIFACTS/tokei/$VAR/tokei"
  for W in 1 2 4 8 16; do
    JSON="$RAW/tokei-$VAR-w$W.json"
    [ -f "$JSON" ] && continue
    case $W in
      1)  C="0";;
      2)  C="0,2";;
      4)  C="0,2,4,6";;
      8)  C="0-7";;
      16) C="0-15";;
    esac
    echo "=== $VAR width=$W (cpus $C)"
    taskset -c "$C" hyperfine -S -w 2 -r 15 --style basic --export-json "$JSON" -- \
      "$BIN linux-6.12 > /dev/null"
  done
done

python3 - "$RAW" <<'PYEOF'
import json, sys
from pathlib import Path

raw = Path(sys.argv[1])
VARIANTS = ["baseline", "bolt", "lto-pgo"]
WIDTHS = [1, 2, 4, 8, 16]

print(f"{'variant':<12}" + "".join(f"{'w='+str(w):>12}" for w in WIDTHS))
fits = {}
for var in VARIANTS:
    walls = []
    for w in WIDTHS:
        f = raw / f"tokei-{var}-w{w}.json"
        s = json.loads(f.read_text())["results"][0]["summary"]["time_wall_clock"]
        walls.append(s["median"] * 1000)
    print(f"{var:<12}" + "".join(f"{x:>11.1f}ms" for x in walls))
    # least-squares fit wall(w) = S + P/w over w in {1,2,4,8}
    ws = [1.0 / w for w in (1, 2, 4, 8)]
    ys = walls[:4]
    n = len(ws)
    sw = sum(ws); sy = sum(ys)
    sw2 = sum(x * x for x in ws); swy = sum(x * y for x, y in zip(ws, ys))
    P = (n * swy - sw * sy) / (n * sw2 - sw * sw)
    S = (sy - P * sw) / n
    fits[var] = (S, P)
    print(f"             -> serial S = {S:.0f} ms, parallel P = {P:.0f} ms, "
          f"serial fraction at w=8: {S / walls[3] * 100:.1f}%")

print()
print("Predicted wall at infinite width (= serial floor):")
for var, (S, P) in fits.items():
    print(f"  {var:<12} {S:.0f} ms")
PYEOF
