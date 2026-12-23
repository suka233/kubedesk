use std::{
    cell::RefCell,
    collections::{BTreeMap, BTreeSet, HashMap},
    rc::Rc,
    sync::{Arc, Mutex},
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use kd_proto::v1::{
    self as wire, ControlMode, Participant, ParticipantKind, Platform, PresenceEvent,
    PresenceEventKind as Event, PresenceState, SharedAction,
};
use tokio::{
    sync::{broadcast, mpsc, oneshot, watch},
    time::Instant,
};

use super::DisplayMap;
use super::host::{AppViewSlot, MatchWindowSlot};
use crate::{Error, Result};

pub(super) mod capture;
pub(super) mod chat;
mod room;
mod stream;
pub use chat::{HostGroupChat, HostGroupChatMessage};
use room::{Member, Room};
pub use stream::SessionCollaboration;
pub(super) use stream::{HostCall, PresenceClient, serve};

const HANDOFF: Duration = Duration::from_millis(1500);
const LOCAL_ID: u64 = 0;
const CHANNEL_CAPACITY: usize = 128;
const MOVE_INTERVAL: Duration = Duration::from_nanos(1_000_000_000u64.div_ceil(30));

pub(crate) fn negotiated(caps: &kd_proto::NegotiatedCapabilities) -> bool {
    caps.features.contains(&wire::Feature::Collaboration)
        && caps.channels.contains(&wire::ChannelKind::Presence)
}

/// Bounds a presentation label to the maximum encoded name length.
pub fn display_name(value: &str) -> String {
    let mut name = String::new();
    for ch in value.trim().chars().filter(|ch| !ch.is_control()) {
        if name.len() + ch.len_utf8() > 128 {
            break;
        }
        name.push(ch);
    }
    name
}

fn unix_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64
}

fn local_participant() -> Participant {
    Participant {
        id: LOCAL_ID,
        display_name: "Local".into(),
        platform: super::media::local_platform() as i32,
        kind: ParticipantKind::Local as i32,
        can_input: true,
        ..Default::default()
    }
}

/// Latest collaboration state. Reading it returns an owned snapshot.
#[derive(Clone)]
pub struct CollaborationChanges<T>(watch::Receiver<Arc<T>>);

impl<T> CollaborationChanges<T> {
    /// Whether a newer value is ready to read.
    pub fn has_changed(&self) -> bool {
        self.0.has_changed().unwrap_or(false)
    }

    /// Returns the latest value and marks it seen.
    pub fn latest(&mut self) -> Arc<T> {
        self.0.borrow_and_update().clone()
    }

    /// Waits for the next version, coalescing changes made while the reader was busy.
    pub async fn changed(&mut self) -> Result<Arc<T>> {
        self.0.changed().await.map_err(|_| Error::Closed)?;
        Ok(self.latest())
    }
}

/// Collaboration state for one host desktop.
#[derive(Clone, Debug, PartialEq)]
pub struct HostCollaborationState {
    /// Zero for a standalone host or the opaque Windows login key.
    pub desktop_id: u64,
    /// Participants and the current control state.
    pub state: PresenceState,
    /// Maps remote participant IDs to the host application's existing session IDs.
    pub sessions: BTreeMap<u64, String>,
}

/// An event scoped to one host desktop.
#[derive(Clone, Debug)]
pub struct HostCollaborationEvent {
    /// Zero for a standalone host or the opaque Windows login key.
    pub desktop_id: u64,
    /// The collaboration event.
    pub event: PresenceEvent,
    recipient: Option<u64>,
    excluded: Option<u64>,
}

impl HostCollaborationEvent {
    fn visible_to(&self, id: u64, desktop: Option<u64>) -> bool {
        desktop == Some(self.desktop_id)
            && self.recipient.is_none_or(|recipient| recipient == id)
            && self.excluded != Some(id)
    }
}

