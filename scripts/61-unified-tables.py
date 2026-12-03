#!/usr/bin/env python3
"""Emit per-platform README-style markdown results tables, with hard-fail gates.

Purpose: a machine-neutral assembler that prints, per platform, a
ready-to-paste markdown block for the unified results table (5 scenario
rows x 7 variant columns). Every number is cross-checked programmatically
against the raw hyperfine JSONs and results.csv before it is printed, so no
silently wrong number can appear. Any gate failure prints the cell id plus
both conflicting values and exits non-zero.

Cell grammar matches the published README results sections:
baseline cell `median · .text` (integers with thousands separators); every
other cell `Δ% · .text` with the delta at one decimal (U+2212 minus) and
`.text` from csv text_kb — including BOLT-family cells, whose `.text` is
the BOLT output's `.text*` + `.bolt.org.text` total (preserved input text
plus rewritten code) as the README already displays.
BOLT-family cells carry `*`
after the `.text` token; the row's best Δ% is bolded (only the Δ%, never the
`.text` token); † renders `blocked†`; the ‡ cell takes Δ and `.text`
verbatim from the archived csv row. Medians of non-baseline cells stay
internal (gates 2–3) and are not displayed.

Era rule: a table is single-era. It mixes exactly one measurement era — the
raw JSONs plus the csv regenerated from them. Archived or native-era values
enter a table only through the explicit CELL_STATUS map below (the ‡
archived cell on opi6); they are never picked up silently from the csv.

bz-vl fallback: if the csv lacks pgo-bolt rows, gate 4 falls back to
results/pgo-bolt-x86.md and emits md-derived deltas for those cells
without raw parsing (gates 2–3 are skipped for them). The path is dormant
on bz-vl today — its working-tree csv carries the pgo-bolt rows — and exists
only for that contingency.

Host independence: paths are repo-relative (--results-dir, default results,
optionally rooted at $RSEARCH_ROOT like 60-report.py), the platform is a CLI
choice, and there is no uname detection. Each raw JSON records the
measuring machine's architecture in its hyperfine metadata; the inventory
gate requires it to match the chosen platform, which is how a --platform
bz-vl run fails cleanly on a machine whose raw dir holds another platform's
data (and vice versa).

Median extraction mirrors scripts/60-report.py exactly: results[0].summary.
time_wall_clock in seconds (hyperfine 2.0 schema), median_ms = round(s *
1000, 1), delta computed in seconds as (r / base - 1) * 100 then rounded to
2 decimals — the same float pipeline that produced results.csv, so gate
comparisons are string-exact.
"""
import argparse
import csv
import json
import os
import sys
from pathlib import Path

APPS = ["ripgrep", "ruff", "tokei", "typst"]
# Canonical column order for the emitted table (README arm64 column order).
# This differs from 60-report.py's VARIANTS list, which is csv row order.
VARIANTS = ["baseline", "lto", "pgo", "lto-pgo", "bolt", "pgo-bolt", "lto-pgo-bolt"]
SCENARIOS = {
    "ripgrep": ["rg-literal", "rg-regex"],
    "ruff": ["ruff-check"],
    "tokei": ["tokei-kernel"],
    "typst": ["typst-compile"],
}
COLUMN_LABELS = {
    "baseline": "baseline", "lto": "full-LTO", "pgo": "PGO",
    "lto-pgo": "LTO+PGO", "bolt": "BOLT", "pgo-bolt": "PGO+BOLT",
    "lto-pgo-bolt": "LTO+PGO+BOLT",
}
BOLT_VARIANTS = {"bolt", "pgo-bolt", "lto-pgo-bolt"}
CSV_FIELDS = ["app", "scenario", "variant", "median_ms", "stddev_ms", "cv_pct",
              "runs", "delta_pct_vs_baseline", "size_mb", "text_kb", "source"]

# hyperfine records the measuring machine's architecture in every JSON; a
# platform's raw dir must carry that platform's architecture.
PLATFORM_ARCH = {"opi6": "aarch64", "bz-vl": "x86_64"}

