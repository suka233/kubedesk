use std::{
    collections::{HashMap, HashSet, VecDeque},
    future::Future,
    sync::{
        Arc, Mutex,
        atomic::{AtomicU64, Ordering},
    },
    time::Instant,
};

use kd_proto::v1::{self as proto, session_message::Payload};
use tokio::{
    sync::{broadcast, oneshot, watch},
    task::JoinSet,
};

use crate::{
    Error, MAX_TRANSFERS, Result,
    engine::{Request, RpcClient},
    error::reject,
    filesystem::{
        ReadSource, SafeFs, WritePreparation, WriteTarget, basename, entry, join, normalize, prefix,
    },
};

/// Identifier assigned by the engine to a queued task.
pub type TaskId = u64;

/// Which peer receives file contents.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Direction {
    /// Local sources to the remote destination directory.
    Upload,
    /// Remote sources to the local destination directory.
    Download,
}

/// One queued batch of files or directory trees, preserving source basenames.
#[derive(Clone, Debug)]
pub struct TransferTask {
    /// Upload or download.
    pub direction: Direction,
    /// Files or directories relative to the source peer's root.
    pub sources: Vec<String>,
    /// Existing destination directory, relative to the receiving peer's root.
    pub destination: String,
    /// Behavior when a destination file exists.
    pub conflict_policy: proto::ConflictPolicy,
}

/// Aggregate task progress. Completed bytes include verified resumed prefixes
/// and skipped files; transferred bytes count data sent during this task.
#[derive(Clone, Debug)]
pub struct TransferProgress {
    /// Queued task identifier.
    pub task_id: TaskId,
    /// Sum of all planned file sizes.
    pub total_bytes: u64,
    /// Sum of current per-file completion offsets.
    pub completed_bytes: u64,
    /// Actual file data bytes transferred since task start.
    pub transferred_bytes: u64,
    /// Source path most recently making progress.
    pub current_file: String,
    /// Average transferred bytes per elapsed second since task start.
    pub bytes_per_second: f64,
}

/// Events emitted by the controller's transfer scheduler.
#[derive(Clone, Debug)]
pub enum TransferEvent {
    /// Task added to the FIFO queue.
    Queued { task_id: TaskId },
    /// Traversal started for a task.
    Started { task_id: TaskId },
    /// New aggregate byte progress.
    Progress(TransferProgress),
    /// Wait for resolve_conflict with this conflict identifier.
    Conflict {
        task_id: TaskId,
        conflict_id: u64,
        path: String,
    },
    /// Pause requested; in-flight messages may finish before handles close.
    Paused { task_id: TaskId },
    /// Task allowed to continue.
    Resumed { task_id: TaskId },
    /// Channel lost; queued tasks await reconnect.
    Disconnected,
    /// Every planned file was verified or explicitly skipped.
    Completed {
        task_id: TaskId,
        files: usize,
        skipped: usize,
    },
    /// Cancellation processed, retaining partial files.
    Cancelled { task_id: TaskId },
    /// Task failed, retaining valid partial files.
    Failed {
        task_id: TaskId,
        code: proto::FileErrorCode,
        message: String,
    },
}

#[derive(Clone, Copy, Eq, PartialEq)]
pub(crate) enum RunState {
    Running,
    Paused,
    Cancelled,
}

#[derive(Default)]
struct Decisions {
    all: Option<proto::ConflictPolicy>,
    pending: HashMap<u64, oneshot::Sender<proto::ConflictPolicy>>,
}

struct PendingDecision<'a> {
    decisions: &'a Mutex<Decisions>,
    id: u64,
}

impl Drop for PendingDecision<'_> {
    fn drop(&mut self) {
        self.decisions
            .lock()
            .expect("decision lock poisoned")
            .pending
            .remove(&self.id);
    }
}

pub(crate) struct TaskControl {
    state: watch::Sender<RunState>,
    decisions: Mutex<Decisions>,
    next_conflict: AtomicU64,
}

impl TaskControl {
    pub(crate) fn new() -> Self {
        Self {
            state: watch::channel(RunState::Running).0,
            decisions: Mutex::new(Decisions::default()),
            next_conflict: AtomicU64::new(1),
        }
    }

    pub(crate) fn state(&self) -> RunState {
        *self.state.borrow()
    }

    pub(crate) fn set_state(&self, state: RunState) {
        self.state.send_if_modified(|current| {
            if *current == RunState::Cancelled || *current == state {
                false
            } else {
                *current = state;
                true
            }
        });
    }

