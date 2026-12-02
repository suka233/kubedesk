#!/bin/sh
# Runs the scripted tab drag scenarios (lib/windowing/e2e_driver.dart) against
# the real macOS application and saves screenshots of every moment the driver
# marks with `E2E HOLD <name>`.
#
# usage: tool/e2e/run_macos_e2e.sh "build/macos/Build/Products/Debug/KubeDesk Dev.app" <output-dir>
#
# Environment: KUBEDESK_E2E=layout only shows tabs and an auxiliary window (for
# screenshots); KUBEDESK_TABBAR=left, KUBEDESK_THEME=dark|light and
# KUBEDESK_LANG=zh|en change the settings for the run.
#
# The app must be a debug build: `tool/dev/with_lock.sh flutter build macos --debug`.
#
# Mouse events: they are posted into the application's own event queue by the
# native window layer (KUBEDESK_E2E=1 enables that hook), so they pass through
# AppKit and the embedder like real ones. The OS-level mouse is not moved.
#
# Manual check with a physical mouse (what this script cannot prove):
#   1. Start the app, open three sessions from the home tab, so there are
#      tabs 2..4.
#   2. Drag tab 3 out of the window and release over empty desktop: a new
#      window appears under the pointer, and a label followed the pointer while
#      it was outside every window.
#   3. Arrange the two windows so they overlap. Drag a tab from one window and
#      hold the pointer over the middle of the other window's page (not its
#      tab strip): that window gets a tinted border and "Move to this window";
#      release: the tab appears there and stays selected.
#   4. Repeat inside the overlap area after clicking one window to raise it:
#      the window in front takes the tab.
#   5. Press Escape during a drag: nothing changes.
set -eu
app="$1"
out="$2"
executable=$(plutil -extract CFBundleExecutable raw -o - "$app/Contents/Info.plist")
here="$(cd "$(dirname "$0")" && pwd)"
dev="$here/../dev"
mkdir -p "$out"
log="$out/e2e.log"
: > "$log"

KUBEDESK_E2E="${KUBEDESK_E2E:-1}" "$app/Contents/MacOS/$executable" > "$log" 2>&1 &
pid=$!
trap 'kill $pid 2>/dev/null || true' EXIT INT TERM

seen=0
while kill -0 "$pid" 2>/dev/null; do
  # Screenshot at every HOLD marker not handled yet.
  holds=$(grep -c "^flutter: E2E HOLD" "$log" || true)
  while [ "$seen" -lt "$holds" ]; do
    seen=$((seen + 1))
    name=$(grep "^flutter: E2E HOLD" "$log" | sed -n "${seen}p" | sed 's/.*HOLD //')
    sleep 1
    mkdir -p "$out/$name"
    KD_PID=$pid "$dev/shot.sh" "$executable" "$out/$name" >> "$out/shots.log" 2>&1 || true
  done
  if grep -q "^flutter: E2E DONE" "$log"; then break; fi
  sleep 1
done
grep "E2E" "$log" || true
