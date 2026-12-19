use super::*;
use bytes::BytesMut;
use ed25519_dalek::{Signature, Signer, SigningKey, VerifyingKey};
use std::{
    collections::BTreeSet,
    time::{SystemTime, UNIX_EPOCH},
};
use wire::{KvmAdmission, KvmGroup, KvmPair, KvmPairFailure, kvm_packet::Action};

const FIRST_REDIAL: Duration = Duration::from_secs(5);
const MAX_REDIAL: Duration = Duration::from_secs(300);

pub(super) struct Redial {
    delay: Duration,
    next: Instant,
}

fn membership(group: &KvmGroup) -> (&[u8], BTreeSet<(&[u8], &str)>) {
    (
        &group.id,
        group
            .members
            .iter()
            .map(|member| (member.public_key.as_slice(), member.device_id.as_str()))
            .collect(),
    )
}

async fn send_connection(network: &mpsc::Sender<Network>, event: Network) {
    if let Err(mpsc::error::SendError(Network::Connected { session, .. })) =
        network.send(event).await
    {
        link::close(&session).await;
    }
}

async fn receive_connection(
    node: &Node,
    network: &mpsc::Sender<Network>,
    session: SecureSession,
    via_server: bool,
) {
    if let Ok((session, remote)) = link::exchange_hello(node, session, None).await {
        send_connection(
            network,
            Network::Connected {
                session: Box::new(session),
                remote,
                invitation: None,
                via_server,
                target: None,
            },
        )
        .await;
    }
}

fn pair_failure(error: &Error) -> KvmPairFailure {
    match error {
        Error::InvitationDeclined | Error::InvitationExpired => KvmPairFailure::Unspecified,
        Error::AccessibilityMissing => KvmPairFailure::AccessibilityMissing,
        Error::DesktopUnavailable => KvmPairFailure::DesktopUnavailable,
        Error::GroupFull => KvmPairFailure::GroupFull,
        Error::AlreadyGrouped => KvmPairFailure::AlreadyGrouped,
        Error::PolicyDenied => KvmPairFailure::PolicyDenied,
        _ => KvmPairFailure::Unavailable,
    }
}

fn pair_error(failure: KvmPairFailure) -> Error {
    match failure {
        KvmPairFailure::Unspecified => Error::InvitationDeclined,
        KvmPairFailure::AccessibilityMissing => Error::AccessibilityMissing,
        KvmPairFailure::DesktopUnavailable => Error::DesktopUnavailable,
        KvmPairFailure::GroupFull => Error::GroupFull,
        KvmPairFailure::AlreadyGrouped => Error::AlreadyGrouped,
        KvmPairFailure::PolicyDenied => Error::PolicyDenied,
        KvmPairFailure::Unavailable => Error::JoinUnavailable,
    }
}

fn pair_refusal(failure: KvmPairFailure) -> wire::KvmPacket {
    link::packet(
        0,
        Action::Ack(wire::KvmAck {
            pair_failure: failure as i32,
            ..Default::default()
        }),
    )
}

fn proof(group: &[u8], introducer: Key, joiner: Key, joining: bool) -> Vec<u8> {
    let mut message = b"input-sharing-admission-v1\0".to_vec();
    message.extend_from_slice(group);
    message.extend_from_slice(&introducer);
    message.extend_from_slice(&joiner);
    message.push(u8::from(joining));
    message
}

fn verify(key: Key, proof: &[u8], signature: &[u8]) -> bool {
    VerifyingKey::from_bytes(&key).is_ok_and(|key| {
        Signature::from_slice(signature)
            .is_ok_and(|signature| key.verify_strict(proof, &signature).is_ok())
    })
}

fn clock_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64
}

fn roster_verified(group: &KvmGroup) -> bool {
    if !layout::group_valid(group) || group.admissions.len() > 256 || group.founder_key.len() != 32
    {
        return false;
    }
    let Ok(founder) = Key::try_from(group.founder_key.as_slice()) else {
        return false;
    };
    let mut linked = BTreeSet::from([founder]);
    for entry in &group.admissions {
        let Ok(introducer) = Key::try_from(entry.introducer_key.as_slice()) else {
            return false;
        };
        let Ok(joiner) = Key::try_from(entry.member_key.as_slice()) else {
            return false;
        };
        if !linked.contains(&introducer)
            || !linked.insert(joiner)
            || !verify(
                introducer,
                &proof(&group.id, introducer, joiner, false),
                &entry.invite_signature,
            )
            || !verify(
                joiner,
                &proof(&group.id, introducer, joiner, true),
                &entry.join_signature,
            )
        {
            return false;
        }
    }
    group
        .members
        .iter()
        .all(|member| linked.contains(member.public_key.as_slice()))
        && group
            .removed_keys
            .iter()
            .all(|key| linked.contains(key.as_slice()))
}

