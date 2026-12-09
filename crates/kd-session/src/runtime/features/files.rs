use super::Context;
use crate::{
    Error, Result, Role,
    core::ChannelKind,
    runtime::{MessageReceiver, MessageSender},
};
use kd_fs::{
    Direction, EngineHandle, MessageChannel, TaskId, TransferEngine, TransferEvent, TransferTask,
};
#[cfg(feature = "files")]
use kd_fs::{FileService, ServiceOptions};
#[cfg(feature = "files")]
use kd_proto::v1::session_message::Payload;
use kd_proto::v1::{self as wire, Permission};
use std::{
    collections::BTreeMap,
    path::PathBuf,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
};
use tokio::sync::{broadcast, watch};

/// State of a queued file batch.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TransferState {
    /// Waiting for earlier jobs.
    Queued,
    /// Traversing or copying.
    Running,
    /// Paused with partial files retained.
    Paused,
    /// All files verified or skipped.
    Done,
    /// An operation failed.
    Failed,
    /// Waiting for a conflict decision.
    Conflict,
    /// Cancelled with partial files retained.
    Cancelled,
}
/// Current file job, suitable for a UI job list.
#[derive(Clone, Debug)]
pub struct TransferJob {
    /// Queue identifier.
    pub id: TaskId,
    /// Upload or download.
    pub direction: Direction,
    /// Selected source paths.
    pub sources: Vec<String>,
    /// Destination directory.
    pub target: String,
    /// Planned byte count.
    pub total_bytes: u64,
    /// Completed bytes, including verified prefixes and skipped files.
    pub done_bytes: u64,
    /// Average transferred bytes per second.
    pub bytes_per_second: f64,
    /// Current state.
    pub state: TransferState,
    /// Pending conflict identifier and path.
    pub conflict: Option<(u64, String)>,
    /// Failure diagnostic.
    pub error: Option<String>,
}

/// Browsing, queue controls and progress for one local root.
#[derive(Clone)]
pub struct FileTransfer {
    context: Arc<Context>,
    engine: EngineHandle,
    root: PathBuf,
    jobs: Arc<Mutex<BTreeMap<TaskId, TransferJob>>>,
    changes: watch::Sender<Vec<TransferJob>>,
    unavailable: Arc<AtomicBool>,
    events: broadcast::Sender<TransferEvent>,
}