/// Local host controls for one desktop.
#[derive(Clone, Copy, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum HostControl {
    /// Clears the remote holder and gives the local user a control interval.
    Reclaim,
    /// Changes the current locked grant to automatic.
    Unlock,
    /// Transfers the grant to an eligible human controller.
    Transfer(u64),
    /// Mute one remote microphone in the desktop's group call.
    #[cfg(feature = "audio")]
    MuteVoice(u64),
    /// Changes the host user's microphone in a group call.
    #[cfg(feature = "audio")]
    SetLocalVoiceMuted(bool),
    /// Joins the ongoing group call using this desktop's local devices.
    #[cfg(feature = "audio")]
    JoinLocalVoice,
    /// Removes the host user from the group call.
    #[cfg(feature = "audio")]
    LeaveLocalVoice,
}

struct LocalCommand {
    desktop: u64,
    action: HostControl,
    reply: oneshot::Sender<Result<()>>,
}

/// Sendable application access to the host's collaboration rooms.
#[derive(Clone)]
pub struct HostCollaborationHandle {
    changes: CollaborationChanges<Vec<HostCollaborationState>>,
    events: broadcast::Sender<HostCollaborationEvent>,
    commands: mpsc::Sender<LocalCommand>,
    chat: HostGroupChat,
}

impl HostCollaborationHandle {
    /// Observes snapshots of active desktops and their participants.
    pub fn changes(&self) -> CollaborationChanges<Vec<HostCollaborationState>> {
        self.changes.clone()
    }

    /// Subscribes to transient events across all hosted desktops.
    pub fn events(&self) -> broadcast::Receiver<HostCollaborationEvent> {
        self.events.subscribe()
    }

    /// Accesses the chat for the host's active desktop groups.
    pub fn group_chat(&self) -> HostGroupChat {
        self.chat.clone()
    }

    /// Applies a local control action to the named desktop.
    pub async fn control(&self, desktop: u64, action: HostControl) -> Result<()> {
        let (reply, result) = oneshot::channel();
        self.commands
            .send(LocalCommand {
                desktop,
                action,
                reply,
            })
            .await
            .map_err(|_| Error::Closed)?;
        result.await.map_err(|_| Error::Closed)?
    }

    /// Joins an active desktop group call with explicit local consent.
    #[cfg(feature = "audio")]
    pub async fn join_local_voice(&self, desktop: u64) -> Result<()> {
        self.control(desktop, HostControl::JoinLocalVoice).await
    }
}

/// A release callback tied to the input injector on its owner thread.
type Release = Rc<dyn Fn() -> kd_input::Result<()>>;

/// Ends the named session for the controller with the given display name.
type Disconnect = Rc<dyn Fn(&str, String) -> bool>;

#[derive(Clone, Default)]
struct Access {
    desktop: Option<u64>,
    participant: Option<Arc<Participant>>,
    clipboard: Option<u64>,
    shared: bool,
    annotation_clear: bool,
    inject: bool,
    other_count: u32,
    #[cfg(feature = "audio")]
    voice: Option<Arc<super::features::VoiceRoom>>,
    #[cfg(feature = "assist")]
    all_other_count: u32,
}

struct Shared {
    access: Mutex<HashMap<u64, Access>>,
    events: broadcast::Sender<HostCollaborationEvent>,
    chat: HostGroupChat,
}

impl Shared {
    fn emit(
        &self,
        desktop_id: u64,
        event: PresenceEvent,
        recipient: Option<u64>,
        excluded: Option<u64>,
    ) {
        let _ = self.events.send(HostCollaborationEvent {
            desktop_id,
            event,
            recipient,
            excluded,
        });
    }
}

struct HostState {
    next_id: u64,
    next_clipboard: u64,
    rooms: BTreeMap<u64, Room>,
    changes: watch::Sender<Arc<Vec<HostCollaborationState>>>,
    shared: Arc<Shared>,
    commands: Option<mpsc::Receiver<LocalCommand>>,
    physical: HashMap<u64, watch::Receiver<Option<Instant>>>,
    captures: capture::SharedCaptures,
    match_window: MatchWindowSlot,
    app_view: AppViewSlot,
    disconnect: Option<Disconnect>,
}

/// Owner-thread collaboration arbiter. Share one instance between all host sessions.
///
/// Native input cleanup and the first input of the next holder are ordered on
/// this thread. Network workers only receive owned snapshots or post commands.
#[derive(Clone)]
pub struct CollaborationHost(Rc<RefCell<HostState>>);

