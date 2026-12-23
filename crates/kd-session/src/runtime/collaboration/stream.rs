use super::*;
use crate::{
    core::ChannelKind,
    runtime::{MessageReceiver, MessageSender, SecureSession, message},
};
use wire::{
    PresenceAction as Action, PresenceCommand, PresencePoint, PresencePointer, PresenceReply,
    PresenceResult as Status, presence::Update, session_message::Payload,
};

const COMMAND_TIMEOUT: Duration = Duration::from_secs(10);

type Call = (PresenceCommand, Option<oneshot::Sender<Result<()>>>);
pub(in crate::runtime) type HostCall = (PresenceCommand, oneshot::Sender<Status>);

/// Controller collaboration operations and independent snapshot, motion and notice streams.
#[derive(Clone)]
pub struct SessionCollaboration {
    state: CollaborationChanges<PresenceState>,
    holder_position: CollaborationChanges<Option<PresencePointer>>,
    pointers: broadcast::Sender<PresencePointer>,
    signals: broadcast::Sender<PresencePointer>,
    events: broadcast::Sender<PresenceEvent>,
    commands: mpsc::Sender<Call>,
    follow_operator: watch::Sender<bool>,
}

impl SessionCollaboration {
    /// Observes the roster, operator and pending requests. An empty roster is unavailable.
    pub fn changes(&self) -> CollaborationChanges<PresenceState> {
        self.state.clone()
    }

    /// Watches the real cursor, coalescing motion independently of the roster.
    /// The value is empty when the cursor cannot be mapped to a display.
    pub fn holder_positions(&self) -> CollaborationChanges<Option<PresencePointer>> {
        self.holder_position.clone()
    }

    /// Whether the user has enabled following the current operator.
    pub fn follow_operator(&self) -> bool {
        *self.follow_operator.borrow()
    }

    /// Changes this viewer's preference without sending a command to the host.
    pub fn set_follow_operator(&self, enabled: bool) {
        self.follow_operator.send_if_modified(|value| {
            let changed = *value != enabled;
            *value = enabled;
            changed
        });
    }

    /// Watches the local follow preference, which defaults to enabled.
    pub fn follow_operator_changes(&self) -> watch::Receiver<bool> {
        self.follow_operator.subscribe()
    }

    /// Returns the current target when another participant operates and following is enabled.
    pub fn follow_target(&self) -> Option<PresencePoint> {
        let state = self.state.0.borrow();
        if !self.follow_operator() || state.self_id.is_none() || state.self_id == state.holder_id {
            return None;
        }
        self.holder_position
            .0
            .borrow()
            .as_ref()
            .filter(|position| matches_holder(&state, position))
            .and_then(|position| position.point)
    }

    /// The controller's assigned palette index for the current desktop.
    pub fn my_color_index(&self) -> Option<u32> {
        let state = self.state.0.borrow();
        let id = state.self_id?;
        state
            .participants
            .iter()
            .find(|member| member.id == id)
            .map(|member| member.color)
    }

    /// Receives other viewers' pointer changes. A missing point hides the pointer.
    pub fn pointers(&self) -> broadcast::Receiver<PresencePointer> {
        self.pointers.subscribe()
    }

    /// Receives transient indications from any viewer, including this one.
    pub fn signals(&self) -> broadcast::Receiver<PresencePointer> {
        self.signals.subscribe()
    }

    /// Receives joins, departures, requests and shared-operation notices.
    pub fn events(&self) -> broadcast::Receiver<PresenceEvent> {
        self.events.subscribe()
    }

    /// Requests the current operator's control. When idle, immediately takes control.
    pub async fn request_control(&self) -> Result<()> {
        self.call(Action::Request, 0, None).await
    }

    /// Withdraws this viewer's pending control request, if any.
    pub async fn cancel_request(&self) -> Result<()> {
        self.call(Action::CancelRequest, 0, None).await
    }

    /// Returns control to the room.
    pub async fn give_back(&self) -> Result<()> {
        self.call(Action::GiveBack, 0, None).await
    }

    /// Locks or unlocks this controller's existing grant.
    pub async fn set_locked(&self, locked: bool) -> Result<()> {
        self.call(if locked { Action::Lock } else { Action::Unlock }, 0, None)
            .await
    }