pub(super) fn decode(bytes: &[u8]) -> Option<KvmGroup> {
    let mut framed = BytesMut::from(bytes);
    let group = kd_proto::framing::decode_message(&mut framed).ok()??;
    (framed.is_empty() && roster_verified(&group)).then_some(group)
}

impl Actor {
    fn sign(&self, group: &[u8], introducer: Key, joiner: Key, joining: bool) -> Result<Vec<u8>> {
        let node = self.node.upgrade().ok_or(Error::Unsupported)?;
        let key = SigningKey::from_bytes(&node.identity.to_seed());
        Ok(key
            .sign(&proof(group, introducer, joiner, joining))
            .to_bytes()
            .to_vec())
    }

    pub(super) fn candidate_values(&self) -> Vec<Value> {
        let Some(node) = self.node.upgrade() else {
            return Vec::new();
        };
        let candidate = |id: &str| {
            id != self.local.device_id && !node.is_own_near_id(id) && !self.group_has_id(id)
        };
        let mut values = BTreeMap::new();
        for device in &self.lan {
            if candidate(&device.id) {
                values.insert(device.id.clone(), json!({
                    "deviceId": device.id, "name": device.name, "platform": "unknown", "sameAccount": false,
                }));
            }
        }
        for device in self.account.values() {
            if candidate(&device.id) {
                values.insert(device.id.clone(), json!({
                    "deviceId": device.id, "name": device.name, "platform": device.platform, "sameAccount": device.same_account,
                }));
            }
        }
        values.into_values().collect()
    }

    fn group_has_id(&self, id: &str) -> bool {
        self.group
            .as_ref()
            .is_some_and(|group| group.members.iter().any(|member| member.device_id == id))
    }

    fn can_replace_group(&self, inviter_id: &str) -> bool {
        self.group
            .as_ref()
            .is_some_and(|group| group.members.len() == 1)
            || self.group_has_id(inviter_id)
    }

    fn full(&self) -> bool {
        self.group
            .as_ref()
            .is_some_and(|group| group.members.len() >= layout::MAX_MEMBERS)
    }

    pub(super) fn refresh_desktop(&mut self) {
        let desktop_changed = self.desktop.refresh_displays();
        let Some(node) = self.node.upgrade() else {
            return;
        };
        let canonical = node.near_desktop_identity().map(|identity| identity.id);
        let local_id = canonical.or_else(|| self.group.is_none().then(|| node.session_id()));
        let changed_id = local_id.is_some_and(|id| {
            if self.local.device_id == id || self.group_has_id(&id) {
                return false;
            }
            self.local.device_id = id;
            true
        });
        let name = node.name();
        let changed_name = self.local.name != name;
        self.local.name = name;
        if !desktop_changed && !self.local.screens.is_empty() && !changed_name && !changed_id {
            return;
        }
        self.end_transfer("displays_changed", None);
        let mut screens = self
            .desktop
            .displays()
            .iter()
            .map(desktop::screen)
            .collect::<Vec<_>>();
        if screens.is_empty() {
            return;
        }
        for screen in &mut screens {
            if let Some(previous) = self
                .local
                .screens
                .iter()
                .find(|previous| previous.display_id == screen.display_id)
            {
                screen.x = previous.x;
                screen.y = previous.y;
            }
        }
        self.local.screens = screens;
        if let Some(mut group) = self.group.clone()
            && let Some(member) = group
                .members
                .iter_mut()
                .find(|member| member.public_key == self.key)
            && (member.screens != self.local.screens
                || member.name != self.local.name
                || member.device_id != self.local.device_id)
        {
            *member = self.local.clone();
            if let Err(error) = self.edit_group(group) {
                tracing::warn!(%error, "could not update sharing display inventory");
            }
        }
    }

    pub(super) fn discover(&mut self, now: Instant) {
        if !self.desktop.advertise_lan() {
            self.redial(now);
            return;
        }
        let Some(node) = self.node.upgrade() else {
            return;
        };
        if node.service_owns_kvm() {
            node.set_service_kvm_ready(true);
        } else if node.near_uses_service() {
            self.advertisement.take();
            self.advertisement_id.take();
        } else if self.advertisement_id.as_deref() != Some(&node.session_id())
            && let Ok(address) = node.local_addr()
        {
            let id = node.session_id();
            match kd_assist::lan::advertise(&id, &node.name(), &node.fingerprint(), address.port())
            {
                Ok(advertisement) => {
                    self.advertisement = Some(advertisement);
                    self.advertisement_id = Some(id);
                }
                Err(error) => tracing::debug!(%error, "could not advertise input sharing"),
            }
        }
        let network = self.network.clone();
        tokio::task::spawn_local(async move {
            if let Ok(devices) = node.discover_lan(Duration::from_secs(1)).await {
                let _ = network.send(Network::Discovered(devices)).await;
            }
        });
        self.redial(now);
    }

