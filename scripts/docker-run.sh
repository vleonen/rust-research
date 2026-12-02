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
IMAGE="${IMAGE:-rust-research-env:aarch64-v1.1}"

# persistent cargo registry + rustup home across container runs
mkdir -p "$ROOT/.container-cargo-registry" "$ROOT/.container-rustup"

exec docker run --rm \
  --user "$(id -u):$(id -g)" \
  -v "$ROOT:/work" \
  -v "$ROOT/.container-cargo-registry:/usr/local/cargo/registry" \
  -v "$ROOT/.container-rustup:/container-rustup" \
  -w /work \
  -e RSEARCH_ROOT=/work \
  -e HOME=/home/builder \
  -e RUSTUP_HOME=/container-rustup \
  -e CARGO_HOME=/usr/local/cargo \
  -e PATH=/work/llvm/install/bin:/usr/local/cargo/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  "$IMAGE" bash -ec '
    # first run: seed the persistent rustup home from the image-baked toolchain
    if [ ! -d /container-rustup/toolchains ]; then
      cp -a /usr/local/rustup/. /container-rustup/
    fi
    exec bash -ec "$*" runner
  ' init "$@"
