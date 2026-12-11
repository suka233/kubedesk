#!/bin/sh
# Xcode build phase: build Rust for the requested architectures and embed it.
set -eu
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
: "${TARGET_BUILD_DIR:?Run from an Xcode application build}"
: "${FRAMEWORKS_FOLDER_PATH:?Missing app framework destination}"
task_output="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
mkdir -p "$task_output"
task_profile=release
case "${CONFIGURATION:-Release}" in Debug) task_profile=debug;; esac
task_target_dir=${CARGO_TARGET_DIR:-"$task_root/target"}
case "$task_target_dir" in /*) ;; *) task_target_dir="$task_root/$task_target_dir";; esac
export CARGO_TARGET_DIR="$task_target_dir"
# Xcode does not inherit the interactive shell's Cargo path.
PATH="${CARGO_HOME:-$HOME/.cargo}/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
export PATH
task_archs=${ARCHS:-$(uname -m)}
for task_arch in $task_archs; do
  case "$task_arch" in arm64) task_target=aarch64-apple-darwin;; x86_64) task_target=x86_64-apple-darwin;; *) echo "Unsupported macOS architecture: $task_arch" >&2; exit 1;; esac
  task_codec_env=$(python3 "$task_root/tools/macos/static-codecs.py" --arch "$task_arch" --shell)
  (
    eval "$task_codec_env"
    if [ "$task_profile" = release ]; then
      cargo build --locked --manifest-path "$task_root/Cargo.toml" -p kd-flutter -p kd-sdk -p kd-agent -p kd-cli --release --target "$task_target"
    else
      cargo build --locked --manifest-path "$task_root/Cargo.toml" -p kd-flutter -p kd-sdk -p kd-agent -p kd-cli --target "$task_target"
    fi
  )
done
eval "$task_codec_env"
# Input paths are passed as separate quoted arguments by Python, including when
# the checkout path contains spaces.
python3 "$task_root/tools/macos/embed-libraries.py" "$task_root" "$task_target_dir" "$task_profile" "$task_output" $task_archs

task_helpers="$TARGET_BUILD_DIR/${CONTENTS_FOLDER_PATH:?Missing app contents destination}/Helpers"
mkdir -p "$task_helpers"
set --
for task_arch in $task_archs; do set -- "$@" -arch "$task_arch"; done
xcrun --sdk macosx clang "$@" -mmacosx-version-min="${MACOSX_DEPLOYMENT_TARGET:-13.0}" \
  -Wall -Wextra -Werror -framework CoreFoundation -framework Security \
  "$task_root/tools/macos/update-bundle.c" -o "$task_helpers/update-bundle"
# The linker signs arm64 output only; Xcode refuses to sign an app around unsigned code.
codesign --force --sign - "$task_helpers/update-bundle"
