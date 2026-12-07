#!/usr/bin/env bash
# Exercise the quick deployment with local images and isolated client profiles.
set +x
set +a
set -euo pipefail
umask 077

if [[ $# != 1 ]]; then
  echo "Usage: $0 EVIDENCE_DIRECTORY" >&2
  exit 2
fi
mkdir -p "$1"
evidence=$(cd "$1" && pwd)
root=$(cd "$(dirname "$0")/../../.." && pwd)
work=$(mktemp -d)
run="kubedesk-e2e-$(basename "$work" | tr -cd '[:alnum:]' | tr '[:upper:]' '[:lower:]')"
server_image="ghcr.io/suka233/kubedesk-server:$run"
client_image="$run-clients"
pebble_image=ghcr.io/letsencrypt/pebble@sha256:0c81f05db371f436c97fb894bd6d2ab8fc9c8e2ce40f8bef8a8e15941bcd75ef
dns_image=ghcr.io/letsencrypt/pebble-challtestsrv@sha256:0152c8cb506e2ecba2900ed47d23932e27e3e6575a7d2c8ef93c7719ee3dea4c
server_ip=192.0.2.10
admin_email=admin@example.com

unset COMPOSE_FILE COMPOSE_PROJECT_NAME KUBEDESK_VERSION KUBEDESK_PUBLIC_URL \
  KUBEDESK_ADMIN_EMAIL KUBEDESK_TLS_MODE KUBEDESK_ACME_DIRECTORY

cleanup() {
  local status=$? mode
  trap - EXIT
  for mode in self-signed acme; do
    docker rm -f "$run-$mode-host" "$run-$mode-viewer" "$run-$mode-log-check" >/dev/null 2>&1 || true
    if [[ -f "$work/$mode/compose.yaml" ]]; then
      (cd "$work/$mode" && docker compose down --volumes) >> "$evidence/$mode-compose.log" 2>&1 || true
    fi
  done
  if docker container inspect "$run-pebble" >/dev/null 2>&1; then
    docker logs "$run-pebble" > "$evidence/pebble.log" 2>&1 || true
  fi
  docker rm -f "$run-dns" "$run-pebble" >/dev/null 2>&1 || true
  docker network rm "$run" >/dev/null 2>&1 || true
  docker image rm "$server_image" "$client_image" >/dev/null 2>&1 || true
  rm -rf -- "$work"
  exit "$status"
}
trap cleanup EXIT

wait_for_host() {
  local name=$1 log=$2 device
  for ((attempt = 0; attempt < 45; attempt++)); do
    docker logs "$name" > "$log" 2>&1
    device=$(awk '/^Hosting ID=/ {sub(/^ID=/, "", $2); if ($2 != "offline") print $2}' "$log")
    if [[ -n $device ]]; then
      printf '%s\n' "$device"
      return
    fi
    sleep 1
  done
  echo 'Timed out waiting for the synthetic host. See the host log.' >&2
  return 1
}

verify() {
  docker run --rm -i --network "$run" --add-host "example.com:$server_ip" \
    --mount "type=bind,src=$root/deploy/docker/e2e/verify.py,dst=/verify.py,readonly" \
    --mount "type=bind,src=$work,dst=/test,readonly" \
    --entrypoint python3 "$client_image" /verify.py "$@"
}

start_pebble() {
  cat > "$work/pebble.json" <<'JSON'
{
  "pebble": {
    "listenAddress": "0.0.0.0:14000",
    "managementListenAddress": "0.0.0.0:15000",
    "certificate": "/test/certs/localhost/cert.pem",
    "privateKey": "/test/certs/localhost/key.pem",
    "tlsPort": 443
  }
}
JSON
  docker run -d --name "$run-pebble" --network "$run" --network-alias pebble \
    --env PEBBLE_VA_NOSLEEP=1 --env PEBBLE_VA_ALWAYS_VALID=0 --env PEBBLE_WFE_NONCEREJECT=0 \
    --mount "type=bind,src=$work/pebble.json,dst=/test/server.json,readonly" \
    "$pebble_image" -config /test/server.json -dnsserver 127.0.0.1:8053 >/dev/null
  docker run -d --name "$run-dns" --network "container:$run-pebble" \
    "$dns_image" -defaultIPv4 "$server_ip" -defaultIPv6 "" \
    -tlsalpn01 "" -http01 "" -https01 "" -doh "" >/dev/null
  docker cp "$run-pebble:/test/certs/pebble.minica.pem" "$work/pebble.minica.pem"
  chmod a+r "$work/pebble.minica.pem"
  verify root https://pebble:15000 /test/pebble.minica.pem > "$work/acme-root.pem"
  echo 'Pebble directory CA and issued-certificate root loaded.'
}

configure_project() {
  local mode=$1 url=$2
  # Stage the two unpublished quick deployment files from this checkout.
  cp "$root/deploy/docker/compose.yaml" .
  sed -e "s|^KUBEDESK_PUBLIC_URL=.*|KUBEDESK_PUBLIC_URL=$url|" \
    -e "s/^KUBEDESK_ADMIN_EMAIL=.*/KUBEDESK_ADMIN_EMAIL=$admin_email/" \
    -e "s/^KUBEDESK_TLS_MODE=.*/KUBEDESK_TLS_MODE=$mode/" \
    -e "s/^KUBEDESK_VERSION=.*/KUBEDESK_VERSION=$run/" \
    "$root/deploy/docker/.env.example" > .env
  printf 'COMPOSE_PROJECT_NAME=%s-%s\n' "$run" "$mode" >> .env
  # Publish only on loopback. Use a consistent address on the test bridge.
  cat > compose.override.yaml <<YAML
services:
  server:
    ports: !override
      - "127.0.0.1:443:8080/tcp"
      - "127.0.0.1:443:8080/udp"
    networks:
      default:
        ipv4_address: $server_ip
YAML
  if [[ $mode == acme ]]; then
    printf 'KUBEDESK_ACME_DIRECTORY=https://pebble:14000/dir\n' >> .env
    cat >> compose.override.yaml <<YAML
    environment:
      SSL_CERT_FILE: /run/pebble.minica.pem
    volumes:
      - "$work/pebble.minica.pem:/run/pebble.minica.pem:ro"
YAML
  fi
  cat >> compose.override.yaml <<YAML
networks:
  default:
    external: true
    name: $run
YAML
}

check_session() {
  local mode=$1 url=$2 logdir=$3 fingerprint=$4
  local host="$run-$mode-host" viewer="$run-$mode-viewer" device password
  local -a client_options=(--network "$run" --add-host "example.com:$server_ip")
  if [[ $mode == acme ]]; then
    client_options+=(--env SSL_CERT_FILE=/run/pebble-root.pem
      --mount "type=bind,src=$work/acme-root.pem,dst=/run/pebble-root.pem,readonly")
  fi
  password=$(openssl rand -hex 32)
  docker run -d --name "$host" "${client_options[@]}" --entrypoint kubedesk "$client_image" \
    --data-dir /tmp/host serve --server "$url" --pattern --approve auto \
    --permissions view --password "$password" >/dev/null
  device=$(wait_for_host "$host" "$logdir/host.log")
  docker run --rm --name "$viewer" "${client_options[@]}" --entrypoint timeout "$client_image" \
    45 kubedesk --data-dir /tmp/viewer connect "$device" --server "$url" --password "$password" \
    --path relay --view-only --duration 5 --json > "$logdir/viewer.jsonl" 2> "$logdir/viewer.log"
  docker logs "$host" > "$logdir/host.log" 2>&1
  grep -Fq "Server fingerprint: $fingerprint" "$logdir/host.log"
  grep -Fq "Server fingerprint: $fingerprint" "$logdir/viewer.log"
  local notice='The server uses a self-signed TLS certificate backed by its identity fingerprint.'
  if [[ $mode == self-signed ]]; then
    grep -Fq "$notice" "$logdir/host.log"
    grep -Fq "$notice" "$logdir/viewer.log"
    if grep -F 'rustls_platform_verifier::' "$logdir/host.log" "$logdir/viewer.log"; then return 1; fi
    echo 'Both clean clients displayed the self-signed notice and the server fingerprint.'
    docker run --rm --name "$run-$mode-log-check" "${client_options[@]}" \
      --env RUST_LOG=rustls_platform_verifier=error --entrypoint timeout "$client_image" \
      45 kubedesk --data-dir /tmp/viewer connect "$device" --server "$url" --password "$password" \
      --path relay --view-only --duration 2 --json > /dev/null 2> "$logdir/explicit-rust-log.log"
    grep -Fq 'rustls_platform_verifier::' "$logdir/explicit-rust-log.log"
    echo 'Explicit RUST_LOG restored the verifier diagnostic.'
  else
    if grep -F "$notice" "$logdir/host.log" "$logdir/viewer.log"; then return 1; fi
    echo 'Both clean clients verified the Pebble certificate and saw the server fingerprint.'
  fi
  verify frames < "$logdir/viewer.jsonl"
  docker rm -f "$host" >/dev/null
}

run_mode() (
  local mode=$1 host=$2 url="https://$2" logdir="$evidence/$1" credentials server
  mkdir -p "$logdir" "$work/$mode"
  cd "$work/$mode"
  trap 'docker compose logs --no-color > "$logdir/server.log" 2>&1 || true' EXIT
  configure_project "$mode" "$url"
  docker compose config --quiet
  echo "Starting $mode deployment with docker compose up -d."
  docker compose up -d > "$evidence/$mode-compose.log" 2>&1
  credentials=$(docker compose exec -T server sh -ec 'kubedesk-server --data-dir /data --public-url "$KUBEDESK_PUBLIC_URL" admin create --username "$KUBEDESK_ADMIN_EMAIL" --generate-password')
  [[ $(docker compose port server 8080) == 127.0.0.1:443 ]]
  [[ $(docker compose port --protocol udp server 8080) == 127.0.0.1:443 ]]
  # Apply the same port mapping for clients on the bridge within this test namespace.
  server=$(docker compose ps -q server)
  docker run --rm --network "container:$server" --cap-drop ALL --cap-add NET_ADMIN \
    --entrypoint sh "$client_image" -ec '
      iptables -t nat -A PREROUTING -p tcp --dport 443 -j REDIRECT --to-ports 8080
      iptables -t nat -A PREROUTING -p udp --dport 443 -j REDIRECT --to-ports 8080'

  if [[ $mode == self-signed ]]; then
    for ((attempt = 0; attempt < 30; attempt++)); do
      if docker compose exec -T server openssl x509 -in /data/tls-self-signed.pem -outform PEM \
        > "$work/self-signed-root.pem" 2> "$work/certificate-error.log"; then break; fi
      sleep 1
    done
    if [[ ! -s "$work/self-signed-root.pem" ]]; then
      cat "$work/certificate-error.log" >&2
      exit 1
    fi
  fi
  verify ready "$url" "/test/$mode-root.pem" "$mode" | tee "$logdir/https.log"
  local published_health
  published_health=$(curl -fsS --noproxy '*' --connect-timeout 5 --max-time 10 \
    --cacert "$work/$mode-root.pem" --connect-to "$host:443:127.0.0.1:443" "https://$host/healthz")
  [[ $published_health == ok ]]
  echo 'The published TCP 443 answered HTTPS /healthz, and UDP 443 is mapped.'

  printf '%s\n' "$credentials" | verify login "$url" "/test/$mode-root.pem" "$admin_email" | tee "$logdir/admin.log"
  unset credentials
  docker compose exec -T server kubedesk-server --data-dir /data key show > "$logdir/identity.log"
  local fingerprint
  fingerprint=$(sed -n 's/^Fingerprint: //p' "$logdir/identity.log")
  [[ -n $fingerprint ]]
  check_session "$mode" "$url" "$logdir" "$fingerprint" > "$logdir/session.log"
  cat "$logdir/session.log"
  docker compose logs --no-color > "$logdir/server.log"
  trap - EXIT
  docker compose down --volumes >> "$evidence/$mode-compose.log" 2>&1
)

cd "$root"
docker compose version
echo 'Building the server image and Linux client from this checkout.'
export BUILDX_CONFIG="${BUILDX_CONFIG:-$work/buildx}"
docker build --progress plain -f deploy/docker/Dockerfile -t "$server_image" . > "$evidence/server-build.log" 2>&1
docker build --progress plain -f tools/netsim/Dockerfile -t "$client_image" . > "$evidence/client-build.log" 2>&1
docker image inspect --format '{{.Os}}/{{.Architecture}} {{.Id}}' "$server_image" "$client_image"
docker network create --subnet 192.0.2.0/24 --ip-range 192.0.2.128/25 "$run" >/dev/null
run_mode self-signed "$server_ip"
start_pebble
run_mode acme example.com
echo 'Both quick deployment modes passed.'
