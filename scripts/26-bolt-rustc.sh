#!/usr/bin/env bash
# 26-bolt-rustc.sh — BOLT-optimize the librustc_driver of a preserved stage2
# cell (rustc-self-opt-2026-12 study; reworks the archived Phase 6b flow).
#
# usage: 26-bolt-rustc.sh <rs-base|rs-pgo>
#   parent tree : rust/src/build/$TARGET_TRIPLE/stage2-<parent>
#   output tree : rust/src/build/$TARGET_TRIPLE/stage2-<parent>-bolt
#   toolchain   : research2-rs-bolt (parent rs-base)
#                 research2-rs-pgo-bolt (parent rs-pgo)
#   profiles    : profiles/rustc-bolt-<parent>/   (gitignored)
#   logs        : logs/rustc-self-opt/            (gitignored)
# RSO_PARENT_TREE=<path> overrides the parent tree (verification hook; the
# production ladder always uses the cell-name mapping).
#
# WORKING RECIPE (validated Dec 2026) — prerequisites and gotchas:
#   1. The LLVM static libraries MUST be built with emit-relocs flags
#      (scripts/10-build-llvm.sh: -Wa,--emit-relocs + -Wl,--emit-relocs), and
#      on x86_64 the driver itself must carry -Wl,--emit-relocs (gate 88
#      asserts .rela.text). A driver linked against reloc-less LLVM libs
#      produces a BOLT-processed binary that deterministically miscompiles
#      SIMD-using crates (memchr: "Invalid size request on a scalable
#      vector") — see results/segv-investigation.md.
#   2. objcopy --strip-debug --keep-file-symbols on the driver avoids the
#      1.34 GB debuginfo OOM during instrumentation (peak ~25 GB RSS:
#      run with swap enabled).
#   3. jemalloc LD_PRELOAD applies ONLY to the llvm-bolt processes.
#   4. Training: full clean cargo build of ripgrep (one app suffices; the
#      training fdata is keyed by function name+block, collected from every
#      rustc process exit). Parallelism: TRAIN_JOBS (default 8, RS-A1
#      regime) — each rustc process maps the instrumented driver (~836 MB).
#   5. Do NOT execute the instrumented .so directly — it is a library.
#   6. BOLT on librustc_driver is nondeterministically unreliable — gate
#      90-rustc-driver-parity.sh validates EVERY output (training workload,
#      D8 instruction window, behavior) BEFORE any timing. Gate 88 checks
#      the landing (lineage + smoke).
#
# Env: TRAIN_JOBS (default 8), FORCE=1 (replace an existing output tree),
# DRYRUN=1 (print the resolved plan and touch nothing).
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/env.sh"
. "$SCRIPT_DIR/rustc-self-opt-lib.sh"

usage() {
  cat >&2 <<EOF
usage: 26-bolt-rustc.sh <rs-base|rs-pgo>
env:
  TRAIN_JOBS=<n>     training parallelism, default 8 (RS-A1)
  FORCE=1            replace an existing stage2-<parent>-bolt output tree
                     (parent stamps are STILL required; see below)
  RSO_SKIP_PARENT_STAMPS=1  bypass the parent-stamp requirement (controls
                     only; recorded in the run output)
  DRYRUN=1           print the resolved plan and touch nothing
  RSO_PARENT_TREE=<path>  parent tree override — override mode uses
                     NON-production toolchain names (research2-<parent>-bolt-ovr
                     / -gen); the production name is never linked or uninstalled
EOF
}

case "${1:-}" in
  rs-base) PARENT="rs-base" ;;
  rs-pgo)  PARENT="rs-pgo" ;;
  *) echo "error: parent cell must be rs-base|rs-pgo (got: '${1:-}')" >&2; usage; exit 2 ;;
esac

FORCE="${FORCE:-0}"
DRY="${DRYRUN:-}"
TRAIN_JOBS="${TRAIN_JOBS:-8}"   # RS-A1 regime (also matches the old recipe)
# RSO_PARENT_TREE override mode (controls/scratch): both toolchain names become
# non-production (-ovr suffixed) so the production name is never linked,
# relinked, or uninstalled (reviewer wave 3, finding 33)
OVR_MODE=0
if [ -n "${RSO_PARENT_TREE:-}" ]; then
  OVR_MODE=1
fi

PTREE="${RSO_PARENT_TREE:-$(rso_cell_tree "$PARENT")}"   # parent TREE path
OTREE="${PTREE}-bolt"
if [ "$OVR_MODE" = 1 ]; then
  TC="research2-${PARENT}-bolt-ovr"      # override name — production name untouched
else
  TC="research2-$([ "$PARENT" = rs-base ] && echo rs-bolt || echo rs-pgo-bolt)"
