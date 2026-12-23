use std::collections::{BTreeMap, VecDeque};

use bytes::BytesMut;
use kd_crypto::{DatagramOpener, DeviceIdentity, PublicIdentity, SessionHandshake};
use kd_proto::{
    NegotiatedCapabilities,
    v1::{self as wire, session_message::Payload},
};
use kd_session::{
    Role,
    core::{
        AuthContext, ChannelKind, Channels, MessageDecoder, MessageEncoder, Password, PeerLabel,
        ViewerAuth, decode_datagram, negotiate_hello, permissions,
    },
};
use serde::Deserialize;
use serde_json::json;
use zeroize::Zeroizing;

use crate::{
    Error, Event, Result, collaboration,
    mux::Mux,
    wire::{length_prefix, take_frame},
};

#[derive(Clone, Copy, PartialEq, Eq)]
enum Stage {
    Handshake,
    Decision,
    Selection,
    Hello,
    Challenge,
    Auth,
    Ready,
    Closing,
    Closed,
}

struct Channel {
    kind: ChannelKind,
    encoder: MessageEncoder,
    decoder: MessageDecoder,
}

struct Incoming {
    preamble: BytesMut,
    channel: Option<Channel>,
}

pub(crate) struct ConnectOptions {
    pub id: String,
    pub password: Option<Zeroizing<Vec<u8>>>,
    pub password_kind: wire::PasswordKind,
    pub codecs: Vec<i32>,
    pub participant_name: String,
}

pub(crate) struct Peer {
    stage: Stage,
    handshake: Option<SessionHandshake>,
    handshake_bytes: BytesMut,
    label: PeerLabel,
    expected_id: String,
    password: Option<Zeroizing<Vec<u8>>>,
    password_kind: wire::PasswordKind,
    context: Option<AuthContext>,
    channels: Option<Channels>,
    datagrams: Option<DatagramOpener>,
    control_id: u32,
    control: Option<Channel>,
    input: Option<(u32, Channel)>,
    presence: Option<(u32, Channel)>,
    contents: BTreeMap<u32, Channel>,
    incoming: BTreeMap<u32, Incoming>,
    deferred: VecDeque<(u32, ChannelKind, Payload)>,
    hello: wire::Hello,
    negotiated: Option<NegotiatedCapabilities>,
    auth: Option<ViewerAuth>,
    ceiling: Vec<wire::Permission>,
    grants: Vec<wire::Permission>,
    displays: Vec<wire::Display>,
    selected_display: Option<u64>,
    video_streams: BTreeMap<u64, u32>,
    stream_displays: BTreeMap<u32, u64>,
    events: VecDeque<Event>,
    ping: Option<u64>,
    sampled: u64,
    close_at: Option<u64>,
    now: u64,
}

impl Peer {
    pub fn new(
        identity: &DeviceIdentity,
        key: PublicIdentity,
        label: PeerLabel,
        options: ConnectOptions,
        mux: &mut Mux,
    ) -> Result<Self> {
        let mut handshake = SessionHandshake::initiator(identity, Some(key))?;
        let control_id = mux.open()?;
        mux.write(control_id, &length_prefix(&handshake.write_message(&[])?))?;
        Ok(Self {
            stage: Stage::Handshake,
            handshake: Some(handshake),
            handshake_bytes: BytesMut::new(),
            label,
            expected_id: options.id,
            password: options.password,
            password_kind: options.password_kind,
            context: Some(AuthContext {
                local: identity.public_identity(),
                peer: key,
                handshake_hash: [0; 32],
            }),
            channels: None,
            datagrams: None,
            control_id,
            control: None,
            input: None,
            presence: None,
            contents: BTreeMap::new(),
            incoming: BTreeMap::new(),
            deferred: VecDeque::new(),
            hello: wire::Hello {
                protocol_version: kd_proto::PROTOCOL_VERSION,
                product_version: env!("CARGO_PKG_VERSION").into(),
                platform: wire::Platform::Web as i32,
                participant_name: options.participant_name,
                capabilities: Some(wire::Capabilities {
                    codecs: options.codecs,
                    channels: vec![
                        0,
                        1,
                        2,
                        3,
                        wire::ChannelKind::Presence as i32,
                        wire::ChannelKind::Annotation as i32,
                        wire::ChannelKind::Chat as i32,
                    ],
                    features: vec![
                        wire::Feature::TextInput as i32,
                        wire::Feature::Collaboration as i32,
                        wire::Feature::SharedAnnotation as i32,
                        wire::Feature::GroupChat as i32,
                    ],
                }),
                requested_permissions: vec![
                    wire::Permission::View as i32,
                    wire::Permission::Input as i32,
                    wire::Permission::Chat as i32,
                ],
                ..Default::default()
            },
            negotiated: None,
            auth: None,
            ceiling: Vec::new(),
            grants: Vec::new(),
            displays: Vec::new(),
            selected_display: None,
            video_streams: BTreeMap::new(),
            stream_displays: BTreeMap::new(),
            events: VecDeque::new(),
            ping: None,
            sampled: 0,
            close_at: None,
            now: 0,
        })
    }