    fn target(&self, id: &str, key: Option<Key>) -> Option<link::Target> {
        let node = self.node.upgrade()?;
        let mut addresses = Vec::new();
        for hint in self.lan.iter().filter(|hint| hint.id == id) {
            addresses.extend_from_slice(&hint.addresses);
        }
        if let Some(address) = key.and_then(|key| self.last_paths.get(&key)) {
            addresses.push(*address);
        }
        addresses.sort_unstable();
        addresses.dedup();
        let server =
            node.server_address().is_some() && (self.account.contains_key(id) || key.is_some());
        if addresses.is_empty() && !server {
            return None;
        }
        let fingerprint = self
            .lan
            .iter()
            .find(|hint| hint.id == id)
            .map(|hint| hint.fingerprint.clone());
        Some(link::Target {
            id: id.into(),
            key,
            addresses,
            fingerprint,
            server,
        })
    }

    fn redial(&mut self, now: Instant) {
        let peers = self
            .group
            .iter()
            .flat_map(|group| &group.members)
            .filter_map(|member| {
                let key = Key::try_from(member.public_key.as_slice()).ok()?;
                if key == self.key
                    || self.connecting.contains_key(&member.device_id)
                    || self.peers.values().any(|peer| peer.remote.key == key)
                    || self
                        .redials
                        .get(&key)
                        .is_some_and(|redial| now < redial.next)
                {
                    return None;
                }
                self.target(&member.device_id, Some(key))
                    .map(|target| (key, target))
            })
            .collect::<Vec<_>>();
        for (key, target) in peers {
            // Keep the retry deadline until the peer has rejoined the roster.
            let delay = self
                .redials
                .get(&key)
                .map_or(FIRST_REDIAL, |redial| (redial.delay * 2).min(MAX_REDIAL));
            self.redials.insert(
                key,
                Redial {
                    delay,
                    next: now + delay,
                },
            );
            self.dial(target, None);
        }
    }

    fn dial(&mut self, target: link::Target, invitation: Option<Invite>) {
        let Some(node) = self.node.upgrade() else {
            return;
        };
        let id = target.id.clone();
        self.connecting.insert(id.clone(), Instant::now());
        let network = self.network.clone();
        tokio::task::spawn_local(async move {
            let result = async {
                let session = target.connect(&node).await?;
                link::exchange_hello(&node, session, Some(&target)).await
            }
            .await;
            let event = match result {
                Ok((session, remote)) => Network::Connected {
                    session: Box::new(session),
                    remote,
                    invitation,
                    via_server: false,
                    target: Some(id),
                },
                Err(error) => Network::Failed {
                    target: id,
                    invitation,
                    error,
                },
            };
            send_connection(&network, event).await;
        });
    }

    pub(super) fn invite(&mut self, device_id: String, reply: Reply) {
        tracing::info!(peer_id = %device_id, "KVM invitation started");
        let result = (|| {
            self.permitted()?;
            if self.full() {
                return Err(Error::GroupFull);
            }
            self.status = self.desktop.status();
            if self.status.locked {
                return Err(Error::DesktopUnavailable);
            }
            if self.local.device_id == device_id
                || self.group_has_id(&device_id)
                || self.connecting.contains_key(&device_id)
                || self.peers.values().any(|peer| peer.request.is_some())
            {
                return Err(Error::Rejected);
            }
            if !layout::member_valid(&self.local) {
                return Err(Error::Unsupported);
            }
            let target = self.target(&device_id, None).ok_or(Error::NeedsDirect)?;
            let group_id = match &self.group {
                Some(group) => group.id.clone(),
                None => {
                    let mut random = vec![0; 16];
                    getrandom::getrandom(&mut random)
                        .map_err(|error| std::io::Error::other(error.to_string()))?;
                    random
                }
            };
            Ok((target, group_id))
        })();
        match result {
            Ok((target, group_id)) => {
                self.redials.clear();
                self.dial(
                    target,
                    Some(Invite {
                        group_id,
                        target: device_id,
                        reply,
                    }),
                );
            }
            Err(error) => {
                tracing::info!(peer_id = %device_id, %error, "KVM invitation failed");
                let _ = reply.send(Err(error));
            }
        }
    }

    pub(super) fn accept_session(&self, session: SecureSession, via_server: bool) {
        let Ok(permit) = self.accepting.clone().try_acquire_owned() else {
            link::retire(session);
            return;
        };
        let network = self.network.clone();
        let Some(node) = self.node.upgrade() else {
            link::retire(session);
            return;
        };
        tokio::task::spawn_local(async move {
            let _permit = permit;
            receive_connection(&node, &network, session, via_server).await;
        });
    }

    pub(super) fn accept_link(&self, link: QuicLink) {
        let Ok(permit) = self.accepting.clone().try_acquire_owned() else {
            return;
        };
        let Some(node) = self.node.upgrade() else {
            return;
        };
        if node.near_desktop_identity().is_some() {
            return;
        }
        let network = self.network.clone();
        tokio::task::spawn_local(async move {
            let _permit = permit;
            if let Ok(Ok(session)) =
                tokio::time::timeout(link::CONNECT_TIMEOUT, link::accept_address(&node, link)).await
            {
                receive_connection(&node, &network, session, false).await;
            }
        });
    }

