#!/usr/bin/env bash
# 90-rustc-driver-parity.sh — BOLT driver parity verdict for the
# rustc-self-opt-2026-12 study (methodology mirrors 87-bolt-parity-gate.sh +
# gate-lib.sh). Run for EVERY BOLT driver BEFORE any timing.
#
# usage: 90-rustc-driver-parity.sh <bolt-tree> <parent-tree>
#   <bolt-tree>    BOLT output stage2 tree (e.g. .../stage2-rs-base-bolt)
#   <parent-tree>  its BOLT input stage2 tree (e.g. .../stage2-rs-base)
#
# Legs:
#   lineage   |.bolt.org.text| == parent driver |.text| size-EXACT (readelf -S)
#   parent-sha stale-child check (mirrors 87:83-90): parity.pass records
#             PARENT_SHA256 at bolt time; a mismatch with the parent driver's
#             current sha256 fails the gate
#   training  a clean ripgrep build with the BOLT toolchain completes
#             (exit 0; TRAIN_JOBS, default 8 RS-A1) — the archived recipe's
#             "validate every output" rule, since BOLT on librustc_driver is
#             nondeterministically unreliable
#   behavior  memchr + regex-syntax validation compiles (exit 0; a missing
#             memchr registry source or rc is a HARD fail, never a skip) and
#             `rustc --version --verbose` on BOTH toolchains
#   outputs   determinism check FIRST: the parent is run twice; if its own
#             outputs differ even after sorting, the verdict is INCONCLUSIVE
#             (exit 4 BEFORE the instruction leg — never a stamp, never a
#             quiet pass; mirrors 87). Otherwise the fixed compile's
#             stdout/stderr are compared on the stable representation.
#             Codegen evidence: the produced memchr/regex-syntax rlibs are
#             sha256-summed and byte-compared across parent-1/parent-2/
#             candidate and REPORTED (p1==p2 parent determinism; c1-vs-p1
#             byte-differences are expected for a BOLT layout and recorded,
#             not gated).
#   instr     interleaved perf-stat instruction counts (gate-lib legs, 1
#             warmup + RSO_REPS interleavings, default 5) on the fixed cheap
#             compile (clean tokei release build, cwd $APPS/tokei), BOLT vs
#             parent driver. UNPINNED legs (RS-A8b finding 29: instruction
#             counts are scheduling-independent; the 2-CPU scenario pin
#             forced cargo -j2 and ~10x wall for no benefit); counting is
#             task-scoped (bz-vl's perf_event_paranoid=2 blocks CPU-wide
#             opens). Legs take the RS-A5 quiet check and the study-dir
#             tokei lock (finding 25);
#             deviation must stay inside the D8 asymmetric window
#             [-5%, +2%] (a BOLT layout may legitimately reduce instructions;
#             > +2% or < -5% fails).
#
# Toolchains: RSO_BOLT_TC / RSO_PARENT_TC env overrides win (controls point
#   them at scratch views under logs/rustc-self-opt/controls/); otherwise a
#   temporary rso-auto-* toolchain is linked idempotently and unlinked again
#   when the gate exits successfully. The gate writes only bin/cargo into a
#   tree via cargo-ensure (no other tree writes).
#
# Evidence: results/raw-perf/rustc-self-opt-2026-12/gates/90-<cell>/
# (parity.json + tokei-compile.json + summary.txt + behavior rundir; never
# results/raw/). RSO_EVDIR=<name> renames the evidence dir (controls use
# scratch-named dirs). PASS stamps profiles/rustc/<cell>/parity.pass;
# RSO_STAMP=0 skips stamp writing (controls/scratch runs). A fresh run
# clears the gate's own stale artifacts (parity.pass, parity.json).
#
# Exit codes: 0 PASS; 1 FAIL; 2 usage; 3 missing inputs / workload failure;
#             4 INCONCLUSIVE.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/env.sh"
. "$SCRIPT_DIR/gate-lib.sh"
. "$SCRIPT_DIR/rustc-self-opt-lib.sh"

