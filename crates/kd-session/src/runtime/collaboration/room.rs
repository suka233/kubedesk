use super::*;
#[cfg(feature = "audio")]
use crate::runtime::features::{VoicePresence, VoiceRoom};
use wire::{PresenceAction as Action, PresenceCommand, PresencePointer, PresenceResult as Status};

const BLOCKED_INTERVAL: Duration = Duration::from_secs(1);

pub(super) struct Member {
    pub participant: Participant,
    pub session_id: String,
    pub peer: Peer,
    pub displays: DisplayMap,
    pub can_view: bool,
    pub trusted: bool,
    release: Release,
    activity: Option<watch::Receiver<Option<Instant>>>,
    pointer: Option<Location>,
    pointer_visible: bool,
    last_pointer_sent: Option<Instant>,
    last_blocked: Option<Instant>,
}

impl Member {
    pub fn new(
        session_id: String,
        participant: Participant,
        peer: Peer,
        displays: DisplayMap,
        can_view: bool,
        release: Release,
        activity: Option<watch::Receiver<Option<Instant>>>,
    ) -> Self {
        Self {
            participant,
            session_id,
            peer,
            displays,
            can_view,
            trusted: false,
            release,
            activity,
            pointer: None,
            pointer_visible: false,
            last_pointer_sent: None,
            last_blocked: None,
        }
    }

    fn kind(&self) -> ParticipantKind {
        self.participant.kind()
    }

    pub(super) fn can_control(&self) -> bool {
        self.participant.can_input && self.kind() == ParticipantKind::Remote
    }

    pub(super) fn can_disconnect(&self) -> bool {
        self.trusted && self.can_view && self.can_control()
    }
}

/// What a participant keeps open on the desktop.
#[derive(PartialEq)]
struct DesktopUse {
    app_views: Vec<String>,
    window_match: bool,
}

pub(super) struct Room {
    desktop: u64,
    shared: Arc<Shared>,
    pub members: BTreeMap<u64, Member>,
    pub holder: Option<u64>,
    pub recent: Option<u64>,
    locked: bool,
    since_ms: u64,
    last_input: Option<Instant>,
    pub local_until: Option<Instant>,
    local_since_ms: u64,
    requests: BTreeSet<u64>,
    next_color: u32,
    local: Participant,
    desktop_pointer: Option<Location>,
    desktop_use: BTreeMap<u64, DesktopUse>,
    #[cfg(feature = "audio")]
    pub voice: Arc<VoiceRoom>,
    #[cfg(feature = "audio")]
    voice_presence: BTreeMap<u64, VoicePresence>,
    #[cfg(feature = "agent")]
    pub agent_input: Option<watch::Receiver<()>>,
}

impl Room {
    pub fn new(desktop: u64, shared: Arc<Shared>) -> Self {
        Self {
            desktop,
            shared,
            members: BTreeMap::new(),
            holder: None,
            recent: None,
            locked: false,
            since_ms: unix_ms(),
            last_input: None,
            local_until: None,
            local_since_ms: 0,
            requests: BTreeSet::new(),
            next_color: 0,
            desktop_pointer: None,
            desktop_use: BTreeMap::new(),
            #[cfg(feature = "audio")]
            voice: Arc::new(VoiceRoom::default()),
            #[cfg(feature = "audio")]
            voice_presence: BTreeMap::new(),
            #[cfg(feature = "agent")]
            agent_input: None,
            local: local_participant(),
        }
    }

    pub fn desktop_pointer(
        &mut self,
        point: Option<Location>,
        activity: Option<Instant>,
        now: Instant,
    ) -> bool {
        let local_changed = self.update_local(activity, now);
        if self.desktop_pointer == point {
            return local_changed;
        }
        let display_changed = self.desktop_pointer.as_ref().map(|point| &point.native_id)
            != point.as_ref().map(|point| &point.native_id);
        self.desktop_pointer = point;
        if local_changed || self.operator_id().is_none() {
            return local_changed;
        }
        if !display_changed {
            self.publish_holder_positions();
        }
        display_changed
    }

