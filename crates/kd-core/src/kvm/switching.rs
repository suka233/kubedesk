use std::mem;

use kd_input::{HidUsage, MouseButton, ScrollUnit};
use wire::{KvmEdge, KvmPosition, KvmScreen, kvm_packet::Action, session_message::Payload};

use super::*;
use layout::{Located, Travel};

const HEARTBEAT: Duration = Duration::from_millis(500);
const LEASE: Duration = Duration::from_secs(2);
const DWELL: Duration = Duration::from_millis(180);
const REARM: Duration = Duration::from_millis(350);
const SAFETY_POLL: Duration = Duration::from_millis(60);

struct Transfer {
    link: u64,
    id: u64,
    travel: Travel,
    next_beat: Instant,
    deadline: Instant,
}

impl Transfer {
    fn new(link: u64, id: u64, travel: Travel, now: Instant) -> Self {
        Self {
            link,
            id,
            travel,
            next_beat: now + HEARTBEAT,
            deadline: now + LEASE,
        }
    }

    fn packet(&self, action: Action) -> wire::KvmPacket {
        link::packet(self.id, action)
    }
}

enum Mode {
    Idle,
    Waiting {
        transfer: Transfer,
        reply: Option<Reply>,
    },
    Sending {
        transfer: Transfer,
        translated: BTreeMap<HidUsage, char>,
    },
    Receiving {
        transfer: Transfer,
        pointer: Located,
        return_at: Instant,
        swap: bool,
        #[cfg(feature = "clipboard")]
        clipboard_received: bool,
    },
}

impl Mode {
    fn transfer(&self) -> Option<&Transfer> {
        match self {
            Self::Idle => None,
            Self::Waiting { transfer, .. }
            | Self::Sending { transfer, .. }
            | Self::Receiving { transfer, .. } => Some(transfer),
        }
    }
}

pub(super) struct Switching {
    mode: Mode,
    hover: Option<(Instant, Travel)>,
    edge_disarmed: bool,
    cooled_until: Instant,
    status_at: Instant,
    last_slot: Option<u8>,
    release_pending: bool,
    safety_clock: std::time::SystemTime,
}

impl Switching {
    pub(super) fn new(now: Instant) -> Self {
        Self {
            mode: Mode::Idle,
            hover: None,
            edge_disarmed: false,
            cooled_until: now,
            status_at: now,
            last_slot: None,
            release_pending: false,
            safety_clock: std::time::SystemTime::now(),
        }
    }

    pub(super) fn role(&self) -> &'static str {
        match self.mode {
            Mode::Idle | Mode::Waiting { .. } => "idle",
            Mode::Sending { .. } => "sending",
            Mode::Receiving { .. } => "receiving",
        }
    }

    pub(super) fn peer(&self) -> Option<Key> {
        match &self.mode {
            Mode::Sending { transfer, .. } | Mode::Receiving { transfer, .. } => {
                Some(transfer.travel.peer)
            }
            _ => None,
        }
    }

    pub(super) fn link(&self) -> Option<u64> {
        self.mode.transfer().map(|transfer| transfer.link)
    }

    fn disarm_edge(&mut self) {
        self.hover = None;
        self.edge_disarmed = true;
        self.cooled_until = Instant::now() + REARM;
    }
}

fn release() -> Action {
    Action::Release(wire::InputRelease::default())
}
fn ack(accepted: bool) -> Action {
    Action::Ack(wire::KvmAck {
        accepted,
        ..Default::default()
    })
}
fn heartbeat() -> Action {
    Action::Heartbeat(wire::KvmAck::default())
}

impl Actor {
    fn screens(&self) -> &[KvmScreen] {
        &self.local.screens
    }

    fn clock_gap(&mut self) -> bool {
        let now = std::time::SystemTime::now();
        now.duration_since(mem::replace(&mut self.switching.safety_clock, now))
            .is_ok_and(|gap| gap > Duration::from_millis(500))
    }

    fn capture_ready(&self) -> Result<()> {
        self.permitted()?;
        if !self.status.supported {
            return Err(Error::Unsupported);
        }
        if !matches!(
            self.status.permission,
            capture::Permission::NotApplicable | capture::Permission::Granted
        ) {
            return Err(Error::PermissionMissing);
        }
        if self.status.locked {
            return Err(Error::DesktopUnavailable);
        }
        if self.status.secure_input || self.switching.release_pending {
            return Err(Error::Rejected);
        }
        Ok(())
    }