    pub(super) fn network(&mut self, event: Network) {
        match event {
            Network::Failed {
                target,
                invitation,
                error,
            } => {
                self.connecting.remove(&target);
                if let Some(invite) = invitation {
                    invite.finish(Err(error));
                }
            }
            Network::Discovered(devices) => {
                let own = self.node.upgrade().map(|node| node.fingerprint());
                let devices = devices
                    .into_iter()
                    .filter(|device| Some(&device.fingerprint) != own.as_ref())
                    .collect::<Vec<_>>();
                for member in self.group.iter().flat_map(|group| &group.members) {
                    if devices
                        .iter()
                        .filter(|device| device.id == member.device_id)
                        .any(|device| {
                            device.addresses.iter().any(|address| {
                                !self.lan.iter().any(|hint| {
                                    hint.id == device.id
                                        && hint.fingerprint == device.fingerprint
                                        && hint.addresses.contains(address)
                                })
                            })
                        })
                    {
                        self.redials.remove(member.public_key.as_slice());
                    }
                }
                self.lan = devices;
                if self.enabled() {
                    self.redial(Instant::now());
                }
            }
            Network::Connected {
                session,
                remote,
                invitation,
                via_server,
                target,
            } => {
                if let Some(target) = target {
                    self.connecting.remove(&target);
                }
                self.attach(*session, remote, invitation, via_server);
            }
            Network::Disconnected(serial) => self.disconnect(serial),
            #[cfg(feature = "clipboard")]
            Network::Clipboard(link, offer) => self.incoming_clipboard(link, offer),
            Network::Packet(serial, packet) => {
                if self.enabled() && self.peers.contains_key(&serial) {
                    if packet.transfer_id == 0 {
                        match packet.action {
                            Some(Action::Pair(pair)) => self.pair(serial, pair),
                            Some(Action::Group(group)) => self.receive_group(serial, group),
                            Some(Action::Ack(ack)) => self.pair_answer(serial, ack),
                            _ => self.disconnect(serial),
                        }
                    } else {
                        self.transfer_message(serial, packet);
                    }
                }
            }
        }
    }

    fn attach(
        &mut self,
        session: SecureSession,
        remote: link::Remote,
        invitation: Option<Invite>,
        via_server: bool,
    ) {
        if !self.enabled()
            || self.peers.len() >= LINK_LIMIT
            || remote.key == self.key
            || invitation.is_some() && (self.status.locked || !layout::member_valid(&self.local))
        {
            if let Some(invite) = invitation {
                let error = if self.status.locked {
                    Error::DesktopUnavailable
                } else {
                    Error::JoinUnavailable
                };
                invite.finish(Err(error));
            }
            link::retire(session);
            return;
        }
        let preferred =
            (session.info().role == kd_session::Role::Controller) == (self.key < remote.key);
        if let Some((&serial, existing)) = self
            .peers
            .iter()
            .find(|(_, peer)| peer.remote.key == remote.key)
        {
            // Both members can discover each other at once. Keep the same
            // connection at both ends, while protecting approvals and active use.
            if !preferred
                || existing.preferred
                || existing.request.is_some()
                || existing.approval.is_some()
                || existing.approved_group.is_some()
                || self.switching.link() == Some(serial)
            {
                if let Some(invite) = invitation {
                    invite.finish(Err(Error::JoinUnavailable));
                }
                link::retire(session);
                return;
            }
            self.disconnect(serial);
        }
        let approved_group = self
            .prefs
            .consents
            .iter()
            .find(|consent| consent.peer == remote.key && consent.expires_ms > clock_ms())
            .map(|consent| consent.group.clone());
        if let Some(address) = session.network_peer_address() {
            self.last_paths.insert(remote.key, address);
        }
        let serial = self.next_id();
        let (outgoing, messages) = mpsc::channel(256);
        let invite_group = invitation
            .as_ref()
            .map_or_else(Vec::new, |invite| invite.group_id.clone());
        let invite_signature = if invite_group.is_empty() {
            Vec::new()
        } else {
            match self.sign(&invite_group, self.key, remote.key, false) {
                Ok(signature) => signature,
                Err(error) => {
                    if let Some(invite) = invitation {
                        invite.finish(Err(error));
                    }
                    link::retire(session);
                    return;
                }
            }
        };
        let send_profile = invitation.is_some()
            || approved_group.is_some()
            || self
                .group
                .as_ref()
                .is_some_and(|group| layout::member(group, &remote.key).is_some());
        let session = Arc::new(session);
        #[cfg(feature = "clipboard")]
        let clipboard = clipboard::Sharing::new(&session);
        #[cfg(feature = "clipboard")]
        let sharing = clipboard.0.clone();
        let peer = Peer {
            #[cfg(test)]
            session: Arc::downgrade(&session),
            remote,
            outgoing,
            #[cfg(feature = "clipboard")]
            clipboard,
            profile: None,
            profile_sent: send_profile,
            request: invitation,
            approval: None,
            approved_group,
            authorized: false,
            via_server,
            preferred,
            deadline: Instant::now() + APPROVAL_WINDOW,
        };
        self.peers.insert(serial, peer);
        let pair = KvmPair {
            member: Some(self.local.clone()),
            invite_group,
            invite_signature,
        };
        if send_profile {
            self.send(serial, link::packet(0, Action::Pair(pair)));
        }
        tokio::task::spawn_local(link::drive(
            session,
            messages,
            self.network.clone(),
            serial,
            #[cfg(feature = "clipboard")]
            sharing,
        ));
    }

