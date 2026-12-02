#!/bin/sh
set -eu
cd "$(dirname -- "$0")/../.."
exec node examples/web-viewer/e2e.mjs
