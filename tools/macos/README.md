# macOS packaging

Requires macOS 13+, Xcode, a Flutter SDK with macOS Intel support (tested with
3.44.6), Rust, NASM, CMake, Meson, Ninja, Python 3.12+, and rcodesign. Install the Rust
targets you want to package: `rustup target add aarch64-apple-darwin x86_64-apple-darwin`.
The build verifies the SHA-256 of pinned libvpx, dav1d, and Opus sources before extraction
and keeps the static archives separate by architecture under `macos-deps/` in
the Cargo target directory. Set `MESON` if it is outside `PATH`. To supply your
own archives, set both `KD_VPX_LIB_DIR` and `KD_VPX_INCLUDE_DIR` (or the matching
`KD_DAV1D_*` pair). For Opus set `KD_OPUS_LIB_DIR`. These static builds must
support all requested architectures and target macOS 13.0 or earlier.
Set `KD_BRAND_FILE` to the channel's brand TOML when packaging for distribution.
Without it, the build uses the development identity from `config/brand.example.toml`
(`KubeDesk Dev`, `com.usekube.kubedesk.dev`). Set `KD_DEVSIGN_CERT` and `KD_DEVSIGN_KEY`
to the fixed certificate and private key PEM paths, outside the checkout.

```sh
KD_BRAND_FILE=/path/to/channel.toml just macos-dmg
```

By default the disk image includes an app for both Apple silicon (`arm64`) and
Intel (`x86_64`). Both require macOS 13.0 or later. Use `ARCHS=arm64 just macos-dmg`
or `ARCHS=x86_64 just macos-dmg` for a single-architecture image; its filename
includes `-arm64` or `-x86_64` before `.dmg`.

The command builds the desktop app, embeds the CLI in `Contents/Helpers/` and the independent
`<product> Agent.app` helper in `Contents/Library/LoginItems/`, checks the architectures
and native dependencies of all bundled Mach-O files, signs all code with hardened
runtime, and writes `<product>-<version>.dmg` with an Applications shortcut and
`<product>-<version>-app.zip` to `$CARGO_TARGET_DIR/macos/` (defaults to
`target/macos/`). The ZIP contains the signed app.
The codec libraries are statically linked; no external package-manager
dynamic library is embedded or referenced. The generated Xcode brand overrides
are removed when `flutter build macos` exits, before signing and disk image
creation. Use the same brand file for each rebuild of a channel.

For a development build, run `flutter build macos --debug` in `apps/desktop`
with `KD_BRAND_FILE` unset. It creates `build/macos/Build/Products/Debug/KubeDesk Dev.app`.
Grant screen recording and accessibility permissions to the development app
separately in System Settings.

Copy the app from the DMG to a writable Applications directory before use.
The permission guide checks the helper's screen-recording and accessibility
grants. Authorize `<product> Agent` in System Settings. Without accessibility,
sharing remains view-only. System permission changes may require restarting
the helper or application.

In Settings, configure a separate unattended-service password and enable
launch at login. The helper has its own device identity, displayed in the
service section. It continues serving after the desktop app exits. It accepts
authenticated view/input/chat sessions only; a server policy that requires
human approval causes unattended requests to be rejected.
The service requires a confirmed server pin and a saved password verifier;
the plaintext password is never stored. The service runs as the logged-in user.
Use **Uninstall host service** to disable it and unregister the SMAppService
login item. User identity/configuration and system privacy grants are retained.

Updates use the embedded public key and signed channel described in
`tools/release/README.md`. The updater prepares the ZIP beside the installed
app and checks that the replacement satisfies the installed app's designated
code-signing requirement. When the app quits, the updater exchanges the bundles
atomically. A failed restart restores and reopens the previous bundle. The
installation directory must be writable by the logged-in user. The embedded
login item moves with the app, and installation results are recorded in the
update data directory.

Official distribution additionally needs a Developer ID Application identity
and notarization credentials. Set `KD_RELEASE_IDENTITY` and `KD_NOTARY_PROFILE`
before running `just macos-dmg` to package the notarized, stapled app.
Run `tools/macos/sign-release.sh --help` for the credential setup.

The self-signed development UI has no Apple Team ID, so its development
signature includes the library-validation exception required to load the
embedded Flutter/Rust libraries. The host helper keeps hardened runtime
without that exception. The official signing script uses the release
entitlements and removes the development exception. Static codec linkage and
the external-library audit apply to both builds.

Run `python3 tools/macos/test-update.py` on macOS to exercise real DMG
replacement, version/signature rejection and rollback. The test uses temporary
signed fixtures and records restart requests without launching a UI.