    fn pair(&mut self, serial: u64, pair: KvmPair) {
        let Some(peer) = self.peers.get(&serial) else {
            return;
        };
        let Some(member) = pair.member.as_ref() else {
            self.disconnect(serial);
            return;
        };
        let key = peer.remote.key;
        if peer.profile.is_some()
            || !layout::member_valid(member)
            || member.public_key != key
            || member.platform() != peer.remote.platform
        {
            self.disconnect(serial);
            return;
        }
        let automatically = peer.via_server
            && self
                .group
                .as_ref()
                .is_none_or(|group| group.id == pair.invite_group)
            && self
                .account
                .get(&peer.remote.id)
                .is_some_and(|candidate| candidate.same_account);
        let requested_group = if pair.invite_group.is_empty() {
            peer.approved_group.as_ref()
        } else {
            Some(&pair.invite_group)
        };
        let known_group = self
            .group
            .as_ref()
            .filter(|group| {
                layout::member(group, &key).is_some()
                    && requested_group.is_none_or(|id| id == &group.id)
            })
            .cloned();
        let Some(peer) = self.peers.get_mut(&serial) else {
            return;
        };
        peer.profile = Some(member.clone());
        if let Some(group) = known_group {
            self.send(serial, link::packet(0, Action::Group(group)));
            return;
        }
        if pair.invite_group.is_empty() {
            if peer.request.is_none() && peer.approved_group.is_none() {
                let previous = self
                    .prefs
                    .withdrawals
                    .iter()
                    .rev()
                    .filter_map(|data| decode(data))
                    .find(|group| layout::member(group, &key).is_some());
                if let Some(group) = previous {
                    self.send_profile(serial);
                    self.send(serial, link::packet(0, Action::Group(group)));
                }
                self.disconnect(serial);
            }
            return;
        }
        if member.device_id != peer.remote.id
            || pair.invite_group.len() != 16
            || !verify(
                key,
                &proof(&pair.invite_group, key, self.key, false),
                &pair.invite_signature,
            )
            || self.prefs.retired.contains(&pair.invite_group)
            || self.group.as_ref().is_some_and(|group| {
                group.removed_keys.contains(&key.to_vec())
                    && (group.id == pair.invite_group || !self.can_replace_group(&member.device_id))
            })
        {
            self.reject_pair(serial, &Error::Invalid);
            return;
        }
        if let Err(error) = self.join_ready(&pair.invite_group, &member.device_id) {
            self.reject_pair(serial, &error);
            return;
        }
        let expires = Instant::now() + APPROVAL_WINDOW;
        let expires_ms = clock_ms() + APPROVAL_WINDOW.as_millis() as u64;
        if let Some(peer) = self.peers.get_mut(&serial) {
            tracing::info!(peer_id = %peer.remote.id, link_id = serial, "KVM invitation received");
            peer.deadline = expires;
            peer.approval = Some(Approval {
                incoming: pair,
                expires,
                expires_ms,
            });
        }
        if automatically {
            let _ = self.answer(serial, true);
        }
    }

    fn send_profile(&mut self, serial: u64) {
        if let Some(peer) = self.peers.get_mut(&serial)
            && !peer.profile_sent
        {
            peer.profile_sent = true;
            self.send(
                serial,
                link::packet(
                    0,
                    Action::Pair(KvmPair {
                        member: Some(self.local.clone()),
                        ..Default::default()
                    }),
                ),
            );
        }
    }

    fn join_ready(&mut self, group_id: &[u8], inviter_id: &str) -> Result<()> {
        self.permitted()?;
        self.status = self.desktop.status();
        self.receive_permission()?;
        if self.status.locked {
            return Err(Error::DesktopUnavailable);
        }
        if let Some(group) = &self.group {
            if group.id != group_id && !self.can_replace_group(inviter_id) {
                return Err(Error::AlreadyGrouped);
            }
            if group.id == group_id && self.full() {
                return Err(Error::GroupFull);
            }
        }
        if !layout::member_valid(&self.local) {
            return Err(Error::Unsupported);
        }
        Ok(())
    }

