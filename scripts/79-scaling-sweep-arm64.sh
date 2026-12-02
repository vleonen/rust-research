#!/usr/bin/env bash
# arm64 tokei thread-width scaling sweep (mirror of 74-scaling-sweep.sh).
# Machine is hybrid (4x A7xx little + 8x A720/A7xx big bins); the comparable
# quiet unit is the 2.3 GHz Cortex-A720 pair = CPUs 6,7, so the sweep is
# widths 1 (cpu 6) and 2 (cpus 6,7). Wider widths would cross frequency
# bins / clusters and are not comparable — skipped deliberately.
set -euo pipefail
. "$(dirname "$0")/env.sh"

RAW="$RESULTS/scaling-sweep-arm64"
mkdir -p "$RAW"
cd "$CORPORA"

for VAR in baseline bolt lto-pgo; do
  BIN="$ARTIFACTS/tokei/$VAR/tokei"
  for W in 1 2; do
    JSON="$RAW/tokei-$VAR-w$W.json"
    [ -f "$JSON" ] && continue
    case $W in
      1) C="6";;
      2) C="6,7";;
    esac
    echo "=== $VAR width=$W (cpus $C)"
    if ! taskset -c "$C" hyperfine -S -w 2 -r 15 --style basic --export-json "$JSON" -- \
      "$BIN linux-6.12 > /dev/null"; then
      echo "sweep failed for $VAR w=$W" >&2
      rm -f "$JSON"
      exit 1
    fi
  done
done

LC_ALL=C python3 - "$RAW" <<'PYEOF'
import json, sys
from pathlib import Path

raw = Path(sys.argv[1])
VARIANTS = ["baseline", "bolt", "lto-pgo"]
WIDTHS = [1, 2]

print(f"{'variant':<12}" + "".join(f"{'w='+str(w):>12}" for w in WIDTHS))
for var in VARIANTS:
    walls, cvs = [], []
    for w in WIDTHS:
        f = raw / f"tokei-{var}-w{w}.json"
        r = json.loads(f.read_text())["results"][0]["summary"]["time_wall_clock"]
        walls.append(r["median"] * 1000)
        cvs.append(r["stddev"] / r["median"] * 100)
    print(f"{var:<12}" + "".join(f"{x:>11.1f}ms" for x in walls) +
          f"   (CV {cvs[0]:.1f}%/{cvs[1]:.1f}%)")
    # two-point exact solve of wall(w) = S + P/w:
    #   w=1: S + P   = y1 ; w=2: S + P/2 = y2  ->  S = 2*y2 - y1
    # Zero degrees of freedom: with ~30 ms stddev, S carries ~+-60 ms —
    # treat the serial fraction as indicative, not exact.
    S = 2 * walls[1] - walls[0]
    P = 2 * (walls[0] - walls[1])
    if S < 0:
        print("             -> fit gives S <= 0 (fully parallel within noise); "
              "no serial fraction quoted")
        continue
    frac = S / walls[1] * 100
    speedup = walls[0] / walls[1]
    print(f"             -> serial S = {S:.0f} ms, parallel P = {P:.0f} ms, "
          f"serial fraction at w=2: {frac:.1f}%, w=1->2 speedup: {speedup:.2f}x")
PYEOF