fi
GEN_TC="research2-${PARENT}-bolt-gen"   # temporary training shim (instrumented driver)
# override mode uses a suffixed BPROF so an override run can never delete
# the production cell's merged fdata (reviewer wave 3, finding 6-adoption)
if [ "$OVR_MODE" = 1 ]; then
  BPROF="$PROFILES/rustc-bolt-$PARENT-ovr"
else
  BPROF="$PROFILES/rustc-bolt-$PARENT"
fi
LOG="$(rso_logdir)"

# jemalloc path is multiarch-qualified (bz-vl x86_64; opi6 aarch64 for later);
# JEMALLOC_LIB overrides (opi6 v1.3 image carries the aarch64 default path)
case "$(uname -m)" in
  aarch64|arm64) JEMALLOC="${JEMALLOC_LIB:-/usr/lib/aarch64-linux-gnu/libjemalloc.so.2}" ;;
  *)             JEMALLOC="${JEMALLOC_LIB:-/usr/lib/x86_64-linux-gnu/libjemalloc.so.2}" ;;
esac

# refuse early when gate 88 would obviously fail: parent tree or driver missing
[ -d "$PTREE" ] || { echo "26: parent tree missing: $PTREE" >&2; exit 3; }
DRIVER=$(rso_driver "$PTREE") || {
  echo "26: no librustc_driver-*.so in $PTREE/lib - gate 88 would obviously fail, refusing" >&2
  exit 3
}
# the parent cell must have landed through gate 88; an rs-pgo parent
# additionally needs binding.pass (RS-A8b) — an rs-base parent is the
# binding REFERENCE and has no binding stamp of its own. FORCE does NOT
# bypass this (reviewer wave 3, finding 31): only RSO_SKIP_PARENT_STAMPS=1
# does (controls only; recorded).
STAMP_CELL=$(basename "$PTREE")
case "$PARENT" in
  rs-pgo)  REQUIRED_PARENT_STAMPS="artifact.pass binding.pass" ;;
  rs-base) REQUIRED_PARENT_STAMPS="artifact.pass" ;;
  *)       REQUIRED_PARENT_STAMPS="artifact.pass" ;;
esac
if [ "${RSO_SKIP_PARENT_STAMPS:-0}" = 1 ]; then
  echo "26: RSO_SKIP_PARENT_STAMPS=1 recorded — parent-stamp check bypassed (controls only; required stamps were: $REQUIRED_PARENT_STAMPS on $STAMP_CELL)" >&2
else
  for pst in $REQUIRED_PARENT_STAMPS; do
    if [ ! -f "$PROFILES/rustc/$STAMP_CELL/$pst" ]; then
      echo "26: parent cell $STAMP_CELL is missing required stamp '$pst' ($PROFILES/rustc/$STAMP_CELL/$pst) - run the gates on $PTREE first (RSO_SKIP_PARENT_STAMPS=1 to bypass, controls only)" >&2
      exit 3
    fi
  done
fi
# x86_64 precondition: the input driver must carry .rela.text (-Wl,--emit-relocs;
# BOLT-ability). aarch64 has NO such requirement — Phase B links WITHOUT
# --emit-relocs by design (veneer constraint; gate 88 asserts absence there).
case "$(uname -m)" in
  aarch64|arm64) : ;;
  *)
    if [ -z "$(readelf -SW "$DRIVER" 2>/dev/null | awk '$2==".rela.text"')" ]; then
      echo "26: parent driver has no .rela.text section - x86_64 BOLT requires a driver linked with -Wl,--emit-relocs: $DRIVER" >&2
      exit 3
    fi
    ;;
esac
[ -f "$JEMALLOC" ] || { echo "26: jemalloc not found at $JEMALLOC (required for llvm-bolt; override with JEMALLOC_LIB)" >&2; exit 3; }
command -v llvm-bolt >/dev/null 2>&1 || { echo "26: llvm-bolt not on PATH (env.sh LLVM_BIN)" >&2; exit 3; }
command -v merge-fdata >/dev/null 2>&1 || { echo "26: merge-fdata not on PATH (env.sh LLVM_BIN)" >&2; exit 3; }

if [ -e "$OTREE" ] && [ -z "$DRY" ] && [ "$FORCE" != 1 ]; then
  echo "26: output tree already exists: $OTREE (refusing to clobber; FORCE=1 to replace)" >&2
  exit 3
fi
BDRIVER="$OTREE/lib/$(basename "$DRIVER")"
VALDIR=""

# trap-flag initializations ABOVE the trap installation (reviewer nit)
GEN_LINKED=0
PROD_LINKED=0
OTREE_FINAL=0
DESTRUCTIVE=0