# Matrix: 5 scenario rows x 7 variants = 35 presented cells per platform.
# Everything not listed in CELL_STATUS must exist as a raw measurement
# (33 cells). Per-platform on purpose — the same cell can differ.
#   "†"  blocked structural: absent from raw (and from this table as a
#        value). Rendered "blocked†" per README convention.
#   "‡"  archived pre-fix measurement: absent from raw; delta and .text
#        taken verbatim from the csv row whose source starts with
#        "archived" (provenance kept in the emitted footnote). On bz-vl the
#        csv's archived ruff lto-pgo-bolt row is not container-era data
#        (scripts/60-report.py emits its ARCHIVED_ROWS constant — the
#        arm64 10,760.6 ms row — on every machine), so that cell is "†"
#        there and the row is not emitted.
CELL_STATUS = {
    "opi6": {
        ("ruff", "ruff-check", "lto-pgo"): "†",
        ("ruff", "ruff-check", "lto-pgo-bolt"): "‡",
    },
    "bz-vl": {
        ("ruff", "ruff-check", "lto-pgo"): "†",
        ("ruff", "ruff-check", "lto-pgo-bolt"): "†",
    },
}
PRESENTED_CELLS = 35
# platform -> (measured, archived ‡, blocked †) composition asserted by gate 5.
EXPECTED_MATRIX = {"opi6": (33, 1, 1), "bz-vl": (33, 0, 2)}

# Footnote lines emitted under the table (README `\*` / † / ‡ convention).
# README usage: the opi6 section consumes rows + matrix + footer only — its
# detailed *†‡ legends are richer than these short notes. The bz-vl section
# pastes rows + notes + matrix + footer verbatim.
TABLE_NOTES = {
    "opi6": [
        "\\* BOLT outputs keep the original text (`.bolt.org.text`) plus the",
        "reordered hot code, so their `.text` totals are not directly",
        "comparable to other variants.",
        "\\† ruff `lto-pgo` is blocked: the profile-use fat-LTO build stalls",
        "in rustc codegen of specific crates (six launches; see",
        "results/arm64-incidents.md).",
        "\\‡ ruff `lto-pgo-bolt` keeps its archived Dec-1 measurement of a",
        "pre-fix binary (csv source: `archived (a8e27ad)`); it measures",
        "fat-LTO + BOLT without effective PGO — see",
        "results/arm64-incidents.md.",
    ],
    "bz-vl": [
        "\\* BOLT outputs keep the original text (`.bolt.org.text`) plus the",
        "reordered hot code, so their `.text` totals are not directly",
        "comparable to other variants.",
        "\\† ruff `lto-pgo` and ruff `lto-pgo-bolt` are condemned: the",
        "profile-use fat-LTO hang is structural on this toolchain (see",
        'results/pgo-bolt-x86.md, "ruff finding"). The csv\'s "archived"',
        "ruff lto-pgo-bolt row is not container-era data and is not emitted",
        "here.",
    ],
}

def all_cells():
    """Every (app, scenario, variant) cell of the presented matrix, in order."""
    for app in APPS:
        for scn in SCENARIOS[app]:
            for v in VARIANTS:
                yield app, scn, v


def raw_path(raw_dir, app, variant, scn):
    return raw_dir / f"{app}-{variant}-{scn}.json"


def load_raw_median(f):
    """Same extraction as 60-report.py load(): hyperfine 2.0 schema, seconds."""
    r = json.loads(f.read_text())["results"][0]
    return r["summary"]["time_wall_clock"]["median"]


