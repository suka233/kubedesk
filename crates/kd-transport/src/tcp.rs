//! Length-delimited multiplexing over TCP.

use std::net::SocketAddr;

use async_trait::async_trait;
use futures::{SinkExt, StreamExt};
use tokio::net::TcpStream;
use tokio_util::codec::{Framed, LengthDelimitedCodec};

use crate::{
    Connector, Error, Link, LinkMetrics, Listener, Result, Target, TransportKind,
    framed::{self, Frame, Role},
};

fn wrap(stream: TcpStream, role: Role) -> Result<Box<dyn Link>> {
    stream.set_nodelay(true)?;
    let metrics = LinkMetrics {
        rtt: None,
        loss_rate: None,
        estimated_bandwidth: None,
        local_addr: Some(stream.local_addr()?),
        peer_addr: Some(stream.peer_addr()?),
        kind: TransportKind::Tcp,
    };
    let codec = LengthDelimitedCodec::builder()
        .max_frame_length(framed::MAX_FRAME_SIZE)
        .new_codec();
    let (sink, stream) = Framed::new(stream, codec).split();
    let incoming = stream.map(|bytes| framed::decode(&bytes?));
    let outgoing = sink
        .sink_map_err(Error::Io)
        .with(|frame: Frame| futures::future::ready(framed::encode(&frame)));
    Ok(framed::from_frame_io(incoming, outgoing, role, metrics))
}

/// Opens multiplexed TCP connections.
#[derive(Clone, Copy, Debug, Default)]
pub struct TcpConnector;

#[async_trait]
impl Connector for TcpConnector {
    fn kind(&self) -> TransportKind {
        TransportKind::Tcp
    }

    async fn connect(&self, target: &Target) -> Result<Box<dyn Link>> {
        let Target::Tcp(addr) = target else {
            return Err(Error::UnsupportedTarget);
        };
        let addr = *addr;
        let mut task = tokio::task::JoinSet::new();
        task.spawn(async move { wrap(TcpStream::connect(addr).await?, Role::Client) });
        task.join_next()
            .await
            .expect("one TCP connection task")
            .map_err(|_| Error::Io(std::io::Error::other("TCP connection task failed")))?
    }
}

/// Accepts multiplexed TCP connections.
pub struct TcpListener(tokio::net::TcpListener);

impl TcpListener {
    /// Binds a local listening socket.
    pub async fn bind(addr: SocketAddr) -> Result<Self> {
        Ok(Self(tokio::net::TcpListener::bind(addr).await?))
    }

    /// Returns the bound address, including an automatically assigned port.
    pub fn local_addr(&self) -> Result<SocketAddr> {
        Ok(self.0.local_addr()?)
    }
}

#[async_trait]
impl Listener for TcpListener {
    async fn accept(&self) -> Result<Box<dyn Link>> {
        let (stream, _) = self.0.accept().await?;
        wrap(stream, Role::Server)
    }
}
