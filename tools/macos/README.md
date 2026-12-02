# macOS packaging

Requires macOS 13+, Xcode, Flutter 3.44+, Rust, a libvpx static archive,
pkg-config, Python 3.12+, and rcodesign. When the installed dav1d has no static
archive, Meson/Ninja build a pinned BSD-licensed upstream release locally.
Set `MESON` to its executable if it is outside PATH. The source SHA-256 is
verified before extraction. Alternatively set `KD_DAV1D_LIB_DIR` and
`KD_DAV1D_INCLUDE_DIR` to an existing static build.
Set `KD_BRAND_FILE` to the channel's brand TOML when packaging for distribution.
Without it, the build uses the development identity from `config/brand.example.toml`
(`KubeDesk Dev`, `com.usekube.kubedesk.dev`). Set `KD_DEVSIGN_CERT` and `KD_DEVSIGN_KEY`
to the fixed certificate and private key PEM paths, outside the checkout.

```sh
KD_BRAND_FILE=/path/to/channel.toml just macos-dmg
```

The command builds the desktop app, embeds the CLI in `Contents/Helpers/` and the independent
`<product> Agent.app` helper in `Contents/Library/LoginItems/`, signs all code
with hardened runtime, audits native dependencies, and writes
`target/macos/<product>-<version>.dmg` with an Applications shortcut.
Both codec libraries are statically linked; no external package-manager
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
`tools/release/README.md`. Installation waits for the app to quit, verifies
the replacement bundle identity/version and code signatures, replaces the
bundle, then restarts it. The installation directory must be writable by the
logged-in user. A previous bundle is retained in the sibling `.app-update.*`
directory for manual recovery. Installer errors are recorded in the update
data directory. The helper is paused before replacement.

Official distribution additionally needs a Developer ID Application identity
and notarization credentials. Run `tools/macos/sign-release.sh --help` for
`KD_RELEASE_IDENTITY` and `KD_NOTARY_PROFILE`. Never place credentials in the
repository. A self-signed development build does not pass Gatekeeper's
public-distribution trust checks.

The self-signed development UI has no Apple Team ID, so its development
signature includes the library-validation exception required to load the
embedded Flutter/Rust libraries. The host helper keeps hardened runtime
without that exception. The official signing script uses the release
entitlements and removes the development exception. Static codec linkage and
the external-library audit apply to both builds.

Run `python3 tools/macos/test-update.py` on macOS to exercise real DMG
replacement, version/signature rejection and rollback. The test uses temporary
signed fixtures and records restart requests without launching a UI.
