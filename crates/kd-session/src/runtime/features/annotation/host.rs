use super::*;
use crate::runtime::{DisplayMap, MessageReceiver, MessageSender, collaboration::Peer};
use kd_assist::annotation::{self as desktop, Monitor, Overlay, Scene, Update, VisibleStroke};
use std::{
    collections::HashMap,
    io::ErrorKind,
    sync::{Arc, Mutex, MutexGuard},
};
use tokio::{
    sync::{broadcast, watch},
    time::Instant,
};
use wire::{
    AnnotationClearScope as Scope, AnnotationClearStatus as ClearStatus,
    annotation_ink::Update as Ink, session_message::Payload,
};

#[derive(Default)]
struct Controllers {
    next: u64,
    slots: HashMap<u64, Slot>,
    boards: HashMap<Option<u64>, Board>,
}

struct Slot {
    owner: u64,
    author: u64,
    peer: Option<Peer>,
    state: watch::Sender<AnnotationStatus>,
    view: watch::Sender<u64>,
    desktop: Option<Desktop>,
    displays: HashMap<u64, Monitor>,
    drawing: Option<Monitor>,
    connected: bool,
    granted: bool,
    can_view: bool,
    shared: bool,
}

impl Slot {
    fn reset(&mut self, close: bool) {
        self.drawing = None;
        self.state.send_modify(|status| {
            status.revision += 1;
            status.active = false;
            status.closed |= close;
            status.available = self.granted && self.desktop.is_some() && !status.closed;
            status.ink_in_video = (self.granted || self.can_view)
                && self.desktop.as_ref().is_some_and(Desktop::ink_in_video)
                && !status.closed;
        });
    }

    fn view_changed(&self) {
        self.view.send_modify(|revision| *revision += 1);
    }
}

#[derive(Clone)]
struct Desktop {
    login: Option<u64>,
    overlay: Option<Arc<dyn Overlay>>,
}

impl Desktop {
    fn ink_in_video(&self) -> bool {
        self.overlay.is_some() && (cfg!(windows) || self.login.is_some())
    }

    fn apply(&self, update: Update) -> Result<()> {
        let Some(overlay) = &self.overlay else {
            return Ok(());
        };
        overlay.apply(update).map_err(|error| match error {
            kd_assist::Error::Io(error)
                if self.login.is_some()
                    && matches!(
                        error.kind(),
                        ErrorKind::NotConnected | ErrorKind::Interrupted
                    ) =>
            {
                Error::Unavailable
            }
            error => Error::Remote(error.to_string()),
        })
    }
}

struct Delta {
    ink: wire::AnnotationInk,
    monitor: Option<Monitor>,
}

#[derive(Default)]
struct Snapshot {
    strokes: Vec<(VisibleStroke, u64)>,
    feed: Option<Feed>,
}

struct Board {
    scene: Scene,
    updates: broadcast::Sender<Arc<Delta>>,
}

impl Default for Board {
    fn default() -> Self {
        Self {
            scene: Scene::default(),
            updates: broadcast::channel(128).0,
        }
    }
}

impl Board {
    fn apply(&mut self, desktop: &Desktop, update: Update) -> Result<Vec<u64>> {
        desktop.apply(update.clone())?;
        Ok(self.scene.apply(update, Instant::now().into_std()))
    }

    fn emit(&self, author: u64, stroke: u64, monitor: Option<Monitor>, update: Ink) {
        let _ = self.updates.send(Arc::new(Delta {
            ink: wire::AnnotationInk {
                participant_id: author,
                stroke_id: stroke,
                update: Some(update),
            },
            monitor,
        }));
    }

    fn removed(&self, author: u64, stroke_ids: Vec<u64>) {
        if !stroke_ids.is_empty() {
            self.emit(
                author,
                0,
                None,
                Ink::Removed(wire::AnnotationRemoved { stroke_ids }),
            );
        }
    }

