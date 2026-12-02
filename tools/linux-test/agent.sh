#!/bin/sh
set -eu
if [ "${KD_AGENT_TEST_BUS:-}" != 1 ]; then
    export KD_AGENT_TEST_BUS=1
    exec dbus-run-session -- sh tools/linux-test/agent.sh
fi

cargo test --locked -p kd-cli --test agent --no-run

openbox --sm-disable > /tmp/agent-window-manager.log 2>&1 &
manager_pid=$!
fixture_pid=
trap 'kill ${fixture_pid:-} "$manager_pid" 2>/dev/null || true' EXIT INT TERM
ready=0
for attempt in $(seq 1 600); do
    if xprop -root _NET_CLIENT_LIST | grep -q 'window id'; then ready=1; break; fi
    sleep 0.1
done
if [ "$ready" != 1 ]; then cat /tmp/agent-window-manager.log; exit 1; fi
NO_AT_BRIDGE=0 python3 crates/kd-a11y/tests/fixtures/gtk_app.py > /tmp/agent-gtk.log 2>&1 &
fixture_pid=$!
ready=0
for attempt in $(seq 1 600); do
    fixture_window=$(xdotool search --onlyvisible --name '^Accessibility Fixture$' 2>/dev/null | head -n 1 || true)
    if [ -n "$fixture_window" ]; then
        fixture_hex=$(printf '0x%x' "$fixture_window")
        if xprop -root _NET_CLIENT_LIST | grep -Eq "[ ,]${fixture_hex}([ ,]|$)"; then ready=1; break; fi
    fi
    sleep 0.1
done
if [ "$ready" != 1 ]; then cat /tmp/agent-gtk.log; exit 1; fi
export KD_MCP_TRANSCRIPT=/target/agent-mcp-transcript.jsonl
rm -f "$KD_MCP_TRANSCRIPT"
if ! timeout 300s cargo test --locked -p kd-cli --test agent mcp_x11_desktop_and_human_handoff -- \
    --ignored --exact --test-threads=1 --nocapture; then
    xprop -root _NET_CLIENT_LIST _NET_CLIENT_LIST_STACKING || true
    xwininfo -root -tree || true
    ps -o pid,ppid,pgid,stat,comm -p "$fixture_pid","$manager_pid" || true
    cat /tmp/agent-gtk.log /tmp/agent-window-manager.log
    exit 1
fi

# The supervisor owns a distinct display and tears it down on local interruption.
isolated_data=$(mktemp -d /tmp/agent-isolated.XXXXXXXX)
/target/debug/kubedesk --data-dir "$isolated_data" serve --isolated --allow-agent --approve auto \
    > /tmp/agent-isolated.log 2>&1 &
isolated_pid=$!
trap 'kill -INT "$isolated_pid" 2>/dev/null || true; kill ${fixture_pid:-} "$manager_pid" 2>/dev/null || true; rm -rf "$isolated_data"' EXIT INT TERM
ready=0
for attempt in $(seq 1 100); do
    if grep -q 'Hosting ID=offline' /tmp/agent-isolated.log; then ready=1; break; fi
    if ! kill -0 "$isolated_pid" 2>/dev/null; then break; fi
    sleep 0.1
done
if [ "$ready" != 1 ]; then cat /tmp/agent-isolated.log; exit 1; fi
isolated_display=$(awk '/^Isolated agent display / {print $4}' /tmp/agent-isolated.log)
isolated_group=$(awk '/^Isolated agent process group / {print $5}' /tmp/agent-isolated.log)
test -n "$isolated_display"
test -n "$isolated_group"
test "$isolated_display" != "$DISPLAY"
xdpyinfo -display "$isolated_display" >/dev/null
kill -INT "$isolated_pid"
wait "$isolated_pid"
if xdpyinfo -display "$isolated_display" >/dev/null 2>&1; then exit 1; fi
ready=0
for attempt in $(seq 1 50); do
    if ! ps -eo pgid=,stat= | awk -v group="$isolated_group" '$1 == group && $2 !~ /^Z/ { alive=1 } END { exit !alive }'; then ready=1; break; fi
    sleep 0.1
done
if [ "$ready" != 1 ]; then cat /tmp/agent-isolated.log; exit 1; fi
printf 'Isolated display startup and cleanup verified: %s\n' "$isolated_display"
