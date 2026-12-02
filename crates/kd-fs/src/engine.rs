use std::{
    collections::{HashMap, VecDeque},
    sync::{
        Arc, Mutex,
        atomic::{AtomicU64, Ordering},
    },
};

use kd_proto::v1::{self as proto, session_message::Payload};
use tokio::{
    sync::{broadcast, mpsc, oneshot, watch},
    task::JoinSet,
};

use crate::{
    Error, MessageChannel, Result,
    filesystem::SafeFs,
    service::{concrete, request_id},
    transfer::{self, RunState, TaskControl, TaskId, TransferEvent, TransferTask},
};

type Routes = Arc<Mutex<HashMap<u64, mpsc::Sender<Payload>>>>;

#[derive(Clone, Copy)]
struct Connection {
    epoch: u64,
    online: bool,
}

struct Outbound {
    epoch: u64,
    payload: Payload,
    sent: Option<oneshot::Sender<bool>>,
}

#[derive(Clone)]
pub(crate) struct RpcClient {
    wire: mpsc::UnboundedSender<Outbound>,
    routes: Routes,
    next_id: Arc<tokio::sync::Mutex<u64>>,
    connection: watch::Receiver<Connection>,
}

pub(crate) struct Request {
    pub(crate) id: u64,
    epoch: u64,
    rpc: RpcClient,
    incoming: mpsc::Receiver<Payload>,
    finished: bool,
}

impl RpcClient {
    pub(crate) async fn request(&self, build: impl FnOnce(u64) -> Payload) -> Result<Request> {
        // Keep allocation and submission ordered across the two file workers.
        let mut next = self.next_id.lock().await;
        let connection = *self.connection.borrow();
        if !connection.online {
            return Err(Error::Disconnected);
        }
        let id = *next;
        *next = next.checked_add(2).ok_or(Error::Protocol)?;
        let (tx, incoming) = mpsc::channel(4);
        self.routes
            .lock()
            .expect("route lock poisoned")
            .insert(id, tx);
        let request = Request {
            id,
            epoch: connection.epoch,
            rpc: self.clone(),
            incoming,
            finished: false,
        };
        request.send(build(id)).await?;
        Ok(request)
    }

    pub(crate) async fn wait_online(&self, control: &TaskControl) -> Result<()> {
        let mut connection = self.connection.clone();
        loop {
            control.check()?;
            if connection.borrow().online {
                return Ok(());
            }
            control
                .guard(async { connection.changed().await.map_err(|_| Error::Disconnected) })
                .await?;
        }
    }

    pub(crate) async fn call(
        &self,
        build: impl FnOnce(u64) -> Payload,
        control: &TaskControl,
    ) -> Result<Payload> {
        let mut request = control.guard(self.request(build)).await?;
        let response = request.recv(control).await?;
        request.finish();
        Ok(response)
    }
}

impl Request {
    pub(crate) async fn send(&self, payload: Payload) -> Result<()> {
        let (sent, confirmation) = oneshot::channel();
        self.rpc
            .wire
            .send(Outbound {
                epoch: self.epoch,
                payload,
                sent: Some(sent),
            })
            .map_err(|_| Error::Disconnected)?;
        match confirmation.await {
            Ok(true) => Ok(()),
            _ => Err(Error::Disconnected),
        }
    }

    pub(crate) async fn recv(&mut self, control: &TaskControl) -> Result<Payload> {
        let payload = control
            .guard(async { self.incoming.recv().await.ok_or(Error::Disconnected) })
            .await?;
        if let Payload::FileError(error) = payload {
            return Err(Error::Rejected(
                proto::FileErrorCode::try_from(error.code).map_err(|_| Error::Protocol)?,
            ));
        }
        Ok(payload)
    }

    pub(crate) fn finish(&mut self) {
        self.finished = true;
        self.rpc
            .routes
            .lock()
            .expect("route lock poisoned")
            .remove(&self.id);
    }
}

impl Drop for Request {
    fn drop(&mut self) {
        self.rpc
            .routes
            .lock()
            .expect("route lock poisoned")
            .remove(&self.id);
        if !self.finished {
            let _ = self.rpc.wire.send(Outbound {
                epoch: self.epoch,
                payload: Payload::FileError(proto::FileError {
                    request_id: self.id,
                    code: proto::FileErrorCode::Cancelled as i32,
                }),
                sent: None,
            });
        }
    }
}

enum Command {
    Enqueue(TaskId, TransferTask),
    State(TaskId, RunState),
    Resolve {
        task: TaskId,
        conflict: u64,
        policy: proto::ConflictPolicy,
        all: bool,
    },
    Reconnect(MessageChannel),
    Shutdown,
}

/// Queue, task controls, browsing, and reconnection for a running engine.
#[derive(Clone)]
pub struct EngineHandle {
    commands: mpsc::UnboundedSender<Command>,
    next_task: Arc<AtomicU64>,
    events: broadcast::Sender<TransferEvent>,
    rpc: RpcClient,
}

