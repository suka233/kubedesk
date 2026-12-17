use std::{net::SocketAddr, sync::Arc, time::Duration};

use kd_crypto::PublicIdentity;
use kd_proto::v1::{self as wire, kvm_packet::Action, session_message::Payload};
use kd_session::{Role, SecureSession, runtime::SessionEnd};
use kd_transport::{Link, quic::QuicLink};
use tokio::sync::mpsc;

use crate::{
    ConnectionPath, DirectRoute, Node, SessionPath,
    node::{KVM_TOKEN, direct_prelude},
    race::{self, Attempt},
};

use super::{Error, Key, Result};

pub(super) const CONNECT_TIMEOUT: Duration = Duration::from_secs(8);
const HELLO_TIMEOUT: Duration = Duration::from_secs(4);

#[derive(Clone, Debug)]
pub(super) struct Target {
    pub id: String,
    pub key: Option<Key>,
    pub addresses: Vec<SocketAddr>,
    pub fingerprint: Option<String>,
    pub server: bool,
}

impl Target {
    pub async fn connect(&self, node: &Arc<Node>) -> Result<SecureSession> {
        if node.proxy().is_some() {
            return Err(Error::NeedsDirect);
        }
        let result = tokio::time::timeout(CONNECT_TIMEOUT, async {
            let mut direct = tokio::task::JoinSet::new();
            for address in self.addresses.iter().take(8).copied() {
                let node = node.clone();
                let fingerprint = self.fingerprint.clone();
                let key = self.key;
                direct.spawn(async move {
                    dial_address(&node, address, key, fingerprint.as_deref()).await
                });
            }
            let server = async {
                if self.server {
                    dial_registered(node, self).await
                } else {
                    std::future::pending().await
                }
            };
            tokio::pin!(server);
            let mut server_pending = self.server;
            let mut failure = Error::NeedsDirect;
            while !direct.is_empty() || server_pending {
                tokio::select! {
                    result = direct.join_next(), if !direct.is_empty() => {
                        if let Some(Ok(Ok(session))) = result { return Ok(session) }
                    }
                    result = &mut server, if server_pending => {
                        match result {
                            Ok(session) => return Ok(session),
                            Err(error) => failure = error,
                        }
                        server_pending = false;
                    }
                }
            }
            Err(failure)
        })
        .await;
        result.unwrap_or(Err(Error::NeedsDirect))
    }
}

fn local_path(candidate: &mut race::Candidate, address: SocketAddr) -> Result<()> {
    if address.ip().to_canonical().is_loopback() {
        candidate.path = SessionPath::Direct(DirectRoute::Lan);
    }
    if !race::kvm_direct(candidate.path, Some(address.ip())) {
        return Err(Error::NeedsDirect);
    }
    Ok(())
}

async fn dial_address(
    node: &Node,
    address: SocketAddr,
    key: Option<Key>,
    fingerprint: Option<&str>,
) -> Result<SecureSession> {
    let endpoint = node.direct_endpoint()?;
    let link = if let Some(key) = key {
        endpoint.connect(address, key).await?
    } else {
        endpoint.connect_unpinned(address).await?
    };
    let observed =
        PublicIdentity::from_bytes(link.peer_public_key()).map_err(crate::Error::from)?;
    if fingerprint.is_some_and(|fingerprint| observed.fingerprint() != fingerprint) {
        return Err(Error::Rejected);
    }
    direct_prelude(&link, KVM_TOKEN).await?;
    let interfaces = node.read_interface_snapshot().await;
    let mut candidate = race::handshake(
        node,
        Box::new(link),
        Role::Controller,
        "",
        Some(observed),
        "input-sharing",
        Some(&interfaces),
    )
    .await?;
    local_path(&mut candidate, address)?;
    race::select_kvm(&candidate.session, candidate.path).await?;
    Ok(candidate.session)
}

pub(super) async fn accept_address(node: &Node, link: QuicLink) -> Result<SecureSession> {
    let address = link.metrics().peer_addr.ok_or(Error::NeedsDirect)?;
    if !node.stored_host_security().allows(Some(address.ip())) {
        return Err(Error::PolicyDenied);
    }
    let key = PublicIdentity::from_bytes(link.peer_public_key()).map_err(crate::Error::from)?;
    let interfaces = node.read_interface_snapshot().await;
    let mut candidate = race::handshake(
        node,
        Box::new(link),
        Role::Device,
        "",
        Some(key),
        "input-sharing",
        Some(&interfaces),
    )
    .await?;
    local_path(&mut candidate, address)?;
    race::await_selection(&mut candidate).await?;
    if !candidate.kvm {
        return Err(Error::Unsupported);
    }
    Ok(candidate.session)
}

