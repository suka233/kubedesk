#!/usr/bin/env bash
set -euo pipefail

scripts=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
packages=$(CDPATH= cd -- "$1" && pwd)
mkdir -p "$2"
evidence=$(CDPATH= cd -- "$2" && pwd)
shift 2

shopt -s nullglob
debs=("$packages"/KubeDesk-*-linux-*.deb)
images=("$packages"/KubeDesk-*-linux-*.AppImage)
if [[ ${#debs[@]} != 1 || ${#images[@]} != 1 || ${debs[0]%.deb} != "${images[0]%.AppImage}" ]]; then
    echo "Expected one matching pair of deb and AppImage packages" >&2
    exit 1
fi
deb=/packages/${debs[0]##*/}
appimage=/packages/${images[0]##*/}
arch=${deb##*-linux-}
arch=${arch%.deb}
case "$arch" in
    x86_64) platform=amd64 ;;
    aarch64) platform=arm64 ;;
    *) echo "Unsupported package architecture: $arch" >&2; exit 1 ;;
esac
if [[ $# == 0 ]]; then
    set -- ubuntu:22.04 ubuntu:24.04 debian:12
    if [[ $platform == amd64 ]]; then set -- "$@" linuxdeepin/deepin:25; fi
    set -- "$@" --clean-appimage
fi
(cd "$packages" && shasum -a 256 -c "${deb##*/}.sha256" "${appimage##*/}.sha256")

mounts=(
    --mount "type=bind,src=$packages,dst=/packages,readonly"
    --mount "type=bind,src=$scripts,dst=/scripts,readonly"
)
launch=("$appimage")
if [[ -n ${KD_LINUX_APPIMAGE_RUNNER:-} ]]; then
    runner=$(CDPATH= cd -- "$(dirname -- "$KD_LINUX_APPIMAGE_RUNNER")" && pwd)
    runner="$runner/$(basename -- "$KD_LINUX_APPIMAGE_RUNNER")"
    mounts+=(--mount "type=bind,src=$runner,dst=/usr/local/bin/appimage-runner,readonly")
    launch=(/usr/local/bin/appimage-runner "${launch[@]}")
fi

for distribution in "$@"; do
    label=${distribution//[:\/]/-}
    clean_appimage=false
    if [[ $distribution == --clean-appimage ]]; then
        distribution=ubuntu:22.04
        label=ubuntu-22.04-clean
        clean_appimage=true
    fi
    dest="$evidence/$label"
    mkdir -p "$dest"
    (
        container=$(docker create --platform "linux/$platform" --init --network bridge --shm-size=512m \
            --env http_proxy --env https_proxy --env no_proxy \
            "${mounts[@]}" "$distribution" sleep infinity)
        cleanup() {
            docker cp "$container:/tmp/evidence/." "$dest/" 2>/dev/null || true
            docker rm -f "$container" > /dev/null
        }
        trap cleanup EXIT
        docker start "$container" > /dev/null
        if $clean_appimage; then
            docker exec "$container" sh -eu -c '
                export DEBIAN_FRONTEND=noninteractive
                mkdir /tmp/evidence
                apt-get update
                apt-get install -y --no-install-recommends libgtk-3-0 \
                    libegl1 libgles2 libegl-mesa0 libgl1-mesa-dri \
                    dbus-x11 fonts-dejavu-core imagemagick openbox tesseract-ocr \
                    tesseract-ocr-eng x11-utils xauth xdotool xvfb
                useradd -m smoke
                chown smoke /tmp/evidence
                for library in libpipewire-0.3.so.0 libasound.so.2; do
                    if ldconfig -p | grep -F "$library"; then
                        echo "The clean AppImage test requires a system without $library" >&2
                        exit 1
                    fi
                    echo "PASS $library is absent"
                done
            '
            # Read the expected desktop ID from the matching package archive.
            entry=$(docker exec "$container" dpkg-deb --contents "$deb" |
                awk '$NF ~ "/usr/share/applications/[^/]+[.]desktop$" {print $NF}')
            id=$(basename "$entry" .desktop)
            docker network disconnect bridge "$container"
            docker exec --user smoke --env LANG=C --env LC_ALL=C --env KD_SMOKE_CLEAN_APPIMAGE=1 \
                "$container" dbus-run-session -- xvfb-run -a -s '-screen 0 1280x850x24' \
                sh /scripts/smoke-window.sh "$id" appimage "$arch" \
                "$appimage" "${launch[@]}" --appimage-extract-and-run
            exit 0
        fi
        docker exec "$container" sh -eu -c '
            export DEBIAN_FRONTEND=noninteractive
            mkdir /tmp/evidence
            cat /etc/os-release
            ldd --version | head -1
            apt-get update
            apt-get install -y --no-install-recommends "$1"
            dpkg-query -W -f="\${Status}\n" kubedesk
            test "$(dpkg-query -W -f="\${Architecture}" kubedesk)" = "$(dpkg --print-architecture)"
            dpkg-query -L kubedesk > /tmp/evidence/deb-paths.txt
            test "$(cat /proc/1/comm)" != systemd
            for path in /opt/kubedesk/kubedesk-agent /opt/kubedesk/kubedesk-approval \
                /var/lib/dpkg/info/kubedesk.postinst /var/lib/dpkg/info/kubedesk.prerm \
                /var/lib/dpkg/info/kubedesk.postrm; do
                test -x "$path"
            done
            test -f /usr/lib/systemd/system/kubedesk-agent.service
            grep -Fx "Type=simple" /usr/lib/systemd/system/kubedesk-agent.service
            /opt/kubedesk/kubedesk-agent --version
            if grep -aFq KD_TEST_SEAT_FILE /opt/kubedesk/kubedesk-agent; then
                echo "The production agent includes the test seat source" >&2
                exit 1
            fi
            echo "PASS deb installed its service and scripts without systemd"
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
            -s '-screen 0 1280x850x24' sh /scripts/smoke-window.sh "$id" deb "$arch" '' kubedesk-desktop
        docker exec "$container" sh -eu -c '
            test "$(readlink /usr/bin/kubedesk-desktop)" = /opt/kubedesk/kubedesk-desktop
            while IFS= read -r path; do
                if [ -f "$path" ] || [ -L "$path" ]; then printf "%s\n" "$path"; fi
            done < /tmp/evidence/deb-paths.txt > /tmp/package-files
            install -d -m 0700 /var/lib/kubedesk
            printf "example service state\n" > /var/lib/kubedesk/identity.key
            apt-get remove -y kubedesk
            test -f /var/lib/kubedesk/identity.key
            apt-get purge -y kubedesk
            test ! -e /var/lib/kubedesk
            test ! -e /run/kubedesk/panel.sock
            while IFS= read -r path; do
                if [ -e "$path" ] || [ -L "$path" ]; then
                    echo "Package file remains: $path" >&2
                    exit 1
                fi
            done < /tmp/package-files
            test ! -e /opt/kubedesk
            echo "PASS purge removed all $(wc -l < /tmp/package-files) packaged files and links"
        '
        docker exec --user smoke "$container" sh -eu -c '
            scratch=$(mktemp -d)
            trap "rm -rf -- \"$scratch\"" EXIT
            cd "$scratch"
            "$@" --appimage-extract >/dev/null
            test -x squashfs-root/kubedesk-desktop
            test -z "$(find squashfs-root -name kubedesk-agent -o \
                -name kubedesk-agent.service -o -name kubedesk-approval)"
            echo "PASS AppImage contains the desktop only"
        ' sh "${launch[@]}"
        docker exec --user smoke "$container" dbus-run-session -- xvfb-run -a \
            -s '-screen 0 1280x850x24' sh /scripts/smoke-window.sh "$id" appimage "$arch" \
            "$appimage" "${launch[@]}" --appimage-extract-and-run
    ) 2>&1 | tee "$dest/smoke.log"
done
