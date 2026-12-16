//! A service proves its device identity while its desktop drives the viewer.

use std::{
    net::{Ipv4Addr, SocketAddr},
    sync::Arc,
    time::Duration,
};

use futures::{FutureExt, StreamExt, stream::FuturesUnordered};
use kd_crypto::{DeviceIdentity, PublicIdentity};
use kd_overlay::InterfaceAddress;
use kd_proto::v1::PeerRole;
use kd_session::runtime::{ControllerHandoff, ExpectedPeer, SecureSession, SessionIdentity};
use kd_transport::{BoxRecvStream, BoxSendStream, Link, TransportKind, quic::QuicEndpoint};
use serde::{Deserialize, Serialize};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    task::JoinSet,
};
use zeroize::Zeroizing;

use super::{ReverseRoute, SwitchTarget};
use crate::{
    Error, Node, Result, SessionPath,
    node::{OFFLINE_TOKEN, direct_prelude},
};

type Stream = (BoxSendStream, BoxRecvStream);
const HANDOFF_TIMEOUT: Duration = Duration::from_secs(50);

/// Public endpoint configuration carried over the existing authenticated service pipe.
#[derive(Clone, Copy, Serialize, Deserialize)]
pub struct SwitchEndpointAddress {
    port: u16,
    public_key: [u8; 32],
}

/// A loopback transport with an ephemeral, mutually pinned QUIC identity.
pub struct SwitchEndpoint(QuicEndpoint);

#[derive(Serialize, Deserialize)]
pub(crate) struct HandoffInfo {
    pub session_id: String,
    pub path: SessionPath,
    pub direct: Option<SocketAddr>,
    pub server: Option<String>,
    pub local_key: [u8; 32],
    pub peer_key: [u8; 32],
}

impl SwitchEndpoint {
    /// Opens an ephemeral local UDP listener for a single service handoff.
    pub fn new() -> Result<Self> {
        let identity = DeviceIdentity::generate()?;
        Ok(Self(QuicEndpoint::bind(
            SocketAddr::from((Ipv4Addr::LOCALHOST, 0)),
            *identity.to_seed(),
            Default::default(),
        )?))
    }

    /// Supplies the port and key only to the already authenticated local peer.
    pub fn address(&self) -> Result<SwitchEndpointAddress> {
        Ok(SwitchEndpointAddress {
            port: self.0.local_addr()?.port(),
            public_key: self.0.public_key(),
        })
    }

    /// Arranges the reverse connection using the service identity, then relays encrypted records.
    /// Dropping the future closes both links and retires all stream pumps.
    pub async fn serve(
        self,
        desktop: SwitchEndpointAddress,
        node: &Arc<Node>,
        target: SwitchTarget,
    ) -> Result<()> {
        let _activity = node.session_lease()?;
        let (local, local_stream, remote, remote_stream) =
            tokio::time::timeout(HANDOFF_TIMEOUT, async {
                let local = self
                    .0
                    .connect(
                        SocketAddr::from((Ipv4Addr::LOCALHOST, desktop.port)),
                        desktop.public_key,
                    )
                    .await?;
                let mut local_stream = local.open_stream().await?;
                let (remote, handoff, info) = open_remote(node, &target).await?;
                let info = serde_json::to_vec(&info).map_err(std::io::Error::other)?;
                local_stream.0.write_u16(info.len() as u16).await?;
                local_stream.0.write_all(&info).await?;
                local_stream.0.write_all(&target.credential).await?;
                let remote_stream = handoff.deliver(&mut local_stream.0).await?;
                let local: Arc<dyn Link> = Arc::new(local);
                let remote: Arc<dyn Link> = Arc::from(remote);
                Ok::<_, Error>((local, local_stream, remote, remote_stream))
            })
            .await
            .map_err(|_| kd_session::Error::Timeout)??;
        relay(local, local_stream, remote, remote_stream).await;
        Ok(())
    }