struct JobLifetime {
    jobs: Arc<Mutex<BTreeMap<TaskId, TransferJob>>>,
    changes: watch::Sender<Vec<TransferJob>>,
    unavailable: Arc<AtomicBool>,
}
impl Drop for JobLifetime {
    fn drop(&mut self) {
        let mut jobs = self.jobs.lock().expect("file jobs poisoned");
        for job in jobs.values_mut().filter(|job| {
            matches!(
                job.state,
                TransferState::Queued
                    | TransferState::Running
                    | TransferState::Paused
                    | TransferState::Conflict
            )
        }) {
            job.state = TransferState::Failed;
            job.error = Some(
                if self.unavailable.load(Ordering::Acquire) {
                    "unavailable"
                } else {
                    "file progress stream stopped; partial files retained"
                }
                .into(),
            );
        }
        self.changes.send_replace(jobs.values().cloned().collect());
    }
}
impl FileTransfer {
    fn failure(&self, error: kd_fs::Error) -> Error {
        if self.unavailable.load(Ordering::Acquire) {
            Error::Unavailable
        } else {
            Error::File(error)
        }
    }
    /// Lists remote directory entries using protocol-relative paths.
    pub async fn list_remote(&self, path: &str) -> Result<Vec<wire::FileEntry>> {
        self.context.require(Permission::FileRead)?;
        self.engine
            .list_dir(path)
            .await
            .map_err(|error| self.failure(error))
    }
    /// Lists a local directory relative to the selected local root.
    pub async fn list_local(&self, path: &str) -> Result<Vec<wire::FileEntry>> {
        Ok(kd_fs::list_local(&self.root, path).await?)
    }
    /// Remote home entry, or the restricted root when no Home entry exists.
    pub async fn remote_home(&self) -> Result<String> {
        Ok(self
            .list_remote("")
            .await?
            .into_iter()
            .find(|e| e.name == "Home")
            .map_or_else(String::new, |e| e.relative_path))
    }
    /// The local root's home path in this queue's relative namespace.
    pub fn local_home(&self) -> String {
        String::new()
    }
    /// Native local directory selected when this queue was opened.
    pub fn local_root(&self) -> &std::path::Path {
        &self.root
    }
    /// Protocol paths use '/' on every platform.
    pub fn remote_separator(&self) -> char {
        '/'
    }
    /// Local queue paths also use '/' on every platform.
    pub fn local_separator(&self) -> char {
        '/'
    }
    /// Current job list, including terminal states.
    pub fn current_jobs(&self) -> Vec<TransferJob> {
        self.jobs
            .lock()
            .expect("file jobs poisoned")
            .values()
            .cloned()
            .collect()
    }
    /// Watches replacement job lists.
    pub fn jobs(&self) -> watch::Receiver<Vec<TransferJob>> {
        self.changes.subscribe()
    }
    /// Subscribes to detailed progress and conflict events.
    pub fn subscribe(&self) -> broadcast::Receiver<TransferEvent> {
        self.events.subscribe()
    }
    fn enqueue(
        &self,
        direction: Direction,
        sources: Vec<String>,
        destination: String,
        policy: wire::ConflictPolicy,
    ) -> Result<TransferJob> {
        if self.unavailable.load(Ordering::Acquire) {
            return Err(Error::Unavailable);
        }
        self.context.require(if direction == Direction::Upload {
            Permission::FileWrite
        } else {
            Permission::FileRead
        })?;
        let mut jobs = self.jobs.lock().expect("file jobs poisoned");
        let id = self.engine.enqueue(TransferTask {
            direction,
            sources: sources.clone(),
            destination: destination.clone(),
            conflict_policy: policy,
        })?;
        let job = TransferJob {
            id,
            direction,
            sources,
            target: destination,
            total_bytes: 0,
            done_bytes: 0,
            bytes_per_second: 0.0,
            state: TransferState::Queued,
            conflict: None,
            error: None,
        };
        jobs.insert(id, job.clone());
        self.changes.send_replace(jobs.values().cloned().collect());
        Ok(job)
    }
    /// Queues local files or directories for upload.
    pub fn upload(
        &self,
        paths: Vec<String>,
        remote_dir: String,
        policy: wire::ConflictPolicy,
    ) -> Result<TransferJob> {
        self.enqueue(Direction::Upload, paths, remote_dir, policy)
    }
    /// Queues remote files or directories for download.
    pub fn download(
        &self,
        paths: Vec<String>,
        local_dir: String,
        policy: wire::ConflictPolicy,
    ) -> Result<TransferJob> {
        self.enqueue(Direction::Download, paths, local_dir, policy)
    }
    /// Pauses a job, retaining validated partial files.
    pub fn pause(&self, id: TaskId) -> Result<()> {
        Ok(self.engine.pause(id)?)
    }
    /// Resumes a job after validating its retained prefix.
    pub fn resume(&self, id: TaskId) -> Result<()> {
        let jobs = self.jobs.lock().expect("file jobs poisoned");
        let job = jobs
            .get(&id)
            .ok_or(Error::Protocol("unknown transfer job"))?;
        self.context
            .require(if job.direction == Direction::Upload {
                Permission::FileWrite
            } else {
                Permission::FileRead
            })?;
        Ok(self.engine.resume(id)?)
    }
    /// Cancels a job and keeps its partial files.
    pub fn cancel(&self, id: TaskId) -> Result<()> {
        Ok(self.engine.cancel(id)?)
    }
    /// Resolves the job's current conflict; apply-to-all is scoped to this job.
    pub fn resolve_conflict(
        &self,
        id: TaskId,
        policy: wire::ConflictPolicy,
        apply_to_all: bool,
    ) -> Result<()> {
        let mut jobs = self.jobs.lock().expect("file jobs poisoned");
        let job = jobs
            .get_mut(&id)
            .ok_or(Error::Protocol("unknown transfer job"))?;
        let conflict = job
            .conflict
            .as_ref()
            .ok_or(Error::Protocol("job has no conflict"))?
            .0;
        self.engine
            .resolve_conflict(id, conflict, policy, apply_to_all)?;
        job.conflict = None;
        if job.state != TransferState::Paused {
            job.state = TransferState::Running;
        }
        self.changes.send_replace(jobs.values().cloned().collect());
        Ok(())
    }