    /// Accepts or rejects the named viewer's pending request while holding control.
    pub async fn answer(&self, participant_id: u64, accept: bool) -> Result<()> {
        self.call(
            if accept {
                Action::Accept
            } else {
                Action::Reject
            },
            participant_id,
            None,
        )
        .await
    }

    /// Ends another controller's session. The host grants this to trusted controllers only,
    /// as reported by `can_disconnect`, and never for the local user or this session.
    pub async fn disconnect(&self, participant_id: u64) -> Result<()> {
        self.call(Action::Disconnect, participant_id, None).await
    }

    /// Queues a disposable, non-injecting pointer sample in display-relative fractions.
    pub fn move_pointer(&self, point: PresencePoint) -> Result<()> {
        self.commands
            .try_send((
                PresenceCommand {
                    action: Action::MovePointer as i32,
                    point: Some(point),
                    ..Default::default()
                },
                None,
            ))
            .map_err(|error| match error {
                mpsc::error::TrySendError::Full(_) => Error::QueueFull,
                mpsc::error::TrySendError::Closed(_) => Error::Closed,
            })
    }

    /// Hides this viewer's collaboration pointer.
    pub async fn hide_pointer(&self) -> Result<()> {
        self.call(Action::HidePointer, 0, None).await
    }

    /// Sends a transient indication without clicking the controlled desktop.
    pub async fn signal(&self, point: PresencePoint) -> Result<()> {
        self.call(Action::Signal, 0, Some(point)).await
    }

    async fn call(
        &self,
        action: Action,
        participant_id: u64,
        point: Option<PresencePoint>,
    ) -> Result<()> {
        tokio::time::timeout(COMMAND_TIMEOUT, async {
            let (reply, result) = oneshot::channel();
            self.commands
                .send((
                    PresenceCommand {
                        action: action as i32,
                        participant_id,
                        point,
                        ..Default::default()
                    },
                    Some(reply),
                ))
                .await
                .map_err(|_| Error::Closed)?;
            result.await.map_err(|_| Error::Closed)?
        })
        .await
        .map_err(|_| Error::Timeout)?
    }
}

pub(in crate::runtime) struct PresenceClient {
    state: watch::Sender<Arc<PresenceState>>,
    holder_position: watch::Sender<Arc<Option<PresencePointer>>>,
    pointers: broadcast::Sender<PresencePointer>,
    signals: broadcast::Sender<PresencePointer>,
    events: broadcast::Sender<PresenceEvent>,
    commands: mpsc::Receiver<Call>,
}

impl PresenceClient {
    pub fn new() -> (Self, SessionCollaboration) {
        let (state, observed) = watch::channel(Arc::new(PresenceState::default()));
        let (holder_position, positions) = watch::channel(Arc::new(None));
        let pointers = broadcast::channel(CHANNEL_CAPACITY).0;
        let signals = broadcast::channel(CHANNEL_CAPACITY).0;
        let events = broadcast::channel(CHANNEL_CAPACITY).0;
        let (send, commands) = mpsc::channel(32);
        let api = SessionCollaboration {
            state: CollaborationChanges(observed),
            holder_position: CollaborationChanges(positions),
            pointers: pointers.clone(),
            signals: signals.clone(),
            events: events.clone(),
            commands: send,
            follow_operator: watch::channel(true).0,
        };
        (
            Self {
                state,
                holder_position,
                pointers,
                signals,
                events,
                commands,
            },
            api,
        )
    }

    pub async fn run(mut self, session: Arc<SecureSession>) {
        let result = async {
            let (sender, mut receiver) = session.open_channel(ChannelKind::Presence).await?;
            self.run_stream(sender, &mut receiver).await
        }
        .await;
        if let Err(error) = result {
            tracing::debug!(%error, "presence channel stopped");
        }
    }

