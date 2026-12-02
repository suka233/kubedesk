#!/bin/sh
set -eu

cd "$(dirname "$0")/../../.."
iteration=1
while [ "$iteration" -le 50 ]; do
    cargo test -p kd-session --test features clipboard_formats
    printf 'clipboard_formats %02d/50 passed\n' "$iteration"
    iteration=$((iteration + 1))
done
printf 'clipboard_formats: 50/50 passed\n'