impl EngineHandle {
    /// Adds a FIFO task. Source and destination paths are relative to their roots.
    pub fn enqueue(&self, task: TransferTask) -> Result<TaskId> {
        let id = self.next_task.fetch_add(1, Ordering::Relaxed);
        self.command(Command::Enqueue(id, task))?;
        Ok(id)
    }

    /// Subscribes to task state, conflicts, and byte progress.
    pub fn subscribe(&self) -> broadcast::Receiver<TransferEvent> {
        self.events.subscribe()
    }

    /// Pauses a task and retains its validated partial files.
    pub fn pause(&self, task: TaskId) -> Result<()> {
        self.command(Command::State(task, RunState::Paused))
    }

    /// Resumes a paused task after rechecking the peer's prefix.
    pub fn resume(&self, task: TaskId) -> Result<()> {
        self.command(Command::State(task, RunState::Running))
    }

    /// Cancels a task; partial files are retained for a later enqueue.
    pub fn cancel(&self, task: TaskId) -> Result<()> {
        self.command(Command::State(task, RunState::Cancelled))
    }

    /// Replies to a conflict. Apply-to-all is scoped to this queued task.
    pub fn resolve_conflict(
        &self,
        task: TaskId,
        conflict: u64,
        policy: proto::ConflictPolicy,
        apply_to_all: bool,
    ) -> Result<()> {
        if !concrete(policy) {
            return Err(Error::Protocol);
        }
        self.command(Command::Resolve {
            task,
            conflict,
            policy,
            all: apply_to_all,
        })
    }

    /// Replaces a disconnected session channel while preserving the queue.
    pub fn reconnect(&self, channel: MessageChannel) -> Result<()> {
        self.command(Command::Reconnect(channel))
    }

    /// Stops the engine and closes the current channel.
    pub fn shutdown(&self) -> Result<()> {
        self.command(Command::Shutdown)
    }

    fn command(&self, command: Command) -> Result<()> {
        self.commands.send(command).map_err(|_| Error::Disconnected)
    }

    /// Lists all pages of a remote directory.
    pub async fn list_dir(&self, path: &str) -> Result<Vec<proto::FileEntry>> {
        transfer::remote_listing(&self.rpc, path, &TaskControl::new()).await
    }

    /// Queries remote metadata.
    pub async fn stat(&self, path: &str) -> Result<proto::FileEntry> {
        transfer::remote_stat(&self.rpc, path, &TaskControl::new()).await
    }

    /// Creates one remote directory.
    pub async fn mkdir(&self, path: &str) -> Result<()> {
        expect_ack(
            self.rpc
                .call(
                    |id| {
                        Payload::Mkdir(proto::Mkdir {
                            request_id: id,
                            path: path.into(),
                        })
                    },
                    &TaskControl::new(),
                )
                .await?,
        )
    }

    /// Removes a remote entry. Directory trees require recursive=true.
    pub async fn remove(&self, path: &str, recursive: bool) -> Result<()> {
        expect_ack(
            self.rpc
                .call(
                    |id| {
                        Payload::Remove(proto::Remove {
                            request_id: id,
                            path: path.into(),
                            recursive,
                        })
                    },
                    &TaskControl::new(),
                )
                .await?,
        )
    }

    /// Renames a remote entry, failing if the destination already exists.
    pub async fn rename(&self, from: &str, to: &str) -> Result<()> {
        expect_ack(
            self.rpc
                .call(
                    |id| {
                        Payload::Rename(proto::Rename {
                            request_id: id,
                            from_path: from.into(),
                            to_path: to.into(),
                        })
                    },
                    &TaskControl::new(),
                )
                .await?,
        )
    }
}

fn expect_ack(payload: Payload) -> Result<()> {
    if matches!(payload, Payload::FileAck(_)) {
        Ok(())
    } else {
        Err(Error::Protocol)
    }
}

/// Controller-side FIFO transfer scheduler; each task uses at most two files.
pub struct TransferEngine {
    fs: Arc<SafeFs>,
    channel: Option<MessageChannel>,
    commands: mpsc::UnboundedReceiver<Command>,
    wire: mpsc::UnboundedReceiver<Outbound>,
    rpc: RpcClient,
    connection: watch::Sender<Connection>,
    handle: EngineHandle,
}

impl TransferEngine {
    /// Opens a local root and connects the initial message channel.
    pub fn new(local_root: impl AsRef<std::path::Path>, channel: MessageChannel) -> Result<Self> {
        let fs = Arc::new(SafeFs::new(Some(local_root.as_ref()))?);
        let (commands_tx, commands) = mpsc::unbounded_channel();
        let (wire_tx, wire) = mpsc::unbounded_channel();
        let (connection, connection_rx) = watch::channel(Connection {
            epoch: 1,
            online: true,
        });
        let (events, _) = broadcast::channel(512);
        let rpc = RpcClient {
            wire: wire_tx,
            routes: Arc::new(Mutex::new(HashMap::new())),
            next_id: Arc::new(tokio::sync::Mutex::new(2)),
            connection: connection_rx,
        };
        let handle = EngineHandle {
            commands: commands_tx,
            next_task: Arc::new(AtomicU64::new(1)),
            events,
            rpc: rpc.clone(),
        };
        Ok(Self {
            fs,
            channel: Some(channel),
            commands,
            wire,
            rpc,
            connection,
            handle,
        })
    }

