# kd-transport

Async links with independent bidirectional streams and lossy datagrams over QUIC,
WebSocket, and TCP. The crate uses Tokio and does not depend on session or identity
management crates.

`Connector::connect(&Target)` and `Listener::accept()` return `Box<dyn Link>`.
`Link::open_stream()` and `Link::accept_stream()` return boxed `AsyncWrite` and
`AsyncRead` halves. Call `shutdown()` on a sending half to finish it gracefully.
Keep the link alive while using its streams; dropping the link closes it.
`close()` initiates closure and `closed().await` observes it on either endpoint.

## QUIC

`quic::QuicEndpoint::bind(address, seed, options)` binds one UDP socket for both
outgoing and incoming connections. The 32-byte Ed25519 seed determines the
self-signed certificate and `public_key()`. `connect(address, expected_key)` pins
the server identity. `accept()` returns a concrete `QuicLink`; authorize its
`peer_public_key()` before converting it to `Box<dyn Link>` or using the connection.
Both directions verify TLS handshake signatures. The ALPN is `kubedesk/1`.
IPv6 sockets explicitly enable dual-stack operation before binding. Binding `[::]`
falls back to `0.0.0.0` at the same port if IPv6 is unavailable; explicit IPv4
bindings retain their address family.

Streams and datagrams use native QUIC support. A newly opened stream becomes
visible remotely on its first write. `max_datagram_size()` changes with path MTU
and is capped at 1200 bytes. MTU probing starts at 1200 and stops at 1452.
`QuicOptions` configures the idle timeout and keep-alive interval.

Simultaneous opens can establish two separate connections. Both peers should keep
the connection initiated by the lexicographically smaller public key and close the
other. Connection racing and that choice belong to the caller. The simultaneous
open integration test demonstrates the policy and verifies communication on the
retained connection.

## WebSocket and TCP

`websocket::WebSocketConnector` accepts `Target::WebSocket` URLs with `ws`, `wss`,
`http`, or `https` schemes. Secure URLs use rustls with ring and the operating
system's certificate verifier. `websocket::from_websocket` accepts an existing
tungstenite-compatible `Stream` + `Sink`; enable the `axum` feature to use
`websocket::from_axum` with an upgraded axum socket. Server adapters accept optional
socket addresses for metrics. Configure the server's WebSocket message and frame
size limits to `framed::MAX_FRAME_SIZE` before upgrading.

`tcp::TcpListener::bind()` and `tcp::TcpConnector` provide plain TCP links. TCP and
unencrypted WebSocket links need authentication and encryption at a higher layer.

Both transports use the same frame codec in `framed`. WebSocket carries one frame
per binary message; TCP adds a big-endian u32 frame length. Odd stream IDs belong
to the client and even IDs to the server. Each stream direction has a 256 KiB
receive window. DATA frames are at most 16 KiB. Up to 128 streams and 64 pending
outgoing frames are retained per link. WINDOW messages replenish credit only when
the application reads. Dropping an unfinished stream half resets the multiplexed
stream. PING is an opaque keep-alive frame and needs no response.

For these transports `max_datagram_size()` returns `None`, indicating emulation.
Emulated datagrams still support `send_datagram` and `recv_datagram`, with a
1200-byte payload limit. Full datagram queues drop packets. Unknown metric values
are `None`; bandwidth is measured in bytes/s. QUIC's bandwidth estimate is its
congestion window divided by RTT, rather than an application throughput sample.