    pub(super) fn shortcut_to(&mut self, device_id: &str, reply: Option<Reply>) {
        let result = (|| {
            self.status = self.desktop.status();
            self.capture_ready()?;
            let group = self.group.as_ref().ok_or(Error::Invalid)?;
            let target = group
                .members
                .iter()
                .find(|member| member.device_id == device_id)
                .ok_or(Error::Invalid)?;
            let key = Key::try_from(target.public_key.as_slice()).map_err(|_| Error::Invalid)?;
            if key == self.key {
                return Ok(None);
            }
            if self.switching.peer() == Some(key)
                && matches!(self.switching.mode, Mode::Sending { .. })
            {
                return Ok(None);
            }
            let link = self.transfer_peer(key).ok_or(Error::NeedsDirect)?;
            let sample = self.desktop.cursor();
            let source = sample
                .and_then(|sample| {
                    desktop::observe(self.desktop.displays(), self.screens(), sample.point)
                })
                .and_then(|located| {
                    self.screens()
                        .iter()
                        .find(|screen| screen.display_id == located.display)
                })
                .or_else(|| self.screens().first())
                .ok_or(Error::Unsupported)?;
            let destination = target.screens.first().ok_or(Error::Invalid)?;
            let dx = destination.x + f64::from(destination.width) / 2.0
                - (source.x + f64::from(source.width) / 2.0);
            let dy = destination.y + f64::from(destination.height) / 2.0
                - (source.y + f64::from(source.height) / 2.0);
            let edge = if dx.abs() >= dy.abs() {
                if dx >= 0.0 {
                    KvmEdge::Right
                } else {
                    KvmEdge::Left
                }
            } else if dy >= 0.0 {
                KvmEdge::Bottom
            } else {
                KvmEdge::Top
            };
            let handoff = Travel {
                peer: key,
                source: KvmPosition {
                    display_id: source.display_id,
                    edge: edge as i32,
                    fraction: 0.5,
                },
                destination: KvmPosition {
                    display_id: destination.display_id,
                    edge: layout::opposite(edge) as i32,
                    fraction: 0.5,
                },
            };
            Ok(Some((
                link,
                handoff,
                sample.map_or(0, |sample| sample.modifiers),
            )))
        })();
        match result {
            Ok(Some((link, handoff, modifiers))) => {
                self.end_transfer("switched_to_another_device", None);
                self.begin(link, handoff, modifiers, reply, Instant::now());
            }
            Ok(None) => {
                if self.local.device_id == device_id {
                    self.end_transfer("local_shortcut", None);
                }
                if let Some(reply) = reply {
                    let _ = reply.send(Ok(()));
                }
            }
            Err(error) => {
                self.switching.disarm_edge();
                tracing::info!(peer_id = %device_id, %error, permission = ?self.status.permission, secure_input = self.status.secure_input, "KVM switch failed");
                if let Some(reply) = reply {
                    let _ = reply.send(Err(error));
                }
            }
        }
    }

    fn slot(&mut self, index: u8) {
        let id = self.group.as_ref().and_then(|group| {
            group
                .members
                .get(usize::from(index))
                .map(|member| member.device_id.clone())
        });
        if let Some(id) = id {
            self.shortcut_to(&id, None);
        }
    }

    fn begin(
        &mut self,
        link: u64,
        travel: Travel,
        modifiers: u8,
        reply: Option<Reply>,
        now: Instant,
    ) {
        let id = (self.next_id() << 1) | u64::from(self.key > travel.peer);
        let transfer = Transfer::new(link, id, travel, now);
        let enter = wire::KvmEnter {
            source: Some(transfer.travel.source),
            destination: Some(transfer.travel.destination),
            modifiers: u32::from(modifiers),
            swap_ctrl_command: self.swaps(link),
        };
        if self.send(link, transfer.packet(Action::Enter(enter))) {
            self.switching.mode = Mode::Waiting { transfer, reply };
        } else {
            self.switching.disarm_edge();
            tracing::info!(
                link_id = link,
                transfer_id = id,
                reason = "connection_closed",
                "KVM switch failed"
            );
            if let Some(reply) = reply {
                let _ = reply.send(Err(Error::NeedsDirect));
            }
        }
    }

