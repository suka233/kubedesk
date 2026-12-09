use std::{
    collections::{BTreeMap, VecDeque},
    path::PathBuf,
};

use kd_proto::v1::{self as proto, session_message::Payload};
use tokio::sync::{broadcast, mpsc, watch};

use crate::{
    DIRECTORY_PAGE_SIZE, Error, MAX_TRANSFERS, MessageChannel, Result,
    error::reject,
    filesystem::{ReadSource, SafeFs, WritePreparation, WriteTarget, entry, normalize},
};

/// Filesystem authorization supplied by the session layer.
#[derive(Debug, Default)]
pub struct ServiceOptions {
    /// Restrict every operation to this directory. None exposes virtual roots.
    pub root: Option<PathBuf>,
    /// File access starts denied unless explicitly enabled.
    pub allow_file_access: bool,
}

/// A decision requested from the receiving device's local UI.
#[derive(Clone, Debug)]
pub enum ServiceEvent {
    /// An ASK upload awaits a concrete conflict policy.
    Conflict { request_id: u64, path: String },
}

/// Permission and local conflict controls for a running service.
#[derive(Clone)]
pub struct ServiceHandle {
    allowed: watch::Sender<(bool, bool)>,
    commands: mpsc::Sender<proto::FileConflictResolution>,
    events: broadcast::Sender<ServiceEvent>,
}

impl ServiceHandle {
    /// Grants or revokes access, closing active transfers on revocation.
    pub fn set_allowed(&self, allowed: bool) {
        self.set_permissions(allowed, allowed);
    }

    /// Sets independently authorized read and write access; revoked operations stop.
    pub fn set_permissions(&self, read: bool, write: bool) {
        self.allowed.send_replace((read, write));
    }

    /// Subscribes to local conflict prompts.
    pub fn subscribe(&self) -> broadcast::Receiver<ServiceEvent> {
        self.events.subscribe()
    }

    /// Resolves an ASK prompt locally; only Overwrite, Skip and Rename are valid.
    pub async fn resolve_conflict(
        &self,
        request_id: u64,
        policy: proto::ConflictPolicy,
        apply_to_all: bool,
    ) -> Result<()> {
        if !concrete(policy) {
            return reject(proto::FileErrorCode::InvalidRequest);
        }
        self.commands
            .send(proto::FileConflictResolution {
                request_id,
                policy: policy as i32,
                apply_to_all,
            })
            .await
            .map_err(|_| Error::Disconnected)
    }
}

/// Device-side file service. Dropping its channel closes handles and retains partials.
pub struct FileService {
    state: State,
    handle: ServiceHandle,
    commands: mpsc::Receiver<proto::FileConflictResolution>,
    allowed: watch::Receiver<(bool, bool)>,
}

impl FileService {
    /// Opens the authorized root directories without selecting a transport.
    pub fn new(options: ServiceOptions) -> Result<Self> {
        let (allowed_tx, allowed) =
            watch::channel((options.allow_file_access, options.allow_file_access));
        let (commands_tx, commands) = mpsc::channel(16);
        let (events, _) = broadcast::channel(64);
        let state = State {
            fs: SafeFs::new(options.root.as_deref())?,
            allowed: (options.allow_file_access, options.allow_file_access),
            last_id: 0,
            operations: BTreeMap::new(),
            ready: VecDeque::new(),
            outgoing: VecDeque::new(),
            policy: None,
            events: events.clone(),
        };
        Ok(Self {
            state,
            handle: ServiceHandle {
                allowed: allowed_tx,
                commands: commands_tx,
                events,
            },
            commands,
            allowed,
        })
    }

    /// Returns controls that remain usable while the service runs.
    pub fn handle(&self) -> ServiceHandle {
        self.handle.clone()
    }

    /// Serves one reliable file channel. Filesystem work runs on blocking workers.
    pub async fn run(self, mut channel: MessageChannel) -> Result<()> {
        let Self {
            mut state,
            handle: _handle,
            mut commands,
            mut allowed,
        } = self;
        loop {
            let permission = *allowed.borrow_and_update();
            if permission != state.allowed {
                state.permission(permission);
            }
            if state.outgoing.is_empty() && !state.ready.is_empty() {
                state = tokio::task::spawn_blocking(move || {
                    state.generate();
                    state
                })
                .await?;
                continue;
            }
            tokio::select! {
                biased;
                _ = allowed.changed() => {}
                Some(decision) = commands.recv() => {
                    state = tokio::task::spawn_blocking(move || {
                        state.receive(Payload::FileConflictResolution(decision)); state
                    }).await?;
                }
                message = channel.incoming.recv(), if state.outgoing.len() < 16 => {
                    let Some(message) = message else { return Ok(()); };
                    let Some(payload) = message.payload else { return Err(Error::Protocol); };
                    if request_id(&payload).is_none() { return Err(Error::Protocol); }
                    state = tokio::task::spawn_blocking(move || {
                        state.receive(payload);
                        state
                    }).await?;
                }
                permit = channel.outgoing.reserve(), if !state.outgoing.is_empty() => {
                    let permit = permit.map_err(|_| Error::Disconnected)?;
                    if let Some(payload) = state.outgoing.pop_front() {
                        permit.send(proto::SessionMessage { payload: Some(payload) });
                    }
                }
            }
        }
    }
}

