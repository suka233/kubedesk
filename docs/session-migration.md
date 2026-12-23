# Session migration

A secure session owns identities, authorization, encryption counters and logical
channels. A physical link is replaceable. Path preference is LAN, overlay, public
direct, then relay. A working path stays usable while a replacement is prepared.

## Establishment and recovery

Resumable native sessions use the normal Noise exchange and authentication once.
The controller offers `KDM1` in the first Noise payload, without identity data.
The responder advertises support in its encrypted identity label only after this
offer. Both signals belong to the authenticated Noise transcript. An original
initiator receives the original label and channel format. Updated runtimes also
support declining the offer and continuing without recovery framing.
An older native responder that rejects nonempty first Noise payloads can reject
the offer before negotiation; deploy updated native endpoints together, or use
the original establishment API when connecting to such a responder.
After Noise, a dedicated, reserved stream key produces private recovery material.
The controller transfers it in an encrypted Control record before application
messages. HKDF binds the recovery secret to the Noise transcript. The reserved
stream is never used for application traffic. Recovery does not change peer
identity, permissions, application stream IDs or encryption counters.

On a replacement link the controller opens a recovery stream. Both endpoints
exchange fresh 32-byte challenges and prove knowledge of the recovery secret with
HMAC-SHA256. Proofs bind the transcript hash, the next monotonically increasing
link generation, both challenges and the sender's role. A final controller proof
acknowledges the responder proof. A generation is consumed before installing the
new link. Old generations, reflected proofs, other sessions and altered challenges
are rejected. Every controller attempt consumes a generation, including failed
attempts: a lost final acknowledgement must not reuse a generation the responder
already committed. Failed recovery closes only the proposed link. Recovery operations
are serialized per session. Application traffic starts after this exchange.

## Reliable channels

The resumable link exposes stable application streams. Each stream has a unique
ID and independent flow control. Its encrypted byte sequence has cumulative byte
offsets and acknowledgements, including an acknowledged FIN. Data and ACK headers
are authenticated with directional recovery keys and the current link generation.
The receiver acknowledges bytes only after placing them in its bounded persistent
application buffer. It ignores repeated prefixes and rejects gaps or ACKs beyond
the sent offset. The sender retains unacknowledged ciphertext and replays it after
a new binding. It never re-encrypts a record or resets an AEAD nonce.

Each direction retains at most a fixed window of pending bytes and a bounded
application pipe. A stalled consumer backpressures only its own stream. ACKs have
an independent reader and writer, so simultaneous full-duplex traffic can drain.
Existing control, input, clipboard, file, terminal, tunnel and chat handles survive
a link change. New channels immediately bind to the current link. A lost ACK may
cause wire retransmission, but offsets prevent repeated application delivery.

Flush waits for the physical writer; a graceful half-close waits for the FIN
acknowledgement. Stored bytes drain before an EOF or stream reset is reported,
and ACKs precede resets. Completed streams retain a compact final receive offset
for 60 seconds so a lost FIN acknowledgement can be recovered. There are at most
128 active streams and 4096 active or recently completed stream states. Completed
states contain no payload. Receive and pending-send windows are each 256 KiB per
active direction; these limits exclude application and transport/codec buffers.
Stream resets finish their physical half-close exchange and remain local to that
stream. A physical link closure, rather than an ordinary stream reset, starts
session recovery.

An authenticated Close is acknowledged by an owned I/O task. Cancelling a control
receive cannot consume the Close and abandon its acknowledgement. Before a native
viewer closes, it sends an empty Input envelope as an ordered barrier. The host
acknowledges it with Control Pong timestamp `u64::MAX - 1` after earlier input has
been applied; the viewer then sends Close. This prevents a final key release from
being overtaken by the independent Control stream. Original-format sessions do
not use this negotiated barrier.

## Video and datagrams

Video streams are disposable at a link generation change. The host replaces each
active video stream, drops the old pending ciphertext and requests a new keyframe
from the encoder. The viewer retires the previous generation's video readers,
resets decoder state and requests a keyframe. Cursor datagrams are neither retained
nor replayed; their session-wide counter and replay window survive migration. The
current physical MTU is always capped at 1200 bytes.

## Lifecycle and path probing

Only the controller initiates migration; this gives both endpoints one election
order. Both peers probe candidates to maintain UDP reachability. The connection
coordinator retains a transcript-derived route and probes better
direct candidates after initial authentication. It uses the same endpoint and
identity pin. Incoming replacement links go to the existing session's recovery
handle. The previous link closes after a replacement is authenticated and
installed. Stream state remains outside both physical links.

