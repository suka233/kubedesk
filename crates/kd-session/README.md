# Secure sessions

`kd-session` runs end-to-end Noise XX and password/local-approval authentication
over an existing `kd-transport::Link`. It does not discover devices or establish
network connections.

The `core` module is synchronous and has no Tokio or native-platform dependencies.
It supports WebAssembly with `--no-default-features`. The default `runtime`
feature adds encrypted Link drivers and host/viewer media pipelines.

## Connection and authorization

1. Call `SecureSession::establish` on both peers. The controller opens the first
   stream and sends the first Noise message. `SessionIdentity` supplies the local
   key, ID and name; `ExpectedPeer` supplies the expected ID and optional public-key
   pin. Names and IDs travel only in authenticated Noise payloads.
2. Inspect `info()` for the proved identity, SAS and TOFU result. A mismatching
   pin aborts the handshake. A changed cached key cannot open feature channels
   until approved with `confirm_peer_key`. Viewer authentication performs this
   confirmation through `ViewerDelegate` and updates the cache only after approval.
3. Concurrently run `authenticate_host` and `authenticate_viewer`. They exchange
   Hello, intersect actual encoder/decoder capabilities in viewer preference
   order, and perform the required authentication factors on Control. Desktop
   viewers prefer AV1, HEVC, H.264, VP9 and VP8 in that order. Mobile viewers
   prefer H.264, HEVC, AV1, VP9 and VP8 when those formats are available. The
   registry offers AV1, HEVC and H.264 encoding only with hardware support.
   An available explicit viewer choice takes priority.
4. Construct `HostSession` or `ViewerSession` only after authentication. Inspect
   `ready()` or subscribe to `SessionEvent::Negotiated` and `Permissions`.

`AuthPolicy` is shared across host connections through `SharedAuthPolicy`.
Its default requires local approval and grants View only. Password verifiers
may hold a fixed password, a one-time password, or both. With `require_all`, a
configured password and local approval are both required; trusted keys bypass
the local dialog. Without `require_all`, a trusted key suffices, otherwise the
viewer can use an offered password or choose local approval. Returning `None`
from `ViewerDelegate::password` selects approval when offered as an alternative.

One password guess is admitted per connection. Wrong, abandoned and timed-out
admitted guesses count against the shared limiter. A successfully proved one-time
password is removed atomically before authorization completes. The host callback
`one_time_password_used` must arrange a fresh verifier through
`AuthPolicy::refresh_one_time_password`; the consumed record cannot be reused.
Grants are always the intersection of requested, policy-permitted and locally
approved permissions. Empty permission updates revoke everything.

The handshake deadline is 10 seconds. Authentication has a 60-second deadline;
local approval uses the policy timeout, capped at 45 seconds. Cancelling a
handshake, authentication or partially opened stream closes its Link.

## Channels and framing

`open_channel` returns `(MessageSender, MessageReceiver)`; `accept_channel`
returns `(ChannelKind, MessageSender, MessageReceiver)`. Stream opens are serialized
and write the 12-byte preamble immediately. Controller IDs are even, host IDs are
odd, and each side rejects reused or non-increasing IDs, including unknown types.
Unknown channel types are reset without terminating Control.
Keep both channel halves alive until session shutdown; dropping an unfinished
transport half resets that stream.

Control uses logical ID zero on the physical handshake stream, with no additional
wire preamble. Its implicit preamble still participates in key derivation and
record authentication. New streams send their preamble once. A framed protobuf
message may span multiple 64 KiB encrypted records, up to the 8 MiB message limit.
Message/channel association is checked before dispatch. Unknown protobuf payloads
are ignored; unknown permissions and authentication values are rejected.

Each sender has four queued messages plus at most one in-flight write. `send`
waits for queue admission; `send_wait` additionally waits for transport write and
flush. `try_send` returns `QueueFull`. Message receivers retain partial records
and messages across cancelled reads. Stream authentication or framing errors
close the entire Link. Datagram errors reject that packet without resetting its
counter or replay window. Datagram plaintext capacity is the current Link MTU
minus 24 bytes; emulated datagrams use a 1200-byte MTU.

Low-level channels are encrypted transport primitives. Applications using them
directly must enforce authentication and feature-specific permissions before
dispatch, as the supplied host/viewer runtimes do.

## Host and viewer pipelines

`HostResources` injects a capturer, cursor source, input injector, encoder factory,
and input rebuild callback. Capture, cursor polling and input stay on the thread
polling `HostSession::run`, which must be the main thread on macOS.
The host runs libvpx and Windows Media Foundation encoders on codec workers.
Each display can have one encoder operation in flight while the session handles
input and control messages. Capture retains the latest frame while encoding runs.
Worker encode calls have a two-second timeout.

The host sends a complete display inventory. `ViewerHandle::wait_displays` obtains
it; `select_display` starts capture. There is one active capturer and a persistent
video stream for each display selected during the session. Selecting a different
display replaces the active capture. `capture_frame` preserves plane strides and
converts monotonic capture timestamps to increasing microsecond codec timestamps.