    fn reject_pair(&mut self, serial: u64, error: &Error) {
        if let Some(peer) = self.peers.get_mut(&serial) {
            tracing::info!(peer_id = %peer.remote.id, link_id = serial, %error, "KVM invitation refused");
            peer.approval = None;
            peer.approved_group = None;
        }
        self.send(serial, pair_refusal(pair_failure(error)));
        self.disconnect(serial);
    }

    pub(super) fn answer(&mut self, serial: u64, accept: bool) -> Result<()> {
        if !accept {
            if self
                .peers
                .get(&serial)
                .is_some_and(|peer| peer.approval.is_some())
            {
                self.reject_pair(serial, &Error::InvitationDeclined);
            }
            return Ok(());
        }
        let peer = self.peers.get(&serial).ok_or(Error::InvitationExpired)?;
        let approval = peer.approval.as_ref().ok_or(Error::InvitationExpired)?;
        if Instant::now() >= approval.expires {
            self.reject_pair(serial, &Error::InvitationExpired);
            return Err(Error::InvitationExpired);
        }
        let group_id = approval.incoming.invite_group.clone();
        let key = peer.remote.key;
        let inviter_id = peer.remote.id.clone();
        let result = self
            .join_ready(&group_id, &inviter_id)
            .and_then(|()| self.accept_pair(serial, group_id, key));
        if let Err(error) = &result {
            self.reject_pair(serial, error);
        }
        result
    }

    fn accept_pair(&mut self, serial: u64, group_id: Vec<u8>, key: Key) -> Result<()> {
        let signature = self.sign(&group_id, key, self.key, true)?;
        let now = clock_ms();
        self.configure(|prefs| {
            prefs
                .consents
                .retain(|consent| consent.peer != key && consent.expires_ms > now);
            if prefs.consents.len() == LINK_LIMIT {
                prefs.consents.remove(0);
            }
            prefs.consents.push(Consent {
                group: group_id.clone(),
                peer: key,
                expires_ms: now + 90_000,
            });
        })?;
        if let Some(peer) = self.peers.get_mut(&serial) {
            peer.approval.take();
            peer.approved_group = Some(group_id);
        }
        self.send_profile(serial);
        let ack = wire::KvmAck {
            accepted: true,
            join_signature: signature,
            ..Default::default()
        };
        if self.send(serial, link::packet(0, Action::Ack(ack))) {
            tracing::info!(link_id = serial, "KVM invitation approved");
            Ok(())
        } else {
            Err(Error::NeedsDirect)
        }
    }

    fn pair_answer(&mut self, serial: u64, ack: wire::KvmAck) {
        let Some(peer) = self.peers.get_mut(&serial) else {
            return;
        };
        let Some(invite) = peer.request.take() else {
            return;
        };
        let key = peer.remote.key;
        let profile = peer.profile.clone();
        let result = (|| {
            if !ack.accepted {
                return Err(pair_error(
                    KvmPairFailure::try_from(ack.pair_failure)
                        .unwrap_or(KvmPairFailure::Unavailable),
                ));
            }
            if !verify(
                key,
                &proof(&invite.group_id, self.key, key, true),
                &ack.join_signature,
            ) {
                return Err(Error::Invalid);
            }
            let mut profile = profile
                .filter(|profile| profile.device_id == invite.target)
                .ok_or(Error::Invalid)?;
            if self.full() {
                return Err(Error::GroupFull);
            }
            let mut group = self.group.clone().unwrap_or_else(|| KvmGroup {
                id: invite.group_id.clone(),
                members: vec![self.local.clone()],
                founder_key: self.key.to_vec(),
                ..Default::default()
            });
            if group.id != invite.group_id
                || group.removed_keys.contains(&key.to_vec())
                || group
                    .members
                    .iter()
                    .any(|member| member.device_id == profile.device_id || member.public_key == key)
            {
                return Err(Error::JoinUnavailable);
            }
            group.admissions.push(KvmAdmission {
                introducer_key: self.key.to_vec(),
                member_key: key.to_vec(),
                invite_signature: self.sign(&group.id, self.key, key, false)?,
                join_signature: ack.join_signature,
            });
            layout::place_new(&group, &mut profile);
            group.members.push(profile);
            self.edit_group(group)
        })();
        let accepted = result.is_ok();
        invite.finish(result);
        if !accepted {
            self.disconnect(serial);
        }
    }

