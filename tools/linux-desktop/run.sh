#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
mkdir -p "$1"
artifacts=$(CDPATH= cd -- "$1" && pwd)
snapshot=$(mktemp -d "${TMPDIR:-/tmp}/kd-linux-desktop.XXXXXXXX")
trap 'rm -rf "$snapshot"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Copy only source, including uncommitted changes under test. The container
# writes Flutter outputs and generated files to its own filesystem.
git -C "$root" ls-files -z --cached --others --exclude-standard |
    tar -C "$root" -c --null -T - -f - |
    tar -C "$snapshot" -xf -

case "$(docker info --format '{{.Architecture}}')" in
    aarch64|arm64) arch=arm64 ;;
    x86_64|amd64) arch=amd64 ;;
    *) echo "Linux desktop tests require an ARM64 or x86_64 Docker host" >&2; exit 1 ;;
esac
cache=kd-linux-desktop-$arch
image=kd-linux-desktop:$arch
BUILDX_CONFIG="${TMPDIR:-/tmp}/kd-linux-desktop-buildx" docker build -t "$image" "$snapshot/tools/linux-desktop"

docker run --rm --init \
    --mount "type=bind,src=$snapshot,dst=/source,readonly" \
    --mount "type=volume,src=$cache-target,dst=/target" \
    --mount "type=volume,src=$cache-registry,dst=/opt/cargo/registry" \
    --mount "type=volume,src=$cache-pub,dst=/pub-cache" \
    --mount "type=volume,src=$cache-bundle,dst=/workspace/apps/desktop/build" \
    "$image" sh /source/tools/linux-desktop/build.sh

docker run --rm --init --network none --shm-size=512m \
    --mount "type=bind,src=$snapshot,dst=/source,readonly" \
    --mount "type=bind,src=$artifacts,dst=/artifacts" \
    --mount "type=volume,src=$cache-target,dst=/target,readonly" \
    --mount "type=volume,src=$cache-bundle,dst=/workspace/apps/desktop/build,readonly" \
    "$image" python3 /source/tools/linux-desktop/scenarios.py /artifacts
