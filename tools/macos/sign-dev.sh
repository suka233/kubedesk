#!/bin/sh
# Sign all nested code using the stable development identity.
set -eu
: "${KD_DEVSIGN_CERT:?Set KD_DEVSIGN_CERT to the development certificate PEM}"
: "${KD_DEVSIGN_KEY:?Set KD_DEVSIGN_KEY to the private key PEM}"
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
exec python3 "$task_root/tools/macos/sign-dev.py" "$@"