    /// Creates a remote directory.
    pub async fn mkdir_remote(&self, path: &str) -> Result<()> {
        self.context.require(Permission::FileWrite)?;
        self.engine
            .mkdir(path)
            .await
            .map_err(|error| self.failure(error))
    }
    /// Removes a remote entry; recursive deletion must be explicit.
    pub async fn remove_remote(&self, path: &str, recursive: bool) -> Result<()> {
        self.context.require(Permission::FileWrite)?;
        self.engine
            .remove(path, recursive)
            .await
            .map_err(|error| self.failure(error))
    }
    /// Renames a remote entry without replacing an existing target.
    pub async fn rename_remote(&self, from: &str, to: &str) -> Result<()> {
        self.context.require(Permission::FileWrite)?;
        self.engine
            .rename(from, to)
            .await
            .map_err(|error| self.failure(error))
    }
    /// Stops this queue.
    pub fn shutdown(&self) -> Result<()> {
        Ok(self.engine.shutdown()?)
    }
}

pub(super) async fn connect(ctx: Arc<Context>, root: PathBuf) -> Result<FileTransfer> {
    if !cfg!(feature = "files") {
        return Err(Error::Unsupported("files"));
    }
    if ctx.session.info().role != Role::Controller {
        return Err(Error::PermissionDenied);
    }
    if ctx.require(Permission::FileRead).is_err() {
        ctx.require(Permission::FileWrite)?;
    }
    ctx.negotiated(ChannelKind::File)?;
    let (sender, receiver) = ctx.session.open_channel(ChannelKind::File).await?;
    let (application, network) = kd_fs::message_channel(4);
    let engine = TransferEngine::new(&root, application)?;
    let handle = engine.handle();
    let mut events = handle.subscribe();
    let notifications = broadcast::channel(128).0;
    let forwarded = notifications.clone();
    let jobs: Arc<Mutex<BTreeMap<TaskId, TransferJob>>> = Arc::default();
    let changes = watch::channel(Vec::new()).0;
    let observed = jobs.clone();
    let updated = changes.clone();
    let context = ctx.clone();
    let unavailable = Arc::new(AtomicBool::new(false));
    let lifetime = JobLifetime {
        jobs: jobs.clone(),
        changes: changes.clone(),
        unavailable: unavailable.clone(),
    };
    let observed_failure = unavailable.clone();
    ctx.spawn(async move {
        let _lifetime = lifetime;
        while let Ok(mut event) = events.recv().await {
            let mut jobs = observed.lock().expect("file jobs poisoned");
            if observed_failure.load(Ordering::Acquire) {
                match &mut event {
                    TransferEvent::Failed { message, .. } => *message = "unavailable".into(),
                    TransferEvent::Disconnected => {
                        for job in jobs.values().filter(|job| {
                            !matches!(
                                job.state,
                                TransferState::Done
                                    | TransferState::Failed
                                    | TransferState::Cancelled
                            )
                        }) {
                            let _ = forwarded.send(TransferEvent::Failed {
                                task_id: job.id,
                                code: wire::FileErrorCode::Io,
                                message: "unavailable".into(),
                            });
                        }
                    }
                    _ => {}
                }
            }
            update_jobs(&mut jobs, &event);
            if observed_failure.load(Ordering::Acquire) {
                for job in jobs
                    .values_mut()
                    .filter(|job| job.state == TransferState::Failed)
                {
                    job.error = Some("unavailable".into());
                }
            }
            updated.send_replace(jobs.values().cloned().collect());
            let _ = forwarded.send(event);
        }
        Ok(())
    })?;
    ctx.spawn(async move { Ok(engine.run().await?) })?;
    let failure = unavailable.clone();
    ctx.spawn(async move { bridge(sender, receiver, network, None, Some(failure)).await })?;
    Ok(FileTransfer {
        context,
        engine: handle,
        root,
        jobs,
        changes,
        unavailable,
        events: notifications,
    })
}

