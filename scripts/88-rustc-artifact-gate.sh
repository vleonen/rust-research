#!/usr/bin/env bash
# 88-rustc-artifact-gate.sh — artifact gate for the rustc-self-opt-2026-12
# study (methodology mirrors 85-artifact-gate.sh / gate-lib.sh).
#
# usage: 88-rustc-artifact-gate.sh <cell-tree> [parent-tree]
#   <cell-tree>   a preserved stage2 toolchain tree, e.g.
#                 rust/src/build/$TARGET_TRIPLE/stage2-rs-pgo
#   [parent-tree] REQUIRED when <cell-tree> is a BOLT output (its BOLT input
#                 tree); enables the lineage + smoke legs.
#
# Legs:
#   driver   librustc_driver-*.so resolved in <cell-tree>/lib (glob fallback);
#            sha256 + .text size recorded for the study record
#   rustc    the tree's bin/rustc executes `--version` with exit 0
#   relocs   (non-BOLT cells) x86_64: .rela.text MUST be present (driver
#            linked with -Wl,--emit-relocs; BOLT-ability prerequisite).
#            aarch64: .rela.text MUST be ABSENT — by design: the
#            PGO-instrumented driver is too large for veneer-resolvable
#            static relocs (results/segv-investigation.md).
#            BOLT outputs are exempt: the BOLT rewrite does not preserve
#            .rela.text (same rule as 85); their integrity legs are lineage
#            + smoke below.
#   lineage  (BOLT cells, parent given) |.bolt.org.text| == parent driver
#            |.text| size-EXACT (readelf -S on both) — the BOLT input
#            lineage fingerprint, same as 85/87. NOTE: this is a size
#            fingerprint; a same-size content corruption is caught by the
#            smoke leg, not by lineage (content-level byte-exactness did not
#            reproduce for BOLT outputs — results/pgo-relocs-research.md).
#   parent-sha stale-child check (BOLT cells; mirrors 85:110-116 / 87:83-90):
#            a previous artifact.pass records PARENT_SHA256 at bolt time; if
#            the parent driver's CURRENT sha256 differs, the child is stale.
#   smoke    (BOLT cells, parent given) the driver completes a real codegen
#            workload (memchr rlib compile; a missing memchr registry source
#            is a HARD fail, never a silent skip). BOLT outputs are
#            nondeterministically unreliable and are validated at landing,
#            not just at bench time.
#
# Evidence: results/raw-perf/rustc-self-opt-2026-12/gates/88-<cell>/
# (gate.json + summary.txt; never results/raw/). PASS stamps
# profiles/rustc/<cell>/artifact.pass (gate-lib stamp, sha256-bound).
#
# Env:
#   RSO_SMOKE=0    skip the BOLT smoke-compile leg (recorded as
#                  "smoke": "disabled" — NOT for production landings)
#   RSO_STAMP=0    skip stamp writing (controls/scratch runs)
#
# Exit codes: 0 pass; 1 fail; 2 usage; 3 missing inputs.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/env.sh"
. "$SCRIPT_DIR/gate-lib.sh"
. "$SCRIPT_DIR/rustc-self-opt-lib.sh"

usage() {
  cat >&2 <<'EOF'
usage: 88-rustc-artifact-gate.sh <cell-tree> [parent-tree]
  <cell-tree>    preserved stage2 tree (e.g. .../stage2-rs-pgo)
  [parent-tree]  BOLT input tree (required for BOLT outputs)
env:
  RSO_SMOKE=0    skip the BOLT smoke-compile leg (recorded as disabled)
  RSO_STAMP=0    skip stamp writing (controls/scratch runs)
EOF
}

