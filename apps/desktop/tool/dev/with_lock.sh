#!/bin/sh
# Runs a command while holding an exclusive lock, so that parallel shells do not
# build the same Flutter project at the same time.
# usage: tool/dev/with_lock.sh <command> [args...]
lock="${TMPDIR:-/tmp}/kubedesk-desktop-build.lock"
while ! mkdir "$lock" 2>/dev/null; do
  # Drop stale locks left by a process that no longer exists.
  pid=$(cat "$lock/pid" 2>/dev/null || true)
  if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then rm -rf "$lock"; continue; fi
  sleep 2
done
echo $$ > "$lock/pid"
trap 'rm -rf "$lock"' EXIT INT TERM
"$@"
