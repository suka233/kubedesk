#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
snapshot=$(mktemp -d "${TMPDIR:-/tmp}/kd-linux-source.XXXXXXXX")
trap 'rm -rf "$snapshot"' EXIT INT TERM
# Freeze tracked and unignored source so concurrent formatter/build activity
# cannot expose a partly rewritten file through the Docker bind mount.
python3 - "$root" "$snapshot" <<'PY'
import os
import pathlib
import shutil
import subprocess
import sys

root, destination = map(pathlib.Path, sys.argv[1:])
paths = subprocess.check_output(
    ["git", "-C", str(root), "ls-files", "-z", "--cached", "--others", "--exclude-standard"]
)
for name in set(paths.split(b"\0")) - {b""}:
    relative = pathlib.Path(os.fsdecode(name))
    source, target = root / relative, destination / relative
    if not source.exists() and not source.is_symlink():
        continue
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, target, follow_symlinks=False)
PY
BUILDX_CONFIG="${TMPDIR:-/tmp}/kd-linux-buildx" docker build -t kd-linux-test "$root/tools/linux-test"
docker run --rm --init --network bridge \
    --mount "type=bind,src=$snapshot,dst=/workspace,readonly" \
    --mount type=volume,src=kd-linux-test-target,dst=/target \
    --mount type=volume,src=kd-linux-test-registry,dst=/usr/local/cargo/registry \
    kd-linux-test
