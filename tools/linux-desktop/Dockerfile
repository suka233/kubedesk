FROM ubuntu:22.04 AS builder

ARG TARGETARCH
ARG FLUTTER_VERSION=3.44.9
ARG RUST_VERSION=1.94.1

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    CARGO_HOME=/opt/cargo \
    RUSTUP_HOME=/opt/rustup \
    PUB_CACHE=/pub-cache \
    CARGO_TARGET_DIR=/target \
    CARGO_BUILD_JOBS=3 \
    FLUTTER_SUPPRESS_ANALYTICS=true \
    CI=true \
    PATH=/opt/flutter/bin:/opt/cargo/bin:$PATH

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl git wget unzip xz-utils zip \
    build-essential clang cmake ninja-build pkg-config \
    libgtk-3-dev libasound2-dev libpipewire-0.3-dev meson nasm \
    && rm -rf /var/lib/apt/lists/*

RUN case "$TARGETARCH" in arm64) rust_arch=aarch64;; amd64) rust_arch=x86_64;; *) exit 1;; esac \
    && wget -q "https://static.rust-lang.org/rustup/dist/$rust_arch-unknown-linux-gnu/rustup-init" -O /tmp/rustup-init \
    && chmod +x /tmp/rustup-init \
    && /tmp/rustup-init -y --no-modify-path --profile minimal --default-toolchain "$RUST_VERSION" \
    && rm /tmp/rustup-init
ENV RUSTUP_TOOLCHAIN=$RUST_VERSION

# The tagged SDK can bootstrap its Linux ARM64 Dart and engine artifacts even
# when the full SDK archive is only published for x86_64.
ARG FLUTTER_STORAGE_BASE_URL
RUN git clone --depth 1 --branch "$FLUTTER_VERSION" https://github.com/flutter/flutter.git /opt/flutter \
    && flutter precache --linux \
    && flutter --version

WORKDIR /workspace

FROM builder AS package
RUN apt-get update && apt-get install -y --no-install-recommends \
    desktop-file-utils dpkg-dev file lintian python3-tomli \
    && rm -rf /var/lib/apt/lists/*

FROM builder AS test
RUN apt-get update && apt-get install -y --no-install-recommends \
    dbus-x11 desktop-file-utils fonts-dejavu-core grim imagemagick libegl-mesa0 \
    libgl1-mesa-dri openbox pipewire python3-gi python3-pil python3-tomli sway tesseract-ocr \
    tesseract-ocr-eng weston wireplumber xdg-desktop-portal xdg-desktop-portal-wlr xwayland xclip xdg-utils \
    xdotool x11-utils xvfb xauth \
    && rm -rf /var/lib/apt/lists/*

RUN rustup component add clippy && useradd --create-home desktop-test