    fn event(&mut self, meta: serde_json::Value, data: Vec<u8>) -> Result<()> {
        if self.events.len() >= 64 {
            return Err(Error::Protocol("event queue full"));
        }
        self.events.push_back(Event { meta, data });
        Ok(())
    }

    pub fn next_event(&mut self) -> Option<Event> {
        self.events.pop_front()
    }

    pub fn open(&mut self, id: u32) -> Result<()> {
        if self.channels.is_none() || self.incoming.len() >= 17 {
            return Err(Error::Protocol("unexpected feature stream"));
        }
        self.incoming.insert(
            id,
            Incoming {
                preamble: BytesMut::new(),
                channel: None,
            },
        );
        Ok(())
    }

    pub fn feed(&mut self, id: u32, bytes: &[u8], mux: &mut Mux) -> Result<()> {
        if self.stage == Stage::Closed {
            return Ok(());
        }
        if id == self.control_id && self.stage == Stage::Handshake {
            if self.handshake_bytes.len() + bytes.len() > 131078 {
                return Err(Error::Protocol("peer handshake buffer full"));
            }
            self.handshake_bytes.extend_from_slice(bytes);
            if let Some(message) = take_frame(&mut self.handshake_bytes)? {
                let mut handshake = self.handshake.take().expect("handshake stage");
                let label = PeerLabel::decode(&handshake.read_message(&message)?)?;
                if label.id != self.expected_id {
                    return Err(Error::Protocol("peer device ID mismatch"));
                }
                mux.write(
                    id,
                    &length_prefix(&handshake.write_message(&self.label.encode()?)?),
                )?;
                let session = handshake.finish()?;
                let key = session.peer_identity();
                self.context = Some(AuthContext {
                    local: self.local_identity(),
                    peer: key,
                    handshake_hash: *session.handshake_hash(),
                });
                let sas = session.sas();
                let (mut channels, encoder, decoder) = Channels::new(session)?;
                let (_, opener) = channels.datagrams()?;
                self.datagrams = Some(opener);
                self.channels = Some(channels);
                self.control = Some(Channel {
                    kind: ChannelKind::Control,
                    encoder,
                    decoder,
                });
                self.stage = Stage::Decision;
                self.event(json!({"type":"peer", "peerId":label.id, "name":label.name, "key":key.to_bytes(), "fingerprint":key.fingerprint(), "sas":sas}), Vec::new())?;
                if !self.handshake_bytes.is_empty() {
                    return Err(Error::Protocol("unexpected bytes before peer confirmation"));
                }
            }
            return Ok(());
        }
        let kind;
        let mut messages = Vec::new();
        if id == self.control_id {
            let channel = self
                .control
                .as_mut()
                .ok_or(Error::Protocol("control before handshake"))?;
            channel.decoder.feed(bytes)?;
            kind = channel.kind;
            while let Some(message) = channel.decoder.next_message()? {
                if let Some(payload) = message.payload {
                    messages.push(payload);
                }
            }
        } else if let Some((presence_id, channel)) = &mut self.presence
            && id == *presence_id
        {
            let decoded = (|| {
                channel.decoder.feed(bytes)?;
                while let Some(message) = channel.decoder.next_message()? {
                    if let Some(payload) = message.payload {
                        messages.push(payload);
                    }
                }
                Ok::<_, kd_session::Error>(())
            })();
            if decoded.is_err() {
                self.presence = None;
                mux.reset(id)?;
                return self.event(json!({"type":"collaborationUnavailable"}), Vec::new());
            }
            kind = ChannelKind::Presence;
        } else if let Some((input_id, channel)) = &mut self.input
            && id == *input_id
        {
            channel.decoder.feed(bytes)?;
            if channel.decoder.next_message()?.is_some() {
                return Err(Error::Protocol("unexpected inbound input"));
            }
            return Ok(());
        } else if let Some(channel) = self.contents.get_mut(&id) {
            kind = channel.kind;
            let decoded = (|| {
                channel.decoder.feed(bytes)?;
                while let Some(message) = channel.decoder.next_message()? {
                    if let Some(payload) = message.payload {
                        messages.push(payload);
                    }
                }
                Ok::<_, kd_session::Error>(())
            })();
            if decoded.is_err() {
                mux.reset(id)?;
                return self.content_ended(id, kind);
            }
        } else {
            let incoming = self
                .incoming
                .get_mut(&id)
                .ok_or(Error::Protocol("data on unknown peer stream"))?;
            let mut bytes = bytes;
            if incoming.channel.is_none() {
                let size = (12 - incoming.preamble.len()).min(bytes.len());
                incoming.preamble.extend_from_slice(&bytes[..size]);
                bytes = &bytes[size..];
                if incoming.preamble.len() < 12 {
                    return Ok(());
                }
                let preamble = incoming.preamble[..].try_into().expect("fixed preamble");
                let pair = self
                    .channels
                    .as_mut()
                    .ok_or(Error::Protocol("feature before handshake"))?
                    .accept(preamble)?;
                let Some((kind, encoder, decoder)) = pair else {
                    mux.reset(id)?;
                    return Ok(());
                };
                if !matches!(kind, ChannelKind::Video | ChannelKind::Cursor) {
                    mux.reset(id)?;
                    return Ok(());
                }
                incoming.channel = Some(Channel {
                    kind,
                    encoder,
                    decoder,
                });
            }
            let channel = incoming.channel.as_mut().expect("complete preamble");
            channel.decoder.feed(bytes)?;
            kind = channel.kind;
            while let Some(message) = channel.decoder.next_message()? {
                if let Some(payload) = message.payload {
                    messages.push(payload);
                }
            }
        }
        for payload in messages {
            if kind == ChannelKind::Control {
                self.control_message(payload, mux)?;
            } else if self.stage == Stage::Ready {
                self.feature(id, kind, payload)?;
            } else if !matches!(self.stage, Stage::Closing | Stage::Closed) {
                if self.deferred.len() >= 16 {
                    return Err(Error::Protocol("feature queue before authentication full"));
                }
                self.deferred.push_back((id, kind, payload));
            }
        }
        Ok(())
    }

