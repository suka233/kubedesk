#!/bin/sh
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../fetch.sh"

arch=$1
version=$2
appdir=$3
notices=$4
output=$5
tool_version=1.9.1
case "$arch" in
    x86_64) tool_sha256=ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0 ;;
    aarch64) tool_sha256=f0837e7448a0c1e4e650a93bb3e85802546e60654ef287576f46c71c126a9158 ;;
    *) echo "Unsupported AppImage architecture: $arch" >&2; exit 1 ;;
esac

temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
trap 'exit 1' HUP INT TERM
cd "$temp"
fetch_verified "https://github.com/AppImage/appimagetool/releases/download/$tool_version/appimagetool-$arch.AppImage" \
    "$temp/appimagetool" "$tool_sha256"
chmod 755 appimagetool
# Extract the verified tool with its ELF program header. Some emulators
# reject the AppImage marker in the ELF identification bytes.
printf '\000\000\000' | dd of=appimagetool bs=1 seek=8 conv=notrunc status=none
./appimagetool --appimage-extract > /dev/null

runtime_version=1.0.0
runtime_sha256=0aaacc8bc8a8a284915652a26e67439cae0c191f835b5a4a77e4c54f697029ff
fetch_verified "https://static.crates.io/crates/appimage-rs/appimage-rs-$runtime_version.crate" \
    "$temp/runtime.crate" "$runtime_sha256"
tar -xzf runtime.crate
cd "appimage-rs-$runtime_version"
# The launcher extracts Zstandard SquashFS. Exclude the optional LZO decoder.
sed -i '/^    "lzo",$/d' Cargo.toml
cp "$here/runtime/Cargo.lock" Cargo.lock
target=$arch-unknown-linux-musl
rustup target add "$target"
RUSTFLAGS="-C linker=rust-lld -C link-self-contained=yes -C target-feature=+crt-static" \
    cargo build --locked --profile runtime --features launcher,zstd --bin appimage-runtime --target "$target"
install -m644 LICENSE "$notices/appimage-runtime.LICENSE"
sed -e '/^.*rust-lzo/d' -e 's/gzip, LZ4, LZO, and/gzip, LZ4, and/' THIRD_PARTY_NOTICES \
    > "$notices/appimage-runtime.NOTICES"

# The type-2 marker and optional digest slot are part of the ELF header.
dd if=/dev/zero of="$temp/digest" bs=16 count=1 status=none
objcopy --add-section ".digest_md5=$temp/digest" \
    "$CARGO_TARGET_DIR/$target/runtime/appimage-runtime" "$temp/runtime"
printf 'AI\002' | dd of="$temp/runtime" bs=1 seek=8 conv=notrunc status=none
readelf -l -d "$temp/runtime" > "$temp/runtime-elf.txt"
cat "$temp/runtime-elf.txt"
if grep -Eq 'INTERP|NEEDED' "$temp/runtime-elf.txt"; then
    echo "AppImage runtime must be linked statically" >&2
    exit 1
fi

ARCH=$arch VERSION=$version "$temp/squashfs-root/AppRun" --no-appstream \
    --comp zstd --runtime-file "$temp/runtime" "$appdir" "$output"
