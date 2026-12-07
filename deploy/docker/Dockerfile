# syntax=docker/dockerfile:1
FROM --platform=$BUILDPLATFORM node:24-bookworm-slim AS node-runtime

FROM --platform=$BUILDPLATFORM rust:1.94.1-bookworm AS wasm-builder
WORKDIR /kubedesk-wasm-src
# Node for the build platform; the WASM build runs natively, not under emulation.
COPY --from=node-runtime /usr/local/bin/node /usr/local/bin/node
ENV WASM_BINDGEN=/usr/local/cargo/bin/wasm-bindgen
RUN rustup target add wasm32-unknown-unknown \
    && cargo install wasm-bindgen-cli --version 0.2.130 --locked
# The image already supplies the toolchain and WASM target for this build.
ENV RUSTUP_TOOLCHAIN=1.94.1
COPY Cargo.toml Cargo.lock rust-toolchain.toml ./
COPY crates ./crates
COPY examples ./examples
COPY tools/release/sign-channel ./tools/release/sign-channel
COPY packages/web-sdk/scripts ./packages/web-sdk/scripts
RUN --mount=type=cache,id=kubedesk-cargo-registry,target=/usr/local/cargo/registry,sharing=locked \
    --mount=type=cache,id=kubedesk-wasm-target,target=/kubedesk-wasm-src/target,sharing=locked \
    find crates examples tools -type f -exec touch {} + \
    && node packages/web-sdk/scripts/build-wasm.mjs

FROM --platform=$BUILDPLATFORM node:24-bookworm-slim AS web-builder
WORKDIR /build
RUN npm install --global pnpm@11.15.0
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml tsconfig.base.json ./
COPY apps ./apps
COPY packages ./packages
COPY --from=wasm-builder /kubedesk-wasm-src/packages/web-sdk/wasm ./packages/web-sdk/wasm
RUN pnpm install --frozen-lockfile \
    && pnpm --filter @kubedesk/web-admin build \
    && pnpm --filter @kubedesk/web-client build:app

FROM --platform=$BUILDPLATFORM rust:1.94.1-bookworm AS builder
ARG BUILDARCH
ARG TARGETARCH
ENV RUSTUP_TOOLCHAIN=1.94.1 \
    CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER=x86_64-linux-gnu-gcc \
    CC_x86_64_unknown_linux_gnu=x86_64-linux-gnu-gcc \
    AR_x86_64_unknown_linux_gnu=x86_64-linux-gnu-ar \
    CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER=aarch64-linux-gnu-gcc \
    CC_aarch64_unknown_linux_gnu=aarch64-linux-gnu-gcc \
    AR_aarch64_unknown_linux_gnu=aarch64-linux-gnu-ar
WORKDIR /build
RUN set -eu; \
    case "$TARGETARCH" in \
        amd64) task_target=x86_64-unknown-linux-gnu; task_compiler=gcc-x86-64-linux-gnu; task_headers=libc6-dev-amd64-cross ;; \
        arm64) task_target=aarch64-unknown-linux-gnu; task_compiler=gcc-aarch64-linux-gnu; task_headers=libc6-dev-arm64-cross ;; \
        *) exit 1 ;; \
    esac; \
    if [ "$BUILDARCH" != "$TARGETARCH" ]; then \
        apt-get update; \
        apt-get install -y --no-install-recommends "$task_compiler" "$task_headers"; \
        rm -rf /var/lib/apt/lists/*; \
    fi; \
    rustup target add "$task_target"; \
    printf '%s\n' "$task_target" > /build/rust-target
COPY Cargo.toml Cargo.lock rust-toolchain.toml ./
COPY crates ./crates
COPY examples ./examples
COPY tools/release/sign-channel ./tools/release/sign-channel
RUN --mount=type=cache,id=kubedesk-cargo-registry,target=/usr/local/cargo/registry,sharing=locked \
    --mount=type=cache,id=kubedesk-server-target-${BUILDARCH}-${TARGETARCH},target=/build/target,sharing=locked \
    read -r task_target < /build/rust-target \
    && find crates examples tools -type f -exec touch {} + \
    && cargo build --locked --release --target "$task_target" -p kd-server \
    && cp "target/$task_target/release/kubedesk-server" /build/kubedesk-server

FROM debian:bookworm-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 65532 app \
    && useradd --uid 65532 --gid app --no-create-home --shell /usr/sbin/nologin app \
    && mkdir /data \
    && chown app:app /data
COPY --from=builder /build/kubedesk-server /usr/local/bin/kubedesk-server
COPY --from=web-builder /build/apps/web-admin/dist /opt/web/admin
COPY --from=web-builder /build/apps/web-client/dist /opt/web/web
USER 65532:65532
WORKDIR /data
VOLUME ["/data"]
EXPOSE 8080/tcp 8080/udp
ENTRYPOINT ["kubedesk-server"]
CMD ["--data-dir", "/data", "--http-listen", "0.0.0.0:8080", "--web-root", "/opt/web"]
