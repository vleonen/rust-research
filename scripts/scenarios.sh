#!/usr/bin/env bash
# Scenario definitions: cwd / pinned cpuset / command template.
# Command templates use $BIN (absolute path, expanded by the caller) and $OUTTMP.
# Pinning comes from env.sh (host-derived); every consumer sources env.sh
# BEFORE this file. Single-threaded scenarios use BENCH_CORES_STRICT,
# multithreaded ones BENCH_CPUSET.
scenario_fields() { # $1 = scenario name -> prints "cwd|cores|command"
  case "$1" in
    rg-literal)
      echo "$CORPORA/linux-6.12|$BENCH_CORES_STRICT|\$BIN --no-config -j1 --count-matches unstable .";;
    rg-regex)
      echo "$CORPORA/linux-6.12|$BENCH_CORES_STRICT|\$BIN --no-config -j1 --count-matches '\\b(struct|class)[[:space:]]+[a-z_]+_(ops|operations)\\b' .";;
    ruff-check)
      echo "$CORPORA|$BENCH_CPUSET|\$BIN check --no-cache --exit-zero --select ALL cpython/";;
    tokei-kernel)
      echo "$CORPORA|$BENCH_CPUSET|\$BIN linux-6.12 > /dev/null";;
    typst-compile)
      echo "$CORPORA/typst-doc|$BENCH_CPUSET|\$BIN compile main.typ /tmp/bench.pdf";;
    *) echo "unknown scenario $1" >&2; return 1;;
  esac
}

scenario_list() { # $1 = app -> space-separated scenario names
  grep "^$1:" "$(dirname "$0")/apps.conf" | cut -d: -f3 | tr ',' ' '
}

app_bin() { # $1 = app -> binary name
  grep "^$1:" "$(dirname "$0")/apps.conf" | cut -d: -f2
}