impl Default for CollaborationHost {
    fn default() -> Self {
        Self::new().0
    }
}

impl CollaborationHost {
    /// Creates an arbiter and its application handle. Poll `run` on the owner thread.
    pub fn new() -> (Self, HostCollaborationHandle) {
        let shared = Arc::new(Shared {
            access: Mutex::new(HashMap::new()),
            events: broadcast::channel(CHANNEL_CAPACITY).0,
            chat: HostGroupChat::new(),
        });
        let (changes, observed) = watch::channel(Arc::new(Vec::new()));
        let (commands, incoming) = mpsc::channel(16);
        let host = Self(Rc::new(RefCell::new(HostState {
            next_id: 1,
            next_clipboard: 1,
            rooms: BTreeMap::new(),
            changes,
            shared: shared.clone(),
            commands: Some(incoming),
            physical: HashMap::new(),
            captures: capture::SharedCaptures::default(),
            match_window: MatchWindowSlot::default(),
            app_view: AppViewSlot::default(),
            disconnect: None,
        })));
        let handle = HostCollaborationHandle {
            changes: CollaborationChanges(observed),
            events: shared.events.clone(),
            commands,
            chat: shared.chat.clone(),
        };
        (host, handle)
    }

    /// Installs the host's way to end a session for another controller. It receives the
    /// session ID and that controller's name, and reports whether the session was active.
    pub fn on_disconnect(&self, disconnect: impl Fn(&str, String) -> bool + 'static) {
        self.0.borrow_mut().disconnect = Some(Rc::new(disconnect));
    }

    /// Runs local application commands and expires native input priority.
    pub async fn run(&self) {
        let mut commands = self
            .0
            .borrow_mut()
            .commands
            .take()
            .expect("one collaboration driver");
        let mut tick = tokio::time::interval(Duration::from_millis(20));
        tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        loop {
            tokio::select! {
                _ = tick.tick() => self.tick(),
                Some(command) = commands.recv() => {
                    #[cfg(feature = "audio")]
                    if matches!(command.action, HostControl::JoinLocalVoice) {
                        let voice = self.0.borrow().rooms.get(&command.desktop)
                            .map(|room| room.voice.clone());
                        if let Some(voice) = voice {
                            tokio::spawn(super::features::join_local_voice(voice, command.reply));
                        } else {
                            let _ = command.reply.send(Err(Error::NoActiveGroupVoice));
                        }
                        continue;
                    }
                    let _ = command.reply.send(self.apply(command.desktop, command.action));
                }
            }
        }
    }

    /// Returns the already connected controllers on one desktop for a local approval.
    pub fn participants(&self, desktop: u64) -> Vec<Participant> {
        self.0
            .borrow()
            .rooms
            .get(&desktop)
            .map_or_else(Vec::new, |room| {
                room.members
                    .values()
                    .map(|member| member.participant.clone())
                    .collect()
            })
    }

    /// Supplies the latest confirmed physical activity for the standalone desktop.
    pub fn set_local_activity(&self, desktop: u64, activity: watch::Receiver<Option<Instant>>) {
        self.0.borrow_mut().physical.insert(desktop, activity);
    }

    /// Records physical activity observed in this desktop, using a monotonic timestamp.
    pub fn local_input(&self, desktop: u64, at: Instant) {
        let now = Instant::now();
        if at + HANDOFF <= now {
            return;
        }
        let mut host = self.0.borrow_mut();
        if let Some(room) = host.rooms.get_mut(&desktop)
            && room.local_input(at, now)
        {
            host.publish();
        }
    }

    fn tick(&self) {
        let mut host = self.0.borrow_mut();
        let now = Instant::now();
        let mut changed = false;
        let HostState {
            physical,
            rooms,
            match_window,
            app_view,
            ..
        } = &mut *host;
        rooms.retain(|desktop, room| {
            if room.members.is_empty() {
                return room.agent_wait().is_some();
            }
            let activity = physical.get(desktop).and_then(|clock| *clock.borrow());
            changed |= room.update_local(activity, now);
            changed |= room.refresh_use(match_window, app_view);
            #[cfg(feature = "audio")]
            {
                changed |= room.refresh_voice();
            }
            true
        });
        if changed {
            host.publish();
        }
    }

