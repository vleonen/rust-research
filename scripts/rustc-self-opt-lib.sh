#!/usr/bin/env bash
# rustc-self-opt-lib.sh — shared helpers for the rustc-self-opt-2026-12 study:
#   25-build-rustc-pgo.sh        (cell builder: MODE=base|pgo|thin)
#   26-bolt-rustc.sh             (BOLT of a preserved stage2 cell)
#   70-compile-bench.sh          (study bench harness)
#   88/89/90-rustc-*.sh          (artifact / binding / parity gates)
#
# Sourcing order: source env.sh BEFORE this file. Gates additionally source
# gate-lib.sh (and scenarios.sh when they run perf legs):
#   . "$(dirname "$0")/env.sh"
#   . "$(dirname "$0")/gate-lib.sh"          # gates only
#   . "$(dirname "$0")/rustc-self-opt-lib.sh"
#
# Convention notes:
#   - Every path is parametrized by RSEARCH_TARGET_TRIPLE from env.sh (no
#     build/host anywhere — the /work-era path bug stays dead).
#   - Study evidence lives ONLY under
#     results/raw-perf/rustc-self-opt-2026-12/   (NEVER results/raw/ — Gate 1
#     of 61-unified-tables.py expects exactly 33 files there).
#   - Toolchain family: research2-rs-<cell>. Controls assemble scratch
#     toolchain "views" under logs/rustc-self-opt/controls/ and never modify
#     the real trees.
#   - Bootstrap build trees contain rustc but no cargo; rso_ensure_cargo
#     places a working cargo into a tree's bin/ and records its source.

RSO_LIB_VERSION=1

rso_die() { # <message...> — loud failure
  echo "rso-lib: $*" >&2
  exit 1
}

[ -n "${RSEARCH_TARGET_TRIPLE:-}" ] || rso_die "env.sh must be sourced before rustc-self-opt-lib.sh"
TARGET_TRIPLE="$RSEARCH_TARGET_TRIPLE"

# Bootstrap build tree root. NOTE: this is $RUST_SRC/build (the checkout
# root's build dir) — env.sh's RUST_BUILD (rust/build) does not exist on
# either host and has no consumers outside this study.
RSO_BUILD_ROOT="$RUST_SRC/build"

rso_logdir() { # study scratch logs (gitignored logs/ tree); DRYRUN-safe (no mkdir)
  local d="$RSEARCH_ROOT/logs/rustc-self-opt"
  if [ -n "${DRYRUN:-}" ]; then
    echo "$d"
    return 0
  fi
  mkdir -p "$d"
  echo "$d"
}

rso_stamp_field() { # <stamp-file> <KEY> -> value (first match); same parse as gate-lib
  sed -n "s/^$2=//p" "$1" | head -n 1
}

rso_stamp_dir_for_tc() { # <research2-rs-<x>> -> stamp cell name (profiles/rustc/<cell>/)
  # rs-bolt / rs-pgo-bolt bolt trees are named stage2-<parent>-bolt (26's
  # parent-cell mapping); stamps live under their tree basenames.
  case "$1" in
    research2-rs-base)         echo "stage2-rs-base" ;;
    research2-rs-pgo)          echo "stage2-rs-pgo" ;;
    research2-rs-thin-lto-pgo) echo "stage2-rs-thin-lto-pgo" ;;
    research2-rs-bolt)         echo "stage2-rs-base-bolt" ;;
    research2-rs-pgo-bolt)     echo "stage2-rs-pgo-bolt" ;;
    *) echo "rso-lib: no stamp cell mapping for toolchain '$1'" >&2; return 1 ;;
  esac
}

rso_tree_for_tc() { # <research2-rs-<x>> -> the toolchain's stage2 tree path
  local cell
  cell=$(rso_stamp_dir_for_tc "$1") || return 1
  rso_cell_tree "${cell#stage2-}"
}