    pub(crate) fn check(&self) -> Result<()> {
        match self.state() {
            RunState::Running => Ok(()),
            RunState::Paused => Err(Error::Paused),
            RunState::Cancelled => Err(Error::Cancelled),
        }
    }

    pub(crate) async fn guard<T>(&self, future: impl Future<Output = Result<T>>) -> Result<T> {
        let mut state = self.state.subscribe();
        self.check()?;
        tokio::pin!(future);
        loop {
            tokio::select! {
                biased;
                _ = state.changed() => { self.check()?; }
                result = &mut future => return result,
            }
        }
    }

    async fn wait_running(&self) -> Result<()> {
        let mut state = self.state.subscribe();
        loop {
            match self.state() {
                RunState::Running => return Ok(()),
                RunState::Cancelled => return Err(Error::Cancelled),
                RunState::Paused => {
                    state.changed().await.map_err(|_| Error::Cancelled)?;
                }
            }
        }
    }

    pub(crate) fn resolve(&self, id: u64, policy: proto::ConflictPolicy, all: bool) {
        let mut decisions = self.decisions.lock().expect("decision lock poisoned");
        if !decisions.pending.contains_key(&id) {
            return;
        }
        if all {
            decisions.all = Some(policy);
            for (_, sender) in decisions.pending.drain() {
                let _ = sender.send(policy);
            }
        } else if let Some(sender) = decisions.pending.remove(&id) {
            let _ = sender.send(policy);
        }
    }

    async fn ask(
        &self,
        task: TaskId,
        id: u64,
        path: String,
        events: &broadcast::Sender<TransferEvent>,
    ) -> Result<proto::ConflictPolicy> {
        let receiver = {
            let mut decisions = self.decisions.lock().expect("decision lock poisoned");
            if let Some(policy) = decisions.all {
                return Ok(policy);
            }
            let (sender, receiver) = oneshot::channel();
            decisions.pending.insert(id, sender);
            receiver
        };
        let _pending = PendingDecision {
            decisions: &self.decisions,
            id,
        };
        let _ = events.send(TransferEvent::Conflict {
            task_id: task,
            conflict_id: id,
            path,
        });
        self.guard(async { receiver.await.map_err(|_| Error::Cancelled) })
            .await
    }
}

pub(crate) async fn blocking<T: Send + 'static>(
    operation: impl FnOnce() -> Result<T> + Send + 'static,
) -> Result<T> {
    tokio::task::spawn_blocking(operation).await?
}

pub(crate) async fn remote_stat(
    rpc: &RpcClient,
    path: &str,
    control: &TaskControl,
) -> Result<proto::FileEntry> {
    match rpc
        .call(
            |id| {
                Payload::Stat(proto::Stat {
                    request_id: id,
                    path: path.into(),
                })
            },
            control,
        )
        .await?
    {
        Payload::StatResult(proto::StatResult {
            entry: Some(entry), ..
        }) => Ok(entry),
        _ => Err(Error::Protocol),
    }
}

pub(crate) async fn remote_listing(
    rpc: &RpcClient,
    path: &str,
    control: &TaskControl,
) -> Result<Vec<proto::FileEntry>> {
    let mut request = control
        .guard(rpc.request(|id| {
            Payload::ListDir(proto::ListDir {
                request_id: id,
                path: path.into(),
            })
        }))
        .await?;
    let mut entries = Vec::new();
    loop {
        match request.recv(control).await? {
            Payload::DirListing(listing) if listing.entries.len() <= crate::DIRECTORY_PAGE_SIZE => {
                if listing.entries.is_empty() && !listing.complete {
                    return Err(Error::Protocol);
                }
                entries.extend(listing.entries);
                if listing.complete {
                    request.finish();
                    return Ok(entries);
                }
            }
            _ => return Err(Error::Protocol),
        }
    }
}

struct FileItem {
    source: String,
    destination: String,
    size: u64,
    policy: proto::ConflictPolicy,
    attempted: bool,
}

struct Plan {
    directories: Vec<String>,
    files: Vec<FileItem>,
    total: u64,
}

