#!/usr/bin/env bash
# gate-lib.sh — shared helpers for the unified build generation gates:
#   85-artifact-gate.sh   (artifact landing + static checks)
#   86-binding-gate.sh    (PGO binding verdict: perf leg R + .cold leg S)
#   87-bolt-parity-gate.sh (BOLT parity verdict: lineage/behavior/instr legs)
#
# Sourcing order: source env.sh and scenarios.sh BEFORE this file.
#   . "$(dirname "$0")/env.sh"
#   . "$(dirname "$0")/scenarios.sh"
#   . "$(dirname "$0")/gate-lib.sh"
#
# Overrides (environment):
#   GATE_BIN     candidate binary path override
#                (default: artifacts/<app>/<variant>/<bin>)
#   GATE_PARENT  anchor/parent binary path override
#                (default: artifacts/<app>/<anchor-or-parent-variant>/<bin>)
#                (for the fallback runbook against archived trees)
#   PERF_MODE    "native" (default): use perf from the executing environment.
#                "skip": perf leg runs as unavailable (legs become unknown;
#                gates then cannot PASS — by design).
#                anything else: used verbatim as the perf binary path.
#                gate-lib never constructs docker/container commands itself;
#                the machine line wraps the whole gate invocation (e.g.
#                IMAGE=rust-research-env:aarch64-v1.2 +
#                --security-opt seccomp=unconfined) and PERF_MODE stays native
#                inside that wrapper.
#   LEG_S_MODE   86 only. "gate" (default, per adjudicated spec): leg S gates
#                the binding verdict. "report": leg S is recorded but not
#                gating (fallback knob; see 86 header before using it).
#
# Evidence policy: gate evidence goes ONLY under
#   results/raw-perf/unified-gates/          (NEVER results/raw/ — Gate 1 of
#   61-unified-tables.py expects exactly 33 files there).

GATE_VERSION=1

gate_sha() { # <file> -> sha256 hex
  sha256sum "$1" | cut -d' ' -f1
}

gate_parent_variant() { # BOLT cell -> parent cell
  case "$1" in
    bolt)        echo baseline ;;
    pgo-bolt)    echo pgo ;;
    lto-pgo-bolt) echo lto-pgo ;;
    *) return 1 ;;
  esac
}

gate_anchor_variant() { # PGO cell -> binding anchor cell (86)
  case "$1" in
    pgo)     echo baseline ;;
    lto-pgo) echo lto ;;
    *) return 1 ;;
  esac
}

# ---------------------------------------------------------------- stamps ---
# A stamp is a KEY=VALUE file at profiles/<app>/<cell>/<name>.pass
# (name: binding | parity). It is written ONLY by its gate on a PASS verdict
# and is stamped with the exact artifact sha256 it validated.

gate_stamp_write() { # <app> <cell> <name> <artifact-sha> [extra KEY=VALUE...]
  local f="$PROFILES/$1/$2/$3.pass"
  mkdir -p "$(dirname "$f")"
  {
    echo "GATE_VERSION=$GATE_VERSION"
    echo "GATE=$3"
    echo "APP=$1"
    echo "CELL=$2"
    echo "ARTIFACT_SHA256=$4"
    echo "VERDICT=PASS"
    echo "GATED_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    shift 4
    local kv
    for kv in "$@"; do echo "$kv"; done
  } > "$f"
  echo "$f"
}

gate_stamp_field() { # <stamp-file> <KEY> -> value (first match)
  sed -n "s/^$2=//p" "$1" | head -n 1
}