    pub(super) fn end_transfer(&mut self, reason: &'static str, restore: Option<&KvmPosition>) {
        let role = self.switching.role();
        let mode = mem::replace(&mut self.switching.mode, Mode::Idle);
        let Some(transfer) = mode.transfer() else {
            return;
        };
        let restore = restore.and_then(|position| {
            desktop::restore(self.desktop.displays(), self.screens(), position)
        });
        // Restore the local device first. Sending the close is best effort.
        self.desktop.stop(restore);
        #[cfg(feature = "clipboard")]
        if let Some(peer) = self.peers.get(&transfer.link) {
            peer.clipboard.0.cancel_transfer();
        }
        if let Err(error) = self.desktop.release() {
            self.switching.release_pending = true;
            tracing::debug!(%error, "sharing input release deferred until the desktop returns");
        }
        self.send(transfer.link, transfer.packet(release()));
        self.send(
            transfer.link,
            transfer.packet(Action::Leave(wire::KvmLeave::default())),
        );
        if matches!(mode, Mode::Waiting { .. }) {
            tracing::info!(
                link_id = transfer.link,
                transfer_id = transfer.id,
                reason,
                "KVM switch failed"
            );
        } else {
            tracing::info!(
                link_id = transfer.link,
                transfer_id = transfer.id,
                role,
                reason,
                "KVM control returned"
            );
        }
        if let Mode::Waiting {
            reply: Some(reply), ..
        } = mode
        {
            let _ = reply.send(Err(Error::Rejected));
        }
        self.switching.disarm_edge();
    }

    pub(super) fn switch_tick(&mut self, now: Instant) {
        if self.clock_gap() {
            self.end_transfer("suspend_or_stall", None);
        }
        if now >= self.switching.status_at {
            self.status = self.desktop.status();
            self.switching.status_at = now
                + if self.enabled() {
                    SAFETY_POLL
                } else {
                    Duration::from_secs(1)
                };
            if !self.status.locked
                && self.switching.release_pending
                && self.desktop.release().is_ok()
            {
                self.switching.release_pending = false;
            }
        }
        let blocked = if !self.enabled() {
            Some("sharing_unavailable")
        } else if self.status.locked {
            Some("desktop_locked")
        } else if self.status.secure_input {
            Some("secure_input")
        } else {
            let missing_permission = match self.switching.mode {
                Mode::Sending { .. } | Mode::Waiting { .. } => !matches!(
                    self.status.permission,
                    capture::Permission::Granted | capture::Permission::NotApplicable
                ),
                Mode::Receiving { .. } => self.receive_permission().is_err(),
                Mode::Idle => false,
            };
            missing_permission.then_some("permission_lost")
        };
        if let Some(reason) = blocked {
            self.end_transfer(reason, None);
            return;
        }
        if let Some(transfer) = self.switching.mode.transfer() {
            if now >= transfer.deadline {
                self.end_transfer("peer_timeout", None);
                return;
            }
            if !matches!(self.switching.mode, Mode::Waiting { .. }) && now >= transfer.next_beat {
                let link = transfer.link;
                let packet = transfer.packet(heartbeat());
                if !self.send(link, packet) {
                    self.end_transfer("connection_closed", None);
                    return;
                }
                match &mut self.switching.mode {
                    Mode::Sending { transfer, .. } | Mode::Receiving { transfer, .. } => {
                        transfer.next_beat = now + HEARTBEAT
                    }
                    _ => {}
                }
            }
        }
        if matches!(self.switching.mode, Mode::Sending { .. }) {
            self.desktop.renew();
            let mut motion = (0i32, 0i32);
            for _ in 0..256 {
                let Some(event) = self.desktop.event() else {
                    break;
                };
                match event {
                    capture::Event::Motion { dx, dy } => {
                        motion.0 = motion.0.saturating_add(dx);
                        motion.1 = motion.1.saturating_add(dy);
                    }
                    capture::Event::Released(reason) => {
                        let reason = match reason {
                            capture::Release::Hotkey => "release_hotkey",
                            capture::Release::Desktop => "desktop_unavailable",
                            capture::Release::CaptureLost => "capture_lost",
                        };
                        self.end_transfer(reason, None);
                        return;
                    }
                    event => {
                        if !self.flush_motion(&mut motion) || !self.capture_event(event) {
                            return;
                        }
                    }
                }
            }
            self.flush_motion(&mut motion);
        } else if matches!(self.switching.mode, Mode::Idle) && self.capture_ready().is_ok() {
            self.observe_edge(now);
        }
    }