enum Operation {
    Listing(Box<cap_std::fs::ReadDir>),
    Read { source: ReadSource, done: bool },
    Write(WriteTarget),
    Conflict(proto::OpenWrite),
}

struct State {
    fs: SafeFs,
    allowed: (bool, bool),
    last_id: u64,
    operations: BTreeMap<u64, Operation>,
    ready: VecDeque<u64>,
    outgoing: VecDeque<Payload>,
    policy: Option<proto::ConflictPolicy>,
    events: broadcast::Sender<ServiceEvent>,
}

pub(crate) fn concrete(policy: proto::ConflictPolicy) -> bool {
    matches!(
        policy,
        proto::ConflictPolicy::Overwrite
            | proto::ConflictPolicy::Skip
            | proto::ConflictPolicy::Rename
    )
}

pub(crate) fn request_id(payload: &Payload) -> Option<u64> {
    Some(match payload {
        Payload::ListDir(v) => v.request_id,
        Payload::DirListing(v) => v.request_id,
        Payload::Stat(v) => v.request_id,
        Payload::StatResult(v) => v.request_id,
        Payload::OpenRead(v) => v.request_id,
        Payload::OpenWrite(v) => v.request_id,
        Payload::FileAck(v) => v.request_id,
        Payload::FileChunk(v) => v.request_id,
        Payload::FileDone(v) => v.request_id,
        Payload::Mkdir(v) => v.request_id,
        Payload::Remove(v) => v.request_id,
        Payload::Rename(v) => v.request_id,
        Payload::FileError(v) => v.request_id,
        Payload::FileConflict(v) => v.request_id,
        Payload::FileConflictResolution(v) => v.request_id,
        _ => return None,
    })
}

fn new_request(payload: &Payload) -> bool {
    matches!(
        payload,
        Payload::ListDir(_)
            | Payload::Stat(_)
            | Payload::OpenRead(_)
            | Payload::OpenWrite(_)
            | Payload::Mkdir(_)
            | Payload::Remove(_)
            | Payload::Rename(_)
    )
}

impl State {
    fn error(&mut self, id: u64, code: proto::FileErrorCode) {
        self.operations.remove(&id);
        self.ready.retain(|value| *value != id);
        self.outgoing
            .retain(|message| request_id(message) != Some(id));
        self.outgoing
            .push_back(Payload::FileError(proto::FileError {
                request_id: id,
                code: code as i32,
            }));
    }

    fn permission(&mut self, allowed: (bool, bool)) {
        self.allowed = allowed;
        let ids: Vec<_> = self
            .operations
            .iter()
            .filter_map(|(id, operation)| {
                let permitted = match operation {
                    Operation::Read { .. } | Operation::Listing(_) => allowed.0,
                    Operation::Write(_) | Operation::Conflict(_) => allowed.1,
                };
                (!permitted).then_some(*id)
            })
            .collect();
        for id in ids {
            self.error(id, proto::FileErrorCode::PermissionDenied);
        }
        if !allowed.1 {
            self.policy = None;
        }
    }

    fn ack(&mut self, id: u64, path: String) {
        self.outgoing.push_back(Payload::FileAck(proto::FileAck {
            request_id: id,
            path,
            ..Default::default()
        }));
    }

    fn receive(&mut self, payload: Payload) {
        let Some(id) = request_id(&payload) else {
            return;
        };
        let permitted = match &payload {
            Payload::ListDir(_) | Payload::Stat(_) | Payload::OpenRead(_) => self.allowed.0,
            Payload::OpenWrite(_)
            | Payload::Mkdir(_)
            | Payload::Remove(_)
            | Payload::Rename(_)
            | Payload::FileChunk(_)
            | Payload::FileConflictResolution(_) => self.allowed.1,
            Payload::FileDone(_) => match self.operations.get(&id) {
                Some(Operation::Read { .. }) => self.allowed.0,
                _ => self.allowed.1,
            },
            Payload::FileError(_) => true,
            _ => false,
        };
        if !permitted {
            self.error(id, proto::FileErrorCode::PermissionDenied);
            return;
        }
        if new_request(&payload) {
            if id == 0 || id % 2 != 0 || id <= self.last_id {
                self.error(id, proto::FileErrorCode::InvalidRequest);
                return;
            }
            self.last_id = id;
        }
        if let Err(error) = self.process(id, payload) {
            tracing::debug!(request_id = id, code = ?error.code(), "file operation failed");
            self.error(id, error.code());
        }
    }

