#!/bin/bash
set -euo pipefail

tool_dir=$(cd -- "$(dirname -- "$0")" && pwd)
exec python3 "$tool_dir/bundle.py" windows "$@"