    fn remove_owner(&mut self, desktop: &Desktop, owner: u64, author: u64) -> Result<()> {
        let result = self.apply(desktop, Update::Remove { owner });
        if result.is_err() {
            // A departing helper cannot keep its disconnected owner's ink in the shared board.
            self.scene
                .apply(Update::Remove { owner }, Instant::now().into_std());
        }
        self.emit(author, 0, None, Ink::Clear(Scope::Mine as i32));
        result.map(|_| ())
    }
}

struct Hub {
    local: Option<Desktop>,
    controllers: Mutex<Controllers>,
}

impl Hub {
    fn lock(&self) -> MutexGuard<'_, Controllers> {
        self.controllers
            .lock()
            .expect("annotation controllers poisoned")
    }

    fn clear(&self, close: bool) -> Result<()> {
        let mut controllers = self.lock();
        let mut desktops: HashMap<_, _> =
            self.local.iter().cloned().map(|d| (d.login, d)).collect();
        for slot in controllers.slots.values_mut() {
            if let Some(desktop) = &slot.desktop {
                desktops
                    .entry(desktop.login)
                    .or_insert_with(|| desktop.clone());
            }
            slot.reset(close);
            if close {
                slot.view_changed();
            }
        }
        let mut result = Ok(());
        for (scope, desktop) in desktops {
            let board = controllers.boards.entry(scope).or_default();
            let cleared = board.apply(&desktop, Update::Clear);
            if cleared.is_err() {
                board.scene.apply(Update::Clear, Instant::now().into_std());
            }
            board.emit(0, 0, None, Ink::Clear(Scope::All as i32));
            result = result.and(cleared.map(|_| ()));
        }
        result
    }
}

/// A shared whiteboard for all simultaneous controllers of one host.
#[derive(Clone)]
pub struct AnnotationHost(Arc<Hub>);

impl AnnotationHost {
    /// Uses the interactive desktop's native overlay.
    pub fn native() -> kd_assist::Result<Self> {
        Ok(Self::new(desktop::native_overlay()?))
    }

    /// Uses an embedding application's interactive or test overlay.
    pub fn new(overlay: Arc<dyn Overlay>) -> Self {
        Self::with_local(Some(overlay))
    }

    /// Shares ink with controllers on a desktop without a native overlay.
    pub fn shared_only() -> Self {
        Self::with_local(None)
    }

    fn with_local(overlay: Option<Arc<dyn Overlay>>) -> Self {
        Self(Arc::new(Hub {
            local: Some(Desktop {
                login: None,
                overlay,
            }),
            controllers: Mutex::default(),
        }))
    }

    /// Uses the overlay supplied by each selected Windows login.
    pub fn for_windows_sessions() -> Self {
        Self(Arc::new(Hub {
            local: None,
            controllers: Mutex::default(),
        }))
    }

    /// Clears every controller's ink and cancels active strokes.
    pub fn clear(&self) -> Result<()> {
        self.0.clear(false)
    }

    /// Clears all ink and closes annotation for the currently connected controllers.
    pub fn close(&self) -> Result<()> {
        self.0.clear(true)
    }

    pub(in crate::runtime::features) fn join(
        &self,
        granted: bool,
        managed_desktop: bool,
        can_view: bool,
        shared: bool,
        peer: Option<Peer>,
    ) -> HostSession {
        let mut controllers = self.0.lock();
        controllers.next += 1;
        let id = controllers.next;
        let desktop = if managed_desktop {
            None
        } else {
            self.0.local.clone()
        };
        if let Some(desktop) = &desktop {
            controllers.boards.entry(desktop.login).or_default();
        }
        let (state, receiver) = watch::channel(AnnotationStatus {
            supported: true,
            available: granted && desktop.is_some(),
            ink_in_video: (granted || can_view)
                && desktop.as_ref().is_some_and(Desktop::ink_in_video),
            revision: 1,
            ..Default::default()
        });
        let (view, _) = watch::channel(0);
        controllers.slots.insert(
            id,
            Slot {
                owner: id,
                author: peer.as_ref().map_or(id, Peer::id),
                peer,
                state,
                view,
                desktop,
                displays: HashMap::new(),
                drawing: None,
                connected: false,
                granted,
                can_view,
                shared,
            },
        );
        HostSession {
            hub: self.0.clone(),
            id,
            state: receiver,
        }
    }
}

