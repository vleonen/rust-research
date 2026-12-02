# rust-research environment (aarch64)
# Pinned base: rust:1-slim @ digest (rustup + cargo + rustc baked in, Debian userland)
# Local tag: rust-research-env:aarch64-v1.1 = this recipe (libssl-dev added;
# its Debian version floats, 3.5.9 at time of writing — baked via docker
# commit on opi6 for typst's openssl-sys dep). aarch64-v1.2 = v1.1 + vendor
# kernel-matched /usr/sbin/perf (counter studies; needs seccomp=unconfined).
# Workspace is bind-mounted at /work by scripts/docker-run.sh — this image
# contains only the environment; no project state is baked in.
FROM rust@sha256:391b75c3f92c9be38199a8c5b93a4e05394f1b33e288aac99f327706f918a578

ARG UID=1001
ARG GID=1001
ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential cmake ninja-build git curl ca-certificates perl python3 \
    pkg-config libzstd-dev zlib1g-dev xz-utils binutils file procps less \
    libssl-dev \
    && rm -rf /var/lib/apt/lists/*

# toolchains in the official image live here; make them writable by the
# builder user (rustup toolchain link writes settings into RUSTUP_HOME)
RUN groupadd -g ${GID} builder \
    && useradd -m -u ${UID} -g ${GID} -s /bin/bash builder \
    && chown -R builder:builder /usr/local/rustup /usr/local/cargo

USER builder
WORKDIR /work
ENV PATH=/usr/local/cargo/bin:${PATH}
CMD ["/bin/bash"]