# minted per-invocation toolchain shims (rso-auto-<role>-<pid>): gates unlink
# them on EVERY exit path via the EXIT trap + rso_minted_cleanup; explicit
# RSO_<ROLE>_TC overrides are never registered (they are the operator's
# links). PID-unique names make concurrent runs safe; registration uses a
# per-process tracking FILE because rso_ensure_toolchain is normally invoked
# under command substitution — a mutated global would be lost with the
# subshell. NOTE: SIGKILL bypasses EXIT traps — recovery for killed runs is
# the start-of-run stale gen/ovr sweep in 25/26 (and the leftover tracking
# file, keyed by dead PID, is inert).
rso_register_minted() { # <tc>
  local f="$RSEARCH_ROOT/logs/rustc-self-opt/.minted-tcs-$$"
  mkdir -p "$RSEARCH_ROOT/logs/rustc-self-opt"
  echo "$1" >> "$f"
}
rso_minted_cleanup() {
  local f="$RSEARCH_ROOT/logs/rustc-self-opt/.minted-tcs-$$" tc
  [ -f "$f" ] || return 0
  while read -r tc; do
    [ -n "$tc" ] || continue
    rustup toolchain uninstall "$tc" >/dev/null 2>&1 || true
  done < "$f"
  rm -f "$f"
  return 0
}
rso_sweep_gen_ovr_shims() { # unlink leftover study gen/ovr links from crashed runs
  # NEVER touches production names: only research2-*-gen / research2-*-ovr.
  local tc
  while read -r tc; do
    [ -n "$tc" ] || continue
    rustup toolchain uninstall "$tc" >/dev/null 2>&1 || true
  done < <(rustup toolchain list 2>/dev/null | grep -E '^research2-.*-(gen|ovr)$' || true)
  return 0
}

# RS-A5 quiet gate shared by 70 (bench legs) and 89 (Leg B): load1 below
# nproc/4 (min 2) AND no cargo/rustc/hyperfine processes.
rso_quiet_threshold() {
  awk -v n="$(nproc)" 'BEGIN{t=int(n/4); print (t < 2) ? 2 : t}'
}
rso_quiet_ok() {
  local load1 thresh
  thresh=$(rso_quiet_threshold)
  load1=$(cut -d' ' -f1 /proc/loadavg)
  if [ "$(awk -v l="$load1" -v t="$thresh" 'BEGIN{print (l < t) ? 1 : 0}')" != 1 ]; then
    return 1
  fi
  pgrep -x cargo     >/dev/null 2>&1 && return 1
  pgrep -x rustc     >/dev/null 2>&1 && return 1
  pgrep -x hyperfine >/dev/null 2>&1 && return 1
  return 0
}
rso_wait_quiet() { # <label> — block up to 15 min for the quiet window
  local label="$1" waited=0
  while ! rso_quiet_ok; do
    if [ "$waited" -ge 900 ]; then
      echo "rso-lib: quiet check still failing after 15 min - giving up ($label)" >&2
      return 1
    fi
    sleep 30
    waited=$((waited + 30))
  done
  return 0
}

# Shared PER-APP study locks: every builder of $APPS/<app>/target takes
# .lock-<app> from the STUDY DIR root (stable shared location). 70 benches
# ALL four apps (ripgrep included — apps.conf), 89 builds tokei, 90 builds
# tokei + ripgrep, 26 trains ripgrep, 25 trains all four. Lock WAIT TIMEOUT
# is 3600 s by convention (callers pass it): expiry always produces a loud,
# re-runnable failure (70 writes .leg-failed markers; 25/26/90 abort with
# nonzero rc) — never a false pass.
rso_study_lock() { # <lock-name> <timeout-sec> -> takes the lock on fd 9; rc 1 when busy
  local name="$1" timeout="$2" lock
  lock="$(rso_study_dir)/$name"
  mkdir -p "$(rso_study_dir)"
  exec 9>"$lock"
  if ! flock -w "$timeout" 9; then
    exec 9>&-
    echo "rso-lib: lock '$name' busy after ${timeout}s ($lock)" >&2
    return 1
  fi
  return 0
}
rso_study_unlock() {
  flock -u 9 2>/dev/null || true
  exec 9>&- 2>/dev/null || true
  return 0
}
rso_app_lock() { rso_study_lock ".lock-$1" "$2"; }   # e.g. rso_app_lock ripgrep 3600
rso_app_unlock() { rso_study_unlock; }

rso_study_dir() { # the ONLY writable study dir (never results/raw/)
  echo "$RESULTS/raw-perf/rustc-self-opt-2026-12"
}