    fn flush_motion(&mut self, motion: &mut (i32, i32)) -> bool {
        let (dx, dy) = mem::take(motion);
        (dx == 0 && dy == 0) || self.capture_event(capture::Event::Motion { dx, dy })
    }

    fn observe_edge(&mut self, now: Instant) {
        let Some(sample) = self.desktop.cursor() else {
            self.switching.hover = None;
            return;
        };
        let new_slot = sample
            .switch_slot
            .filter(|slot| self.switching.last_slot != Some(*slot));
        self.switching.last_slot = sample.switch_slot;
        if let Some(slot) = new_slot {
            self.slot(slot);
            return;
        }
        let crossing = self.group.as_ref().and_then(|group| {
            let pointer = desktop::observe(self.desktop.displays(), self.screens(), sample.point)?;
            layout::crossing(group, self.key, pointer, |key| {
                // A disconnected peer still occupies its edge in the layout.
                self.switching.edge_disarmed || self.transfer_peer(key).is_some()
            })
        });
        let Some(travel) = crossing else {
            self.switching.hover = None;
            self.switching.edge_disarmed = false;
            return;
        };
        if self.switching.edge_disarmed
            || sample.dragging
            || now < self.switching.cooled_until
            || self.prefs.require_modifier && sample.modifiers & 0x22 == 0
        {
            self.switching.hover = None;
            return;
        }
        if let Some((since, previous)) = &self.switching.hover
            && previous.same_edge(&travel)
        {
            if now.duration_since(*since) >= DWELL
                && let Some(link) = self.transfer_peer(travel.peer)
            {
                self.switching.hover = None;
                self.begin(link, travel, sample.modifiers, None, now);
            }
        } else {
            self.switching.hover = Some((now, travel));
        }
    }

    fn capture_event(&mut self, event: capture::Event) -> bool {
        if let capture::Event::Switch(slot) = event {
            self.slot(slot);
            return false;
        }
        let Mode::Sending {
            transfer,
            translated,
        } = &mut self.switching.mode
        else {
            return false;
        };
        let action = match event {
            capture::Event::Motion { dx, dy } => Action::Motion(wire::RelativeMouseMove {
                display_id: transfer.travel.destination.display_id,
                dx,
                dy,
            }),
            capture::Event::Button { button, down } => {
                let button = match button {
                    MouseButton::Left => wire::MouseButtonKind::Left,
                    MouseButton::Right => wire::MouseButtonKind::Right,
                    MouseButton::Middle => wire::MouseButtonKind::Middle,
                    MouseButton::Back => wire::MouseButtonKind::Back,
                    MouseButton::Forward => wire::MouseButtonKind::Forward,
                };
                Action::Button(wire::MouseButton {
                    button: button as i32,
                    state: edge(down),
                })
            }
            capture::Event::Wheel { dx, dy, unit } => Action::Wheel(wire::MouseWheel {
                delta_x: dx,
                delta_y: dy,
                unit: match unit {
                    ScrollUnit::Pixel => wire::WheelUnit::Pixel,
                    ScrollUnit::Line => wire::WheelUnit::Line,
                } as i32,
                phase: None,
                momentum: None,
            }),
            capture::Event::Key {
                usage,
                down,
                modifiers,
                scan_code,
                virtual_key,
                character,
            } => {
                let character = if !down {
                    translated.remove(&usage)
                } else if self.prefs.translated_keys {
                    if let Some(value) = translated.get(&usage) {
                        Some(*value)
                    } else {
                        character.inspect(|character| {
                            translated.insert(usage, *character);
                        })
                    }
                } else {
                    None
                };
                Action::Key(wire::KvmKey {
                    key: Some(key_event(usage, down, modifiers, character)),
                    scan_code,
                    virtual_key,
                })
            }
            _ => return false,
        };
        let link = transfer.link;
        let packet = transfer.packet(action);
        if self.send(link, packet) {
            true
        } else {
            self.end_transfer("connection_closed", None);
            false
        }
    }