    fn receive_group(&mut self, serial: u64, mut incoming: KvmGroup) {
        let Some(peer) = self.peers.get(&serial) else {
            return;
        };
        if peer.profile.is_none() || !roster_verified(&incoming) {
            self.disconnect(serial);
            return;
        }
        let key = peer.remote.key;
        let was_authorized = peer.authorized;
        let mut current = self.group.clone();
        let joining = peer.approved_group.as_ref() == Some(&incoming.id)
            && layout::member(&incoming, &key).is_some()
            && current.as_ref().is_none_or(|group| {
                group.id != incoming.id
                    && self.can_replace_group(&peer.remote.id)
                    && layout::member(&incoming, &self.key).is_some()
            });
        if !joining
            && current.as_ref().is_none_or(|group| {
                group.id != incoming.id
                    || group.founder_key != incoming.founder_key
                    || layout::member(group, &key).is_none()
            })
        {
            self.disconnect(serial);
            return;
        }
        let previous_group = if joining { current.take() } else { None };
        let mut echo = !was_authorized;
        if let Some(mut current) = current {
            if (incoming.revision, &incoming.editor_key) < (current.revision, &current.editor_key) {
                std::mem::swap(&mut incoming, &mut current);
                echo = true;
            }
            let mut known = incoming
                .admissions
                .iter()
                .map(|entry| entry.member_key.clone())
                .collect::<BTreeSet<_>>();
            known.insert(incoming.founder_key.clone());
            for admission in current.admissions {
                if !known.contains(&admission.member_key)
                    && known.contains(&admission.introducer_key)
                    && incoming.admissions.len() < 256
                {
                    known.insert(admission.member_key.clone());
                    incoming.admissions.push(admission);
                    echo = true;
                }
            }
            for key in current.removed_keys {
                if known.contains(&key) && !incoming.removed_keys.contains(&key) {
                    incoming.removed_keys.push(key);
                    echo = true;
                }
            }
            incoming.removed_keys.sort();
            incoming
                .members
                .retain(|member| !incoming.removed_keys.contains(&member.public_key));
            for member in current.members {
                if incoming.members.len() < layout::MAX_MEMBERS
                    && known.contains(&member.public_key)
                    && !incoming.removed_keys.contains(&member.public_key)
                    && incoming.members.iter().all(|existing| {
                        existing.public_key != member.public_key
                            && existing.device_id != member.device_id
                    })
                {
                    incoming.members.push(member);
                    echo = true;
                }
            }
        }
        if layout::member(&incoming, &self.key).is_none() {
            self.end_transfer("removed_from_group", None);
            if let Err(error) = self.commit_group(None, Some(&incoming)) {
                tracing::warn!(%error, "could not persist sharing group exit");
                self.disable("group_exit_failed");
            }
            self.peers.clear();
            return;
        }
        if self.group.as_ref() != Some(&incoming) {
            let result = if let Some(previous) = previous_group {
                self.leave_group(previous, Some((incoming.clone(), serial)))
            } else {
                self.end_transfer("group_changed", None);
                self.commit_group(Some(incoming.clone()), None)
            };
            if let Err(error) = result {
                tracing::warn!(%error, "could not persist sharing group");
                self.disconnect(serial);
                return;
            }
            if joining {
                tracing::info!(link_id = serial, "KVM joined sharing group");
            }
            self.broadcast_group(&incoming, Some(serial));
        }
        if let Some(peer) = self.peers.get_mut(&serial) {
            peer.authorized = layout::member(&incoming, &key).is_some();
            peer.approved_group = None;
            if peer.authorized {
                self.redials.remove(&key);
            }
        }
        if echo {
            self.send(serial, link::packet(0, Action::Group(incoming.clone())));
        }
        self.retire_peers(&incoming);
    }

    fn commit_group(&mut self, group: Option<KvmGroup>, retired: Option<&KvmGroup>) -> Result<()> {
        let mut prefs = self.prefs.clone();
        if let Some(retired) = retired {
            if prefs.retired.len() == 256 {
                prefs.retired.remove(0);
            }
            prefs.retired.push(retired.id.clone());
            prefs.consents.retain(|consent| consent.group != retired.id);
            if prefs.withdrawals.len() == 8 {
                prefs.withdrawals.remove(0);
            }
            let mut encoded = BytesMut::new();
            kd_proto::framing::encode_message(retired, &mut encoded).map_err(|_| Error::Invalid)?;
            prefs.withdrawals.push(encoded.to_vec());
        }
        let mut encoded = BytesMut::new();
        if let Some(group) = &group {
            if !roster_verified(group) {
                return Err(Error::Invalid);
            }
            kd_proto::framing::encode_message(group, &mut encoded).map_err(|_| Error::Invalid)?;
            prefs.consents.retain(|consent| consent.group != group.id);
        }
        prefs.group = encoded.to_vec();
        self.put_preferences(prefs)?;
        if self.group.as_ref().map(membership) != group.as_ref().map(membership) {
            self.redials.clear();
        }
        if let Some(member) = group
            .as_ref()
            .and_then(|group| layout::member(group, &self.key))
        {
            self.local = member.clone();
        }
        self.group = group;
        Ok(())
    }

    fn edit_group(&mut self, mut group: KvmGroup) -> Result<()> {
        group.revision = group.revision.checked_add(1).ok_or(Error::Invalid)?;
        group.editor_key = self.key.to_vec();
        self.end_transfer("group_changed", None);
        self.commit_group(Some(group.clone()), None)?;
        self.broadcast_group(&group, None);
        self.retire_peers(&group);
        Ok(())
    }