rso_gate_evdir() { # <name> -> mkdir -p + echo; refuses paths outside raw-perf
  local d
  d="$(rso_study_dir)/gates/$1"
  case "$d" in
    */raw-perf/*) ;;
    *) rso_die "gate evidence path must live under results/raw-perf/ (got: $d)" ;;
  esac
  mkdir -p "$d"
  echo "$d"
}

rso_cell_tree() { # <cell> -> preserved stage2 tree path
  echo "$RSO_BUILD_ROOT/$TARGET_TRIPLE/stage2-$1"
}

rso_stage2() { # canonical (shared working) stage2 tree during the ladder
  echo "$RSO_BUILD_ROOT/$TARGET_TRIPLE/stage2"
}

rso_driver() { # <tree> -> the EXACT librustc_driver-*.so bin/rustc loads
  # Never guesses (reviewer finding): multiple candidates -> loud failure;
  # when readelf is available the single candidate must be the soname
  # bin/rustc actually needs (NEEDED entry). Fallback without readelf: the
  # single-glob path (count must be 1, enforced above).
  local tree="$1" list count soname base
  list=$(ls "$tree"/lib/librustc_driver-*.so 2>/dev/null || true)
  if [ -z "$list" ]; then
    echo "rso-lib: no librustc_driver-*.so under $tree/lib" >&2
    return 1
  fi
  count=$(printf '%s\n' "$list" | wc -l)
  if [ "$count" -gt 1 ]; then
    echo "rso-lib: MULTIPLE librustc_driver-*.so candidates in $tree/lib - refusing to guess:" >&2
    printf '%s\n' "$list" | sed 's/^/    /' >&2
    return 1
  fi
  local d="$list"
  if command -v readelf >/dev/null 2>&1 && [ -x "$tree/bin/rustc" ]; then
    soname=$(readelf -d "$tree/bin/rustc" 2>/dev/null \
      | sed -n 's/.*Shared library: \[\(librustc_driver-[^]]*\.so\)\].*/\1/p' | head -n 1)
    if [ -n "$soname" ]; then
      base=$(basename "$d")
      if [ "$base" != "$soname" ]; then
        echo "rso-lib: driver mismatch in $tree: bin/rustc needs [$soname] but lib/ contains [$base]" >&2
        return 1
      fi
    fi
  fi
  echo "$d"
}

rso_ensure_cargo() { # <tree> -> ensures a working bin/cargo; prints its source path
  # Diagnostics go to stderr; stdout carries ONLY the result (source path),
  # so command-substitution callers capture a single clean line.
  local tree="$1" cargo="$1/bin/cargo" src=""
  if [ -x "$cargo" ] && "$cargo" --version >/dev/null 2>&1; then
    echo "rso-lib: cargo already present in $tree/bin" >&2
    echo "$cargo"
    return 0
  fi
  # candidate order: bootstrap-built cargo first, then the downloaded stage0
  for src in \
      "$RSO_BUILD_ROOT/$TARGET_TRIPLE/cargo/bin/cargo" \
      "$RSO_BUILD_ROOT/$TARGET_TRIPLE/stage0-bin/cargo" \
      "$RSO_BUILD_ROOT/$TARGET_TRIPLE/stage0/bin/cargo"; do
    if [ -x "$src" ]; then break; fi
    src=""
  done
  if [ -z "$src" ]; then
    src=$(find "$RSO_BUILD_ROOT/$TARGET_TRIPLE" -maxdepth 4 -type f -name cargo -perm -u+x 2>/dev/null | head -n 1 || true)
  fi
  [ -n "$src" ] || rso_die "no usable cargo under $RSO_BUILD_ROOT/$TARGET_TRIPLE (tried cargo/bin, stage0-bin, stage0, find)"
  mkdir -p "$tree/bin"
  cp -f "$src" "$cargo"
  "$cargo" --version >/dev/null 2>&1 || rso_die "copied cargo does not execute: $cargo (source: $src)"
  echo "rso-lib: cargo ensured in $tree/bin (copied from $src)" >&2
  echo "$src"
}

rso_link_toolchain() { # <name> <tree> -> link + cargo-ensure + verify rustc AND cargo
  # Diagnostics go to stderr; stdout stays clean for command substitution.
  local name="$1" tree="$2"
  rustup toolchain uninstall "$name" >/dev/null 2>&1 || true
  rustup toolchain link "$name" "$tree"
  rso_ensure_cargo "$tree" >/dev/null
  RUSTUP_TOOLCHAIN="$name" rustc --version >/dev/null 2>&1 \
    || rso_die "rustc does not run via toolchain $name ($tree)"
  RUSTUP_TOOLCHAIN="$name" cargo --version >/dev/null 2>&1 \
    || rso_die "cargo does not run via toolchain $name ($tree)"
  echo "rso-lib: toolchain $name -> $tree verified (rustc + cargo)" >&2
}

