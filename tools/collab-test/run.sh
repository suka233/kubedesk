#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$root"
build_config=$(mktemp -d "${TMPDIR:-/tmp}/collab-buildx.XXXXXX")
trap 'rm -rf "$build_config"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
BUILDX_CONFIG="$build_config" docker build --progress=plain \
    -f tools/collab-test/Dockerfile -t kubedesk-collab-test:local .
python3 -u tools/collab-test/scenarios.py