def gate_inventory(raw_dir, platform, problems):
    """Gate 1: exactly 33 raw JSONs, bijective with the measured cells, and
    each recording the platform's architecture."""
    files = sorted(raw_dir.glob("*.json"))
    if len(files) != 33:
        problems.append(
            f"GATE 1 (inventory) FAIL: expected exactly 33 raw JSON files in "
            f"{raw_dir}, found {len(files)}")
        return False
    measured = {c for c in all_cells() if c not in CELL_STATUS[platform]}
    expected = {f"{app}-{v}-{scn}.json" for app, scn, v in measured}
    found = {f.name for f in files}
    missing = sorted(expected - found)
    extra = sorted(found - expected)
    if missing:
        problems.append(f"GATE 1 (inventory) FAIL: measured cells with no raw "
                        f"file: {', '.join(missing)}")
    if extra:
        problems.append(f"GATE 1 (inventory) FAIL: raw files mapping to no "
                        f"measured cell: {', '.join(extra)}")
    if missing or extra:
        return False
    mismatches = []
    for f in files:
        try:
            arch = json.loads(f.read_text()).get("metadata", {}) \
                .get("platform", {}).get("architecture")
        except Exception as e:
            problems.append(f"GATE 1 (inventory) FAIL: {f.name} unreadable: {e}")
            continue
        if arch != PLATFORM_ARCH[platform]:
            mismatches.append((f.name, arch))
    if mismatches:
        want = PLATFORM_ARCH[platform]
        archs = {a for _, a in mismatches}
        if len(mismatches) == len(files) and len(archs) == 1 and None not in archs:
            problems.append(
                f"GATE 1 (inventory) FAIL: all {len(files)} raw JSONs record "
                f"architecture '{archs.pop()}', platform {platform} requires "
                f"'{want}' (wrong machine's raw dir?)")
        else:
            for name, arch in mismatches:
                problems.append(
                    f"GATE 1 (inventory) FAIL: {name} records architecture "
                    f"'{arch}', platform {platform} requires '{want}' "
                    "(wrong machine's raw dir?)")
    return not problems


def load_csv(results_dir, problems):
    """results.csv indexed by (app, scenario, variant); header validated.

    GATE 0 failures (unreadable file, header mismatch, duplicate
    (app, scenario, variant) key) append one-line problems and return {}.
    """
    path = results_dir / "results.csv"
    try:
        f = open(path, newline="")
    except OSError as e:
        problems.append(f"GATE 0 (csv) FAIL: cannot read {path}: {e}")
        return {}
    with f:
        reader = csv.DictReader(f)
        if reader.fieldnames != CSV_FIELDS:
            problems.append(
                f"GATE 0 (csv) FAIL: {path} header mismatch: got "
                f"{reader.fieldnames}, expected {CSV_FIELDS}")
            return {}
        indexed = {}
        for r in reader:
            key = (r["app"], r["scenario"], r["variant"])
            if key in indexed:
                problems.append(
                    f"GATE 0 (csv) FAIL: duplicate csv row for "
                    f"{key[0]}/{key[1]}/{key[2]}")
            indexed[key] = r
        return indexed


def gate_runs(rows, platform, problems):
    """GATE 6: every csv row backing a presented cell is usable.

    runs must record 30 and text_kb must be a non-empty number (an empty
    or non-numeric text_kb would crash emission). One GATE FAIL line per
    bad row.
    """
    for app, scn, v in all_cells():
        row = rows.get((app, scn, v))
        if row is None:
            continue
        if row["runs"] != "30":
            problems.append(
                f"GATE 6 (runs) FAIL {app}/{scn}/{v}: csv runs="
                f"{row['runs']!r}, expected 30")
        try:
            float(row["text_kb"])
        except ValueError:
            problems.append(
                f"GATE 6 (csv hygiene) FAIL {app}/{scn}/{v}: text_kb="
                f"{row['text_kb']!r}, expected a number")