    pub(crate) async fn accept(
        self,
        expected: SwitchEndpointAddress,
    ) -> Result<(Box<dyn Link>, Stream, HandoffInfo, Zeroizing<Vec<u8>>)> {
        let key = PublicIdentity::from_bytes(expected.public_key)?;
        tokio::time::timeout(HANDOFF_TIMEOUT, async {
            loop {
                let link = self.0.accept().await?;
                if PublicIdentity::from_bytes(link.peer_public_key())? != key {
                    link.close("unrecognized local handoff peer");
                    continue;
                }
                let mut stream = link.accept_stream().await?;
                let length = stream.1.read_u16().await? as usize;
                if length == 0 || length > 1024 {
                    return Err(Error::Connection("invalid local handoff metadata".into()));
                }
                let mut info = vec![0; length];
                stream.1.read_exact(&mut info).await?;
                let info = serde_json::from_slice(&info).map_err(std::io::Error::other)?;
                let mut credential = Zeroizing::new(vec![0; 32]);
                stream.1.read_exact(credential.as_mut()).await?;
                return Ok((Box::new(link) as Box<dyn Link>, stream, info, credential));
            }
        })
        .await
        .map_err(|_| kd_session::Error::Timeout)?
    }
}

async fn open_remote(
    node: &Arc<Node>,
    target: &SwitchTarget,
) -> Result<(Box<dyn Link>, ControllerHandoff, HandoffInfo)> {
    let key = target.host_key;
    let interfaces = node.read_interface_snapshot().await;
    let (link, handoff, path, session_id, direct) = match &target.route {
        ReverseRoute::Direct(address) => {
            let (link, handoff, path) =
                open_direct(node, *address, OFFLINE_TOKEN, "", key, &interfaces).await?;
            (link, handoff, path, String::new(), Some(*address))
        }
        ReverseRoute::Device(id) => {
            let id = id.to_ascii_lowercase();
            let control = node.server_control().await?;
            let candidates = node.candidates_from_interfaces(&interfaces)?;
            node.register_viewer(&control, &candidates).await?;
            let plan = control.connect_request(&id, candidates).await?;
            let planned = PublicIdentity::from_bytes(
                plan.device_public_key
                    .as_slice()
                    .try_into()
                    .map_err(|_| Error::Connection("invalid device key".into()))?,
            )?;
            if planned != key {
                return Err(Error::PeerKeyChanged {
                    cached: key.fingerprint(),
                    presented: planned.fingerprint(),
                });
            }
            let token = plan
                .token
                .as_slice()
                .try_into()
                .map_err(|_| Error::Connection("invalid session token".into()))?;
            let mut paths = FuturesUnordered::new();
            if node.proxy().is_none() {
                for address in &plan.device_candidates {
                    if let (Ok(ip), Ok(port)) =
                        (address.address.parse(), u16::try_from(address.port))
                        && port != 0
                    {
                        paths.push(
                            open_direct(
                                node,
                                SocketAddr::new(ip, port),
                                token,
                                &id,
                                key,
                                &interfaces,
                            )
                            .boxed_local(),
                        );
                    }
                }
            }
            let prefer_direct = !paths.is_empty();
            let peer_id = id.as_str();
            paths.push(
                async move {
                    if prefer_direct {
                        tokio::time::sleep(Duration::from_millis(200)).await;
                    }
                    let link = control.relay_bind(&token, PeerRole::Controller).await?;
                    let path = if link.metrics().kind == TransportKind::WebSocket {
                        SessionPath::RelayWs
                    } else {
                        SessionPath::RelayQuic
                    };
                    let handoff = prove(node, &*link, peer_id, key).await?;
                    Ok((link, handoff, path))
                }
                .boxed_local(),
            );
            let mut best: Option<(Box<dyn Link>, ControllerHandoff, SessionPath)> = None;
            let mut last_error = None;
            let mut deadline = None;
            loop {
                let mut next = if let Some(deadline) = deadline {
                    tokio::time::timeout_at(deadline, paths.next())
                        .await
                        .ok()
                        .flatten()
                } else {
                    paths.next().await
                };
                if next.is_none() {
                    break;
                }
                // The handoff uses the original Control framing. Rank the
                // available paths without sending pre-selection probes.
                while let Some(result) = next {
                    match result {
                        Ok(ready)
                            if best
                                .as_ref()
                                .is_none_or(|best| ready.2.preference() < best.2.preference()) =>
                        {
                            best = Some(ready)
                        }
                        Ok(_) => {}
                        Err(error) => last_error = Some(error),
                    }
                    next = paths.next().now_or_never().flatten();
                }
                if best
                    .as_ref()
                    .is_some_and(|best| best.2.direct_route().is_some())
                    || paths.is_empty()
                {
                    break;
                }
                if best.is_some() {
                    deadline
                        .get_or_insert(tokio::time::Instant::now() + crate::race::DIRECT_WINDOW);
                }
            }
            let (link, handoff, path) = best.ok_or_else(|| {
                last_error.unwrap_or_else(|| Error::Connection("no reverse connection path".into()))
            })?;
            drop(paths);
            (link, handoff, path, plan.session_id, None)
        }
    };
    Ok((
        link,
        handoff,
        HandoffInfo {
            session_id,
            path,
            direct,
            server: node.server_address().map(str::to_owned),
            local_key: node.public_key(),
            peer_key: key.to_bytes(),
        },
    ))
}

