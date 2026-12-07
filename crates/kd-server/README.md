# kubedesk-server

One process serves the HTTP management API, the admin console, authenticated
device registration, connection plans, and transparent relays over QUIC and
WebSocket. SQLite stores accounts and management data; a persistent Ed25519
seed supplies the server identity and signs access tokens.

Start from the repository root:

```sh
cargo run -p kd-server -- --data-dir data --http-listen 127.0.0.1:8080 --public-url http://127.0.0.1:8080
cargo run -p kd-server -- --data-dir data key show
```

The first start creates `data/identity.key` with mode 0600 on Unix and prints its
fingerprint. Back up the identity with `data/devices.sqlite3` and its WAL files
while the server is stopped. `key show` reads the existing identity and does not
create or replace it. On Windows the deployment must restrict the data directory
ACL to the service account and administrators.

`--config deploy/server.example.toml` loads optional TOML settings. Explicit CLI
values override the file. UDP defaults to the HTTP listener's port number.
`--quic-listen` sets an independent UDP bind address; `--public-quic-address`
sets the advertised UDP host and port when container or network port mapping
differs. `public_url` is the externally reachable HTTP(S) origin.

For direct HTTPS, set `public_url` to an HTTPS origin and choose one certificate mode.

- `--tls-cert` and `--tls-key` load existing PEM files.
- `--acme-domain example.com --acme-email admin@example.com` obtains and renews a
  certificate with TLS-ALPN-01. Public TCP port 443 must reach the HTTPS listener
  directly. `--acme-directory` defaults to Let's Encrypt production. If a test
  directory uses a private CA, the server's system trust store must trust that CA.
  The certificate and account keys are cached in the `acme` subdirectory of `data_dir`.
- `--tls-self-signed` creates an ECDSA P-256 certificate for the host in `public_url`.
  The server reuses `data/tls-self-signed.pem` on restart and warns if the hostname
  changes. This file also contains the private key. Browsers show a certificate
  warning until they trust the certificate.

Without a certificate mode the listener serves plain HTTP. A reverse proxy can
terminate HTTPS and forward `/kd/ws` upgrades. Forward UDP separately.

The `admin_allowlist` TOML array defaults to loopback, private and shared IPv4
space, and IPv6 unique-local and link-local ranges. `trusted_proxies` defaults to
IPv4 and IPv6 loopback. The `--admin-allowlist` and `--trusted-proxies` CLI flags
each replace the corresponding array with comma-separated CIDRs. An empty TOML
array is valid.

On connections from a trusted proxy, the server walks `X-Forwarded-For` from
right to left and uses the first address outside the trusted proxies. Configure
a single edge proxy to set the header to its actual client address. Check that
the server sees the proxy's source address and that `GET /api/v1/auth/admin-login-mode`
returns `qr` from outside the allowlist and `password` from inside. Also check
that unauthenticated public requests to `/api/v1/users` return 404. A missing
forwarding header leaves the TCP peer as the client address.

Routes:

- `GET /healthz` returns `ok`.
- `GET /.well-known/kubedesk` returns version, public key, QUIC, WS, API, and relay endpoints.
- `GET /kd/ws` upgrades to a bounded binary WebSocket transport.

An example discovery document has this shape:

```json
{
  "version": 1,
  "server_key": "<base64 Ed25519 public key>",
  "quic": "example.com:443",
  "ws": "wss://example.com/kd/ws",
  "api": "https://example.com/api",
  "relay": {"quic": "example.com:443", "ws": "wss://example.com/kd/ws"}
}
```

In self-signed mode the document includes `tls_binding`. Its `spki_sha256` is the
base64 SHA-256 digest of the HTTPS leaf's DER-encoded SubjectPublicKeyInfo. The
base64 `signature` uses the server's Ed25519 identity key to sign
`b"kubedesk-tls-binding-v1\0"` followed by the raw 32-byte digest.

Device IDs are case-insensitive and returned in lowercase. An omitted ID reuses
the public key's existing binding or allocates a lowercase letter and eight
digits. Changing IDs releases the old one; a key occupies one ID at a time.
An existing ID owned by another key returns `IdTaken`. A new control connection
for the same key replaces the previous online connection. Controllers register
before requesting a connection; the client library handles this automatically.

Control and relay bootstrap streams both authenticate with Noise IK. Inbound
QUIC certificate identities must match the Noise identity. Control heartbeats
are acknowledged; fifteen seconds without an incoming control message removes
the connection from the online table. Plans carry identity-bound, random
128-bit tokens expiring after sixty seconds. The first relay participant has
at most thirty seconds to meet its peer, within the token's original lifetime.
Each role can bind once, and pairing consumes the token. Unpaired tokens are
bounded to 4096 entries and cleaned periodically.

