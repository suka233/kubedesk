//! Bidirectional links over QUIC, WebSocket, and TCP.

use std::{net::SocketAddr, time::Duration};

#[cfg(feature = "runtime")]
use async_trait::async_trait;
#[cfg(feature = "runtime")]
use bytes::Bytes;
#[cfg(feature = "runtime")]
use tokio::io::{AsyncRead, AsyncWrite};

#[cfg(feature = "runtime")]
pub mod framed;
pub mod mux_codec;
#[cfg(feature = "runtime")]
pub mod proxy;
#[cfg(feature = "runtime")]
pub mod quic;
#[cfg(feature = "runtime")]
pub mod tcp;
#[cfg(feature = "runtime")]
pub mod tls;
#[cfg(feature = "runtime")]
mod udp;
#[cfg(feature = "runtime")]
pub mod websocket;

/// A reliable stream's sending half. Shutdown sends an end-of-stream marker.
#[cfg(feature = "runtime")]
pub type BoxSendStream = Box<dyn AsyncWrite + Send + Sync + Unpin>;
/// A reliable stream's receiving half.
#[cfg(feature = "runtime")]
pub type BoxRecvStream = Box<dyn AsyncRead + Send + Sync + Unpin>;
/// A transport operation's result.
pub type Result<T> = std::result::Result<T, Error>;
/// Maximum payload for emulated datagrams, in bytes.
pub const MAX_DATAGRAM_SIZE: usize = 1200;

/// The underlying transport of a link.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum TransportKind {
    Quic,
    WebSocket,
    Tcp,
    Memory,
}

/// A destination and, for QUIC, the pinned peer identity.
#[derive(Clone, Debug)]
pub enum Target {
    Quic {
        addr: SocketAddr,
        expected_key: [u8; 32],
    },
    WebSocket(String),
    Tcp(SocketAddr),
}

/// A link snapshot. Unavailable measurements are `None`; bandwidth is bytes/s.
#[derive(Clone, Debug)]
pub struct LinkMetrics {
    pub rtt: Option<Duration>,
    pub loss_rate: Option<f64>,
    /// Path capacity estimate, when available; a congestion window alone is insufficient.
    pub estimated_bandwidth: Option<u64>,
    pub local_addr: Option<SocketAddr>,
    pub peer_addr: Option<SocketAddr>,
    pub kind: TransportKind,
}

/// Congestion and latency measurements for the active QUIC path.
#[derive(Clone, Copy, Debug, Default)]
pub struct QuicPathStats {
    /// Smoothed round-trip time and minimum observed round-trip time.
    pub rtt: Duration,
    pub min_rtt: Duration,
    /// Current congestion window in bytes.
    pub cwnd: u64,
    /// Cumulative packets declared lost, excluding MTU probes.
    pub lost_packets: u64,
    /// Cumulative congestion events reported by QUIC.
    pub congestion_events: u64,
    /// Maximum UDP payload size currently used on this path.
    pub mtu: u16,
}

/// Errors at a link's trust or lifetime boundary.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),
    #[error("link closed: {0}")]
    Closed(String),
    #[error("invalid transport frame: {0}")]
    Protocol(String),
    #[error("datagram has {size} bytes, maximum is {max}")]
    DatagramTooLarge { size: usize, max: usize },
    #[error("datagrams are not available on this connection")]
    DatagramsUnavailable,
    #[error("connector does not support this target")]
    UnsupportedTarget,
    #[error("concurrent stream limit reached")]
    StreamLimit,
    #[error("QUIC error: {0}")]
    Quic(String),
    #[error("TLS error: {0}")]
    Tls(String),
    #[error("WebSocket error: {0}")]
    WebSocket(String),
    #[cfg(feature = "runtime")]
    #[error(transparent)]
    Proxy(#[from] proxy::Error),
}

/// Creates links of one transport kind.
#[cfg(feature = "runtime")]
#[async_trait]
pub trait Connector: Send + Sync {
    fn kind(&self) -> TransportKind;
    async fn connect(&self, target: &Target) -> Result<Box<dyn Link>>;
}

/// Accepts links from peers.
#[cfg(feature = "runtime")]
#[async_trait]
pub trait Listener: Send + Sync {
    async fn accept(&self) -> Result<Box<dyn Link>>;
}

/// A connection carrying independent reliable streams and lossy datagrams.
/// Application stream IDs may arrive out of order, including through a relay.
/// Datagrams are independent of stream establishment and may arrive first.
#[cfg(feature = "runtime")]
#[async_trait]
pub trait Link: Send + Sync {
    async fn open_stream(&self) -> Result<(BoxSendStream, BoxRecvStream)>;
    async fn accept_stream(&self) -> Result<(BoxSendStream, BoxRecvStream)>;
    /// Native datagram capacity; `None` means datagrams are emulated.
    fn max_datagram_size(&self) -> Option<usize>;
    /// Emulated datagrams are limited to [`MAX_DATAGRAM_SIZE`].
    async fn send_datagram(&self, data: Bytes) -> Result<()>;
    async fn recv_datagram(&self) -> Result<Bytes>;
    fn metrics(&self) -> LinkMetrics;
    /// Returns the active QUIC path statistics when the transport exposes them.
    fn quic_path_stats(&self) -> Option<QuicPathStats> {
        None
    }
    fn close(&self, reason: &str);
    /// Waits until this link closes. Safe to call repeatedly or concurrently.
    async fn closed(&self);
}
