FROM ubuntu:22.04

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
    libgtk-3-dev libasound2-dev \
    libgl1-mesa-dri libegl-mesa0 fonts-dejavu-core \
    dbus-x11 imagemagick openbox python3-gi python3-pil \
    weston xwayland xclip xdotool x11-utils xvfb xauth \
    && rm -rf /var/lib/apt/lists/*

RUN case "$TARGETARCH" in arm64) rust_arch=aarch64;; amd64) rust_arch=x86_64;; *) exit 1;; esac \
    && wget -q "https://static.rust-lang.org/rustup/dist/$rust_arch-unknown-linux-gnu/rustup-init" -O /tmp/rustup-init \
    && chmod +x /tmp/rustup-init \
    && /tmp/rustup-init -y --no-modify-path --profile minimal --default-toolchain "$RUST_VERSION" \
    && rm /tmp/rustup-init
ENV RUSTUP_TOOLCHAIN=$RUST_VERSION

# The tagged SDK can bootstrap its Linux ARM64 Dart and engine artifacts even
# when the full SDK archive is only published for x86_64.
RUN git clone --depth 1 --branch "$FLUTTER_VERSION" https://github.com/flutter/flutter.git /opt/flutter \
    && flutter precache --linux \
    && flutter --version

RUN apt-get update && apt-get install -y --no-install-recommends \
    meson nasm tesseract-ocr-eng tesseract-ocr \
    && rm -rf /var/lib/apt/lists/*

# Jammy ships older codec headers than the SDK requires. Build shared codecs
# on the same glibc baseline and make them available as system libraries.
RUN mkdir -p /tmp/vpx /tmp/dav1d \
    && wget -q https://storage.googleapis.com/downloads.webmproject.org/releases/webm/libvpx-1.15.2.tar.gz -O /tmp/vpx.tar.gz \
    && tar -xzf /tmp/vpx.tar.gz --strip-components=1 -C /tmp/vpx \
    && cd /tmp/vpx \
    && ./configure --prefix=/opt/codecs --enable-shared --disable-static --disable-examples --disable-tools --disable-docs --disable-unit-tests \
    && make -j3 && make install \
    && wget -q https://github.com/videolan/dav1d/archive/refs/tags/1.5.1.tar.gz -O /tmp/dav1d.tar.gz \
    && tar -xzf /tmp/dav1d.tar.gz --strip-components=1 -C /tmp/dav1d \
    && meson setup /tmp/dav1d/build /tmp/dav1d --prefix=/opt/codecs --libdir=lib --default-library=shared -Denable_tests=false -Denable_tools=false \
    && ninja -C /tmp/dav1d/build -j3 install \
    && printf '%s\n' /opt/codecs/lib > /etc/ld.so.conf.d/kubedesk-codecs.conf \
    && ldconfig \
    && rm -rf /tmp/vpx /tmp/dav1d /tmp/vpx.tar.gz /tmp/dav1d.tar.gz

ENV KD_VPX_LIB_DIR=/opt/codecs/lib \
    KD_VPX_INCLUDE_DIR=/opt/codecs/include \
    KD_DAV1D_LIB_DIR=/opt/codecs/lib \
    KD_DAV1D_INCLUDE_DIR=/opt/codecs/include

WORKDIR /workspace