def gate_values(platform, raw_dir, rows, problems, skip=()):
    """Gates 2–3 for the 33 measured cells; †/‡ presence rules.

    Cells in `skip` (bz-vl pgo-bolt cells the csv lacks, bound for the gate-4
    md fallback) are not csv-checked here. Returns per measured cell the
    median (seconds) and delta computed from raw with 60-report.py's exact
    float pipeline. Emission itself always uses csv values (csv is
    authoritative); these exist only to be compared.
    """
    raw_medians, raw_deltas = {}, {}
    for app, scn, v in all_cells():
        cell = f"{app}/{scn}/{v}"
        status = CELL_STATUS[platform].get((app, scn, v))
        f = raw_path(raw_dir, app, v, scn)
        key = (app, scn, v)
        if status == "†":
            if f.exists():
                problems.append(
                    f"GATE 3 FAIL {cell}: cell is † (blocked) but a raw file "
                    f"exists: {f.name} — update CELL_STATUS or remove the file")
            continue
        if status == "‡":
            if f.exists():
                problems.append(
                    f"GATE 3 FAIL {cell}: cell is ‡ (archived) but a raw file "
                    f"exists: {f.name} — a re-measure supersedes the archived "
                    f"row; update CELL_STATUS")
            row = rows.get(key)
            if row is None:
                problems.append(
                    f"GATE 3 FAIL {cell}: cell is ‡ but the csv has no row to "
                    f"take the archived value from")
            elif not row["source"].startswith("archived"):
                problems.append(
                    f"GATE 3 FAIL {cell}: cell is ‡ but csv source is "
                    f"'{row['source']}' (expected a row starting with "
                    f"'archived')")
            continue
        # Measured cell: raw must parse and agree with csv, string-exact.
        if key in skip:
            continue
        try:
            med_s = load_raw_median(f)
        except Exception as e:
            problems.append(f"GATE 2 FAIL {cell}: raw file unreadable: {e}")
            continue
        raw_medians[key] = med_s
        base_key = (app, scn, "baseline")
        base_s = raw_medians.get(base_key)
        if base_s is None:
            try:
                base_s = load_raw_median(raw_path(raw_dir, app, "baseline", scn))
                raw_medians[base_key] = base_s
            except Exception as e:
                problems.append(f"GATE 3 FAIL {cell}: baseline raw unreadable: {e}")
                continue
        # 60-report.py computes the delta in seconds; keep that exact pipeline.
        raw_deltas[key] = (med_s / base_s - 1) * 100
        row = rows.get(key)
        if row is None:
            problems.append(f"GATE 2 FAIL {cell}: no csv row for a measured cell")
            continue
        med_ms = f"{round(med_s * 1000, 1):.1f}"
        if med_ms != row["median_ms"]:
            problems.append(
                f"GATE 2 FAIL {cell} median_ms: computed={med_ms} "
                f"csv={row['median_ms']}")
        delta = f"{round(raw_deltas[key], 2)}"
        if delta != row["delta_pct_vs_baseline"]:
            problems.append(
                f"GATE 3 FAIL {cell} delta_pct_vs_baseline: "
                f"computed={delta} csv={row['delta_pct_vs_baseline']}")
    return raw_medians, raw_deltas


def parse_pgo_bolt_x86(results_dir, problems):
    """Gate 4 source: medians from results/pgo-bolt-x86.md's bench table.

    Returns {(app, scenario, variant): median_ms} for baseline and pgo-bolt
    rows (medians recorded at 1 decimal).
    """
    path = results_dir / "pgo-bolt-x86.md"
    medians = {}
    try:
        for line in path.read_text().splitlines():
            if not line.startswith("| "):
                continue
            parts = [p.strip() for p in line.strip().strip("|").split("|")]
            if len(parts) < 4 or parts[0] not in APPS:
                continue
            try:
                med = float(parts[3])
            except ValueError:
                continue
            if parts[2] in ("baseline", "pgo-bolt"):
                medians[(parts[0], parts[1], parts[2])] = med
    except OSError as e:
        problems.append(f"GATE 4 FAIL: cannot read {path}: {e}")
        return {}
    wanted = set()
    for app in APPS:
        for scn in SCENARIOS[app]:
            wanted.add((app, scn, "baseline"))
            wanted.add((app, scn, "pgo-bolt"))
    missing = sorted(wanted - set(medians))
    if missing:
        problems.append(
            f"GATE 4 FAIL: {path.name} bench table lacks rows for: "
            f"{', '.join(f'{a}/{s}/{k}' for a, s, k in missing)}")
        return {}
    return medians


