# Architecture

KubeDesk separates application APIs, session orchestration, feature implementations, and transport primitives into a Cargo workspace. Arrows below point from a consumer to its dependencies.

```mermaid
flowchart TD
    cli[kd-cli] --> sdk[kd-sdk]
    agent[kd-agent] --> sdk
    sidecar[kd-sidecar] --> sdk
    sdk --> core[kd-core]
    core --> session[kd-session]
    session --> proto[kd-proto]
    session --> transport[kd-transport]
    session --> overlay[kd-overlay]
    session --> capture[kd-capture]
    session --> codec[kd-codec]
    session --> input[kd-input]
    session --> clipboard[kd-clipboard]
    session --> fs[kd-fs]
    transport --> crypto[kd-crypto]
    transport --> proto
    server[kd-server] --> transport
    server --> crypto
    server --> proto
    web[kd-web] --> session
    web --> crypto
    web --> proto
```

## Modules

| Module | Responsibility |
| --- | --- |
| `kd-proto` | Message definitions, serialization, and protocol compatibility |
| `kd-crypto` | Identity, authentication, and encrypted message primitives |
| `kd-transport` | Secure connection interfaces and transport implementations |
| `kd-overlay` | Overlay network providers that contribute extra reachable addresses |
| `kd-capture`, `kd-codec` | Capture and media codec interfaces |
| `kd-input`, `kd-clipboard`, `kd-fs` | Input, clipboard, and file-transfer interfaces |
| `kd-session` | Session state and dispatch across feature channels |
| `kd-core` | Connection orchestration and session lifecycle |
| `kd-sdk` | Stable application API boundary, with an `unstable-internal` feature |
| `kd-cli`, `kd-agent`, `kd-sidecar` | Executable entry points using the SDK |
| `kd-server` | Server entry point using protocol, cryptography, and transport crates |
| `kd-web` | WebAssembly library using protocol, cryptography, and session state |
| `kd-testkit` | In-memory transport, capture, and codec test doubles |

## Dependency boundaries

`kd-session` gates its native transport and feature dependencies behind the `runtime` feature. The native core enables that feature. `kd-web` enables only `no-runtime`; the shared workspace dependency disables default features so a browser-only build excludes native session dependencies. Cargo features are additive, so builds that also select native applications can enable both features. Runtime-free state belongs in the session library, while platform and asynchronous execution code belongs behind `runtime`.

Platform implementations live inside their feature crate under target-specific modules. Consumers use `kd-testkit` only through development dependencies; its own dependencies are the interfaces needed for transport, capture, and codec doubles. Library files currently contain responsibility documentation only.

The browser SDK in `packages/web-sdk` provides the TypeScript package boundary. Browser transport and media adapters belong there; protocol and session state belong in `kd-web`.

## Configuration and builds

Rust builds without `KD_BRAND_FILE` use `config/brand.example.toml`. The
development identity `KubeDesk Dev` (`com.usekube.kubedesk.dev`) also applies
to macOS, Android, iOS, and the desktop and mobile Dart defaults. Set
`KD_BRAND_FILE` to the channel's brand TOML when packaging a macOS, Windows,
or Android distribution build.

On macOS, Rust uses the application identifier for `~/Library/Application Support/<application_id>`
and the `<application_id>.saved-password` Keychain service. On Windows, user
data defaults to `%APPDATA%\<product_name>`.

Release builds use thin link-time optimization and one codegen unit. The `release-small` profile inherits release settings and uses size optimization, full link-time optimization, and aborting panics for compact executable builds.