async fn open_direct(
    node: &Node,
    address: SocketAddr,
    token: [u8; 16],
    id: &str,
    key: PublicIdentity,
    interfaces: &[InterfaceAddress],
) -> Result<(Box<dyn Link>, ControllerHandoff, SessionPath)> {
    let link = node
        .direct_endpoint()?
        .connect(address, key.to_bytes())
        .await?;
    direct_prelude(&link, token).await?;
    let handoff = prove(node, &link, id, key).await?;
    let path = *SessionPath::from_preference(
        crate::race::preference(Some(address.ip()), interfaces),
        TransportKind::Quic,
    );
    Ok((Box::new(link), handoff, path))
}

async fn prove(
    node: &Node,
    link: &dyn Link,
    id: &str,
    key: PublicIdentity,
) -> Result<ControllerHandoff> {
    tokio::time::timeout(
        Duration::from_secs(10),
        SecureSession::prepare_controller_handoff(
            link,
            SessionIdentity {
                key: &node.identity,
                id: &node.session_id(),
                name: &node.name(),
            },
            ExpectedPeer {
                id,
                public_key: Some(key),
            },
        ),
    )
    .await
    .map_err(|_| kd_session::Error::Timeout)?
    .map_err(crate::race::key_error)
}

async fn relay(
    local: Arc<dyn Link>,
    local_control: Stream,
    remote: Arc<dyn Link>,
    remote_control: Stream,
) {
    let mut streams = JoinSet::new();
    let mut datagrams = JoinSet::new();
    datagrams.spawn(datagram_copy(local.clone(), remote.clone()));
    datagrams.spawn(datagram_copy(remote.clone(), local.clone()));
    let control = copy_stream(local_control, remote_control);
    tokio::pin!(control);
    loop {
        tokio::select! {
            _ = local.closed() => break,
            _ = remote.closed() => break,
            _ = &mut control => break,
            _ = datagrams.join_next() => break,
            stream = local.accept_stream(), if streams.len() < 128 => {
                let Ok(stream) = stream else { break; };
                let peer = remote.clone();
                streams.spawn(async move { copy_stream(stream, peer.open_stream().await?).await });
            }
            stream = remote.accept_stream(), if streams.len() < 128 => {
                let Ok(stream) = stream else { break; };
                let peer = local.clone();
                streams.spawn(async move { copy_stream(stream, peer.open_stream().await?).await });
            }
            _ = streams.join_next(), if !streams.is_empty() => {}
        }
    }
}

async fn copy_stream(a: Stream, b: Stream) -> Result<()> {
    tokio::try_join!(copy(a.1, b.0), copy(b.1, a.0))?;
    Ok(())
}

async fn copy(mut reader: BoxRecvStream, mut writer: BoxSendStream) -> std::io::Result<()> {
    tokio::io::copy(&mut reader, &mut writer).await?;
    writer.shutdown().await
}

async fn datagram_copy(
    source: Arc<dyn Link>,
    destination: Arc<dyn Link>,
) -> kd_transport::Result<()> {
    loop {
        let bytes = source.recv_datagram().await?;
        match destination.send_datagram(bytes).await {
            Ok(()) | Err(kd_transport::Error::DatagramTooLarge { .. }) => {}
            Err(error) => return Err(error),
        }
    }
}