def gate_pgo_bolt_x86(raw_deltas, rows, md_medians, problems):
    """Gate 4 (bz-vl only): cross-check computed pgo-bolt deltas against the
    committed x86 record at its 1-decimal median precision (tolerance 0.06 pp;
    the md medians are rounded to 0.1 ms, which the tolerance absorbs).

    Returns (footer source, fallback cells). The csv stays authoritative for
    emission while it has the pgo-bolt rows; a cell the csv lacks is emitted
    from the md instead (gates 2–3 skipped for it) and the footer says
    "fallback: results/pgo-bolt-x86.md".
    """
    fallback_cells = []
    for app in APPS:
        for scn in SCENARIOS[app]:
            cell = f"{app}/{scn}/pgo-bolt"
            key = (app, scn, "pgo-bolt")
            expected = (md_medians[(app, scn, "pgo-bolt")]
                        / md_medians[(app, scn, "baseline")] - 1) * 100
            if key not in rows:
                fallback_cells.append(key)
                continue
            computed = raw_deltas[key]
            if abs(round(computed, 2) - expected) > 0.06:
                problems.append(
                    f"GATE 4 FAIL {cell} delta vs results/pgo-bolt-x86.md: "
                    f"computed={round(computed, 2)} "
                    f"md-derived={round(expected, 2)} (tolerance 0.06 pp)")
    source = "csv"
    if fallback_cells:
        source = "fallback: results/pgo-bolt-x86.md"
    return source, fallback_cells


def fmt_int(x):
    # round() is Python's built-in: half-to-even (banker's rounding), so
    # a .5 value rounds to the nearest even integer (0.5 -> 0, 1.5 -> 2).
    return f"{int(round(float(x))):,}"


def fmt_delta(d):
    return f"{float(d):+.1f}%".replace("-", "\u2212")


def emit_table(platform, rows, md_medians, fallback_cells):
    """Main table + footnotes + matrix sentence. Assumes every gate passed.

    Cell grammar: baseline `median · .text`; every other cell `Δ% · .text`
    (Δ 1-decimal, .text from csv text_kb, `*` after the .text token on
    BOLT-family cells, best Δ% per row bolded — the Δ% only). A bz-vl
    fallback cell (csv lacks the row) has no text_kb to show and renders
    `Δ% · —*`.
    """
    lines = ["| Scenario | " + " | ".join(COLUMN_LABELS[v] for v in VARIANTS)
             + " |",
             "|---|" + "---|" * len(VARIANTS)]
    for app in APPS:
        for scn in SCENARIOS[app]:
            # Best-cell bolding: the most negative delta among numeric cells
            # (measured + ‡ archived). First cell in canonical order wins ties.
            deltas = {}
            for v in VARIANTS[1:]:
                key = (app, scn, v)
                status = CELL_STATUS[platform].get(key)
                if status == "‡":
                    deltas[v] = float(rows[key]["delta_pct_vs_baseline"])
                elif key in fallback_cells:
                    a = md_medians[(app, scn, "pgo-bolt")]
                    b = md_medians[(app, scn, "baseline")]
                    deltas[v] = (a / b - 1) * 100
                elif status is None:
                    deltas[v] = float(rows[key]["delta_pct_vs_baseline"])
            best_variant = min(deltas, key=deltas.get) if deltas else None
            cells = []
            for v in VARIANTS:
                key = (app, scn, v)
                status = CELL_STATUS[platform].get(key)
                if v == "baseline":
                    cells.append(f"{fmt_int(rows[key]['median_ms'])} \u00b7 "
                                 f"{fmt_int(rows[key]['text_kb'])}")
                elif status == "†":
                    cells.append("blocked\u2020")
                else:
                    marker, star = "", ""
                    if status == "‡":
                        delta = float(rows[key]["delta_pct_vs_baseline"])
                        marker = "\u2021"
                    elif key in fallback_cells:
                        a = md_medians[(app, scn, "pgo-bolt")]
                        b = md_medians[(app, scn, "baseline")]
                        delta = (a / b - 1) * 100
                    else:
                        delta = float(rows[key]["delta_pct_vs_baseline"])
                    if v in BOLT_VARIANTS:
                        star = "*"
                    d = fmt_delta(delta)
                    if v == best_variant:
                        d = f"**{d}**"
                    # README marker placement: the ‡ rides the delta (as
                    # README's −10.7%‡), the BOLT star rides the cell's last
                    # token after the .text size, so bold close and star never
                    # run together as three asterisks.
                    if key in fallback_cells:
                        text = "\u2014"  # csv lacks the row: no text_kb to show
                    else:
                        text = fmt_int(rows[key]["text_kb"])
                    cells.append(f"{d}{marker} \u00b7 {text}{star}")
            lines.append(f"| {scn} ({app}) | " + " | ".join(cells) + " |")
    lines.append("")
    lines.extend(TABLE_NOTES[platform])

    # Gate 5: matrix state, asserted before it is printed.
    n_dagger = sum(1 for s in CELL_STATUS[platform].values() if s == "†")
    n_ddagger = sum(1 for s in CELL_STATUS[platform].values() if s == "‡")
    measured = PRESENTED_CELLS - n_dagger - n_ddagger
    exp = EXPECTED_MATRIX[platform]
    if (measured, n_ddagger, n_dagger) != exp:
        sys.exit(f"GATE 5 FAIL: matrix composition {measured} measured / "
                 f"{n_ddagger} ‡ / {n_dagger} † != expected {exp} for "
                 f"{platform}")
    lines.append("")
    if platform == "opi6":
        lines.append(f"Matrix state: {PRESENTED_CELLS} presented cells — "
                     f"{measured} measured from raw + {n_ddagger} ‡ archived "
                     "(csv row, source \"archived (a8e27ad)\") + "
                     f"{n_dagger} † blocked.")
    else:
        lines.append(f"Matrix state: {PRESENTED_CELLS} presented cells — "
                     f"{measured} measured from raw + {n_dagger} † "
                     "blocked/condemned (the csv's \"archived\" ruff "
                     "lto-pgo-bolt row is not emitted).")
    return lines