A physical disconnect starts a 30-second recovery deadline, leaving application
readers, pending writes and permissions intact. Successful recovery cancels that
deadline. Expiry, explicit Close, shutdown or dropping the session closes all
links and stops the recovery tasks. A connected QUIC path continues to use quinn's
normal connection migration; replacement links handle failed QUIC, relay and
WebSocket connections in the same way. An unanswered session ping also marks the
physical path unavailable. Relay recovery obtains a fresh one-use rendezvous
token and routes its recovery preamble to the original session. It does not
repeat SAS, password, approval, or feature initialization. Authenticated Close
disables recovery before the physical path is drained and stopped. An explicit
server termination gives a working Close exchange 500 ms, then cancels the
session rather than allowing an administrative disconnect to resume. Relay
recovery keeps the secure session ID and SAS, but obtains a new rendezvous
tracking ID. `RemoteSession::server_session_id()` exposes that latest ID, and
termination events for it are associated with the existing session. Relay rows
stay live until the actual relay ends; completing the recovery invitation is not
a session-end report.

The current server records each rendezvous separately and ends a relay row when
its link closes. Accurate grouped history and active direct-session management
after a relay-to-direct upgrade require server tracking of the stable logical
session independently of those relay rows. Native session migration does not
change the existing server schema or its report rules.

When an application returns to the foreground, or a person asks for it, the
controller calls `Node::reconnect_server`. Links can have died unnoticed while the
process was suspended, so this checks them instead of trusting their state. The
server control connection has 2 seconds to answer a heartbeat and is redialed
otherwise. Each session pings its peer, marks the path unavailable if nothing
arrives within 3 seconds, and starts probing at once.

## Continuing after the recovery window

Once the deadline has passed, the session is over on both sides. A controller that
was suspended for minutes opens a new one, and the host lets it continue under the
authorization it already had.

The host keeps the authorization of an ordinary remote session in memory for 10
minutes after its connection was lost: the controller key, the permissions that
were last granted, and what they rested on (local approval or a kind of password).
Nothing is stored on disk or handed to the controller. The Noise handshake proves
the key. The controller names the lost session by its recovery ID in
`Hello.lost_session`; without a name, its latest lost session counts. The host
answers with the `TrustedKey` method and skips the password and the local prompt.

- An authorization is used once, and only by the same key. The new session never has
  more permissions than the old one. A connection that names no session and asks for
  more goes through normal authentication.
- The current policy, permissions, approval mode and session limit still apply.
- An approval by a local person counts only while the same desktop helper serves the
  desktop. Locking the screen does not end a running session, nor does it prevent
  one from continuing.
- Whether the new session may disconnect other controllers goes by the password the
  first one was opened with, and by who owns the device now.
- Only a lost connection leaves an authorization behind. A session that either side,
  the server or a policy closed, or that was idle for too long, stays closed even if
  the controller could not hear of it. Ending a session on the device, on the server
  or from another controller counts from that moment, even if the connection dies
  before the session closes or the controller is just returning. A controller that
  comes back for such a session by itself is refused, also with a saved password. When
  one session of a controller is disconnected, its other lost sessions end with it.
- Setting a fixed password, or refreshing the one-time password by hand, withdraws
  every authorization. So does the end of hosting, and a restart of the process.
- Casts, second screens, shared input, agent connections and guest links are never
  continued.

A controller may return while the host still waits for the old path. The host then
ends the old session first and waits up to 5 seconds for it to release the desktop,
so the two never overlap.

`KubeDesk::reconnect_lost_session` keeps trying for about 60 seconds, not counting
time in which the process was suspended, and pauses between 0.5 and 4 seconds. It
retries network errors, an offline device and a desktop that is still getting ready.
Any refusal ends it at once. When the lost session cannot continue, the host says why
in `AuthChallenge.lost_session_end`: `CONNECTION_LOST` when the authorization has
expired, `HOST_SHUTDOWN` when this process does not know the session, or what the
session was closed with, including the name of a controller that disconnected it. The
controller then still tries what works without a person, such as a saved fixed
password. After a refusal, `Error::SessionNotResumable` carries the reason and that
name. Without a reason, or from an older host that gives none, it stays
`peer_session_lost`, which names no cause.

The new session starts at the desktop: when the old one ended, the host put back the
windows that a workspace or a remote application had moved. A phone then asks once for
the application it showed, unless another controller has the screen for applications by
now. A desktop controller with a remote application open does not reopen its session.
Sound that was on is turned on again, for a session in the background once it is back on
screen. Calls, the microphone and recordings are not resumed.

An older controller names no session and still benefits within the 10 minutes. An
older host ignores the name and authenticates as before.

## Compatibility and verification

Resumable framing is an offered native-session mode; the original session API
remains available for clients using the original stream wire format. Both ends of
a resumable session must select this mode. Candidate source is retained in native
provider/coordinator metadata. The current rendezvous address schema contains
only address and port, so remote source classification uses overlay ranges and
local provider knowledge rather than an additional protocol field.

Tests use in-memory links to send ordered input and file data through an upgrade,
check exact bytes and duplicate suppression, recover after a timed disconnect,
reject invalid/replayed recovery, expire the recovery window and resume video
with a keyframe. Local integration tests exercise the actual native coordinator.
The one-second video target is checked under controlled local conditions; arbitrary
network outage, throughput and encoder latency cannot have a universal time bound.