    fn operator_id(&self) -> Option<u64> {
        if self.local_until.is_some() {
            Some(LOCAL_ID)
        } else {
            self.holder
        }
    }

    pub fn publish_holder_positions(&self) {
        let holder_id = self.operator_id();
        for member in self.members.values() {
            let position = holder_id.filter(|_| member.can_view).and_then(|id| {
                let point = self.desktop_pointer.as_ref()?.point(&member.displays)?;
                Some(PresencePointer {
                    participant_id: id,
                    point: Some(point),
                })
            });
            member.peer.holder_position.send_if_modified(|previous| {
                if *previous == position {
                    return false;
                }
                *previous = position;
                true
            });
        }
    }

    pub fn agent_wait(&self) -> Option<watch::Receiver<()>> {
        #[cfg(feature = "agent")]
        if let Some(active) = &self.agent_input
            && active.has_changed().is_ok()
        {
            return Some(active.clone());
        }
        None
    }

    pub fn snapshot(&self, self_id: Option<u64>) -> PresenceState {
        let (mode, holder_id, since_ms) = if self.local_until.is_some() {
            (ControlMode::Local, Some(LOCAL_ID), self.local_since_ms)
        } else {
            let mode = match self.holder {
                None => ControlMode::Idle,
                Some(_) if self.locked => ControlMode::Locked,
                Some(_) => ControlMode::Automatic,
            };
            (mode, self.holder, self.since_ms)
        };
        let can_disconnect = self_id
            .and_then(|id| self.members.get(&id))
            .is_some_and(Member::can_disconnect);
        let mut participants: Vec<_> = std::iter::once(&self.local)
            .chain(self.members.values().map(|member| &member.participant))
            .map(|participant| self.update_participant(participant.clone()))
            .collect();
        if can_disconnect {
            for participant in &mut participants {
                if let Some(used) = self.desktop_use.get(&participant.id) {
                    participant.app_views.clone_from(&used.app_views);
                    participant.window_match = used.window_match;
                }
            }
        }
        PresenceState {
            voice_active: participants.iter().any(|participant| participant.in_voice),
            participants,
            self_id,
            mode: mode as i32,
            holder_id,
            since_ms,
            requesting_ids: self.requests.iter().copied().collect(),
            can_disconnect: Some(can_disconnect),
            holder_position: None,
            holder_display_id: holder_id.and_then(|_| {
                let member = self.members.get(&self_id?)?;
                member
                    .displays
                    .id(&self.desktop_pointer.as_ref()?.native_id)
            }),
        }
    }

    fn update_participant(&self, participant: Participant) -> Participant {
        #[cfg(feature = "audio")]
        if let Some(voice) = self.voice_presence.get(&participant.id) {
            return Participant {
                in_voice: true,
                voice_muted: voice.muted,
                voice_muted_by_host: voice.muted_by_host,
                speaking: voice.speaking,
                ..participant
            };
        }
        participant
    }

    pub fn refresh_use(&mut self, match_window: &MatchWindowSlot, app_view: &AppViewSlot) -> bool {
        let matched = match_window.participant();
        let current: BTreeMap<_, _> = self
            .members
            .keys()
            .map(|&id| {
                let used = DesktopUse {
                    app_views: app_view.app_names(id),
                    window_match: matched == Some(id),
                };
                (id, used)
            })
            .filter(|(_, used)| used.window_match || !used.app_views.is_empty())
            .collect();
        if current == self.desktop_use {
            return false;
        }
        self.desktop_use = current;
        true
    }

    #[cfg(feature = "audio")]
    pub fn refresh_voice(&mut self) -> bool {
        let voice = self.voice.presence();
        if voice == self.voice_presence {
            return false;
        }
        self.voice_presence = voice;
        true
    }

