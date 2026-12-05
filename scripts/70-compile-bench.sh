#!/usr/bin/env bash
# 70-compile-bench.sh — rustc-self-opt-2026-12 study harness: clean-release
# compile wall time, 4 apps x 5 research2 toolchains, ONE hyperfine JSON per
# cell (compile-<app>-<tc>.json) under results/raw-perf/rustc-self-opt-2026-12/
# (NEVER results/raw/ — Gate 1 of 61-unified-tables.py expects exactly 33
# files there).
#
# Bench regime (RS-A5, user-approved deviation): legs run UNPINNED at cargo's
# default -j under a strict pre-leg quiet check — load1 < max(2, nproc/4)
# AND no cargo/rustc/hyperfine processes — blocking up to 15 min (sleep 30
# between checks); a leg that still cannot start fails with a
# .leg-failed-<app>-<tc> marker and the remaining legs continue. Pinned -j2
# was evaluated and REJECTED (~10x wall; destroys the parallel-efficiency
# regime in which the archived-era numbers live). Optional knobs:
#   BENCH_PIN_CPUS=<cpus>  wrap each workload in `taskset -c ...` (needed
#                          for the opi6 U10 pinned legs; unset = unpinned)
#   CARGO_JOBS=<n>         exported to the workload as CARGO_BUILD_JOBS
# scenarios.sh is sourced ONLY for the app registry helpers (app_bin); leg
# pinning comes solely from BENCH_PIN_CPUS.
#
# Stamp gating (reviewer wave: 70 admits only gated cells): a cell runs only
# when its toolchain's stamp dir profiles/rustc/<cell>/ carries artifact.pass,
# plus binding.pass for the pgo/thin toolchains and parity.pass for the bolt
# toolchains (map via rso_stamp_dir_for_tc). The refused leg is named loudly.
# The gated driver sha256 is recorded next to the JSON as a
# compile-<app>-<tc>.driver-sha256 sidecar.
#
# cv gate (RS-A6): per-leg cv% = 100 * stddev/mean of hyperfine's wall-clock
# summary; cv > 5 -> the JSON is deleted and the leg rerun ONCE; still > 5
# -> the JSON is kept and a .cv-flag-<app>-<tc> marker records the outlier
# (tokei may sit near 5% legitimately). A clean leg clears stale markers.
#
# Leg order (reviewer wave): app-major (for APP { for TC }) so a toolchain's
# legs run temporally adjacent to its rs-base anchor — vs-base deltas
# compare temporally adjacent measurements (RS-A5 unpinned regime).
#
# Concurrency: every builder of an app target dir holds the PER-APP
# study-dir flock (.lock-<app>, e.g. .lock-ripgrep / .lock-tokei) for the
# duration of its leg — 70's own legs, 25/26 training, 89 Leg B and 90's
# tokei/training legs — so two builders can never share $APPS/<app>/target.
#
# Reruns are resumable: existing JSONs are skipped (delete to re-measure).
# Env: RUNS (default 5), DRYRUN=1 (print planned legs + toolchain/stamp
# state, touch nothing), TOOLCHAINS (space-separated override), plus the
# knobs above. Final rc is nonzero (1) when any leg failed or carries a cv
# flag — the summary lists them.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/env.sh"
. "$SCRIPT_DIR/scenarios.sh"   # app registry (app_bin) ONLY — see RS-A5 note
. "$SCRIPT_DIR/rustc-self-opt-lib.sh"

