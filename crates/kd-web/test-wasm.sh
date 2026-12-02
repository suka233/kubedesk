#!/bin/sh
set -eu
repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$repo_root"
cargo build --locked -p kd-web --example crypto_bridge
test_target=${CARGO_TARGET_DIR:-$repo_root/target}
case "$test_target" in
  /*) ;;
  *) test_target="$repo_root/$test_target" ;;
esac
export KD_CRYPTO_BRIDGE="$test_target/debug/examples/crypto_bridge"
export CARGO_TARGET_WASM32_UNKNOWN_UNKNOWN_RUNNER="${WASM_BINDGEN_TEST_RUNNER:-wasm-bindgen-test-runner}"
cargo test --locked -p kd-web --target wasm32-unknown-unknown --test wasm
