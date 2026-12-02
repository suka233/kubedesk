# Protocol messages

`kd-proto` defines the version-one protobuf protocol, generates Rust types with
`protox` and `prost-build`, and supplies bounded message framing. Building does
not require a system protobuf compiler.

Schemas are in `proto/kubedesk/v1/` under package `kubedesk.v1`. Generated Rust
types are available through `kd_proto::v1`; `kd_proto::ChannelKind` re-exports
the channel enum. `PROTOCOL_VERSION` is `1`.

## Framing

A frame is an unsigned protobuf varint payload length followed by the encoded
message. `MAX_MESSAGE_SIZE` is 8 MiB, excluding the length prefix. Lengths are
checked before payload allocation, including on 32-bit targets. Frames can span
multiple transport or encryption records.

```rust
use bytes::BytesMut;
use kd_proto::framing::{decode_message, encode_message};
use kd_proto::v1::{Ping, SessionMessage, session_message::Payload};

let message = SessionMessage {
    payload: Some(Payload::Ping(Ping { timestamp_us: 42, ..Default::default() })),
};
let mut bytes = BytesMut::new();
encode_message(&message, &mut bytes)?;
let decoded: Option<SessionMessage> = decode_message(&mut bytes)?;
assert_eq!(decoded, Some(message));
# Ok::<(), kd_proto::framing::FrameError>(())
```

`decode_message` leaves incomplete and invalid input untouched. At the end of
the source, use `decode_message_eof` to distinguish a clean end from truncation.
After a successful decode, keep decoding until the buffer has no complete frame.

The default `async-io` feature adds `framing::read_message` and
`framing::write_message` for Tokio `AsyncRead`/`AsyncWrite` streams. The helpers
do not start a runtime or flush automatically. Reads return `None` only for
clean EOF. Keep a pending read/write future alive until it finishes; cancelling
it or receiving an error requires closing that stream.

For buffer-only users, including WASM applications:

```toml
kd-proto = { path = "../kd-proto", default-features = false }
```

## Negotiation and validation

`negotiate_capabilities(&controller, &device)` selects the first mutual codec
in the controller's order, and returns deduplicated common channels and optional
features. Unknown values and unspecified codecs/features are ignored. A missing
codec prevents starting video but still permits sessions using other channels.
Negotiated capabilities do not grant permissions.

`validate_device_id` accepts case-sensitive ASCII identifiers of 2 through 32
characters, starting with a letter and continuing with letters, digits, `_` or
`-`. It returns a typed error for invalid input.

## Wire behavior

| Channel | Value | Message group |
| --- | ---: | --- |
| Control | 0 | Hello, authentication, permissions, displays, quality, ping, close |
| Video | 1 | VideoFrame, VideoFeedback |
| Input | 2 | MouseMove, MouseButton, MouseWheel, KeyEvent, TextInput |
| Cursor | 3 | CursorShape, CursorPosition, CursorHidden |
| Clipboard | 4 | ClipboardOffer, ClipboardRequest, ClipboardData |
| File | 5 | Directory, metadata, transfer and mutation operations |
| Terminal | 6 | TermOpen, TermData, TermResize, TermExit |
| Tunnel | 7 | TunnelOpen, TunnelResult, then raw encrypted tunnel bytes |
| Audio | 8 | Placeholder |
| Chat | 9 | ChatMessage |
| Agent | 10 | Placeholder |

Message fields document units, ordering and operation acknowledgements. Channel
values and field numbers are permanent; reserve retired values instead of
reusing them. Additive fields and envelope branches are compatible. Protobuf
decoding ignores unknown fields, preserves unknown enum integers, and leaves an
unknown-only envelope's payload absent. Unknown fields are discarded when
re-encoding, so these types are unsuitable for lossless forwarding of future
messages. Reset streams with unknown channel kinds. An absent envelope payload
may be ignored; an unknown authorization value must never grant access.

Framing checks syntax and size. The consumer validates public-key/token sizes,
authentication state, permissions, channel/message pairing, costs, dimensions,
paths and other semantic constraints before acting on network input.

## Compatibility fixtures

`tests/fixtures/v1/*.bin` contains raw protobuf envelopes without framing
prefixes. Normal tests decode and compare every field and exact re-encoding;
separate samples cover unknown fields and unknown envelope branches. Byte
payloads are synthetic and do not represent real media or cryptographic proofs.

To deliberately reproduce the fixtures:

```sh
cargo test -p kd-proto --test compatibility generate_v1_fixtures -- --ignored --exact
```

Review fixture changes as wire-format changes. Run normal compatibility tests
without regenerating the fixtures when checking an existing protocol version.