    fn set_state(&self, mut state: PresenceState) {
        let legacy_position = state.holder_position.take();
        state.holder_display_id = state
            .holder_display_id
            .or(legacy_position.map(|point| point.display_id));
        let new_viewer = self.state.borrow().self_id != state.self_id;
        let clear_position = new_viewer
            || self
                .holder_position
                .borrow()
                .as_ref()
                .as_ref()
                .is_some_and(|position| !matches_holder(&state, position));
        // Older hosts included every motion sample in a full snapshot.
        if legacy_position.is_none() || **self.state.borrow() != state {
            self.state.send_replace(Arc::new(state));
        }
        if clear_position {
            self.set_holder_position(None);
        }
        let state = self.state.borrow();
        if let Some((participant_id, point)) = state.holder_id.zip(legacy_position)
            && state.holder_display_id == Some(point.display_id)
            && state.self_id.is_some()
        {
            self.set_holder_position(Some(PresencePointer {
                participant_id,
                point: Some(point),
            }));
        }
    }

    fn set_holder_position(&self, position: Option<PresencePointer>) {
        self.holder_position.send_if_modified(|previous| {
            if **previous == position {
                return false;
            }
            *previous = Arc::new(position);
            true
        });
    }

    async fn run_stream(
        &mut self,
        sender: MessageSender,
        receiver: &mut MessageReceiver,
    ) -> Result<()> {
        let mut next = 1;
        let mut pending = HashMap::<u64, oneshot::Sender<Result<()>>>::new();
        loop {
            tokio::select! {
                incoming = receiver.recv() => {
                    let Some(update) = decode(incoming?)? else { continue };
                    match update {
                        Update::State(state) if valid_state(&state) => {
                            self.set_state(state);
                        }
                        Update::HolderPosition(position) if position.point.is_some() && valid_pointer(&position) => {
                            if matches_holder(&self.state.borrow(), &position) {
                                self.set_holder_position(Some(position));
                            }
                        }
                        Update::Pointer(pointer) if valid_pointer(&pointer) => {
                            let _ = self.pointers.send(pointer);
                        }
                        Update::Signal(pointer) if pointer.point.is_some() && valid_pointer(&pointer) => {
                            let _ = self.signals.send(pointer);
                        }
                        Update::Event(event) if event.participant.as_ref().is_some_and(valid_participant)
                            && Event::try_from(event.kind).is_ok() && SharedAction::try_from(event.shared_action).is_ok() => {
                            let _ = self.events.send(event);
                        }
                        Update::Reply(reply) => {
                            if let Some(done) = pending.remove(&reply.request_id) {
                                let _ = done.send(match Status::try_from(reply.result) {
                                    Ok(Status::Ok) => Ok(()),
                                    Ok(Status::Denied) => Err(Error::PermissionDenied),
                                    Ok(Status::Stale) => Err(Error::Unavailable),
                                    _ => Err(Error::Protocol("invalid collaboration command")),
                                });
                            }
                        }
                        _ => return Err(Error::Protocol("invalid presence message")),
                    }
                }
                command = self.commands.recv() => {
                    let Some((mut command, done)) = command else { return Ok(()) };
                    if let Some(done) = done {
                        pending.retain(|_, done| !done.is_closed());
                        if pending.len() >= 32 {
                            let _ = done.send(Err(Error::QueueFull));
                            continue;
                        }
                        command.request_id = next;
                        next += 1;
                        match sender.try_send(envelope(Update::Command(command))) {
                            Ok(()) => { pending.insert(next - 1, done); }
                            Err(error) => { let _ = done.send(Err(error)); }
                        }
                    } else {
                        let _ = sender.try_send(envelope(Update::Command(command)));
                    }
                }
            }
        }
    }
}

impl Drop for PresenceClient {
    fn drop(&mut self) {
        let empty = PresenceState::default();
        if **self.state.borrow() != empty {
            self.set_state(empty);
        }
    }
}

