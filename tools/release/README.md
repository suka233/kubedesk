# Signed update channels

Add `update_channel_url` (the complete HTTPS URL of `channel.json`) and
`update_public_key` (base64 Ed25519 public key, 32 bytes) to `KD_BRAND_FILE`.
An empty URL or key disables updates. The same brand file configures the Rust
libraries, desktop identity, helper and installers. Never distribute a private key.

The JSON format is:

```json
{
  "version": "0.2.0",
  "released_at": "2026-01-01T00:00:00Z",
  "notes": "Release notes",
  "platforms": {
    "macos-aarch64": {
      "url": "https://example.com/releases/KubeDesk-0.2.0.dmg",
      "size": 123456,
      "sha256": "replace with the 64 hexadecimal SHA-256 characters"
    },
    "macos-aarch64-zip": {
      "url": "https://example.com/releases/KubeDesk-0.2.0-app.zip",
      "size": 123457,
      "sha256": "replace with the 64 hexadecimal SHA-256 characters"
    },
    "windows-x86_64": {
      "url": "https://example.com/releases/KubeDesk-0.2.0-setup.exe",
      "size": 123456,
      "sha256": "replace with the 64 hexadecimal SHA-256 characters"
    },
    "linux-x86_64-deb": {
      "url": "https://example.com/releases/KubeDesk-0.2.0-linux-x86_64.deb",
      "size": 123456,
      "sha256": "replace with the 64 hexadecimal SHA-256 characters"
    },
    "linux-x86_64-appimage": {
      "url": "https://example.com/releases/KubeDesk-0.2.0-linux-x86_64.AppImage",
      "size": 123456,
      "sha256": "replace with the 64 hexadecimal SHA-256 characters"
    },
    "linux-aarch64-deb": {
      "url": "https://example.com/releases/KubeDesk-0.2.0-linux-aarch64.deb",
      "size": 123456,
      "sha256": "replace with the 64 hexadecimal SHA-256 characters"
    },
    "linux-aarch64-appimage": {
      "url": "https://example.com/releases/KubeDesk-0.2.0-linux-aarch64.AppImage",
      "size": 123456,
      "sha256": "replace with the 64 hexadecimal SHA-256 characters"
    }
  }
}
```

Keep the original macOS platform entries for DMGs. Add a `-zip` entry for
each architecture served by the update ZIP. New macOS clients prefer that
entry and use the DMG when the channel lists no ZIP for their architecture.
For a universal build, assign the same file to both ZIP entries.

An optional entry such as `windows-x86_64-mirror-1` names another address of
the same file. Use the same size and SHA-256 at every address. The client
tries the primary address first and mirrors in ascending numeric order.
These entries use the original artifact object, so older clients can read
the signed channel and continue selecting their original platform key.

Record the final file bytes and URLs in the unsigned channel. For example:

```sh
python3 tools/release/channel-artifact.py channel.json macos-aarch64-zip \
  'KubeDesk-0.2.0-app.zip' 'https://example.com/releases/KubeDesk-0.2.0-app.zip'
```

Use `--mirror URL` once for each alternate address in order of preference.

On the signing Mac, store a randomly generated 32-byte Ed25519 seed in a private
file outside the checkout (`chmod 600`). Raw bytes and base64 are accepted.
Set `KD_UPDATE_PRIVATE_KEY` to its path and run:

```sh
cargo run --locked -p sign-channel -- channel.json
```

The tool writes a raw 64-byte `channel.json.sig` and prints the base64 public
key for the brand file. Publish both files without modifying the JSON bytes
after signing. Publish installers before the channel. The channel JSON and
signature must be served directly. Installer downloads follow up to five HTTPS
redirects and must match the signed size and SHA-256. Local integration checks
can use numeric loopback HTTP, including redirects between numeric loopback
HTTP URLs. HTTPS downloads cannot redirect to HTTP.

Desktop users on 0.1.0 must install 0.1.1 manually to enable update checks.
Clients check at startup and every six hours. macOS and Windows download and
verify the installer when a newer version is found. A ready update can be
installed when restarting, when quitting, or after ten minutes idle in the tray
with no windows or sessions. Linux opens the download URL in the default browser.

The macOS ZIP contains the signed app at the root and the DMG provides a manual
download. Windows uses the product's silent NSIS installer. An installed
service stages and verifies the package as SYSTEM before running it. A desktop
without the service uses the normal Windows elevation dialog.

Linux desktop artifacts use the release filenames shown in the channel
example. The version tag must match the workspace version. Publish the draft
only after the Linux desktop packages and their `.sha256` files appear, then use
the exact byte counts and hashes of the attached packages in the signed channel.
