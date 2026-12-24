# Platform API

External management tools can use this API to inspect activity across tenants,
end sessions, and manage bans and traffic limits. All routes use the
`/api/platform` prefix.

## Access

Configure `platform_token_file` in the server TOML or pass
`--platform-token-file`. The server reads the file at startup, trims surrounding
whitespace, and uses the result as the bearer token. Restrict the file to the
server account and use HTTPS when sending the token.

Send `Authorization: Bearer <token>` from a client address in
`admin_allowlist`. Forwarded addresses use the server's `trusted_proxies`
configuration. Requests from other sources and requests to a server with no
configured platform token receive HTTP 404. Requests from an allowed source
with a missing or incorrect token receive HTTP 401.

Write requests include an `actor` string. The server records that value in
the event. Request and response bodies use JSON, except for metrics. Errors
have the shape `{"error":{"code":"...","message":"..."}}`. Timestamps are
returned in UTC with millisecond precision. Device IDs are returned in
lowercase. IP addresses use canonical notation or `null` when unavailable.

## Endpoints

| Method | Path | Parameters and response |
| --- | --- | --- |
| GET | `/overview` | Server start time and version, current online devices and controllers, active sessions by path, average relay throughput over 10 seconds, and cumulative totals since startup |
| GET | `/devices` | Filter by `q` (ID prefix, name substring, or IP) and `online` |
| GET | `/devices/{id}` | Device details and the most recent 50 sessions in either role |
| GET | `/sessions` | Filter by `active`, target `device`, `controller`, either peer's `ip`, or an inclusive `since` timestamp |
| POST | `/sessions/{id}/terminate` | Send `actor` and `reason`. Returns 204 for active or previously ended sessions and 404 for an unknown ID |
| GET | `/bans` | Filter by `kind` or use `active=true` for currently effective bans |
| POST | `/bans` | Send `kind`, `value`, `actor`, `reason`, and optionally `expires_at`. Returns 201 with the created ban |
| POST | `/bans/{id}/revoke` | Send `actor` and `reason`. Returns 204 after revocation and on repeat requests |
| GET | `/limits` | Current traffic limits |
| PUT | `/limits` | Send the full limits object and `actor`. Returns the saved limits |
| GET | `/events` | Poll with `after` and `limit` |
| GET | `/metrics` | Prometheus text exposition format |

Device, session, and ban lists return `items` and `next_cursor`. Use `limit`
from 1 to 500 (default 50) and pass the returned cursor with the same filters
for the next page. A final page has `next_cursor: null`. The lists sort by most
recent activity for devices, session start for sessions, and creation for bans.

## Devices and sessions

Device entries contain `id`, `tenant_id`, `name`, `platform`, `app_version`,
`os_version`, `controller_only`, `created_at`, `last_seen_at`, `online`, `ip`,
`owner`, and `blocked`. The IP is current when online and last observed when
offline. Owner details contain `id` and `username`. The `blocked` field, when
present, gives the effective `ban_id` and `expires_at`.

Session entries contain `id`, `tenant_id`, `controller_device_id`,
`controller_user`, `device_id`, `path`, `confirmed`, `started_at`, `ended_at`,
`bytes`, `controller_ip`, and `device_ip`. The path is `direct` or `relay`.
The controlled peer's path report confirms the selection. The byte count
measures server-forwarded relay payload. A session that continues over a
direct path after its relay closes stays active, and its path and byte count
still describe the relay. An active session has `ended_at: null`.

## Bans and limits

Set `kind` to `device` for a device ID or `ip` for an address or CIDR. A
single address is stored as a host CIDR. A ban takes effect until the optional
expiry time or revocation. An active duplicate returns 409 with `error.ban_id`.
Revoke a ban to retain it in history with `revoked_at` and `revoked_by`.

Limits are unsigned integer values. A value of zero disables that limit.
The stored settings take effect without a restart. Request and target history
is kept in memory.

```json
{
  "connects_per_minute_per_controller": 0,
  "connects_per_minute_per_ip": 0,
  "distinct_targets_per_day_per_controller": 0,
  "registrations_per_hour_per_ip": 0,
  "relay_bytes_per_second_per_session": 0
}
```

A confirmed target counts for 24 hours from its most recent confirmation.
Pending connections reserve room for new targets until confirmation or
termination. Connections from an authenticated device registered to an
enabled account in the target's tenant are exempt from platform connection
and per-session limits. The aggregate relay budget applies across all relay
sessions while the platform API is enabled.

## Events

Start with `after=0` and send `next_after` for subsequent polls. The default
page size is 500 and the maximum is 1000. Use `oldest` to locate the first
retained sequence. It is 0 when no events are retained. `gap: true` indicates that
retention removed events after the requested sequence. The server keeps
events for seven days. Sequences are increasing across restarts.

Each item includes `seq`, `at`, and `type`. Platform events contain metadata
about registration, connection attempts, session lifecycle, and administrator
actions.

| Type | Fields |
| --- | --- |
| `register` | `device_id`, `tenant_id`, `ip`, `platform`, `app_version`, `controller_only`, `new`, `result` |
| `connect` | `controller_id`, `controller_ip`, `controller_user_id`, `target_id`, `result`, and `session_id` for success |
| `session.start` | `session_id`, `tenant_id`, `controller_id`, `device_id`, `path`, `controller_ip`, `device_ip` |
| `session.end` | `session_id`, `bytes`, `duration_ms`, `confirmed`, `terminated_by`, and `actor` and `reason` for explicit platform termination |
| `ban.create` | The created ban |
| `ban.revoke` | `ban_id`, `actor`, `reason` |
| `limits.update` | The five updated limit fields and `actor` |

Registration results are `ok`, `rejected`, `blocked`, and `rate_limited`.
Connections also use `offline`, `not_found`, and `pending_approval`.
The session termination source is `peer`, `tenant_admin`, `platform`, or
`server`.

## Metrics

The metrics endpoint uses the same access rules as the JSON endpoints.

| Metric | Type | Label |
| --- | --- | --- |
| `kubedesk_online_devices` | gauge | |
| `kubedesk_online_controllers` | gauge | |
| `kubedesk_active_sessions` | gauge | `path` (`direct`, `relay`, `pending`) |
| `kubedesk_relay_bytes_total` | counter | |
| `kubedesk_registrations_total` | counter | `result` |
| `kubedesk_connects_total` | counter | `result` |
| `kubedesk_active_bans` | gauge | `kind` (`device`, `ip`) |
