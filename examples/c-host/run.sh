#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
if [ "${KD_C_HOST_SKIP_BUILD:-0}" != 1 ]; then
    sh examples/c-host/build.sh
fi
target_dir=${CARGO_TARGET_DIR:-target/c-host}
exec "$target_dir/debug/c-host" "$@"
