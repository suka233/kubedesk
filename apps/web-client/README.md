# Web client

A single-page app that controls a remote device from the browser: enter a device ID and
password (or pick a device from your account), compare the security code on first use, then work
on the remote screen with keyboard, mouse or touch. Built with Vite, React, TanStack Router and
TanStack Query, styled with Tailwind CSS. It depends only on `@kubedesk/web-sdk` (encryption,
transport, WebCodecs decoding, input) and `@kubedesk/api-client` (the optional account sign-in).

## Run it

```sh
pnpm install
pnpm --filter @kubedesk/web-sdk build:wasm     # once, and after Rust changes (needs the Rust toolchain)
pnpm --filter @kubedesk/web-client dev
```

Open <http://127.0.0.1:5173/web/>. The dev server proxies `/api`, `/.well-known/kubedesk` and
`/kd/ws` to `KD_SERVER_ORIGIN` (default `http://127.0.0.1:8080`), so the page and the server share
one origin. To try it against a synthetic device, start a local server and a device that shows a
test pattern:

```sh
cargo run -p kd-server -- --data-dir data/server --http-listen 127.0.0.1:8080 \
  --quic-listen 127.0.0.1:8080 --public-url http://127.0.0.1:8080
cargo run -p kd-cli -- --data-dir data/host serve --server http://127.0.0.1:8080 \
  --id device-one --password 'example password' --approve auto --pattern
```

`node apps/web-client/e2e/dev-stack.mjs` does both on throw-away ports, serving the production
build, and prints the address and test credentials. It needs `kubedesk` and `kubedesk-server`
binaries in `target/debug` (or the directory named by `KD_BIN_DIR`).

## Build

```sh
pnpm --filter @kubedesk/web-client build       # builds the WASM core, type-checks, then bundles
pnpm --filter @kubedesk/web-client build:app   # type-check and bundle only (WASM already built)
```

The bundle is written to `dist/` with base path `/web/`. Serve it from a server's web root as
`<root>/web/` and answer unknown paths below it with `index.html` so reloads and deep links work.

Requirements for the page's host:

- **HTTPS.** Browsers withhold WebCodecs and the crypto APIs from pages served over plain http
  (except `localhost`/`127.0.0.1`). The connect page says so and disables the button instead of
  failing later.
- **WebAssembly in the page policy.** The encryption core is a WebAssembly module, so a
  `Content-Security-Policy` on `/web/` needs `'wasm-unsafe-eval'` in `script-src`. When it is
  missing the connection fails and the error page names the cause.

## Test

```sh
pnpm --filter @kubedesk/web-client test        # component and unit tests (Vitest + Testing Library)
```

The tests replace the SDK with a small fake (`src/test/fakes.ts`), so they need no WASM, server or
browser. A real-browser check against loopback services lives in `e2e/`:

```sh
pnpm --filter @kubedesk/web-client build:app
KD_E2E_REPORT_DIR=target/web-client-e2e node apps/web-client/e2e/run.mjs
```

It starts a throw-away server, a headless pattern device and the production build, drives the
pages with the `bsk` command line in its background window and writes screenshots plus
`results.json` to the report directory. It stops with a diagnostic if `bsk doctor` does not report
a connected extension.

## Using it

- Click the screen to capture the keyboard; **Ctrl+Alt+Esc** releases it. Where the browser has the
  Keyboard Lock API (Chromium), system shortcuts are captured while the screen has focus, most
  completely in full screen.
- The toolbar (it folds away when idle; hover or tap its handle to bring it back) has: connection
  details (path, round trip, frame rate, bitrate, security code), display switcher, quality,
  view only, keyboard capture, Ctrl+Alt+Del, full screen and disconnect. Touch devices also get an
  on-screen keyboard toggle and a scroll mode (drag to scroll).
- The first connection to a device shows its security code; compare it with the one on the device.
  If a known device later presents a different key, a separate warning asks for explicit trust.
- Passwords are held in memory only until the connection starts. Device IDs and names of recent
  devices are kept in local storage; the optional account sign-in keeps its tokens in this tab's
  session storage.

## Layout

- `src/config.ts` – product constants.
- `src/app/` – connection manager (`connection.ts`), account store, services, theme, router.
- `src/features/` – account device picker, security-code dialog, progress and error cards, and
  `session/` (canvas, toolbar, keyboard capture, touch scrolling).
- `src/lib/` – failure mapping (`failures.ts`), browser capability check, formatting, recent devices.
- `src/i18n/` – English and Chinese dictionaries; both must define the same keys.
- `src/ui/` – small shared components; `src/pages/` – connect, session and fallback screens.
- `e2e/` – loopback stack and browser check.
