#!/usr/bin/env python3
"""Benchmark-fidelity probe: median wall time of a fixed CPU-bound task.
usage: fidelity-probe.py <label>   (label = host | container)"""
import subprocess
import time
import statistics
import sys

label = sys.argv[1] if len(sys.argv) > 1 else "host"
ts = []
for _ in range(5):
    t = time.perf_counter()
    subprocess.run(["sha256sum", ".fidelity-256mb"],
                   stdout=subprocess.DEVNULL, check=True)
    ts.append(time.perf_counter() - t)
print(f"{label} median: {statistics.median(ts)*1000:.1f} ms  (runs: "
      f"{', '.join(f'{t*1000:.0f}' for t in ts)})")
