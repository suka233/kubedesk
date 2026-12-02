use kd_proto::v1::SessionMessage;
use tokio::sync::mpsc;

/// A bounded, ordered, reliable message interface bridged by the session layer.
/// Dropping either endpoint represents a disconnected file channel.
pub struct MessageChannel {
    /// Messages to forward to the peer's file channel.
    pub outgoing: mpsc::Sender<SessionMessage>,
    /// Messages received from the peer's file channel.
    pub incoming: mpsc::Receiver<SessionMessage>,
}

impl MessageChannel {
    /// Wraps queues supplied by a session adapter.
    pub fn new(
        outgoing: mpsc::Sender<SessionMessage>,
        incoming: mpsc::Receiver<SessionMessage>,
    ) -> Self {
        Self { outgoing, incoming }
    }
}

/// Creates two connected endpoints. Capacity must be positive.
pub fn message_channel(capacity: usize) -> (MessageChannel, MessageChannel) {
    let (a_tx, a_rx) = mpsc::channel(capacity);
    let (b_tx, b_rx) = mpsc::channel(capacity);
    (
        MessageChannel::new(a_tx, b_rx),
        MessageChannel::new(b_tx, a_rx),
    )
}