# failure hygiene: no instrumented driver reachable under ANY rustup name, no
# half-built output tree, and no scratch dirs left behind after a failed run.
# Flag semantics (reviewer wave 2, findings 23/24):
#   GEN_LINKED=1   armed immediately BEFORE the -gen rso_link_toolchain call
#                  (a die inside the call still triggers the trap uninstall)
#                  succeeded (DRYRUN exits before any linking, so the trap is
#                  a no-op there and DRYRUN touches no rustup state at all)
#   PROD_LINKED=1  set BEFORE the production rso_link_toolchain call, so a
#                  failure inside it still triggers the uninstall
#   OTREE_FINAL=1  set only after the optimized driver's final mv landed;
#                  a failure before that removes the half-built OTREE
#   DESTRUCTIVE=1  set at the top of the destructive section (production-name
#                  uninstall + stamp clear + rm -rf OTREE); a failure after
#                  that point uninstalls the production name even with
#                  PROD_LINKED=0 (it would be stale from an earlier run)
cleanup_26() {
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "$GEN_LINKED" = 1 ]; then
      rustup toolchain uninstall "$GEN_TC" >/dev/null 2>&1 || true
      echo "26: failure cleanup: unlinked instrumented training toolchain $GEN_TC" >&2
    fi
    if [ "$DESTRUCTIVE" = 1 ] && [ "$PROD_LINKED" != 2 ]; then
      rustup toolchain uninstall "$TC" >/dev/null 2>&1 || true
      echo "26: failure cleanup: unlinked production toolchain $TC (stale or half-landed)" >&2
    fi
    if [ "$OTREE_FINAL" != 1 ] && [ "$DESTRUCTIVE" = 1 ] && [ -d "$OTREE" ]; then
      rm -rf "$OTREE"
      echo "26: failure cleanup: removed half-built output tree $OTREE" >&2
    fi
  else
    if [ "$GEN_LINKED" = 1 ]; then
      rustup toolchain uninstall "$GEN_TC" >/dev/null 2>&1 || true
    fi
  fi
  if [ -n "$VALDIR" ] && [ -d "$VALDIR" ]; then
    rm -rf "$VALDIR"
  fi
  exit "$rc"
}
trap cleanup_26 EXIT

echo "26: parent cell   : $PARENT"
echo "26: parent tree   : $PTREE"
echo "26: parent driver : $DRIVER ($(stat -c %s "$DRIVER") bytes)"
echo "26: output tree   : $OTREE"
echo "26: toolchain     : $TC"
echo "26: profiles      : $BPROF"
echo "26: jemalloc      : $JEMALLOC"
echo "26: train         : ripgrep clean release build at -j $TRAIN_JOBS (RS-A1)"

if [ -n "$DRY" ]; then
  echo "DRY-RUN plan:"
  echo "  1. cp -r $PTREE -> $OTREE"
  echo "  2. objcopy --strip-debug --keep-file-symbols $DRIVER $BDRIVER"
  echo "  3. LD_PRELOAD=$JEMALLOC llvm-bolt \$BDRIVER -o \$BDRIVER.inst --instrument --instrumentation-file $BPROF/train --instrumentation-file-append-pid  (log: $LOG/26-inst.log)"
  echo "  4. rustup toolchain link $GEN_TC -> $OTREE (training shim, instrumented driver; +cargo ensure)"
  echo "  5. train: (cd $APPS/ripgrep && rm -rf target && RUSTUP_TOOLCHAIN=$GEN_TC cargo build -j $TRAIN_JOBS --release --ignore-rust-version)  (log: $LOG/26-train.log)"
  echo "  6. (cd $BPROF && merge-fdata train*.fdata > train-merged.fdata)"
  echo "  7. LD_PRELOAD=$JEMALLOC llvm-bolt $DRIVER -o \$BDRIVER.final --data $BPROF/train-merged.fdata --reorder-blocks=ext-tsp --reorder-functions=hfsort+  (log: $LOG/26-opt.log)"
  echo "  8. validate: memchr + regex-syntax rlib compiles via $OTREE/bin/rustc (production link only after this passes)"
  echo "  9. rustup toolchain link $TC -> $OTREE (PRODUCTION; +cargo ensure; verify rustc + cargo)"
  echo " 10. gates: 88 (landing) then 90 (parity) BEFORE any timing"
  exit 0
fi

# ---- destructive section (real runs only; dry exits above) --------------------
# sweep study gen/ovr shims left by crashed runs (SIGKILL bypasses EXIT traps
# — this sweep is the recovery); production names are never touched
rso_sweep_gen_ovr_shims
# reviewer wave 2, finding 21 + wave 3 finding 33: clear the cell's stamps
# BEFORE any rm -rf so a rebuilt/failed cell is never admitted by 70 on stale
# stamps. In OVERRIDE mode the production toolchain name is NEVER touched
# (override mode uses the -ovr name exclusively).
DESTRUCTIVE=1
if [ "$OVR_MODE" != 1 ]; then
  rustup toolchain uninstall "$TC" >/dev/null 2>&1 || true
