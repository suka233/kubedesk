#!/bin/sh
# Detached installer. Arguments are process arguments, never executable code.
set -eu
task_image=$1
task_app=$2
task_pid=$3
task_id=$4
task_version=$5
task_parent=$(dirname "$task_app")
task_work=$(mktemp -d "$task_parent/.app-update.XXXXXXXX")
task_mount="$task_work/mount"
mkdir "$task_mount"
task_mounted=0
task_replaced=0
task_success=0
cleanup() {
  if [ "$task_mounted" = 1 ]; then hdiutil detach "$task_mount" -quiet || true; fi
  if [ "$task_success" = 0 ] && [ -d "$task_work/previous.app" ]; then
    if [ "$task_replaced" = 1 ]; then mv "$task_app" "$task_work/rejected.app"; fi
    mv "$task_work/previous.app" "$task_app"
  fi
  if [ "$task_success" = 0 ] && [ -d "$task_app" ]; then open "$task_app" || true; fi
  # Retain the previous version for manual recovery after a successful launch.
  rm -f "$task_image" "$0"
}
trap cleanup EXIT INT TERM
task_wait=0
while kill -0 "$task_pid" 2>/dev/null; do
  task_wait=$((task_wait + 1))
  [ "$task_wait" -lt 120 ] || { echo 'Application did not exit'; exit 1; }
  sleep 1
done
hdiutil attach "$task_image" -readonly -nobrowse -mountpoint "$task_mount" -quiet
task_mounted=1
set -- "$task_mount"/*.app
[ "$#" -eq 1 ] && [ -d "$1/Contents" ] || { echo 'Expected one app bundle'; exit 1; }
task_source=$1
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$task_source/Contents/Info.plist")" = "$task_id"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$task_source/Contents/Info.plist")" = "$task_version"
codesign --verify --deep --strict "$task_source"
ditto "$task_source" "$task_work/next.app"
codesign --verify --deep --strict "$task_work/next.app"
mv "$task_app" "$task_work/previous.app"
mv "$task_work/next.app" "$task_app"
task_replaced=1
open "$task_app"
task_success=1
