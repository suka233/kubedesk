#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
target_dir=${CARGO_TARGET_DIR:-target}
binary=kubedesk-sidecar
if [ "$(uname -s)" = MINGW64_NT ] || [ "${OS:-}" = Windows_NT ]; then
    binary=kubedesk-sidecar.exe
fi
size_dir="$target_dir/sidecar-size"
mkdir -p "$size_dir"
cargo build -p kd-sidecar --profile release-small --no-default-features --features screen,input,clipboard
cp "$target_dir/release-small/$binary" "$size_dir/light-$binary"
cargo build -p kd-sidecar --profile release-small --all-features
cp "$target_dir/release-small/$binary" "$size_dir/full-$binary"
for variant in light full; do
    program="$size_dir/$variant-$binary"
    bytes=$(wc -c < "$program" | tr -d ' ')
    libraries="$size_dir/$variant-codec-libraries.txt"
    : > "$libraries"
    case "$(uname -s)" in
        Darwin)
            otool -L "$program" | awk '$1 ~ /\/lib(vpx|dav1d)[^\/]*\.dylib$/ { print $1 }' > "$libraries"
            ;;
        Linux)
            ldd "$program" | awk '$1 ~ /^lib(vpx|dav1d)/ && $2 == "=>" { print $3 }' > "$libraries"
            ;;
    esac
    native_bytes=0
    while IFS= read -r library; do
        library_bytes=$(wc -c < "$library" | tr -d ' ')
        native_bytes=$((native_bytes + library_bytes))
    done < "$libraries"
    total=$((bytes + native_bytes))
    printf '%s: %s bytes total (executable %s, native codecs %s)\n' "$variant" "$total" "$bytes" "$native_bytes"
    case "$variant" in
        light) light=$bytes; light_total=$total ;;
        full) full=$bytes; full_total=$total ;;
    esac
done
if [ "$light" -ge "$full" ] || [ "$light_total" -ge "$full_total" ]; then
    echo "Expected the screen/input/clipboard build to be smaller than the full build." >&2
    exit 1
fi
