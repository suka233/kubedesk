# KubeDesk

**English** | [简体中文](README.zh-CN.md)

KubeDesk (积木远程 in Chinese) is an open-source remote desktop with end-to-end encryption. Control other computers, let others control yours, and run the server yourself.

> **New in 0.4.0: leave your desk and carry on from your phone.** An Android phone can open a single app of a Mac, take over a session that is still open on another computer, and stay connected to several computers and switch between them. Leave to answer a message, and the session comes back by itself. See [Control from your phone](#control-from-your-phone).

![One Mac app on the phone: a Mac on the left and a phone on the right. With the whole desktop on the phone the text is tiny; after Notes is picked from the app list, its window moves to a screen on the Mac that nobody sees and fills the phone. When the keyboard comes up, the picture moves up with it, and the line being typed stays in sight.](docs/media/phone-app-short.en.webp)

An illustrated demo, not a screen recording.

<!-- Badges: add the CI, release and license badges here once the repository is public. -->

![Match window size: turn it on in the session's display menu, then resize your window; once you stop, the controlled Mac's screen follows to the same size, with no black bars.](docs/media/match-window-compare.en.webp)

[![The KubeDesk promo film, a one-minute video (1:04, with music). Select the cover to watch it on the website.](docs/media/promo-poster.en.webp)](https://desk.usekube.com/en/#promo)

[Website and downloads](https://desk.usekube.com/en/) · [Documentation](https://desk.usekube.com/en/docs/) · [Self-hosting guide](https://desk.usekube.com/en/docs/self-hosting/)

## Highlights

### Nearby devices

**One keyboard and mouse for several computers.** Put up to four computers in a group and arrange their screens the way they stand on your desk. Move the pointer over an edge and it carries on at the computer next to it, and the keyboard goes along; move it back and both are yours again. Only the keyboard and mouse travel, not the picture, so the computers need a direct connection, on the same network. Windows PCs and Macs can hand over their keyboard and mouse; a Linux computer can only receive them for now. A Mac asks for the Accessibility permission, and for Input Monitoring before it hands over its own.

![Keyboard and mouse sharing: a Windows PC and a Mac side by side with one keyboard and mouse. The pointer leaves the right edge of the Windows screen and comes in on the Mac, text typed on the keyboard appears in a note on the Mac, and the pointer goes back.](docs/media/kvm-short.en.webp)

**A tablet or phone as a second screen.** A Windows PC or a Mac can use an Android tablet or phone, or another computer running KubeDesk, as an extra screen on any side. Drag a window across the edge and work with it there: tap to click, drag, and scroll with two fingers. A Mac needs macOS 14 or later and has to allow virtual displays under Settings › Host security. A Windows PC needs the KubeDesk virtual display driver, which you install from the app the first time you use this. The installation creates a certificate on that computer to sign the driver, deletes its private key right away, and removes the certificate again when you remove the driver.

![A tablet as a second screen: the tablet shows its cast code, the Mac adds it as a screen to the right, a window is dragged across the edge onto the tablet and scrolled there with two fingers.](docs/media/second-screen-short.en.webp)

**Cast to a screen nearby.** On the device that should show your screen, turn on Receive casts: it shows a 6-digit code and a QR code. On your computer, pick that device under Nearby devices, choose a screen or a single window, and enter the code. The other device goes full screen and can only watch, unless you allow control. Devices on your account and devices you allowed before can be set to cast without a code.

![Casting: a laptop picks the meeting room display among nearby devices, chooses a window and enters the code shown there; the display goes full screen and follows when a slide is turned.](docs/media/cast-short.en.webp)

### Remote apps (preview)

On Windows or on a Mac, use an app of another Mac as a window of your own, like Windows RemoteApp but for the apps of a Mac, such as WeChat, a browser or Claude Code signed in on that Mac. Each window opens on your desktop, so you can move it, resize it and put it next to your other windows, and the Mac's own screen stays as it was. The controlled computer must be a Mac (macOS 14 or later), and it has to allow virtual displays first, under Settings › Host security.

It works from an Android phone too, where one app fills the whole screen; see [Control from your phone](#control-from-your-phone). On a computer, the control at the top of the window can [shrink to a thin bar](https://desk.usekube.com/en/#remote-app-bar) that leaves the title visible.

![Remote apps: a Windows PC on the left and the Mac it controls on the right. A browser is opened as a second remote app, and its window appears on Windows next to the Notes window, while on the Mac both apps sit on hidden stage screens that are not on its own display.](docs/media/remote-app-short.en.webp)

### Match window size (controlled Mac, experimental)

When you control a Mac, you no longer have to look at black bars: turn on "Match window size" in the display menu of the session toolbar, drag the window to a new size, and once you stop, the remote screen follows to the same size.

The controlled Mac gets a virtual screen as large as your window. The windows on its own screen move onto it first, and are put back when it ends or you disconnect. It works only for a controlled Mac (macOS 14 or later) and is experimental: the controlled Mac has to allow it first, under Settings › Host security (off by default), and grant the Accessibility permission. While it is in use, that Mac shows a notice all the time, and it can be ended at any moment.

![With window matching turned on, the black bars around the remote picture disappear; a close-up of the window corner shows the remote screen meeting the window edge exactly.](docs/media/match-window-short.en.webp)

### Off-network admin access needs your phone

When you open a server's admin console from outside the network, the page shows only a QR code, with no password sign-in. Scan it with the KubeDesk phone app, signed in as an administrator. The phone shows the IP address and browser that asked, and warns that if you approve, this browser can manage the whole server for 30 minutes. You confirm twice, and then the browser enters the console. The code is valid for two minutes and works once, and after 30 minutes a new scan is needed.

"Outside the network" means outside the server's allowed list, which by default is the server itself and the usual private networks. The approving phone has to be signed in as an administrator, either on your private network or with two-step verification. The server program does this by itself, so a server you host yourself works the same way; see "Admin console" in the self-hosting guide.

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

The next four are new in 0.4.0, and need that version on both the phone and the computer.

**Open just one Mac app (preview).** Choose "Open app" in the Mac's menu on the home page, or "Apps" in the session toolbar. The app is laid out to fit the phone and fills its screen, as in the animation at the top of this page. Turn the phone sideways and the app gets wider; while you type, the picture follows the cursor, so the keyboard never covers it. The Mac needs the same things as for remote apps above.

**Take over a session that is open elsewhere.** If another computer is using a remote app or window matching, the phone tells you who it is as soon as it connects. Press "Take over" and they are disconnected and it is yours; choose "Use together" to leave them connected. You need to connect with the computer's fixed password, or be signed in on the phone to the account that owns it (the server needs 0.4.0 too), and have keyboard and mouse permission.

![Taking over: the front desk computer at the office still has Notes from the Mac at home open. The phone connects to that Mac and sees that the front desk computer is using it; after Notes is picked in the app list and "Take over and open" is confirmed, the front desk computer shows that its session has ended, and Notes opens on the phone.](docs/media/takeover-short.en.webp)

**Stay connected to several computers.** A phone can be connected to up to 4 computers at once. Press "Switch session" in the session toolbar to change to another one, or hold it to go straight back to the previous one. The ones you are not looking at pause picture and sound, and going back to the home page does not disconnect them.

![Switching: one phone held sideways is connected to a MacBook, a front desk computer and a server. The phone shows a to-do list on the Mac; the front desk computer is picked under "Switch session" and a delivery is checked in there, and back on the Mac the to-do list is just as it was left.](docs/media/phone-switch-short.en.webp)

The two clips above are illustrated demos, not screen recordings.

**Leave and come back.** If the connection drops while the phone is in another app, come back to KubeDesk within 10 minutes and it reconnects by itself, with no password to type. It works only for the same phone and once for each lost connection, and not if the other side disconnected you. [Watch the demo on the website](https://desk.usekube.com/en/#phone-resume).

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
- **Remote desktop:** multiple monitors, tiled in one window or one window per monitor. Tabs and windows; on Windows, the title bar and the tab bar are one row. Clipboard sync for text, images and files, and file transfer. Remote audio. Privacy mode on Windows, which blacks out the local screen of the controlled computer. Session recording, from the session toolbar or the [command line](crates/kd-cli/README.md#assistance-commands), saves files an ordinary player can open: WebM for VP8, VP9 and AV1, fragmented MP4 for H.264 and H.265, with the video and any remote audio kept in their original compression. Automatic reconnect after lock, sign-out and restart. Remote terminal, port forwarding and remote wake.
- **The system's Remote Desktop:** from Windows or a Mac, open a Windows computer under My devices with the system's own Remote Desktop. The connection runs through KubeDesk's encrypted channel, so that computer needs no public address. It has to have Remote Desktop on, and an administrator has to turn on Policies › Permissions › Port forwarding in the admin console first, which is off by default; a Mac also needs Windows App from Microsoft. [Watch the demo on the website](https://desk.usekube.com/en/#desktop-rdp).
- **A thin bar for remote apps:** the island at the top of a remote app window can become a thin bar. Point at it to expand it; its colour and shape change on a poor connection. Choose it under Settings › Remote apps.
- **A sign that you are being controlled:** for as long as someone is connected to this computer, the tab bar says "Being controlled". Click it to see who it is and for how long, and to disconnect them.
- **Controlling a Mac (experimental):** add a virtual display on the controlled Mac and switch to it. The controlled Mac has to allow it first; see "Match window size" above.
- **Agent interface (optional):** a computer can choose to let AI agents operate it, over the MCP protocol. The agent pauses automatically when a person takes over.

## Platform support

| Platform | Control other computers | Be controlled |
| --- | --- | --- |
| Windows | Desktop app; remote apps of a Mac (preview) | Desktop app |
| macOS (Apple silicon and Intel) | Desktop app; remote apps of another Mac (preview) | Desktop app; virtual displays and window matching are experimental, remote apps are a preview |
| Android | App; a single app of a Mac (preview) | Experimental |
| iOS | Coming soon | No |
| Linux desktop app (x86_64, arm64) | Desktop app, on X11 and Wayland desktops | GNOME Wayland (through the desktop's remote desktop permission) and X11 desktops; background service with the `.deb` |
| Linux command line | Command line | X11 desktops, and the command line |
| Browser | Web controller, nothing to install | No |

## Download

Get the installers for Windows, macOS, Android and Linux from the [download page](https://desk.usekube.com/en/download/) on the website. Check the SHA-256 value shown there before you install.

If you use desktop version 0.1.0, install 0.1.1 manually to enable automatic update checks.

<!-- GitHub Releases: link the release page here once the first release is published. -->

### Linux desktop app

Download one of these from the [GitHub Releases](https://github.com/suka233/kubedesk/releases) page, where `<version>` is the release number. Each comes for two CPU architectures, `x86_64` (Intel, AMD) and `aarch64` (arm64); run `uname -m` if you are not sure:

- `KubeDesk-<version>-linux-x86_64.deb` and `KubeDesk-<version>-linux-aarch64.deb`: for Debian, Ubuntu and derivatives, with the background service
- `KubeDesk-<version>-linux-x86_64.AppImage` and `KubeDesk-<version>-linux-aarch64.AppImage`: for other distributions, the app only

Check the SHA-256 value against `SHA256SUMS.txt` in the same release, then install (on arm64, use `aarch64` in the file name):

```bash
# .deb package
sudo apt install ./KubeDesk-<version>-linux-x86_64.deb

# AppImage: make it executable, then run it
chmod +x KubeDesk-<version>-linux-x86_64.AppImage
./KubeDesk-<version>-linux-x86_64.AppImage
```

It runs on Ubuntu 22.04 or later, deepin 25, and other recent distributions (glibc 2.35 or newer).

- **Control other computers:** works on X11 and Wayland desktops.
- **Be controlled:** GNOME Wayland goes through the desktop's remote desktop permission. The first time someone connects, GNOME shows a "Remote Desktop" box: allow remote interaction and click "Share", and it does not ask again. X11 desktops such as deepin work directly.
- **Background service (`.deb` only):** it starts with the computer and accepts connections while the app is closed. With a fixed password it supports unattended access, and you can connect and sign in at an X11 login screen. The AppImage has no service, so others can connect only while the app is open.
- **Login screen and lock screen (experimental, off by default):** a setting turns on capture through DRM for the Wayland login screen and the GNOME lock screen.
- **Known limits:** on GNOME Wayland, characters missing from the current keyboard layout, such as Chinese, cannot be typed; there is no sound at the login screen.
- **Updates:** the Linux app does not install updates itself. When a new version is out, it tells you and opens the download page in your browser; install the new package the same way as the first one.

The Linux command line is a separate program, `kubedesk`; see the [command line README](crates/kd-cli/README.md).

## Self-host a server

### Quick deployment

Use a Linux server with Docker and Docker Compose. Open `443/tcp` and `443/udp`. Download the two files into an empty directory.

```bash
curl -fLO https://raw.githubusercontent.com/suka233/kubedesk/main/deploy/docker/compose.yaml
curl -fL https://raw.githubusercontent.com/suka233/kubedesk/main/deploy/docker/.env.example -o .env
```

Open the configuration with `vi .env`. Set `KUBEDESK_PUBLIC_URL` to your HTTPS address and `KUBEDESK_ADMIN_EMAIL` to your administrator email. The email can be up to 64 bytes.

- **Domain.** Use an address such as `https://example.com`. Point the domain at your server and set `KUBEDESK_TLS_MODE=acme`. Public TCP 443 must reach KubeDesk directly so it can obtain and renew the certificate.
- **IP only.** Use an address such as `https://192.0.2.10` and keep `self-signed`. The server generates and renews its certificate.

Run these commands in a private terminal. Compose pulls the appropriate image for your architecture from GHCR.

```bash
docker compose up -d
docker compose exec -T server sh -ec 'kubedesk-server --data-dir /data --public-url "$KUBEDESK_PUBLIC_URL" admin create --username "$KUBEDESK_ADMIN_EMAIL" --generate-password'
```

Save the administrator email and password shown in the output. Open the one-time link to sign in to the admin console. The link is valid for one use within 15 minutes. With a domain, wait for the certificate to be issued before opening it. With a self-signed certificate, the browser shows a warning. Check that the address belongs to your server, then choose to continue.

KubeDesk apps and CLI versions 0.1.2 and later use the server identity to trust its self-signed certificate without a certificate import. On the first connection, get the server fingerprint with `docker compose exec -T server kubedesk-server --data-dir /data key show` and compare it with the client's prompt before accepting.

To select a specific image release, set `KUBEDESK_VERSION` in `.env`, for example to `0.1.2`.

### Use an existing certificate

Pull the image first. For a source build, see the full self-hosting guide linked below.

```bash
IMAGE=ghcr.io/suka233/kubedesk-server:latest
docker pull "$IMAGE"
```

**Create the administrator.** Set your address and email in `SERVER_HOST` and `ADMIN_EMAIL`. Leave `UDP_PORT` empty for TCP only. Check that the volume name is unused with `docker volume inspect "$DATA_VOLUME"`, then initialize the new volume in a private terminal.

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

When you see `Administrator created`, run `printf 'Save this administrator password: %s\n' "$ADMIN_PASSWORD" >/dev/tty` in the private terminal, save the password, and run `unset ADMIN_PASSWORD`.

**Start with your certificate.** Set `CERT_DIR` to the absolute directory with `fullchain.pem` and `private-key.pem`. The container's UID and GID `65532` must be able to read both. Start the server after the read check passes.

```bash
CERT_DIR=/path/to/certs
```

```bash
docker run --rm --pull never --network none \
  --mount "type=bind,source=$CERT_DIR,target=/certs,readonly" \
  --entrypoint sh "$IMAGE" -ec \
  'test -r /certs/fullchain.pem && test -r /certs/private-key.pem && echo "TLS files readable"'
```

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

Generate a one-time sign-in link in the private terminal and open it in your browser.

```bash
docker exec "$CONTAINER" kubedesk-server --data-dir /data --public-url "$PUBLIC_URL" \
  admin login-link --username "$ADMIN_EMAIL"
```

To delegate deployment, copy this instruction to your agent.

> Deploy and verify KubeDesk on my server by following [https://raw.githubusercontent.com/suka233/kubedesk/main/docs/deploy-with-an-agent.md](https://raw.githubusercontent.com/suka233/kubedesk/main/docs/deploy-with-an-agent.md) and ask me for the required deployment details before making changes.

The [self-hosting guide](https://desk.usekube.com/en/docs/self-hosting/) covers reverse proxies, self-signed certificates, client setup, backups and upgrades. See the [server README](crates/kd-server/README.md) for server options. The [Compose example](deploy/docker/compose.example.yaml) is for trying the server over plain HTTP.

## Build from source

### Repository layout

| Directory | Contents |
| --- | --- |
| `crates/` | Rust core: protocol, cryptography, transports, session features, SDKs, the server (`kd-server`), the command line (`kd-cli`) and the native bridge for the apps (`kd-flutter`) |
| `apps/desktop/` | Flutter desktop app for macOS, Windows and Linux |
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

## Acknowledgements

Thanks to the [LINUX DO](https://linux.do/) community.

## License

KubeDesk uses two licenses:

- The server ([`crates/kd-server`](crates/kd-server)) and the server administration console ([`apps/web-admin`](apps/web-admin)) are licensed under the [GNU Affero General Public License v3.0 only](crates/kd-server/LICENSE).
- Everything else, including the desktop, mobile, and web clients, the SDKs, and the protocol crates, is licensed under the [Apache License, Version 2.0](LICENSE).

A directory with its own `LICENSE` file is covered by that license. All other files are covered by the root [`LICENSE`](LICENSE). Apache-licensed components do not depend on the AGPL-licensed components outside of tests; `just license-boundary` checks this.

The KubeDesk name and logo are not covered by either license; see [Trademarks](TRADEMARKS.md). Contributions require the [Contributor License Agreement](CLA.md).
