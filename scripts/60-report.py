#!/usr/bin/env python3
"""Aggregate hyperfine JSON results + binary sizes into results.csv and summary.md."""
import csv
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path("/home/vleonen/src/rust-research")
RESULTS = ROOT / "results"
RAW = RESULTS / "raw"
ARTIFACTS = ROOT / "artifacts"
APPS = ["ripgrep", "ruff", "tokei", "typst"]
VARIANTS = ["baseline", "lto", "pgo", "lto-pgo", "bolt", "lto-pgo-bolt"]
SCENARIOS = {
    "ripgrep": ["rg-literal", "rg-regex"],
    "ruff": ["ruff-check"],
    "tokei": ["tokei-kernel"],
    "typst": ["typst-compile"],
}

def size_mb(p: Path) -> float:
    try:
        return p.stat().st_size / 1e6
    except FileNotFoundError:
        return float("nan")

def load(app, variant, scn):
    f = RAW / f"{app}-{variant}-{scn}.json"
    if not f.exists():
        return None
    r = json.loads(f.read_text())["results"][0]
    s = r["summary"]["time_wall_clock"]  # hyperfine 2.0 schema
    return {"median": s["median"], "mean": s["mean"], "stddev": s["stddev"],
            "min": s["min"], "max": s["max"], "runs": s["count"]}

rows = []
for app in APPS:
    for scn in SCENARIOS[app]:
        base = load(app, "baseline", scn)
        for v in VARIANTS:
            r = load(app, v, scn)
            if r is None:
                continue
            delta = (r["median"] / base["median"] - 1) * 100 if base else float("nan")
            rows.append({
                "app": app, "scenario": scn, "variant": v,
                "median_ms": round(r["median"] * 1000, 1),
                "stddev_ms": round(r["stddev"] * 1000, 1),
                "cv_pct": round(r["stddev"] / r["median"] * 100, 2),
                "delta_pct_vs_baseline": round(delta, 2),
                "size_mb": round(size_mb(ARTIFACTS / app / v / {"ripgrep": "rg", "ruff": "ruff",
                                                                "tokei": "tokei", "typst": "typst"}[app]), 1),
            })

with open(RESULTS / "results.csv", "w", newline="") as f:
    w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
    w.writeheader()
    w.writerows(rows)

# markdown summary grouped by scenario
lines = ["# Rust LTO / PGO / BOLT benchmark results", "",
         "Machine: bz-vl (i7-13700), rustc 1.94.1 on stock LLVM 21.1.8.",
         "Median wall time of 30 hyperfine runs, pinned to P-cores.", ""]
for scn in sorted({s for ss in SCENARIOS.values() for s in ss}):
    lines.append(f"## {scn}")
    lines.append("| app | variant | median ms | CV % | vs baseline | size MB |")
    lines.append("|---|---|---|---|---|---|")
    for r in rows:
        if r["scenario"] != scn:
            continue
        d = r["delta_pct_vs_baseline"]
        dtxt = f"{d:+.1f}%" if d == d else "n/a"
        lines.append(f"| {r['app']} | {r['variant']} | {r['median_ms']} | {r['cv_pct']} | {dtxt} | {r['size_mb']} |")
    lines.append("")

(RESULTS / "summary.md").write_text("\n".join(lines))
print(f"wrote {RESULTS/'results.csv'} and {RESULTS/'summary.md'} ({len(rows)} rows)")
