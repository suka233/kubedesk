#!/bin/sh
# Merges lib/l10n/src/*.json into the ARB files and regenerates the Dart
# localisation code. Runs are serialised so that parallel shells cannot clash.
set -eu
cd "$(dirname "$0")/.."
lock=".dart_tool/l10n.lock"
mkdir -p .dart_tool
waited=0
until mkdir "$lock" 2>/dev/null; do
  waited=$((waited + 1))
  if [ "$waited" -gt 900 ]; then
    echo "l10n.sh: lock $lock is held for too long" >&2
    exit 1
  fi
  sleep 0.2
done
trap 'rmdir "$lock"' EXIT
dart run tool/merge_l10n.dart
flutter gen-l10n