STUDY="$(rso_study_dir)"
case "$STUDY" in
  *raw-perf/*) ;;
  *) echo "70: refusing non-raw-perf study dir: $STUDY" >&2; exit 1 ;;
esac

RUNS="${RUNS:-5}"
DRY="${DRYRUN:-}"
LOG="$(rso_logdir)"
APPS_LIST=$(cut -d: -f1 "$SCRIPT_DIR/apps.conf" | grep -v '^#')
TCS="${TOOLCHAINS:-research2-rs-base research2-rs-pgo research2-rs-bolt research2-rs-pgo-bolt research2-rs-thin-lto-pgo}"
if [ -n "${CARGO_JOBS:-}" ]; then
  export CARGO_BUILD_JOBS="$CARGO_JOBS"
  echo "70: CARGO_JOBS=$CARGO_JOBS exported as CARGO_BUILD_JOBS"
fi

leg_cv() { # <json> -> cv% of the wall-clock summary (stddev/mean*100)
  python3 - "$1" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1]))
s = d["results"][0]["summary"]["time_wall_clock"]
print(f"{100 * s['stddev'] / s['mean']:.3f}" if s["mean"] else "nan")
EOF
}

hyperfine_once() { # <app> <bin> <tc> <json> — one hyperfine leg; rc from hyperfine
  # hyperfine 2.0 execs commands directly and REJECTS env-assignment-prefixed
  # commands ("starts with a variable assignment") — the workload runs via
  # sh -c (the archived 70 used the same shell mode via its old -S flag).
  local app="$1" bin="$2" tc="$3" json="$4" rc=0 cmd
  cmd="RUSTUP_TOOLCHAIN=$tc cargo build --release --bin $bin --ignore-rust-version"
  if [ -n "${BENCH_PIN_CPUS:-}" ]; then
    cmd="taskset -c $BENCH_PIN_CPUS $cmd"
  fi
  (cd "$APPS/$app" && hyperfine --style basic -r "$RUNS" \
      --prepare "rm -rf target" \
      --export-json "$json" \
      "sh -c '$cmd'") \
    > "$LOG/leg-$app-$tc.log" 2>&1 || rc=$?
  return "$rc"
}

run_leg() { # <app> <tc> -> 0 when the cell JSON exists and passed the cv gate
  local app="$1" tc="$2" bin json rc cv cell sdir st stamp_cell_sha
  bin=$(app_bin "$app")
  json="$STUDY/compile-$app-$tc.json"
  if [ -f "$json" ]; then
    echo "70: skip existing $json"
    return 0
  fi
  # stamp gating: only gated cells are admissible
  if ! cell=$(rso_stamp_dir_for_tc "$tc"); then
    echo "70: no stamp mapping for toolchain $tc - refusing leg $app/$tc" >&2
    touch "$STUDY/.leg-failed-$app-$tc"
    return 1
  fi
  sdir="$PROFILES/rustc/$cell"
  case "$tc" in
    research2-rs-pgo|research2-rs-thin-lto-pgo) REQUIRED="artifact.pass binding.pass" ;;
    research2-rs-bolt|research2-rs-pgo-bolt)    REQUIRED="artifact.pass parity.pass" ;;
    *)                                          REQUIRED="artifact.pass" ;;
  esac
  for st in $REQUIRED; do
    if [ ! -f "$sdir/$st" ]; then
      echo "70: toolchain $tc (cell $cell) is missing required stamp '$st' ($sdir/$st) - run 88 (+89/90) first; refusing leg $app/$tc" >&2
      touch "$STUDY/.leg-failed-$app-$tc"
      return 1
    fi
  done
  # hardened stamp checks (reviewer wave 2): binding/parity stamps must carry
  # an ARTIFACT_SHA256 equal to the artifact stamp's AND equal to the sha256
  # of the LIVE driver the toolchain resolves to — a stale stamp must never
  # admit an instrumented/other driver
  if ! tree=$(rso_tree_for_tc "$tc"); then
    echo "70: no tree mapping for toolchain $tc - refusing leg $app/$tc" >&2
    touch "$STUDY/.leg-failed-$app-$tc"
    return 1
  fi
  if ! live_drv=$(rso_driver "$tree"); then
    echo "70: cannot resolve the live driver for $tc ($tree) - refusing leg $app/$tc" >&2
    touch "$STUDY/.leg-failed-$app-$tc"
    return 1
  fi
  live_sha=$(sha256sum "$live_drv" | cut -d' ' -f1)
  art_sha=$(rso_stamp_field "$sdir/artifact.pass" ARTIFACT_SHA256)
  if [ "$art_sha" != "$live_sha" ]; then
    echo "70: STALE artifact.pass for $tc (cell $cell): stamp ARTIFACT_SHA256=${art_sha:-<none>} != live driver sha256=$live_sha ($live_drv) - refusing leg $app/$tc" >&2
    touch "$STUDY/.leg-failed-$app-$tc"
    return 1
  fi
  for st in binding.pass parity.pass; do
    case " $REQUIRED " in
      *" $st "*) ;;
      *) continue ;;
    esac
    st_sha=$(rso_stamp_field "$sdir/$st" ARTIFACT_SHA256)
    if [ -z "$st_sha" ]; then
      echo "70: stamp '$st' for $tc (cell $cell) carries no ARTIFACT_SHA256 - refusing leg $app/$tc" >&2
      touch "$STUDY/.leg-failed-$app-$tc"
      return 1
    fi
    if [ "$st_sha" != "$art_sha" ] || [ "$st_sha" != "$live_sha" ]; then
      echo "70: STALE '$st' for $tc (cell $cell): stamp ARTIFACT_SHA256=$st_sha but artifact/live driver sha256=$art_sha/$live_sha - refusing leg $app/$tc" >&2
      touch "$STUDY/.leg-failed-$app-$tc"
      return 1
    fi
  done
  # BOLT children: the PARENT cell must be stamped too, and the child's
  # recorded PARENT_SHA256 must equal the LIVE parent driver's sha AND the
  # parent stamp's ARTIFACT_SHA256 (reviewer wave 3, finding 31 — the chain
  # must be intact end to end)
  PARENT_CELL=""
  case "$tc" in
    research2-rs-bolt)     PARENT_CELL="stage2-rs-base"; PARENT_SUFFIX="rs-base" ;;
    research2-rs-pgo-bolt) PARENT_CELL="stage2-rs-pgo";  PARENT_SUFFIX="rs-pgo" ;;
  esac
  if [ -n "$PARENT_CELL" ]; then
    pdir="$PROFILES/rustc/$PARENT_CELL"
    PREQ="artifact.pass"
    [ "$PARENT_CELL" = "stage2-rs-pgo" ] && PREQ="$PREQ binding.pass"
    for pst in $PREQ; do
      if [ ! -f "$pdir/$pst" ]; then
        echo "70: PARENT cell $PARENT_CELL (for bolt child $tc) is missing required stamp '$pst' ($pdir/$pst) - refusing leg $app/$tc" >&2
        touch "$STUDY/.leg-failed-$app-$tc"
        return 1
      fi
    done
    ptree=$(rso_cell_tree "$PARENT_SUFFIX")
    if ! pdrv=$(rso_driver "$ptree"); then
      echo "70: cannot resolve the live PARENT driver for $tc ($ptree) - refusing leg $app/$tc" >&2
      touch "$STUDY/.leg-failed-$app-$tc"
      return 1
    fi
    psha=$(sha256sum "$pdrv" | cut -d' ' -f1)
    p_art=$(rso_stamp_field "$pdir/artifact.pass" ARTIFACT_SHA256)
    if [ "$p_art" != "$psha" ]; then
      echo "70: STALE parent artifact.pass for $tc (parent cell $PARENT_CELL): stamp=$p_art vs live parent driver=$psha - chain link broken; refusing leg $app/$tc" >&2
      touch "$STUDY/.leg-failed-$app-$tc"
      return 1
    fi
    for cst in parity.pass artifact.pass; do
      c_psha=$(rso_stamp_field "$sdir/$cst" PARENT_SHA256)
      if [ -z "$c_psha" ]; then
        # both gates always write PARENT_SHA256 on BOLT cells — a stamp
        # without it is malformed/stale beyond the chain check
        echo "70: stamp '$cst' for bolt child $tc (cell $cell) carries no PARENT_SHA256 - refusing leg $app/$tc" >&2
        touch "$STUDY/.leg-failed-$app-$tc"
        return 1
      fi
      if [ "$c_psha" != "$psha" ]; then
        echo "70: STALE BOLT CHILD for $tc: $cst records PARENT_SHA256=$c_psha but live parent ($PARENT_CELL) sha256=$psha - chain link broken; refusing leg $app/$tc" >&2
        touch "$STUDY/.leg-failed-$app-$tc"
        return 1
      fi
    done
  fi
  # sysroot assertion (reviewer wave 3, finding 33): the toolchain must
  # resolve to the canonical cell tree, not somewhere else
  tc_sysroot=$(RUSTUP_TOOLCHAIN="$tc" rustc --print sysroot 2>/dev/null || true)
  if [ -n "$tc_sysroot" ]; then
    tc_real=$(readlink -f "$tc_sysroot")
    want_real=$(readlink -f "$tree")
    if [ "$tc_real" != "$want_real" ]; then
      echo "70: SYSROOT MISMATCH for $tc: rustc --print sysroot resolves to $tc_real but the canonical cell tree is $want_real - refusing leg $app/$tc" >&2
      touch "$STUDY/.leg-failed-$app-$tc"
      return 1
    fi
  fi
  if ! RUSTUP_TOOLCHAIN="$tc" rustc --version >/dev/null 2>&1; then
    echo "70: toolchain $tc broken/missing - failing $app/$tc legs" >&2
    touch "$STUDY/.leg-failed-$app-$tc"
    return 1
  fi
  if ! rso_wait_quiet "70 leg $app/$tc"; then
    touch "$STUDY/.leg-failed-$app-$tc"
    return 1
  fi
  echo "=== compile-bench $app with $tc (RUNS=$RUNS, ${BENCH_PIN_CPUS:+pinned to $BENCH_PIN_CPUS}${BENCH_PIN_CPUS:-unpinned}, default -j; RS-A5)"
  rso_app_lock "$app" 3600 || { touch "$STUDY/.leg-failed-$app-$tc"; return 1; }
  rc=0
  hyperfine_once "$app" "$bin" "$tc" "$json" || rc=$?
  rso_app_unlock
  if [ "$rc" -ne 0 ]; then
    tail -n 5 "$LOG/leg-$app-$tc.log" >&2 || true
    rm -f "$json"
    touch "$STUDY/.leg-failed-$app-$tc"
    return 1
  fi
  cv=$(leg_cv "$json")
  if [ "$(awk -v c="$cv" 'BEGIN{print (c > 5) ? 1 : 0}')" = 1 ]; then
    echo "70: cv=$cv% > 5 for $app/$tc - rerunning once (RS-A6)"
    rm -f "$json"
    if ! rso_wait_quiet "70 leg rerun $app/$tc"; then
      touch "$STUDY/.leg-failed-$app-$tc"
      return 1
    fi
    rso_app_lock "$app" 3600 || { touch "$STUDY/.leg-failed-$app-$tc"; return 1; }
    rc=0
    hyperfine_once "$app" "$bin" "$tc" "$json" || rc=$?
    rso_app_unlock
    if [ "$rc" -ne 0 ]; then
      tail -n 5 "$LOG/leg-$app-$tc.log" >&2 || true
      rm -f "$json"
      touch "$STUDY/.leg-failed-$app-$tc"
      return 1
    fi
    cv=$(leg_cv "$json")
    if [ "$(awk -v c="$cv" 'BEGIN{print (c > 5) ? 1 : 0}')" = 1 ]; then
      touch "$STUDY/.cv-flag-$app-$tc"
      echo "70: cv=$cv% still > 5 after rerun - keeping JSON with .cv-flag-$app-$tc (RS-A6)"
      rm -f "$STUDY/.leg-failed-$app-$tc"
      return 0
    fi
  fi
  rm -f "$STUDY/.leg-failed-$app-$tc" "$STUDY/.cv-flag-$app-$tc"
  # record the gated driver sha256 + the actual bench regime next to the JSON
  # (finding 30: 71 renders the regime from these sidecars, never hardcoded)
  stamp_cell_sha=$(rso_stamp_field "$PROFILES/rustc/$cell/artifact.pass" ARTIFACT_SHA256)
  if [ -n "$stamp_cell_sha" ]; then
    printf 'sha256=%s\ncell=%s\ntoolchain=%s\npin=%s\ncargo_build_jobs=%s\n' \
      "$stamp_cell_sha" "$cell" "$tc" \
      "${BENCH_PIN_CPUS:-unpinned}" "${CARGO_BUILD_JOBS:-default}" \
      > "$STUDY/compile-$app-$tc.driver-sha256"
  fi
  echo "70: PASS $app/$tc (cv=$cv%)"
  return 0
}

if [ -n "$DRY" ]; then
  echo "70: DRY-RUN (no writes): study dir would be $STUDY, RUNS=$RUNS"
  for TC in $TCS; do
    if ! CELL=$(rso_stamp_dir_for_tc "$TC"); then
      echo "  toolchain $TC: NO STAMP MAPPING"
      continue
    fi
    SDIR="$PROFILES/rustc/$CELL"
    if RUSTUP_TOOLCHAIN="$TC" rustc --version >/dev/null 2>&1; then
      TCSTATE="ok"
    else
      TCSTATE="MISSING/BROKEN"
    fi
    STAMPS=""
    for st in artifact.pass binding.pass parity.pass; do
      [ -f "$SDIR/$st" ] && STAMPS="$STAMPS $st"
    done
    echo "  toolchain $TC ($CELL): rustc=$TCSTATE stamps:${STAMPS:- none}"
    echo "    checks at leg time: required-stamp set, stamp ARTIFACT_SHA256 == live driver sha, bolt-chain PARENT_SHA256 == live parent sha + parent stamps, rustc --print sysroot resolves to the canonical cell tree"
  done
  for APP in $APPS_LIST; do
    for TC in $TCS; do
      echo "  leg: $APP x $TC -> $STUDY/compile-$APP-$TC.json"
    done
  done
  exit 0
fi

mkdir -p "$STUDY"
rso_machine_line
echo "70: study dir $STUDY (RUNS=$RUNS)"
PASS=0; FAIL=0
FAILED_LEGS=""
CVFLAGGED_LEGS=""
# app-major nesting: a toolchain's legs run temporally adjacent to its
# rs-base anchor so vs-base deltas compare temporally adjacent measurements
for APP in $APPS_LIST; do
  for TC in $TCS; do
    if run_leg "$APP" "$TC"; then
      PASS=$((PASS + 1))
      [ -f "$STUDY/.cv-flag-$APP-$TC" ] && CVFLAGGED_LEGS="$CVFLAGGED_LEGS $APP/$TC"
    else
      FAIL=$((FAIL + 1))
      FAILED_LEGS="$FAILED_LEGS $APP/$TC"
    fi
  done
done
echo "70: legs pass=$PASS fail=$FAIL (failed legs are re-runnable; existing JSONs are skipped)"
if [ -n "$FAILED_LEGS" ]; then
  echo "70: FAILED LEGS:$FAILED_LEGS"
fi
if [ -n "$CVFLAGGED_LEGS" ]; then
  echo "70: CV-FLAGGED LEGS:$CVFLAGGED_LEGS"
fi
if ls "$STUDY"/compile-*.json >/dev/null 2>&1; then
  python3 "$SCRIPT_DIR/71-compile-report.py" || echo "70: warning - 71 report failed" >&2
fi
if [ -n "$FAILED_LEGS" ] || [ -n "$CVFLAGGED_LEGS" ]; then
  exit 1
fi
exit 0
