#!/usr/bin/env bash
# U7 experiment E11: replay cargo's exact rustc line for the tokei lib
# crate (captured verbatim from the lto-pgo use build), with vs without
# -Cprofile-use. Identical rlibs => the profile is ignored in the exact
# cargo-minted invocation (reproduced at arg level).
set -euo pipefail
. /work/scripts/env.sh
mkdir -p /tmp/opencode/e11/out
cd /tmp/opencode/e11

LINE_FILE=/work/logs/diag-tokei-bin-line.txt
CMD=$(sed -e 's/^[[:space:]]*Running `//' -e 's/`$//' -e 's/--out-dir [^ ]*//' "$LINE_FILE")

# cargo runs rustc with cwd = workspace root; the line's source paths are relative
cd /work/apps/tokei

echo "--- run 1: exact cargo args (with -Cprofile-use)"
eval "$CMD" --out-dir /tmp/opencode/e11/out
A=$(ls /tmp/opencode/e11/out/libtokei*.rlib | head -n 1)
cp "$A" /tmp/opencode/e11/rlib-with-profile.rlib
sha256sum /tmp/opencode/e11/rlib-with-profile.rlib

echo "--- run 2: same args, -Cprofile-use stripped"
CMD2=$(printf '%s' "$CMD" | sed -e 's/ -Cprofile-use=[^ ]*//')
eval "$CMD2" --out-dir /tmp/opencode/e11/out
B=$(ls /tmp/opencode/e11/out/libtokei*.rlib | head -n 1)
cp "$B" /tmp/opencode/e11/rlib-no-profile.rlib
sha256sum /tmp/opencode/e11/rlib-no-profile.rlib

if cmp -s /tmp/opencode/e11/rlib-with-profile.rlib /tmp/opencode/e11/rlib-no-profile.rlib; then
  echo "E11 VERDICT: INERT — identical rlibs; the cargo-minted invocation ignores -Cprofile-use"
else
  echo "E11 VERDICT: BINDING — rlibs differ; the profile applies in this invocation"
fi