[ $# -ge 1 ] && [ $# -le 2 ] || { usage; exit 2; }
TREE=$(readlink -f "$1") || { echo "88: cannot resolve tree: $1" >&2; exit 3; }
CELL=$(basename "$TREE")
PARENT=""
if [ $# -eq 2 ]; then
  PARENT=$(readlink -f "$2") || { echo "88: cannot resolve parent tree: $2" >&2; exit 3; }
fi

ARCH="$(uname -m)"
EVDIR=$(rso_gate_evdir "88-$CELL")
: > "$EVDIR/summary.txt"   # fresh summary; verdict lines from failed inputs persist per run

gate88_fail() { # <leg> <reason...>
  echo "EVIDENCE VERDICT=FAIL leg=$1" >> "$EVDIR/summary.txt"
  echo "88-FAIL [$CELL] $*" >&2
  exit 1
}

# ---- inputs (exit 3 = missing inputs; verdict recorded) ----------------------
[ -d "$TREE" ] || { echo "EVIDENCE VERDICT=FAIL reason=missing-input tree=$TREE" >> "$EVDIR/summary.txt"
  echo "88 [$CELL] tree missing: $TREE" >&2; exit 3; }
[ -x "$TREE/bin/rustc" ] || { echo "EVIDENCE VERDICT=FAIL reason=missing-input rustc=$TREE/bin/rustc" >> "$EVDIR/summary.txt"
  echo "88 [$CELL] no bin/rustc in tree: $TREE" >&2; exit 3; }
DRIVER=$(rso_driver "$TREE") || { echo "EVIDENCE VERDICT=FAIL reason=missing-input driver=$TREE/lib" >> "$EVDIR/summary.txt"
  echo "88 [$CELL] driver missing: no librustc_driver-*.so under $TREE/lib" >&2; exit 3; }

BOLT_MODE=0
if [ -n "$PARENT" ]; then
  BOLT_MODE=1
  [ -d "$PARENT" ] || { echo "EVIDENCE VERDICT=FAIL reason=missing-input parent=$PARENT" >> "$EVDIR/summary.txt"
    echo "88 [$CELL] parent tree missing: $PARENT" >&2; exit 3; }
  PDRIVER=$(rso_driver "$PARENT") || { echo "EVIDENCE VERDICT=FAIL reason=missing-input parent-driver=$PARENT/lib" >> "$EVDIR/summary.txt"
    echo "88 [$CELL] parent driver missing in $PARENT/lib" >&2; exit 3; }
elif [ -n "$(readelf -SW "$DRIVER" 2>/dev/null | awk '$2==".bolt.org.text"')" ]; then
  echo "EVIDENCE VERDICT=FAIL reason=missing-input parent-unspecified" >> "$EVDIR/summary.txt"
  echo "88 [$CELL] driver carries .bolt.org.text (a BOLT output) but no parent-tree was given - lineage cannot run" >&2
  exit 3
fi

# fresh run: clear this gate's own stale artifacts (the PREVIOUS stamp's
# PARENT_SHA256 is captured first — the stale-child check needs it)
STAMP_DIR="$PROFILES/rustc/$CELL"
PREV_PARENT_SHA=""
if [ -f "$STAMP_DIR/artifact.pass" ]; then
  PREV_PARENT_SHA=$(rso_stamp_field "$STAMP_DIR/artifact.pass" PARENT_SHA256)
fi
if [ "${RSO_STAMP:-1}" = 1 ]; then
  rm -f "$STAMP_DIR/artifact.pass"
fi
rm -f "$EVDIR/gate.json"
rm -rf "$EVDIR/smoke"   # fresh run: clear the stale smoke rundir incl. .skipped markers (finding 35)
echo "# rustc artifact gate 88: tree=$TREE parent=${PARENT:-none} arch=$ARCH (GATE_VERSION=$GATE_VERSION)" >> "$EVDIR/summary.txt"

# ---- leg: rustc executes ----------------------------------------------------
if ! "$TREE/bin/rustc" --version > "$EVDIR/rustc-version.txt" 2>&1; then
  gate88_fail rustc "bin/rustc --version failed: $TREE/bin/rustc"
fi
echo "EVIDENCE LEG=rustc state=pass version=$(cat "$EVDIR/rustc-version.txt")" >> "$EVDIR/summary.txt"

# ---- leg: driver identity ---------------------------------------------------
SHA=$(gate_sha "$DRIVER")
TEXT=$(gate_elf_section_size "$DRIVER" .text)
[ -n "$TEXT" ] || gate88_fail driver "no .text section in $DRIVER"
echo "EVIDENCE LEG=driver state=pass driver=$DRIVER size=$(stat -c %s "$DRIVER") text=$TEXT sha256=$SHA" >> "$EVDIR/summary.txt"

# ---- leg: parent-sha stale-child (BOLT cells; mirrors 85/87) ----------------
PARENT_SHA=""
if [ "$BOLT_MODE" = 1 ]; then
  PARENT_SHA=$(gate_sha "$PDRIVER")
  if [ -n "$PREV_PARENT_SHA" ]; then
    if [ "$PREV_PARENT_SHA" != "$PARENT_SHA" ]; then
      gate88_fail parent-sha "stale child: recorded PARENT_SHA256=$PREV_PARENT_SHA but parent driver's current sha256=$PARENT_SHA (parent was rebuilt after this BOLT cell)"
    fi
    echo "EVIDENCE LEG=parent-sha state=pass sha=$PARENT_SHA (matches the recorded bolt-time parent)" >> "$EVDIR/summary.txt"
  else
    echo "EVIDENCE LEG=parent-sha state=record sha=$PARENT_SHA (first landing - parent sha recorded into the stamp)" >> "$EVDIR/summary.txt"
  fi
fi

# ---- leg: relocs (non-BOLT cells only; arch-dependent, both by design) -------
# BOLT outputs are EXEMPT: the BOLT rewrite does not preserve .rela.text
# (85-artifact-gate.sh: "BOLT outputs: reloc check skipped"); their integrity
# leg is the lineage fingerprint + smoke below.
RELA_LABEL="skipped-bolt-output"
if [ "$BOLT_MODE" = 0 ]; then
  RELA=$( { readelf -SW "$DRIVER" 2>/dev/null | awk '$2==".rela.text"' || true; } | wc -l)
  case "$ARCH" in
    aarch64|arm64)
      if [ "$RELA" -ne 0 ]; then
        gate88_fail relocs "aarch64 driver carries .rela.text — unexpected: on aarch64 the driver is built WITHOUT --emit-relocs by design (veneer constraint, results/segv-investigation.md)"
      fi
      # by-design pass: no .rela.text expected on aarch64 (+lse, lld, no relocs)
      RELA_LABEL="absent"
      echo "EVIDENCE LEG=relocs state=pass rela_text=absent note=by-design-aarch64-no-emit-relocs (veneer constraint; see results/segv-investigation.md)" >> "$EVDIR/summary.txt"
      ;;
    *)
      if [ "$RELA" -eq 0 ]; then
        gate88_fail relocs "no .rela.text section (x86_64 driver must link with -Wl,--emit-relocs; BOLT-ability prerequisite)"
      fi
      RELA_LABEL="present"
      RELA_SIZE=$(gate_elf_section_size "$DRIVER" .rela.text)
      echo "EVIDENCE LEG=relocs state=pass rela_text=present size=$RELA_SIZE" >> "$EVDIR/summary.txt"
      ;;
  esac