pub(crate) struct HostSession {
    hub: Arc<Hub>,
    id: u64,
    state: watch::Receiver<AnnotationStatus>,
}

impl HostSession {
    pub fn state(&self) -> watch::Receiver<AnnotationStatus> {
        self.state.clone()
    }

    pub fn set_permissions(&self, granted: bool, can_view: bool) {
        let mut controllers = self.hub.lock();
        let Controllers { slots, boards, .. } = &mut *controllers;
        let Some(slot) = slots.get_mut(&self.id) else {
            return;
        };
        if slot.granted != granted {
            if !granted {
                remove_active(slot, boards);
            }
            slot.granted = granted;
            slot.reset(false);
        }
        if slot.can_view != can_view {
            slot.can_view = can_view;
            slot.state.send_if_modified(|state| {
                let captured = !state.closed
                    && (slot.granted || can_view)
                    && slot.desktop.as_ref().is_some_and(Desktop::ink_in_video);
                let changed = state.ink_in_video != captured;
                state.ink_in_video = captured;
                changed
            });
            slot.view_changed();
        }
    }

    pub fn attach_desktop(&self, login: u64, overlay: Arc<dyn Overlay>, displays: &DisplayMap) {
        let mut controllers = self.hub.lock();
        let desktop = controllers
            .slots
            .values()
            .filter_map(|slot| slot.desktop.as_ref())
            .find(|desktop| desktop.login == Some(login))
            .cloned()
            .unwrap_or(Desktop {
                login: Some(login),
                overlay: Some(overlay),
            });
        let Controllers { slots, boards, .. } = &mut *controllers;
        let Some(slot) = slots.get_mut(&self.id) else {
            return;
        };
        if slot.state.borrow().closed {
            return;
        }
        boards.entry(desktop.login).or_default();
        slot.desktop = Some(desktop);
        slot.displays = monitors(displays);
        slot.reset(false);
        slot.view_changed();
    }

    pub fn detach_desktop(&self) {
        let mut controllers = self.hub.lock();
        let Controllers { slots, boards, .. } = &mut *controllers;
        if let Some(slot) = slots.get_mut(&self.id)
            && slot.desktop.is_some()
        {
            remove_ink(slot, boards, slot.connected);
            slot.desktop = None;
            slot.displays.clear();
            slot.reset(false);
            slot.view_changed();
        }
        controllers.prune_boards();
    }

    pub fn displays(&self, displays: &DisplayMap) {
        let mut controllers = self.hub.lock();
        let Controllers { slots, boards, .. } = &mut *controllers;
        let Some(slot) = slots.get_mut(&self.id) else {
            return;
        };
        let Some(desktop) = slot.desktop.clone() else {
            return;
        };
        let next = monitors(displays);
        if slot.displays == next {
            return;
        }
        let changed = !slot.displays.is_empty();
        let author = slot.author;
        if changed {
            remove_active(slot, boards);
            slot.reset(false);
        }
        slot.displays = next;
        slot.view_changed();
        if changed {
            let monitors = slots
                .values()
                .filter(|slot| {
                    slot.desktop
                        .as_ref()
                        .is_some_and(|other| other.login == desktop.login)
                })
                .flat_map(|slot| slot.displays.values().cloned())
                .collect();
            let board = boards.get_mut(&desktop.login).expect("attached whiteboard");
            match board.apply(&desktop, Update::Displays(monitors)) {
                Ok(removed) => board.removed(author, removed),
                Err(error) => tracing::debug!(%error, "annotation display update failed"),
            }
        }
    }