async fn dial_registered(node: &Node, target: &Target) -> Result<SecureSession> {
    let scope = node.server_address().ok_or(Error::NeedsDirect)?;
    let control = node.server_control().await?;
    let interfaces = node.read_interface_snapshot().await;
    let candidates = node.candidates_from_interfaces(&interfaces)?;
    node.register_viewer(&control, &candidates).await?;
    let plan = control
        .connect_request_with_code(&target.id, candidates, String::new())
        .await
        .map_err(crate::Error::from)?;
    let key = PublicIdentity::from_bytes(
        plan.device_public_key
            .as_slice()
            .try_into()
            .map_err(|_| Error::Rejected)?,
    )
    .map_err(crate::Error::from)?;
    if target
        .key
        .is_some_and(|expected| expected != key.to_bytes())
    {
        return Err(Error::Rejected);
    }
    let attempt = Attempt {
        role: Role::Controller,
        token: plan
            .token
            .as_slice()
            .try_into()
            .map_err(|_| Error::Rejected)?,
        peer_key: key,
        peer_id: &target.id,
        candidates: &plan.device_candidates,
        interfaces: &interfaces,
        control: &control,
        path: ConnectionPath::DirectOnly,
        scope,
        session_id: &plan.session_id,
    };
    Ok(race::race_kvm(node, attempt)
        .await
        .map_err(|_| Error::NeedsDirect)?
        .session)
}

#[derive(Clone)]
pub(super) struct Remote {
    pub key: Key,
    pub id: String,
    pub name: String,
    pub fingerprint: String,
    pub sas: String,
    pub platform: wire::Platform,
    #[cfg(feature = "clipboard")]
    pub clipboard: bool,
    #[cfg(feature = "clipboard")]
    pub files: bool,
}

pub(super) async fn hello(session: &SecureSession) -> Result<Remote> {
    let info = session.info();
    let mut channels = vec![wire::ChannelKind::Control as i32];
    if cfg!(feature = "clipboard") {
        channels.push(wire::ChannelKind::Clipboard as i32);
    }
    if cfg!(all(feature = "clipboard", feature = "files")) {
        channels.push(wire::ChannelKind::File as i32);
    }
    let hello = wire::Hello {
        protocol_version: kd_proto::PROTOCOL_VERSION,
        platform: crate::node::platform() as i32,
        kvm: true,
        capabilities: Some(wire::Capabilities {
            channels,
            ..Default::default()
        }),
        ..Default::default()
    };
    tokio::time::timeout(HELLO_TIMEOUT, async {
        session
            .control_sender()
            .send(race::message(Payload::Hello(hello)))
            .await?;
        let payload = session.recv_control().await?.payload;
        let Some(Payload::Hello(hello)) = payload else {
            return Err(Error::Unsupported);
        };
        kd_session::core::validate_hello(&hello)?;
        if !hello.kvm || !hello.requested_permissions.is_empty() {
            return Err(Error::Unsupported);
        }
        #[cfg(feature = "clipboard")]
        let supports = |kind: wire::ChannelKind| {
            hello
                .capabilities
                .as_ref()
                .is_some_and(|caps| caps.channels.contains(&(kind as i32)))
        };
        Ok(Remote {
            key: info.peer_identity.to_bytes(),
            id: info.peer.id.clone(),
            name: info.peer.name.clone(),
            fingerprint: info.peer_identity.fingerprint(),
            sas: info.sas.clone(),
            platform: hello.platform(),
            #[cfg(feature = "clipboard")]
            clipboard: supports(wire::ChannelKind::Clipboard),
            #[cfg(feature = "clipboard")]
            files: cfg!(feature = "files") && supports(wire::ChannelKind::File),
        })
    })
    .await
    .unwrap_or(Err(Error::Unsupported))
}

pub(super) fn packet(id: u64, action: Action) -> wire::KvmPacket {
    wire::KvmPacket {
        transfer_id: id,
        action: Some(action),
    }
}

pub(super) async fn drive(
    session: Arc<SecureSession>,
    mut outgoing: mpsc::Receiver<wire::KvmPacket>,
    events: mpsc::Sender<super::Network>,
    serial: u64,
    #[cfg(feature = "clipboard")] clipboard: Arc<super::clipboard::State>,
) {
    let sender = session.control_sender();
    let mut end = session.ended();
    while *end.borrow() == SessionEnd::Open {
        tokio::select! {
            message = session.recv_control() => match message {
                Ok(wire::SessionMessage { payload: Some(Payload::Kvm(packet)) }) => {
                    if events.try_send(super::Network::Packet(serial, packet)).is_err() { break }
                }
                Ok(wire::SessionMessage { payload: None }) => {}
                _ => break,
            },
            packet = outgoing.recv() => {
                let Some(packet) = packet else {
                    // Drain any final roster or rejection before retiring the link.
                    let _ = tokio::time::timeout(Duration::from_millis(500), session.close(wire::CloseReason::Normal)).await;
                    break;
                };
                let flush = packet.transfer_id == 0;
                let message = race::message(Payload::Kvm(packet));
                if flush {
                    if !matches!(tokio::time::timeout(Duration::from_millis(200), sender.send_wait(message)).await, Ok(Ok(()))) { break }
                } else if sender.try_send(message).is_err() { break }
            },
            channel = session.accept_channel() => {
                let Ok(channel) = channel else { break };
                #[cfg(feature = "clipboard")]
                clipboard.channel(channel, events.clone(), serial);
                #[cfg(not(feature = "clipboard"))]
                drop(channel);
            },
            _ = end.changed() => break,
            _ = session.physical_link_closed() => break,
            else => break,
        }
    }
    tokio::join!(session.shutdown(), async {
        let _ = events.send(super::Network::Disconnected(serial)).await;
    });
}
