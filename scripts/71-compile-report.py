#!/usr/bin/env python3
"""71-compile-report.py — aggregate the rustc-self-opt-2026-12 study JSONs.

Reads compile-<app>-<tc>.json files (one per cell, written by
70-compile-bench.sh) from results/raw-perf/rustc-self-opt-2026-12/ and emits
a per-cell median + cv table with vs-base deltas. Per cell it also renders
the gate state carried in profiles/rustc/<cell>/: binding class (clean/soft),
parity instruction deviation, driver sha256 (short), RUNS and stamp status —
data comes only from the stamp files and the JSONs; anything missing renders
as n/a and is never invented. The same markdown is written to the study dir
as a per-platform fragment (tables-<arch>.md, named for the later
per-platform merge) and printed to stdout.

This script NEVER touches results.csv, summary.md, or results/raw/.
"""
import json
import os
import platform
import socket
import sys
from pathlib import Path

ROOT = Path(os.environ.get("RSEARCH_ROOT", Path(__file__).resolve().parents[1]))
STUDY = ROOT / "results" / "raw-perf" / "rustc-self-opt-2026-12"
STAMPS = ROOT / "profiles" / "rustc"
APPS = ["ripgrep", "ruff", "tokei", "typst"]
BASE_TC = "research2-rs-base"
TCS = [
    "research2-rs-base",
    "research2-rs-pgo",
    "research2-rs-bolt",
    "research2-rs-pgo-bolt",
    "research2-rs-thin-lto-pgo",
]
# toolchain -> stamp cell (mirror of rustc-self-opt-lib.sh
# rso_stamp_dir_for_tc; rs-bolt trees are named stage2-<parent>-bolt)
TC_CELL = {
    "research2-rs-base": "stage2-rs-base",
    "research2-rs-pgo": "stage2-rs-pgo",
    "research2-rs-bolt": "stage2-rs-base-bolt",
    "research2-rs-pgo-bolt": "stage2-rs-pgo-bolt",
    "research2-rs-thin-lto-pgo": "stage2-rs-thin-lto-pgo",
}


def stamp_field(cell, stamp, key):
    """value of KEY in profiles/rustc/<cell>/<stamp>, or None."""
    f = STAMPS / cell / stamp
    if not f.exists():
        return None
    for line in f.read_text().splitlines():
        if line.startswith(key + "="):
            return line.split("=", 1)[1]
    return None


def gate_state(tc):
    """(binding, parity_dev_pct, sha_short, stamps) from the stamp files."""
    cell = TC_CELL.get(tc)
    if cell is None:
        return ("n/a", "n/a", "n/a", "no-mapping")
    arts = stamp_field(cell, "artifact.pass", "ARTIFACT_SHA256")
    sha = (arts or "")[:12] or "n/a"
    stamps = []
    if arts is not None:
        stamps.append("artifact")
    bind = stamp_field(cell, "binding.pass", "LEG_B_CLASS")
    if bind is not None:
        stamps.append("binding")
    parity = stamp_field(cell, "parity.pass", "INSTR_DEV")
    if parity is not None:
        stamps.append("parity")
    binding_col = bind if bind is not None else (
        "none" if tc in ("research2-rs-pgo", "research2-rs-thin-lto-pgo") else "n/a")
    parity_col = "n/a"
    if parity is not None:
        try:
            parity_col = f"{float(parity) * 100:+.2f}%"
        except ValueError:
            parity_col = parity
    stamp_col = "+".join(stamps) if stamps else "none"
    return (binding_col, parity_col, sha, stamp_col)


def load(app, tc):
    """median wall seconds, cv%, runs for one cell — None on absence or
    corrupt/empty JSON (reviewer wave 3: never crash on bad data)."""
    f = STUDY / f"compile-{app}-{tc}.json"
    if not f.exists():
        return None
    try:
        r = json.loads(f.read_text())["results"][0]
    except (json.JSONDecodeError, KeyError, IndexError, TypeError, UnicodeDecodeError, OSError) as e:
        print(f"[71] WARNING: unreadable cell JSON {f.name}: {e} — rendering n/a", file=sys.stderr)
        return None
    if not isinstance(r, dict):
        print(f"[71] WARNING: unexpected JSON shape in {f.name} — rendering n/a", file=sys.stderr)
        return None
    s = r.get("summary", {}).get("time_wall_clock", {})
    median = s.get("median")
    if not median or not s.get("mean"):
        print(f"[71] WARNING: empty measurement in {f.name} — rendering n/a", file=sys.stderr)
        return None
    cv = 100.0 * s["stddev"] / s["mean"] if s["mean"] else float("nan")
    return {"median": median, "cv": cv, "runs": s.get("count")}


