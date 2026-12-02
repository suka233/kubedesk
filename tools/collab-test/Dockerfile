# syntax=docker/dockerfile:1
FROM rust:1.94.1-slim-bookworm AS builder
ARG TARGETARCH
ENV RUSTUP_TOOLCHAIN=1.94.1
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        build-essential pkg-config cmake libvpx-dev libdav1d-dev libasound2-dev \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /build
COPY Cargo.toml Cargo.lock rust-toolchain.toml ./
COPY crates ./crates
COPY examples/sdk-echo ./examples/sdk-echo
COPY examples/remote-probe ./examples/remote-probe
COPY tools/release/sign-channel ./tools/release/sign-channel
COPY config/brand.example.toml ./config/brand.example.toml
RUN --mount=type=cache,id=kubedesk-cargo-registry,target=/usr/local/cargo/registry,sharing=locked \
    --mount=type=cache,id=kubedesk-netsim-target-${TARGETARCH},target=/build/target,sharing=locked \
    find crates examples tools -type f -exec touch {} + \
    && cargo build --locked --release -p kd-server -p kd-cli --bin kubedesk-server --bin kubedesk \
    && cp target/release/kubedesk-server target/release/kubedesk /usr/local/bin/

FROM builder AS cli-tests
RUN --mount=type=cache,id=kubedesk-cargo-registry,target=/usr/local/cargo/registry,sharing=locked \
    --mount=type=cache,id=kubedesk-netsim-target-${TARGETARCH},target=/build/target,sharing=locked \
    PS1='' RUST_TEST_THREADS=2 cargo test --locked --release --no-fail-fast -p kd-cli

FROM builder AS capture-tests
RUN apt-get update \
    && apt-get install -y --no-install-recommends xvfb x11-utils \
    && rm -rf /var/lib/apt/lists/*
RUN --mount=type=cache,id=kubedesk-cargo-registry,target=/usr/local/cargo/registry,sharing=locked \
    --mount=type=cache,id=kubedesk-netsim-target-${TARGETARCH},target=/build/target,sharing=locked \
    export DISPLAY=:99; Xvfb "$DISPLAY" -screen 0 1280x800x24 -nolisten tcp & \
    for attempt in $(seq 1 100); do \
        if xdpyinfo >/dev/null 2>&1; then break; fi; sleep 0.05; \
    done; \
    cargo test --locked --release -p kd-capture --test native two_native_sources_on_one_output -- --ignored --nocapture

FROM debian:bookworm-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates python3 libvpx7 libdav1d6 libasound2 xvfb x11-utils xdotool xclip \
    && rm -rf /var/lib/apt/lists/*
COPY --from=builder /usr/local/bin/kubedesk-server /usr/local/bin/kubedesk /usr/local/bin/
ENV DISPLAY=:99