    pub(super) fn transfer_message(&mut self, link: u64, packet: wire::KvmPacket) {
        if self.clock_gap() {
            self.end_transfer("suspend_or_stall", None);
        }
        if self.peers.get(&link).is_none_or(|peer| !peer.authorized) {
            return;
        }
        let id = packet.transfer_id;
        if let Some(Action::Enter(enter)) = packet.action {
            self.accept_enter(link, id, enter);
            return;
        }
        let Some(transfer) = self.switching.mode.transfer() else {
            return;
        };
        if link != transfer.link || id != transfer.id {
            return;
        }
        if Instant::now() >= transfer.deadline {
            self.end_transfer("peer_timeout", None);
            return;
        }
        match packet.action {
            Some(Action::Ack(ack)) if matches!(self.switching.mode, Mode::Waiting { .. }) => {
                self.begin_capture(ack.accepted)
            }
            Some(Action::Heartbeat(_)) => match &mut self.switching.mode {
                Mode::Sending { transfer, .. } | Mode::Receiving { transfer, .. } => {
                    transfer.deadline = Instant::now() + LEASE
                }
                _ => {}
            },
            Some(Action::Leave(leave)) => {
                let restore = if matches!(self.switching.mode, Mode::Sending { .. })
                    && leave
                        .destination
                        .as_ref()
                        .is_some_and(|pos| layout::point_at(self.screens(), pos, 4.0).is_some())
                {
                    leave.destination.as_ref()
                } else {
                    None
                };
                let reason = if restore.is_some() {
                    "screen_edge"
                } else {
                    "peer_left"
                };
                self.end_transfer(reason, restore);
            }
            Some(Action::Release(_)) if matches!(self.switching.mode, Mode::Receiving { .. }) => {
                if self.desktop.release().is_err() {
                    self.end_transfer("input_release_failed", None);
                }
            }
            Some(Action::Motion(motion))
                if matches!(self.switching.mode, Mode::Receiving { .. }) =>
            {
                self.move_remote(motion)
            }
            Some(Action::Key(key)) if matches!(self.switching.mode, Mode::Receiving { .. }) => {
                let Some(mut key) = key.key else {
                    self.end_transfer("invalid_input", None);
                    return;
                };
                if matches!(self.switching.mode, Mode::Receiving { swap: true, .. }) {
                    key = desktop::swap_modifiers(key);
                }
                if self.desktop.inject(Payload::KeyEvent(key)).is_err() {
                    self.end_transfer("input_injection_failed", None);
                }
            }
            Some(Action::Button(button))
                if matches!(self.switching.mode, Mode::Receiving { .. }) =>
            {
                if self.desktop.inject(Payload::MouseButton(button)).is_err() {
                    self.end_transfer("input_injection_failed", None);
                }
            }
            Some(Action::Wheel(wheel)) if matches!(self.switching.mode, Mode::Receiving { .. }) => {
                if self.desktop.inject(Payload::MouseWheel(wheel)).is_err() {
                    self.end_transfer("input_injection_failed", None);
                }
            }
            _ => {}
        }
    }

    fn swap_supported(&self, link: u64) -> bool {
        self.peers.get(&link).is_some_and(|peer| {
            matches!(
                (self.local.platform(), peer.remote.platform),
                (wire::Platform::Macos, wire::Platform::Windows)
                    | (wire::Platform::Windows, wire::Platform::Macos)
            )
        })
    }

    fn swaps(&self, link: u64) -> bool {
        let Some(peer) = self.peers.get(&link) else {
            return false;
        };
        self.swap_supported(link)
            && self
                .group
                .as_ref()
                .and_then(|group| layout::member(group, &peer.remote.key))
                .and_then(|member| self.prefs.swap.get(&member.device_id))
                .copied()
                .unwrap_or(false)
    }