else
  echo "EVIDENCE LEG=relocs state=skipped rela_text=not-preserved-by-bolt (input lineage checked instead)" >> "$EVDIR/summary.txt"
fi

# ---- leg: lineage (BOLT cells) ----------------------------------------------
BORG=""
PTEXT=""
if [ "$BOLT_MODE" = 1 ]; then
  BORG=$(gate_elf_section_size "$DRIVER" .bolt.org.text)
  [ -n "$BORG" ] || gate88_fail lineage "candidate has no .bolt.org.text section - not a BOLT output: $DRIVER"
  PTEXT=$(gate_elf_section_size "$PDRIVER" .text)
  [ -n "$PTEXT" ] || gate88_fail lineage "parent has no .text section: $PDRIVER"
  [ "$BORG" = "$PTEXT" ] || gate88_fail lineage \
    "lineage mismatch: |.bolt.org.text|=$BORG != parent |.text|=$PTEXT (parent file: $PDRIVER; provenance drift - candidate was not built from this parent)"
  echo "EVIDENCE LEG=lineage state=pass bolt_org_text=$BORG parent_text=$PTEXT parent_driver=$PDRIVER" >> "$EVDIR/summary.txt"
fi

# ---- leg: smoke codegen (BOLT cells) ----------------------------------------
SMOKE_STATE="not-applicable"
if [ "$BOLT_MODE" = 1 ]; then
  if [ "${RSO_SMOKE:-1}" = 0 ]; then
    SMOKE_STATE="disabled"
    echo "EVIDENCE LEG=smoke state=disabled note=RSO_SMOKE=0 (NOT for production landings)" >> "$EVDIR/summary.txt"
  else
    if ! rso_smoke_compile bin "$TREE/bin/rustc" "$EVDIR/smoke" "$CELL"; then
      gate88_fail smoke "BOLT driver failed the memchr codegen smoke workload (or the memchr registry source is missing) - see $EVDIR/smoke"
    fi
    if [ -f "$EVDIR/smoke/$CELL-regex-syntax.skipped" ]; then
      SMOKE_STATE="pass (regex-syntax skipped - no registry copy; recorded)"
      echo "EVIDENCE LEG=smoke state=pass note=regex-syntax-skipped-recorded rundir=$EVDIR/smoke" >> "$EVDIR/summary.txt"
    else
      SMOKE_STATE="pass"
      echo "EVIDENCE LEG=smoke state=pass rundir=$EVDIR/smoke" >> "$EVDIR/summary.txt"
    fi
  fi
