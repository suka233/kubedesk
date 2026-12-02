FROM rust:1.94.1-slim-bookworm

RUN apt-get update && apt-get install -y --no-install-recommends \
    xvfb xdotool xclip x11-utils xterm xfonts-base \
    build-essential pkg-config cmake libvpx-dev libdav1d-dev libasound2-dev ca-certificates \
    dbus-x11 at-spi2-core openbox python3-gi gir1.2-gtk-3.0 \
    && rm -rf /var/lib/apt/lists/* \
    && rustup component add clippy rustfmt

COPY container.sh /usr/local/bin/linux-test
WORKDIR /workspace
ENV DISPLAY=:99 CARGO_TARGET_DIR=/target LANG=C.UTF-8 LC_ALL=C.UTF-8 RUSTUP_TOOLCHAIN=1.94.1
ENTRYPOINT ["sh", "/usr/local/bin/linux-test"]
