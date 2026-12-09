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

if [ "$1" != peers ]; then
  (
    cd apps/desktop
    flutter pub get --enforce-lockfile
    flutter build linux --release --no-pub
  )
fi

if [ "$1" = package ]; then
  python3 tools/linux-desktop/package/package.py "$codec_prefix" /artifacts
else
  cargo build --locked --release -p kd-server -p kd-cli --bin kubedesk-server --bin kubedesk
fi