# -------------------------------------------------------------- evidence ---
gate_evidence_dir() { # <path> -> mkdir -p and echo, but ONLY under raw-perf
  case "$1" in
    */raw-perf/*)
      mkdir -p "$1"
      echo "$1"
      ;;
    *)
      echo "gate-lib: evidence path must live under results/raw-perf/ (got: $1)" >&2
      return 1
      ;;
  esac
}

# ------------------------------------------------------------ perf leg -----
# Interleaved instruction-count measurement of two binaries over one scenario.
# 10 reps + 1 warmup per arm, single event (-e instructions), pinned to the
# scenario's cpuset via taskset inside perf (same shape as 80-perf-stat.sh).

gate_perf_bin() {
  case "${PERF_MODE:-native}" in
    native) command -v perf || return 1 ;;
    skip)   return 1 ;;
    *)      printf '%s\n' "$PERF_MODE" ;;
  esac
}

gate_one_stat() { # <perf-bin> <cores> <cwd> <cmd-expanded> -> instruction count
  local perf="$1" cores="$2" cwd="$3" cmd="$4"
  local tmp
  tmp=$(mktemp /tmp/opencode/gate-perf-XXXXXX)
  if ! (cd "$cwd" && "$perf" stat -x, -C "$cores" -e instructions \
        -o "$tmp" -- taskset -c "$cores" bash -c "$cmd >/dev/null 2>&1"); then
    rm -f "$tmp"
    echo "gate-lib: workload failed under perf stat: [$cwd] $cmd" >&2
    return 1
  fi
  awk -F, '$3=="instructions" {print $1}' "$tmp" | tail -n 1
  rm -f "$tmp"
}

gate_stats() { # samples as arguments -> "median cv_pct"
  printf '%s\n' "$@" | awk '{
    v[NR]=$1
  } END {
    for (i=1;i<NR;i++)
      for (j=i+1;j<=NR;j++)
        if (v[j]<v[i]) { t=v[i]; v[i]=v[j]; v[j]=t }
    if (NR%2==1) m=v[(NR+1)/2]; else m=(v[NR/2]+v[NR/2+1])/2
    s=0
    for (i=1;i<=NR;i++) s+=(v[i]-m)^2
    sd=(NR>1)?sqrt(s/(NR-1)):0
    cv=(m>0)?(100*sd/m):0
    printf "%.0f %.4f\n", m, cv
  }'
}

# gate_perf_pair <anchor-bin> <cand-bin> <app> <scen> <outdir>
# -> writes <outdir>/<scen>.json, appends one text line to <outdir>/summary.txt
#    and prints "RATIO=<f> ANCHOR_MEDIAN=<n> CAND_MEDIAN=<n> ANCHOR_CV=<f> CAND_CV=<f>"
#    on stdout. Return 0 measured, 9 perf unavailable, 1 workload failure.
gate_perf_pair() {
  local anchor_bin="$1" cand_bin="$2" app="$3" scen="$4" outdir="$5"
  local fields cwd cores cmdt perf
  IFS='|' read -r cwd cores cmdt <<< "$(scenario_fields "$scen")"
  cmdt=${cmdt# } # cosmetic: keep the template verbatim otherwise
  perf=$(gate_perf_bin) || {
    echo "gate-lib: perf unavailable (PERF_MODE=${PERF_MODE:-native}); perf leg skipped" >&2
    return 9
  }
  gate_evidence_dir "$outdir" >/dev/null || return 1

  local cmd_a cmd_c n reps=10 warmup=1
  cmd_a=${cmdt//\$BIN/$anchor_bin}
  cmd_c=${cmdt//\$BIN/$cand_bin}

  local i a c asamples="" csamples=""
  # warmup (discarded): one run per arm, interleaved
  gate_one_stat "$perf" "$cores" "$cwd" "$cmd_a" >/dev/null || return 1
  gate_one_stat "$perf" "$cores" "$cwd" "$cmd_c" >/dev/null || return 1
  for i in $(seq "$warmup" "$reps"); do
    a=$(gate_one_stat "$perf" "$cores" "$cwd" "$cmd_a") || return 1
    c=$(gate_one_stat "$perf" "$cores" "$cwd" "$cmd_c") || return 1
    asamples="$asamples $a"
    csamples="$csamples $c"
  done
  read -r amed acv <<< "$(gate_stats $asamples)"
  read -r cmed ccv <<< "$(gate_stats $csamples)"
  [ "$amed" -gt 0 ] 2>/dev/null || { echo "gate-lib: anchor median is 0 - unusable" >&2; return 1; }
  local ratio
  ratio=$(awk -v c="$cmed" -v a="$amed" 'BEGIN{printf "%.6f", c/a}')

  {
    printf '{\n'
    printf '  "app": "%s", "cell": "%s", "gate": "%s",\n' "$app" "${GATE_CELL:-?}" "${GATE_NAME:-?}"
    printf '  "scenario": "%s", "runs": %d, "warmup": %d, "pin": "%s",\n' "$scen" "$reps" "$warmup" "$cores"
    printf '  "event": "instructions", "perf": "%s", "interleaved": true,\n' "$perf"
    printf '  "anchor":   {"path": "%s", "median": %s, "cv_pct": %s, "samples": [%s]},\n' \
      "$anchor_bin" "$amed" "$acv" "$(echo "$asamples" | tr -s ' ' ',' | sed 's/^,//;s/,/, /g')"
    printf '  "candidate":{"path": "%s", "median": %s, "cv_pct": %s, "samples": [%s]},\n' \
      "$cand_bin" "$cmed" "$ccv" "$(echo "$csamples" | tr -s ' ' ',' | sed 's/^,//;s/,/, /g')"
    printf '  "ratio_median": %s\n' "$ratio"
    printf '}\n'
  } > "$outdir/$scen.json"
  echo "$scen anchor_median=$amed cand_median=$cmed ratio=$ratio anchor_cv=$acv cand_cv=$ccv" >> "$outdir/summary.txt"
  echo "RATIO=$ratio ANCHOR_MEDIAN=$amed CAND_MEDIAN=$cmed ANCHOR_CV=$acv CAND_CV=$ccv"
}

# ------------------------------------------------------- behavioral twin ---
# Derive a capture-able twin of a benchmark scenario from scenarios.sh:
#   - a trailing "> /dev/null" is stripped so stdout can be captured
#   - typst's /tmp/bench.pdf becomes a per-run path (runs must not clobber
#     each other and the PDFs must be comparable)
# The workload is silenced only inside bash -c so perf's own stderr (when the
# caller wraps this in perf) is unaffected.

gate_behavior_run() { # <app> <scen> <bin> <rundir> <tag>
  local app="$1" scen="$2" bin="$3" rundir="$4" tag="$5" rc
  local cwd cores cmdt cmd
  IFS='|' read -r cwd cores cmdt <<< "$(scenario_fields "$scen")"
  cmdt=${cmdt# }
  # behavioral twin: drop the benchmark silencer so output is comparable
  cmd=$(printf '%s' "$cmdt" | sed -E 's/[[:space:]]*>[[:space:]]*\/dev\/null[[:space:]]*$//')
  # per-run artifact paths (typst compile target)
  case "$app" in
    typst) cmd=${cmd//\/tmp\/bench.pdf/"$rundir/$tag.pdf"} ;;
  esac
  cmd=${cmd//\$BIN/$bin}
  if [ -n "${GATE_BEHAVIOR_DRY:-}" ]; then
    echo "DRY-TWIN [$app/$scen/$tag] cwd=$cwd pin=$cores cmd: $cmd"
    return 0
  fi
  mkdir -p "$rundir"
  rc=0
  (cd "$cwd" && taskset -c "$cores" bash -c "$cmd" \
        > "$rundir/$tag.out" 2> "$rundir/$tag.err") || rc=$?
  echo "$rc" > "$rundir/$tag.rc"
  case "$app" in
    typst) GATE_BEHAVIOR_FILE="$rundir/$tag.pdf" ;;
    *)     GATE_BEHAVIOR_FILE="$rundir/$tag.out" ;;
  esac
  return 0
}

gate_output_nonempty() { # <file> -> 0 if exists and >0 bytes
  [ -s "$1" ]
}

# ------------------------------------------------------------- ELF sizes ---
# Decimal size of the section named EXACTLY <name> (first match), or empty.
# Uses readelf -SW single-line parsing; hex conversion is bash printf
# (mawk has no strtonum).
gate_elf_section_size() { # <file> <section-name>
  local hex
  hex=$(readelf -SW "$1" 2>/dev/null | awk -v n="$2" '$2==n {print $6; exit}')
  [ -n "$hex" ] && printf '%d' "0x$hex"
}

# typst PDF comparison rules (87):
#   rc 0 = L1 identical; rc 3 = L2 metadata-only (VALID, recorded);
#   rc 1 = real difference. GATE_PDF_DIFFBYTES carries the differing count.
gate_pdf_compare() { # <a.pdf> <b.pdf>
  GATE_PDF_DIFFBYTES=""
  local a="$1" b="$2"
  if cmp -s "$a" "$b"; then return 0; fi
  local sa sb diffn
  sa=$(stat -c %s "$a"); sb=$(stat -c %s "$b")
  if [ "$sa" != "$sb" ]; then return 1; fi
  diffn=$(cmp -l "$a" "$b" 2>/dev/null | wc -l)
  GATE_PDF_DIFFBYTES="$diffn"
  if [ "$diffn" -le 256 ]; then return 3; fi
  return 1
}

# text comparison with sorted fallback (87 determinism leg)
gate_text_compare() { # <a> <b> <sorteddir> -> 0 identical (raw or sorted)
  local a="$1" b="$2" sorteddir="$3"
  cmp -s "$a" "$b" && { GATE_TEXT_MODE=raw; return 0; }
  mkdir -p "$sorteddir"
  sort "$a" > "$sorteddir/a.sorted"
  sort "$b" > "$sorteddir/b.sorted"
  cmp -s "$sorteddir/a.sorted" "$sorteddir/b.sorted" && { GATE_TEXT_MODE=sorted; return 0; }
  return 1
}