    fn apply(&self, desktop: u64, action: HostControl) -> Result<()> {
        let mut host = self.0.borrow_mut();
        let activity = host
            .physical
            .get(&desktop)
            .and_then(|clock| *clock.borrow());
        let room = host.rooms.get_mut(&desktop).ok_or(Error::Unavailable)?;
        let now = Instant::now();
        room.update_local(activity, now);
        let result = room.local_control(action, now);
        host.publish();
        result
    }

    pub(super) fn register(
        &self,
        session_id: String,
        name: String,
        platform: Platform,
        kind: ParticipantKind,
    ) -> Membership {
        let mut state = self.0.borrow_mut();
        let id = state.next_id;
        state.next_id += 1;
        let peer = Peer {
            id,
            shared: state.shared.clone(),
            state: watch::channel(Arc::new(PresenceState::default())).0,
            holder_position: watch::channel(None).0,
            pointers: broadcast::channel(CHANNEL_CAPACITY).0,
            chat: chat::Inbox::new(),
        };
        Membership {
            host: self.clone(),
            peer,
            session_id,
            can_disconnect: false,
            desktop: None,
            participant: Participant {
                id,
                display_name: name,
                platform: platform as i32,
                kind: kind as i32,
                ..Default::default()
            },
        }
    }
}

impl HostState {
    fn publish(&mut self) {
        let mut access = self
            .shared
            .access
            .lock()
            .expect("collaboration access poisoned");
        access.retain(|id, _| {
            self.rooms
                .values()
                .any(|room| room.members.contains_key(id))
        });
        #[cfg(feature = "assist")]
        let all_count = self
            .rooms
            .values()
            .map(|room| room.members.len())
            .sum::<usize>() as u32;
        for (&desktop, room) in &self.rooms {
            let count = room.members.len() as u32;
            for (&id, member) in &room.members {
                let prior = access.entry(id).or_default();
                let enabled = count == 1 || room.recent == Some(id);
                let clipboard = if !enabled {
                    None
                } else if prior.desktop == Some(desktop) && prior.clipboard.is_some() {
                    prior.clipboard
                } else {
                    let revision = self.next_clipboard;
                    self.next_clipboard += 1;
                    Some(revision)
                };
                *prior = Access {
                    desktop: Some(desktop),
                    participant: Some(Arc::new(member.participant.clone())),
                    clipboard,
                    shared: count == 1
                        || (room.local_until.is_none()
                            && room.holder == Some(id)
                            && member.participant.can_input
                            && member.participant.kind() == ParticipantKind::Remote),
                    annotation_clear: room.local_until.is_none()
                        && room.holder == Some(id)
                        && member.can_control(),
                    inject: room.local_until.is_none() && (count == 1 || room.holder == Some(id)),
                    other_count: count - 1,
                    #[cfg(feature = "audio")]
                    voice: Some(room.voice.clone()),
                    #[cfg(feature = "assist")]
                    all_other_count: all_count - 1,
                };
                // A revoked View grant clears the whole roster for the remote viewer.
                let next = if member.can_view {
                    room.snapshot(Some(id))
                } else {
                    PresenceState::default()
                };
                member.peer.state.send_if_modified(|prev| {
                    if **prev == next {
                        return false;
                    }
                    *prev = Arc::new(next);
                    true
                });
            }
            room.publish_holder_positions();
        }
        drop(access);
        let next = self
            .rooms
            .iter()
            .filter(|(_, room)| !room.members.is_empty())
            .map(|(&desktop_id, room)| HostCollaborationState {
                desktop_id,
                state: room.snapshot(None),
                sessions: room
                    .members
                    .iter()
                    .map(|(&id, member)| (id, member.session_id.clone()))
                    .collect(),
            })
            .collect::<Vec<_>>();
        self.changes.send_if_modified(|prev| {
            if **prev == next {
                return false;
            }
            *prev = Arc::new(next);
            true
        });
    }
}