rso_ensure_toolchain() { # <tree> <ROLE> -> prints a toolchain name for the tree
  # RSO_<ROLE>_TC (e.g. RSO_USE_TC) wins; otherwise a temporary
  # rso-auto-<role> shim is minted and REGISTERED for rso_minted_cleanup
  # (gates unlink it on successful exit). Controls pass explicit names
  # pointing at scratch views so real trees are never touched.
  local tree="$1" role="$2"
  local var="RSO_${role}_TC"
  local tc="${!var:-}"
  if [ -z "$tc" ]; then
    tc="rso-auto-${role}-$$"   # PID-unique: concurrent runs cannot clash
    rso_register_minted "$tc"
  fi
  rso_link_toolchain "$tc" "$tree"
  echo "$tc"
}

rso_clean_cargo_build() { # <tc> <app> <jobs> <logfile> [binname]
  # Clean release build of one app with a toolchain (builds may use all
  # cores; pinning is a measurement decision, not a build decision).
  local tc="$1" app="$2" jobs="$3" log="$4" bin="${5:-}"
  [ -d "$APPS/$app" ] || rso_die "app dir missing: $APPS/$app"
  mkdir -p "$(dirname "$log")"
  (cd "$APPS/$app" && rm -rf target &&
    RUSTUP_TOOLCHAIN="$tc" cargo build -j "$jobs" --release --ignore-rust-version \
      ${bin:+--bin "$bin"} >> "$log" 2>&1)
}

# ---------------------------------------------------------------------------
# Fixed cheap compile workload (gates 89/90): a clean release build of tokei.
# Instruction counts are workload-dominated by the rustc driver, so a
# use-driver vs base-driver interleaved comparison isolates the driver.
rso_compile_cmd() { # <tc> -> command string (cwd = $APPS/tokei, set by caller)
  printf 'rm -rf target && RUSTUP_TOOLCHAIN=%s cargo build --release --bin tokei --ignore-rust-version' "$1"
}

# ---------------------------------------------------------------------------
# Registry sources for the validation compiles (memchr + regex-syntax), the
# same smoke workload the archived 26 validated BOLT outputs with.
rso_registry_source() { # <crate> -> newest registry copy of lib.rs, rc 1 if none
  # honours CARGO_HOME (reviewer finding: never assume $HOME/.cargo)
  local crate="$1" ch="${CARGO_HOME:-$HOME/.cargo}" p
  p=$(ls -d "$ch"/registry/src/*/"$crate"-*/src/lib.rs 2>/dev/null | sort -V | tail -n 1)
  [ -n "$p" ] || return 1
  echo "$p"
}

rso_smoke_compile() { # <mode> <rustc-or-tc> <rundir> <tag>
  #   mode "bin": $2 is a rustc binary path (direct invocation, no rustup)
  #   mode "tc":  $2 is a rustup toolchain name
  # memchr is REQUIRED: a missing registry source is a HARD failure (rc 1) —
  # it is never skipped silently. regex-syntax is compiled when a registry
  # copy exists; when absent the skip is RECORDED via a .skipped marker file.
  # Returns nonzero if the memchr compile is missing or fails. Outputs:
  # <rundir>/<tag>-<crate>.{out,err,rc} (+ .skipped markers) + the rlibs.
  local mode="$1" what="$2" rundir="$3" tag="$4"
  local runner crate src rc
  mkdir -p "$rundir"
  case "$mode" in
    bin) runner=("$what") ;;
    tc)  runner=(env "RUSTUP_TOOLCHAIN=$what" rustc) ;;
    *)   rso_die "rso_smoke_compile: mode must be bin|tc" ;;
  esac
  for crate in memchr regex-syntax; do
    if ! src=$(rso_registry_source "$crate"); then
      if [ "$crate" = memchr ]; then
        echo "rso-lib: REQUIRED smoke source memchr not found under ${CARGO_HOME:-$HOME/.cargo}/registry - refusing (no silent skip)" >&2
        return 1
      fi
      echo "rso-lib: regex-syntax registry source absent - skip recorded ($rundir/$tag-regex-syntax.skipped)" >&2
      : > "$rundir/$tag-regex-syntax.skipped"
      continue
    fi
    rc=0
    "${runner[@]}" --edition=2021 --crate-type lib --crate-name "${crate//-/_}" \
      "$src" -C opt-level=3 -o "$rundir/$tag-$crate.rlib" \
      > "$rundir/$tag-$crate.out" 2> "$rundir/$tag-$crate.err" || rc=$?
    echo "$rc" > "$rundir/$tag-$crate.rc"
    if [ "$rc" -ne 0 ]; then
      echo "rso-lib: smoke compile FAILED ($tag/$crate rc=$rc) - see $rundir/$tag-$crate.err" >&2
      return 1
    fi
    echo "rso-lib: smoke compile ok ($tag/$crate)" >&2
  done
  return 0
}