`relay_bytes_per_second` limits aggregate relayed payload bytes across both
directions, streams, and datagrams. Zero disables the limit. The shared token
bucket allows a burst of `max(rate, 1200)` bytes; transport headers are excluded.
Independent streams retain backpressure, datagrams remain lossy, and ending
either link ends both. Session encryption and peer authorization belong to the
endpoints.

## Accounts and API

Create an administrator before signing in. Read a password from standard input,
or supply `--password` explicitly:

```sh
cargo run -p kd-server -- --data-dir data admin create --username admin < password.txt
```

`KD_BOOTSTRAP_ADMIN='admin:replace-with-a-long-password'` creates the first
administrator at startup when the default tenant has no users. An empty
value is ignored. `GET /api/v1/setup/status` reports whether that tenant has
any users.
The data directory contains password verifiers, TOTP and webhook secrets; restrict
it to the service account. Newly created directories use mode 0700 on Unix.

To open the admin console with a one-time link for an active administrator, use
the same data directory and public URL configuration as the server.

```sh
kubedesk-server --config server.toml --data-dir data admin login-link --username admin@example.com
```

The server can stay running. Open the printed URL in the browser within 15 minutes.
The console exchanges `{"token":"..."}` at `POST /api/v1/auth/login-link` for the
same token pair and user object as password sign-in. The resulting session can
access the public console, set up two-step verification, and approve a QR sign-in.
The sign-in log records the method as `login_link`.

The JSON API uses `/api/v1`. Authenticate with `POST /auth/login` using
`{"username":"admin","password":"...","totp":"123456"}`. Omit `totp` when
disabled. Use the optional `tenant_id` field to select a tenant. It defaults
to `default`. Usernames are unique within each tenant. Access tokens are
EdDSA JWTs valid for 900 seconds and contain the authenticated tenant. Send them in
`Authorization: Bearer <access_token>`. `POST /auth/refresh` accepts
`{"refresh_token":"..."}` and rotates a 30-day refresh token within its tenant.
`POST /auth/logout` accepts the same body with the current bearer token.
Password and role changes invalidate existing access and refresh tokens.
To start QR sign-in for a tenant, pass `tenant_id` as a query parameter to
`POST /auth/qr/start`. Approval requires an account in that tenant.

Password sign-ins from the management allowlist and sign-ins that verify a TOTP
code establish trusted account sessions. Other password sign-ins and standard QR
sign-ins grant ordinary user permissions. Token refresh preserves the session's
trust on any network. `GET /auth/me` returns `admin_trusted`, `role` and
`totp_enabled`.

The public administration console can request `POST /auth/qr/start?admin=true`.
Render the returned `qr_payload` and poll `GET /auth/qr/{id}` with `poll_token`
in `X-QR-Poll-Token`. A signed-in administrator in the same tenant can GET the
pending request with their account bearer token to see `client_ip` and
`user_agent`. An administrator with `admin_trusted: true` can submit a decision
from any network using `POST /auth/qr/{id}/approve` and `{"approve":true}` or
`{"approve":false}`. A user-only administrator session receives HTTP 403 with
code `qr_approver_untrusted`. To establish trust, sign in to the app from the
management allowlist or complete two-step verification on any network.
Administrators need a trusted account session or an operator grant to set up
two-step verification. Run
`kubedesk-server --data-dir data admin allow-two-step-setup --username <name>`
to give a default-tenant administrator a 30-minute setup grant that is consumed
when they enable two-step verification.

Successful polling returns `status: approved` once. Its `tokens` include an
access token valid for 30 minutes and an `expires_at` timestamp. Outside the
management allowlist, administration requires a QR session or a session issued
through a one-time sign-in link. Start a fresh QR sign-in when a QR session expires.

API resources include `/users`, `/devices`, `/groups`, `/tags`, `/address-books`
and their `/entries`, `/policies/global`, `/policies/groups/{id}`, `/sessions`,
`/audit`, `/audit/export?format=csv`, `/webhooks`, `/agent-tokens`, `/settings`
and `/stats`. `/server/info` is public. Errors use
`{"error":{"code":"snake_case_code","message":"..."}}`.
Lists accept `limit` (1–200), `cursor`, `sort` and `order` and return
`{"items":[],"next_cursor":null}`. Cursors are bound to the filter and sort;
reuse all query parameters when following them. Audit and session lists default
to newest first. Timestamps are UTC RFC 3339, with millisecond precision.

