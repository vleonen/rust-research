#!/usr/bin/env bash
# Scenario definitions: cwd / pinned cpuset / command template.
# Command templates use $BIN (absolute path, expanded by the caller) and $OUTTMP.
scenario_fields() { # $1 = scenario name -> prints "cwd|cores|command"
  case "$1" in
    rg-literal)
      echo "$CORPORA/linux-6.12|0,2,4,6,8,10,12,14|\$BIN --no-config -j1 --count-matches unstable .";;
    rg-regex)
      echo "$CORPORA/linux-6.12|0,2,4,6,8,10,12,14|\$BIN --no-config -j1 --count-matches '\\b(struct|class)[[:space:]]+[a-z_]+_(ops|operations)\\b' .";;
    ruff-check)
      echo "$CORPORA|0-7|\$BIN check --no-cache --exit-zero --select ALL cpython/";;
    tokei-kernel)
      echo "$CORPORA|0-7|\$BIN linux-6.12 > /dev/null";;
    typst-compile)
      echo "$CORPORA/typst-doc|0-7|\$BIN compile main.typ /tmp/opencode/bench.pdf";;
    *) echo "unknown scenario $1" >&2; return 1;;
  esac
}

scenario_list() { # $1 = app -> space-separated scenario names
  grep "^$1:" "$(dirname "$0")/apps.conf" | cut -d: -f3 | tr ',' ' '
}

app_bin() { # $1 = app -> binary name
  grep "^$1:" "$(dirname "$0")/apps.conf" | cut -d: -f2
}