fi
BOLT_CELL=$(basename "$OTREE")
mkdir -p "$PROFILES/rustc/$BOLT_CELL"
rm -f "$PROFILES/rustc/$BOLT_CELL/artifact.pass" \
      "$PROFILES/rustc/$BOLT_CELL/parity.pass"
echo "26: cleared stale stamps for cell $BOLT_CELL$([ "$OVR_MODE" = 1 ] && echo " (override mode: production name untouched)")"

mkdir -p "$BPROF"
# stale training profiles from any earlier run must never mix into this one
rm -f "$BPROF"/train*.fdata "$BPROF"/train-merged.fdata

# output tree = copy of the parent tree with a fresh stripped driver placed
# for instrumentation (bin/rustc + libstd + rustlib all inherited)
rm -rf "$OTREE"
cp -r "$PTREE" "$OTREE"

echo "=== step 1: fresh stripped driver copy (objcopy --strip-debug --keep-file-symbols)"
objcopy --strip-debug --keep-file-symbols "$DRIVER" "$BDRIVER"

echo "=== step 2: instrument (jemalloc preload on llvm-bolt only)"
LD_PRELOAD="$JEMALLOC" \
  llvm-bolt "$BDRIVER" -o "$BDRIVER.inst" \
  --instrument --instrumentation-file "$BPROF/train" \
  --instrumentation-file-append-pid > "$LOG/26-inst.log" 2>&1
mv "$BDRIVER.inst" "$BDRIVER"

echo "=== step 3: TRAINING toolchain link $GEN_TC -> $OTREE (+cargo ensure)"
# gen-name shim only: the instrumented driver must never be reachable under
# the production name while it writes fdata. GEN_LINKED is armed BEFORE the
# call (finding 34): a die inside the link still triggers the trap uninstall.
GEN_LINKED=1
rso_link_toolchain "$GEN_TC" "$OTREE"

echo "=== step 4: training (clean ripgrep build at -j $TRAIN_JOBS with the instrumented driver)"
# RS-A5 quiet check + ripgrep-train lock: serializes against 90's training
# leg; lock timeout 3600 s — expiry aborts loudly and is re-runnable
rso_wait_quiet "26 training ($PARENT)" || { echo "26: quiet check failed - aborting (re-run when quiet)" >&2; exit 3; }
rso_app_lock ripgrep 3600 || { echo "26: ripgrep lock busy - aborting (re-run later)" >&2; exit 3; }
rso_clean_cargo_build "$GEN_TC" ripgrep "$TRAIN_JOBS" "$LOG/26-train.log"
rso_app_unlock
tail -n 2 "$LOG/26-train.log"

echo "=== step 5: merging fdata"
(cd "$BPROF" && merge-fdata train*.fdata > train-merged.fdata)
echo "merged: $BPROF/train-merged.fdata ($(stat -c %s "$BPROF/train-merged.fdata") bytes)"

echo "=== step 6: BOLT optimize (from the pristine driver)"
mkdir -p /tmp/opencode
VALDIR=$(mktemp -d /tmp/opencode/26-final-val.XXXXXX)
LD_PRELOAD="$JEMALLOC" \
  llvm-bolt "$DRIVER" -o "$BDRIVER.final" \
  --data "$BPROF/train-merged.fdata" \
  --reorder-blocks=ext-tsp \
  --reorder-functions=hfsort+ > "$LOG/26-opt.log" 2>&1
mv "$BDRIVER.final" "$BDRIVER"
OTREE_FINAL=1   # the optimized driver has landed in the bolt tree

echo "=== step 7: post-rewrite validation compiles (memchr + regex-syntax)"
rso_smoke_compile bin "$OTREE/bin/rustc" "$VALDIR" final

echo "=== step 8: PRODUCTION toolchain link $TC -> $OTREE (+cargo ensure)"
# only now: the optimized driver completed the post-rewrite validation
PROD_LINKED=1   # armed before the call so an in-call failure still cleans up
rso_link_toolchain "$TC" "$OTREE"
PROD_LINKED=2   # landed

echo "--- verification through $TC:"
RUSTUP_TOOLCHAIN="$TC" rustc --version --verbose
RUSTUP_TOOLCHAIN="$TC" cargo --version

echo "26: $OTREE landed (toolchain $TC)."
echo "    NOW validate BEFORE any timing:"
echo "      88-rustc-artifact-gate.sh $OTREE $PTREE"
echo "      90-rustc-driver-parity.sh $OTREE $PTREE"
