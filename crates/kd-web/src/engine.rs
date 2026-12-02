use std::collections::VecDeque;

use kd_crypto::{DeviceIdentity, PublicIdentity};
use kd_proto::v1::{self as wire, rendezvous_message::Payload};
use kd_session::core::PeerLabel;
use kd_transport::mux_codec::FrameKind;
use serde_json::json;
use zeroize::Zeroizing;

use crate::{
    Error, Event, Result,
    peer::{ConnectOptions, Peer},
    wire::ServerWire,
};

struct Plan {
    token: Vec<u8>,
    key: PublicIdentity,
    request: ConnectOptions,
}

/// Byte-driven browser client. All I/O, persistence and clocks belong to the host.
pub struct Engine {
    identity: DeviceIdentity,
    pin: PublicIdentity,
    control: Option<ServerWire>,
    relay: Option<ServerWire>,
    id: Option<String>,
    request: Option<ConnectOptions>,
    plan: Option<Plan>,
    peer: Option<Peer>,
    events: VecDeque<Event>,
    now: u64,
    last_control: u64,
    heartbeat: u64,
    failed: bool,
}

impl Engine {
    /// Restores an identity seed and validates the pinned server's public key.
    pub fn new(seed: &[u8], server_key: &[u8]) -> Result<Self> {
        let seed = seed
            .try_into()
            .map_err(|_| Error::Protocol("identity seed must have 32 bytes"))?;
        let pin = PublicIdentity::from_bytes(
            server_key
                .try_into()
                .map_err(|_| Error::Protocol("server key must have 32 bytes"))?,
        )?;
        Ok(Self {
            identity: DeviceIdentity::from_seed(seed),
            pin,
            control: None,
            relay: None,
            id: None,
            request: None,
            plan: None,
            peer: None,
            events: VecDeque::new(),
            now: 0,
            last_control: 0,
            heartbeat: 0,
            failed: false,
        })
    }

    /// Starts the IK bootstrap after socket 0 (control) or 1 (relay) opens.
    pub fn socket_open(&mut self, socket: u8) -> Result<()> {
        if self.failed {
            return Err(Error::Closed);
        }
        match socket {
            0 if self.control.is_none() => {
                self.control = Some(ServerWire::new(&self.identity, self.pin)?);
                self.last_control = self.now;
            }
            1 if self.relay.is_none() && self.plan.is_some() => {
                self.relay = Some(ServerWire::new(&self.identity, self.pin)?)
            }
            _ => return Err(Error::Protocol("invalid socket open")),
        }
        Ok(())
    }

    /// Requests one peer. Only decoders actually supported by the browser may be offered.
    pub fn connect(
        &mut self,
        peer_id: &str,
        password: Option<Vec<u8>>,
        codecs: &[u32],
        password_kind: u32,
    ) -> Result<()> {
        self.connect_with_code(peer_id, password, codecs, password_kind, String::new())
    }

    /// Requests a peer with a one-use rendezvous credential. Host authentication still applies.
    pub fn connect_with_code(
        &mut self,
        peer_id: &str,
        password: Option<Vec<u8>>,
        codecs: &[u32],
        password_kind: u32,
        connect_code: String,
    ) -> Result<()> {
        self.connect_named(
            peer_id,
            password,
            codecs,
            password_kind,
            connect_code,
            String::new(),
        )
    }

    /// Requests a peer and advertises the controller's signed-in account label.
    pub fn connect_named(
        &mut self,
        peer_id: &str,
        password: Option<Vec<u8>>,
        codecs: &[u32],
        password_kind: u32,
        connect_code: String,
        account_display_name: String,
    ) -> Result<()> {
        let password = password.map(Zeroizing::new);
        let password_kind = wire::PasswordKind::try_from(password_kind as i32)
            .map_err(|_| Error::Protocol("invalid password kind"))?;
        if self.request.is_some() || self.plan.is_some() || self.peer.is_some() {
            return Err(Error::Protocol("a session is already active"));
        }
        if self.failed || self.id.is_none() {
            return Err(Error::Closed);
        }
        kd_proto::validate_device_id(peer_id).map_err(|_| Error::Protocol("invalid peer ID"))?;
        if password.as_ref().is_some_and(|p| p.len() > 1024) {
            return Err(Error::Protocol("password too long"));
        }
        if connect_code.len() > 128 {
            return Err(Error::Protocol("connection code too long"));
        }
        if codecs.is_empty() || codecs.len() > 4 || codecs.iter().any(|c| !matches!(*c, 1..=4)) {
            return Err(Error::Protocol("invalid decoder capabilities"));
        }
        let peer_id = peer_id.to_ascii_lowercase();
        self.control
            .as_mut()
            .ok_or(Error::Closed)?
            .send(Payload::ConnectRequest(wire::ConnectRequest {
                target_id: peer_id.clone(),
                candidates: Vec::new(),
                connect_code,
            }))?;
        self.request = Some(ConnectOptions {
            id: peer_id,
            password,
            password_kind,
            codecs: codecs.iter().map(|c| *c as i32).collect(),
            participant_name: crate::collaboration::label(&account_display_name),
        });
        Ok(())
    }