#[derive(Clone)]
pub(super) struct Peer {
    id: u64,
    shared: Arc<Shared>,
    state: watch::Sender<Arc<PresenceState>>,
    holder_position: watch::Sender<Option<wire::PresencePointer>>,
    pointers: broadcast::Sender<(u64, bool, wire::PresencePointer)>,
    pub(super) chat: chat::Inbox,
}

impl Peer {
    pub(super) fn id(&self) -> u64 {
        self.id
    }

    #[cfg(feature = "audio")]
    pub(super) fn voice_room(&self) -> Option<Arc<super::features::VoiceRoom>> {
        self.access().voice
    }

    pub(super) fn can_clear_annotations(&self) -> bool {
        self.access().annotation_clear
    }

    pub(super) fn post_chat(&self, generation: Option<u64>, text: String) -> Result<()> {
        self.shared.chat.post(self.id, generation, text)
    }

    fn access(&self) -> Access {
        self.shared
            .access
            .lock()
            .expect("collaboration access poisoned")
            .get(&self.id)
            .cloned()
            .unwrap_or_default()
    }

    pub(super) fn clipboard(&self) -> Option<u64> {
        self.access().clipboard
    }

    pub(super) fn can_inject(&self) -> bool {
        self.access().inject
    }

    pub(super) fn can_view(&self) -> bool {
        self.state.borrow().self_id.is_some()
    }

    pub(super) fn shared_action(&self) -> Result<u32> {
        let state = self.access();
        if !state.shared {
            return Err(Error::ControlRequired);
        }
        Ok(state.other_count)
    }

    #[cfg(feature = "assist")]
    pub(super) fn restart_impact(&self) -> u32 {
        self.access().all_other_count
    }

    pub(super) fn announce(&self, action: SharedAction) {
        let access = self.access();
        if let (Some(desktop), Some(actor)) = (access.desktop, access.participant) {
            self.shared.emit(
                desktop,
                event(Event::SharedAction, (*actor).clone(), action),
                None,
                Some(self.id),
            );
        }
    }
}

fn event(kind: Event, participant: Participant, action: SharedAction) -> PresenceEvent {
    PresenceEvent {
        kind: kind as i32,
        participant: Some(participant),
        shared_action: action as i32,
    }
}

pub(super) struct Membership {
    host: CollaborationHost,
    peer: Peer,
    session_id: String,
    /// The host trusts this controller to disconnect others while it may use the input.
    pub(super) can_disconnect: bool,
    desktop: Option<u64>,
    participant: Participant,
}

impl Membership {
    pub(super) fn match_window_slot(&self) -> MatchWindowSlot {
        self.host.0.borrow().match_window.clone()
    }

    pub(super) fn app_view_slot(&self) -> AppViewSlot {
        self.host.0.borrow().app_view.clone()
    }

    pub(super) fn capture(
        &self,
        display: &kd_capture::DisplayInfo,
        source: &dyn kd_capture::Capturer,
        window_match: bool,
        demand: kd_capture::FrameDemand,
    ) -> Option<(kd_capture::FrameReceiver, Rc<capture::DisplayCapture>)> {
        self.host.0.borrow_mut().captures.subscribe(
            self.desktop?,
            display,
            source,
            window_match,
            demand,
        )
    }

    pub(super) fn existing_capture(&self, native_id: &str) -> Option<Rc<capture::DisplayCapture>> {
        self.host
            .0
            .borrow()
            .captures
            .existing(self.desktop?, native_id)
    }

    pub(super) fn peer(&self) -> Peer {
        self.peer.clone()
    }

    #[cfg(feature = "agent")]
    pub(super) fn agent(&self) -> AgentCollaboration {
        AgentCollaboration {
            host: self.host.clone(),
            participant: self.peer.id,
        }
    }

    pub(super) fn attach(
        &mut self,
        desktop: u64,
        displays: DisplayMap,
        grants: &[wire::Permission],
        release: Release,
        activity: Option<watch::Receiver<Option<Instant>>>,
    ) {
        self.detach();
        self.desktop = Some(desktop);
        self.participant.can_input = grants.contains(&wire::Permission::Input);
        let mut host = self.host.0.borrow_mut();
        let shared = host.shared.clone();
        let room = host
            .rooms
            .entry(desktop)
            .or_insert_with(|| Room::new(desktop, shared));
        let mut member = Member::new(
            self.session_id.clone(),
            self.participant.clone(),
            self.peer.clone(),
            displays,
            grants.contains(&wire::Permission::View),
            release,
            activity,
        );
        member.trusted = self.can_disconnect;
        let participant = room.join(member);
        room.notice(Event::Joined, participant.clone(), None, Some(self.peer.id));
        host.shared.chat.attach(
            desktop,
            participant,
            self.peer.chat.clone(),
            grants.contains(&wire::Permission::Chat),
        );
        host.publish();
    }

