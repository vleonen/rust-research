#!/usr/bin/env python3
"""Aggregate hyperfine JSON results + binary sizes into results.csv and summary.md.

Writes results for the machine whose raw JSONs live in results/raw; the
per-run machine/arch is taken from the hyperfine metadata, not the host.
"""
import csv
import json
import os
import platform
import subprocess
from pathlib import Path

ROOT = Path(os.environ.get("RSEARCH_ROOT", "/home/vleonen/src/rust-research"))
RESULTS = ROOT / "results"
RAW = RESULTS / "raw"
ARTIFACTS = ROOT / "artifacts"
APPS = ["ripgrep", "ruff", "tokei", "typst"]
VARIANTS = ["baseline", "lto", "pgo", "pgo-bolt", "lto-pgo", "bolt", "lto-pgo-bolt"]
SCENARIOS = {
    "ripgrep": ["rg-literal", "rg-regex"],
    "ruff": ["ruff-check"],
    "tokei": ["tokei-kernel"],
    "typst": ["typst-compile"],
}
BIN = {"ripgrep": "rg", "ruff": "ruff", "tokei": "tokei", "typst": "typst"}

# Archived measurement (raw JSON purged; values verbatim from commit a8e27ad's
# summary.md — the Dec-1 measurement of the pre-fix (‡) ruff lto-pgo-bolt
# binary, 30 runs, clean pass; mean/min/max were not recorded in that summary
# and are not used by this pipeline). The binary itself was removed by the
# Phase 6-R poison guard after the primer recipe could not complete for ruff
# (see results/arm64-incidents.md).
ARCHIVED_ROWS = {
    ("ruff", "ruff-check", "lto-pgo-bolt"): {
        "median": 10.7606, "stddev": 0.3176,
        "mean": None, "min": None, "max": None, "runs": 30,
        "size_mb": 55.4, "text_kb": 35336.2,
        "source": "archived (a8e27ad)",
    },
}

def size_mb(p: Path) -> float:
    try:
        return p.stat().st_size / 1e6
    except FileNotFoundError:
        return float("nan")

def text_bytes(p: Path):
    """Sum of all .text* sections via binutils `size -A` (bytes, or None).

    Sums every section named `.text*` so BOLT outputs (which split code into
    .text/.text.unlikely/... during reordering) are counted fully.
    """
    try:
        out = subprocess.check_output(["size", "-A", str(p)], text=True)
        total = 0
        found = False
        for line in out.splitlines():
            parts = line.split()
            if parts and (parts[0].startswith(".text") or parts[0].startswith(".bolt.org.text")):
                total += int(parts[1])
                found = True
        return total if found else None
    except Exception:
        pass
    return None

def load(app, variant, scn):
    f = RAW / f"{app}-{variant}-{scn}.json"
    if not f.exists():
        return None
    r = json.loads(f.read_text())["results"][0]
    s = r["summary"]["time_wall_clock"]  # hyperfine 2.0 schema
    return {"median": s["median"], "mean": s["mean"], "stddev": s["stddev"],
            "min": s["min"], "max": s["max"], "runs": s["count"]}

def data_arch():
    """Architecture of the measured binaries, from raw JSON metadata (fallback: host)."""
    for f in sorted(RAW.glob("*.json")):
        try:
            m = json.loads(f.read_text()).get("metadata", {})
            a = m.get("platform", {}).get("architecture")
            if a:
                return a
        except Exception:
            continue
    return platform.machine()

ARCH = data_arch()
IS_ARM = ARCH in ("aarch64", "arm64")

# The archived rows are arm64-era measurements (commit a8e27ad, opi6): they
# are injected only when the measured data itself is arm64 (IS_ARM, from the
# same hyperfine-metadata architecture data_arch() derives, host-uname
# fallback). On any other platform's raw data (bz-vl x86_64) the constant
# stays inert: the ruff lto-pgo-bolt cell simply stays absent, and the x86
# native-era ruff values (3,784.6 ms / -25.4%) live in the README's archived
# native snapshot and results/bz-vl-summary.md, never in this csv.
INCLUDE_ARCHIVED = IS_ARM