    pub fn join(&mut self, mut member: Member) -> Participant {
        member.participant.color = self.next_color % 8;
        self.next_color += 1;
        let participant = member.participant.clone();
        self.members.insert(participant.id, member);
        participant
    }

    pub fn leave(&mut self, id: u64) {
        self.hide(id);
        let member = self.members.remove(&id).expect("member leaving");
        if self.holder == Some(id) {
            // Cleanup is also attempted by the session before detaching.
            if let Err(error) = (member.release)() {
                tracing::warn!(%error, "could not release departing participant input");
            }
            self.holder = None;
            self.locked = false;
            self.last_input = None;
            self.since_ms = unix_ms();
            self.requests.clear();
        }
        if self.recent == Some(id) {
            self.recent = None;
        }
        self.requests.remove(&id);
        self.notice(Event::Left, member.participant, None, Some(id));
    }

    pub fn notice(
        &self,
        kind: Event,
        participant: Participant,
        target: Option<u64>,
        exclude: Option<u64>,
    ) {
        self.shared.emit(
            self.desktop,
            event(kind, participant, SharedAction::Unspecified),
            target,
            exclude,
        );
    }

    fn set_holder(&mut self, id: Option<u64>, locked: bool, now: Instant) -> Result<()> {
        if self.holder == id && self.locked == locked {
            return Ok(());
        }
        if self.holder != id {
            if let Some(previous) = self.holder {
                (self.members[&previous].release)()?;
            }
            self.holder = id;
            if let Some(id) = id {
                self.recent = Some(id);
                self.hide(id);
            }
            self.last_input = id.map(|_| now);
            self.requests.clear();
        }
        self.locked = locked;
        self.since_ms = unix_ms();
        Ok(())
    }

    pub fn permissions(
        &mut self,
        id: u64,
        can_view: bool,
        can_input: bool,
        now: Instant,
    ) -> ((), bool) {
        let member = self.members.get_mut(&id).expect("attached member");
        let changed = member.can_view != can_view || member.participant.can_input != can_input;
        if !changed {
            return ((), false);
        }
        member.can_view = can_view;
        member.participant.can_input = can_input;
        if !can_view {
            self.hide(id);
        }
        if !can_input {
            self.requests.remove(&id);
            if self.holder == Some(id)
                && let Err(error) = self.set_holder(None, false, now)
            {
                // Do not grant input to another participant before cleanup can be retried.
                tracing::warn!(%error, "could not release revoked participant input");
            }
        }
        ((), true)
    }

    pub fn local_input(&mut self, at: Instant, now: Instant) -> bool {
        if self.local_until.is_some_and(|deadline| deadline > now) {
            self.local_until = self.local_until.max(Some(at + HANDOFF));
            return false;
        }
        if let Some(holder) = self.holder
            && let Err(error) = (self.members[&holder].release)()
        {
            tracing::warn!(%error, "could not release input before local priority");
        }
        self.local_until = Some(at + HANDOFF);
        self.local_since_ms = unix_ms();
        true
    }

    pub fn update_local(&mut self, activity: Option<Instant>, now: Instant) -> bool {
        let hardware = self
            .members
            .values()
            .filter_map(|member| member.activity.as_ref().and_then(|clock| *clock.borrow()))
            .chain(activity)
            .max();
        if let Some(at) = hardware.filter(|at| *at + HANDOFF > now) {
            return self.local_input(at, now);
        }
        self.expire_local(now)
    }

    pub fn expire_local(&mut self, now: Instant) -> bool {
        if self.local_until.is_none_or(|until| until > now) {
            return false;
        }
        self.local_until = None;
        self.since_ms = unix_ms();
        true
    }