    fn accept_enter(&mut self, link: u64, id: u64, enter: wire::KvmEnter) {
        self.status = self.desktop.status();
        let result = (|| {
            self.receive_permission()?;
            if !self.enabled()
                || self.status.locked
                || self.status.secure_input
                || self.switching.release_pending
                || !matches!(self.switching.mode, Mode::Idle)
            {
                return Err(Error::Rejected);
            }
            if enter.modifiers > 255 {
                return Err(Error::Invalid);
            }
            let peer = self.peers.get(&link).ok_or(Error::Rejected)?.remote.key;
            if id & 1 != u64::from(peer > self.key) {
                return Err(Error::Invalid);
            }
            let source = enter.source.ok_or(Error::Invalid)?;
            let destination = enter.destination.ok_or(Error::Invalid)?;
            let member = self
                .group
                .as_ref()
                .and_then(|group| layout::member(group, &peer))
                .ok_or(Error::Rejected)?;
            if layout::point_at(&member.screens, &source, 0.0).is_none()
                || source.edge() != layout::opposite(destination.edge())
            {
                return Err(Error::Invalid);
            }
            let pointer =
                layout::point_at(self.screens(), &destination, 3.0).ok_or(Error::Invalid)?;
            let screen = self
                .local
                .screens
                .iter()
                .find(|screen| screen.display_id == pointer.display)
                .ok_or(Error::Invalid)?;
            self.desktop.release()?;
            self.desktop.place(screen, pointer.point)?;
            let now = Instant::now();
            let transfer = Transfer::new(
                link,
                id,
                Travel {
                    peer,
                    source,
                    destination,
                },
                now,
            );
            let swap = self.swaps(link) || enter.swap_ctrl_command && self.swap_supported(link);
            self.switching.mode = Mode::Receiving {
                transfer,
                pointer,
                return_at: now + DWELL,
                swap,
                #[cfg(feature = "clipboard")]
                clipboard_received: false,
            };
            Ok(())
        })();
        match result {
            Ok(()) => {
                self.send(link, link::packet(id, release()));
                if self.send(link, link::packet(id, ack(true))) {
                    tracing::info!(link_id = link, transfer_id = id, "KVM receiving control");
                } else {
                    self.end_transfer("connection_closed", None);
                }
            }
            Err(error) => {
                tracing::info!(link_id = link, transfer_id = id, %error, permission = ?self.status.permission, desktop_locked = self.status.locked, secure_input = self.status.secure_input, "KVM incoming switch refused");
                self.send(link, link::packet(id, ack(false)));
            }
        }
    }

    fn begin_capture(&mut self, accepted: bool) {
        let Mode::Waiting {
            mut transfer,
            reply,
        } = mem::replace(&mut self.switching.mode, Mode::Idle)
        else {
            return;
        };
        self.status = self.desktop.status();
        let sample = self.desktop.cursor();
        let result = (|| {
            if !accepted {
                return Err(Error::Rejected);
            }
            self.capture_ready()?;
            if sample.is_some_and(|sample| sample.dragging) {
                return Err(Error::Rejected);
            }
            self.desktop.start(&self.prefs.release_hotkey)?;
            Ok(())
        })();
        if result.is_ok() {
            let now = Instant::now();
            transfer.deadline = now + LEASE;
            transfer.next_beat = now;
            let link = transfer.link;
            let id = transfer.id;
            self.switching.mode = Mode::Sending {
                transfer,
                translated: BTreeMap::new(),
            };
            let mut sent = self.send(link, link::packet(id, release()));
            let mask = sample.map_or(0, |sample| sample.modifiers);
            for i in 0..8 {
                if mask & (1 << i) != 0 {
                    let usage = HidUsage::keyboard(0xe0 + i);
                    let key = wire::KvmKey {
                        key: Some(key_event(usage, true, mask, None)),
                        ..Default::default()
                    };
                    sent &= self.send(link, link::packet(id, Action::Key(key)));
                }
            }
            if !sent {
                self.end_transfer("connection_closed", None);
            } else {
                tracing::info!(link_id = link, transfer_id = id, "KVM sent control");
            }
            #[cfg(feature = "clipboard")]
            if sent
                && let Some(clipboard) = self.transfer_clipboard()
                && let Some(peer) = self.peers.get(&link)
                && peer.remote.clipboard
            {
                peer.clipboard.0.start(clipboard, id, peer.remote.files);
            }
        } else if let Err(error) = &result {
            tracing::info!(link_id = transfer.link, transfer_id = transfer.id, %error, peer_accepted = accepted, permission = ?self.status.permission, secure_input = self.status.secure_input, "KVM switch failed");
            self.send(
                transfer.link,
                transfer.packet(Action::Leave(wire::KvmLeave::default())),
            );
            self.switching.disarm_edge();
        }
        if let Some(reply) = reply {
            let _ = reply.send(result);
        }
    }