async fn plan(
    task: &TransferTask,
    fs: &Arc<SafeFs>,
    rpc: &RpcClient,
    control: &TaskControl,
) -> Result<Plan> {
    if task.sources.is_empty() || task.conflict_policy == proto::ConflictPolicy::Unspecified {
        return Err(Error::Protocol);
    }
    let destination = normalize(&task.destination)?;
    let mut pending = VecDeque::new();
    for source in &task.sources {
        let source = normalize(source)?;
        let target = join(&destination, basename(&source)?);
        pending.push_back((source, target));
    }
    let mut destinations = HashSet::new();
    let mut plan = Plan {
        directories: Vec::new(),
        files: Vec::new(),
        total: 0,
    };
    while let Some((source, target)) = pending.pop_front() {
        control.check()?;
        if !destinations.insert(target.clone()) {
            return reject(proto::FileErrorCode::AlreadyExists);
        }
        let metadata = match task.direction {
            Direction::Upload => {
                let (fs, source) = (fs.clone(), source.clone());
                control.guard(blocking(move || fs.stat(&source))).await?
            }
            Direction::Download => remote_stat(rpc, &source, control).await?,
        };
        match proto::FileKind::try_from(metadata.kind).map_err(|_| Error::Protocol)? {
            proto::FileKind::Directory => {
                let mut entries = match task.direction {
                    Direction::Upload => {
                        let (fs, source) = (fs.clone(), source.clone());
                        control
                            .guard(blocking(move || {
                                fs.directory(&source)?
                                    .entries()?
                                    .map(|item| {
                                        let item = item?;
                                        let name = item
                                            .file_name()
                                            .into_string()
                                            .map_err(|_| Error::Protocol)?;
                                        entry(&name, item.metadata()?)
                                    })
                                    .collect::<Result<Vec<_>>>()
                            }))
                            .await?
                    }
                    Direction::Download => remote_listing(rpc, &source, control).await?,
                };
                entries.sort_by(|a, b| a.name.cmp(&b.name));
                for item in entries {
                    if item.name.is_empty()
                        || normalize(&item.name)? != item.name
                        || item.name.contains('/')
                        || item.relative_path != item.name
                    {
                        return Err(Error::Protocol);
                    }
                    pending.push_back((join(&source, &item.name), join(&target, &item.name)));
                }
                plan.directories.push(target);
            }
            proto::FileKind::Regular => {
                plan.total = plan
                    .total
                    .checked_add(metadata.size)
                    .ok_or(Error::Protocol)?;
                plan.files.push(FileItem {
                    source,
                    destination: target,
                    size: metadata.size,
                    policy: task.conflict_policy,
                    attempted: false,
                });
            }
            _ => return reject(proto::FileErrorCode::InvalidPath),
        }
    }
    Ok(plan)
}

async fn create_directories(
    task: &TransferTask,
    plan: &Plan,
    fs: &Arc<SafeFs>,
    rpc: &RpcClient,
    control: &TaskControl,
) -> Result<()> {
    // The destination itself must exist; parents are created in traversal order.
    let mut directories = vec![normalize(&task.destination)?];
    directories.extend(plan.directories.iter().cloned());
    for path in directories {
        let metadata = match task.direction {
            Direction::Upload => remote_stat(rpc, &path, control).await,
            Direction::Download => {
                let (fs, path) = (fs.clone(), path.clone());
                control.guard(blocking(move || fs.stat(&path))).await
            }
        };
        match metadata {
            Ok(entry) if entry.kind == proto::FileKind::Directory as i32 => continue,
            Ok(_) => return reject(proto::FileErrorCode::AlreadyExists),
            Err(error)
                if error.code() == proto::FileErrorCode::NotFound
                    && !path.is_empty()
                    && plan.directories.contains(&path) => {}
            Err(error) => return Err(error),
        }
        match task.direction {
            Direction::Upload => {
                if !matches!(
                    rpc.call(
                        |id| Payload::Mkdir(proto::Mkdir {
                            request_id: id,
                            path: path.clone()
                        }),
                        control
                    )
                    .await?,
                    Payload::FileAck(_)
                ) {
                    return Err(Error::Protocol);
                }
            }
            Direction::Download => {
                let (fs, path) = (fs.clone(), path.clone());
                control.guard(blocking(move || fs.mkdir(&path))).await?;
            }
        }
    }
    Ok(())
}

struct ProgressState {
    offsets: HashMap<usize, u64>,
    transferred: u64,
}
struct Progress {
    task: TaskId,
    total: u64,
    start: Instant,
    state: Mutex<ProgressState>,
    events: broadcast::Sender<TransferEvent>,
}

