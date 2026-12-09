#!/bin/sh
set -eu

cp -a /source/. /workspace
export KD_BRAND_FILE=/workspace/config/brand.example.toml
cd apps/desktop
flutter pub get --enforce-lockfile
flutter build linux --release --no-pub
cd ../..
cargo build --locked --release -p kd-server -p kd-cli --bin kubedesk-server --bin kubedesk