    fn local_identity(&self) -> PublicIdentity {
        self.context.expect("initial identity context").local
    }

    fn send(&mut self, payload: Payload, mux: &mut Mux) -> Result<()> {
        let channel = self.control.as_mut().ok_or(Error::Closed)?;
        for record in channel.encoder.encode(&wire::SessionMessage {
            payload: Some(payload),
        })? {
            mux.write(self.control_id, &record)?;
        }
        Ok(())
    }

    pub fn approve(&mut self, approved: bool, mux: &mut Mux) -> Result<()> {
        if self.stage != Stage::Decision {
            return Err(Error::Protocol("unexpected peer confirmation"));
        }
        if !approved {
            return Err(Error::PermissionDenied);
        }
        self.stage = Stage::Selection;
        self.send(
            Payload::Ping(wire::Ping {
                timestamp_us: u64::MAX,
                ..Default::default()
            }),
            mux,
        )
    }

    fn control_message(&mut self, payload: Payload, mux: &mut Mux) -> Result<()> {
        if let Payload::Close(close) = payload {
            let reason = wire::CloseReason::try_from(close.reason)
                .ok()
                .filter(|r| *r != wire::CloseReason::Unspecified)
                .ok_or(Error::Protocol("invalid close reason"))?;
            if self.stage != Stage::Closing {
                self.send(Payload::Close(close), mux)?;
            }
            self.stage = Stage::Closed;
            self.password = None;
            return self.event(
                json!({"type":"closed", "reason":format!("{reason:?}"), "authenticated":true}),
                Vec::new(),
            );
        }
        if let Payload::Ping(ping) = payload {
            return self.send(
                Payload::Pong(wire::Pong {
                    timestamp_us: ping.timestamp_us,
                }),
                mux,
            );
        }
        match (self.stage, payload) {
            (Stage::Selection, Payload::Pong(pong)) if pong.timestamp_us == u64::MAX => {
                self.stage = Stage::Hello;
                self.send(Payload::Hello(self.hello.clone()), mux)?;
            }
            (Stage::Hello, Payload::Hello(hello)) => {
                let negotiated = negotiate_hello(Role::Controller, &self.hello, &hello)?;
                if negotiated.codec.is_none()
                    || !negotiated.channels.contains(&wire::ChannelKind::Video)
                {
                    return Err(Error::Protocol("no common video decoder"));
                }
                self.negotiated = Some(negotiated);
                self.stage = Stage::Challenge;
            }
            (Stage::Challenge, Payload::AuthChallenge(challenge)) => {
                let options = ViewerAuth::password_options(&challenge)?;
                let kind = if options.contains(&wire::PasswordKind::Unspecified) {
                    wire::PasswordKind::Unspecified
                } else if self.password_kind != wire::PasswordKind::Unspecified {
                    self.password_kind
                } else if options.contains(&wire::PasswordKind::Fixed) {
                    wire::PasswordKind::Fixed
                } else {
                    options
                        .first()
                        .copied()
                        .unwrap_or(wire::PasswordKind::Unspecified)
                };
                let (auth, pake) = if !options.is_empty() && self.password.is_none() {
                    let auth =
                        ViewerAuth::local_approval(&challenge, &self.hello.requested_permissions)?;
                    self.send(
                        Payload::AuthChoice(wire::AuthChoice {
                            method: wire::AuthMethod::LocalApproval as i32,
                        }),
                        mux,
                    )?;
                    (auth, None)
                } else {
                    let password = self
                        .password
                        .take()
                        .map(|mut bytes| Password::new(kind, std::mem::take(&mut *bytes)));
                    ViewerAuth::begin(
                        self.context.expect("authenticated context"),
                        &challenge,
                        password,
                        &self.hello.requested_permissions,
                    )?
                };
                self.password = None;
                self.auth = Some(auth);
                self.stage = Stage::Auth;
                if let Some(pake) = pake {
                    self.send(Payload::AuthPake(pake), mux)?;
                }
            }
            (Stage::Auth, Payload::AuthPake(pake)) => {
                let confirm = self
                    .auth
                    .as_mut()
                    .expect("authentication stage")
                    .receive_pake(&pake)?;
                self.send(Payload::AuthConfirm(confirm), mux)?;
            }
            (Stage::Auth, Payload::AuthConfirm(confirm)) => self
                .auth
                .as_mut()
                .expect("authentication stage")
                .receive_confirm(&confirm)?,
            (Stage::Auth, Payload::AuthApprovalPending(pending))
                if pending.timeout_seconds <= 45 =>
            {
                self.event(
                    json!({"type":"state", "state":"awaitingApproval"}),
                    Vec::new(),
                )?;
            }
            (Stage::Auth, Payload::AuthResult(result)) => {
                self.grants = self
                    .auth
                    .take()
                    .expect("authentication stage")
                    .finish(&result)?;
                self.ceiling = self.grants.clone();
                self.stage = Stage::Ready;
                if self.grants.contains(&wire::Permission::Input)
                    && self
                        .negotiated
                        .as_ref()
                        .expect("negotiated")
                        .channels
                        .contains(&wire::ChannelKind::Input)
                {
                    let (preamble, encoder, decoder) = self
                        .channels
                        .as_mut()
                        .expect("channels")
                        .open(ChannelKind::Input)?;
                    let id = mux.open()?;
                    mux.write(id, preamble.as_bytes())?;
                    self.input = Some((
                        id,
                        Channel {
                            kind: ChannelKind::Input,
                            encoder,
                            decoder,
                        },
                    ));
                }
                if collaboration::negotiated(self.negotiated.as_ref().expect("negotiated")) {
                    let (preamble, encoder, decoder) = self
                        .channels
                        .as_mut()
                        .expect("channels")
                        .open(ChannelKind::Presence)?;
                    let id = mux.open()?;
                    mux.write(id, preamble.as_bytes())?;
                    self.presence = Some((
                        id,
                        Channel {
                            kind: ChannelKind::Presence,
                            encoder,
                            decoder,
                        },
                    ));
                }
                for (kind, channel, cap) in [
                    (
                        ChannelKind::Annotation,
                        wire::ChannelKind::Annotation,
                        wire::Feature::SharedAnnotation,
                    ),
                    (
                        ChannelKind::Chat,
                        wire::ChannelKind::Chat,
                        wire::Feature::GroupChat,
                    ),
                ] {
                    if collaboration::content(
                        self.negotiated.as_ref().expect("negotiated"),
                        channel,
                        cap,
                    ) {
                        let (preamble, encoder, decoder) =
                            self.channels.as_mut().expect("channels").open(kind)?;
                        let id = mux.open()?;
                        mux.write(id, preamble.as_bytes())?;
                        self.contents.insert(
                            id,
                            Channel {
                                kind,
                                encoder,
                                decoder,
                            },
                        );
                        let state = if kind == ChannelKind::Annotation {
                            collaboration::annotation_state(true, false)
                        } else {
                            collaboration::chat_state(true, None)
                        };
                        self.event(state, Vec::new())?;
                    }
                }
                self.event(json!({"type":"ready", "permissions":self.grants.iter().map(|p| *p as i32).collect::<Vec<_>>(), "codec":self.negotiated.as_ref().expect("negotiated").codec.map(|c| c as i32)}), Vec::new())?;
                while let Some((id, kind, payload)) = self.deferred.pop_front() {
                    self.feature(id, kind, payload)?;
                }
            }
            (Stage::Challenge, Payload::AuthResult(result)) => {
                return Err(kd_session::Error::Authentication(
                    wire::AuthStatus::try_from(result.status).unwrap_or(wire::AuthStatus::Denied),
                )
                .into());
            }
            (Stage::Ready, Payload::DisplayList(list)) => {
                validate_displays(&list)?;
                self.displays = list.displays;
                if !self
                    .displays
                    .iter()
                    .any(|display| Some(display.id) == self.selected_display)
                {
                    let id = self
                        .displays
                        .iter()
                        .find(|display| display.primary)
                        .unwrap_or(&self.displays[0])
                        .id;
                    self.selected_display = Some(id);
                    self.send(
                        Payload::SelectDisplay(wire::SelectDisplay { display_id: id }),
                        mux,
                    )?;
                }
                self.event(json!({"type":"displays", "displays":self.displays.iter().map(|d| json!({"id":d.id.to_string(),"name":d.name,"width":d.width,"height":d.height,"scale":d.scale,"x":d.x,"y":d.y,"primary":d.primary})).collect::<Vec<_>>()}), Vec::new())?;
            }
            (Stage::Ready, Payload::Permissions(update)) => {
                let grants = permissions(&update.granted_permissions)?;
                if grants.iter().any(|grant| !self.ceiling.contains(grant)) {
                    return Err(Error::Protocol("expanded authorization"));
                }
                self.grants = grants;
                self.event(
                    json!({"type":"permissions", "permissions":update.granted_permissions}),
                    Vec::new(),
                )?;
            }
            (Stage::Ready, Payload::Pong(pong)) => {
                if self.ping == Some(pong.timestamp_us) {
                    self.ping = None;
                    self.event(json!({"type":"rtt", "rttMs":self.now.saturating_sub(pong.timestamp_us) as f64 / 1000.0}), Vec::new())?;
                }
            }
            (Stage::Closing | Stage::Closed, _) => {}
            _ => return Err(Error::Protocol("unexpected peer control message")),
        }
        Ok(())
    }