    pub(super) fn detach(&mut self) {
        let Some(desktop) = self.desktop.take() else {
            return;
        };
        let mut host = self.host.0.borrow_mut();
        let room = host.rooms.get_mut(&desktop).expect("attached desktop");
        room.leave(self.peer.id);
        if room.members.is_empty() && room.agent_wait().is_none() {
            host.rooms.remove(&desktop);
        }
        host.shared.chat.detach(desktop, self.peer.id);
        host.publish();
        self.peer
            .state
            .send_replace(Arc::new(PresenceState::default()));
        self.peer
            .holder_position
            .send_if_modified(|previous| previous.take().is_some());
    }

    pub(super) fn desktop_pointer(&self, point: Option<Location>) {
        let Some(desktop) = self.desktop else { return };
        let mut host = self.host.0.borrow_mut();
        let activity = host
            .physical
            .get(&desktop)
            .and_then(|clock| *clock.borrow());
        let room = host.rooms.get_mut(&desktop).expect("attached desktop");
        if room.desktop_pointer(point, activity, Instant::now()) {
            host.publish();
        }
    }

    pub(super) fn agent_wait(&self) -> Option<watch::Receiver<()>> {
        self.host.0.borrow().rooms.get(&self.desktop?)?.agent_wait()
    }

    pub(super) fn displays(&self, displays: DisplayMap) {
        if let Some(desktop) = self.desktop {
            let mut host = self.host.0.borrow_mut();
            host.rooms
                .get_mut(&desktop)
                .expect("attached desktop")
                .members
                .get_mut(&self.peer.id)
                .expect("attached participant")
                .displays = displays;
            host.publish();
        }
    }

    pub(super) fn permissions(&self, can_view: bool, can_input: bool) {
        self.update(|room, id, now| room.permissions(id, can_view, can_input, now));
    }

    pub(super) fn chat_permission(&self, granted: bool) {
        if let Some(desktop) = self.desktop {
            self.peer
                .shared
                .chat
                .permissions(desktop, self.peer.id, granted);
        }
    }

    pub(super) fn input(&self, input: Input) -> Result<InputDecision> {
        self.update(|room, id, now| room.input(id, input, now))
            .unwrap_or(Ok(InputDecision::Drop))
    }

    pub(super) fn command(&self, command: wire::PresenceCommand) -> wire::PresenceResult {
        if command.action() == wire::PresenceAction::Disconnect {
            return self.disconnect(command.participant_id);
        }
        self.update(|room, id, now| room.command(id, command, now))
            .unwrap_or(wire::PresenceResult::Denied)
    }

    fn disconnect(&self, target: u64) -> wire::PresenceResult {
        use wire::PresenceResult as Status;

        let host = self.host.0.borrow();
        let Some((room, disconnect)) = self
            .desktop
            .and_then(|desktop| host.rooms.get(&desktop))
            .zip(host.disconnect.as_ref())
        else {
            return Status::Denied;
        };
        let actor = &room.members[&self.peer.id];
        if !actor.can_disconnect() || target == self.peer.id || target == LOCAL_ID {
            return Status::Denied;
        }
        let Some(member) = room.members.get(&target) else {
            return Status::Stale;
        };
        let name = &actor.participant.display_name;
        if !disconnect(&member.session_id, name.clone()) {
            return Status::Stale;
        }
        tracing::info!(
            session_id = %member.session_id,
            controller = %member.participant.display_name,
            by_session_id = %self.session_id,
            by = %name,
            "controller disconnected by another controller"
        );
        Status::Ok
    }

