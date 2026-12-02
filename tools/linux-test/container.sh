#!/bin/sh
set -eu

Xvfb :99 -screen 0 1280x800x24 -nolisten tcp > /tmp/xvfb.log 2>&1 &
xvfb_pid=$!
trap 'kill "$xvfb_pid" 2>/dev/null || true' EXIT INT TERM
ready=0
for attempt in $(seq 1 100); do
    if xdpyinfo >/dev/null 2>&1; then ready=1; break; fi
    sleep 0.1
done
if [ "$ready" != 1 ]; then cat /tmp/xvfb.log; exit 1; fi
rustc --version
uname -m
cargo fmt --all -- --check
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --locked -p kd-capture -p kd-input -p kd-clipboard
sh tools/linux-test/agent.sh
timeout 300s cargo test --locked -p kd-capture -p kd-input -p kd-clipboard --lib linux:: -- \
    --ignored --test-threads=1 --nocapture

# Exercise the wire fallback against a server that does not advertise SHM or Damage.
kill "$xvfb_pid"
wait "$xvfb_pid" 2>/dev/null || true
Xvfb :99 -screen 0 1280x800x24 -nolisten tcp -extension MIT-SHM -extension DAMAGE \
    > /tmp/xvfb.log 2>&1 &
xvfb_pid=$!
ready=0
for attempt in $(seq 1 100); do
    if xdpyinfo >/dev/null 2>&1; then ready=1; break; fi
    sleep 0.1
done
if [ "$ready" != 1 ]; then cat /tmp/xvfb.log; exit 1; fi
timeout 120s cargo test --locked -p kd-capture --lib linux::tests::x11_capture -- \
    --ignored --test-threads=1 --nocapture