    fn feature(&mut self, stream_id: u32, kind: ChannelKind, payload: Payload) -> Result<()> {
        let negotiated = self.negotiated.as_ref().expect("negotiated");
        if !negotiated
            .channels
            .iter()
            .any(|channel| *channel as u32 == kind as u32)
        {
            return Err(Error::Protocol("unnegotiated channel"));
        }
        if let (ChannelKind::Presence, Payload::Presence(presence)) = (&kind, &payload) {
            if let Some(event) = presence.update.clone().and_then(collaboration::event) {
                return self.event(event, Vec::new());
            }
            return Ok(());
        }
        if kind == ChannelKind::Annotation {
            let event = match payload {
                Payload::AnnotationInk(ink) => collaboration::annotation(ink),
                Payload::Annotation(status) => match status.action {
                    Some(wire::annotation::Action::Clear(clear)) => {
                        Some(collaboration::annotation_state(true, clear.ink_in_video))
                    }
                    Some(wire::annotation::Action::Close(_)) => {
                        Some(collaboration::annotation_state(false, false))
                    }
                    _ => None,
                },
                Payload::AnnotationCaptureStatus(status) => {
                    Some(collaboration::annotation_state(true, status.ink_in_video))
                }
                _ => None,
            };
            if let Some(event) = event {
                self.event(event, Vec::new())?;
            }
            return Ok(());
        }
        if kind == ChannelKind::Chat {
            if let Payload::GroupChat(message) = payload
                && let Some(event) = message.update.and_then(collaboration::chat)
            {
                self.event(event, Vec::new())?;
            }
            return Ok(());
        }
        if !self.grants.contains(&wire::Permission::View) {
            return Ok(());
        }
        match (kind, payload) {
            (ChannelKind::Video, Payload::VideoFrame(frame)) => {
                if Some(frame.codec) != negotiated.codec.map(|c| c as i32)
                    || frame.width == 0
                    || frame.height == 0
                    || frame.width > 16383
                    || frame.height > 16383
                    || u64::from(frame.width) * u64::from(frame.height) > 33_554_432
                    || frame.data.is_empty()
                    || frame.pts_us > 9_007_199_254_740_991
                {
                    return Err(Error::Protocol("invalid video frame"));
                }
                if !self.displays.iter().any(|d| d.id == frame.display_id) {
                    return Err(Error::Protocol("video for unknown display"));
                }
                if let Some(previous) = self.video_streams.insert(frame.display_id, stream_id)
                    && previous != stream_id
                {
                    return Err(Error::Protocol("duplicate video stream for display"));
                }
                if let Some(previous) = self.stream_displays.insert(stream_id, frame.display_id)
                    && previous != frame.display_id
                {
                    return Err(Error::Protocol("video stream changed display"));
                }
                self.event(json!({"type":"video", "displayId":frame.display_id.to_string(), "codec":frame.codec, "keyframe":frame.keyframe,"ptsUs":frame.pts_us,"width":frame.width,"height":frame.height}), frame.data)?;
            }
            (ChannelKind::Cursor, Payload::CursorShape(shape)) => {
                let pixels = u64::from(shape.width) * u64::from(shape.height);
                if shape.width == 0
                    || shape.height == 0
                    || shape.width > 1024
                    || shape.height > 1024
                    || shape.hotspot_x >= shape.width
                    || shape.hotspot_y >= shape.height
                    || shape.rgba.len() as u64 != pixels * 4
                    || (!shape.xor_mask.is_empty() && shape.xor_mask.len() as u64 != pixels)
                {
                    return Err(Error::Protocol("invalid cursor shape"));
                }
                let mut data = shape.rgba;
                data.extend_from_slice(&shape.xor_mask);
                self.event(json!({"type":"cursorShape", "id":shape.id.to_string(),"width":shape.width,"height":shape.height,"hotspotX":shape.hotspot_x,"hotspotY":shape.hotspot_y}), data)?;
            }
            (ChannelKind::Cursor, Payload::CursorPosition(position)) => {
                // Lossy positions may arrive before the reliable display inventory.
                let Some(display) = self.displays.iter().find(|d| d.id == position.display_id)
                else {
                    return Ok(());
                };
                if position.x < 0
                    || position.y < 0
                    || position.x >= display.width as i32
                    || position.y >= display.height as i32
                {
                    return Err(Error::Protocol("invalid cursor position"));
                }
                self.event(json!({"type":"cursorPosition", "displayId":position.display_id.to_string(), "x":position.x,"y":position.y}), Vec::new())?;
            }
            (ChannelKind::Cursor, Payload::CursorHidden(_)) => {
                self.event(json!({"type":"cursorHidden"}), Vec::new())?
            }
            _ => return Err(Error::Protocol("unexpected feature message")),
        }
        Ok(())
    }