    pub fn local_control(&mut self, action: HostControl, now: Instant) -> Result<()> {
        self.expire_local(now);
        match action {
            HostControl::Reclaim => {
                self.set_holder(None, false, now)?;
                self.local_input(now, now);
            }
            HostControl::Unlock if self.locked => self.set_holder(self.holder, false, now)?,
            HostControl::Unlock => {}
            #[cfg(feature = "audio")]
            HostControl::MuteVoice(id) => return self.voice.force_mute(id),
            #[cfg(feature = "audio")]
            HostControl::SetLocalVoiceMuted(muted) => return self.voice.mute_local(muted),
            #[cfg(feature = "audio")]
            HostControl::JoinLocalVoice => unreachable!("group voice join runs asynchronously"),
            #[cfg(feature = "audio")]
            HostControl::LeaveLocalVoice => return self.voice.leave_local(),
            HostControl::Transfer(id) => {
                if !self.members.get(&id).is_some_and(Member::can_control) {
                    return Err(Error::PermissionDenied);
                }
                self.set_holder(Some(id), false, now)?;
            }
        }
        Ok(())
    }

    pub fn input(&mut self, id: u64, input: Input, now: Instant) -> (Result<InputDecision>, bool) {
        let member = self.members.get_mut(&id).expect("attached member");
        let is_agent = member.kind() == ParticipantKind::Agent;
        let can_input = member.participant.can_input;
        let can_view = member.can_view;
        let local = self.local_until.is_some();
        let single = self.members.len() == 1;
        let owner = self.holder == Some(id);
        if let Input::Move(location) = &input
            && let Some(location) = location
        {
            self.members.get_mut(&id).expect("attached member").pointer = Some(location.clone());
        }
        if matches!(input, Input::ReleaseAll) {
            // This only releases input tracked by the sender's injector.
            return (
                Ok(if can_input {
                    InputDecision::Inject(None)
                } else {
                    InputDecision::Drop
                }),
                false,
            );
        }
        if can_input && !local && owner {
            self.last_input = Some(now);
            return (Ok(InputDecision::Inject(None)), false);
        }
        let eligible = if is_agent {
            self.holder.is_none()
                || self
                    .holder
                    .is_some_and(|owner| self.members[&owner].kind() == ParticipantKind::Agent)
        } else {
            !self.locked
                && (self
                    .holder
                    .is_some_and(|owner| self.members[&owner].kind() == ParticipantKind::Agent)
                    || self
                        .last_input
                        .is_none_or(|last| now.duration_since(last) >= HANDOFF))
        };
        if can_input && !local && (single || eligible && matches!(input, Input::Press { .. })) {
            let position = if !single {
                self.members[&id].pointer.clone()
            } else {
                None
            };
            return match self.set_holder(Some(id), false, now) {
                Ok(()) => (Ok(InputDecision::Inject(position)), true),
                Err(error) => (Err(error), false),
            };
        }
        match input {
            Input::Move(Some(_)) if can_view => self.move_pointer(id, now),
            Input::Press { click } => {
                if click && can_view {
                    self.signal(id);
                }
                self.blocked(id, now);
            }
            _ => {}
        }
        (Ok(InputDecision::Drop), false)
    }