    pub fn leave(&self) {
        let mut controllers = self.hub.lock();
        if let Some(mut slot) = controllers.slots.remove(&self.id) {
            remove_ink(
                &slot,
                &mut controllers.boards,
                slot.connected && !slot.state.borrow().closed,
            );
            slot.reset(true);
            slot.view_changed();
        }
        controllers.prune_boards();
    }

    fn process(&self, message: wire::Annotation) -> Result<Option<wire::AnnotationClearResult>> {
        let mut controllers = self.hub.lock();
        let Controllers { slots, boards, .. } = &mut *controllers;
        let slot = slots.get_mut(&self.id).ok_or(Error::Closed)?;
        let owner = slot.owner;
        let status = *slot.state.borrow();
        if let Some(Action::Clear(clear)) = message.action {
            let author = slot.author;
            let shared_request = slot.shared && clear.request_id != 0;
            let scope = if shared_request {
                Scope::try_from(clear.scope).ok()
            } else {
                Some(Scope::All)
            };
            let result =
                if status.revision != message.revision || slot.desktop.is_none() || status.closed {
                    ClearStatus::Unavailable
                } else if !(matches!(scope, Some(Scope::Mine | Scope::All))
                    && (status.available || shared_request && slot.can_view))
                {
                    ClearStatus::Denied
                } else if scope == Some(Scope::All)
                    && slot
                        .peer
                        .as_ref()
                        .is_some_and(|peer| !peer.can_clear_annotations())
                {
                    if !shared_request {
                        // The old sender is waiting for a new revision after a clear.
                        if let Some(monitor) = slot.drawing.take() {
                            let desktop = slot.desktop.as_ref().expect("checked desktop");
                            let board =
                                boards.get_mut(&desktop.login).expect("attached whiteboard");
                            end(board, desktop, owner, author, monitor)?;
                        }
                        slot.state.send_modify(|state| state.revision += 1);
                    }
                    ClearStatus::ControlRequired
                } else {
                    let desktop = slot.desktop.clone().expect("checked desktop");
                    let board = boards.get_mut(&desktop.login).expect("attached whiteboard");
                    let operation = if scope == Some(Scope::Mine) {
                        let result = board.remove_owner(&desktop, owner, author);
                        slot.reset(false);
                        result
                    } else {
                        board.apply(&desktop, Update::Clear).map(|_| {
                            board.emit(author, 0, None, Ink::Clear(Scope::All as i32));
                            for slot in slots.values_mut() {
                                if slot
                                    .desktop
                                    .as_ref()
                                    .is_some_and(|other| other.login == desktop.login)
                                {
                                    slot.reset(false);
                                }
                            }
                        })
                    };
                    match operation {
                        Ok(()) => ClearStatus::Ok,
                        Err(error) => {
                            tracing::debug!(%error, "could not clear annotations");
                            if !shared_request && scope == Some(Scope::All) {
                                let slot = slots.get_mut(&self.id).expect("connected whiteboard");
                                slot.reset(false);
                            }
                            ClearStatus::Unavailable
                        }
                    }
                };
            return Ok(shared_request.then_some(wire::AnnotationClearResult {
                request_id: clear.request_id,
                status: result as i32,
            }));
        }
        if !status.available || status.revision != message.revision {
            return Ok(None);
        }
        let Some(desktop) = &slot.desktop else {
            return Ok(None);
        };
        let board = boards.get_mut(&desktop.login).expect("attached whiteboard");
        let author = slot.author;
        match message.action {
            Some(Action::Start(start)) => {
                let (id, style, point) = decode_start(start)?;
                let Some(monitor) = slot.displays.get(&id).cloned() else {
                    return Ok(None);
                };
                if let Some(previous) = slot.drawing.take() {
                    end(board, desktop, owner, author, previous)?;
                }
                let removed = board.apply(
                    desktop,
                    Update::Start {
                        owner,
                        monitor: monitor.clone(),
                        style,
                        point,
                    },
                )?;
                slot.drawing = Some(monitor.clone());
                if let Some(stroke) = board.scene.gesture(owner) {
                    board.emit(author, stroke, Some(monitor), Ink::Start(start));
                }
                board.removed(author, removed);
                slot.state.send_if_modified(|state| {
                    let changed = !state.active;
                    state.active = true;
                    changed
                });
            }
            Some(Action::Points(batch)) if slot.drawing.is_some() => {
                if batch.points.is_empty() || batch.points.len() > BATCH_LIMIT {
                    return Err(Error::Protocol("invalid annotation point batch"));
                }
                let points = batch
                    .points
                    .iter()
                    .copied()
                    .map(decode_point)
                    .collect::<Result<_>>()?;
                let removed = board.apply(desktop, Update::Points { owner, points })?;
                if let Some(stroke) = board.scene.gesture(owner) {
                    board.emit(author, stroke, slot.drawing.clone(), Ink::Points(batch));
                }
                board.removed(author, removed);
            }
            Some(Action::End(_)) => {
                if let Some(monitor) = slot.drawing.take() {
                    end(board, desktop, owner, author, monitor)?;
                }
            }
            Some(Action::Close(_)) => {
                let result = board.remove_owner(desktop, owner, author);
                slot.reset(false);
                result?;
            }
            _ => {}
        }
        Ok(None)
    }