    pub fn datagram(&mut self, bytes: &[u8]) -> Result<()> {
        if self.stage != Stage::Ready {
            return Ok(());
        }
        // Datagram loss, reordering, replay and failed authentication are nonfatal.
        let Ok(message) =
            decode_datagram(self.datagrams.as_mut().expect("datagram keys"), bytes, 1200)
        else {
            return Ok(());
        };
        if let Some(Payload::CursorPosition(position)) = message.payload {
            self.feature(0, ChannelKind::Cursor, Payload::CursorPosition(position))
        } else {
            Err(Error::Protocol("unexpected datagram message"))
        }
    }

    pub fn ended(&mut self, id: u32) -> Result<()> {
        if matches!(self.stage, Stage::Closing | Stage::Closed) {
            return Ok(());
        }
        if id == self.control_id {
            return Err(Error::Protocol("peer ended without authenticated Close"));
        }
        if self
            .presence
            .as_ref()
            .is_some_and(|(presence, _)| *presence == id)
        {
            self.presence = None;
            return self.event(json!({"type":"collaborationUnavailable"}), Vec::new());
        }
        if let Some(channel) = self.contents.get(&id) {
            return self.content_ended(id, channel.kind);
        }
        if let Some(incoming) = self.incoming.get(&id)
            && let Some(channel) = &incoming.channel
        {
            channel.decoder.finish()?;
        }
        Err(Error::Protocol("feature stream ended unexpectedly"))
    }