`DisplayMap` provides one numeric-ID mapping for wire messages and input geometry.
Pass its complete `input_geometries()` to the initial injector. The host checks
layout every second, releases held input, calls `rebuild_input` with all displays,
restarts the selected capture if still present, and publishes a new inventory.
macOS origins stay in Quartz points; Windows origins stay in physical pixels.
Mouse and cursor positions on the wire are display-local physical pixels.
Wheel Y is negated when adapting the wire's downward-positive direction to the
injector's upward-positive convention. HID values preserve the page; legacy
16-bit usage IDs imply keyboard page 0x07. Modifier transitions should be sent as
ordered key events; the modifier mask is descriptive and does not synthesize keys.

Cursor shapes, including optional XOR masks, use a reliable Cursor channel.
Position datagrams are limited to 60 Hz. Input is dispatched serially only with
Input permission. Revocation, close, cancellation and runtime drop release all
held input. Native release failures are surfaced or logged and cannot override
operating-system denial of access.

`ViewerSession::new` returns a driver, `ViewerHandle` and `FrameReceiver`. Received
video is decoded with the negotiated codec. `PresentedFrame` contains display ID,
owned I420 pixels, dimensions and decode time. The presentation channel holds
only the newest frame, so slow consumers skip older frames. Decoder failure
requests a fresh keyframe; dependent frames are skipped until one arrives.
Statistics contain decoded/dropped frames, interval fps, compressed bitrate,
Ping/Pong RTT and mean decode time. Dropped-frame statistics count decoder skips,
not overwritten presentation frames. Cursor and inventory updates are events.

## Congestion rules

Every 500 ms, the host samples video queue depth, new Ping/Pong RTT, QUIC loss
and any available bandwidth estimate. Automatic quality reduces bitrate by 25%
under sustained network pressure or caps it to 80% of estimated bandwidth when
that limit is exceeded. It also reduces frame rate under continued pressure or
when bitrate has reached its floor. The floors are 128 kbit/s and 5 fps, bounded
by smaller explicit targets. Healthy samples restore frame rate before bitrate.

The host also samples the last three encodes per display. It clears the sample
after a gap of more than 500 ms between frames. If all three exceed the current
frame interval, automatic quality lowers the frame target to the measured
capacity, based on the fastest of the three and bounded by the frame-rate floor.
With automatic codec selection and a mutually supported alternate hardware
encoder, the host can make one switch per active capture and starts the new
codec with a keyframe.

The RTT minimum uses end-to-end Ping/Pong samples, without seeding from a
transport's potentially shorter relay leg. It is relearned after a path
replacement. A high, stable RTT alone does not reduce targets. QUIC leaves the
bandwidth estimate unavailable: its congestion window divided by RTT does not
measure path capacity for sparse traffic. QUIC's own congestion control and the
host's queue and RTT feedback remain active; a known Link capacity still caps
the video targets.

At queue depth three or greater, capture frames are discarded. A failed packet
enqueue invalidates its prediction chain. Once depth returns to at most one, the
host forces a keyframe before resuming dependent frames. This bounds application
queue growth. Manual quality disables target adaptation but retains queue drops
and keyframe recovery. This is a simple feedback controller, not a guaranteed
throughput or latency bound; transport buffers and large keyframes add delay.

## Closing and build checks

`HostSession::with_features` and `ViewerSession::with_features` attach application
services and return a `FeatureHandle`. Read and write permissions are independent
for clipboard and files. `Permissions` replacements apply to API calls and active
workers. Clipboard synchronization starts disabled; its controller switch affects
both directions. Remote writes are suppressed when observing local changes.
Images use PNG; file descriptors reference a fixed offer generation and index.
Deferred providers pull checksummed chunks over a separate File stream and fail
when disabled, revoked, stale or disconnected.

Each Terminal stream owns a PTY and child running as the host process user.
Tunnel streams exchange protobuf open/result messages, then switch to raw bytes
inside authenticated records. Stream FIN supports TCP half-close. Feature stream
errors remain local to that stream; Control errors still terminate the session.
`transferred_bytes` counts encrypted application stream/datagram bytes after the
handshake, in both directions. It excludes transport and handshake overhead.

`close(reason)` sends authenticated Close and waits up to two seconds for its
encrypted echo before closing the Link. A received Close is automatically echoed
once. Feature resets during this exchange do not replace the Control outcome.
EOF or link loss without a verified Close is `SessionEnd::Disconnected`.
`shutdown()` stops and joins owned I/O tasks. Runtime `run` performs cleanup on
every exit; dropping a driver closes its Link and aborts its remaining tasks.

```sh
cargo test -p kd-session
cargo clippy -p kd-session --all-targets -- -D warnings
cargo build -p kd-session --target wasm32-unknown-unknown --no-default-features
```

The core cryptographic primitives and their audit/secret-erasure limitations are
inherited from `kd-crypto`. Media decoding relies on the installed libvpx backend;
declared sizes are bounded and checked against decoded dimensions, but the native
decoder can allocate from bitstream metadata before that final comparison.