    pub async fn serve(&self, sender: MessageSender, mut receiver: MessageReceiver) -> Result<()> {
        let (mut views, shared) = {
            let mut controllers = self.hub.lock();
            let slot = controllers.slots.get_mut(&self.id).ok_or(Error::Closed)?;
            if slot.connected {
                return Err(Error::Protocol("duplicate annotation channel"));
            }
            slot.connected = true;
            (slot.view.subscribe(), slot.shared)
        };
        let _guard = Stream(self);
        let mut changes = self.state();
        let mut status_sent = None;
        let mut view_sent = None;
        let mut feed = None;
        let mut result_to_send = None;
        loop {
            let status = *changes.borrow_and_update();
            if status_sent != Some(status) {
                if status.closed {
                    return sender
                        .send_wait(packet(
                            status.revision,
                            Action::Close(wire::AnnotationClose {}),
                        ))
                        .await;
                }
                let previous = status_sent.replace(status);
                let revision_changed =
                    previous.is_none_or(|old: AnnotationStatus| old.revision != status.revision);
                if revision_changed {
                    sender
                        .send(packet(
                            status.revision,
                            Action::Clear(wire::AnnotationClear {
                                available: status.available,
                                ink_in_video: status.ink_in_video,
                                ..Default::default()
                            }),
                        ))
                        .await?;
                }
                if (status.ink_in_video || shared)
                    && (revision_changed
                        || previous.is_some_and(|old| old.ink_in_video != status.ink_in_video))
                {
                    sender
                        .send(super::super::message(Payload::AnnotationCaptureStatus(
                            wire::AnnotationCaptureStatus {
                                revision: status.revision,
                                ink_in_video: status.ink_in_video,
                            },
                        )))
                        .await?;
                }
            }
            if let Some(result) = result_to_send.take() {
                sender
                    .send(super::super::message(Payload::AnnotationClearResult(
                        result,
                    )))
                    .await?;
            }
            let view = *views.borrow_and_update();
            if shared && view_sent != Some(view) {
                let snapshot = self.snapshot()?;
                let allowed = || *views.borrow() == view;
                send_ink(
                    &sender,
                    marker(Ink::SnapshotBegin(wire::AnnotationSnapshotBegin {})),
                    allowed,
                )
                .await?;
                for (stroke, display) in snapshot.strokes {
                    if !send_ink(&sender, snapshot_stroke(stroke, display), allowed).await? {
                        break;
                    }
                }
                send_ink(
                    &sender,
                    marker(Ink::SnapshotEnd(wire::AnnotationSnapshotEnd {})),
                    allowed,
                )
                .await?;
                view_sent = Some(view);
                feed = snapshot.feed;
            }
            tokio::select! {
                biased;
                changed = changes.changed() => { if changed.is_err() { return Ok(()); } }
                changed = views.changed() => { if changed.is_err() { return Ok(()); } }
                message = receiver.recv() => match message {
                    Ok(wire::SessionMessage { payload: Some(Payload::Annotation(message)) }) => {
                        // The pinned helper can observe a disconnect before the desktop driver.
                        match self.process(message) {
                            Ok(Some(result)) => result_to_send = Some(result),
                            Ok(None) | Err(Error::Unavailable) => {},
                            Err(error) => return Err(error),
                        }
                    }
                    Ok(_) => {},
                    Err(Error::Closed) => return Ok(()),
                    Err(error) => return Err(error),
                },
                update = async { match &mut feed {
                    Some(feed) => feed.updates.recv().await,
                    None => std::future::pending().await,
                } } => match update {
                    Ok(delta) => {
                        let feed = feed.as_ref().expect("active annotation feed");
                        if let Some(ink) = feed.project(&delta) {
                            send_ink(&sender, ink, || *views.borrow() == view).await?;
                        }
                    }
                    Err(broadcast::error::RecvError::Lagged(_)) => view_sent = None,
                    Err(broadcast::error::RecvError::Closed) => feed = None,
                }
            }
        }
    }