Administrators manage users, groups, policy, settings, webhooks and agent tokens
within their tenant. An existing database upgrades in place and assigns
previously stored organization data to the default tenant.
Users can read and update their own devices, and own or read shared address books.
Shared books are read-only to recipients. Device ownership changes and unbinding
require administrator authority. `POST /devices/{id}/claim` accepts `{"code":"..."}`;
the controlled device must first publish the code with `publish_claim_code` on
its authenticated control connection. Codes expire after five minutes and are
consumed on a successful claim. Device tags and group membership can be updated
by the owner. Deleting a group clears membership and restores the global policy.

TOTP uses 6 digits, SHA-1 and 30-second intervals, accepting one adjacent interval
on either side and refusing reuse. `/auth/totp/setup` returns a secret and
`otpauth_url`; `/auth/totp/enable` and `/auth/totp/disable` accept `{"code":"..."}`.
Setup secrets expire after ten minutes. Login allows ten attempts per username
within a tenant and fifty per resolved client IP per minute. Successful login
resets the username counter.

`trusted_issuers` in TOML or `/settings` accepts `issuer`, `jwks_url` and optional
`audience` (default `kubedesk-api`). Exact issuer, audience, expiry, not-before,
algorithm and signature checks are required. Supported algorithms are EdDSA
(Ed25519), RS256 and ES256. JWKS responses are limited to 256 KiB and 128 keys,
cached for five minutes; unknown key IDs refresh at most every thirty seconds.
Only configured JWKS URLs are fetched, using HTTPS or literal-loopback HTTP,
five-second timeouts and no redirects. JWT `scope` is space-delimited and limited
to `devices:read`, `devices:write`, `sessions:create`, `sessions:read`,
`addressbook:read`, `addressbook:write`, `audit:read` and `admin`.
Every trusted issuer currently maps to the default tenant. An external `sub`
matching a user ID in that tenant uses that account's ownership. A disabled
account is rejected. Other subjects can use scoped integrations without
automatic account creation. Account-backed resources such as new address books
and agent tokens require a local account ID. Explicit TOML issuers override
persisted issuers at startup.

## Sessions and integrations

`POST /integrations/sessions` accepts
`{"device_id":"device_01","scopes":["view","input"],"ttl_seconds":60}` and returns
a single-use `connect_code` and expiry (TTL 1–3600 seconds). Session scopes are
`view`, `input`, `clipboard`, `file`, `audio`, `terminal`, `tunnel`, `restart`,
and `agent`. Pass the code to `connect_request_with_code`. The incoming notification
marks server authorization and carries only those scopes; endpoints must still
intersect them with their effective policy and honor approval requirements.
`GET /integrations/presence?ids=device_01,device_02` returns authorized online flags.
Agent tokens store only a digest and expose the plaintext token once on creation.
Their tenant, scopes and optional device list constrain API access. Management
operations that span a tenant require an administrator token without a device
constraint.

Plans include `session_id`. The controlled endpoint reports its selected path and
cumulative bytes with `report_session(SessionReport { ... })`, setting `ended`
when complete. Reports are bound to the authenticated controlled identity.
Unconfirmed plans end after sixty seconds. Direct byte totals are device reports;
relay totals count forwarded payload bytes in both directions. Ending a control
connection or relay ends its sessions. Restarting closes interrupted session
records. Termination requests are delivered to both peers as `Event::TerminateSession`.
Active relay links remain available until the session ends or a three-second grace
period expires, allowing hosts to send an authenticated Close before forced
disconnection. The termination API waits for this cleanup. Hosts must handle the
event to close direct links.
`Event::PolicyUpdate` carries the device's effective tenant policy after
registration and on policy or group changes. A group policy fully overrides
its tenant's global policy. `DELETE /policies/groups/{id}` restores inheritance.
Device IDs remain unique across the server. Connections by device ID and password
can span tenants. Session records and their audit events belong to the controlled
device's tenant.

Webhooks receive audit events from their own tenant. Verify `X-KubeDesk-Signature` as
`sha256=<hex HMAC-SHA256>` over the exact UTF-8 body using the webhook secret.
Secrets appear only on creation. A durable queue retries three times after the
initial attempt (1, 2, 4 seconds), with a five-second timeout per attempt.
Delivery is at least once; deduplicate on the event ID. Failed deliveries are
logged after the retry limit. Only HTTPS or literal-loopback HTTP URLs are accepted.
Organization settings cover the display name and registration mode. New keys
register in the default tenant, where `registration_mode=open` and `approval`
allow registration and `closed` admits existing keys only. An incoming session
requires an assigned owner when the target device's tenant uses `approval`.
The default tenant's administrators manage the shared public URL, relay bandwidth
and trusted issuers. Updated bandwidth applies to new relay pairs. Discovery
reports public URL changes immediately.

## Record retention

