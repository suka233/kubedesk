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
# Xcode does not inherit the interactive shell's Cargo path.
PATH="${CARGO_HOME:-$HOME/.cargo}/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
export PATH
export KD_VPX_STATIC=1 KD_DAV1D_STATIC=1
task_codec_env=$(python3 "$task_root/tools/macos/static-codecs.py" --shell)
eval "$task_codec_env"
for task_arch in ${ARCHS:-$(uname -m)}; do
  case "$task_arch" in arm64) task_target=aarch64-apple-darwin;; x86_64) task_target=x86_64-apple-darwin;; *) echo "Unsupported macOS architecture: $task_arch" >&2; exit 1;; esac
  if [ "$task_profile" = release ]; then
    cargo build --locked --manifest-path "$task_root/Cargo.toml" -p kd-flutter -p kd-sdk -p kd-agent -p kd-cli --release --target "$task_target"
  else
    cargo build --locked --manifest-path "$task_root/Cargo.toml" -p kd-flutter -p kd-sdk -p kd-agent -p kd-cli --target "$task_target"
  fi
done
# Input paths are passed as separate quoted arguments by Python, including when
# the checkout path contains spaces.
python3 "$task_root/tools/macos/embed-libraries.py" "$task_root" "$task_target_dir" "$task_profile" "$task_output" ${ARCHS:-$(uname -m)}