    fn snapshot(&self) -> Result<Snapshot> {
        let mut controllers = self.hub.lock();
        let Controllers { slots, boards, .. } = &mut *controllers;
        let slot = slots.get(&self.id).ok_or(Error::Closed)?;
        let Some(desktop) = slot.desktop.as_ref().filter(|_| slot.can_view) else {
            return Ok(Snapshot::default());
        };
        let board = boards.get_mut(&desktop.login).expect("attached whiteboard");
        let strokes = board
            .scene
            .visible(Instant::now().into_std())
            .into_iter()
            .filter_map(|stroke| Some((display_id(&slot.displays, &stroke.monitor)?, stroke)))
            .filter_map(|(display, mut stroke)| {
                stroke.owner = slots.get(&stroke.owner)?.author;
                Some((stroke, display))
            })
            .collect();
        Ok(Snapshot {
            strokes,
            feed: Some(Feed {
                displays: slot.displays.clone(),
                updates: board.updates.subscribe(),
            }),
        })
    }
}

impl Controllers {
    fn prune_boards(&mut self) {
        self.boards.retain(|login, _| {
            self.slots.values().any(|slot| {
                slot.desktop
                    .as_ref()
                    .is_some_and(|desktop| desktop.login == *login)
            })
        });
    }
}

fn remove_active(slot: &Slot, boards: &mut HashMap<Option<u64>, Board>) {
    remove_ink(slot, boards, false);
}

fn remove_ink(slot: &Slot, boards: &mut HashMap<Option<u64>, Board>, release_overlay: bool) {
    let Some(desktop) = &slot.desktop else { return };
    let active = slot.state.borrow().active;
    let result = if active && let Some(board) = boards.get_mut(&desktop.login) {
        board.remove_owner(desktop, slot.owner, slot.author)
    } else if release_overlay {
        desktop.apply(Update::Remove { owner: slot.owner })
    } else {
        return;
    };
    if let Err(error) = result {
        tracing::debug!(%error, "annotation cleanup failed");
    }
}

fn end(
    board: &mut Board,
    desktop: &Desktop,
    owner: u64,
    author: u64,
    monitor: Monitor,
) -> Result<()> {
    let gesture = board.scene.gesture(owner);
    board.apply(desktop, Update::End { owner })?;
    if let Some(stroke) = gesture {
        board.emit(
            author,
            stroke,
            Some(monitor),
            Ink::End(wire::AnnotationEnd {}),
        );
    }
    Ok(())
}