fi

# ---- verdict ----------------------------------------------------------------
if [ "${RSO_STAMP:-1}" = 1 ]; then
  if [ "$BOLT_MODE" = 1 ]; then
    STAMP=$(gate_stamp_write rustc "$CELL" artifact "$SHA" \
      "TREE=$TREE" "PARENT_TREE=$PARENT" \
      "TEXT_SIZE=$TEXT" "BOLT_ORG_TEXT=$BORG" "ARCH=$ARCH" \
      "RELA_TEXT=skipped-bolt-output" "PARENT_SHA256=$PARENT_SHA" \
      "SMOKE=$SMOKE_STATE")
  else
    STAMP=$(gate_stamp_write rustc "$CELL" artifact "$SHA" \
      "TREE=$TREE" "TEXT_SIZE=$TEXT" "ARCH=$ARCH" "RELA_TEXT=$RELA_LABEL")
  fi
  STAMP_MSG="-> $STAMP"
else
  STAMP="(stamping disabled by RSO_STAMP=0)"
  STAMP_MSG="-> $STAMP"
fi
{
  printf '{\n  "gate": "88-rustc-artifact-gate", "cell": "%s", "tree": "%s", "arch": "%s",\n' "$CELL" "$TREE" "$ARCH"
  printf '  "driver": "%s", "driver_size": %s, "text_size": %s, "sha256": "%s",\n' \
    "$DRIVER" "$(stat -c %s "$DRIVER")" "$TEXT" "$SHA"
  printf '  "rela_text": "%s",\n' "$RELA_LABEL"
  if [ "$BOLT_MODE" = 1 ]; then
    printf '  "parent_tree": "%s", "parent_driver": "%s", "parent_text_size": "%s", "parent_sha256": "%s",\n' "$PARENT" "$PDRIVER" "$PTEXT" "$PARENT_SHA"
    printf '  "bolt_org_text_size": "%s", "lineage": "size-exact",\n' "$BORG"
    printf '  "smoke": "%s",\n' "$SMOKE_STATE"
    printf '  "stale_child_check": "%s"\n' "$([ -n "$PREV_PARENT_SHA" ] && echo pass || echo first-landing)"
  else
    printf '  "bolt": false\n'
  fi
  printf '}\n'
} > "$EVDIR/gate.json"
echo "EVIDENCE VERDICT=PASS" >> "$EVDIR/summary.txt"
echo "88-PASS [$CELL] $TREE (sha256=$SHA text=$TEXT$([ "$BOLT_MODE" = 1 ] && echo " bolt_org_text=$BORG lineage=ok smoke=$SMOKE_STATE")) $STAMP_MSG"
exit 0