    fn content_ended(&mut self, id: u32, kind: ChannelKind) -> Result<()> {
        self.contents.remove(&id);
        let event = if kind == ChannelKind::Annotation {
            collaboration::annotation_state(false, false)
        } else {
            collaboration::chat_state(false, None)
        };
        self.event(event, Vec::new())
    }

    pub fn tick(&mut self, now: u64, mux: &mut Mux) -> Result<()> {
        self.now = now;
        if self.stage == Stage::Closing
            && self
                .close_at
                .is_some_and(|at| now.saturating_sub(at) >= 2_000_000)
        {
            self.stage = Stage::Closed;
            return self.event(json!({"type":"closed","reason":"close acknowledgement timed out","authenticated":false}), Vec::new());
        }
        if self.stage != Stage::Ready {
            return Ok(());
        }
        if self
            .ping
            .is_some_and(|sent| now.saturating_sub(sent) > 15_000_000)
        {
            return Err(Error::Protocol("peer heartbeat timed out"));
        }
        if now.saturating_sub(self.sampled) >= 500_000 && self.ping.is_none() {
            self.sampled = now;
            self.ping = Some(now);
            self.send(
                Payload::Ping(wire::Ping {
                    timestamp_us: now,
                    ..Default::default()
                }),
                mux,
            )?;
        }
        Ok(())
    }

    pub fn close(&mut self, mux: &mut Mux) -> Result<()> {
        if matches!(self.stage, Stage::Closed | Stage::Closing) {
            return Ok(());
        }
        self.password = None;
        if self.control.is_none() {
            self.stage = Stage::Closed;
            return self.event(
                json!({"type":"closed","reason":"cancelled","authenticated":false}),
                Vec::new(),
            );
        }
        self.send(
            Payload::Close(wire::Close {
                reason: wire::CloseReason::Normal as i32,
                ..Default::default()
            }),
            mux,
        )?;
        self.stage = Stage::Closing;
        self.close_at = Some(self.now);
        Ok(())
    }