struct Feed {
    displays: HashMap<u64, Monitor>,
    updates: broadcast::Receiver<Arc<Delta>>,
}

impl Feed {
    fn project(&self, delta: &Delta) -> Option<wire::AnnotationInk> {
        let mut ink = delta.ink.clone();
        if let Some(monitor) = &delta.monitor {
            let display = display_id(&self.displays, monitor)?;
            if let Some(Ink::Start(start)) = &mut ink.update {
                start.display_id = display;
            }
        }
        Some(ink)
    }
}

fn display_id(displays: &HashMap<u64, Monitor>, monitor: &Monitor) -> Option<u64> {
    displays
        .iter()
        .find_map(|(id, current)| (current == monitor).then_some(*id))
}

fn marker(update: Ink) -> wire::AnnotationInk {
    wire::AnnotationInk {
        update: Some(update),
        ..Default::default()
    }
}

fn snapshot_stroke(stroke: VisibleStroke, display: u64) -> wire::AnnotationInk {
    wire::AnnotationInk {
        participant_id: stroke.owner,
        stroke_id: stroke.id,
        update: Some(Ink::SnapshotStroke(wire::AnnotationSnapshotStroke {
            start: Some(encode_start(display, stroke.style, stroke.points[0])),
            points: stroke
                .points
                .iter()
                .skip(1)
                .copied()
                .map(encode_point)
                .collect(),
            ended_ago_ms: stroke.ended_ago_ms,
        })),
    }
}

async fn send_ink(
    sender: &MessageSender,
    ink: wire::AnnotationInk,
    allowed: impl FnOnce() -> bool,
) -> Result<bool> {
    sender
        .send_if(super::super::message(Payload::AnnotationInk(ink)), allowed)
        .await
}

fn monitors(displays: &DisplayMap) -> HashMap<u64, Monitor> {
    displays
        .entries()
        .iter()
        .map(|(id, info)| {
            (
                *id,
                Monitor {
                    id: info.id.clone(),
                    width: info.width,
                    height: info.height,
                    x: info.position_pixels.x,
                    y: info.position_pixels.y,
                    logical_x: info.position_points.x,
                    logical_y: info.position_points.y,
                    scale: info.scale_factor,
                },
            )
        })
        .collect()
}

struct Stream<'a>(&'a HostSession);

impl Drop for Stream<'_> {
    fn drop(&mut self) {
        let mut controllers = self.0.hub.lock();
        let Controllers { slots, boards, .. } = &mut *controllers;
        if let Some(slot) = slots.get_mut(&self.0.id)
            && !slot.state.borrow().closed
        {
            remove_ink(slot, boards, true);
            slot.reset(true);
        }
    }
}