impl Progress {
    fn update(&self, index: usize, offset: u64, transferred: u64, path: &str) {
        let mut state = self.state.lock().expect("progress lock poisoned");
        state.offsets.insert(index, offset);
        state.transferred += transferred;
        let _ = self.events.send(TransferEvent::Progress(TransferProgress {
            task_id: self.task,
            total_bytes: self.total,
            completed_bytes: state.offsets.values().sum(),
            transferred_bytes: state.transferred,
            current_file: path.into(),
            bytes_per_second: state.transferred as f64
                / self.start.elapsed().as_secs_f64().max(0.001),
        }));
    }
}

pub(crate) struct Summary {
    pub(crate) files: usize,
    pub(crate) skipped: usize,
}

pub(crate) async fn run_task(
    id: TaskId,
    task: TransferTask,
    fs: Arc<SafeFs>,
    rpc: RpcClient,
    control: Arc<TaskControl>,
    events: broadcast::Sender<TransferEvent>,
) -> Result<Summary> {
    let _ = events.send(TransferEvent::Started { task_id: id });
    let plan = loop {
        control.wait_running().await?;
        rpc.wait_online(&control).await.or_else(|error| {
            if matches!(error, Error::Paused) {
                Ok(())
            } else {
                Err(error)
            }
        })?;
        match plan(&task, &fs, &rpc, &control).await {
            Ok(plan) => break plan,
            Err(Error::Paused | Error::Disconnected) => continue,
            Err(error) => return Err(error),
        }
    };
    loop {
        control.wait_running().await?;
        match rpc.wait_online(&control).await {
            Ok(()) => {}
            Err(Error::Paused) => continue,
            Err(error) => return Err(error),
        }
        match create_directories(&task, &plan, &fs, &rpc, &control).await {
            Ok(()) => break,
            Err(Error::Paused | Error::Disconnected) => continue,
            Err(error) => return Err(error),
        }
    }
    let progress = Arc::new(Progress {
        task: id,
        total: plan.total,
        start: Instant::now(),
        state: Mutex::new(ProgressState {
            offsets: HashMap::new(),
            transferred: 0,
        }),
        events,
    });
    progress.update(usize::MAX, 0, 0, "");
    let file_count = plan.files.len();
    let mut pending: VecDeque<_> = plan.files.into_iter().enumerate().collect();
    let mut workers = JoinSet::new();
    let mut skipped = 0;
    loop {
        while workers.len() < MAX_TRANSFERS {
            let Some((index, item)) = pending.pop_front() else {
                break;
            };
            let (fs, rpc, control, progress) =
                (fs.clone(), rpc.clone(), control.clone(), progress.clone());
            workers.spawn(async move {
                run_file(index, item, task.direction, fs, rpc, control, progress).await
            });
        }
        let Some(result) = workers.join_next().await else {
            break;
        };
        match result.map_err(Error::Worker).and_then(|result| result) {
            Ok(was_skipped) => skipped += usize::from(was_skipped),
            Err(error) => {
                control.set_state(RunState::Cancelled);
                while workers.join_next().await.is_some() {}
                return Err(error);
            }
        }
    }
    Ok(Summary {
        files: file_count,
        skipped,
    })
}

async fn run_file(
    index: usize,
    mut item: FileItem,
    direction: Direction,
    fs: Arc<SafeFs>,
    rpc: RpcClient,
    control: Arc<TaskControl>,
    progress: Arc<Progress>,
) -> Result<bool> {
    loop {
        control.wait_running().await?;
        match rpc.wait_online(&control).await {
            Ok(()) => {}
            Err(Error::Paused) => continue,
            Err(error) => return Err(error),
        }
        let result = match direction {
            Direction::Upload => upload(index, &mut item, &fs, &rpc, &control, &progress).await,
            Direction::Download => download(index, &mut item, &fs, &rpc, &control, &progress).await,
        };
        match result {
            Err(Error::Paused | Error::Disconnected) => continue,
            other => return other,
        }
    }
}

async fn source_at(
    fs: &Arc<SafeFs>,
    path: &str,
    offset: u64,
    control: &TaskControl,
) -> Result<ReadSource> {
    let (fs, path) = (fs.clone(), path.to_owned());
    control
        .guard(blocking(move || ReadSource::open(&fs, &path, offset)))
        .await
}

