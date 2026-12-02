#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
cbindgen --config crates/kd-sdk/cbindgen.toml --crate kd-sdk --output crates/kd-sdk/include/kubedesk.h "$@"
