#!/usr/bin/env bash
# Exercises TLS-ALPN-01 locally with a real Pebble validation request.
set -euo pipefail

cd "$(dirname "$0")/../.."
work=$(mktemp -d)
name="kubedesk-acme-$(basename "$work" | tr '[:upper:]' '[:lower:]')"
pebble="$name-pebble"
dns="$name-dns"
server="$name-server"
network="$name"
volume="$name"
image=${SERVER_IMAGE:-$name}
pebble_image=ghcr.io/letsencrypt/pebble@sha256:0c81f05db371f436c97fb894bd6d2ab8fc9c8e2ce40f8bef8a8e15941bcd75ef
dns_image=ghcr.io/letsencrypt/pebble-challtestsrv@sha256:0152c8cb506e2ecba2900ed47d23932e27e3e6575a7d2c8ef93c7719ee3dea4c

cleanup() {
  local status=$?
  if (( status != 0 )); then
    docker logs "$server" >&2 || true
    docker logs "$pebble" >&2 || true
    docker logs "$dns" >&2 || true
  fi
  docker unpause "$pebble" >/dev/null 2>&1 || true
  docker rm -f "$server" "$dns" "$pebble" >/dev/null 2>&1 || true
  docker volume rm "$volume" >/dev/null 2>&1 || true
  docker network rm "$network" >/dev/null 2>&1 || true
  if [[ -z ${SERVER_IMAGE:-} ]]; then
    docker image rm "$image" >/dev/null 2>&1 || true
  fi
  rm -rf -- "$work"
  return "$status"
}
trap cleanup EXIT

wait_for() {
  local description=$1
  shift
  for (( attempt=0; attempt<60; attempt++ )); do
    if "$@"; then return 0; fi
    sleep 1
  done
  printf 'Timed out waiting for %s\n' "$description" >&2
  return 1
}

# Only the server binary is needed for this test.
if [[ -z ${SERVER_IMAGE:-} ]]; then
  BUILDX_CONFIG="${BUILDX_CONFIG:-$work/buildx}" docker build \
    --target builder --tag "$image" --file deploy/docker/Dockerfile .
fi
docker network create "$network" >/dev/null
docker volume create "$volume" >/dev/null
# Short-lived leaves make renewal observable during the test.
cat > "$work/pebble.json" <<'JSON'
{
  "pebble": {
    "listenAddress": "0.0.0.0:14000",
    "managementListenAddress": "0.0.0.0:15000",
    "certificate": "/test/certs/localhost/cert.pem",
    "privateKey": "/test/certs/localhost/key.pem",
    "httpPort": 5002,
    "tlsPort": 5001,
    "keyAlgorithm": "ecdsa",
    "profiles": {
      "default": { "description": "Short-lived test certificate", "validityPeriod": 60 }
    }
  }
}
JSON
docker run -d --name "$pebble" --network "$network" \
  --publish 127.0.0.1::15000 --publish 127.0.0.1::5001 \
  --env PEBBLE_VA_NOSLEEP=1 --env PEBBLE_VA_ALWAYS_VALID=0 --env PEBBLE_WFE_NONCEREJECT=0 \
  --env PEBBLE_AUTHZREUSE=0 \
  --mount "type=bind,src=$work/pebble.json,dst=/test/short-lived.json,readonly" \
  "$pebble_image" -config /test/short-lived.json -dnsserver 127.0.0.1:8053 >/dev/null
# Use the same network namespace so validation DNS, ACME, and the challenge stay local.
docker run -d --name "$dns" --network "container:$pebble" \
  "$dns_image" -defaultIPv4 127.0.0.1 -defaultIPv6 "" \
  -tlsalpn01 "" -http01 "" -https01 "" -doh "" >/dev/null

docker cp "$pebble:/test/certs/pebble.minica.pem" "$work/pebble.minica.pem"
management=$(docker port "$pebble" 15000/tcp)
https=$(docker port "$pebble" 5001/tcp)
ca_port=${management##*:}
https_port=${https##*:}

fetch_root() {
  curl --fail --silent --show-error --noproxy '*' --max-time 2 \
    --cacert "$work/pebble.minica.pem" --resolve "localhost:$ca_port:127.0.0.1" \
    "https://localhost:$ca_port/roots/0" -o "$work/issued-root.pem"
}
wait_for 'Pebble CA' fetch_root
docker run -d --name "$server" --network "container:$pebble" \
  --mount "type=volume,src=$volume,dst=/data" \
  --mount "type=bind,src=$work/pebble.minica.pem,dst=/run/pebble.minica.pem,readonly" \
  --env SSL_CERT_FILE=/run/pebble.minica.pem --entrypoint /build/kubedesk-server "$image" \
  --data-dir /data --http-listen 0.0.0.0:5001 --public-url "https://example.com:$https_port" \
  --acme-domain example.com --acme-email admin@example.com \
  --acme-directory https://localhost:14000/dir >/dev/null

https_get() {
  curl --fail --silent --show-error --noproxy '*' --max-time 2 \
    --cacert "$work/issued-root.pem" --resolve "example.com:$https_port:127.0.0.1" \
    "https://example.com:$https_port$1"
}
healthy() {
  [[ $(https_get /healthz 2>/dev/null) == ok ]]
}
cache_ready() {
  docker exec "$server" sh -ec 'test -s /data/acme/account-* && test -s /data/acme/cert-*'
}
account_checksum() {
  docker exec "$server" sh -ec 'sha256sum /data/acme/account-*'
}
fetch_leaf() {
  openssl s_client -connect "127.0.0.1:$https_port" -servername example.com \
    -CAfile "$work/issued-root.pem" -verify_hostname example.com -verify_return_error \
    </dev/null 2>/dev/null | openssl x509 -outform PEM
}
renewed() {
  fetch_leaf > "$work/current-leaf.pem" 2>/dev/null && ! cmp -s "$work/issued-leaf.pem" "$work/current-leaf.pem"
}

wait_for 'HTTPS /healthz with a Pebble-issued certificate' healthy
wait_for 'cached ACME account and certificate' cache_ready
account=$(account_checksum)
fetch_leaf > "$work/issued-leaf.pem"
document=$(https_get /.well-known/kubedesk)
[[ $document != *'"tls_binding"'* ]]
printf 'Pebble issued a TLS-ALPN-01 certificate and HTTPS /healthz returned ok.\n'

docker pause "$pebble" >/dev/null
docker restart "$server" >/dev/null
wait_for 'HTTPS /healthz using the cached certificate' healthy
fetch_leaf > "$work/current-leaf.pem"
cmp "$work/issued-leaf.pem" "$work/current-leaf.pem"
printf 'Restart with Pebble paused served the same verified leaf certificate.\n'

docker unpause "$pebble" >/dev/null
wait_for 'certificate renewal' renewed
openssl x509 -in "$work/issued-leaf.pem" -checkend 0 -noout >/dev/null
[[ $(account_checksum) == "$account" ]]
healthy
printf 'HTTPS served a renewed certificate before the first certificate expired.\n'