Set `--retention-days 90`, `KD_RETENTION_DAYS=90`, or `retention_days = 90` in
the TOML configuration to turn on automatic cleanup. The value must be a
positive integer. The flag takes precedence over the environment variable,
which takes precedence over the file. Leaving all three unset keeps the
records covered by this option indefinitely until they are otherwise removed.

With a retention period of N days, the server cleans up the following data
from its live database in batches:

- Ended sessions, including both peers' recorded IP addresses, more than N
  days after the session ends. Open sessions remain available.
- Audit and login events, including their recorded IP addresses, more than N
  days after the event.
- A device's last IP address after more than N days without an update to its
  last-seen time. Its ID, key, and other registry data stay available.
- Platform ban history more than N days after the ban first expires or is
  revoked. Active bans remain in effect according to their own settings.

The server checks for expired records on startup and about once per minute
during normal operation. When a batch fills up, cleanup continues on the next
maintenance tick. Each day is 24 hours. The session, audit, and login lists and
the available exports show the records still present in the database.

Platform events have their own seven-day retention period. The webhook queue
holds requests awaiting delivery or retry and removes their payloads as soon
as delivery succeeds or retries are exhausted. Account records, address
books, policies, integration settings, and latest account and token activity
timestamps remain available for their existing uses. Credentials, QR requests,
and login protection state follow their own lifecycles. Login failure counts
for a username and IP pair can persist until the operator clears them or the
pair signs in successfully.

## Hosting the console

Build the frontend with `pnpm --filter @kubedesk/web-admin build`. Place its output
in `<web-root>/admin/`, and pass `--web-root <web-root>`. Unknown `/admin/` paths
return the SPA entry point. `<web-root>/web/` supports the same behavior when a
web controller build is present. The server sends CSP, MIME sniffing protection,
frame restrictions and no-store API headers. The console uses same-origin API
requests and explicit development mocks only (`VITE_API_MOCK=1`).

`tools/dev-server.sh` builds both components, prints a temporary administrator
and serves `http://127.0.0.1:8080/admin/`. Set `KD_PORT` to choose a different
loopback TCP/UDP port, or `KD_BOOTSTRAP_ADMIN` to choose development credentials.
Stopping the script removes its temporary data directory.

Logs default to `info`; set `RUST_LOG=debug` for protocol diagnostics. Each accepted
link logs establishment and closure without identity secrets or relay tokens.
SIGINT and SIGTERM stop listeners and close links.

Build and run a Linux image:

```sh
docker build --platform linux/amd64 -f deploy/docker/Dockerfile -t kubedesk-server:local .
KD_BOOTSTRAP_ADMIN='admin:replace-with-a-long-password' \
  PUBLIC_URL=http://example.com:443 \
  docker compose -f deploy/docker/compose.example.yaml up -d
```

This starts the server on plain HTTP. Compose creates no administrator by itself:
without `KD_BOOTSTRAP_ADMIN` the new data volume still needs one. The administrator
is created only when the default tenant has no users yet. The example also limits
administrator password sign-in to loopback (`ADMIN_ALLOWLIST`), so sign in to the
console from the host itself, and set `ADMIN_ALLOWLIST` to allow other networks.
For HTTPS, use the direct TLS or reverse-proxy commands in the self-hosting guide
on the website.

The image builds the console in a separate Node stage and includes it in `/opt/web/admin`,
and the web controller in `/opt/web/web`; they are served at `/admin/` and `/web/`.
The final Debian slim image runs as UID/GID 65532 and stores data in `/data`.
Compose exposes configurable TCP and UDP ports, defaulting to 443. Choose high
host ports with `HTTP_PORT` and `QUIC_PORT`; set `PUBLIC_URL` and
`PUBLIC_QUIC_ADDRESS` to match. `COMPOSE_PROJECT_NAME`, `SERVER_IMAGE`, and
`DATA_VOLUME` customize names. HTTP remains plain until TLS files or a proxy are
configured. A bind-mounted data directory must be writable by UID 65532.

## Platform API

External management tools can use the platform API to inspect devices and
sessions across tenants, enforce bans and traffic limits, and poll events.
Enable it with `platform_token_file` in the server TOML or
`--platform-token-file` on the command line. Put a dedicated bearer token in
that file and restrict read access to the server account (mode 0600 on Unix).
The server reads the token at startup and trims surrounding whitespace.

Use `Authorization: Bearer <token>` from an address in `admin_allowlist`.
HTTP and WebSocket client addresses follow the same `trusted_proxies` rules
described above. Use HTTPS for requests that carry the token. Requests with
missing configuration or a source outside the allowlist receive HTTP 404.
Event collection starts when the platform API is enabled.

See [Platform API](../../docs/platform-api.md) for routes and response fields.
