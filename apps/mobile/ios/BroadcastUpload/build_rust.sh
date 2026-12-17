#!/bin/sh
set -eu

repository=$(CDPATH= cd -- "$SRCROOT/../../.." && pwd)
export PATH="${HOME}/.cargo/bin:${PATH}"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-${KD_TARGET_DIR:-$repository/target}}"
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-3}"
cd "$repository"

set --
for architecture in $ARCHS; do
  case "$PLATFORM_NAME:$architecture" in
    iphoneos:arm64) target=aarch64-apple-ios ;;
    iphonesimulator:arm64) target=aarch64-apple-ios-sim ;;
    iphonesimulator:x86_64) target=x86_64-apple-ios ;;
    *) echo "Unsupported broadcast target: $PLATFORM_NAME:$architecture" >&2; exit 1 ;;
  esac
  cargo rustc --locked -p kd-core --lib --target "$target" --profile release-small \
    --no-default-features --features broadcast --crate-type staticlib
  set -- "$@" "$CARGO_TARGET_DIR/$target/release-small/libkd_core.a"
done

output="$TARGET_TEMP_DIR/libkd_broadcast.a"
if [ "$#" -eq 1 ]; then
  cp "$1" "$output"
else
  xcrun lipo -create "$@" -output "$output"
fi
