# Deploy KubeDesk with an agent

Use this runbook on the operator's Linux server. Pull the server image and verify the deployment from a separate client. Run the blocks in Bash. Use `set -e -o pipefail` for noninteractive blocks and stop on unexpected results. Keep the deployment variables in the same shell or set them again when starting a new shell.

## 1. Inspect the target

```bash
uname -srm
docker context show
docker version
docker info --format '{{.OSType}}/{{.Architecture}}'
df -h .
command -v openssl curl jq ss
ss -H -ltn 'sport = :443 or sport = :18080'
ss -H -lun 'sport = :443'
docker ps -a --format '{{.Names}}  {{.Image}}  {{.Ports}}  {{.Label "com.docker.compose.project"}}'
docker volume ls --format '{{.Name}}'
```

Expect Linux, a working Docker engine and enough disk space for the image and data. The published image supports AMD64 and ARM64. Confirm the Docker context targets the intended server. Check both `ss` and Docker's port mappings for the approved ports once you know them. An existing HTTPS proxy is expected to own the public TCP port in the proxy setup.

Identify any existing KubeDesk container, including one that is stopped, and any previous `/data` volume or bind mount. If a container or data directory might belong to an existing deployment, use [step 7](#7-work-on-an-existing-installation). Check the full container and volume names before creating anything.

## 2. Get the operator's decisions

Wait for the operator's answers before changing the server, DNS, firewall or proxy.

- **Address.** Will clients use a domain or an IP address? Get the exact name or IP and the networks that should be able to reach it. Verify the domain resolves to the intended endpoint from a client network.
- **TLS.** Will KubeDesk terminate HTTPS with a certificate, or will the existing reverse proxy terminate it? Get the certificate and key paths for the chosen endpoint, and the public CA or certificate file clients should trust if needed. Ask before issuing a self-signed certificate. Its subject alternative name must match the domain or IP that clients enter. For an existing proxy, identify the process or container that will forward traffic.
- **Administrator.** Get the administrator's email for a fresh deployment. KubeDesk uses it as the login username, which has a 64-byte limit. Agree on a private way to deliver the password and the first sign-in link. Get the approved networks for regular password sign-in. For an existing deployment, confirm the account to use for verification.
- **TCP.** Confirm the public interface, port and allowed client networks for HTTPS, the API and WebSocket. The usual port is `443/tcp`. With a host proxy, also confirm the loopback backend port, usually `18080/tcp`.
- **UDP.** Confirm separately whether to expose QUIC and on which interface, port and networks. The usual port is `443/udp`. QUIC reaches KubeDesk directly in both layouts. Ask the operator to approve any host or upstream firewall changes before making them.
- **Existing deployment.** Confirm whether the operator wants an upgrade, configuration changes, or verification only. Agree on the target release or source revision, a private backup location and a maintenance window before a change. If the service is stopped, confirm when it may be started for validation.

Use Docker's published addresses and the firewall or upstream rules for the approved scope. The following are example values. Set `PUBLISH_IP` to an approved IPv4 interface, or leave it empty if all interfaces are approved. Leave `UDP_PORT` empty if the operator approves TCP only. KubeDesk still advertises a QUIC address in discovery in that layout, and clients fall back to WebSocket.

Set `ADMIN_CIDRS` to the approved comma-separated password sign-in networks if the operator wants to replace the defaults. The built-in list includes loopback and common private networks. For example, `127.0.0.0/8,::1/128,192.0.2.10/32` permits loopback and one IPv4 workstation.

```bash
SERVER_HOST=example.com
TCP_PORT=443
UDP_PORT=443
PUBLISH_IP=
ADMIN_EMAIL=admin@example.com
ADMIN_CIDRS=
CONTAINER=kubedesk-server
DATA_VOLUME=kubedesk-data
DATA_MOUNT="type=volume,source=$DATA_VOLUME,target=/data"

BIND_PREFIX=${PUBLISH_IP:+$PUBLISH_IP:}
PUBLIC_URL="https://$SERVER_HOST"
if [ "$TCP_PORT" != 443 ]; then PUBLIC_URL="$PUBLIC_URL:$TCP_PORT"; fi
PUBLIC_QUIC="$SERVER_HOST:${UDP_PORT:-$TCP_PORT}"
QUIC_PUBLISH=()
if [ -n "$UDP_PORT" ]; then QUIC_PUBLISH=(--publish "${BIND_PREFIX}${UDP_PORT}:8080/udp"); fi
ADMIN_ALLOWLIST=()
if [ -n "$ADMIN_CIDRS" ]; then ADMIN_ALLOWLIST=(--admin-allowlist "$ADMIN_CIDRS"); fi
```

On a client network, `getent ahosts "$SERVER_HOST"` should list the intended address. For direct HTTPS, locate the certificate and key and inspect the certificate with `openssl x509 -in "$CERT_DIR/fullchain.pem" -noout -dates -ext subjectAltName`, after setting `CERT_DIR` to its absolute directory. Check the validity dates and the `DNS` or `IP Address` entry against the approved address. Repeat for the certificate used by the proxy if it terminates TLS.

If the operator requests a self-signed certificate, set `CERT_DIR` to a new, private directory and set `TLS_SAN` according to the approved address. Use `DNS:example.com` for a domain or `IP:192.0.2.10` for an IPv4 address.

```bash
TLS_SAN="DNS:$SERVER_HOST"  # Use IP:192.0.2.10 for an approved IPv4 address.
mkdir -m 0700 "$CERT_DIR"
(
  umask 077
  openssl req -x509 -newkey rsa:2048 -sha256 -days 30 -nodes \
    -subj "/CN=$SERVER_HOST" -addext "subjectAltName=$TLS_SAN" \
    -addext 'basicConstraints=critical,CA:FALSE' \
    -addext 'extendedKeyUsage=serverAuth' \
    -keyout "$CERT_DIR/private-key.pem" -out "$CERT_DIR/fullchain.pem"
)
openssl x509 -in "$CERT_DIR/fullchain.pem" -noout -dates -ext subjectAltName
```

## 3. Pull the image or build from source

Pull the approved release from GHCR. Replace `latest` with an exact version when the operator specifies one. Record the image ID and source revision.

```bash
IMAGE=ghcr.io/suka233/kubedesk-server:latest
docker pull "$IMAGE"
docker image inspect --format '{{.Os}}/{{.Architecture}} {{.Id}} {{index .Config.Labels "org.opencontainers.image.revision"}}' "$IMAGE"
```

If the operator requests a source build, check that Git and Buildx are available. Use a new checkout directory and the approved Git tag or commit. Save the resolved commit and use it to tag the local image.

```bash
SOURCE_REPO=https://github.com/suka233/kubedesk.git
SOURCE_DIR=kubedesk-source
SOURCE_REF=origin/main
PLATFORM=linux/amd64

git clone --no-checkout "$SOURCE_REPO" "$SOURCE_DIR"
git -C "$SOURCE_DIR" checkout --detach "$SOURCE_REF"
SOURCE_COMMIT=$(git -C "$SOURCE_DIR" rev-parse --short=12 HEAD)
IMAGE="kubedesk-server:$SOURCE_COMMIT"
(
  cd "$SOURCE_DIR" && docker build --platform "$PLATFORM" -f deploy/docker/Dockerfile -t "$IMAGE" .
)
docker image inspect --format '{{.Os}}/{{.Architecture}} {{.Id}}' "$IMAGE"
```

Set `PLATFORM` to `linux/amd64` for `x86_64` or `linux/arm64` for `aarch64` as reported in step 1. Expect the requested platform and a local image ID. The image includes the admin console and browser client. Use a separate checkout for a different revision so the previous source and image can still be identified.

## 4. Initialize a fresh installation

Run this step only with a new named volume. If `docker volume inspect "$DATA_VOLUME"` finds an existing volume, identify its contents and owner first. Create the account offline before starting the service. Run the password commands in a private, unrecorded session with shell tracing disabled. Keep the password in memory and pass it to `admin create` on standard input.

```bash
docker volume create "$DATA_VOLUME"
set +x
set +a
unset ADMIN_PASSWORD
ADMIN_PASSWORD=$(openssl rand -hex 32)
printf '%s\n' "$ADMIN_PASSWORD" | docker run --rm -i --pull never --network none \
  --mount "$DATA_MOUNT" "$IMAGE" \
  --data-dir /data admin create --username "$ADMIN_EMAIL"
```

Expect `Administrator created`. Give the password to the operator once through the agreed private channel and ask them to save it in their password manager. In an unrecorded terminal visible to the operator, use `printf 'Save this administrator password: %s\n' "$ADMIN_PASSWORD" >/dev/tty` for delivery. Then run `unset ADMIN_PASSWORD`. Keep the password out of command arguments, Docker environment variables, files, logs and the deployment summary. If creation fails, clear the in-memory value and check the volume and account state before retrying.

## 5. Start the server

Use the branch chosen in step 2. The data mount must point to the volume initialized in step 4 or, for an existing installation, the verified copy from step 7.

### A. TLS on KubeDesk

Set `CERT_DIR` to the absolute directory containing `fullchain.pem` and `private-key.pem`. The container runs as UID and GID `65532`. Ensure it can traverse the mounted directory and read both files while the private key remains restricted. For a dedicated certificate directory, group `65532` with directory mode `0750` and private key mode `0640` is one option. Preserve the certificate owner's renewal setup for existing certificates.

```bash
docker run --rm --pull never --network none \
  --mount "type=bind,source=$CERT_DIR,target=/certs,readonly" \
  --entrypoint sh "$IMAGE" -ec \
  'test -r /certs/fullchain.pem && test -r /certs/private-key.pem && echo "TLS files readable"'
```

Start after the read check passes.

```bash
docker run -d --pull never --name "$CONTAINER" --restart unless-stopped \
  --cap-drop ALL --security-opt no-new-privileges:true \
  --publish "${BIND_PREFIX}${TCP_PORT}:8080/tcp" "${QUIC_PUBLISH[@]}" \
  --mount "$DATA_MOUNT" \
  --mount "type=bind,source=$CERT_DIR,target=/certs,readonly" \
  "$IMAGE" --data-dir /data --http-listen 0.0.0.0:8080 --web-root /opt/web \
  --public-url "$PUBLIC_URL" --public-quic-address "$PUBLIC_QUIC" \
  --tls-cert /certs/fullchain.pem --tls-key /certs/private-key.pem "${ADMIN_ALLOWLIST[@]}"
```

### B. TLS on an existing reverse proxy

For a proxy running on the Docker host, create a dedicated bridge for KubeDesk. Publish backend TCP on loopback. Use the bridge's IPv4 gateway as the initial proxy peer and verify it in step 6.

```bash
BACKEND_NETWORK=kubedesk-backend
BACKEND_TCP=18080
docker network create "$BACKEND_NETWORK"
PROXY_PEER=$(docker network inspect "$BACKEND_NETWORK" | jq -er \
  '.[0].IPAM.Config[] | .Gateway | select(type == "string" and contains(".") and (contains(":") | not))')
BACKEND_PUBLISH=(--publish "127.0.0.1:$BACKEND_TCP:8080/tcp")
```

If the existing proxy runs in Docker, use the following setup in place of the host-proxy block. Set an unused subnet and an available fixed proxy address in it. The upstream in Nginx is then `http://kubedesk-server:8080`, using the value of `CONTAINER` for the hostname. Keep the backend network limited to KubeDesk and the proxy.

```bash
BACKEND_NETWORK=kubedesk-backend
BACKEND_SUBNET=192.0.2.0/24
PROXY_PEER=192.0.2.10
PROXY_CONTAINER=nginx
docker network create --subnet "$BACKEND_SUBNET" "$BACKEND_NETWORK"
docker network connect --ip "$PROXY_PEER" "$BACKEND_NETWORK" "$PROXY_CONTAINER"
BACKEND_PUBLISH=()
```

Expect the gateway or the fixed proxy IPv4 from `docker network inspect "$BACKEND_NETWORK"`. During an upgrade or configuration change, reuse the original network and proxy settings where approved. Start KubeDesk with that peer as the sole trusted forwarding source.

```bash
docker run -d --pull never --name "$CONTAINER" --restart unless-stopped \
  --cap-drop ALL --security-opt no-new-privileges:true \
  --network "$BACKEND_NETWORK" "${BACKEND_PUBLISH[@]}" "${QUIC_PUBLISH[@]}" \
  --mount "$DATA_MOUNT" \
  "$IMAGE" --data-dir /data --http-listen 0.0.0.0:8080 --web-root /opt/web \
  --public-url "$PUBLIC_URL" --public-quic-address "$PUBLIC_QUIC" \
  --trusted-proxies "$PROXY_PEER/32" "${ADMIN_ALLOWLIST[@]}"
```

Merge the following into the existing Nginx `http` configuration. Substitute the approved name or IP, public TCP listener, certificate paths and upstream. For another proxy, apply the same TLS, upstream and header settings using its native configuration.

```nginx
map $http_upgrade $kubedesk_connection_upgrade {
    default upgrade;
    '' close;
}

server {
    listen 443 ssl;
    server_name example.com;
    ssl_certificate /path/to/certs/fullchain.pem;
    ssl_certificate_key /path/to/certs/private-key.pem;

    location / {
        proxy_pass http://127.0.0.1:18080;
        proxy_http_version 1.1;
        proxy_set_header Host $http_host;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Forwarded "";
        proxy_set_header X-Real-IP "";
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $kubedesk_connection_upgrade;
    }
}
```

Start the backend first so Nginx can resolve a Docker upstream. On the host, run `sudo nginx -t && sudo nginx -s reload`. For a container, run `docker exec "$PROXY_CONTAINER" nginx -t && docker exec "$PROXY_CONTAINER" nginx -s reload`, with the existing config path if it is nondefault. Expect a successful config test and reload. Repeat after backend replacement if the proxy resolves its Docker hostname at reload time. HTTPS and WebSocket use this TCP proxy. The UDP port, if approved, is published by KubeDesk itself.

## 6. Verify the deployment

### Server process and identity

```bash
docker inspect --format '{{.State.Status}} restarting={{.State.Restarting}}' "$CONTAINER"
docker inspect --format '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Type}} {{.Name}} {{.Source}}{{end}}{{end}}' "$CONTAINER"
docker port "$CONTAINER"
docker logs --tail 50 "$CONTAINER"
docker exec "$CONTAINER" kubedesk-server --data-dir /data key show
```

Expect `running restarting=false`, the selected data mount, and the selected port mappings. Allow startup to finish and check for `server listening` in the logs. For a host proxy, backend TCP should be bound to `127.0.0.1`. For a Docker proxy, only the approved UDP port is published by KubeDesk. Record the `Public key` and `Fingerprint` from `key show` for independent comparison.

### HTTPS and discovery from a client network

Run on a separate client on the intended network, using the address clients will enter. For private TLS, securely give the client the public self-signed certificate or the signing CA certificate and set `TRUST_CERT` to its local path. Leave `TRUST_CERT` unset for a public CA.

```bash
CURL_TLS=()
if [ -n "${TRUST_CERT:-}" ]; then CURL_TLS=(--cacert "$TRUST_CERT"); fi
curl -fsS "${CURL_TLS[@]}" --connect-timeout 5 --max-time 15 "$PUBLIC_URL/healthz"
curl -fsS "${CURL_TLS[@]}" --connect-timeout 5 --max-time 15 \
  "$PUBLIC_URL/.well-known/kubedesk" | jq .
curl -fsS "${CURL_TLS[@]}" "$PUBLIC_URL/api/v1/setup/status" | jq -e '.needs_admin == false'
curl -fsS "${CURL_TLS[@]}" -o /dev/null -w '%{http_code}\n' "$PUBLIC_URL/admin/"
```

Expect `ok`, discovery `version: 1` with the recorded `server_key`, `quic` matching `PUBLIC_QUIC`, `ws` set to the public `wss://` address ending in `/kd/ws`, and `api` ending in `/api`. The `relay.quic` and `relay.ws` entries should match. Expect `true` from the setup check and HTTP `200` for `/admin/`. Repeat the reachability checks from each network the operator expects to serve, including an off-site client for public deployments.

### Administrator sign-in

For a fresh installation, generate a one-time link in a private terminal after HTTPS is ready.

```bash
docker exec "$CONTAINER" kubedesk-server --data-dir /data --public-url "$PUBLIC_URL" \
  admin login-link --username "$ADMIN_EMAIL"
```

Deliver the link privately to the operator. It is valid for one use within 15 minutes. Have the operator open it on the intended administrator workstation and confirm the admin console can manage devices. Keep the link out of logs and the deployment summary.

To check regular sign-in, use the intended administrator workstation.

```bash
curl -fsS "${CURL_TLS[@]}" "$PUBLIC_URL/api/v1/auth/admin-login-mode" | jq .
```

Expect `{"mode":"password"}` on the approved password sign-in network. Outside the configured allowlist, expect `{"mode":"qr"}`. That flow needs approval from an already signed-in, trusted administrator app. The default includes loopback and private networks. If `--admin-allowlist` is needed, it replaces the defaults. Supply only the operator-approved CIDRs and test from both sides of the list.

For a regular password login without two-step verification, this check uses a private prompt and prints the account ID and role. Use the console for QR sign-in or two-step verification.

```bash
(
  set +x
  set +a
  set -e -o pipefail
  unset VERIFY_PASSWORD LOGIN_JSON
  read -r -s -p 'Administrator password: ' VERIFY_PASSWORD
  printf '\n'
  LOGIN_JSON=$(printf '%s' "$VERIFY_PASSWORD" \
    | jq -Rs --arg username "$ADMIN_EMAIL" '{username: $username, password: .}' \
    | curl -fsS "${CURL_TLS[@]}" -H 'Content-Type: application/json' \
        --data-binary @- "$PUBLIC_URL/api/v1/auth/login")
  unset VERIFY_PASSWORD
  printf '%s' "$LOGIN_JSON" | jq -er '"Authorization: Bearer \(.access_token)"' \
    | curl -fsS "${CURL_TLS[@]}" -H @- "$PUBLIC_URL/api/v1/auth/me" \
    | jq -e --arg username "$ADMIN_EMAIL" \
        'select(.username == $username and .role == "admin" and .admin_trusted == true) | {id, username, role, admin_trusted}'
)
```

### Client connection

In the app, open Settings, enter `PUBLIC_URL` in **Server address**, and select **Check server**. Compare the displayed KubeDesk fingerprint with `key show`, then select **Trust and continue** when it matches. Expect the app to register and show a device ID. Connect two approved test devices through this address to verify a usable session.

If the server uses `--tls-self-signed`, KubeDesk apps and CLI versions 0.1.2 and later establish trust with the server fingerprint. A browser shows a certificate warning. Verify the address and the expected certificate before the operator continues. For a manually configured self-signed certificate or private CA, add the public certificate or signing CA to the system trust store on each test client. On Debian-based Linux, run as administrator with `TRUST_CERT` set to the local PEM file.

```bash
install -m 0644 "$TRUST_CERT" /usr/local/share/ca-certificates/kubedesk-selfhost.crt
update-ca-certificates
```

If the `kubedesk` CLI is available, use two client terminals with isolated data directories. This hosts synthetic frames and accepts view-only test sessions. Set the same temporary **session** password in both terminals and keep it separate from the administrator password.

```bash
HOST_TEST_DIR=$(mktemp -d)
kubedesk --data-dir "$HOST_TEST_DIR" serve --server "$PUBLIC_URL" \
  --pattern --approve auto --permissions view --password "$SESSION_PASSWORD"
```

Expect `Hosting ID=...` with a registered ID. Check the first connection's server fingerprint against `key show` on both clients. Set `DEVICE_ID` to the host's ID in the viewer terminal.

```bash
VIEW_TEST_DIR=$(mktemp -d)
kubedesk --data-dir "$VIEW_TEST_DIR" connect "$DEVICE_ID" --server "$PUBLIC_URL" \
  --password "$SESSION_PASSWORD" --path relay --view-only --duration 5 --json
```

Expect a JSON entry with `type: "summary"` and `received_frames` greater than zero. A `path` of `relay-quic` verifies UDP reachability. A `path` of `relay-ws` verifies WebSocket. If both transports are approved, repeat from a test client network that permits TCP and blocks UDP to exercise WebSocket explicitly. A `relay-ws` result alone leaves UDP unverified. Stop the synthetic host with Ctrl-C after testing. Keep the test profiles through an upgrade check if you need to confirm their IDs and stored pins stay valid.

## 7. Work on an existing installation

Get the current configuration from its deployment command or Compose file and inspect the data mount. Review the image, mounts, network, ports and service options. Keep secrets out of inspection output. An existing server can use a different container name, data mount or application options.

```bash
docker inspect --format '{{.State.Status}} {{.Config.Image}} {{.Image}}' "$CONTAINER"
docker inspect --format '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Type}} {{.Name}} {{.Source}}{{end}}{{end}}' "$CONTAINER"
docker port "$CONTAINER"
PREVIOUS_IMAGE=$(docker inspect --format '{{.Image}}' "$CONTAINER")
WAS_RUNNING=$(docker inspect --format '{{.State.Running}}' "$CONTAINER")
if [ "$WAS_RUNNING" = true ]; then
  docker exec "$CONTAINER" kubedesk-server --data-dir /data key show
else
  docker run --rm --pull never --network none --volumes-from "$CONTAINER":ro \
    "$PREVIOUS_IMAGE" --data-dir /data key show
fi
```

- **Verification only.** Run the applicable checks in step 6 with the existing settings. Use existing approved test devices for a connection check, since new synthetic clients would register new devices. If the service is stopped, report its state and the offline fingerprint.
- **Configuration change.** Reuse the current image ID. Record the approved changes and carry forward the other settings. Take the offline backup and use a copy of the data as shown below.
- **Upgrade.** Pull or build the approved version with step 3 before scheduling downtime. Keep both image IDs and reproduce the existing settings with the new image. Verify that the new local image ID resolves before stopping the old container.

For either change, record the current fingerprint, a successful administrator sign-in and one or more registered device IDs. For a stopped service, use records from the operator or get approval to start it for the baseline. Report any baseline you could not establish. Plan downtime and hold normal client traffic while checking the replacement. Confirm there is space for both an archive and a second data volume. Set `BACKUP_ROOT` to the approved private directory. Ensure the old server is stopped before copying all of `/data`, including SQLite sidecar files and `identity.key`.

```bash
CHANGE_ID=$(date -u +%Y%m%dT%H%M%SZ)
PREVIOUS_CONTAINER="$CONTAINER-before-$CHANGE_ID"
NEXT_VOLUME="kubedesk-data-$CHANGE_ID"
umask 077
BACKUP_DIR=$(mktemp -d "$BACKUP_ROOT/kubedesk-backup.XXXXXXXX")

if [ "$(docker inspect --format '{{.State.Running}}' "$CONTAINER")" = true ]; then
  docker stop --timeout 30 "$CONTAINER"
fi
test "$(docker inspect --format '{{.State.Running}}' "$CONTAINER")" = false
docker run --rm --pull never --network none --volumes-from "$CONTAINER":ro \
  --entrypoint tar "$PREVIOUS_IMAGE" -C /data -cf - . > "$BACKUP_DIR/data.tar"
tar -tf "$BACKUP_DIR/data.tar"
sha256sum "$BACKUP_DIR/data.tar"
```

Check that the archive command succeeded, the container is stopped with the intended data mount, and the archive contains `./identity.key` and `./devices.sqlite3`. If the backup fails, use `docker start "$CONTAINER"` to restore a previously running service and diagnose the failure before replacing it.

For the standalone Docker setup, create a new volume only after `docker volume inspect "$NEXT_VOLUME"` confirms that name is unused. Restore the archive into it. Keep the original volume or bind mount attached to the old container for rollback.

```bash
docker volume create "$NEXT_VOLUME"
DATA_MOUNT="type=volume,source=$NEXT_VOLUME,target=/data"
docker run --rm -i --pull never --network none --mount "$DATA_MOUNT" \
  --entrypoint tar "$PREVIOUS_IMAGE" -C /data -xf - < "$BACKUP_DIR/data.tar"
docker run --rm --pull never --network none --mount "$DATA_MOUNT" \
  "$PREVIOUS_IMAGE" --data-dir /data key show
```

Check the restored fingerprint before changing container names. If there is a restore error or mismatch, stop the change and restore the previous running state. For an installation that requires a bind mount, restore into an approved new, empty bind directory writable by the image user and set `DATA_MOUNT` to that directory.

```bash
docker rename "$CONTAINER" "$PREVIOUS_CONTAINER"
```

For a configuration change set `IMAGE="$PREVIOUS_IMAGE"`. For an upgrade keep the new `IMAGE` from step 3. Check `printf '%s\n' "$DATA_MOUNT"` in the shell that will start the replacement. It must name the newly restored volume or directory. Run the matching command in step 5 with that mount and the approved settings, then run step 6. Skip account initialization. Confirm the replacement mounts the restored copy, the original fingerprint, the administrator account ID and the tested device IDs still match, and that an existing client can reconnect using its saved pin. Keep the original image, stopped container, data and backup until the operator accepts the change and specifies retention.

If checks fail before normal traffic resumes, stop the replacement and rename it out of the way if it exists. Then restore the old name and the previous running state. Restore any changed proxy configuration and reload a proxy that caches the Docker upstream address. Recheck the old service. If users have already written data to the replacement, reconcile those writes with the operator before rolling back.

```bash
if docker container inspect "$CONTAINER" >/dev/null 2>&1; then
  docker stop --timeout 30 "$CONTAINER" && docker rename "$CONTAINER" "$CONTAINER-failed-$CHANGE_ID"
fi
docker rename "$PREVIOUS_CONTAINER" "$CONTAINER"
if [ "$WAS_RUNNING" = true ]; then docker start "$CONTAINER"; fi
```

For an existing Compose project, keep its project and service names. Use the same offline archive and restore steps, but configure the existing service to use the staged volume and chosen local image in its Compose definition. Preserve its previous definition and original volume. Validate with `docker compose config --quiet` and recreate the service with `docker compose up -d --no-build --pull never --no-deps SERVICE`, using the actual service name, project and compose file. For rollback, reapply the previous image, data mount and settings through Compose and rerun the same checks. Confirm both the archive and the original volume are retained before using Compose to replace the service.

## 8. Troubleshooting

| Symptom | Check and correction |
| --- | --- |
| A port is in use | Check `ss` and `docker ps` for the specific TCP or UDP binding. Keep any existing service running. Get approval for a free alternative and update the matching publish argument, proxy listener or upstream, and advertised address. |
| The image cannot be pulled | Check the approved tag, platform, disk space and GHCR access. |
| The image build fails | Check the selected commit, platform, free space, Docker Buildx and access to the base images and build dependency registries. Reuse the pinned source revision on retry. |
| The container exits or loops | Read `docker logs --tail 50 "$CONTAINER"`. Check `/data` ownership, the certificate mount and permissions, and the bound ports. Verify the TLS certificate and key belong to the same pair. |
| TLS verification fails | Confirm the endpoint, SAN, certificate dates and chain. With private TLS, try `curl --cacert` with the correct public certificate or CA, and install it in the app or CLI client's trust store. Keep hostname and certificate verification enabled. |
| Proxy returns `502` or WebSocket fails | Check that the upstream can reach KubeDesk, that the proxy forwards HTTP/1.1 Upgrade on `/kd/ws`, and that discovery shows `wss://` for the public endpoint. Reload a proxy that cached the previous container's address. |
| Password sign-in shows QR | Check `admin-login-mode` from the real administrator workstation. For a proxy, confirm it replaces `X-Forwarded-For` with the actual client address. If the server logs `Received forwarding headers from an untrusted peer`, verify the logged peer is the intended proxy and use its exact address in `--trusted-proxies`. Check the administrator's address against the approved allowlist. |
| Clients connect only via WebSocket | Confirm `PUBLIC_QUIC`, the UDP publish rule, any NAT mapping and the approved UDP firewall rule. Recheck from a client permitted to use UDP. |
| The server fingerprint changes unexpectedly | Pause the handoff and check that the expected `/data` mount and `identity.key` are in use. Verify any intended identity change independently before asking clients to trust a new fingerprint. |

## 9. Hand off to the operator

Give the operator the client URL, the `/admin/` URL, the administrator email, the verified server public key fingerprint, the deployed Git revision, and the verified TCP and UDP results. Include the backup location for a change and any check that still needs confirmation. Deliver a new administrator password only once through the private channel from step 4. Ask the operator to save it and repeat only the nonsecret deployment details in the summary.

Tell clients to enter the URL under **Settings → Server address**, check the server, compare the fingerprint, and select **Trust and continue**. For private TLS, include the verified public certificate or signing CA and the trust-store steps. Keep the server's TLS private key and its KubeDesk identity key on the server.
