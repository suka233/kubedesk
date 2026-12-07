#!/bin/sh
# Use native MSVC on Windows and cargo-xwin with llvm-lib on other hosts.
# Usage: scripts/xwin.sh build -p kd-cli --release
# Native libraries for Windows (libvpx) are located through KD_VPX_LIB_DIR / KD_VPX_INCLUDE_DIR.
set -eu
sub=$1
shift
if [ "${OS:-}" = Windows_NT ]; then
  exec cargo "$sub" --locked --target x86_64-pc-windows-msvc "$@"
fi
if ! command -v cargo-xwin >/dev/null 2>&1; then
  echo "cargo-xwin is required. Install it with: cargo install cargo-xwin --locked" >&2
  exit 1
fi
if ! command -v llvm-lib >/dev/null 2>&1 && command -v brew >/dev/null 2>&1; then
  for formula in llvm $(brew list --formula 2>/dev/null | grep '^llvm@' | sort -t@ -k2 -nr); do
    prefix=$(brew --prefix "$formula" 2>/dev/null || true)
    if [ -n "$prefix" ] && [ -x "$prefix/bin/llvm-lib" ]; then
      PATH="$prefix/bin:$PATH"
      export PATH
      break
    fi
  done
fi
exec cargo xwin "$sub" --target x86_64-pc-windows-msvc "$@"