    fn process(&mut self, id: u64, payload: Payload) -> Result<()> {
        use proto::FileErrorCode as Code;
        // A transfer commits the same partial pathname that it opened. Keep
        // this channel from unlinking or replacing that name while it is live.
        if matches!(payload, Payload::Remove(_) | Payload::Rename(_))
            && self
                .operations
                .values()
                .any(|operation| matches!(operation, Operation::Write(_)))
        {
            return reject(Code::Busy);
        }
        match payload {
            Payload::ListDir(request) => {
                let path = normalize(&request.path)?;
                if let Some(entries) = self.fs.virtual_listing(&path) {
                    self.outgoing
                        .push_back(Payload::DirListing(proto::DirListing {
                            request_id: id,
                            entries,
                            complete: true,
                        }));
                } else {
                    if self.operations.len() >= 16 {
                        return reject(Code::Busy);
                    }
                    let entries = self.fs.directory(&path)?.entries()?;
                    self.operations
                        .insert(id, Operation::Listing(Box::new(entries)));
                    self.ready.push_back(id);
                }
            }
            Payload::Stat(request) => {
                let entry = self.fs.stat(&request.path)?;
                self.outgoing
                    .push_back(Payload::StatResult(proto::StatResult {
                        request_id: id,
                        entry: Some(entry),
                    }));
            }
            Payload::OpenRead(request) => {
                if request.clipboard_sequence != 0
                    || request.clipboard_file_index != 0
                    || request.app_view_file_id != 0
                {
                    return reject(Code::InvalidRequest);
                }
                self.check_slot()?;
                let source = ReadSource::open(&self.fs, &request.path, request.offset)?;
                let checksum = source.hasher.finalize().as_bytes().to_vec();
                if (request.offset != 0 || !request.prefix_checksum.is_empty())
                    && request.prefix_checksum != checksum
                {
                    return reject(Code::ChecksumMismatch);
                }
                self.outgoing.push_back(Payload::FileAck(proto::FileAck {
                    request_id: id,
                    path: normalize(&request.path)?,
                    offset: source.offset,
                    total_size: source.total,
                    prefix_checksum: checksum,
                    skipped: false,
                }));
                self.operations.insert(
                    id,
                    Operation::Read {
                        source,
                        done: false,
                    },
                );
                self.ready.push_back(id);
            }
            Payload::OpenWrite(request) => {
                self.check_slot()?;
                self.open_write(request)?;
            }
            Payload::FileChunk(chunk) => {
                let Some(Operation::Write(target)) = self.operations.get_mut(&id) else {
                    return reject(Code::InvalidRequest);
                };
                target.chunk(chunk.offset, &chunk.data)?;
            }
            Payload::FileDone(done) => {
                if done.algorithm != proto::ChecksumAlgorithm::Blake3 as i32
                    || done.checksum.len() != 32
                {
                    return reject(Code::ChecksumMismatch);
                }
                match self.operations.remove(&id) {
                    Some(Operation::Write(target)) => {
                        target.finish(&done.checksum)?;
                        self.outgoing.push_back(Payload::FileDone(done));
                    }
                    Some(Operation::Read { source, done: true }) => {
                        if source.hasher.finalize().as_bytes() != done.checksum.as_slice() {
                            return reject(Code::ChecksumMismatch);
                        }
                    }
                    _ => return reject(Code::InvalidRequest),
                }
            }
            Payload::FileError(error) => {
                if error.code == Code::Cancelled as i32 {
                    self.error(id, Code::Cancelled);
                } else {
                    self.operations.remove(&id);
                    self.ready.retain(|value| *value != id);
                    self.outgoing
                        .retain(|message| request_id(message) != Some(id));
                }
            }
            Payload::FileConflictResolution(resolution) => {
                let policy = proto::ConflictPolicy::try_from(resolution.policy)
                    .map_err(|_| Error::Protocol)?;
                if !concrete(policy) {
                    return reject(Code::InvalidRequest);
                }
                // A local and a remote UI may both reply to the same prompt.
                // The first valid decision wins; a late reply cannot cancel it.
                if !matches!(self.operations.get(&id), Some(Operation::Conflict(_))) {
                    return Ok(());
                }
                let ids = if resolution.apply_to_all {
                    self.policy = Some(policy);
                    self.operations
                        .iter()
                        .filter_map(|(id, op)| matches!(op, Operation::Conflict(_)).then_some(*id))
                        .collect()
                } else {
                    vec![id]
                };
                for id in ids {
                    if let Some(Operation::Conflict(mut request)) = self.operations.remove(&id) {
                        request.conflict_policy = policy as i32;
                        if let Err(error) = self.open_write(request) {
                            self.error(id, error.code());
                        }
                    }
                }
            }
            Payload::Mkdir(request) => {
                self.fs.mkdir(&request.path)?;
                self.ack(id, normalize(&request.path)?);
            }
            Payload::Remove(request) => {
                self.fs.remove(&request.path, request.recursive)?;
                self.ack(id, normalize(&request.path)?);
            }
            Payload::Rename(request) => {
                self.fs.rename(&request.from_path, &request.to_path)?;
                self.ack(id, normalize(&request.to_path)?);
            }
            _ => return reject(Code::InvalidRequest),
        }
        Ok(())
    }

