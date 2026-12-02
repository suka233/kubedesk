# KubeDesk

KubeDesk is a remote desktop workspace with a Rust core, native application entry points, and a browser SDK.

## Repository layout

| Directory | Contents |
| --- | --- |
| `crates/` | Protocol, cryptography, transports, session features, SDKs, and executable entry points |
| `packages/web-sdk/` | TypeScript browser SDK |
| `apps/web-*` | Web application workspace locations |
| `apps/desktop/` | Desktop Flutter application location |
| `config/` | Brand and build-channel configuration template |
| `docs/` | Public architecture documentation |
| `.github/workflows/` | Continuous integration workflows |

The Rust crates currently contain documented library entry points and executables that print their version. The browser SDK exports a `VERSION` constant. Application directories are reserved workspace locations.

## Session recording

The desktop session toolbar and the [CLI recording commands](crates/kd-cli/README.md#assistance-commands)
save recordings you can open in a media player. Sessions using VP8, VP9 or AV1
produce WebM files. Sessions using H.264 or H.265 produce fragmented MP4 files.
The recorded video and authorized remote Opus audio retain their original
compression. The recorder reports the file path with the actual extension.

## Development

Install Rust with rustup, Node.js 24, pnpm 11.15.0, just 1.59.0, and cargo-deny 0.20.2. The Rust toolchain file selects Rust 1.94.1 and installs rustfmt, clippy, and the Windows and WebAssembly targets.

Run all local checks from the repository root:

```sh
just ci
```

This checks Rust formatting, Clippy, tests, dependency advisories and licenses, and TypeScript linting, types, tests, and production dependency licenses. TypeScript dependencies are installed from `pnpm-lock.yaml`. Flutter analysis and tests run when `apps/desktop/pubspec.yaml` exists and require the Flutter SDK.

```sh
cargo build --workspace
just wasm
cargo run -p kd-cli
```

`just build-windows` requires cargo-xwin and builds for `x86_64-pc-windows-msvc`. Run `just --list` to see the available commands.

See [Architecture](docs/architecture.md) for module responsibilities and [Contributing](CONTRIBUTING.md) for the contribution workflow.

## License

KubeDesk uses two licenses:

- The server ([`crates/kd-server`](crates/kd-server)) and the server administration console ([`apps/web-admin`](apps/web-admin)) are licensed under the [GNU Affero General Public License v3.0 only](crates/kd-server/LICENSE).
- Everything else, including the desktop, mobile, and web clients, the SDKs, and the protocol crates, is licensed under the [Apache License, Version 2.0](LICENSE).

A directory with its own `LICENSE` file is covered by that license. All other files are covered by the root [`LICENSE`](LICENSE). Apache-licensed components do not depend on the AGPL-licensed components outside of tests; `just license-boundary` checks this.

The KubeDesk name and logo are not covered by either license; see [Trademarks](TRADEMARKS.md). Contributions require the [Contributor License Agreement](CLA.md).