    /// Consumes exactly one binary WebSocket message. Failure poisons the engine.
    pub fn feed(&mut self, socket: u8, bytes: &[u8]) -> Result<()> {
        if self.failed {
            return Err(Error::Closed);
        }
        let result = self.feed_inner(socket, bytes);
        if result.is_err() {
            self.failed = true;
            self.request = None;
            self.plan = None;
            self.peer = None;
        }
        result
    }

    fn feed_inner(&mut self, socket: u8, bytes: &[u8]) -> Result<()> {
        let wire = match socket {
            0 => self.control.as_mut(),
            1 => self.relay.as_mut(),
            _ => None,
        }
        .ok_or(Error::Protocol("unopened socket"))?;
        let Some(frame) = wire.mux.receive(bytes)? else {
            return Ok(());
        };
        let id = frame.stream_id;
        match frame.kind {
            FrameKind::Data if id == 1 => {
                let (connected, messages) = wire.feed(&frame.payload)?;
                wire.mux.consumed(id, frame.payload.len())?;
                if connected {
                    if socket == 0 {
                        self.control
                            .as_mut()
                            .expect("control wire")
                            .send(Payload::Register(wire::Register {
                                id: String::new(),
                                ed25519_public_key: self
                                    .identity
                                    .public_identity()
                                    .to_bytes()
                                    .to_vec(),
                                device_name: "Web viewer".into(),
                                platform: wire::Platform::Web as i32,
                                local_candidates: Vec::new(),
                                capabilities: Some(wire::Capabilities::default()),
                                nat_hint: 0,
                                os_version: String::new(),
                                app_version: env!("CARGO_PKG_VERSION").into(),
                                controller_only: false,
                            }))?;
                    } else {
                        let plan = self.plan.as_ref().expect("relay plan");
                        self.relay
                            .as_mut()
                            .expect("relay wire")
                            .send(Payload::RelayBind(wire::RelayBind {
                                token: plan.token.clone(),
                                role: wire::PeerRole::Controller as i32,
                            }))?;
                    }
                }
                for message in messages {
                    if socket == 0 {
                        self.control_message(message)?;
                    } else {
                        self.relay_message(message)?;
                    }
                }
            }
            FrameKind::Open if socket == 1 => self
                .peer
                .as_mut()
                .ok_or(Error::Protocol("stream before relay bound"))?
                .open(id)?,
            FrameKind::Data if socket == 1 => {
                self.peer
                    .as_mut()
                    .ok_or(Error::Protocol("data before relay bound"))?
                    .feed(id, &frame.payload, &mut wire.mux)?;
                wire.mux.consumed(id, frame.payload.len())?;
            }
            FrameKind::Datagram if socket == 1 => self
                .peer
                .as_mut()
                .ok_or(Error::Protocol("datagram before relay bound"))?
                .datagram(&frame.payload)?,
            FrameKind::Fin if socket == 1 && id == 1 && wire.ready => {}
            FrameKind::Fin | FrameKind::Reset if socket == 1 && id != 1 => {
                self.peer.as_mut().ok_or(Error::Closed)?.ended(id)?
            }
            FrameKind::Window | FrameKind::Ping => {}
            _ => return Err(Error::Protocol("unexpected server transport frame")),
        }
        Ok(())
    }

    fn control_message(&mut self, message: wire::RendezvousMessage) -> Result<()> {
        self.last_control = self.now;
        match message.payload {
            Some(Payload::RegisterResult(result)) if self.id.is_none() => {
                if result.status != wire::RegisterStatus::Success as i32 {
                    return Err(Error::Protocol("viewer registration rejected"));
                }
                kd_proto::validate_device_id(&result.id)
                    .map_err(|_| Error::Protocol("invalid assigned viewer ID"))?;
                self.id = Some(result.id.clone());
                self.control.as_mut().expect("control wire").ready = true;
                self.events
                    .push_back(Event::json(json!({"type":"registered","id":result.id})));
            }
            Some(Payload::ConnectPlan(plan)) => {
                let request = self
                    .request
                    .take()
                    .ok_or(Error::Protocol("unsolicited connection plan"))?;
                if plan.token.len() != 16 || plan.relay_endpoints.len() > 8 {
                    return Err(Error::Protocol("invalid relay plan"));
                }
                let key = PublicIdentity::from_bytes(
                    plan.device_public_key
                        .as_slice()
                        .try_into()
                        .map_err(|_| Error::Protocol("invalid peer key"))?,
                )?;
                let relay = plan
                    .relay_endpoints
                    .iter()
                    .find(|e| e.transport == wire::TransportKind::WebSocket as i32)
                    .ok_or(Error::Protocol("server has no WebSocket relay"))?;
                if relay.address.len() > 2048 {
                    return Err(Error::Protocol("relay URL too long"));
                }
                self.events
                    .push_back(Event::json(json!({"type":"relay","url":relay.address})));
                self.plan = Some(Plan {
                    token: plan.token,
                    key,
                    request,
                });
            }
            Some(Payload::ConnectError(error)) => {
                self.request = None;
                return Err(Error::Protocol(
                    match wire::ConnectErrorCode::try_from(error.code) {
                        Ok(wire::ConnectErrorCode::Offline) => "peer is offline",
                        Ok(wire::ConnectErrorCode::NotFound) => "peer was not found",
                        _ => "connection was rejected",
                    },
                ));
            }
            Some(Payload::Heartbeat(_)) => {}
            Some(Payload::TerminateSession(_)) => self.close()?,
            Some(Payload::IncomingConnection(_) | Payload::PolicyUpdate(_)) | None => {}
            _ => return Err(Error::Protocol("unexpected rendezvous message")),
        }
        Ok(())
    }