    fn move_remote(&mut self, motion: wire::RelativeMouseMove) {
        let Mode::Receiving {
            transfer,
            pointer,
            return_at,
            ..
        } = &self.switching.mode
        else {
            return;
        };
        if motion.dx.unsigned_abs() > 32768 || motion.dy.unsigned_abs() > 32768 {
            self.end_transfer("invalid_motion", None);
            return;
        }
        let screens = &self.local.screens;
        let Some((next, attempted)) = layout::move_pointer(screens, *pointer, motion.dx, motion.dy)
        else {
            self.end_transfer("display_unavailable", None);
            return;
        };
        let Some(screen) = screens
            .iter()
            .find(|screen| screen.display_id == next.display)
        else {
            self.end_transfer("display_unavailable", None);
            return;
        };
        if self.desktop.place(screen, next.point).is_err() {
            self.end_transfer("input_injection_failed", None);
            return;
        }
        let returning = (Instant::now() >= *return_at && next.point != attempted)
            .then(|| {
                let peer = transfer.travel.peer;
                self.group
                    .as_ref()
                    .and_then(|group| layout::crossing(group, self.key, next, |key| key == peer))
                    .filter(|travel| layout::pushed_past(screen, attempted, travel.source.edge()))
                    .map(|travel| (travel.source, travel.destination))
                    .or_else(|| {
                        let position = transfer.travel.destination;
                        (position.display_id == next.display
                            && layout::pushed_past(screen, attempted, position.edge()))
                        .then(|| {
                            (
                                layout::position(screen, position.edge(), next.point),
                                transfer.travel.source,
                            )
                        })
                    })
            })
            .flatten();
        if let Some((source, destination)) = returning {
            self.send(transfer.link, transfer.packet(release()));
            self.send(
                transfer.link,
                transfer.packet(Action::Leave(wire::KvmLeave {
                    source: Some(source),
                    destination: Some(destination),
                })),
            );
            self.end_transfer("screen_edge", None);
        } else if let Mode::Receiving { pointer, .. } = &mut self.switching.mode {
            *pointer = next;
        }
    }

    #[cfg(feature = "clipboard")]
    fn transfer_clipboard(&self) -> Option<clipboard::System> {
        if !self.desktop.clipboard_enabled() {
            return None;
        }
        Some(
            self.desktop
                .clipboard_factory()
                .map_or_else(|| self.clipboard.clone(), clipboard::System::User),
        )
    }

    #[cfg(feature = "clipboard")]
    pub(super) fn incoming_clipboard(&mut self, link: u64, offer: clipboard::Offer) {
        if let Some(clipboard) = self.transfer_clipboard()
            && let Mode::Receiving {
                transfer,
                clipboard_received,
                ..
            } = &mut self.switching.mode
            && transfer.link == link
            && transfer.id == offer.wire.sequence
            && !*clipboard_received
            && let Some(peer) = self.peers.get(&link)
            && peer.authorized
            && peer.remote.clipboard
        {
            *clipboard_received = true;
            peer.clipboard.0.accept(clipboard, offer, peer.remote.files);
        }
    }
}

fn edge(down: bool) -> i32 {
    if down {
        wire::KeyState::Down as i32
    } else {
        wire::KeyState::Up as i32
    }
}

fn key_event(
    usage: HidUsage,
    down: bool,
    modifiers: u8,
    character: Option<char>,
) -> wire::KeyEvent {
    wire::KeyEvent {
        usage_code: usage.0,
        state: edge(down),
        modifiers: u32::from(modifiers),
        character: character.map(|character| character.to_string()),
        mode: if character.is_some() {
            wire::KeyMode::Translated
        } else {
            wire::KeyMode::Mapped
        } as i32,
    }
}
