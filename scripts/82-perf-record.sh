#!/usr/bin/env bash
# perf-record sampling study: <app> across variants x scenarios.
# Purpose: cycle-sample hotspots, per-symbol annotate and a two-variant
# perf diff as the location-level companion to 80-perf-stat counters.
#
# Usage: scripts/82-perf-record.sh <app> [variants...]
#   default variants: baseline lto pgo lto-pgo bolt lto-pgo-bolt
# EVENT=<name> record event (default: cycles). PERIOD=N sample period
#   (default: 100000). PLIMIT=x perf-report --percent-limit (default: 0.5).
# Event tags in filenames — exact rule: EVENT=cycles keeps the legacy
#   untagged names; any other EVENT appends -ev<EVENT> to EVERY artifact
#   (hotspots, annotate-N, walls, hotspots-diff), e.g.
#   hotspots-<app>-<scen>-<variant>-evinstructions.txt, so records from
#   different events never collide. Skip-existing compares the tagged names.
# DIFFPAIRS="<a> <b>[; <a> <b>]..." (replaces the old singular DIFFPAIR;
#   default stays "pgo bolt" = the legacy pair): one perf diff per pair
#   whose both sides are in the variant list, e.g.
#   "pgo pgo-bolt-src; pgo-bolt-src pgo-bolt" yields two diff files.
# CALLGRAPH=<method> (e.g. fp, dwarf[,size]) adds -g <method> to perf record.
# ANN_SYMS="<sym> <sym> ..." annotates exactly those symbols (numbered in
#   list order; single tokens, no shell metacharacters) instead of top-3.
# OUTDIR=<dir> overrides the output dir (default: results/raw-perf; must be
#   under RSEARCH_ROOT — artifacts are written through the /work mount).
# FORCE=1 allows overwriting existing artifacts; default refuses — protects
#   committed raw artifacts (exit 3 naming the existing file). A re-run
#   after an aborted multi-variant run also needs FORCE=1: the abort leaves
#   the already-recorded variants' artifacts in place, and a plain re-run
#   refuses on them.
# WALLS=1 enables per-rep wall logging (study runs used it):
#   walls-<app>-<scen>-<variant>[-ev<EVENT>].txt with one run=N seconds=<s>
#   line per rep (date +%s.%N bracket around each rep inside the record
#   loop; includes one date-spawn of overhead per rep — approximate, not a
#   benchmark number; the file is truncated before the loop, so stale lines
#   from an earlier run never survive). Default (WALLS off): no walls file
#   and no date/awk bracket in the recorded loop. Walls never gate
#   skip-existing. Caveat (WALLS=1 only): the bracket contributes a
#   negligible number of its own samples to the record — accepted and
#   disclosed; judged by the null-band gate.
# threads-* artifacts: descoped. Cheap nlwp sampling needs the workload
#   backgrounded (perturbs the recorded cell), and perf exposes no cheap
#   reliable thread count from its own header/data.
# Requires rust-research-env:aarch64-v1.2 (perf + host libs baked in) and
# --security-opt seccomp=unconfined (Docker's default seccomp blocks
# perf_event_open; host perf_event_paranoid=-1).
#
# Per scenario: ONE docker invocation covering all requested variants
# sequentially in the same container (container /tmp is per-invocation
# ephemeral, so the diff pair's perf.data files can only coexist there).
# perf.data lives ONLY in the container's /tmp (never under /work); all
# text artifacts are written via the /work mount into results/raw-perf/:
#   hotspots-<app>-<scen>-<variant>[-ev<EVENT>].txt  perf report --no-children -n
#   annotate-<app>-<scen>-<variant>[-ev<EVENT>]-{1,2,3}.txt  top-3 real report
#     symbols (or ANN_SYMS entries in list order)
#   walls-<app>-<scen>-<variant>[-ev<EVENT>].txt  per-rep wall seconds
#     (WALLS=1 only)
#   hotspots-diff-<app>-<scen>-<a>-<b>[-ev<EVENT>].txt  perf diff of pair a,b,
#     emitted at the end of the same invocation when both were recorded
#     (default pair pgo,bolt -> hotspots-diff-<app>-<scen>-pgo-bolt.txt).
#     The <a>-<b> filename join is not injective for hyphenated variant
#     pairs: "lto pgo-bolt" and "lto-pgo bolt" collide on
#     hotspots-diff-<app>-<scen>-lto-pgo-bolt.txt. Documented, not guarded;
#     the default pair is unaffected.
# REPS=N workloads inside one record (default 3; ~30k samples/rep literal,
# ~50k/rep regex at -c 100000 — scenario-dependent). A variant ending below
# 10000 samples aborts the run and names the cell (the abort removes the
# variant's hotspots + annotate files first, so no half-written set is left
# behind). Skip-existing per
# scenario: every expected artifact of every requested variant (plus the
# diff when applicable) present -> skip; any missing -> re-record all
# requested variants of that scenario and regenerate its artifacts + diff.
# Walls never gate skip-existing. A re-record truncates every artifact it
# writes (`>` redirection), so the FORCE guard refuses (exit 3) when any
# target of the scenario already exists — without it a multi-variant
# default run over a scenario whose committed artifacts cover only some
# variants would silently truncate the committed files.
set -euo pipefail
. "$(dirname "$0")/env.sh"
. "$(dirname "$0")/scenarios.sh"