fn update_jobs(jobs: &mut BTreeMap<TaskId, TransferJob>, event: &TransferEvent) {
    use TransferEvent::*;
    let id = match event {
        Queued { task_id }
        | Started { task_id }
        | Conflict { task_id, .. }
        | Paused { task_id }
        | Resumed { task_id }
        | Completed { task_id, .. }
        | Cancelled { task_id }
        | Failed { task_id, .. } => *task_id,
        Progress(p) => p.task_id,
        Disconnected => {
            for job in jobs.values_mut().filter(|j| {
                !matches!(
                    j.state,
                    TransferState::Done | TransferState::Failed | TransferState::Cancelled
                )
            }) {
                job.state = TransferState::Failed;
                job.error = Some("file channel disconnected".into());
            }
            return;
        }
    };
    let Some(job) = jobs.get_mut(&id) else {
        return;
    };
    match event {
        Started { .. } => {
            job.state = TransferState::Running;
            job.conflict = None;
        }
        Resumed { .. } => {
            job.state = if job.conflict.is_some() {
                TransferState::Conflict
            } else {
                TransferState::Running
            };
        }
        Progress(p) => {
            job.total_bytes = p.total_bytes;
            job.done_bytes = p.completed_bytes;
            job.bytes_per_second = p.bytes_per_second;
        }
        Conflict {
            conflict_id, path, ..
        } => {
            job.state = TransferState::Conflict;
            job.conflict = Some((*conflict_id, path.clone()));
        }
        Paused { .. } => job.state = TransferState::Paused,
        Completed { .. } => {
            job.state = TransferState::Done;
            job.done_bytes = job.total_bytes;
            job.conflict = None;
        }
        Cancelled { .. } => {
            job.state = TransferState::Cancelled;
            job.conflict = None;
        }
        Failed { message, .. } => {
            job.state = TransferState::Failed;
            job.error = Some(message.clone());
            job.conflict = None;
        }
        _ => {}
    }
}

#[cfg(feature = "files")]
pub(super) async fn serve(
    ctx: Arc<Context>,
    sender: MessageSender,
    receiver: &mut MessageReceiver,
    backend: Option<Arc<dyn super::FileBackend>>,
) -> Result<()> {
    let first = tokio::time::timeout(std::time::Duration::from_secs(30), receiver.recv())
        .await
        .map_err(|_| Error::Timeout)??;
    if let Some(Payload::OpenRead(read)) = &first.payload
        && read.app_view_file_id != 0
    {
        return super::app_files::serve(ctx, sender, receiver, read.clone()).await;
    }
    if let Some(Payload::OpenRead(read)) = &first.payload
        && read.clipboard_sequence != 0
    {
        if !cfg!(feature = "clipboard") {
            return Err(Error::Unsupported("clipboard"));
        }
        return super::clipboard::serve_file(ctx, sender, receiver, read.clone()).await;
    }
    if ctx.session.info().role != Role::Device {
        return Err(Error::PermissionDenied);
    }
    if !cfg!(feature = "files") {
        return Err(Error::Unsupported("files"));
    }
    let (application, network) = kd_fs::message_channel(4);
    if let Some(backend) = backend {
        return tokio::select! {
            result = backend.run(ctx.options.file_root.clone(), ctx.session.permission_changes(), application) => result,
            result = audited_bridge(ctx.clone(), sender, receiver, network, first) => result,
        };
    }
    let service = FileService::new(ServiceOptions {
        root: ctx.options.file_root.clone(),
        allow_file_access: false,
    })?;
    let handle = service.handle();
    let mut grants = ctx.session.permission_changes();
    let initial = grants.borrow().clone();
    handle.set_permissions(
        initial.contains(&Permission::FileRead),
        initial.contains(&Permission::FileWrite),
    );
    let permissions = async {
        loop {
            let values = grants.borrow_and_update().clone();
            handle.set_permissions(
                values.contains(&Permission::FileRead),
                values.contains(&Permission::FileWrite),
            );
            if grants.changed().await.is_err() {
                return Ok::<_, Error>(());
            }
        }
    };
    tokio::select! {
        result = service.run(application) => Ok(result?),
        result = audited_bridge(ctx.clone(), sender, receiver, network, first) => result,
        result = permissions => result,
    }
}

#[cfg(all(feature = "files", not(feature = "agent")))]
async fn audited_bridge(
    _ctx: Arc<Context>,
    sender: MessageSender,
    receiver: &mut MessageReceiver,
    network: MessageChannel,
    first: wire::SessionMessage,
) -> Result<()> {
    bridge_inner(sender, receiver, network, Some(first), None).await
}