    pub fn input(&mut self, json: &str, mux: &mut Mux) -> Result<()> {
        if self.stage != Stage::Ready || !self.grants.contains(&wire::Permission::Input) {
            return Err(Error::PermissionDenied);
        }
        let action: Input =
            serde_json::from_str(json).map_err(|_| Error::Protocol("invalid input action"))?;
        let payload = match action {
            Input::Move { display_id, x, y } => {
                let id = parse_id(&display_id)?;
                if !self.displays.iter().any(|d| {
                    d.id == id && x >= 0 && y >= 0 && x < d.width as i32 && y < d.height as i32
                }) {
                    return Err(Error::Protocol("invalid pointer position"));
                }
                Payload::MouseMove(wire::MouseMove {
                    display_id: id,
                    x,
                    y,
                })
            }
            Input::Button { button, down } => {
                if !(1..=5).contains(&button) {
                    return Err(Error::Protocol("invalid pointer button"));
                }
                Payload::MouseButton(wire::MouseButton {
                    button: button as i32,
                    state: state(down),
                })
            }
            Input::Wheel { dx, dy, pixels } => {
                if !dx.is_finite()
                    || !dy.is_finite()
                    || dx.abs() > 1_000_000.0
                    || dy.abs() > 1_000_000.0
                {
                    return Err(Error::Protocol("invalid wheel delta"));
                }
                Payload::MouseWheel(wire::MouseWheel {
                    delta_x: dx,
                    delta_y: dy,
                    unit: if pixels { 1 } else { 2 },
                    phase: None,
                    momentum: None,
                })
            }
            Input::Key {
                code,
                down,
                modifiers,
            } => {
                if modifiers > 255 {
                    return Err(Error::Protocol("invalid modifiers"));
                }
                let Some(hid) = kd_input::mapping::code_to_hid(&code) else {
                    return Ok(());
                };
                Payload::KeyEvent(wire::KeyEvent {
                    usage_code: hid.0,
                    state: state(down),
                    modifiers,
                    character: None,
                    mode: wire::KeyMode::Mapped as i32,
                })
            }
            Input::Text { text } => {
                if text.is_empty()
                    || text.len() > 65536
                    || !self
                        .negotiated
                        .as_ref()
                        .expect("negotiated")
                        .features
                        .contains(&wire::Feature::TextInput)
                {
                    return Err(Error::Protocol("text input unavailable or too large"));
                }
                Payload::TextInput(wire::TextInput { text })
            }
        };
        let (id, channel) = self.input.as_mut().ok_or(Error::PermissionDenied)?;
        for record in channel.encoder.encode(&wire::SessionMessage {
            payload: Some(payload),
        })? {
            mux.write(*id, &record)?;
        }
        Ok(())
    }

    pub fn command(&mut self, json: &str, mux: &mut Mux) -> Result<()> {
        if self.stage != Stage::Ready {
            return Err(Error::PermissionDenied);
        }
        let action: Command =
            serde_json::from_str(json).map_err(|_| Error::Protocol("invalid control action"))?;
        if !matches!(action, Command::GroupChat { .. })
            && !self.grants.contains(&wire::Permission::View)
        {
            return Err(Error::PermissionDenied);
        }
        let payload = match action {
            Command::GroupChat {
                request_id,
                text,
                generation,
            } => {
                if !self.grants.contains(&wire::Permission::Chat) {
                    return Err(Error::PermissionDenied);
                }
                if text.len() > kd_proto::MAX_CHAT_TEXT_BYTES || request_id == 0 || generation == 0
                {
                    return Err(Error::Protocol("invalid chat message"));
                }
                let (id, stream) = self
                    .contents
                    .iter_mut()
                    .find(|(_, stream)| stream.kind == ChannelKind::Chat)
                    .ok_or(Error::Protocol("group chat unavailable"))?;
                for record in stream.encoder.encode(&wire::SessionMessage {
                    payload: Some(Payload::GroupChat(wire::GroupChat {
                        update: Some(wire::group_chat::Update::Post(wire::GroupChatPost {
                            request_id,
                            text,
                            generation,
                        })),
                    })),
                })? {
                    mux.write(*id, &record)?;
                }
                return Ok(());
            }
            Command::Collaboration {
                request_id,
                action,
                participant_id,
                point,
            } => {
                let point = point
                    .map(|point| {
                        Ok::<_, Error>(wire::PresencePoint {
                            display_id: self.display_id(&point.display_id)?,
                            x: point.x,
                            y: point.y,
                        })
                    })
                    .transpose()?;
                let (id, stream) = self
                    .presence
                    .as_mut()
                    .ok_or(Error::Protocol("collaboration unavailable"))?;
                let payload = wire::PresenceCommand {
                    request_id,
                    action,
                    participant_id: participant_id
                        .as_deref()
                        .map(parse_id)
                        .transpose()?
                        .unwrap_or_default(),
                    point,
                };
                for record in stream.encoder.encode(&wire::SessionMessage {
                    payload: Some(Payload::Presence(wire::Presence {
                        update: Some(wire::presence::Update::Command(payload)),
                    })),
                })? {
                    mux.write(*id, &record)?;
                }
                return Ok(());
            }
            Command::Select { display_id } => {
                let id = self.display_id(&display_id)?;
                self.selected_display = Some(id);
                Payload::SelectDisplay(wire::SelectDisplay { display_id: id })
            }
            Command::Quality {
                preset,
                fps,
                bitrate,
                automatic,
            } => {
                if !(1..=3).contains(&preset) || fps > 240 || bitrate > 1_000_000_000 {
                    return Err(Error::Protocol("invalid quality target"));
                }
                Payload::QualityRequest(wire::QualityRequest {
                    preset: preset as i32,
                    target_fps: fps,
                    max_bitrate_bps: bitrate,
                    automatic,
                    game_mode: false,
                })
            }
            Command::Keyframe { display_id } => Payload::KeyframeRequest(wire::KeyframeRequest {
                display_id: self.display_id(&display_id)?,
            }),
            Command::Feedback {
                display_id,
                decode_delay_us,
                dropped_frames,
            } => Payload::VideoFeedback(wire::VideoFeedback {
                display_id: self.display_id(&display_id)?,
                decode_delay_us: decode_delay_us.min(60_000_000),
                dropped_frames,
                suggested_bitrate_bps: 0,
                rejected_codec: None,
                preferred_codec: None,
            }),
        };
        self.send(payload, mux)
    }