    fn update<T>(&self, f: impl FnOnce(&mut Room, u64, Instant) -> (T, bool)) -> Option<T> {
        let mut host = self.host.0.borrow_mut();
        let desktop = self.desktop?;
        let activity = host
            .physical
            .get(&desktop)
            .and_then(|clock| *clock.borrow());
        let room = host.rooms.get_mut(&desktop)?;
        let now = Instant::now();
        let local_changed = room.update_local(activity, now);
        let (result, changed) = f(room, self.peer.id, now);
        if changed || local_changed {
            host.publish();
        }
        Some(result)
    }
}

/// Authorizes an agent's coordinate input on the host owner thread.
#[cfg(feature = "agent")]
#[derive(Clone)]
pub struct AgentCollaboration {
    host: CollaborationHost,
    participant: u64,
}

#[cfg(feature = "agent")]
impl AgentCollaboration {
    /// Enters automatic control if the attached desktop is free of human operators.
    pub fn coordinate_input(&self, desktop: u64) -> Result<AgentInputPermit> {
        let mut host = self.host.0.borrow_mut();
        let activity = host
            .physical
            .get(&desktop)
            .and_then(|clock| *clock.borrow());
        let room = host.rooms.get_mut(&desktop).ok_or(Error::ControlRequired)?;
        if !room.members.contains_key(&self.participant) || room.agent_wait().is_some() {
            return Err(Error::ControlRequired);
        }
        let now = Instant::now();
        let local_changed = room.update_local(activity, now);
        let (decision, changed) = room.input(self.participant, Input::Press { click: false }, now);
        let permit = match decision? {
            InputDecision::Inject(_) => {
                let (permit, completed) = watch::channel(());
                room.agent_input = Some(completed);
                Ok(AgentInputPermit { _running: permit })
            }
            InputDecision::Drop => Err(Error::ControlRequired),
        };
        if changed || local_changed {
            host.publish();
        }
        permit
    }
}

/// Keeps a submitted agent operation ordered ahead of the next human input.
#[cfg(feature = "agent")]
pub struct AgentInputPermit {
    _running: watch::Sender<()>,
}

impl Drop for Membership {
    fn drop(&mut self) {
        self.detach();
    }
}

/// Presence pointer coordinates shared between sessions in native display space.
#[derive(Clone, Debug, PartialEq)]
pub(super) struct Location {
    native_id: String,
    x: f32,
    y: f32,
}

impl Location {
    pub(super) fn from_mouse(displays: &DisplayMap, mouse: &wire::MouseMove) -> Option<Self> {
        let display = displays.get(mouse.display_id)?;
        let normalize = |pixel: i32, size: u32| {
            let last = size.saturating_sub(1);
            pixel.clamp(0, last as i32) as f32 / last.max(1) as f32
        };
        Some(Self {
            native_id: display.id.clone(),
            x: normalize(mouse.x, display.width),
            y: normalize(mouse.y, display.height),
        })
    }

    fn from_point(displays: &DisplayMap, point: wire::PresencePoint) -> Option<Self> {
        if !(0.0..=1.0).contains(&point.x) || !(0.0..=1.0).contains(&point.y) {
            return None;
        }
        Some(Self {
            native_id: displays.get(point.display_id)?.id.clone(),
            x: point.x,
            y: point.y,
        })
    }

    fn point(&self, displays: &DisplayMap) -> Option<wire::PresencePoint> {
        Some(wire::PresencePoint {
            display_id: displays.id(&self.native_id)?,
            x: self.x,
            y: self.y,
        })
    }

    pub(super) fn mouse(&self, displays: &DisplayMap) -> Option<wire::MouseMove> {
        let point = self.point(displays)?;
        let display = displays.get(point.display_id)?;
        Some(wire::MouseMove {
            display_id: point.display_id,
            x: (point.x * display.width.saturating_sub(1) as f32).round() as i32,
            y: (point.y * display.height.saturating_sub(1) as f32).round() as i32,
        })
    }
}

pub(super) enum Input {
    Move(Option<Location>),
    Press { click: bool },
    Other,
    ReleaseAll,
}

pub(super) enum InputDecision {
    Drop,
    /// On handoff, place the native pointer before the triggering event.
    Inject(Option<Location>),
}

#[cfg(test)]
mod tests;
