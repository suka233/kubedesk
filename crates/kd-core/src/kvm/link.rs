use std::{net::SocketAddr, sync::Arc, time::Duration};

use ed25519_dalek::{Signature, Signer, SigningKey, VerifyingKey};
use kd_crypto::PublicIdentity;
use kd_proto::v1::{self as wire, kvm_packet::Action, session_message::Payload};
use kd_rendezvous::ControlConnection;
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

/// A direct-only keyboard sharing route supplied by the console.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct Target {
    pub(super) id: String,
    pub(super) key: Option<Key>,
    pub(super) addresses: Vec<SocketAddr>,
    pub(super) fingerprint: Option<String>,
    pub(super) server: bool,
}

impl Target {
    pub(super) async fn connect(&self, node: &Arc<Node>) -> Result<SecureSession> {
        if node.near_desktop_identity().is_some() {
            let mut target = self.clone();
            target.server &= node.near_server_matches();
            let (candidate, _) = node
                .dial_near(crate::near::Dial::Kvm(target))
                .await
                .map_err(|error| match crate::cast::status(&error) {
                    wire::CastStatus::PolicyDenied => Error::PolicyDenied,
                    _ => Error::NeedsDirect,
                })?;
            return Ok(candidate.session);
        }
        Ok(self.dial(node).await?.session)
    }

