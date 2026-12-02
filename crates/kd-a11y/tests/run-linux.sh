#!/bin/sh
set -eu

cd "$(dirname -- "$0")/../../.."
if [ "${KD_A11Y_TEST_SESSION:-}" != 1 ]; then
    export KD_A11Y_TEST_SESSION=1
    exec dbus-run-session -- sh crates/kd-a11y/tests/run-linux.sh
fi

export DISPLAY=:99
Xvfb "$DISPLAY" -screen 0 1280x800x24 -nolisten tcp > /tmp/a11y-xvfb.log 2>&1 &
xvfb_pid=$!
manager_pid=
trap 'kill ${manager_pid:-} "$xvfb_pid" 2>/dev/null || true' EXIT INT TERM
ready=0
for attempt in $(seq 1 100); do
    if xdpyinfo >/dev/null 2>&1; then ready=1; break; fi
    sleep 0.1
done
if [ "$ready" != 1 ]; then cat /tmp/a11y-xvfb.log; exit 1; fi

openbox --sm-disable > /tmp/a11y-window-manager.log 2>&1 &
manager_pid=$!
ready=0
for attempt in $(seq 1 100); do
    if xprop -root _NET_SUPPORTING_WM_CHECK | grep -q 'window id'; then ready=1; break; fi
    sleep 0.1
done
if [ "$ready" != 1 ]; then cat /tmp/a11y-window-manager.log; exit 1; fi

cargo fmt --all -- --check
cargo clippy --locked -p kd-a11y --all-targets -- -D warnings
cargo test --locked -p kd-a11y
timeout 120s cargo test --locked -p kd-a11y --test linux -- \
    --ignored --skip missing_atspi_bus_is_unavailable --test-threads=1 --nocapture
DBUS_SESSION_BUS_ADDRESS=unix:path=/tmp/a11y-nonexistent-bus \
    timeout 45s cargo test --locked -p kd-a11y --test linux \
    missing_atspi_bus_is_unavailable -- --ignored --exact --nocapture