# ---------------------------------------------------------------------------
# Task-scoped instruction count + wall time of one workload run (the
# rso_perf_pair leg helper; mirrors gate-lib gate_one_stat but WITHOUT -C:
# bz-vl's perf_event_paranoid=2 forbids CPU-wide opens — see the scope note
# below). Wall = elapsed around the perf-stat invocation; perf 7.0.14 CSV
# emits no elapsed row, and the ~ms perf startup overhead is identical
# across arms (bias cancels in the ratio).
rso_one_stat() { # <perf-bin> <cores> <cwd> <cmd-expanded> -> "<instructions> <wall-seconds>"
  # <cores> empty or "unpinned" runs WITHOUT taskset (RS-A8b: Leg B regression
  # guard runs on unpinned legs — the archived-era pinned compression datum
  # was RETRACTED as metric-mixed (see results/rustc-self-opt-2026-12.md
  # evidence map); the unpinned band (-9%..-21%) stands).
  local perf="$1" cores="$2" cwd="$3" cmd="$4"
  local tmp t0 t1 instr wall wrap=()
  mkdir -p /tmp/opencode   # reviewer finding: mktemp target must exist
  tmp=$(mktemp /tmp/opencode/rso-perf-XXXXXX)
  case "$cores" in
    ""|unpinned) wrap=() ;;
    *)           wrap=(taskset -c "$cores") ;;
  esac
  t0=$(date +%s.%N)
  if ! (cd "$cwd" && "$perf" stat -x, -e instructions -o "$tmp" -- \
        "${wrap[@]}" bash -c "$cmd >/dev/null 2>&1"); then
    rm -f "$tmp"
    echo "rso-lib: workload failed under perf stat: [$cwd] $cmd" >&2
    return 1
  fi
  t1=$(date +%s.%N)
  # Hybrid-PMU note (perf 7.x): -e instructions reports one row per PMU
  # domain (cpu_atom/instructions/u, cpu_core/instructions/u); a domain the
  # task never ran on shows <not counted>. Sum both domains; rows without a
  # numeric count contribute 0. Uniform across arms.
  instr=$(awk -F, '
    $3 ~ /instructions/ {
      v = ($1 ~ /^[0-9]+$/) ? $1 : 0
      s += v
    }
    END { printf "%.0f", s }
  ' "$tmp")
  wall=$(awk -v a="$t0" -v b="$t1" 'BEGIN{printf "%.4f", b-a}')
  rm -f "$tmp"
  echo "$instr $wall"
}

# float-safe median/cv (gate_stats prints %.0f medians — too coarse for
# wall seconds; RS-A8 Leg B needs 0.95-threshold precision on ~10-60 s)
rso_stats() { # samples as arguments -> "median cv_pct"
  printf '%s\n' "$@" | awk '{
    v[NR]=$1+0
  } END {
    for (i=1;i<NR;i++)
      for (j=i+1;j<=NR;j++)
        if (v[j]<v[i]) { t=v[i]; v[i]=v[j]; v[j]=t }
    if (NR%2==1) m=v[(NR+1)/2]; else m=(v[NR/2]+v[NR/2+1])/2
    s=0
    for (i=1;i<=NR;i++) s+=(v[i]-m)^2
    sd=(NR>1)?sqrt(s/(NR-1)):0
    cv=(m>0)?(100*sd/m):0
    printf "%.6f %.4f\n", m, cv
  }'
}