usage() {
  cat >&2 <<'EOF'
usage: 90-rustc-driver-parity.sh <bolt-tree> <parent-tree>
env:
  RSO_BOLT_TC=<name>    toolchain for the BOLT tree (override; else rso-auto-bolt)
  RSO_PARENT_TC=<name>  toolchain for the parent tree (override; else rso-auto-parent)
  RSO_REPS=<n>          interleavings for the instr leg (default 5; min 3)
  TRAIN_JOBS=<n>        ripgrep training-workload parallelism (default 8, RS-A1)
  RSO_EVDIR=<name>      evidence dir name under gates/ (controls use scratch names)
  RSO_STAMP=0           skip stamp writing (controls/scratch runs)
  PERF_MODE             native (default) | skip | <perf-binary-path>  [gate-lib]
EOF
}

[ $# -eq 2 ] || { usage; exit 2; }
BOLT_TREE=$(readlink -f "$1")   || { echo "90: cannot resolve bolt tree: $1" >&2; exit 3; }
PARENT_TREE=$(readlink -f "$2") || { echo "90: cannot resolve parent tree: $2" >&2; exit 3; }
CELL=$(basename "$BOLT_TREE")
TRAIN_JOBS="${TRAIN_JOBS:-8}"
REPS="${RSO_REPS:-5}"

EVNAME="${RSO_EVDIR:-90-$CELL}"
case "$EVNAME" in
  */*|.|..|.[.]*) echo "90: RSO_EVDIR must be a plain directory name (no '/', no pure-dot names): '$EVNAME'" >&2; exit 2 ;;
esac
EVDIR=$(rso_gate_evdir "$EVNAME")
rm -rf "$EVDIR/behavior"   # fresh run: clear the stale behavior rundir (finding 35)
rm -f "$EVDIR/tokei-compile.json" "$EVDIR/parity.json"   # fresh run: stale leg artifacts
: > "$EVDIR/summary.txt"   # fresh summary; verdict lines from failed inputs persist per run
verdict_line() { echo "EVIDENCE VERDICT=$1" >> "$EVDIR/summary.txt"; }

gate90_fail() { # <leg> <reason...>
  echo "EVIDENCE VERDICT=FAIL leg=$1" >> "$EVDIR/summary.txt"
  echo "90-FAIL [$CELL] $*" >&2
  exit 1
}

# shim hygiene (finding 27): drop this PID's stale tracking file and uninstall
# any minted rso-auto-* shims on EVERY exit path (EXIT trap; idempotent)
rm -f "$RSEARCH_ROOT/logs/rustc-self-opt/.minted-tcs-$$"
trap rso_minted_cleanup EXIT

# ---- inputs (exit 3 = missing inputs) ---------------------------------------
[ -d "$BOLT_TREE" ]   || { verdict_line "FAIL reason=missing-input bolt-tree=$BOLT_TREE"
  echo "90 [$CELL] bolt tree missing: $BOLT_TREE" >&2; exit 3; }
[ -d "$PARENT_TREE" ] || { verdict_line "FAIL reason=missing-input parent-tree=$PARENT_TREE"
  echo "90 [$CELL] parent tree missing: $PARENT_TREE" >&2; exit 3; }
CDRIVER=$(rso_driver "$BOLT_TREE")   || { verdict_line "FAIL reason=missing-input bolt-driver"
  echo "90 [$CELL] driver missing in $BOLT_TREE/lib" >&2; exit 3; }
PDRIVER=$(rso_driver "$PARENT_TREE") || { verdict_line "FAIL reason=missing-input parent-driver"
  echo "90 [$CELL] parent driver missing in $PARENT_TREE/lib" >&2; exit 3; }
[ -x "$BOLT_TREE/bin/rustc" ]   || { verdict_line "FAIL reason=missing-input bolt-rustc"
  echo "90 [$CELL] no bin/rustc in $BOLT_TREE" >&2; exit 3; }
[ -x "$PARENT_TREE/bin/rustc" ] || { verdict_line "FAIL reason=missing-input parent-rustc"
  echo "90 [$CELL] no bin/rustc in $PARENT_TREE" >&2; exit 3; }
[ -d "$APPS/ripgrep" ] || { verdict_line "FAIL reason=missing-input ripgrep-dir"
  echo "90: app dir missing: $APPS/ripgrep" >&2; exit 3; }

# fresh run: clear this gate's own stale artifacts — but capture the PREVIOUS
# parity.pass PARENT_SHA256 first (the stale-child leg needs it)
STAMP_DIR="$PROFILES/rustc/$CELL"
PREV_PARENT_SHA=""
if [ -f "$STAMP_DIR/parity.pass" ]; then
  PREV_PARENT_SHA=$(rso_stamp_field "$STAMP_DIR/parity.pass" PARENT_SHA256)
fi
if [ "${RSO_STAMP:-1}" = 1 ]; then
  rm -f "$STAMP_DIR/parity.pass"
fi
echo "# rustc driver parity gate 90: bolt=$BOLT_TREE parent=$PARENT_TREE reps=$REPS train_jobs=$TRAIN_JOBS perf_mode=${PERF_MODE:-native} (GATE_VERSION=$GATE_VERSION)" >> "$EVDIR/summary.txt"
INCONCLUSIVE=""

# ---- toolchains -------------------------------------------------------------
BOLT_TC=$(rso_ensure_toolchain "$BOLT_TREE" BOLT)
PARENT_TC=$(rso_ensure_toolchain "$PARENT_TREE" PARENT)
echo "EVIDENCE TOOLCHAIN bolt=$BOLT_TC ($BOLT_TREE) parent=$PARENT_TC ($PARENT_TREE)" >> "$EVDIR/summary.txt"

# ---- leg: lineage (static) ---------------------------------------------------
BORG=$(gate_elf_section_size "$CDRIVER" .bolt.org.text)
PTEXT=$(gate_elf_section_size "$PDRIVER" .text)
if [ -z "$BORG" ]; then
  gate90_fail lineage "candidate has no .bolt.org.text section - not a BOLT output: $CDRIVER"
fi
if [ -z "$PTEXT" ]; then
  gate90_fail lineage "parent has no .text section: $PDRIVER"
fi
if [ "$BORG" != "$PTEXT" ]; then
  gate90_fail lineage "lineage mismatch: |.bolt.org.text|=$BORG != parent |.text|=$PTEXT (parent file: $PDRIVER; provenance drift)"
fi
echo "EVIDENCE LEG=lineage state=pass bolt_org_text=$BORG parent_text=$PTEXT" >> "$EVDIR/summary.txt"

# ---- leg: parent-sha stale-child (mirrors 87:83-90) ---------------------------
PARENT_SHA=$(gate_sha "$PDRIVER")
if [ -n "$PREV_PARENT_SHA" ]; then
  if [ "$PREV_PARENT_SHA" != "$PARENT_SHA" ]; then
    gate90_fail parent-sha "stale child: recorded PARENT_SHA256=$PREV_PARENT_SHA but parent driver's current sha256=$PARENT_SHA (parent was rebuilt after this BOLT cell)"
  fi
  echo "EVIDENCE LEG=parent-sha state=pass sha=$PARENT_SHA (matches the recorded bolt-time parent)" >> "$EVDIR/summary.txt"
else
  echo "EVIDENCE LEG=parent-sha state=record sha=$PARENT_SHA (first landing - parent sha recorded into the stamp)" >> "$EVDIR/summary.txt"
fi

# ---- leg: training workload --------------------------------------------------
# RS-A5 quiet check + ripgrep-train lock (serializes against 26's training;
# timeout 3600 s — expiry aborts loudly and is re-runnable, never a false pass)
rso_wait_quiet "90 training ($CELL)" || { verdict_line "FAIL reason=not-quiet"
  echo "90-FAIL [$CELL] quiet check failed after 15 min - nothing stamped" >&2; exit 3; }
rso_app_lock ripgrep 3600 || { verdict_line "FAIL reason=ripgrep-lock-busy"
  echo "90-FAIL [$CELL] ripgrep-train lock busy - nothing stamped" >&2; exit 3; }
echo "=== 90 [$CELL] leg training: clean ripgrep build with the BOLT toolchain (-j $TRAIN_JOBS)"
if ! rso_clean_cargo_build "$BOLT_TC" ripgrep "$TRAIN_JOBS" "$EVDIR/training-ripgrep.log"; then
  tail -n 10 "$EVDIR/training-ripgrep.log" >&2 || true
  rso_app_unlock
  gate90_fail training "clean ripgrep build FAILED with the BOLT toolchain ($BOLT_TC) - see $EVDIR/training-ripgrep.log"
fi
rso_app_unlock
echo "EVIDENCE LEG=training state=pass toolchain=$BOLT_TC jobs=$TRAIN_JOBS log=$EVDIR/training-ripgrep.log" >> "$EVDIR/summary.txt"

# ---- legs: behavior + outputs (determinism first) -----------------------------
RUNDIR="$EVDIR/behavior"
gate90_behavior() { # <tc> <tag> — rustc --version --verbose + smoke compiles
  local tc="$1" tag="$2" rc=0
  RUSTUP_TOOLCHAIN="$tc" rustc --version --verbose \
    > "$RUNDIR/$tag-version.out" 2> "$RUNDIR/$tag-version.err" || rc=$?
  echo "$rc" > "$RUNDIR/$tag-version.rc"
  rso_smoke_compile tc "$tc" "$RUNDIR" "$tag" || return 1
  return 0
}
mkdir -p "$RUNDIR"
for TAG in p1 p2; do
  if ! gate90_behavior "$PARENT_TC" "$TAG"; then
    gate90_fail behavior "parent toolchain behavior run failed ($TAG) - see $RUNDIR"
  fi
done
if ! gate90_behavior "$BOLT_TC" c1; then
  gate90_fail behavior "BOLT toolchain behavior run failed (c1) - see $RUNDIR"
fi
# behavior leg: the version rc and the memchr rc MUST exist and be 0 (a
# missing memchr rc is a FAIL, never a skip); regex-syntax may be recorded
# as skipped (no registry copy) without failing the leg
BEH_OK=1
for TAG in p1 p2 c1; do
  for S in -version -memchr -regex-syntax; do
    if [ ! -f "$RUNDIR/$TAG$S.rc" ]; then
      if [ "$S" = "-regex-syntax" ] && [ -f "$RUNDIR/$TAG$S.skipped" ]; then
        continue   # recorded skip: no registry copy
      fi
      BEH_OK=0
      echo "EVIDENCE LEG=behavior tag=$TAG stream=$S state=missing-rc" >> "$EVDIR/summary.txt"
      continue
    fi
    [ "$(cat "$RUNDIR/$TAG$S.rc")" = "0" ] || { BEH_OK=0;
      echo "EVIDENCE LEG=behavior tag=$TAG stream=$S state=nonzero-rc" >> "$EVDIR/summary.txt"; }
  done
done
[ "$BEH_OK" = 1 ] || gate90_fail behavior "behavior run failed (nonzero or missing rc for version/memchr) - see $RUNDIR"
echo "EVIDENCE LEG=behavior state=pass rundir=$RUNDIR" >> "$EVDIR/summary.txt"

# ---- leg: codegen evidence (rlib byte comparison, report + determinism) ------
# sha256 of every produced rlib, parent self-comparison (p1 vs p2 — a
# deterministic compiler must produce identical rlibs), and candidate vs
# parent (byte differences are EXPECTED for a BOLT layout — recorded, not
# gated).
RLIB_TABLE=""
for CRATE_SUFFIX in -memchr.rlib -regex-syntax.rlib; do
  ROW="$CRATE_SUFFIX:"
  for TAG in p1 p2 c1; do
    F="$RUNDIR/$TAG$CRATE_SUFFIX"
    if [ -f "$F" ]; then
      S=$(gate_sha "$F")
      ROW="$ROW $TAG=$S"
    else
      ROW="$ROW $TAG=absent"
    fi
  done
  RLIB_TABLE="$RLIB_TABLE\n$ROW"
  if [ -f "$RUNDIR/p1$CRATE_SUFFIX" ] && [ -f "$RUNDIR/p2$CRATE_SUFFIX" ]; then
    if cmp -s "$RUNDIR/p1$CRATE_SUFFIX" "$RUNDIR/p2$CRATE_SUFFIX"; then
      echo "EVIDENCE LEG=rlib crate=$CRATE_SUFFIX parent_determinism=byte-identical" >> "$EVDIR/summary.txt"
    else
      echo "EVIDENCE LEG=rlib crate=$CRATE_SUFFIX parent_determinism=DIFFERS (recorded)" >> "$EVDIR/summary.txt"
    fi
  fi
  if [ -f "$RUNDIR/p1$CRATE_SUFFIX" ] && [ -f "$RUNDIR/c1$CRATE_SUFFIX" ]; then
    if cmp -s "$RUNDIR/p1$CRATE_SUFFIX" "$RUNDIR/c1$CRATE_SUFFIX"; then
      echo "EVIDENCE LEG=rlib crate=$CRATE_SUFFIX candidate_vs_parent=byte-identical (recorded)" >> "$EVDIR/summary.txt"
    else
      echo "EVIDENCE LEG=rlib crate=$CRATE_SUFFIX candidate_vs_parent=differs (expected for a BOLT layout; recorded)" >> "$EVDIR/summary.txt"
    fi
  fi
done
printf "EVIDENCE LEG=rlib table:%b\n" "$RLIB_TABLE" >> "$EVDIR/summary.txt"

# determinism check first: parent self-comparison on version + compile streams
DET_MODE=""
DET_STREAMS_OK=1
for S in -version.out -version.err -memchr.out -memchr.err; do
  [ -f "$RUNDIR/p1$S" ] && [ -f "$RUNDIR/p2$S" ] || \
    gate90_fail behavior "missing parent stream file(s) $RUNDIR/p1$S / p2$S - cannot compare"
  if ! gate_text_compare "$RUNDIR/p1$S" "$RUNDIR/p2$S" "$RUNDIR/sorted"; then
    DET_STREAMS_OK=0
  fi
done
if [ "$DET_STREAMS_OK" = 1 ]; then
  DET_MODE=$GATE_TEXT_MODE
  echo "EVIDENCE LEG=determinism state=pass mode=$DET_MODE" >> "$EVDIR/summary.txt"
else
  echo "EVIDENCE LEG=determinism state=inconclusive reason=parent-unstable" >> "$EVDIR/summary.txt"
  INCONCLUSIVE="parent outputs unstable even after sorting - byte-identity cannot be proven"
fi

# outputs leg (only meaningful when the parent is deterministic): the fixed
# compile's stdout/stderr compared against the parent toolchain's
OUT_RUN=0
if [ -z "$INCONCLUSIVE" ]; then
  OUT_OK=1
  for S in -version.out -version.err -memchr.out -memchr.err; do
    [ -f "$RUNDIR/p1$S" ] && [ -f "$RUNDIR/c1$S" ] || \
      gate90_fail outputs "missing stream file(s) $RUNDIR/p1$S / c1$S - cannot compare"
    if ! gate_text_compare "$RUNDIR/p1$S" "$RUNDIR/c1$S" "$RUNDIR/sorted"; then
      OUT_OK=0
      echo "EVIDENCE LEG=outputs stream=$S state=FAIL" >> "$EVDIR/summary.txt"
    else
      echo "EVIDENCE LEG=outputs stream=$S state=pass mode=$GATE_TEXT_MODE" >> "$EVDIR/summary.txt"
    fi
  done
  [ "$OUT_OK" = 1 ] || gate90_fail outputs "BOLT toolchain fixed-compile output differs from parent (see LEG=outputs lines above; rundir $RUNDIR)"
  OUT_RUN=1
  echo "EVIDENCE LEG=outputs state=pass note=fixed-compile stdout/stderr compared on stable repr" >> "$EVDIR/summary.txt"
fi

# INCONCLUSIVE short-circuit (mirrors 87): unstable parent outputs exit 4
# BEFORE the instruction leg — nothing stamped, never a quiet pass
if [ -n "$INCONCLUSIVE" ]; then
  verdict_line "INCONCLUSIVE reason=determinism"
  echo "90-INCONCLUSIVE [$CELL] $INCONCLUSIVE - nothing stamped (other-leg evidence in $EVDIR)" >&2
  exit 4
fi

# ---- leg: instr (D8 asymmetric window [-5%, +2%]) -----------------------------
LEG_CWD="$APPS/tokei"   # the COMPILE runs in the app dir; legs UNPINNED (finding 29)
# RS-A5 quiet check + tokei lock (serializes against 70/89; timeout 3600 s)
rso_wait_quiet "90 instr ($CELL)" || { verdict_line "FAIL reason=not-quiet"
  echo "90-FAIL [$CELL] quiet check failed after 15 min - nothing stamped" >&2; exit 3; }
rso_app_lock tokei 3600 || { verdict_line "FAIL reason=compile-lock-busy"
  echo "90-FAIL [$CELL] tokei compile lock busy - nothing stamped" >&2; exit 3; }
CMD_BOLT=$(rso_compile_cmd "$BOLT_TC")
CMD_PARENT=$(rso_compile_cmd "$PARENT_TC")

if OUT=$(rso_perf_pair "$CMD_PARENT" "$CMD_BOLT" "$LEG_CWD" "" "tokei-compile" "$EVDIR" "$REPS"); then
  PERF_RC=0
else
  PERF_RC=$?
fi
if [ "$PERF_RC" -eq 9 ]; then
  verdict_line "INCONCLUSIVE reason=perf-unavailable"
  echo "90-INCONCLUSIVE [$CELL] perf unavailable - instruction-parity leg cannot run - nothing stamped" >&2
  exit 4
elif [ "$PERF_RC" -ne 0 ]; then
  rso_app_unlock
  verdict_line "FAIL reason=workload-failed-under-perf"
  echo "90-FAIL [$CELL] compile workload failed under perf stat (see $EVDIR/summary.txt and the leg log)" >&2
  exit 3
fi
rso_app_unlock
RATIO=${OUT#RATIO=}; RATIO=${RATIO%% *}
DEV=$(awk -v r="$RATIO" 'BEGIN{printf "%.6f", r-1}')
echo "EVIDENCE LEG=instr ratio=$RATIO dev=$DEV window=D8[-5pct,+2pct] $OUT" >> "$EVDIR/summary.txt"
if awk -v d="$DEV" 'BEGIN{exit !(d > 0.02)}'; then
  gate90_fail instr "BOLT driver instructions exceed +2% over parent (dev=+$DEV, outside D8)"
fi
if awk -v d="$DEV" 'BEGIN{exit !(d < -0.05)}'; then
  gate90_fail instr "BOLT driver instructions more than 5% below parent (dev=$DEV, outside the D8 [-5%,+2%] window)"
fi
NOTE=""
if awk -v d="$DEV" 'BEGIN{exit !(d > 0.01)}'; then
  NOTE="INSTR_NOTE=dev-in-warning-band-1-2pct"
  echo "90-WARN [$CELL] instruction deviation in the 1-2% over-parent warning band (dev=+$DEV)"
fi
if awk -v d="$DEV" 'BEGIN{exit !(d < 0)}'; then
  NOTE="INSTR_NOTE=faster-than-parent-in-D8-window dev=$DEV"
  echo "90-NOTE [$CELL] BOLT driver faster than parent, within the D8 window (dev=$DEV)"
fi

# ---- verdict ------------------------------------------------------------------
CSHA=$(gate_sha "$CDRIVER")
if [ "${RSO_STAMP:-1}" = 1 ]; then
  STAMP=$(gate_stamp_write rustc "$CELL" parity "$CSHA" \
    "BOLT_TREE=$BOLT_TREE" "PARENT_TREE=$PARENT_TREE" \
    "PARENT_DRIVER=$PDRIVER" "PARENT_TEXT=$PTEXT" "BOLT_ORG_TEXT=$BORG" \
    "PARENT_SHA256=$PARENT_SHA" \
    "INSTR_RATIO=$RATIO" "INSTR_DEV=$DEV" "INSTR_WINDOW=D8[-5pct,+2pct]" \
    ${NOTE:+"$NOTE"})
  STAMP_MSG="-> $STAMP"
else
  STAMP="(stamping disabled by RSO_STAMP=0)"
  STAMP_MSG="-> $STAMP"
fi
{
  printf '{\n  "gate": "90-rustc-driver-parity", "cell": "%s",\n' "$CELL"
  printf '  "bolt_tree": "%s", "parent_tree": "%s",\n' "$BOLT_TREE" "$PARENT_TREE"
  printf '  "driver": "%s", "sha256": "%s",\n' "$CDRIVER" "$CSHA"
  printf '  "lineage": {"bolt_org_text": %s, "parent_text": %s},\n' "$BORG" "$PTEXT"
  printf '  "parent_sha256": "%s", "stale_child_check": "%s",\n' "$PARENT_SHA" "$([ -n "$PREV_PARENT_SHA" ] && echo pass || echo first-landing)"
  printf '  "training": "pass", "behavior": "pass",\n'
  printf '  "rlib_codegen_evidence": "see summary LEG=rlib (report-only)",\n'
  printf '  "outputs_leg_ran": %s,\n' "$([ "$OUT_RUN" = 1 ] && echo true || echo false)"
  printf '  "instr": {"ratio": %s, "dev": %s, "window": "D8[-5pct,+2pct]", "details": "tokei-compile.json"}\n' "$RATIO" "$DEV"
  printf '}\n'
} > "$EVDIR/parity.json"
echo "EVIDENCE VERDICT=PASS" >> "$EVDIR/summary.txt"
rso_minted_cleanup   # unlink per-invocation rso-auto-* shims on success
echo "90-PASS [$CELL] BOLT driver parity demonstrated (instr dev=$DEV, lineage ok, training ok, outputs leg ran=$([ "$OUT_RUN" = 1 ] && echo yes || echo no)) $STAMP_MSG"
exit 0
