# kd-testkit

`memory_link_pair(MemoryOptions)` creates connected `Box<dyn Link>` values using
the same bounded stream multiplexer as TCP and WebSocket. Options set symmetric
one-way latency, datagram loss probability, and an optional bytes/s bandwidth cap
including frame headers. Reliable traffic stays ordered and is never dropped.
Invalid loss probabilities and a zero bandwidth cap return an error.

`link_conformance::run_all(make_pair).await` checks fresh link pairs supplied by an
async factory returning `kd_transport::Result<(Box<dyn Link>, Box<dyn Link>)>`.
Factories should create lossless pairs. Each scenario has a 30-second timeout.
The suite verifies concurrent streams opened by both peers, large bidirectional
payloads, stalled-reader backpressure, progress on independent streams, datagram
limits and queue saturation, metrics, and closure of pending operations.

Run `cargo test -p kd-transport -p kd-testkit` to check memory, delayed and bandwidth
limited memory, loopback QUIC, TCP, a minimal tungstenite server, and an axum server.