    fn display_id(&self, id: &str) -> Result<u64> {
        let id = parse_id(id)?;
        self.displays
            .iter()
            .any(|d| d.id == id)
            .then_some(id)
            .ok_or(Error::Protocol("unknown display"))
    }
}

fn state(down: bool) -> i32 {
    if down {
        wire::KeyState::Down as i32
    } else {
        wire::KeyState::Up as i32
    }
}
fn parse_id(id: &str) -> Result<u64> {
    id.parse()
        .map_err(|_| Error::Protocol("invalid display ID"))
}

fn validate_displays(list: &wire::DisplayList) -> Result<()> {
    if list.displays.is_empty() || list.displays.len() > 16 {
        return Err(Error::Protocol("too many displays"));
    }
    for (i, display) in list.displays.iter().enumerate() {
        if display.width == 0
            || display.height == 0
            || display.width > 16383
            || display.height > 16383
            || u64::from(display.width) * u64::from(display.height) > 33_554_432
            || !display.scale.is_finite()
            || display.scale <= 0.0
            || display.name.len() > 1024
            || list.displays[..i].iter().any(|d| d.id == display.id)
        {
            return Err(Error::Protocol("invalid display inventory"));
        }
    }
    Ok(())
}

#[derive(Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
enum Input {
    Move {
        display_id: String,
        x: i32,
        y: i32,
    },
    Button {
        button: u32,
        down: bool,
    },
    Wheel {
        dx: f64,
        dy: f64,
        pixels: bool,
    },
    Key {
        code: String,
        down: bool,
        modifiers: u32,
    },
    Text {
        text: String,
    },
}

#[derive(Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
enum Command {
    GroupChat {
        request_id: u64,
        text: String,
        generation: u64,
    },
    Collaboration {
        request_id: u64,
        action: i32,
        participant_id: Option<String>,
        point: Option<PresencePoint>,
    },
    Select {
        display_id: String,
    },
    Quality {
        preset: u32,
        fps: u32,
        bitrate: u64,
        automatic: bool,
    },
    Keyframe {
        display_id: String,
    },
    Feedback {
        display_id: String,
        decode_delay_us: u64,
        dropped_frames: u64,
    },
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cursor_can_precede_inventory_but_cannot_escape_known_display_bounds() {
        let identity = DeviceIdentity::from_seed([3; 32]);
        let host = DeviceIdentity::from_seed([4; 32]);
        let mut peer = Peer::new(
            &identity,
            host.public_identity(),
            PeerLabel {
                id: "viewer-one".into(),
                name: "Viewer".into(),
            },
            ConnectOptions {
                participant_name: String::new(),
                id: "host-one".into(),
                password: None,
                password_kind: wire::PasswordKind::Unspecified,
                codecs: vec![2],
            },
            &mut Mux::new(),
        )
        .unwrap();
        peer.stage = Stage::Ready;
        peer.negotiated =
            Some(negotiate_hello(Role::Controller, &peer.hello, &peer.hello).unwrap());
        peer.grants = vec![wire::Permission::View];
        let position = |x| {
            Payload::CursorPosition(wire::CursorPosition {
                display_id: 1,
                x,
                y: 10,
                external_move: false,
            })
        };
        peer.feature(0, ChannelKind::Cursor, position(20)).unwrap();
        assert!(peer.next_event().is_none());
        peer.displays.push(wire::Display {
            id: 1,
            name: "Display".into(),
            width: 320,
            height: 180,
            scale: 1.0,
            ..Default::default()
        });
        peer.feature(0, ChannelKind::Cursor, position(319)).unwrap();
        assert_eq!(peer.next_event().unwrap().meta["type"], "cursorPosition");
        assert!(peer.feature(0, ChannelKind::Cursor, position(320)).is_err());
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct PresencePoint {
    display_id: String,
    x: f32,
    y: f32,
}
