#!/usr/bin/env python3
"""Aggregate compiler wall-time comparisons into results/compile-times.md."""
import json
from pathlib import Path

ROOT = Path("/home/vleonen/src/rust-research")
RAW = ROOT / "results" / "raw"
APPS = ["ripgrep", "ruff", "tokei", "typst"]
TCS = ["research-base", "research-pgo", "research-pgo-bolt"]

def load(app, tc):
    f = RAW / f"compile-{app}-{tc}.json"
    if not f.exists():
        return None
    s = json.loads(f.read_text())["results"][0]["summary"]["time_wall_clock"]
    return s["median"]

rows = []
for app in APPS:
    base = load(app, "research-base")
    for tc in TCS:
        v = load(app, tc)
        if v is None:
            continue
        d = (v / base - 1) * 100 if base else float("nan")
        rows.append((app, tc, v / 60, d))

lines = ["# rustc compile-time comparison (clean release build, median wall time)", "",
         "Toolchains: research-base = plain rustc 1.94.1/LLVM 21.1.8;",
         "research-pgo = bootstrap PGO (trained on these same four app builds);",
         "research-pgo-bolt = additionally BOLT-optimized librustc_driver.", "",
         "| app | toolchain | median min | vs base |", "|---|---|---|---|"]
for app, tc, mins, d in rows:
    dtxt = f"{d:+.1f}%" if d == d else "n/a"
    lines.append(f"| {app} | {tc} | {mins:.2f} | {dtxt} |")
lines.append("")

(RAW.parent / "compile-times.md").write_text("\n".join(lines))
print("\n".join(lines))