# ---------------------------------------------------------------------------
# Interleaved instruction+wall measurement pair over an explicit command
# (the gate-lib gate_perf_pair equivalent for workloads that are NOT
# scenarios.sh entries; same helper legs as gate_one_stat/gate_stats, 1
# discarded warmup per arm).
#
# Perf scope NOTE (deviation from 86/87 recorded): bz-vl runs with
# kernel.perf_event_paranoid=2, which blocks CPU-wide (-C) event opens, and
# its hybrid PMU warns on per-CPU requests. Legs therefore count TASK-SCOPED
# instructions (perf attached to the workload process, user-space kernel
# restriction applied uniformly to both arms) with the same taskset pinning
# to the scenario cpuset. Ratios (the gated quantity) are scope-invariant.
#
# RS-A8 (2026-12-04): instruction ratio is REPORT-ONLY for the rustc driver
# (the known-bound archived stage2 shows 0.9967 instruction parity vs
# stage1-plain while holding the archived -16.6% tokei wall win — driver
# PGO pays via per-instruction efficiency, not fewer instructions). Wall
# time per leg is therefore collected alongside instructions; the gating
# metric choice belongs to the caller (89 gates on WALL ratio, 90 gates on
# the D8 instruction window — BOLT does move instruction counts).
#
# cv-driven extension: when wall_cv_max is given (>0) and either side's
# wall cv exceeds it, the pair is extended ONCE to `extend_to` legs per arm
# and all legs are re-aggregated (EXTENDED=1 on stdout).
#
# prints on stdout:
#   RATIO=<instr> RATIO_WALL=<wall> EXTENDED=<0|1>
#   ANCHOR_MEDIAN=<instr> CAND_MEDIAN=<instr> ANCHOR_CV=<f> CAND_CV=<f>
#   WALL_ANCHOR_MEDIAN=<s> WALL_ANCHOR_CV=<f> WALL_CAND_MEDIAN=<s> WALL_CAND_CV=<f>
# writes <outdir>/<label>.json and appends to summary.txt.
# rc: 0 measured; 9 perf unavailable; 1 workload failure.
rso_perf_pair() { # <anchor-cmd> <cand-cmd> <cwd> <cores> <label> <outdir> [reps] [extend_to] [wall_cv_max]
  local cmd_a="$1" cmd_c="$2" cwd="$3" cores="$4" label="$5" outdir="$6"
  local reps="${7:-5}"
  local extend_to="${8:-0}"
  local wall_cv_max="${9:-0}"
  local perf i a c ia ic wa wc
  local asamples="" csamples="" awall="" cwall=""
  local amed acv cmed ccv awmed awcv cwmed cwcvc ratio wratio extended=0
  perf=$(gate_perf_bin) || {
    echo "rso-lib: perf unavailable (PERF_MODE=${PERF_MODE:-native}); perf leg skipped" >&2
    return 9
  }
  [ "$reps" -ge 3 ] || reps=3   # study floor: at least 3 interleavings
  rso_one_stat "$perf" "$cores" "$cwd" "$cmd_a" >/dev/null || return 1
  rso_one_stat "$perf" "$cores" "$cwd" "$cmd_c" >/dev/null || return 1
  collect() { # <n> more interleaved pairs
    # NOTE (reviewer finding): `read <<< "$(cmd)" || return` swallows leg
    # failures — read succeeds on an empty stream. Capture the rc from the
    # assignment instead.
    local k out
    for k in $(seq 1 "$1"); do
      out=$(rso_one_stat "$perf" "$cores" "$cwd" "$cmd_a") || {
        echo "rso-lib: anchor leg failed under perf stat" >&2
        return 1
      }
      read -r ia wa <<< "$out"
      asamples="$asamples $ia"; awall="$awall $wa"
      out=$(rso_one_stat "$perf" "$cores" "$cwd" "$cmd_c") || {
        echo "rso-lib: candidate leg failed under perf stat" >&2
        return 1
      }
      read -r ic wc <<< "$out"
      csamples="$csamples $ic"; cwall="$cwall $wc"
    done
    return 0
  }
  collect "$reps" || return 1
  read -r amed acv <<< "$(gate_stats $asamples)"
  read -r cmed ccv <<< "$(gate_stats $csamples)"
  read -r awmed awcv <<< "$(rso_stats $awall)"
  read -r cwmed cwcvc <<< "$(rso_stats $cwall)"
  # one-shot cv extension (RS-A8 Leg B guard; capped at extend_to legs)
  if awk -v m="$wall_cv_max" -v a="$awcv" -v c="$cwcvc" -v r="$reps" -v e="$extend_to" \
       'BEGIN{exit !(m > 0 && e > r && (a > m || c > m))}'; then
    echo "rso-lib: wall cv $(awk -v a="$awcv" -v c="$cwcvc" 'BEGIN{printf "%.2f/%.2f", a, c}')% > ${wall_cv_max}% - extending to $extend_to legs" >&2
    collect "$((extend_to - reps))" || return 1
    read -r amed acv <<< "$(gate_stats $asamples)"
    read -r cmed ccv <<< "$(gate_stats $csamples)"
    read -r awmed awcv <<< "$(rso_stats $awall)"
    read -r cwmed cwcvc <<< "$(rso_stats $cwall)"
    extended=1
  fi
  [ "$amed" -gt 0 ] 2>/dev/null || { echo "rso-lib: anchor instruction median is 0 - unusable" >&2; return 1; }
  # wall medians must be positive: zero/empty = failed measurement (reviewer
  # finding) - never emit ratios from it
  if [ "$(awk -v a="$awmed" -v c="$cwmed" 'BEGIN{print (a > 0 && c > 0) ? 0 : 1}')" = 1 ]; then
    echo "rso-lib: wall median is zero/empty (anchor=$awmed cand=$cwmed) - failed measurement" >&2
    return 1
  fi
  ratio=$(awk -v c="$cmed" -v a="$amed" 'BEGIN{printf "%.6f", c/a}')
  wratio=$(awk -v c="$cwmed" -v a="$awmed" 'BEGIN{printf "%.6f", c/a}')
  mkdir -p "$outdir"
  {
    printf '{\n  "label": "%s", "workload": "tokei clean release compile",\n' "$label"
    printf '  "runs_per_arm": %d, "warmup": 1, "pin": "%s", "scope": "task", "event": "instructions", "interleaved": true,\n' "$(echo $asamples | wc -w)" "${cores:-unpinned}"
    printf '  "perf_scope_note": "task-scoped: perf_event_paranoid=2 blocks -C opens on bz-vl; taskset pinning unchanged; scope uniform across arms",\n'
    printf '  "rs_a8_note": "instruction ratio is REPORT-ONLY for the rustc driver (known-bound archived pair shows 0.9967 parity; wall is the Leg B metric)",\n'
    printf '  "instructions": {\n'
    printf '    "anchor":    {"median": %s, "cv_pct": %s, "samples": [%s]},\n' \
      "$amed" "$acv" "$(echo "$asamples" | tr -s ' ' ',' | sed 's/^,//;s/,/, /g')"
    printf '    "candidate": {"median": %s, "cv_pct": %s, "samples": [%s]},\n' \
      "$cmed" "$ccv" "$(echo "$csamples" | tr -s ' ' ',' | sed 's/^,//;s/,/, /g')"
    printf '    "ratio_median": %s\n  },\n' "$ratio"
    printf '  "wall": {\n'
    printf '    "anchor":    {"median": %s, "cv_pct": %s, "samples": [%s]},\n' \
      "$awmed" "$awcv" "$(echo "$awall" | tr -s ' ' ',' | sed 's/^,//;s/,/, /g')"
    printf '    "candidate": {"median": %s, "cv_pct": %s, "samples": [%s]},\n' \
      "$cwmed" "$cwcvc" "$(echo "$cwall" | tr -s ' ' ',' | sed 's/^,//;s/,/, /g')"
    printf '    "ratio_median": %s, "extended": %s\n  }\n}\n' "$wratio" "$extended"
  } > "$outdir/$label.json"
  echo "$label anchor_median=$amed cand_median=$cmed ratio=$ratio anchor_cv=$acv cand_cv=$ccv wall_anchor_median=$awmed wall_anchor_cv=$awcv wall_cand_median=$cwmed wall_cand_cv=$cwcvc wall_ratio=$wratio extended=$extended" >> "$outdir/summary.txt"
  echo "RATIO=$ratio RATIO_WALL=$wratio EXTENDED=$extended ANCHOR_MEDIAN=$amed CAND_MEDIAN=$cmed ANCHOR_CV=$acv CAND_CV=$ccv WALL_ANCHOR_MEDIAN=$awmed WALL_ANCHOR_CV=$awcv WALL_CAND_MEDIAN=$cwmed WALL_CAND_CV=$cwcvc"
}

rso_machine_line() { # qa-style machine profile for reports
  echo "machine: $(nproc) cores, $(awk '/MemAvailable/{printf "%.0f MiB", $2/1024; exit}' /proc/meminfo) free mem, load1 $(cut -d' ' -f1 /proc/loadavg), $(uname -m)"
}
