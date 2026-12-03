#!/usr/bin/env bash
# perf-record sampling study: <app> across variants x scenarios.
# Purpose: cycle-sample hotspots, per-symbol annotate and pgo-vs-bolt diff
# as the location-level companion to 80-perf-stat counters.
#
# Usage: scripts/82-perf-record.sh <app> [variants...]
#   default variants: baseline lto pgo lto-pgo bolt lto-pgo-bolt
# Requires rust-research-env:aarch64-v1.2 (perf + host libs baked in) and
# --security-opt seccomp=unconfined (Docker's default seccomp blocks
# perf_event_open; host perf_event_paranoid=-1).
#
# Per scenario: ONE docker invocation covering all requested variants
# sequentially in the same container (container /tmp is per-invocation
# ephemeral, so the pgo and bolt perf.data files can only coexist there).
# perf.data lives ONLY in the container's /tmp (never under /work); all
# text artifacts are written via the /work mount into results/raw-perf/:
#   hotspots-<app>-<scen>-<variant>.txt           perf report --no-children -n
#   annotate-<app>-<scen>-<variant>-{1,2,3}.txt   top-3 real report symbols
#   hotspots-diff-<app>-<scen>-pgo-bolt.txt       perf diff, emitted at the
#     end of the same invocation when both pgo and bolt were recorded.
# REPS=N workloads inside one record (default 3; ~30k samples/rep literal,
# ~50k/rep regex at -c 100000 — scenario-dependent). A variant ending below
# 10000 samples aborts the run and names the cell. Skip-existing per
# scenario: every expected artifact of every requested variant (plus the
# diff when applicable) present -> skip; any missing -> re-record all
# requested variants of that scenario and regenerate its artifacts + diff.
set -euo pipefail
. "$(dirname "$0")/env.sh"
. "$(dirname "$0")/scenarios.sh"

APP="${1:?usage: scripts/82-perf-record.sh <app> [variants...]}"
shift
VARIANTS="${*:-baseline lto pgo lto-pgo bolt lto-pgo-bolt}"
REPS="${REPS:-3}"
PERF="/usr/sbin/perf"
IMG="${IMAGE:-rust-research-env:aarch64-v1.2}"
OUT="$RESULTS/raw-perf"
COUT="/work${OUT#"$RSEARCH_ROOT"}"   # OUT as seen from the container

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

HAVE_PGO=false
HAVE_BOLT=false
for V in $VARIANTS; do
  if [ "$V" = pgo ]; then HAVE_PGO=true; fi
  if [ "$V" = bolt ]; then HAVE_BOLT=true; fi
done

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
  # variant, plus the diff when both pgo and bolt are in the list
  ALL=1
  for V in $VARIANTS; do
    for F in "$OUT/hotspots-$APP-$SCEN-$V.txt" \
             "$OUT/annotate-$APP-$SCEN-$V-1.txt" \
             "$OUT/annotate-$APP-$SCEN-$V-2.txt" \
             "$OUT/annotate-$APP-$SCEN-$V-3.txt"; do
      if [ ! -f "$F" ]; then ALL=0; fi
    done
  done
  if [ "$HAVE_PGO" = true ] && [ "$HAVE_BOLT" = true ]; then
    # -s, not -f: a failed perf diff leaves an empty file that must not
    # count as present
    if [ ! -s "$OUT/hotspots-diff-$APP-$SCEN-pgo-bolt.txt" ]; then ALL=0; fi
  fi
  if [ "$ALL" = 1 ]; then
    echo "--- skip $APP/$SCEN (all artifacts exist)"
    continue
  fi

  # the diff runs inside the same container invocation as the records, so
  # /tmp/perf-pgo.data and /tmp/perf-bolt.data can both be seen by perf
  CDIFF="$COUT/hotspots-diff-$APP-$SCEN-pgo-bolt.txt"
  DIFFCMD=""
  if [ "$HAVE_PGO" = true ] && [ "$HAVE_BOLT" = true ]; then
    DIFFCMD="
        echo \"--- perf-diff $APP/$SCEN pgo vs bolt x$REPS\"
        $PERF diff /tmp/perf-pgo.data /tmp/perf-bolt.data > '$CDIFF'
"
  fi

  echo "--- perf-record $APP/$SCEN x$REPS (variants: $VARIANTS)"
  docker run --rm --security-opt seccomp=unconfined \
    -v "$RSEARCH_ROOT:/work" -w "$CCWD" \
    "$IMG" bash -ec "
        for V in $VARIANTS; do
          BIN=\"/work/artifacts/$APP/\$V/$BINNAME\"
          CHOT=\"$COUT/hotspots-$APP-$SCEN-\$V.txt\"
          CANN=\"$COUT/annotate-$APP-$SCEN-\$V-\"
          echo \"--- perf-record $APP/$SCEN/\$V x$REPS\"

          $PERF record -e cycles -c 100000 -o /tmp/perf-\$V.data -- \
            sh -c \"for i in \\\$(seq 1 $REPS); do taskset -c $CORES \$BIN ${CMDT//\$BIN/} >/dev/null 2>&1; done\"

          # workload loop above is silenced inside sh -c (its stdout and
          # stderr); perf's own stderr passes through uncaptured

          $PERF report --stdio --no-children -n --percent-limit 0.5 -i /tmp/perf-\$V.data > \"\$CHOT\"

          S=\$(awk '$AWK_SAMPLES' \"\$CHOT\")
          N=\$(awk -v s=\"\$S\" '$AWK_GATE')
          if [ \"\$N\" -lt 10000 ]; then
            echo \"perf-record $APP/$SCEN/\$V: too few samples (\${S:-none} < 10000, expect ~30k/rep literal, ~50k/rep regex) - aborting\" >&2
            exit 1
          fi

          n=1
          while IFS= read -r SYM; do
            $PERF annotate --stdio2 --symbol \"\$SYM\" -i /tmp/perf-\$V.data > \"\$CANN\$n.txt\" || echo \"perf annotate failed for: \$SYM\" >&2
            if [ ! -s \"\$CANN\$n.txt\" ]; then
              echo \"# perf annotate produced no output for: \$SYM\" > \"\$CANN\$n.txt\"
            fi
            n=\$((n + 1))
          done < <(awk '$AWK_SYMBOLS' \"\$CHOT\")
          while [ \$n -le 3 ]; do
            echo '# fewer than 3 symbols in report' > \"\$CANN\$n.txt\"
            n=\$((n + 1))
          done
        done
$DIFFCMD"
done
echo "--- done: $(ls "$OUT"/hotspots-$APP-*.txt 2>/dev/null | wc -l) hotspots files for $APP in $OUT"