pub(in crate::runtime) async fn serve(
    peer: Peer,
    sender: MessageSender,
    mut receiver: MessageReceiver,
    commands: mpsc::Sender<HostCall>,
) -> Result<()> {
    let mut state = peer.state.subscribe();
    let mut events = peer.shared.events.subscribe();
    let mut pointers = peer.pointers.subscribe();
    let mut holder_position = peer.holder_position.subscribe();
    holder_position.mark_changed();
    let mut next_position = Instant::now();
    let initial = state.borrow_and_update().as_ref().clone();
    sender.send(envelope(Update::State(initial))).await?;
    loop {
        tokio::select! {
            biased;
            changed = state.changed() => {
                changed.map_err(|_| Error::Closed)?;
                let latest = state.borrow_and_update().as_ref().clone();
                sender.send(envelope(Update::State(latest))).await?;
            }
            incoming = receiver.recv() => {
                let Some(Update::Command(command)) = decode(incoming?)? else {
                    return Err(Error::Protocol("expected presence command"));
                };
                let id = command.request_id;
                let (reply, result) = oneshot::channel();
                let status = match commands.try_send((command, reply)) {
                    Ok(()) => result.await.unwrap_or(Status::Denied),
                    Err(_) => Status::Denied,
                };
                if id != 0 {
                    sender.send(envelope(Update::Reply(PresenceReply { request_id: id, result: status as i32 }))).await?;
                }
            }
            event = events.recv() => match event {
                Ok(event) if peer.can_view() && event.visible_to(peer.id, peer.access().desktop) => {
                    sender.send(envelope(Update::Event(event.event))).await?;
                }
                Err(broadcast::error::RecvError::Closed) => return Ok(()),
                _ => {}
            },
            pointer = pointers.recv() => match pointer {
                Ok((desktop, signal, pointer)) if peer.can_view() && peer.access().desktop == Some(desktop) => {
                    let update = if signal { Update::Signal(pointer) } else { Update::Pointer(pointer) };
                    let _ = sender.try_send(envelope(update));
                }
                Err(broadcast::error::RecvError::Closed) => return Ok(()),
                _ => {}
            },
            position = async {
                tokio::time::sleep_until(next_position).await;
                holder_position.changed().await?;
                Ok::<_, watch::error::RecvError>(*holder_position.borrow_and_update())
            } => {
                let Some(position) = position.map_err(|_| Error::Closed)? else { continue };
                if state.has_changed().map_err(|_| Error::Closed)? {
                    holder_position.mark_changed();
                    continue;
                }
                match sender.try_send(envelope(Update::HolderPosition(position))) {
                    Ok(()) => {},
                    Err(Error::QueueFull) => holder_position.mark_changed(),
                    Err(error) => return Err(error),
                }
                next_position = Instant::now() + MOVE_INTERVAL;
            }
        }
    }
}

fn envelope(update: Update) -> wire::SessionMessage {
    message(Payload::Presence(wire::Presence {
        update: Some(update),
    }))
}

fn decode(message: wire::SessionMessage) -> Result<Option<Update>> {
    match message.payload {
        Some(Payload::Presence(presence)) => Ok(presence.update),
        None => Ok(None),
        _ => Err(Error::Protocol("invalid presence envelope")),
    }
}

fn valid_name(name: &str) -> bool {
    name.len() <= 128 && !name.chars().any(char::is_control)
}

fn valid_participant(participant: &Participant) -> bool {
    valid_name(&participant.display_name)
        && participant.app_views.iter().all(|name| valid_name(name))
        && participant.color < 8
        && ParticipantKind::try_from(participant.kind).is_ok()
}

fn valid_state(state: &PresenceState) -> bool {
    let ids: BTreeSet<_> = state.participants.iter().map(|p| p.id).collect();
    state.participants.len() <= 17
        && state.participants.len() == ids.len()
        && state.participants.iter().all(valid_participant)
        && state.self_id.is_none_or(|id| ids.contains(&id))
        && state.holder_id.is_none_or(|id| ids.contains(&id))
        && state.requesting_ids.len() <= 16
        && state.requesting_ids.iter().all(|id| ids.contains(id))
        && state
            .holder_position
            .is_none_or(|point| state.holder_id.is_some() && valid_point(point))
        && state
            .holder_display_id
            .is_none_or(|id| id != 0 && state.holder_id.is_some())
        && ControlMode::try_from(state.mode).is_ok()
}

fn matches_holder(state: &PresenceState, position: &PresencePointer) -> bool {
    state.self_id.is_some()
        && state.holder_id == Some(position.participant_id)
        && position
            .point
            .is_some_and(|point| state.holder_display_id == Some(point.display_id))
}

fn valid_pointer(pointer: &PresencePointer) -> bool {
    pointer.point.is_none_or(valid_point)
}

fn valid_point(point: PresencePoint) -> bool {
    point.display_id != 0 && (0.0..=1.0).contains(&point.x) && (0.0..=1.0).contains(&point.y)
}