#[cfg(all(feature = "files", feature = "agent"))]
async fn audited_bridge(
    ctx: Arc<Context>,
    sender: MessageSender,
    receiver: &mut MessageReceiver,
    mut network: MessageChannel,
    first: wire::SessionMessage,
) -> Result<()> {
    let mut pending = std::collections::HashMap::<u64, (u64, String)>::new();
    let mut first = Some(first);
    loop {
        tokio::select! {
            incoming=async {if let Some(first)=first.take() {Ok(first)} else {receiver.recv().await}}=>{
                let message=incoming?;
                let operation=match &message.payload {
                    Some(Payload::ListDir(v))=>Some((v.request_id,"list_dir",v.path.as_str())),
                    Some(Payload::Stat(v))=>Some((v.request_id,"stat",v.path.as_str())),
                    Some(Payload::OpenWrite(v))=>Some((v.request_id,"upload",v.path.as_str())),
                    Some(Payload::OpenRead(v))=>Some((v.request_id,"download",v.path.as_str())),
                    Some(Payload::Mkdir(v))=>Some((v.request_id,"mkdir",v.path.as_str())),
                    Some(Payload::Remove(v))=>Some((v.request_id,"remove",v.path.as_str())),
                    Some(Payload::Rename(v))=>Some((v.request_id,"rename",v.from_path.as_str())),
                    _=>None,
                };
                if let Some((id,method,path))=operation {
                    if pending.len()>=128 || pending.contains_key(&id) {return Err(Error::Protocol("too many or duplicate file requests"));}
                    match super::agent::authorize(&ctx,method,serde_json::json!({"path":path})).await {
                        Ok(audit_id)=>{pending.insert(id,(audit_id,method.into()));}
                        Err(_)=>{sender.send_wait(super::message(Payload::FileError(wire::FileError {request_id:id,code:wire::FileErrorCode::PermissionDenied as i32}))).await?;continue;}
                    }
                }
                let complete=match &message.payload {
                    Some(Payload::FileDone(v)) if pending.get(&v.request_id).is_some_and(|(_,method)| method=="download")=>Some((v.request_id,true)),
                    Some(Payload::FileError(v))=>Some((v.request_id,false)),
                    _=>None,
                };
                if let Some((id,success))=complete && let Some((audit,method))=pending.remove(&id) {super::agent::completed(&ctx,audit,&method,success).await?;}
                network.outgoing.send(message).await.map_err(|_|Error::Closed)?;
            }
            message=network.incoming.recv()=>{
                let Some(message)=message else {return sender.finish().await;};
                let complete=match &message.payload {
                    Some(Payload::DirListing(v)) if v.complete=>Some((v.request_id,true)),
                    Some(Payload::StatResult(v))=>Some((v.request_id,true)),
                    Some(Payload::FileAck(v)) if v.skipped || pending.get(&v.request_id).is_some_and(|(_,m)| !matches!(m.as_str(),"upload"|"download"))=>Some((v.request_id,true)),
                    Some(Payload::FileDone(v)) if pending.get(&v.request_id).is_some_and(|(_,m)| m=="upload")=>Some((v.request_id,true)),
                    Some(Payload::FileError(v))=>Some((v.request_id,false)),
                    _=>None,
                };
                if let Some((id,success))=complete && let Some((audit,method))=pending.remove(&id) {super::agent::completed(&ctx,audit,&method,success).await?;}
                sender.send_wait(message).await?;
            }
        }
    }
}

pub(super) async fn bridge(
    sender: MessageSender,
    mut receiver: MessageReceiver,
    network: MessageChannel,
    first: Option<wire::SessionMessage>,
    unavailable: Option<Arc<AtomicBool>>,
) -> Result<()> {
    bridge_inner(sender, &mut receiver, network, first, unavailable).await
}

async fn bridge_inner(
    sender: MessageSender,
    receiver: &mut MessageReceiver,
    mut network: MessageChannel,
    first: Option<wire::SessionMessage>,
    unavailable: Option<Arc<AtomicBool>>,
) -> Result<()> {
    if let Some(first) = first {
        network
            .outgoing
            .send(first)
            .await
            .map_err(|_| Error::Closed)?;
    }
    let incoming = async {
        loop {
            let message = receiver.recv().await.map_err(|error| {
                if matches!(error, Error::Unavailable)
                    && let Some(unavailable) = &unavailable
                {
                    unavailable.store(true, Ordering::Release);
                }
                error
            })?;
            network
                .outgoing
                .send(message)
                .await
                .map_err(|_| Error::Closed)?;
        }
    };
    let outgoing = async {
        while let Some(message) = network.incoming.recv().await {
            sender.send_wait(message).await?;
        }
        sender.finish().await
    };
    tokio::select! { result = incoming => result, result = outgoing => result }
}
