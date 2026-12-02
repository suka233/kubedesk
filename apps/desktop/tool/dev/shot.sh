#!/bin/sh
# Saves a PNG of every on-screen window of the app whose process name contains
# $1 into directory $2 (files win-<number>.png).
# Set KD_PID to limit it to one process.
# usage: tool/dev/shot.sh "KubeDesk Dev" /path/to/out-dir
set -eu
dir="$(dirname "$0")"
mkdir -p "$2"
swift "$dir/windows.swift" "$1" ${KD_PID:-} | while read -r num x y w h _title; do
  screencapture -x -o -l "$num" "$2/win-$num.png"
  echo "$2/win-$num.png ($w x $h at $x,$y)"
done
