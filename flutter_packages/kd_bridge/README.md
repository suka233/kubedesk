# kd_bridge

The contract between the Flutter user interface and the KubeDesk core.

- `package:kd_bridge/kd_bridge.dart`: abstract API (`KubeDeskClient`,
  `RemoteSession`, `FileTransfer`, `IncomingRequest`, models and `KdError`).
  Set `KubeDeskClient.instance` once at start-up.
- `package:kd_bridge/mock.dart`: a complete in-memory implementation with a
  fake remote desktop (generated frames, cursor, keyboard and mouse echo),
  fake file systems and transfers, chat, clipboard and scripted connection
  outcomes. `MockOptions.test()` turns off every timer for widget tests.

Mock peer IDs select a connection outcome: `offline`, `notfound`, `ratelimit`,
`network`, `srvkey`, `reject`, `timeout`, `keychanged`, `slow`, IDs starting
with `pw` (password `demo123`); anything else connects.

Remote frames come either from a native texture (`RemoteSession.textureId`) or
from `RemoteSession.frames`; the session owns the emitted images and consumers
never dispose them.

QR codes: `resolveQr` turns the text of a scanned code into a `QrAction`
(`QrWebLogin` to approve a web sign-in, `QrConnect` to connect to a device);
`approveWebLogin` / `rejectWebLogin` answer a sign-in request and
`createConnectQr` gives the text of a code that lets another device connect to
this one. The mock reads and writes `kubedesk://login?...` and
`kubedesk://connect?...` texts (`MockQr`).

## Native implementation

Import `package:kd_bridge/native.dart` and create `NativeKubeDeskClient`. Call
`NativeKubeDeskClient.defaultDataDir()` after initializing the Flutter binding,
then `start(dataDir: ...)`. The desktop application selects this implementation
by default. Use `--mock`, `KD_MOCK=1`, or `--dart-define=KD_MOCK=true` for mock mode.

Native settings, recent peers and explicitly confirmed server pins are stored
in `desktop.json`. The SDK owns the `core` subdirectory, its identity, peer trust
and fixed password verifier. Optional deployment overrides are `KD_DATA_DIR`,
`KD_SERVER` and `KD_SERVER_KEY` (base64 Ed25519 key). SDK registration and sessions require
an explicitly confirmed pin. Probing uses a bounded HTTP discovery
request; confirming its fingerprint persists a pin before SDK registration.

`beginConnect` and `beginProbe` expose cancellation handles through the shared
client API. `fixedPasswordChanges` reports successful verifier changes; the
initial value comes from the SDK verifier. `dispose` closes native resources.

Native sessions provide file browsing, batched uploads/downloads, job snapshots,
pause/resume/cancel, conflict decisions, clipboard enable/events and chat. File
paths use a logical `/` root representing the desktop home or mobile private
files directory; the adapter removes the root slash before SDK calls. Remote
paths similarly expose the server's virtual filesystem namespace. Cancellation
retains partial files and maps to a failed Dart job with a cancellation message.
Conflict snapshots expose the path; size/time values are unavailable from the
SDK and use zero/epoch values. Do not interpret these as measured metadata.

`RemoteSession.openTerminal` opens a remote PTY with raw byte events, write,
resize and close. `openPortForward` opens a local loopback listener; closing the
handle ends all of its connections. Both operations require corresponding host
and server grants. Implementations without these optional channels fail with
`unsupported`.

Host requests expose requested permissions and their actual deadline. Approval
selects a subset of the request and host policy. Host sessions use their real
SDK IDs and authenticated grants. Manual OTP refresh and length changes use
core verifiers. Cursor updates and negotiated codec names come from the session.
Secure attention and restart permission remain unavailable.

## QR payloads

Native payloads are versioned URIs:

```text
kubedesk://login/<request-id>?v=1&server=<encoded-origin>&fp=<fingerprint>&expires=<unix-ms>
kubedesk://connect?v=1&server=<encoded-origin>&fp=<fingerprint>&expires=<unix-ms>&peer=<id>&code=<one-use-code>
```