def sidecar(app, tc):
    """the cell's measurement-time sidecar dict, or None (warning if corrupt)."""
    f = STUDY / f"compile-{app}-{tc}.driver-sha256"
    if not f.exists():
        return None
    d = {}
    try:
        for line in f.read_text().splitlines():
            if "=" in line:
                k, v = line.split("=", 1)
                d[k] = v
    except (OSError, UnicodeDecodeError) as e:
        print(f"[71] WARNING: unreadable sidecar {f.name}: {e} — n/a", file=sys.stderr)
        return None
    return d or None


def regime():
    """actual bench regime(s) from sidecars of cells whose JSON exists
    (findings 30/32: never hardcoded; distinct regimes rendered as a list)."""
    regimes = []
    for app in APPS:
        for tc in TCS:
            if (STUDY / f"compile-{app}-{tc}.json").exists():
                d = sidecar(app, tc)
                if not d:
                    continue
                r = f"pin={d.get('pin', 'n/a')}, cargo_build_jobs={d.get('cargo_build_jobs', 'n/a')}"
                if r not in regimes:
                    regimes.append(r)
    if not regimes:
        return "n/a (no measured cell sidecars yet)"
    return "; ".join(regimes)


def flags(app, tc):
    fl = []
    if (STUDY / f".cv-flag-{app}-{tc}").exists():
        fl.append("cv-flag")
    if (STUDY / f".leg-failed-{app}-{tc}").exists():
        fl.append("leg-failed")
    return "+".join(fl)


def main():
    arch = platform.machine()
    lines = [
        f"# rustc-self-opt-2026-12 compile-time table ({arch} fragment)",
        "",
        f"machine: {socket.gethostname()} {arch} {os.cpu_count()} cores",
        f"regime: {regime()}",
        "workload: clean release build (`cargo build --release --bin <app>`),",
        "hyperfine median wall clock, RUNS per 70-compile-bench.sh; bench regime",
        "reported above (RS-A5 default: unpinned at default -j under quiet checks;",
        "cv gate RS-A6: rerun once above 5%, then flag). Toolchains:",
        "research2-rs-base = plain stage2;",
        "-rs-pgo = bootstrap PGO (train = test caveat); -rs-bolt = BOLT of base;",
        "-rs-pgo-bolt = BOLT of pgo; -rs-thin-lto-pgo = thin-LTO + PGO.",
        "Gate columns read from profiles/rustc/<cell>/ stamps (RS-A8b):",
        "binding = Leg B class (clean | soft | none), parity dev = gate-90",
        "instruction deviation vs parent, stamps = landed gate stamps.",
        "",
        "| app | toolchain | median min | cv% | vs base | runs | binding | parity dev | driver sha | stamps | flags |",
        "|---|---|---|---|---|---|---|---|---|---|---|",
    ]
    n_cells = 0
    missing = []
    for app in APPS:
        base = load(app, BASE_TC)
        if base is None:
            missing.append(f"{app}/{BASE_TC}")
        for tc in TCS:
            v = load(app, tc)
            fl = flags(app, tc)
            binding, parity, sha, stampcol = gate_state(tc)
            runs = v["runs"] if v else None
            runs_col = str(runs) if runs else "n/a"
            # finding 32: the driver sha renders from the MEASUREMENT-TIME
            # sidecar; a sidecar-vs-current-stamp mismatch flags the cell
            # stale-driver (never silently paired)
            sc = sidecar(app, tc)
            if sc and sc.get("sha256"):
                sha = sc["sha256"][:12]
                stamp_sha = stamp_field(TC_CELL[tc], "artifact.pass", "ARTIFACT_SHA256") if tc in TC_CELL else None
                if stamp_sha and sc["sha256"] != stamp_sha:
                    fl = "stale-driver" + ("+" + fl if fl else "")
            elif sc is None and v is not None:
                sha = "n/a"
            if v is None:
                missing.append(f"{app}/{tc}")
                lines.append(
                    f"| {app} | {tc} | n/a | n/a | n/a | {runs_col} | {binding} | {parity} | {sha} | {stampcol} | {fl} |")
                continue
            n_cells += 1
            if base is not None and base["median"]:
                d = (v["median"] / base["median"] - 1) * 100
                dtxt = f"{d:+.1f}%"
            else:
                dtxt = "n/a"
            lines.append(
                f"| {app} | {tc} | {v['median'] / 60:.2f} | {v['cv']:.2f} | {dtxt} | {runs_col} "
                f"| {binding} | {parity} | {sha} | {stampcol}"
                + (f" | {fl} |" if fl else " | |")
            )
    lines.append("")
    lines.append(f"cells present: {n_cells}/{len(APPS) * len(TCS)}")
    if missing:
        seen = set()
        uniq = [m for m in missing if not (m in seen or seen.add(m))]
        lines.append("missing: " + ", ".join(uniq))
    lines.append("")

    text = "\n".join(lines)
    out = STUDY / f"tables-{arch}.md"
    STUDY.mkdir(parents=True, exist_ok=True)
    out.write_text(text)
    print(text, end="")
    print(f"[71] wrote {out} ({n_cells} cells)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
