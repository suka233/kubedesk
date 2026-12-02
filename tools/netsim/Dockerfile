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
    && cargo build --locked --release -p kd-server -p kd-cli \
    && cp target/release/kubedesk-server target/release/kubedesk /usr/local/bin/

FROM debian:bookworm-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates iproute2 iptables tcpdump procps python3 libvpx7 libdav1d6 libasound2 \
    && rm -rf /var/lib/apt/lists/*
COPY --from=builder /usr/local/bin/kubedesk-server /usr/local/bin/kubedesk /usr/local/bin/
COPY tools/netsim/*.py /opt/netsim/
ENV PYTHONDONTWRITEBYTECODE=1
WORKDIR /opt/netsim
ENTRYPOINT ["python3", "-u", "lab.py"]
CMD ["all"]
