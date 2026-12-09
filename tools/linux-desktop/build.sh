#!/bin/sh
set -eu

cp -a /source/. /workspace
cd /workspace
export KD_BRAND_FILE="/workspace/$2"

codec_key=$(cat tools/linux-desktop/static-codecs.sh tools/linux-desktop/Dockerfile | sha256sum)
codec_prefix="/codecs/$(dpkg --print-architecture)-${codec_key%% *}"
sh tools/linux-desktop/static-codecs.sh "$codec_prefix"
export KD_VPX_LIB_DIR="$codec_prefix/lib" KD_VPX_INCLUDE_DIR="$codec_prefix/include" KD_VPX_STATIC=1
export KD_DAV1D_LIB_DIR="$codec_prefix/lib" KD_DAV1D_INCLUDE_DIR="$codec_prefix/include" KD_DAV1D_STATIC=1

if [ "$1" = checks ]; then
  rustup component add clippy
  cargo clippy --locked --workspace --all-targets --features kd-agent/linux-service-test -- -D warnings
  PS1= RUST_TEST_THREADS=1 cargo test --locked -j 1 \
    -p kd-agent -p kd-assist -p kd-capture -p kd-clipboard -p kd-core -p kd-flutter \
    -p kd-input -p kd-portal -p kd-proto -p kd-sdk -p kd-session \
    --features kd-agent/linux-service-test
  xvfb-run -a -s '-screen 0 1280x800x24 -nolisten tcp' cargo test --locked -p kd-capture \
    linux::tests::x11_capture_changes_with_window -- --ignored --exact
  dbus-run-session -- sh -ec '
    export DBUS_SYSTEM_BUS_ADDRESS="$DBUS_SESSION_BUS_ADDRESS"
    cargo test --locked -p kd-agent --features linux-service-test \
      linux::session::tests::logind_inhibit_uses_one_fd_for_overlapping_connections -- --ignored --exact
  '
  flutter pub get --enforce-lockfile
  for project in flutter_packages/kd_bridge apps/desktop; do
    (cd "$project" && flutter test --no-pub)
  done
  exit 0
fi

if [ "$1" != peers ]; then
  (
    cd apps/desktop
    flutter pub get --enforce-lockfile
    flutter build linux --release --no-pub
  )
fi

if [ "$1" != peers ]; then
  # GTK is already a dependency of the Linux desktop bundle.
  cc -O2 -Wall -Wextra -Werror tools/linux-desktop/service-approval.c \
    $(pkg-config --cflags --libs gtk+-3.0) -o "$CARGO_TARGET_DIR/release/kubedesk-approval"
fi

if [ "$1" = package ]; then
  cargo build --locked --release -p kd-agent --bin kubedesk-agent
  python3 tools/linux-desktop/package/package.py "$codec_prefix" /artifacts
elif [ "$1" = bundle ]; then
  cargo build --locked --release -j 1 -p kd-server -p kd-cli -p kd-agent \
    --features kd-agent/linux-service-test --bin kubedesk-server --bin kubedesk --bin kubedesk-agent
else
  cargo build --locked --release -p kd-server -p kd-cli --bin kubedesk-server --bin kubedesk
fi
