#!/bin/sh
set -eu

task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$task_root"
task_port=${KD_PORT:-8080}
case "$task_port" in ''|*[!0-9]*) echo 'KD_PORT must be a TCP/UDP port' >&2; exit 1;; esac
if [ "$task_port" -lt 1 ] || [ "$task_port" -gt 65535 ]; then
    echo 'KD_PORT must be between 1 and 65535' >&2
    exit 1
fi

pnpm install --frozen-lockfile
pnpm --filter @kubedesk/web-admin build
cargo build --locked -p kd-server
task_data=$(mktemp -d "${TMPDIR:-/tmp}/kubedesk-dev.XXXXXXXX")
task_pid=
cleanup() {
    if [ -n "$task_pid" ]; then
        kill -TERM "$task_pid" 2>/dev/null || true
        wait "$task_pid" 2>/dev/null || true
    fi
    rm -rf -- "$task_data"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -p "$task_data/web"
ln -s "$task_root/apps/web-admin/dist" "$task_data/web/admin"
if [ -z "${KD_BOOTSTRAP_ADMIN:-}" ]; then
    task_password=$(python3 -c 'import secrets; print(secrets.token_urlsafe(18))')
    KD_BOOTSTRAP_ADMIN="admin:$task_password"
    export KD_BOOTSTRAP_ADMIN
fi
printf 'Console: http://127.0.0.1:%s/admin/\nTemporary administrator: %s\n' "$task_port" "$KD_BOOTSTRAP_ADMIN"
"${CARGO_TARGET_DIR:-target}/debug/kubedesk-server" \
    --data-dir "$task_data/data" \
    --http-listen "127.0.0.1:$task_port" \
    --quic-listen "127.0.0.1:$task_port" \
    --public-url "http://127.0.0.1:$task_port" \
    --web-root "$task_data/web" &
task_pid=$!
wait "$task_pid"
