#!/usr/bin/env bash
set -euo pipefail

scripts=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
packages=$(CDPATH= cd -- "$1" && pwd)
mkdir -p "$2"
evidence=$(CDPATH= cd -- "$2" && pwd)
shift 2
if [[ $# == 0 ]]; then set -- ubuntu:22.04 ubuntu:24.04 debian:12 linuxdeepin/deepin:25; fi

shopt -s nullglob
debs=("$packages"/KubeDesk-*-linux-x86_64.deb)
images=("$packages"/KubeDesk-*-linux-x86_64.AppImage)
if [[ ${#debs[@]} != 1 || ${#images[@]} != 1 || ${debs[0]%.deb} != "${images[0]%.AppImage}" ]]; then
    echo "Expected one matching pair of x86_64 deb and AppImage packages" >&2
    exit 1
fi
deb=/packages/${debs[0]##*/}
appimage=/packages/${images[0]##*/}
(cd "$packages" && shasum -a 256 -c "${deb##*/}.sha256" "${appimage##*/}.sha256")

mounts=(
    --mount "type=bind,src=$packages,dst=/packages,readonly"
    --mount "type=bind,src=$scripts,dst=/scripts,readonly"
)
launch=("$appimage" --appimage-extract-and-run)
if [[ -n ${KD_LINUX_APPIMAGE_RUNNER:-} ]]; then
    runner=$(CDPATH= cd -- "$(dirname -- "$KD_LINUX_APPIMAGE_RUNNER")" && pwd)
    runner="$runner/$(basename -- "$KD_LINUX_APPIMAGE_RUNNER")"
    mounts+=(--mount "type=bind,src=$runner,dst=/usr/local/bin/appimage-runner,readonly")
    launch=(/usr/local/bin/appimage-runner "${launch[@]}")
fi

for distribution in "$@"; do
    label=${distribution//[:\/]/-}
    dest="$evidence/$label"
    mkdir -p "$dest"
    (
        container=$(docker create --platform linux/amd64 --init --network bridge --shm-size=512m \
            "${mounts[@]}" "$distribution" sleep infinity)
        cleanup() {
            docker cp "$container:/tmp/evidence/." "$dest/" 2>/dev/null || true
            docker rm -f "$container" > /dev/null
        }
        trap cleanup EXIT
        docker start "$container" > /dev/null
        docker exec "$container" sh -eu -c '
            export DEBIAN_FRONTEND=noninteractive
            mkdir /tmp/evidence
            cat /etc/os-release
            ldd --version | head -1
            apt-get update
            apt-get install -y --no-install-recommends "$1"
            dpkg-query -W -f="\${Status}\n" kubedesk
            dpkg-query -L kubedesk > /tmp/evidence/deb-paths.txt
            apt-cache policy libgtk-3-0 libgtk-3-0t64 libasound2 libasound2t64
            apt-get install -y --no-install-recommends dbus-x11 fonts-dejavu-core \
                imagemagick openbox tesseract-ocr tesseract-ocr-eng x11-utils xauth xdotool xvfb
            useradd -m smoke
            chown smoke /tmp/evidence
            test ! -c /dev/fuse
            if [ -n "$(ldconfig -p | grep -F libfuse.so.2)" ]; then exit 1; fi
            echo "No /dev/fuse and no libfuse.so.2"
        ' sh "$deb"
        docker network disconnect bridge "$container"
        entry=$(docker exec "$container" dpkg-query -L kubedesk | grep -E '^/usr/share/applications/[^/]+\.desktop$')
        id=$(basename "$entry" .desktop)
        docker exec --user smoke "$container" dbus-run-session -- xvfb-run -a \
            -s '-screen 0 1280x850x24' sh /scripts/smoke-window.sh "$id" deb '' kubedesk-desktop
        docker exec "$container" sh -eu -c '
            test "$(readlink /usr/bin/kubedesk-desktop)" = /opt/kubedesk/kubedesk-desktop
            while IFS= read -r path; do
                if [ -f "$path" ] || [ -L "$path" ]; then printf "%s\n" "$path"; fi
            done < /tmp/evidence/deb-paths.txt > /tmp/package-files
            apt-get purge -y kubedesk
            while IFS= read -r path; do
                if [ -e "$path" ] || [ -L "$path" ]; then
                    echo "Package file remains: $path" >&2
                    exit 1
                fi
            done < /tmp/package-files
            test ! -e /opt/kubedesk
            echo "PASS purge removed all $(wc -l < /tmp/package-files) packaged files and links"
        '
        docker exec --user smoke "$container" dbus-run-session -- xvfb-run -a \
            -s '-screen 0 1280x850x24' sh /scripts/smoke-window.sh "$id" appimage \
            "$appimage" "${launch[@]}"
    ) 2>&1 | tee "$dest/smoke.log"
done