Optional connect fields are `name`, `platform` and `password`; optional login
field `label` describes the browser. Values must be URI encoded. The server
origin and fingerprint must already match the configured trusted server; scan
does not trust an arbitrary server or silently change it. Duplicate query keys,
expired codes and invalid identifiers are rejected. QR producers wrap the
server's `qr_id` and `expires_at` in this format, adding its origin and fingerprint.

`NativeKubeDeskClient(accountToken: ...)` accepts an existing account bearer for
this server. It is kept in memory. Without an account token, approval and code
creation return `not_signed_in`. Account sign-in UI belongs to the embedding
application. Changing the configured server invalidates this account context.

Connect QR creation calls `/api/v1/integrations/sessions` with a 120-second TTL.
Pass `QrConnect.connectCode` into `ConnectRequest.connectCode`. The separate
password field still participates in local authentication; a server code does
not override host approval or local password policy. Login decisions call
`/api/v1/auth/qr/<id>/approve` with `{ "approve": true | false }`.

Mobile native builds support controller mode. Android's optional `PhoneHostClient`
enables consent-scoped foreground sharing with `setScreenSharing`; inspect
`isScreenSharing` for the current state. It requires an active projection and a
connected accessibility service. Stopping the projection closes hosted sessions.
Video uses system H.264 decoding,
without bundled software video codecs. System clipboard integration is available
on desktop platforms; mobile clipboard support requires a platform adapter.

## Desktop maintenance

`client.desktopMaintenance` is an optional `DesktopMaintenance` extension;
mobile clients and mocks may return null. It provides the embedded product
identity/version, `currentUpdate` plus the broadcast `updates` stream,
`checkForUpdates`, `downloadUpdate`, and explicit `installUpdate`.
`UpdatePhase` distinguishes disabled, idle, checking, available, downloading,
ready, installing and failed. Version/notes become visible only after Ed25519
verification. Downloads run outside the UI isolate. No scheduled check installs
an update. Installation refuses active viewer, authentication and host sessions;
it pauses the independent host before handing off, then exits for replacement.

`maintenance.automaticUpdateSettings` exposes `autoCheckForUpdates`,
`setAutoCheckForUpdates`, and the broadcast `autoCheckForUpdatesChanges` stream.
The preference defaults to on. Turning it off cancels scheduled checks.
Turning it back on starts a check and restores the six-hour schedule. Builds
with an update channel support manual checks with either preference value.
Builds without a channel still save the preference.

`client.usingDefaultServer` is true while the build ships a default server
(`default_server` in the brand file) and the saved server address is that
server, after address normalisation. Clients that do not know a default server
report false. The mock reads it from `MockOptions.defaultServer`, empty by
default. `AppSettings.privacyNoticeDismissed` remembers that the person closed
the first-run privacy notice, so the interface can show it once.

On macOS, `helperPermissions` and `openHelperSettings` run permission APIs in
the independently signed helper. The existing `systemPermissions` client stream
continues to describe the foreground desktop process. The service permission
guide polls `helperPermissions` separately every two seconds; neither process's
grants are reported as the other process's grants. `hostServiceStatus` includes actual SMAppService registration,
configuration state, service password-verifier presence, independent device ID,
session count and connection errors. `setHostServicePassword`,
`setHostServiceEnabled`, `uninstallHostService` and `openLoginSettings` manage
that login item. Service and interactive desktop credentials/identities are
separate. Service enable requires a trusted server pin and a saved verifier;
server policies requiring human approval are refused by the unattended helper.
Uninstall retains user data and OS privacy grants. macOS 13+ is required.

The updater uses the packaged `libkd_sdk.dylib` / `kd_sdk.dll` C ABI. macOS
packaging includes it; Windows prebuilt bridge builds must also provide
`KD_UPDATER_DLL`. The brand TOML accepts optional `update_public_key`, the base64
32-byte Ed25519 channel key, alongside `update_channel_url`. Empty values disable
the update source. The app identity shown by the UI comes from that same build.
