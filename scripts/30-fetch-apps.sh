#!/usr/bin/env bash
# Clone target applications at their latest release tags and fetch benchmark
# corpora. Versions are recorded in $RESULTS/versions.txt.
set -euo pipefail
. "$(dirname "$0")/env.sh"

mkdir -p "$APPS" "$CORPORA" "$RESULTS"
VERSIONS="$RESULTS/versions.txt"
touch "$VERSIONS"

latest_tag() { # $1 = repo (owner/name) — prefer the latest GitHub release, fall back to tags
  local tag
  tag=$(curl -sf "https://api.github.com/repos/$1/releases/latest" | jq -r .tag_name 2>/dev/null)
  if [ -n "$tag" ] && [ "$tag" != "null" ]; then echo "$tag"; return; fi
  git ls-remote --tags --refs "https://github.com/$1.git" \
    | awk -F/ '{print $3}' \
    | grep -E '^v?[0-9]+(\.[0-9]+)+$' | sort -V | tail -n 1
}

clone_pinned() { # $1 = repo, $2 = dir name
  local repo="$1" name="$2" dir="$APPS/$2"
  if [ -d "$dir/.git" ]; then echo "$2 already cloned"; return; fi
  local tag; tag="$(latest_tag "$repo")"
  echo "=== Cloning $repo @ $tag ==="
  git clone --depth 1 --branch "$tag" "https://github.com/$repo.git" "$dir"
  echo "$2=$tag" >> "$VERSIONS"
}

clone_pinned "BurntSushi/ripgrep"  "ripgrep"
clone_pinned "astral-sh/ruff"      "ruff"
clone_pinned "XAMPPRocky/tokei"    "tokei"
clone_pinned "typst/typst"         "typst"

# --- Corpus: Linux kernel source (for ripgrep + tokei) -----------------------
KVER="6.12"
if [ ! -d "$CORPORA/linux-$KVER" ]; then
  echo "=== Downloading linux-$KVER corpus ==="
  curl -fL --retry 3 -o "/tmp/opencode/linux-$KVER.tar.xz" \
    "https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-$KVER.tar.xz"
  tar -xJf "/tmp/opencode/linux-$KVER.tar.xz" -C "$CORPORA"
  rm -f "/tmp/opencode/linux-$KVER.tar.xz"
fi

# --- Corpus: CPython source (for ruff) ---------------------------------------
if [ ! -d "$CORPORA/cpython" ]; then
  echo "=== Cloning CPython corpus ==="
  git clone --depth 1 --branch v3.14.0 \
    https://github.com/python/cpython.git "$CORPORA/cpython"
fi

# --- Corpus: generated typst document ----------------------------------------
if [ ! -f "$CORPORA/typst-doc/main.typ" ]; then
  echo "=== Generating typst benchmark document ==="
  mkdir -p "$CORPORA/typst-doc"
  python3 "$(dirname "$0")/gen-typst-doc.py" "$CORPORA/typst-doc/main.typ"
fi

echo "=== Corpora present ==="
du -sh "$CORPORA"/* 2>/dev/null
cat "$VERSIONS"
echo "App + corpus fetch complete."