async fn probe_remote(
    rpc: &RpcClient,
    path: &str,
    size: u64,
    checksum: &[u8],
    control: &TaskControl,
) -> Result<bool> {
    match remote_stat(rpc, path, control).await {
        Ok(entry) if entry.kind == proto::FileKind::Regular as i32 && entry.size == size => {}
        Ok(_) => return Ok(false),
        Err(error) if error.code() == proto::FileErrorCode::NotFound => return Ok(false),
        Err(error) => return Err(error),
    }
    let mut request = control
        .guard(rpc.request(|id| {
            Payload::OpenRead(proto::OpenRead {
                request_id: id,
                path: path.into(),
                offset: size,
                prefix_checksum: checksum.to_vec(),
                ..Default::default()
            })
        }))
        .await?;
    match request.recv(control).await {
        Err(error) if error.code() == proto::FileErrorCode::ChecksumMismatch => return Ok(false),
        Ok(Payload::FileAck(ack))
            if !ack.skipped
                && ack.offset == size
                && ack.total_size == size
                && ack.prefix_checksum == checksum => {}
        Err(error) => return Err(error),
        _ => return Err(Error::Protocol),
    }
    match request.recv(control).await? {
        Payload::FileDone(done) if valid_done(&done, checksum) => {
            control.guard(request.send(Payload::FileDone(done))).await?;
            request.finish();
            Ok(true)
        }
        _ => Err(Error::Protocol),
    }
}

fn valid_done(done: &proto::FileDone, checksum: &[u8]) -> bool {
    done.algorithm == proto::ChecksumAlgorithm::Blake3 as i32
        && done.checksum.len() == 32
        && done.checksum == checksum
}

async fn checksum_failure<T>(request: &mut Request, control: &TaskControl) -> Result<T> {
    let notified = control
        .guard(request.send(Payload::FileError(proto::FileError {
            request_id: request.id,
            code: proto::FileErrorCode::ChecksumMismatch as i32,
        })))
        .await;
    if notified.is_ok() {
        request.finish();
    }
    reject(proto::FileErrorCode::ChecksumMismatch)
}

async fn upload(
    index: usize,
    item: &mut FileItem,
    fs: &Arc<SafeFs>,
    rpc: &RpcClient,
    control: &TaskControl,
    progress: &Progress,
) -> Result<bool> {
    let mut source = source_at(fs, &item.source, 0, control).await?;
    if source.total != item.size {
        return reject(proto::FileErrorCode::InvalidOffset);
    }
    if item.attempted {
        source = blocking(move || {
            source.hasher = prefix(&mut source.file, source.total)?;
            source.offset = source.total;
            Ok(source)
        })
        .await?;
        if probe_remote(
            rpc,
            &item.destination,
            item.size,
            source.hasher.finalize().as_bytes(),
            control,
        )
        .await?
        {
            progress.update(index, item.size, 0, &item.source);
            return Ok(false);
        }
    }
    item.attempted = true;
    let mut selected_policy = item.policy;
    let mut request = control
        .guard(rpc.request(|id| {
            Payload::OpenWrite(proto::OpenWrite {
                request_id: id,
                path: item.destination.clone(),
                total_size: item.size,
                resume_offset: 0,
                conflict_policy: item.policy as i32,
            })
        }))
        .await?;
    let ack = loop {
        match request.recv(control).await? {
            Payload::FileConflict(conflict) if conflict.path == item.destination => {
                let conflict_id = request.id;
                let policy = tokio::select! {
                    biased;
                    response = request.recv(control) => match response? {
                        Payload::FileAck(ack) => break ack,
                        _ => return Err(Error::Protocol),
                    },
                    policy = control.ask(progress.task, conflict_id, conflict.path, &progress.events) => policy?,
                };
                selected_policy = policy;
                control
                    .guard(request.send(Payload::FileConflictResolution(
                        proto::FileConflictResolution {
                            request_id: request.id,
                            policy: policy as i32,
                            apply_to_all: false,
                        },
                    )))
                    .await?;
            }
            Payload::FileAck(ack) => break ack,
            _ => return Err(Error::Protocol),
        }
    };
    if ack.skipped {
        request.finish();
        progress.update(index, item.size, 0, &item.source);
        return Ok(true);
    }
    if normalize(&ack.path)? != ack.path
        || ack.total_size != item.size
        || ack.offset > item.size
        || ack.prefix_checksum.len() != 32
        || ack.path.rsplit_once('/').map(|(p, _)| p)
            != item.destination.rsplit_once('/').map(|(p, _)| p)
    {
        return Err(Error::Protocol);
    }
    item.policy = if selected_policy == proto::ConflictPolicy::Ask {
        if item.destination == ack.path {
            proto::ConflictPolicy::Overwrite
        } else {
            proto::ConflictPolicy::Rename
        }
    } else {
        selected_policy
    };
    item.destination = ack.path;
    source = blocking(move || {
        source.hasher = prefix(&mut source.file, ack.offset)?;
        source.offset = ack.offset;
        Ok(source)
    })
    .await?;
    if source.hasher.finalize().as_bytes() != ack.prefix_checksum.as_slice() {
        return checksum_failure(&mut request, control).await;
    }
    progress.update(index, source.offset, 0, &item.source);
    while source.offset < source.total {
        control.check()?;
        let offset = source.offset;
        let (next, data) = blocking(move || {
            let data = source.chunk()?;
            Ok((source, data))
        })
        .await?;
        source = next;
        let size = data.len() as u64;
        control
            .guard(request.send(Payload::FileChunk(proto::FileChunk {
                request_id: request.id,
                offset,
                data,
            })))
            .await?;
        progress.update(index, source.offset, size, &item.source);
    }
    let done = proto::FileDone {
        request_id: request.id,
        algorithm: proto::ChecksumAlgorithm::Blake3 as i32,
        checksum: source.hasher.finalize().as_bytes().to_vec(),
    };
    control
        .guard(request.send(Payload::FileDone(done.clone())))
        .await?;
    match request.recv(control).await? {
        Payload::FileDone(response) if response == done => {
            request.finish();
            Ok(false)
        }
        _ => Err(Error::Protocol),
    }
}