    pub(crate) async fn dial(&self, node: &Arc<Node>) -> Result<race::Candidate> {
        if node.proxy().is_some() {
            return Err(Error::NeedsDirect);
        }
        let result = tokio::time::timeout(CONNECT_TIMEOUT, async {
            let mut direct = tokio::task::JoinSet::new();
            for address in self.addresses.iter().take(8).copied() {
                let node = node.clone();
                let fingerprint = self.fingerprint.clone();
                direct.spawn(
                    async move { dial_address(&node, address, fingerprint.as_deref()).await },
                );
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
    fingerprint: Option<&str>,
) -> Result<race::Candidate> {
    let endpoint = node.direct_endpoint()?;
    let link = endpoint.connect_unpinned(address).await?;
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
    Ok(candidate)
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

async fn dial_registered(node: &Node, target: &Target) -> Result<race::Candidate> {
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
    race::race_kvm(node, attempt)
        .await
        .map_err(|_| Error::NeedsDirect)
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

pub(super) async fn exchange_hello(
    node: &Node,
    session: SecureSession,
    target: Option<&Target>,
) -> Result<(SecureSession, Remote)> {
    let remote = hello(node, &session).await.and_then(|remote| {
        if target.is_some_and(|target| {
            target
                .key
                .map_or_else(|| target.id != remote.id, |key| key != remote.key)
        }) {
            return Err(Error::Rejected);
        }
        Ok(remote)
    });
    match remote {
        Ok(remote) => Ok((session, remote)),
        Err(error) => {
            close(&session).await;
            Err(error)
        }
    }
}

async fn hello(node: &Node, session: &SecureSession) -> Result<Remote> {
    let info = session.info();
    let mut channels = vec![wire::ChannelKind::Control as i32];
    if cfg!(feature = "clipboard") {
        channels.push(wire::ChannelKind::Clipboard as i32);
    }
    if cfg!(all(feature = "clipboard", feature = "files")) {
        channels.push(wire::ChannelKind::File as i32);
    }
    let signer = (node.public_key() != info.local_identity.to_bytes()).then(|| {
        let key = SigningKey::from_bytes(&node.identity.to_seed());
        key.sign(&signing_context(info, true)).to_bytes().to_vec()
    });
    let hello = wire::Hello {
        protocol_version: kd_proto::PROTOCOL_VERSION,
        platform: crate::node::platform() as i32,
        kvm: true,
        near: signer.map(|proof| {
            Box::new(wire::NearHello {
                signing_key: node.public_key().to_vec(),
                signing_proof: proof,
                ..Default::default()
            })
        }),
        capabilities: Some(wire::Capabilities {
            channels,
            ..Default::default()
        }),
        ..Default::default()
    };
    let payload = tokio::time::timeout(HELLO_TIMEOUT, async {
        session
            .control_sender()
            .send(race::message(Payload::Hello(hello)))
            .await?;
        session.recv_control().await
    })
    .await
    .map_err(|_| Error::Unsupported)??
    .payload;
    let hello = match payload {
        Some(Payload::Hello(hello)) => hello,
        Some(Payload::Close(_)) => {
            // Give the automatic Close acknowledgement time to drain.
            session.shutdown().await;
            return Err(Error::Unsupported);
        }
        _ => return Err(Error::Unsupported),
    };
    kd_session::core::validate_hello(&hello)?;
    match hello
        .near
        .as_ref()
        .map_or(wire::NearStatus::Unspecified, |near| near.status())
    {
        wire::NearStatus::AppClosed => return Err(Error::AppClosed),
        wire::NearStatus::PolicyDenied => return Err(Error::PolicyDenied),
        wire::NearStatus::Unspecified => {}
    }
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
    let key = match &hello.near {
        None => info.peer_identity.to_bytes(),
        Some(near) => {
            let key: Key = near
                .signing_key
                .as_slice()
                .try_into()
                .map_err(|_| Error::Rejected)?;
            PublicIdentity::from_bytes(key).map_err(|_| Error::Rejected)?;
            let signature =
                Signature::from_slice(&near.signing_proof).map_err(|_| Error::Rejected)?;
            VerifyingKey::from_bytes(&key)
                .map_err(|_| Error::Rejected)?
                .verify_strict(&signing_context(info, false), &signature)
                .map_err(|_| Error::Rejected)?;
            key
        }
    };
    Ok(Remote {
        key,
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
}

fn signing_context(info: &kd_session::runtime::SessionInfo, local: bool) -> Vec<u8> {
    let mut context = b"kubedesk/input-sharing/signing-key/1".to_vec();
    context.extend_from_slice(&info.handshake_hash);
    let (signer, verifier) = if local {
        (info.local_identity, info.peer_identity)
    } else {
        (info.peer_identity, info.local_identity)
    };
    context.extend_from_slice(signer.as_bytes());
    context.extend_from_slice(verifier.as_bytes());
    context
}

pub(super) fn packet(id: u64, action: Action) -> wire::KvmPacket {
    wire::KvmPacket {
        transfer_id: id,
        action: Some(action),
    }
}

pub(super) async fn close(session: &SecureSession) {
    if session.end() == SessionEnd::Open {
        let _ = session.close(wire::CloseReason::Normal).await;
    }
    session.shutdown().await;
}

pub(super) fn retire(session: SecureSession) {
    tokio::task::spawn_local(async move { close(&session).await });
}

/// Reports the selected registered KVM link through its controlled device.
pub(crate) fn report_registered(
    node: &Node,
    session: &SecureSession,
    session_id: &str,
    control: Arc<ControlConnection>,
) {
    let mut end = session.ended();
    let traffic = session.traffic();
    let session_id = session_id.to_owned();
    let hosted = node.track_hosted_session(Some(session_id.clone()));
    tokio::spawn(async move {
        let mut report = wire::SessionReport {
            session_id,
            path: "direct".into(),
            bytes: traffic.total_bytes().min(i64::MAX as u64),
            ..Default::default()
        };
        if !matches!(
            tokio::time::timeout(
                Duration::from_secs(1),
                control.report_session(report.clone())
            )
            .await,
            Ok(Ok(()))
        ) {
            tracing::debug!(session_id = %report.session_id, "KVM session start report unavailable");
        }
        let _ = end.wait_for(|state| *state != SessionEnd::Open).await;
        drop(hosted);
        report.ended = true;
        report.bytes = traffic.total_bytes().min(i64::MAX as u64);
        if let Err(error) = control.report_session(report).await {
            tracing::debug!(%error, "KVM session end report unavailable");
        }
    });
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
    let close_locally = loop {
        if *end.borrow() != SessionEnd::Open {
            break false;
        }
        tokio::select! {
            message = session.recv_control() => match message {
                Ok(wire::SessionMessage { payload: Some(Payload::Kvm(packet)) }) => {
                    if events.try_send(super::Network::Packet(serial, packet)).is_err() { break true }
                }
                Ok(wire::SessionMessage { payload: None }) => {}
                Ok(wire::SessionMessage { payload: Some(Payload::Close(_)) }) => break false,
                _ => break true,
            },
            packet = outgoing.recv() => {
                let Some(packet) = packet else {
                    break true;
                };
                // Drain any final roster or rejection before retiring the link.
                let flush = packet.transfer_id == 0;
                let message = race::message(Payload::Kvm(packet));
                if flush {
                    if !matches!(tokio::time::timeout(Duration::from_millis(200), sender.send_wait(message)).await, Ok(Ok(()))) { break true }
                } else if sender.try_send(message).is_err() { break true }
            },
            channel = session.accept_channel() => {
                let Ok(channel) = channel else { break true };
                #[cfg(feature = "clipboard")]
                clipboard.channel(channel, events.clone(), serial);
                #[cfg(not(feature = "clipboard"))]
                drop(channel);
            },
            _ = end.changed() => break false,
            _ = session.physical_link_closed() => break false,
        }
    };
    tokio::join!(
        async {
            if close_locally {
                close(&session).await;
            } else {
                session.shutdown().await;
            }
        },
        async {
            let _ = events.send(super::Network::Disconnected(serial)).await;
        },
    );
}
