#!/usr/bin/env bash
# Run a command inside the rust-research environment container.
# The project workspace ($ROOT) is bind-mounted at /work; the image contains
# only the pinned environment (rust:1-slim digest + build tools).
#
# usage: scripts/docker-run.sh <command...>
# env overrides: IMAGE=rust-research-env:aarch64-v1
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(dirname "$HERE")"
IMAGE="${IMAGE:-rust-research-env:aarch64-v1}"

# persistent cargo registry + rustup home across container runs
mkdir -p "$ROOT/.container-cargo-registry" "$ROOT/.container-rustup"

exec docker run --rm \
  --user "$(id -u):$(id -g)" \
  -v "$ROOT:/work" \
  -v "$ROOT/.container-cargo-registry:/usr/local/cargo/registry" \
  -v "$ROOT/.container-rustup:/usr/local/rustup" \
  -w /work \
  -e RSEARCH_ROOT=/work \
  -e HOME=/home/builder \
  "$IMAGE" bash -ec '
    # first run: seed the persistent rustup home with the image-baked toolchain
    if [ ! -d /work/.container-rustup/toolchains ]; then
      cp -a /usr/local/rustup/. /work/.container-rustup/
    fi
    exec "$@"
  ' init "$@"