APP="${1:?usage: scripts/82-perf-record.sh <app> [variants...]}"
shift
VARIANTS="${*:-baseline lto pgo lto-pgo bolt lto-pgo-bolt}"
REPS="${REPS:-3}"
EVENT="${EVENT:-cycles}"
PERIOD="${PERIOD:-100000}"
PLIMIT="${PLIMIT:-0.5}"
CALLGRAPH="${CALLGRAPH:-}"
ANN_SYMS="${ANN_SYMS:-}"
OUT="${OUTDIR:-$RESULTS/raw-perf}"
# artifacts are written by the container through the /work mount, so OUTDIR
# must live under RSEARCH_ROOT
case "$OUT" in
  "$RSEARCH_ROOT"|"$RSEARCH_ROOT"/*) ;;
  *) echo "usage: OUTDIR must be under RSEARCH_ROOT ($RSEARCH_ROOT) so the /work mount sees it (got: \"$OUT\")" >&2; exit 2;;
esac
COUT="/work${OUT#"$RSEARCH_ROOT"}"   # OUT as seen from the container

# filename event tag: cycles keeps the legacy untagged artifact names
TAGSUF=""
case "$EVENT" in
  cycles) ;;
  *[[:space:]=/]*) echo "usage: EVENT must be a single filename-safe perf event name (got: \"$EVENT\")" >&2; exit 2;;
  *) TAGSUF="-ev$EVENT";;
esac
case "$PERIOD" in
  *[!0-9]*) echo "usage: PERIOD must be numeric (got: \"$PERIOD\")" >&2; exit 2;;
esac
case "$CALLGRAPH" in
  "") ;;
  *[[:space:]=/]*) echo "usage: CALLGRAPH must be a perf call-graph method like fp or dwarf (got: \"$CALLGRAPH\")" >&2; exit 2;;
esac
CGFLAG=""
if [ -n "$CALLGRAPH" ]; then CGFLAG="-g $CALLGRAPH"; fi
# per-rep wall logging: opt-in (WALLS=1), off by default
WALLS="${WALLS:-0}"
case "$WALLS" in
  ""|0) WALLS=0;;
  1) ;;
  *) echo "usage: WALLS=1 enables per-rep wall logging (got: \"$WALLS\")" >&2; exit 2;;
esac
# Wall-bracket payload pieces, opt-in via WALLS=1. Like the awk helpers
# below, they are kept in host variables and inserted into the docker
# payload verbatim: `\$` reaches the inner sh for per-rep expansion,
# $BIN/$CWALL stay bare for the container shell. Empty when WALLS is off —
# the recorded loop then has no date/awk bracket and no walls file.
WALL_TRUNC=""
WALL_T0=""
WALL_T1=""
WALL_ECHO=""
if [ "$WALLS" = "1" ]; then
  WALL_TRUNC=': > "$CWALL"'
  WALL_T0='T0=\$(date +%s.%N); '
  WALL_T1='T1=\$(date +%s.%N); '
  WALL_ECHO='echo \"run=\$i seconds=\$(awk -v a=\$T0 -v b=\$T1 '\''BEGIN { printf \"%.3f\\n\", b-a }'\'')\" >> \"$CWALL\"; '
fi
# annotate file count: ANN_SYMS entries, else the legacy top-3
if [ -n "$ANN_SYMS" ]; then
  set -- $ANN_SYMS
  NANN=$#
else
  NANN=3
fi

# perf-diff pairs: semicolon-separated two-token pairs. With the default
# ("pgo bolt") the artifact name below is the legacy
# hotspots-diff-<app>-<scen>-pgo-bolt.txt; one diff is generated per pair
# whose both sides were recorded. DIFF_A = DIFF_B is not guarded (perf diff
# of a file with itself) — harmless for current use.
DIFFPAIRS="${DIFFPAIRS:-pgo bolt}"
PAIRS_A=()
PAIRS_B=()
while IFS= read -r PAIR; do
  if [ -z "${PAIR//[[:space:]]/}" ]; then continue; fi   # trailing ';'
  set -- $PAIR
  if [ "$#" -ne 2 ]; then
    echo "usage: DIFFPAIRS=\"<a> <b>[; <a> <b>]...\" (bad pair: \"$PAIR\")" >&2
    exit 2
  fi
  PAIRS_A+=("$1")
  PAIRS_B+=("$2")
done < <(printf '%s\n' "$DIFFPAIRS" | tr ';' '\n')

# is $1 in the requested variant list?
in_variants() {
  for V in $VARIANTS; do
    if [ "$V" = "$1" ]; then return 0; fi
  done
  return 1
}

PERF="/usr/sbin/perf"
IMG="${IMAGE:-rust-research-env:aarch64-v1.2}"

# awk helpers run inside the container. They are kept in host variables so
# the docker payload stays free of extra quote-escaping layers; each is
# embedded single-quoted at the container level.
AWK_SAMPLES='/^# Samples:/ { print $3; exit }'
AWK_GATE='BEGIN {
  if (s ~ /K$/) { sub(/K$/, "", s); printf "%d", s * 1000 }
  else if (s ~ /M$/) { sub(/M$/, "", s); printf "%d", s * 1000000 }
  else printf "%d", s + 0
}'
AWK_SYMBOLS='
  /^#/ { next }
  NF == 0 { next }
  /\[vdso\]/ { next }
  {
    m = 0
    for (i = 1; i <= NF; i++) if ($i ~ /^\[.\]$/) { m = i; break }
    if (m == 0 || m == NF) next
    sym = ""
    for (j = m + 1; j <= NF; j++) sym = (sym == "" ? $j : sym " " $j)
    if (sym ~ /^\[/) next
    if (sym ~ /^0x[0-9a-fA-F]+$/) next
    print sym
    if (++c == 3) exit
  }'

BINNAME=$(app_bin "$APP")
SCENS=$(scenario_list "$APP")

mkdir -p "$OUT"

for SCEN in $SCENS; do
  FIELDS=$(scenario_fields "$SCEN")   # cwd|cores|command($BIN)
  CWD=$(echo "$FIELDS" | cut -d'|' -f1)
  CORES=$(echo "$FIELDS" | cut -d'|' -f2)
  # field 3 to END: rg-regex's template pipes (inside its quoted regex)
  # must stay in CMDT, not split the field
  CMDT=$(echo "$FIELDS" | cut -d'|' -f3-)
  # host cwd -> container cwd (repo mounted at /work)
  CCWD="/work${CWD#"$RSEARCH_ROOT"}"

  # skip-existing per scenario: every expected artifact of every requested
  # variant (event-tagged names), plus every diff pair whose both sides are
  # in the list — exactly the HEAD artifact set (hotspots + annotate-1..N).
  # Walls never gate skip-existing. What protects existing artifacts from
  # truncation is the FORCE guard below: a re-record overwrites every file
  # it writes, so any pre-existing target aborts with exit 3 unless
  # FORCE=1 (committed scenarios stay "skip"; a scenario covered only
  # partly by committed artifacts is not silently re-recorded — without
  # FORCE=1 the guard refuses with exit 3 and records nothing).
  ALL=1
  for V in $VARIANTS; do
    if [ ! -f "$OUT/hotspots-$APP-$SCEN-$V$TAGSUF.txt" ]; then ALL=0; fi
    n=1
    while [ "$n" -le "$NANN" ]; do
      if [ ! -f "$OUT/annotate-$APP-$SCEN-$V$TAGSUF-$n.txt" ]; then ALL=0; fi
      n=$((n + 1))
    done
  done
  for i in "${!PAIRS_A[@]}"; do
    if in_variants "${PAIRS_A[$i]}" && in_variants "${PAIRS_B[$i]}"; then
      # -s, not -f: a failed perf diff leaves an empty file that must not
      # count as present
      if [ ! -s "$OUT/hotspots-diff-$APP-$SCEN-${PAIRS_A[$i]}-${PAIRS_B[$i]}$TAGSUF.txt" ]; then ALL=0; fi
    fi
  done
  if [ "$ALL" = 1 ]; then
    echo "--- skip $APP/$SCEN (all artifacts exist)"
    continue
  fi

  # FORCE guard: the record below truncates every artifact it writes (`>`
  # redirection). Refuse when any target of this scenario already exists —
  # committed raw artifacts must never be silently truncated.
  if [ "${FORCE:-0}" != "1" ]; then
    for V in $VARIANTS; do
      GUARD="$OUT/hotspots-$APP-$SCEN-$V$TAGSUF.txt"
      if [ -e "$GUARD" ]; then
        echo "82-perf-record: refusing to overwrite existing artifact: $GUARD (set FORCE=1 to allow overwriting)" >&2
        exit 3
      fi
      n=1
      while [ "$n" -le "$NANN" ]; do
        GUARD="$OUT/annotate-$APP-$SCEN-$V$TAGSUF-$n.txt"
        if [ -e "$GUARD" ]; then
          echo "82-perf-record: refusing to overwrite existing artifact: $GUARD (set FORCE=1 to allow overwriting)" >&2
          exit 3
        fi
        n=$((n + 1))
      done
    done
    for i in "${!PAIRS_A[@]}"; do
      if in_variants "${PAIRS_A[$i]}" && in_variants "${PAIRS_B[$i]}"; then
        GUARD="$OUT/hotspots-diff-$APP-$SCEN-${PAIRS_A[$i]}-${PAIRS_B[$i]}$TAGSUF.txt"
        if [ -s "$GUARD" ]; then
          echo "82-perf-record: refusing to overwrite existing artifact: $GUARD (set FORCE=1 to allow overwriting)" >&2
          exit 3
        fi
      fi
    done
  fi

  # the diffs run inside the same container invocation as the records, so
  # the pair's /tmp/perf-*.data files can be seen by perf there
  DIFFCMD=""
  for i in "${!PAIRS_A[@]}"; do
    A="${PAIRS_A[$i]}"
    B="${PAIRS_B[$i]}"
    if in_variants "$A" && in_variants "$B"; then
      CDIFF="$COUT/hotspots-diff-$APP-$SCEN-$A-$B$TAGSUF.txt"
      DIFFCMD="$DIFFCMD
        echo \"--- perf-diff $APP/$SCEN $A vs $B x$REPS\"
        $PERF diff /tmp/perf-$A.data /tmp/perf-$B.data > '$CDIFF'
"
    fi
  done

  echo "--- perf-record $APP/$SCEN x$REPS (variants: $VARIANTS)"
  docker run --rm --security-opt seccomp=unconfined \
    -v "$RSEARCH_ROOT:/work" -w "$CCWD" \
    "$IMG" bash -ec "
        for V in $VARIANTS; do
          BIN=\"/work/artifacts/$APP/\$V/$BINNAME\"
          CHOT=\"$COUT/hotspots-$APP-$SCEN-\$V$TAGSUF.txt\"
          CANN=\"$COUT/annotate-$APP-$SCEN-\$V$TAGSUF-\"
          CWALL=\"$COUT/walls-$APP-$SCEN-\$V$TAGSUF.txt\"
          $WALL_TRUNC
          echo \"--- perf-record $APP/$SCEN/\$V x$REPS\"

          $PERF record -e $EVENT -c $PERIOD${CGFLAG:+ $CGFLAG} -o /tmp/perf-\$V.data -- \
            sh -c \"for i in \\\$(seq 1 $REPS); do \\
              $WALL_T0\\
              taskset -c $CORES \$BIN ${CMDT//\$BIN/} >/dev/null 2>&1; \\
              $WALL_T1\\
              $WALL_ECHO\\
            done\"

          # workload loop above is silenced inside sh -c (its stdout and
          # stderr); perf's own stderr passes through uncaptured

          $PERF report --stdio --no-children -n --percent-limit $PLIMIT -i /tmp/perf-\$V.data > \"\$CHOT\"

          S=\$(awk '$AWK_SAMPLES' \"\$CHOT\")
          N=\$(awk -v s=\"\$S\" '$AWK_GATE')
          if [ \"\$N\" -lt 10000 ]; then
            echo \"perf-record $APP/$SCEN/\$V: too few samples (\${S:-none} < 10000, expect ~30k/rep literal, ~50k/rep regex) - aborting\" >&2
            rm -f \"\$CHOT\"
            m=1
            while [ \$m -le $NANN ]; do
              rm -f \"\$CANN\$m.txt\"
              m=\$((m + 1))
            done
            exit 1
          fi

          n=1
          if [ -n \"$ANN_SYMS\" ]; then
            for SYM in $ANN_SYMS; do
              $PERF annotate --stdio2 --symbol \"\$SYM\" -i /tmp/perf-\$V.data > \"\$CANN\$n.txt\" || echo \"perf annotate failed for: \$SYM\" >&2
              if [ ! -s \"\$CANN\$n.txt\" ]; then
                echo \"# perf annotate produced no output for: \$SYM\" > \"\$CANN\$n.txt\"
              fi
              n=\$((n + 1))
            done
          else
            while IFS= read -r SYM; do
              $PERF annotate --stdio2 --symbol \"\$SYM\" -i /tmp/perf-\$V.data > \"\$CANN\$n.txt\" || echo \"perf annotate failed for: \$SYM\" >&2
              if [ ! -s \"\$CANN\$n.txt\" ]; then
                echo \"# perf annotate produced no output for: \$SYM\" > \"\$CANN\$n.txt\"
              fi
              n=\$((n + 1))
            done < <(awk '$AWK_SYMBOLS' \"\$CHOT\")
          fi
          while [ \$n -le $NANN ]; do
            echo \"# fewer than $NANN symbols in report\" > \"\$CANN\$n.txt\"
            n=\$((n + 1))
          done
        done
$DIFFCMD"
done
echo "--- done: $(ls "$OUT"/hotspots-$APP-*.txt 2>/dev/null | wc -l) hotspots files for $APP in $OUT"