    pub fn command(&mut self, id: u64, request: PresenceCommand, now: Instant) -> (Status, bool) {
        let me = &self.members[&id];
        if !me.can_view {
            return (Status::Denied, false);
        }
        let action = request.action();
        if matches!(action, Action::MovePointer | Action::Signal) {
            let Some(location) = request
                .point
                .and_then(|point| Location::from_point(&me.displays, point))
            else {
                return (Status::Invalid, false);
            };
            self.members.get_mut(&id).expect("attached member").pointer = Some(location);
            if action == Action::Signal {
                self.signal(id);
            } else if self.holder != Some(id) || self.local_until.is_some() {
                self.move_pointer(id, now);
            }
            return (Status::Ok, false);
        }
        if action == Action::HidePointer {
            self.hide(id);
            return (Status::Ok, false);
        }
        if action == Action::CancelRequest {
            return (Status::Ok, self.requests.remove(&id));
        }
        if !me.can_control() {
            return (Status::Denied, false);
        }
        let owner = self.holder == Some(id) && self.local_until.is_none();
        let change = match action {
            Action::Request if owner => return (Status::Ok, false),
            Action::Request
                if self.local_until.is_none()
                    && self.holder.is_none_or(|owner| {
                        self.members[&owner].kind() == ParticipantKind::Agent
                    }) =>
            {
                self.set_holder(Some(id), false, now)
            }
            Action::Request if self.requests.insert(id) => {
                let target = if self.local_until.is_none() {
                    self.holder
                } else {
                    Some(LOCAL_ID)
                };
                self.notice(
                    Event::ControlRequested,
                    me.participant.clone(),
                    target,
                    None,
                );
                return (Status::Ok, true);
            }
            Action::Request => return (Status::Ok, false),
            Action::Lock if owner && !self.locked => self.set_holder(Some(id), true, now),
            Action::Unlock if owner && self.locked => self.set_holder(Some(id), false, now),
            Action::Lock | Action::Unlock if owner => return (Status::Ok, false),
            Action::GiveBack if owner => self.set_holder(None, false, now),
            Action::Accept | Action::Reject if owner => {
                let target = request.participant_id;
                if !self.requests.contains(&target) {
                    return (Status::Stale, false);
                }
                if action == Action::Accept {
                    self.set_holder(Some(target), false, now)
                } else {
                    self.requests.remove(&target);
                    self.notice(
                        Event::RequestRejected,
                        me.participant.clone(),
                        Some(target),
                        None,
                    );
                    return (Status::Ok, true);
                }
            }
            Action::Unspecified => return (Status::Invalid, false),
            _ => return (Status::Denied, false),
        };
        match change {
            Ok(()) => (Status::Ok, true),
            Err(error) => {
                tracing::warn!(%error, "could not release collaborative input");
                (Status::Denied, false)
            }
        }
    }

    fn move_pointer(&mut self, id: u64, now: Instant) {
        let member = self.members.get_mut(&id).expect("attached member");
        if member
            .last_pointer_sent
            .is_some_and(|last| now.duration_since(last) < MOVE_INTERVAL)
        {
            return;
        }
        member.last_pointer_sent = Some(now);
        member.pointer_visible = true;
        let position = member.pointer.clone();
        self.send_pointer(id, position, false);
    }

    fn hide(&mut self, id: u64) {
        let member = self.members.get_mut(&id).expect("attached member");
        if std::mem::take(&mut member.pointer_visible) {
            self.send_pointer(id, None, false);
        }
    }

    fn signal(&self, id: u64) {
        if let Some(point) = self.members[&id]
            .pointer
            .clone()
            .or_else(|| self.desktop_pointer.clone())
        {
            self.send_pointer(id, Some(point), true);
        }
    }

    fn send_pointer(&self, id: u64, location: Option<Location>, signal: bool) {
        for (&recipient, member) in &self.members {
            if !member.can_view || !signal && recipient == id {
                continue;
            }
            let point = location
                .as_ref()
                .and_then(|location| location.point(&member.displays));
            if point.is_some() || !signal {
                let _ = member.peer.pointers.send((
                    self.desktop,
                    signal,
                    PresencePointer {
                        participant_id: id,
                        point,
                    },
                ));
            }
        }
    }

    fn blocked(&mut self, id: u64, now: Instant) {
        let blocked_by = if self.local_until.is_some() {
            Some(self.local.clone())
        } else {
            self.holder
                .map(|holder| self.members[&holder].participant.clone())
        };
        let member = self.members.get_mut(&id).expect("attached member");
        if member.can_view
            && let Some(actor) = blocked_by
            && member
                .last_blocked
                .is_none_or(|last| now.duration_since(last) >= BLOCKED_INTERVAL)
        {
            member.last_blocked = Some(now);
            self.notice(Event::Blocked, actor, Some(id), None);
        }
    }
}