async fn download(
    index: usize,
    item: &mut FileItem,
    fs: &Arc<SafeFs>,
    rpc: &RpcClient,
    control: &TaskControl,
    progress: &Progress,
) -> Result<bool> {
    if item.attempted {
        match source_at(fs, &item.destination, item.size, control).await {
            Ok(source) if source.total == item.size => {
                if probe_remote(
                    rpc,
                    &item.source,
                    item.size,
                    source.hasher.finalize().as_bytes(),
                    control,
                )
                .await?
                {
                    progress.update(index, item.size, 0, &item.source);
                    return Ok(false);
                }
            }
            Err(error)
                if error.code() == proto::FileErrorCode::NotFound
                    || error.code() == proto::FileErrorCode::InvalidOffset => {}
            Ok(_) => {}
            Err(error) => return Err(error),
        }
    }
    let mut policy = item.policy;
    let target = loop {
        let (fs, path, size) = (fs.clone(), item.destination.clone(), item.size);
        match blocking(move || WriteTarget::prepare(&fs, &path, size, 0, policy)).await? {
            WritePreparation::Skipped(_) => {
                progress.update(index, item.size, 0, &item.source);
                return Ok(true);
            }
            WritePreparation::Ready(target) => break target,
            WritePreparation::Conflict => {
                let conflict = control.next_conflict.fetch_add(2, Ordering::Relaxed);
                policy = control
                    .ask(
                        progress.task,
                        conflict,
                        item.destination.clone(),
                        &progress.events,
                    )
                    .await?;
            }
        }
    };
    item.destination = target.path.clone();
    item.policy = policy;
    item.attempted = true;
    let checksum = target.hasher.finalize().as_bytes().to_vec();
    let mut request = control
        .guard(rpc.request(|id| {
            Payload::OpenRead(proto::OpenRead {
                request_id: id,
                path: item.source.clone(),
                offset: target.offset,
                prefix_checksum: checksum.clone(),
                ..Default::default()
            })
        }))
        .await?;
    match request.recv(control).await? {
        Payload::FileAck(ack)
            if !ack.skipped
                && ack.offset == target.offset
                && ack.total_size == item.size
                && ack.prefix_checksum == checksum => {}
        _ => return Err(Error::Protocol),
    }
    progress.update(index, target.offset, 0, &item.source);
    let mut target = target;
    loop {
        match request.recv(control).await? {
            Payload::FileChunk(chunk) => {
                let size = chunk.data.len() as u64;
                target = blocking(move || {
                    target.chunk(chunk.offset, &chunk.data)?;
                    Ok(target)
                })
                .await?;
                progress.update(index, target.offset, size, &item.source);
            }
            Payload::FileDone(done) => {
                if !valid_done(&done, target.hasher.finalize().as_bytes()) {
                    return checksum_failure(&mut request, control).await;
                }
                blocking({
                    let checksum = done.checksum.clone();
                    move || target.finish(&checksum)
                })
                .await?;
                control.guard(request.send(Payload::FileDone(done))).await?;
                request.finish();
                return Ok(false);
            }
            _ => return Err(Error::Protocol),
        }
    }
}
