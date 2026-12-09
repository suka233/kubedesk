#!/bin/bash
set -euo pipefail

# The CLI is the bundle's main executable so macOS can evaluate it against
# the installed app's designated requirement. Use that app's brand and
# stable development signing identity to reuse its existing privacy grants.
# This does not grant permissions or reuse grants made to a differently
# signed app or login item. Keep the bundle in a scratch directory and run
# it by path. There is no URL registration and no installer.
tool_dir=$(cd -- "$(dirname -- "$0")" && pwd)
exec python3 "$tool_dir/bundle.py" host "$@"