def main():
    ap = argparse.ArgumentParser(
        description="Emit per-platform README-style results tables with "
                    "hard-fail cross-checks (see module docstring).")
    ap.add_argument("--platform", required=True, choices=sorted(PLATFORM_ARCH),
                    help="which machine's data the results dir must hold")
    ap.add_argument("--results-dir", default="results",
                    help="results directory, repo-relative (default: results)")
    args = ap.parse_args()

    root = Path(os.environ.get("RSEARCH_ROOT", "."))
    results_dir = root / args.results_dir
    raw_dir = results_dir / "raw"

    problems = []
    rows = load_csv(results_dir, problems)
    gate_runs(rows, args.platform, problems)
    # bz-vl only: pgo-bolt cells the csv lacks fall back to the committed x86
    # record (gate 4); gate 2 must not flag them missing first.
    fallback_candidates = set()
    if args.platform == "bz-vl" and rows:
        for app in APPS:
            for scn in SCENARIOS[app]:
                key = (app, scn, "pgo-bolt")
                if key not in rows:
                    fallback_candidates.add(key)
    ok = gate_inventory(raw_dir, args.platform, problems)
    raw_deltas, md_medians, fallback_source, fallback_cells = {}, {}, None, []
    if ok and rows:
        _, raw_deltas = gate_values(args.platform, raw_dir, rows, problems,
                                    skip=fallback_candidates)
        if args.platform == "bz-vl":
            md_medians = parse_pgo_bolt_x86(results_dir, problems)
            if md_medians and not problems:
                fallback_source, fallback_cells = gate_pgo_bolt_x86(
                    raw_deltas, rows, md_medians, problems)
                fallback_cells = sorted(fallback_candidates)

    if problems:
        for p in problems:
            print(p, file=sys.stderr)
        sys.exit(1)

    out = emit_table(args.platform, rows, md_medians, fallback_cells)
    out.append("")
    if args.platform == "bz-vl":
        out.append(f"pgo-bolt verification source: {fallback_source}")
    else:
        out.append("pgo-bolt verification source: csv (gates 2–3; the "
                   "results/pgo-bolt-x86.md cross-check applies to bz-vl only)")
    print("\n".join(out))


if __name__ == "__main__":
    main()
