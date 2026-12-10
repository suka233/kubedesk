#!/bin/sh
set -eu

. "$(dirname "$0")/fetch.sh"

prefix=$1
mkdir -p "$(dirname "$prefix")"
exec 9>"$prefix.lock"
flock 9
if [ -d "$prefix" ]; then
  exit 0
fi

vpx_version=1.15.2
vpx_sha256=79c99e7038c281e63f4540c51c264efd6ab1a8a005a9221d6e1f77109e6f57b5
dav1d_version=1.5.1
dav1d_sha256=fa635e2bdb25147b1384007c83e15de44c589582bb3b9a53fc1579cb9d74b695
scratch=$(mktemp -d "$prefix.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$scratch/vpx" "$scratch/dav1d" "$scratch/install"
jobs=${CARGO_BUILD_JOBS:-3}

fetch_verified "https://storage.googleapis.com/downloads.webmproject.org/releases/webm/libvpx-$vpx_version.tar.gz" \
  "$scratch/vpx.tar.gz" "$vpx_sha256"
tar -xzf "$scratch/vpx.tar.gz" --strip-components=1 -C "$scratch/vpx"
(
  cd "$scratch/vpx"
  ./configure --prefix="$prefix" --enable-pic --enable-static --disable-shared \
    --disable-examples --disable-tools --disable-docs --disable-unit-tests
  make -j"$jobs"
  make install DIST_DIR="$scratch/install$prefix"
)

fetch_verified "https://github.com/videolan/dav1d/archive/refs/tags/$dav1d_version.tar.gz" \
  "$scratch/dav1d.tar.gz" "$dav1d_sha256"
tar -xzf "$scratch/dav1d.tar.gz" --strip-components=1 -C "$scratch/dav1d"
meson setup "$scratch/dav1d-build" "$scratch/dav1d" --prefix="$prefix" --libdir=lib \
  --buildtype=release --default-library=static -Db_staticpic=true \
  -Denable_tests=false -Denable_tools=false
DESTDIR="$scratch/install" ninja -C "$scratch/dav1d-build" -j"$jobs" install

staged="$scratch/install$prefix"
install -Dm644 "$scratch/vpx/LICENSE" "$staged/licenses/libvpx.LICENSE"
install -Dm644 "$scratch/vpx/PATENTS" "$staged/licenses/libvpx.PATENTS"
install -Dm644 "$scratch/dav1d/COPYING" "$staged/licenses/dav1d.LICENSE"
test -s "$staged/lib/libvpx.a"
test -s "$staged/lib/libdav1d.a"
mv "$staged" "$prefix"