    fn relay_message(&mut self, message: wire::RendezvousMessage) -> Result<()> {
        if !matches!(message.payload, Some(Payload::RelayBound(_))) {
            return Err(Error::Protocol("expected relay binding confirmation"));
        }
        let plan = self
            .plan
            .take()
            .ok_or(Error::Protocol("repeated relay binding"))?;
        let wire = self.relay.as_mut().expect("relay wire");
        wire.ready = true;
        wire.mux.fin(1)?;
        self.peer = Some(Peer::new(
            &self.identity,
            plan.key,
            PeerLabel {
                id: self.id.clone().ok_or(Error::Closed)?,
                name: "Web viewer".into(),
            },
            plan.request,
            &mut wire.mux,
        )?);
        Ok(())
    }

    /// Confirms the authenticated peer after the host's SAS and key-change callbacks.
    pub fn approve_peer(&mut self, approved: bool) -> Result<()> {
        self.peer
            .as_mut()
            .ok_or(Error::Closed)?
            .approve(approved, &mut self.relay.as_mut().ok_or(Error::Closed)?.mux)
    }

    /// Sends an input action, enforcing current permissions in Rust.
    pub fn input(&mut self, json: &str) -> Result<()> {
        if json.len() > 128 * 1024 {
            return Err(Error::Protocol("input action too large"));
        }
        self.peer
            .as_mut()
            .ok_or(Error::Closed)?
            .input(json, &mut self.relay.as_mut().ok_or(Error::Closed)?.mux)
    }

    /// Sends display, quality, keyframe or decode-feedback commands.
    pub fn command(&mut self, json: &str) -> Result<()> {
        if json.len() > 4096 {
            return Err(Error::Protocol("control action too large"));
        }
        self.peer
            .as_mut()
            .ok_or(Error::Closed)?
            .command(json, &mut self.relay.as_mut().ok_or(Error::Closed)?.mux)
    }

    /// Advances heartbeat and close deadlines using a host monotonic microsecond clock.
    pub fn tick(&mut self, now_us: u64) -> Result<()> {
        if now_us < self.now || self.failed {
            return Err(Error::Closed);
        }
        self.now = now_us;
        if let Some(control) = &mut self.control
            && control.ready
        {
            if now_us.saturating_sub(self.last_control) > 15_000_000 {
                return Err(Error::Protocol("server heartbeat timed out"));
            }
            if now_us.saturating_sub(self.heartbeat) >= 5_000_000 {
                control.send(Payload::Heartbeat(wire::Heartbeat {}))?;
                self.heartbeat = now_us;
            }
        }
        if let Some(peer) = &mut self.peer {
            peer.tick(now_us, &mut self.relay.as_mut().expect("relay wire").mux)?;
        }
        Ok(())
    }

    /// Starts authenticated Close/echo; continue feeding bytes and ticks until closed.
    pub fn close(&mut self) -> Result<()> {
        if let Some(peer) = &mut self.peer {
            peer.close(&mut self.relay.as_mut().ok_or(Error::Closed)?.mux)
        } else {
            self.request = None;
            self.plan = None;
            Ok(())
        }
    }

    /// Drops a completed/cancelled peer and permits the next connection request.
    pub fn reset_peer(&mut self) {
        self.peer = None;
        self.relay = None;
        self.plan = None;
        self.request = None;
    }

    /// Removes one pending binary WebSocket message for the selected socket.
    pub fn take_output(&mut self, socket: u8) -> Option<Vec<u8>> {
        match socket {
            0 => self.control.as_mut(),
            1 => self.relay.as_mut(),
            _ => None,
        }?
        .mux
        .take_output()
    }

    /// Removes one semantic event and its optional binary video/cursor payload.
    pub fn next_event(&mut self) -> Option<Event> {
        self.events
            .pop_front()
            .or_else(|| self.peer.as_mut().and_then(Peer::next_event))
    }
}