    fn check_slot(&self) -> Result<()> {
        if self
            .operations
            .values()
            .filter(|op| !matches!(op, Operation::Listing(_)))
            .count()
            >= MAX_TRANSFERS
        {
            reject(proto::FileErrorCode::Busy)
        } else {
            Ok(())
        }
    }

    fn open_write(&mut self, request: proto::OpenWrite) -> Result<()> {
        let id = request.request_id;
        let mut policy = proto::ConflictPolicy::try_from(request.conflict_policy)
            .map_err(|_| Error::Protocol)?;
        if policy == proto::ConflictPolicy::Ask {
            policy = self.policy.unwrap_or(policy);
        }
        match WriteTarget::prepare(
            &self.fs,
            &request.path,
            request.total_size,
            request.resume_offset,
            policy,
        )? {
            WritePreparation::Ready(target) => {
                self.outgoing.push_back(Payload::FileAck(proto::FileAck {
                    request_id: id,
                    path: target.path.clone(),
                    offset: target.offset,
                    prefix_checksum: target.hasher.finalize().as_bytes().to_vec(),
                    total_size: target.total,
                    skipped: false,
                }));
                self.operations.insert(id, Operation::Write(target));
            }
            WritePreparation::Skipped(path) => {
                self.outgoing.push_back(Payload::FileAck(proto::FileAck {
                    request_id: id,
                    path,
                    skipped: true,
                    ..Default::default()
                }));
            }
            WritePreparation::Conflict => {
                let path = normalize(&request.path)?;
                let _ = self.events.send(ServiceEvent::Conflict {
                    request_id: id,
                    path: path.clone(),
                });
                self.outgoing
                    .push_back(Payload::FileConflict(proto::FileConflict {
                        request_id: id,
                        path,
                    }));
                self.operations.insert(id, Operation::Conflict(request));
            }
        }
        Ok(())
    }

    fn generate(&mut self) {
        let Some(id) = self.ready.pop_front() else {
            return;
        };
        if let Err(error) = self.generate_one(id) {
            self.error(id, error.code());
        }
    }

    fn generate_one(&mut self, id: u64) -> Result<()> {
        match self.operations.get_mut(&id) {
            Some(Operation::Listing(listing)) => {
                let mut entries = Vec::with_capacity(DIRECTORY_PAGE_SIZE);
                let mut complete = false;
                for _ in 0..DIRECTORY_PAGE_SIZE {
                    let Some(item) = listing.next() else {
                        complete = true;
                        break;
                    };
                    let item = item?;
                    let name = item
                        .file_name()
                        .into_string()
                        .map_err(|_| Error::Rejected(proto::FileErrorCode::InvalidPath))?;
                    entries.push(entry(&name, item.metadata()?)?);
                }
                self.outgoing
                    .push_back(Payload::DirListing(proto::DirListing {
                        request_id: id,
                        entries,
                        complete,
                    }));
                if complete {
                    self.operations.remove(&id);
                } else {
                    self.ready.push_back(id);
                }
            }
            Some(Operation::Read { source, done }) if !*done => {
                if source.offset == source.total {
                    self.outgoing.push_back(Payload::FileDone(proto::FileDone {
                        request_id: id,
                        algorithm: proto::ChecksumAlgorithm::Blake3 as i32,
                        checksum: source.hasher.finalize().as_bytes().to_vec(),
                    }));
                    *done = true;
                } else {
                    let offset = source.offset;
                    let data = source.chunk()?;
                    self.outgoing
                        .push_back(Payload::FileChunk(proto::FileChunk {
                            request_id: id,
                            offset,
                            data,
                        }));
                    self.ready.push_back(id);
                }
            }
            _ => {}
        }
        Ok(())
    }
}
