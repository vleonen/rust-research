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

# persistent cargo registry across container runs (toolchain stays in image)
mkdir -p "$ROOT/.container-cargo-registry"

exec docker run --rm \
  --user "$(id -u):$(id -g)" \
  -v "$ROOT:/work" \
  -v "$ROOT/.container-cargo-registry:/usr/local/cargo/registry" \
  -w /work \
  -e RSEARCH_ROOT=/work \
  -e HOME=/home/builder \
  "$IMAGE" bash -ec "$*"