impl Drop for HostSession {
    fn drop(&mut self) {
        self.leave();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use kd_capture::Capturer;
    use kd_testkit::pattern::PatternCapturer;

    #[derive(Default)]
    struct Counter(Mutex<Vec<Update>>);

    impl Overlay for Counter {
        fn apply(&self, update: Update) -> kd_assist::Result<()> {
            self.0.lock().unwrap().push(update);
            Ok(())
        }
    }

    fn start(revision: u64, display_id: u64) -> wire::Annotation {
        wire::Annotation {
            revision,
            action: Some(Action::Start(wire::AnnotationStart {
                display_id,
                tool: wire::AnnotationTool::Pen as i32,
                rgba: 0xff0000ff,
                width_px: 5.0,
                fade_after_ms: 0,
                point: Some(wire::AnnotationPoint { x: 0.11, y: 0.22 }),
            })),
        }
    }

    #[test]
    fn delayed_network_points_cannot_cross_a_revoke_or_local_close() {
        let overlay = Arc::new(Counter::default());
        let board = AnnotationHost::new(overlay.clone());
        let controller = board.join(true, false, false, false, None);
        assert_eq!(controller.state().borrow().ink_in_video, cfg!(windows));
        let monitor = Monitor {
            id: "display".into(),
            width: 100,
            height: 100,
            x: 0,
            y: 0,
            logical_x: 0.0,
            logical_y: 0.0,
            scale: 1.0,
        };
        controller
            .hub
            .controllers
            .lock()
            .unwrap()
            .slots
            .get_mut(&controller.id)
            .unwrap()
            .displays
            .insert(1, monitor);
        let revision = controller.state().borrow().revision;
        controller.process(start(revision, 1)).unwrap();
        controller.set_permissions(false, false);
        assert!(!controller.state().borrow().ink_in_video);
        controller.process(start(revision + 1, 1)).unwrap();
        controller.set_permissions(true, false);
        controller.process(start(revision, 1)).unwrap();
        controller
            .process(wire::Annotation {
                revision,
                action: Some(Action::Points(wire::AnnotationPoints {
                    points: vec![wire::AnnotationPoint { x: 0.9, y: 0.1 }],
                })),
            })
            .unwrap();
        board.close().unwrap();
        let closed_revision = controller.state().borrow().revision;
        controller.process(start(closed_revision, 1)).unwrap();
        let updates = overlay.0.lock().unwrap();
        assert!(matches!(
            updates.as_slice(),
            [Update::Start { .. }, Update::Remove { .. }, Update::Clear]
        ));
        assert!(controller.state().borrow().closed);
    }

    #[test]
    fn windows_logins_share_ink_only_with_their_own_controllers() {
        let board = AnnotationHost::for_windows_sessions();
        let first = Arc::new(Counter::default());
        let second = Arc::new(Counter::default());
        let unused = Arc::new(Counter::default());
        let controller = board.join(true, true, false, false, None);
        let peer = board.join(true, true, false, false, None);
        let other = board.join(true, true, false, false, None);
        let displays = PatternCapturer::default().displays().unwrap();
        let first_map = DisplayMap::new(displays.clone()).unwrap();
        let second_map = first_map.replace(displays).unwrap();
        controller.attach_desktop(10, first.clone(), &first_map);
        peer.attach_desktop(10, unused.clone(), &first_map);
        other.attach_desktop(20, second.clone(), &second_map);

        assert!(controller.state().borrow().ink_in_video);
        let controller_revision = controller.state().borrow().revision;
        let peer_revision = peer.state().borrow().revision;
        let other_revision = other.state().borrow().revision;
        peer.process(wire::Annotation {
            revision: peer_revision,
            action: Some(Action::Clear(wire::AnnotationClear::default())),
        })
        .unwrap();
        assert!(controller.state().borrow().revision > controller_revision);
        assert!(controller.state().borrow().ink_in_video);
        assert_eq!(other.state().borrow().revision, other_revision);
        assert!(unused.0.lock().unwrap().is_empty());

        let revision = controller.state().borrow().revision;
        controller
            .process(start(revision, first_map.entries()[0].0))
            .unwrap();
        controller.detach_desktop();
        assert!(!controller.state().borrow().available);
        assert!(!controller.state().borrow().ink_in_video);
        controller.attach_desktop(20, unused.clone(), &second_map);
        let second_display = second_map.entries()[0].0;
        controller.process(start(revision, second_display)).unwrap();
        assert!(second.0.lock().unwrap().is_empty());
        let current_revision = controller.state().borrow().revision;
        controller
            .process(start(current_revision, second_display))
            .unwrap();
        board.close().unwrap();
        assert!(matches!(
            first.0.lock().unwrap().as_slice(),
            [
                Update::Clear,
                Update::Start { .. },
                Update::Remove { .. },
                Update::Clear
            ]
        ));
        assert!(matches!(
            second.0.lock().unwrap().as_slice(),
            [Update::Start { .. }, Update::Clear]
        ));
        assert!(unused.0.lock().unwrap().is_empty());
    }
}
