# KubeDesk

**English** | [简体中文](README.zh-CN.md)

KubeDesk (积木远程 in Chinese) is an open-source remote desktop with end-to-end encryption. Control other computers, let others control yours, and run the server yourself.

<!-- Badges: add the CI, release and license badges here once the repository is public. -->

![KubeDesk connecting to a computer: an ID is entered, the other side allows the request, and the remote desktop opens.](docs/media/hero-short.en.gif)

[![The KubeDesk promo film, a one-minute video (1:04, with music). Select the cover to watch it on the website.](docs/media/promo-poster.en.webp)](https://desk.usekube.com/en/#promo)

[Website and downloads](https://desk.usekube.com/en/) · [Documentation](https://desk.usekube.com/en/docs/) · [Self-hosting guide](https://desk.usekube.com/en/docs/self-hosting/)

## Highlights

### Match window size (controlled Mac, experimental)

When you control a Mac, you no longer have to look at black bars: turn on "Match window size" in the display menu of the session toolbar, drag the window to a new size, and once you stop, the remote screen follows to the same size.

The controlled Mac gets a virtual screen as large as your window. The windows on its own screen move onto it first, and are put back when it ends or you disconnect. It works only for a controlled Mac (macOS 14 or later) and is experimental: the controlled Mac has to allow it first, under Settings › Host security (off by default), and grant the Accessibility permission. While it is in use, that Mac shows a notice all the time, and it can be ended at any moment.

![With window matching turned on, the black bars around the remote picture disappear; a close-up of the window corner shows the remote screen meeting the window edge exactly.](docs/media/match-window-short.en.webp)

### Off-network admin access needs your phone

When you open a server's admin console from outside the network, the page shows only a QR code, with no password sign-in. Scan it with the KubeDesk phone app, signed in as an administrator. The phone shows the IP address and browser that asked, and warns that if you approve, this browser can manage the whole server for 30 minutes. You confirm twice, and then the browser enters the console. The code is valid for two minutes and works once, and after 30 minutes a new scan is needed.

"Outside the network" means outside the server's allowed list, which by default is the server itself and the usual private networks. The approving phone has to be signed in as an administrator, either on your private network or with two-step verification. The server program does this by itself, so a server you host yourself works the same way; see "Administrator sign-in" in the self-hosting guide.

![Opened from outside the network, the admin console shows only a QR code; the phone app scans it, shows the requesting IP and browser, and the browser gets in only after approval.](docs/media/admin-qr-short.en.webp)

### Several people, one computer

Several people can connect to the same computer at once. Everyone has an avatar and a pointer in their own colour. Only one person drives at a time, and control can be handed over at any moment. Annotations, group chat and voice calls are shared.

![A second person joins a remote desktop session, asks for control and draws an annotation. Each person has a pointer in their own colour.](docs/media/collaboration-short.en.webp)

### End-to-end encrypted

The server and relays only forward encrypted data and cannot see what is on the screen. Every device has its own identity key, and you are warned when a peer's key changes. The desktop apps, the phone app and the browser controller all use the same encryption.

![The KubeDesk desktop app, phone app and web controller side by side.](docs/media/platforms.en.png)

### A warning before the first connection

When a device that has never connected before asks for control, the controlled computer shows a scam warning first, and "Allow" stays locked for 5 seconds. Control also needs a one-time password, a fixed password, or confirmation on the computer, and each permission can be switched on or off, or limited to "view only".

![The scam warning dialog: the Allow button counts down from 5 seconds before it can be clicked.](docs/media/scam-warning.en.gif)

### Control from your phone

The phone app controls your computers with a trackpad mode or a direct-touch mode, and two fingers move the picture. A workspace view shows a single window and zooms in on it.

![The phone app controlling a computer: trackpad mode, direct touch and the workspace view.](docs/media/mobile-touch.en.gif)

**A scroll bar made for thumbs.** In trackpad mode, dragging one finger across the picture only moves the cursor, so the page stays put. Scrolling starts only on the bar along the right edge: flick it and the page glides on, in the window under the cursor. The arrows at each end nudge it a little with a tap, and keep it scrolling, faster and faster, while held.

![A phone held sideways controlling a computer: dragging one finger over the picture only moves the cursor; a flick on the scroll bar at the right edge sends a long document gliding through several screens; tapping the down arrow nudges it a little, and holding it keeps it scrolling.](docs/media/mobile-scrollbar-short.en.webp)

### Host it yourself

The server is one program, or one Docker image. It includes connection, relay, API, the admin console and the web controller, and clients only need one address. The admin console manages and approves devices, shows and ends sessions, sets policies, keeps an audit log and configures webhooks.

![The device list of the server admin console, with one device waiting for approval.](docs/media/admin-console.en.png)

## See it run for real

This is a real recording, not an interface mock-up. On the left is the web controller running in a browser; on the right is the controlled computer's own screen. Both were recorded at the same time and placed side by side. The device name, ID and desktop content are made-up demo data.

![A real recording: the web controller on the left and the controlled computer's own screen on the right. A window is opened, text is typed and the window is dragged, and the right side follows.](docs/media/remote-live.en.gif)

## More features

- **Connection:** picks a LAN connection, a hole-punched direct connection or a relay automatically. LAN discovery finds computers on your local network. QUIC is the default, with WebSocket as the fallback.
- **Remote desktop:** multiple monitors, tiled in one window or one window per monitor. Tabs and windows. Clipboard sync for text, images and files, and file transfer. Remote audio. Privacy mode on Windows, which blacks out the local screen of the controlled computer. Session recording, from the session toolbar or the [command line](crates/kd-cli/README.md#assistance-commands), saves files an ordinary player can open: WebM for VP8, VP9 and AV1, fragmented MP4 for H.264 and H.265, with the video and any remote audio kept in their original compression. Automatic reconnect after lock, sign-out and restart. Remote terminal, port forwarding and remote wake.
- **Controlling a Mac (experimental):** add a virtual display on the controlled Mac and switch to it. The controlled Mac has to allow it first; see "Match window size" above.
- **Agent interface (optional):** a computer can choose to let AI agents operate it, over the MCP protocol. The agent pauses automatically when a person takes over.

## Platform support

| Platform | Control other computers | Be controlled |
| --- | --- | --- |
| Windows | Desktop app | Desktop app |
| macOS (Apple silicon) | Desktop app | Desktop app; virtual displays and window matching are experimental |
| Android | App | Experimental |
| iOS | Coming soon | No |
| Linux | Command line | X11 desktops, and the command line |
| Browser | Web controller, nothing to install | No |

## Download

Get the installers for Windows, macOS and Android from the [download page](https://desk.usekube.com/en/download/) on the website. Check the SHA-256 value shown there before you install.

<!-- GitHub Releases: link the release page here once the first release is published. -->

## Self-host a server

You need a Linux server with Docker, a domain name that points to it with a TLS certificate (`fullchain.pem` and `private-key.pem`), and ports 443/tcp and 443/udp open. From the root of this repository, build the image, then start it:

```sh
docker build --platform linux/amd64 -f deploy/docker/Dockerfile -t kubedesk-server:latest .
```

```sh
docker run -d --name kubedesk-server --restart unless-stopped \
  --cap-drop ALL --security-opt no-new-privileges:true \
  -p 443:8080/tcp -p 443:8080/udp \
  -v kubedesk-data:/data -v /path/to/certs:/certs:ro \
  -e KD_BOOTSTRAP_ADMIN='admin:replace-with-a-long-password' \
  kubedesk-server:latest \
  --data-dir /data --http-listen 0.0.0.0:8080 --web-root /opt/web \
  --public-url https://example.com --public-quic-address example.com:443 \
  --tls-cert /certs/fullchain.pem --tls-key /certs/private-key.pem
```

Replace `example.com` with your domain, `/path/to/certs` with the folder that holds your certificate, and the administrator password with a long one. `KD_BOOTSTRAP_ADMIN` creates the administrator only when the default tenant has no users yet; to remove the variable later, recreate the container without that line (the data volume keeps your accounts).

If the certificate is self-signed, every client has to trust it first, or it is refused before the server's fingerprint can be shown. Check with `curl --cacert`, then import the same certificate into the client computer's system trust store (the guide shows the steps for Debian-based Linux):

```sh
curl -fsS --cacert /path/to/certs/fullchain.pem https://example.com/healthz
curl -fsS --cacert /path/to/certs/fullchain.pem https://example.com/.well-known/kubedesk
```

Then enter `example.com` as the server address in the app, compare the fingerprint it shows with the one printed by `docker exec kubedesk-server kubedesk-server --data-dir /data key show`, and continue.

`deploy/docker/compose.example.yaml` is a Compose example for trying the server out. It serves plain HTTP and creates no administrator unless you set `KD_BOOTSTRAP_ADMIN`; for HTTPS, use the command above or the guide.

The [self-hosting guide](https://desk.usekube.com/en/docs/self-hosting/) covers running behind a reverse proxy, the admin console and its sign-in options, backups and upgrading from a local image. The server's own options are documented in [`crates/kd-server`](crates/kd-server/README.md).

## Build from source

### Repository layout

| Directory | Contents |
| --- | --- |
| `crates/` | Rust core: protocol, cryptography, transports, session features, SDKs, the server (`kd-server`), the command line (`kd-cli`) and the native bridge for the apps (`kd-flutter`) |
| `apps/desktop/` | Flutter desktop app for macOS and Windows |
| `apps/mobile/` | Flutter app for Android and iOS |
| `apps/web-client/` | Browser controller |
| `apps/web-admin/` | Server admin console |
| `flutter_packages/` | Shared Flutter packages: the bridge to the Rust core, texture rendering and the UI kit |
| `packages/` | TypeScript browser SDK (`web-sdk`) and API client |
| `config/` | Brand and build-channel configuration template |
| `deploy/` | Docker image and Compose example for the server, Windows installer |
| `docs/` | Architecture and API documentation |
| `tools/` | Development tools: demo media, release, network simulation, Linux and macOS helpers |
| `examples/` | SDK examples |

### Toolchain

Install Rust with rustup, Node.js 24, pnpm 11.15.0, just 1.59.0 and cargo-deny 0.20.2. The Rust toolchain file selects Rust 1.94.1 and installs rustfmt, Clippy, and the Windows and WebAssembly targets. The Flutter apps need the Flutter SDK (3.44.x) and, for native builds, Cargo, pkg-config, libvpx and dav1d; see [`apps/desktop`](apps/desktop/README.md) and [`apps/mobile`](apps/mobile/README.md) for the platform details.

Run all local checks from the repository root:

```sh
just ci
```

This checks Rust formatting, Clippy, tests, dependency advisories and licenses, the boundary between the two licenses, TypeScript linting, types, tests and production dependency licenses, and Flutter analysis and tests. TypeScript dependencies are installed from `pnpm-lock.yaml`.

### Build and run

```sh
cargo build --workspace
cargo run -p kd-server -- --data-dir data --http-listen 127.0.0.1:8080 --public-url http://127.0.0.1:8080
cargo run -p kd-cli --bin kubedesk -- --help
just wasm
```

Run an app from its directory, for example `cd apps/desktop && flutter run -d macos`, `flutter run -d windows` or, in `apps/mobile`, `flutter run -d <device>`. `just build-windows` cross-compiles for `x86_64-pc-windows-msvc` and requires cargo-xwin. Run `just --list` to see all commands.

The screenshots and recordings above are generated from the apps by the tools in [`tools/media`](tools/media/README.md).

See [Architecture](docs/architecture.md) for module responsibilities and [Contributing](CONTRIBUTING.md) for the contribution workflow.

## License

KubeDesk uses two licenses:

- The server ([`crates/kd-server`](crates/kd-server)) and the server administration console ([`apps/web-admin`](apps/web-admin)) are licensed under the [GNU Affero General Public License v3.0 only](crates/kd-server/LICENSE).
- Everything else, including the desktop, mobile, and web clients, the SDKs, and the protocol crates, is licensed under the [Apache License, Version 2.0](LICENSE).

A directory with its own `LICENSE` file is covered by that license. All other files are covered by the root [`LICENSE`](LICENSE). Apache-licensed components do not depend on the AGPL-licensed components outside of tests; `just license-boundary` checks this.

The KubeDesk name and logo are not covered by either license; see [Trademarks](TRADEMARKS.md). Contributions require the [Contributor License Agreement](CLA.md).
