#!/usr/bin/env bash
set -euo pipefail

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
mkdir -p "$1"
artifacts=$(CDPATH= cd -- "$1" && pwd)
mode=${2:-}
stage=test
brand=${KD_BRAND_FILE:-config/brand.example.toml}
case "$mode" in
    --package)
        stage=package
        arch=${3:-amd64}
        brand=${KD_BRAND_FILE:-config/brand.official.toml}
        ;;
    --deb)
        arch=amd64
        deb=$(CDPATH= cd -- "$(dirname -- "$3")" && printf '%s/%s' "$PWD" "$(basename -- "$3")")
        ;;
    --checks|'')
        case "$(docker info --format '{{.Architecture}}')" in
            aarch64|arm64) arch=arm64 ;;
            x86_64|amd64) arch=amd64 ;;
            *) echo "Linux desktop tests require an ARM64 or x86_64 Docker host" >&2; exit 1 ;;
        esac
        ;;
    *) echo "Usage: $0 output [--package amd64|arm64 | --deb path | --checks]" >&2; exit 1 ;;
esac
case "$arch" in
    amd64|arm64) ;;
    *) echo "Unsupported package architecture: $arch" >&2; exit 1 ;;
esac
case "$brand" in
    "$root/"*) brand=${brand#"$root/"} ;;
    /*) echo "Choose a brand file in the checkout" >&2; exit 1 ;;
esac

snapshot=$(mktemp -d "${TMPDIR:-/tmp}/kd-linux-desktop.XXXXXXXX")
trap 'rm -rf "$snapshot"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Copy only source, including uncommitted changes under test. The container
# writes Flutter outputs and generated files to its own filesystem.
git -C "$root" ls-files -z --cached --others --exclude-standard |
    tar -C "$root" -c --null -T - -f - |
    tar -C "$snapshot" -xf -

test -f "$snapshot/$brand"
# Parallel checkouts can set KD_LINUX_DOCKER_PREFIX to keep their images and caches apart.
prefix=${KD_LINUX_DOCKER_PREFIX:-kd-linux-desktop}
cache=$prefix-$arch
image=$prefix:$arch-$stage
platform=linux/$arch
BUILDX_CONFIG="${TMPDIR:-/tmp}/kd-linux-desktop-buildx" docker build \
    --build-arg FLUTTER_STORAGE_BASE_URL \
    --platform "$platform" --target "$stage" -t "$image" "$snapshot/tools/linux-desktop"

cache_mount() {
    if [[ -n ${KD_LINUX_CACHE_DIR:-} ]]; then
        mkdir -p "$KD_LINUX_CACHE_DIR/$1"
        printf 'type=bind,src=%s,dst=%s' "$(cd "$KD_LINUX_CACHE_DIR/$1" && pwd)" "$2"
    else
        printf 'type=volume,src=%s-%s,dst=%s' "$cache" "$1" "$2"
    fi
}

source_mount="type=bind,src=$snapshot,dst=/source,readonly"
artifacts_mount="type=bind,src=$artifacts,dst=/artifacts"
target_mount="type=volume,src=$cache-target,dst=/target"
bundle_mount="type=volume,src=$cache-bundle,dst=/workspace/apps/desktop/build"
build_mode=bundle
if [[ $mode == --package ]]; then
    build_mode=package
    # Keep the CI build and local package build on the same path.
    bundle_mount="type=volume,dst=/workspace/apps/desktop/build"
elif [[ $mode == --deb ]]; then
    build_mode=peers
elif [[ $mode == --checks ]]; then
    build_mode=checks
fi

docker run --rm --init --platform "$platform" \
    --mount "$source_mount" --mount "$artifacts_mount" \
    --mount "$target_mount" --mount "$bundle_mount" \
    --mount "$(cache_mount registry /opt/cargo/registry)" \
    --mount "$(cache_mount codecs /codecs)" \
    --mount "$(cache_mount pub /pub-cache)" \
    "$image" sh /source/tools/linux-desktop/build.sh "$build_mode" "$brand"

if [[ $mode == --package || $mode == --checks ]]; then
    exit 0
fi

scenario=/source/tools/linux-desktop/scenarios.py
if [[ $mode == --deb ]]; then
    docker run --rm --init --platform "$platform" --network none --shm-size=512m \
        --mount "$source_mount" --mount "$artifacts_mount" --mount "$target_mount,readonly" \
        --mount "type=bind,src=$deb,dst=/tmp/kubedesk.deb,readonly" \
        "$image" sh -ec 'dpkg -i /tmp/kubedesk.deb; exec python3 "$1" /artifacts --installed' sh "$scenario"
else
    docker run --rm --init --platform "$platform" --network none --shm-size=512m \
        --mount "$source_mount" --mount "$artifacts_mount" \
        --mount "$target_mount,readonly" --mount "$bundle_mount,readonly" \
        "$image" python3 "$scenario" /artifacts
fi
