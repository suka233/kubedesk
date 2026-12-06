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
    "windows-x86_64": {
      "url": "https://example.com/releases/KubeDesk-0.2.0-setup.exe",
      "size": 123456,
      "sha256": "replace with the 64 hexadecimal SHA-256 characters"
    }
  }
}
```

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
Clients check at startup and every six hours, notify the UI, and install only
on an explicit action after all sessions end.

macOS artifacts are DMG images containing the branded app at the root.
Windows artifacts are the product's NSIS installer supporting `/S`, service
restart and `/D=` for the existing installation directory. Windows elevation
uses the normal system consent dialog when required.