rows = []
archived_used = False
for app in APPS:
    for scn in SCENARIOS[app]:
        base = load(app, "baseline", scn)
        for v in VARIANTS:
            r = load(app, v, scn)
            key = (app, scn, v)
            archived = INCLUDE_ARCHIVED and r is None and key in ARCHIVED_ROWS
            if r is None:
                if not archived:
                    # No measurement and no archived record (e.g. the blocked
                    # ruff/lto-pgo cell) — the cell stays absent from the
                    # outputs.
                    continue
                # Archived rows: measurements whose raw JSON was later purged
                # (e.g. ruff/lto-pgo-bolt in the Phase 6-R rebuild — the raw
                # dir is gitignored, so the committed summary row of the
                # arm64 phase (commit a8e27ad) is the only surviving record).
                # Values are verbatim from that commit; disclosed in
                # summary.md as archived. A future re-measure (raw JSON
                # present) supersedes the archived row automatically.
                archived_used = True
                r = ARCHIVED_ROWS[key]
            delta = (r["median"] / base["median"] - 1) * 100 if base else float("nan")
            binpath = ARTIFACTS / app / v / BIN[app]
            tb = None if archived else text_bytes(binpath)
            row = {
                "app": app, "scenario": scn, "variant": v,
                "median_ms": round(r["median"] * 1000, 1),
                "stddev_ms": round(r["stddev"] * 1000, 1),
                "cv_pct": round(r["stddev"] / r["median"] * 100, 2),
                "runs": r["runs"],
                "delta_pct_vs_baseline": round(delta, 2),
                "size_mb": round(size_mb(binpath), 1) if not archived else ARCHIVED_ROWS[key]["size_mb"],
                "text_kb": (ARCHIVED_ROWS[key]["text_kb"] if archived
                            else (round(tb / 1024, 1) if tb else "")),
                "source": ARCHIVED_ROWS[key]["source"] if archived else "",
            }
            rows.append(row)

with open(RESULTS / "results.csv", "w", newline="") as f:
    w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
    w.writeheader()
    w.writerows(rows)

# markdown summary grouped by scenario
if IS_ARM:
    mach = (f"Machine: arm64 ({ARCH}; this repo's arm64 section documents the exact "
            "CPU pair), app builds via research rustc stage1 on LLVM 21.1.8. "
            f"Median wall time per cell (run counts in results.csv).")
else:
    mach = (f"Machine: bz-vl ({ARCH}, i7-13700), rustc 1.94.1 on stock LLVM 21.1.8. "
            "Median wall time per cell (run counts in results.csv), pinned to P-cores.")
lines = ["# Rust LTO / PGO / BOLT benchmark results", "", mach, ""]
for scn in sorted({s for ss in SCENARIOS.values() for s in ss}):
    lines.append(f"## {scn}")
    lines.append("| app | variant | median ms | CV % | vs baseline | size MB | .text KB |")
    lines.append("|---|---|---|---|---|---|---|")
    for r in rows:
        if r["scenario"] != scn:
            continue
        d = r["delta_pct_vs_baseline"]
        dtxt = f"{d:+.1f}%" if d == d else "n/a"
        tk = r["text_kb"]
        lines.append(f"| {r['app']} | {r['variant']} | {r['median_ms']} | {r['cv_pct']} | {dtxt} | {r['size_mb']} | {tk} |")
    lines.append("")

    lines.append("")

if archived_used:
    lines.append("")
    lines.append("Note: ruff lto-pgo-bolt is an archived Dec-1 measurement (the raw")
    lines.append("JSON was purged during the Phase 6-R rebuild; values are verbatim")
    lines.append("from commit a8e27ad). That binary was ‡-caveated — see README.")
# code-size section: original (baseline) vs full-LTO, per app; plus rustc
lines.append("## Code size (.text section)")
lines.append("")
lines.append("| binary | original (.text KB) | full-LTO (.text KB) | Δ |")
lines.append("|---|---|---|---|")
for app in APPS:
    tb = text_bytes(ARTIFACTS / app / "baseline" / BIN[app])
    tl = text_bytes(ARTIFACTS / app / "lto" / BIN[app])
    if tb and tl:
        d = (tl / tb - 1) * 100
        lines.append(f"| {app} | {tb // 1024:,} | {tl // 1024:,} | {d:+.1f}% |")

base_bin = ROOT / "rust/src/build/host/stage1-plain"
pgo_bin = ROOT / "rust/src/build/host/stage2"
def driver(p):
    try:
        return sorted(p.glob("lib/librustc_driver-*.so"))[0]
    except IndexError:
        return None

# rustc rows only apply where the x86 compiler-experiment build tree exists
# (bz-vl); arm64 defers rustc-PGO/BOLT to the x86 study.
if base_bin.exists() or pgo_bin.exists():
    for label, root in (("rustc (research-base)", base_bin), ("rustc (research-pgo)", pgo_bin)):
        tbin = text_bytes(root / "bin" / "rustc")
        drv = driver(root)
        tdrv = text_bytes(drv) if drv else None
        if tdrv:
            lines.append(f"| {label} — bin/rustc | {tbin // 1024:,} | — | — |" if tbin else
                         f"| {label} — bin/rustc | n/a | — | — |")
            lines.append(f"| {label} — librustc_driver | — | {tdrv // 1024:,} | — |")

    lines.append("")
    lines.append("Note: the rustc executable is a thin launcher (~0.3 KB .text); all")
    lines.append("compiler code lives in librustc_driver.so. BOLT/unstripped variants")
    lines.append("carry relocation + symbol data, so their file sizes are not comparable.")
lines.append("")

(RESULTS / "summary.md").write_text("\n".join(lines))
print(f"wrote {RESULTS/'results.csv'} and {RESULTS/'summary.md'} ({len(rows)} rows)")