    /// Returns controls that remain usable while the scheduler runs.
    pub fn handle(&self) -> EngineHandle {
        self.handle.clone()
    }

    /// Runs the queue until shutdown. Reconnect through the handle after a disconnect.
    pub async fn run(mut self) -> Result<()> {
        let mut pending = VecDeque::new();
        let mut controls: HashMap<TaskId, Arc<TaskControl>> = HashMap::new();
        let mut jobs = JoinSet::new();
        let mut outbound: Option<Outbound> = None;
        loop {
            if jobs.is_empty() {
                while let Some((id, task)) = pending.pop_front() {
                    let control = controls[&id].clone();
                    if control.state() == RunState::Cancelled {
                        controls.remove(&id);
                        let _ = self
                            .handle
                            .events
                            .send(TransferEvent::Cancelled { task_id: id });
                        continue;
                    }
                    let fs = self.fs.clone();
                    let rpc = self.rpc.clone();
                    let events = self.handle.events.clone();
                    jobs.spawn(async move {
                        (
                            id,
                            transfer::run_task(id, task, fs, rpc, control, events).await,
                        )
                    });
                    break;
                }
            }
            // Keep send and receive independently cancellable under backpressure.
            let online = self.channel.is_some();
            let (tx, rx) = match self.channel.as_mut() {
                Some(channel) => (Some(channel.outgoing.clone()), Some(&mut channel.incoming)),
                None => (None, None),
            };
            tokio::select! {
                biased;
                Some(command) = self.commands.recv() => match command {
                    Command::Enqueue(id, task) => {
                        controls.insert(id, Arc::new(TaskControl::new()));
                        pending.push_back((id, task));
                        let _ = self.handle.events.send(TransferEvent::Queued { task_id: id });
                    }
                    Command::State(id, state) => {
                        if let Some(control) = controls.get(&id) {
                            control.set_state(state);
                            let event = match state {
                                RunState::Paused => Some(TransferEvent::Paused { task_id: id }),
                                RunState::Running => Some(TransferEvent::Resumed { task_id: id }),
                                RunState::Cancelled => None,
                            };
                            if let Some(event) = event { let _ = self.handle.events.send(event); }
                        }
                    }
                    Command::Resolve { task, conflict, policy, all } => {
                        if let Some(control) = controls.get(&task) { control.resolve(conflict, policy, all); }
                    }
                    Command::Reconnect(channel) => {
                        self.disconnect();
                        outbound = None;
                        self.channel = Some(channel);
                        self.connection.send_modify(|c| { c.epoch += 1; c.online = true; });
                    }
                    Command::Shutdown => {
                        for control in controls.values() { control.set_state(RunState::Cancelled); }
                        jobs.abort_all();
                        self.disconnect();
                        return Ok(());
                    }
                },
                result = jobs.join_next(), if !jobs.is_empty() => {
                    let (id, result) = result.ok_or(Error::Protocol)??;
                    controls.remove(&id);
                    let event = match result {
                        Ok(summary) => TransferEvent::Completed { task_id: id, files: summary.files, skipped: summary.skipped },
                        Err(Error::Cancelled) => TransferEvent::Cancelled { task_id: id },
                        Err(error) => TransferEvent::Failed { task_id: id, code: error.code(), message: error.to_string() },
                    };
                    let _ = self.handle.events.send(event);
                }
                Some(message) = self.wire.recv(), if outbound.is_none() => {
                    if self.channel.is_some() && message.epoch == self.connection.borrow().epoch {
                        outbound = Some(message);
                    }
                }
                permit = async { tx.as_ref().expect("guarded sender").reserve().await }, if tx.is_some() && outbound.is_some() => {
                    match permit {
                        Ok(permit) => {
                            let message = outbound.take().expect("guarded outbound");
                            permit.send(proto::SessionMessage { payload: Some(message.payload) });
                            if let Some(sent) = message.sent { let _ = sent.send(true); }
                        }
                        Err(_) => { outbound = None; self.disconnect(); }
                    }
                }
                message = async { rx.expect("guarded receiver").recv().await }, if online => {
                    match message {
                        Some(proto::SessionMessage { payload: Some(payload) }) => {
                            if let Some(id) = request_id(&payload) {
                                let route = self.rpc.routes.lock().expect("route lock poisoned").get(&id).cloned();
                                if let Some(route) = route { let _ = route.send(payload).await; }
                            } else { outbound = None; self.disconnect(); }
                        }
                        Some(_) => { self.disconnect(); }
                        None => { outbound = None; self.disconnect(); }
                    }
                }
            }
        }
    }

    fn disconnect(&mut self) {
        let was_online = self.connection.borrow().online;
        self.channel = None;
        self.rpc.routes.lock().expect("route lock poisoned").clear();
        self.connection.send_modify(|c| c.online = false);
        if was_online {
            let _ = self.handle.events.send(TransferEvent::Disconnected);
        }
    }
}
