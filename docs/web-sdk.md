# Browser viewer SDK

`@kubedesk/web-sdk` connects a browser controller to a device through the server's
WebSocket rendezvous and relay endpoints. The browser uses the same Rust identity,
Noise IK/XX, PAKE, encrypted channels and session framing as native clients.
The WASM core performs no I/O. TypeScript owns sockets, clocks, storage, events,
DOM input and WebCodecs decoding.

## Build and run

Use the Rust toolchain from `rust-toolchain.toml`, Node 24 and the workspace's pnpm.
Install the WASM target and a matching binding generator:

```sh
rustup target add wasm32-unknown-unknown
cargo install wasm-bindgen-cli --version 0.2.130 --locked
pnpm install --frozen-lockfile
pnpm --filter @kubedesk/web-sdk build:wasm
pnpm --filter @kubedesk/web-viewer build
```

`WASM_BINDGEN` can select a matching executable outside `PATH`.
Bindings and the WASM binary are generated in `packages/web-sdk/wasm/`.
The package's typecheck and test commands also build these assets. Vite bundles the
ES module and emits its `.wasm` asset; retain both when integrating another bundler.
The [wasm-bindgen deployment guide](https://wasm-bindgen.github.io/wasm-bindgen/reference/deployment.html)
describes the `web` output format.
These two package tasks bypass Turbo result caching so Rust-only changes still
rebuild and exercise the current WASM binary.
The distributed binary remaps source paths and is checked for unmapped local
build paths before delivery.

The viewer build is `examples/web-viewer/dist/web/`. Serve its parent directory
with the server's `--web-root examples/web-viewer/dist`; open `/web/`. The same
root can also contain an `admin/` build.

For local development, run the server on `127.0.0.1:8080`, start a synthetic host,
then launch Vite:

```sh
cargo run -p kd-cli -- --data-dir data/browser-host serve \
  --server http://127.0.0.1:8080 --id device-one \
  --password 'example password' --approve auto --pattern
pnpm --filter @kubedesk/web-viewer dev
```

Open Vite's `/web/` page and use the page's origin as the server address. Vite
proxies discovery to `KD_SERVER_ORIGIN` (default `http://127.0.0.1:8080`). A
separately hosted application needs CORS permission for discovery; same-origin
hosting needs no CORS configuration.

## Application API

```ts
import { KubeDeskWeb } from "@kubedesk/web-sdk";

const client = await KubeDeskWeb.create({ server: "https://example.com" });
const session = await client.connect({
  peerId: "device-one",
  password: "example password",
  onSas: async ({ sas, fingerprint, firstUse }) => {
    // Display the code and fingerprint; compare with the controlled device.
    return await showVerification({ sas, fingerprint, firstUse });
  },
  onPeerKeyChanged: async ({ cached, presented, fingerprint }) => {
    return await confirmReplacement({ cached, presented, fingerprint });
  },
});

session.attach(document.querySelector<HTMLCanvasElement>("canvas")!);
session.on("state", (state) => console.log(state));
session.on("stats", (stats) => console.log(stats.decodeFps));
session.on("displays", (displays) => updateDisplayPicker(displays));
session.on("closed", ({ reason, authenticated }) => showClosed(reason, authenticated));
session.selectDisplay(session.displays[0]!.id);
session.setQuality({ preset: "balanced", targetFps: 30, maxBitrateBps: 2_000_000, automatic: true });
session.sendText("Hello 世界");
await session.close();
await client.close();
```

Callbacks in the example are application UI functions. No dialog is created by
the SDK. A first connection requires `onSas`; returning `false` cancels it. A
changed key always needs `onPeerKeyChanged` to return `true`. Without a password,
the shared authentication state machine can select device-side approval when
that factor is offered.
When both one-time and fixed records are offered, fixed is preferred. Set
`passwordKind: "oneTime"` to select the one-time record explicitly.

The primary display is selected automatically after its authenticated inventory
arrives. IDs are decimal strings, preserving all 64 bits. `displays`, `stats`,
`state` and `permissions` provide current snapshots. Event subscriptions return an
unsubscribe function; state, statistics and display listeners receive an initial
snapshot. Permission values 1 and 2 are viewing and input respectively.

One client has one active session. A normally closed client connection can create
another session; call `client.close()` when finished to release its control
socket, timer, WASM instance and owned storage. A transport/protocol failure
closes the client; create a new client to reconnect. Pending requests are never
silently replayed. A connection or approval has a 60-second deadline.

## Transport and trust

Production pages and servers use HTTPS with trusted certificates. Discovery and
relay URLs cannot downgrade an HTTPS page or HTTPS server to WS. Loopback HTTP
supports local development. First use over other HTTP origins requires an
explicit `serverKey` pin or `onServerTrust` approval. Saved server-key changes
are rejected; verify and replace that pin through an independent trusted path.

By default, IndexedDB stores a random 32-byte identity seed and server/peer public
keys. Passwords are not persisted. Peer keys are committed only after successful
authentication, using an atomic comparison with the originally observed key.
Concurrent tabs cannot silently replace each other's identity or trust decision.

An embedding application can supply `storage: KeyStorage`:

```ts
interface KeyStorage {
  get(key: string): Promise<Uint8Array | undefined>;
  compareAndSet(key: string, expected: Uint8Array | undefined, value: Uint8Array): Promise<boolean>;
}
```

The comparison and write must be one atomic transaction. Preserve records across
calls and return independent byte arrays. Storage keys are scoped by server
origin and peer ID. Browser storage and WASM share the page's security boundary:
scripts running in that origin can access identity material. Typed password/seed
buffers owned by the SDK are cleared where possible; JavaScript strings and
upstream cryptographic internal copies have no complete erasure guarantee.

## Rendering and input

The SDK probes `VideoDecoder.isConfigSupported` before offering VP9, VP8, AV1 or
H.264. It bundles no software codec. Actual formats depend on browser and device
support, as described by the [WebCodecs specification](https://w3c.github.io/webcodecs/).
The decoder uses complete encoded access units, microsecond timestamps and
low-latency configuration. Decoder saturation resets prediction state, drops
dependent frames and requests a fresh keyframe. Decoded frames are promptly
closed. Statistics report total received/decoded/dropped frames and a recent
500-ms decode-rate, bitrate, decode-latency and round-trip sample.

`attach` fits the display into the canvas and maps pointer positions to remote
physical pixels. Input includes pointer buttons, pixel/line wheels, page-qualified
HID keyboard codes, paste and committed IME text. Movement is coalesced per
animation frame; keys and buttons remain ordered. Focus loss, detach, display
changes and shutdown release held input. Ctrl+Alt+Escape leaves the remote
keyboard surface; Tab is delivered remotely. Browser/OS-reserved shortcuts may
never reach a page. Call `detach()` to release DOM input while retaining video.

Remote cursor rendering supports alpha and XOR shapes without baking cursor
trails into the video. Revoked input is blocked in both TypeScript and Rust;
revoked viewing clears retained pictures and decoder state. The host independently
enforces the same grants and releases injected state.

The browser has no UDP traversal or WebTransport path. It requests only viewing,
input and cursor capabilities; file transfer, clipboard synchronization, chat,
audio and hosting are outside this SDK's current surface. Socket and decode
queues are bounded, but browser-native buffering and decoder allocations do not
provide a fixed process-memory or end-to-end latency guarantee.

## Verification

```sh
cargo test -p kd-web --test interop
sh crates/kd-web/test-wasm.sh
pnpm --filter @kubedesk/web-sdk test
just wasm
just ci
KD_E2E_REPORT_DIR=target/browser-e2e sh examples/web-viewer/e2e.sh
```

The WASM test script builds a native responder and runs `wasm-bindgen-test` in
Node. `WASM_BINDGEN_TEST_RUNNER` can select a matching runner. Fixed synthetic
vectors are checked in; regenerate them explicitly with
`cargo run -p kd-web --example native_vectors > crates/kd-web/tests/fixtures/native.json`.
The tests exchange actual Noise, PAKE and encrypted records between Node WASM
and the native responder.

The browser script starts only loopback services: the test server, a synthetic
headless device and Vite. It uses bsk's background Agent Window, confirms the
test device's trust prompt, waits for more than 30 received and decoded frames,
records decoder statistics and two screenshots, checks authenticated closing, then stops the
browser session and child processes. `BSK_BIN` selects the CLI. If `bsk doctor`
does not confirm its extension connection, the script fails with diagnostic
evidence and does not substitute another browser tool.
Use `BSK_INCOGNITO=1` for an isolated Agent Window when BrowserSkill already has
incognito access. The script does not change browser or extension permissions.
