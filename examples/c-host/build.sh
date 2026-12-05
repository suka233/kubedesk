#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
target_dir=${CARGO_TARGET_DIR:-target/c-host}
mkdir -p "$target_dir/debug"
native_log="$target_dir/debug/c-host-native-libs.log"
# Colored output would leave escape codes in the printed linker flags.
CARGO_TERM_COLOR=never CARGO_TARGET_DIR="$target_dir" cargo rustc -p kd-sdk --lib -- --print=native-static-libs 2>"$native_log" || {
    cat "$native_log" >&2
    exit 1
}
native_libs=$(sed -n 's/.*native-static-libs: //p' "$native_log" | tail -n 1)
if [ -z "$native_libs" ]; then
    echo "Could not determine native static-library link flags" >&2
    exit 1
fi
codec_libs=$(pkg-config --libs vpx dav1d)
# The compiler supplies the platform frameworks and system library flags.
# shellcheck disable=SC2086
cc -std=c11 -Wall -Wextra -Werror -I crates/kd-sdk/include \
    examples/c-host/main.c "$target_dir/debug/libkd_sdk.a" \
    $native_libs $codec_libs -o "$target_dir/debug/c-host"