    fn broadcast_group(&self, group: &KvmGroup, skip: Option<u64>) {
        for (&serial, peer) in &self.peers {
            if Some(serial) != skip
                && (peer.authorized || layout::member(group, &peer.remote.key).is_some())
            {
                self.send(serial, link::packet(0, Action::Group(group.clone())));
            }
        }
    }

    fn retire_peers(&mut self, group: &KvmGroup) {
        let removed = self
            .peers
            .iter()
            .filter_map(|(&serial, peer)| {
                group
                    .removed_keys
                    .contains(&peer.remote.key.to_vec())
                    .then_some(serial)
            })
            .collect::<Vec<_>>();
        for serial in removed {
            self.disconnect(serial);
        }
    }

    pub(super) fn expire_peers(&mut self, now: Instant) {
        let expired = self
            .peers
            .iter()
            .filter_map(|(&serial, peer)| {
                (!peer.authorized && now >= peer.deadline).then_some(serial)
            })
            .collect::<Vec<_>>();
        for serial in expired {
            if let Some(peer) = self.peers.get_mut(&serial) {
                if let Some(invite) = peer.request.take() {
                    invite.finish(Err(Error::InvitationExpired));
                }
                if peer.approval.is_some() || peer.approved_group.is_some() {
                    self.reject_pair(serial, &Error::InvitationExpired);
                    continue;
                }
            }
            self.disconnect(serial);
        }
    }

    fn disconnect(&mut self, serial: u64) {
        if self.switching.link() == Some(serial) {
            self.end_transfer("connection_closed", None);
        }
        if let Some(peer) = self.peers.remove(&serial) {
            if let Some(invite) = peer.request {
                invite.finish(Err(Error::NeedsDirect));
            }
            if peer.approval.is_some() || peer.approved_group.is_some() {
                tracing::info!(peer_id = %peer.remote.id, link_id = serial, reason = "connection_closed", "KVM invitation failed");
            }
        }
    }

    pub(super) fn clear_peers(&mut self, failure: KvmPairFailure) {
        for (serial, peer) in std::mem::take(&mut self.peers) {
            if peer.approval.is_some() || peer.approved_group.is_some() {
                let error = pair_error(failure);
                tracing::info!(peer_id = %peer.remote.id, link_id = serial, %error, "KVM invitation cancelled");
                let _ = peer.outgoing.try_send(pair_refusal(failure));
            }
            if let Some(invite) = peer.request {
                invite.finish(Err(pair_error(failure)));
            }
        }
    }

    pub(super) fn remove(&mut self, key: Key) -> Result<()> {
        let Some(mut group) = self.group.clone() else {
            return Ok(());
        };
        if layout::member(&group, &key).is_none() {
            return Err(Error::Invalid);
        }
        if key == self.key {
            return self.leave_group(group, None);
        }
        group.members.retain(|member| member.public_key != key);
        group.removed_keys.push(key.to_vec());
        self.edit_group(group)
    }

    fn leave_group(
        &mut self,
        mut group: KvmGroup,
        replacement: Option<(KvmGroup, u64)>,
    ) -> Result<()> {
        group.members.retain(|member| member.public_key != self.key);
        group.removed_keys.push(self.key.to_vec());
        self.end_transfer("left_group", None);
        group.revision = group.revision.checked_add(1).ok_or(Error::Invalid)?;
        group.editor_key = self.key.to_vec();
        let (next, keep) = replacement.unzip();
        self.commit_group(next, Some(&group))?;
        self.broadcast_group(&group, keep);
        self.peers.retain(|&serial, _| Some(serial) == keep);
        Ok(())
    }

    pub(super) fn set_layout(&mut self, edits: Vec<ScreenEdit>) -> Result<()> {
        let mut group = self.group.clone().ok_or(Error::Invalid)?;
        let total = group
            .members
            .iter()
            .map(|member| member.screens.len())
            .sum::<usize>();
        if edits.len() != total {
            return Err(Error::Invalid);
        }
        let mut seen = BTreeSet::new();
        for edit in edits {
            let id = layout::screen_id(&edit.display_id).ok_or(Error::Invalid)?;
            if !seen.insert((edit.device_id.clone(), id)) {
                return Err(Error::Invalid);
            }
            let screen = group
                .members
                .iter_mut()
                .find(|member| member.device_id == edit.device_id)
                .and_then(|member| {
                    member
                        .screens
                        .iter_mut()
                        .find(|screen| screen.display_id == id)
                })
                .ok_or(Error::Invalid)?;
            if screen.width != edit.width || screen.height != edit.height {
                return Err(Error::Invalid);
            }
            screen.x = edit.x;
            screen.y = edit.y;
            if !layout::valid_screen(screen) {
                return Err(Error::Invalid);
            }
        }
        self.edit_group(group)
    }
}
