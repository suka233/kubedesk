#!/bin/sh
set -eu

scenario=${1:-all}
if [ "$#" -gt 1 ]; then
    echo "Usage: sh tools/netsim/run.sh [all|cone-cone|cone-symmetric|symmetric-symmetric|lossy|high-latency|ws-only|relay-burst]" >&2
    exit 2
fi
case "$scenario" in
    all|cone-cone|cone-symmetric|symmetric-symmetric|lossy|high-latency|ws-only|relay-burst) ;;
    *) echo "Unknown scenario: $scenario" >&2; exit 2 ;;
esac

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$root"
docker info --format 'Docker: {{.OSType}}/{{.Architecture}}'
build_config=$(mktemp -d "${TMPDIR:-/tmp}/netsim-buildx.XXXXXX")
trap 'rm -rf "$build_config"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
BUILDX_CONFIG="$build_config" docker build --progress=plain \
    -f tools/netsim/Dockerfile -t kubedesk-netsim:local .

results="target/netsim/$(date -u +%Y%m%dT%H%M%SZ)-$$"
mkdir -p "$results"
echo "Results: $results"
docker run --rm --init --privileged --network none \
    --mount "type=bind,src=$root/$results,dst=/results" \
    kubedesk-netsim:local "$scenario"
