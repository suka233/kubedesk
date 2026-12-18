//! Supervised resources in one interactive user's security context.

use super::{
    pipe,
    process::{self, UserContext},
    sessions::Target,
};
use crate::{
    user_resources::{BoundResources, RemoteClipboard, Server},
    user_rpc::{self, Endpoint, Operation},
    user_workspace::{self, Operation as Workspace},
};
use kd_assist::annotation::{Overlay, Update};
use kd_core::internal::{
    ProxiedWorkspace, WorkspaceProvider, journal,
    kd_session::{
        self,
        runtime::{ClipboardFactory, FeatureAvailability, FeatureLease},
    },
    workspace_operations,
};
use std::{
    fs, io,
    path::{Path, PathBuf},
    sync::{
        Arc, Mutex as StdMutex, Weak,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    time::Duration,
};
use tokio::sync::{Mutex, watch};

pub(super) const WORKSPACE_LOGONS: &str = "workspace-logons";

#[derive(Clone)]
struct Worker {
    context: UserContext,
    epoch: u64,
    peer: Arc<Endpoint>,
    server: Arc<Server>,
    available: watch::Receiver<bool>,
    workspace: watch::Receiver<bool>,
    kvm_clipboard: Arc<StdMutex<Option<Arc<dyn kd_clipboard::Clipboard>>>>,
}
/// Selects and supervises resources for an interactive login.
pub struct Resources {
    stop: Arc<AtomicBool>,
    epoch: Arc<AtomicU64>,
    target: Option<Target>,
    worker: Mutex<Option<Worker>>,
    annotation_peer: StdMutex<Weak<Endpoint>>,
    journals: PathBuf,
}

impl Drop for Resources {
    fn drop(&mut self) {
        if let Some(worker) = self.worker.get_mut().take() {
            worker.peer.close();
        }
    }
}
impl Resources {
    /// Shares the service stop flag and session-change generation.
    pub fn new(stop: Arc<AtomicBool>, epoch: Arc<AtomicU64>, directory: &Path) -> Arc<Self> {
        Self::with_target(stop, epoch, None, directory)
    }

    pub(super) fn for_session(
        stop: Arc<AtomicBool>,
        target: Target,
        directory: &Path,
    ) -> Arc<Self> {
        Self::with_target(
            stop,
            Arc::new(AtomicU64::new(target.candidate.key)),
            Some(target),
            directory,
        )
    }

    fn with_target(
        stop: Arc<AtomicBool>,
        epoch: Arc<AtomicU64>,
        target: Option<Target>,
        directory: &Path,
    ) -> Arc<Self> {
        Arc::new(Self {
            stop,
            epoch,
            target,
            worker: Mutex::new(None),
            annotation_peer: StdMutex::default(),
            journals: directory.join(WORKSPACE_LOGONS),
        })
    }

    /// Reopens a crashed helper and retries journal recovery without a remote session.
    pub fn supervise(self: &Arc<Self>) -> tokio::task::JoinHandle<()> {
        let weak = Arc::downgrade(self);
        tokio::spawn(async move {
            while let Some(resources) = weak.upgrade() {
                if resources.stop.load(Ordering::Acquire) {
                    break;
                }
                resources.prune_journals();
                let _ = resources.worker().await;
                drop(resources);
                tokio::time::sleep(Duration::from_secs(1)).await;
            }
        })
    }

    fn prune_journals(&self) {
        let Ok(entries) = fs::read_dir(&self.journals) else {
            return;
        };
        for entry in entries.flatten() {
            let name = entry.file_name();
            let Some((session, logon)) = name.to_str().and_then(|name| name.split_once('-')) else {
                continue;
            };
            let (Ok(session), Ok(logon)) = (session.parse(), logon.parse()) else {
                continue;
            };
            if process::workspace_logon_exists(session, logon) == Some(false)
                && entry.file_type().is_ok_and(|kind| kind.is_dir())
                && let Err(error) = fs::remove_dir_all(entry.path())
            {
                tracing::debug!(%error, "could not prune the ended workspace login");
            }
        }
    }

    fn context(&self) -> io::Result<(UserContext, u64)> {
        if self.stop.load(Ordering::Acquire) {
            return Err(user_rpc::unavailable());
        }
        let epoch = self.epoch.load(Ordering::Acquire);
        let context = current_user(self.target.as_ref()).map_err(|_| user_rpc::unavailable())?;
        if self.epoch.load(Ordering::Acquire) != epoch {
            return Err(user_rpc::unavailable());
        }
        Ok((context, epoch))
    }
    async fn worker(&self) -> io::Result<Worker> {
        let mut worker = self.worker.lock().await;
        let (context, epoch) = self.context()?;
        if let Some(current) = worker.as_ref() {
            if current.context == context && current.epoch == epoch && current.peer.running() {
                return Ok(current.clone());
            }
            current.peer.close();
        }
        *worker = None;
        let connection = if let Some(target) = &self.target {
            let (checked, token) = target.user()?;
            if checked != context {
                return Err(user_rpc::unavailable());
            }
            pipe::launch_as(
                process::ChildKind::UserWorker,
                context.session,
                epoch,
                token,
            )
            .await?
        } else {
            pipe::launch_user(context.session, epoch).await?
        };
        if self.context()? != (context.clone(), epoch) {
            return Err(user_rpc::unavailable());
        }
        let journal = self
            .journals
            .join(format!("{}-{}", context.session, context.logon_time));
        let server = Server::with_workspace_journal(
            journal::Journal::new(journal),
            context.session,
            connection.child.pid,
        );
        let peer = Endpoint::start(connection.pipe, server.clone());
        tracing::info!(
            session = context.session,
            pid = connection.child.pid,
            "login user worker ready"
        );
        let running = Arc::downgrade(&peer);
        let stop = self.stop.clone();
        let generation = self.epoch.clone();
        let target = self.target.clone();
        let expected = context.clone();
        let (available, lease) = watch::channel(true);
        let (workspace, workspace_lease) = watch::channel(false);
        let ready = running.clone();
        tokio::spawn(async move {
            loop {
                let Some(peer) = ready.upgrade().filter(|peer| peer.running()) else {
                    break;
                };
                let current = workspace_ready(&peer, Duration::from_secs(2)).await;
                workspace.send_if_modified(|value| {
                    let changed = *value != current;
                    *value = current;
                    if changed {
                        tracing::debug!(available = current, "login user workspace availability");
                    }
                    changed
                });
                tokio::time::sleep(Duration::from_millis(200)).await;
            }
            workspace.send_replace(false);
        });
        tokio::spawn(async move {
            let _child = connection.child;
            loop {
                tokio::time::sleep(Duration::from_millis(100)).await;
                let Some(peer) = running.upgrade() else {
                    break;
                };
                if !peer.running() {
                    break;
                }
                if stop.load(Ordering::Acquire)
                    || generation.load(Ordering::Acquire) != epoch
                    || current_user(target.as_ref()).ok().as_ref() != Some(&expected)
                {
                    peer.close();
                    break;
                }
            }
            available.send_replace(false);
            // Dropping the job terminates shells, descendants and blocked native callbacks.
        });
        *worker = Some(Worker {
            context,
            epoch,
            peer: peer.clone(),
            server,
            available: lease,
            workspace: workspace_lease,
            kvm_clipboard: Default::default(),
        });
        *self
            .annotation_peer
            .lock()
            .expect("annotation peer poisoned") = Arc::downgrade(&peer);
        Ok(worker.as_ref().expect("installed worker").clone())
    }

    pub(super) async fn workspace_for_session(
        &self,
        session: String,
        events: tokio::sync::broadcast::Sender<kd_core::HostEvent>,
    ) -> Option<ProxiedWorkspace> {
        let worker = self.worker().await.ok()?;
        Some(proxied_workspace(worker, session, events))
    }

    pub(super) fn annotation(self: &Arc<Self>) -> Arc<dyn Overlay> {
        Arc::new(AnnotationProxy {
            resources: self.clone(),
        })
    }

    /// Pins the clipboard to the same console login as the input sharing helper.
    pub(super) fn kvm_clipboard(self: &Arc<Self>, login: (u32, u64)) -> ClipboardFactory {
        let worker = self
            .worker
            .try_lock()
            .ok()
            .and_then(|worker| worker.clone())
            .filter(|worker| (worker.context.session, worker.epoch) == login);
        let resources = self.clone();
        Arc::new(move || {
            let worker = worker.as_ref().ok_or_else(user_rpc::unavailable)?;
            if !*worker.available.borrow()
                || !worker.peer.running()
                || resources.context()? != (worker.context.clone(), worker.epoch)
            {
                return Err(user_rpc::unavailable());
            }
            let mut clipboard = worker
                .kvm_clipboard
                .lock()
                .expect("input sharing clipboard poisoned");
            if let Some(clipboard) = &*clipboard {
                return Ok(clipboard.clone());
            }
            let opened = RemoteClipboard::open_sharing(worker.peer.clone(), worker.server.clone())?;
            *clipboard = Some(opened.clone());
            Ok(opened)
        })
    }
}

struct AnnotationProxy {
    resources: Arc<Resources>,
}

impl Overlay for AnnotationProxy {
    fn apply(&self, update: Update) -> kd_assist::Result<()> {
        let cleanup = matches!(&update, Update::Clear | Update::Remove { .. });
        if !cleanup && let Some(target) = &self.resources.target {
            target.check().map_err(|_| user_rpc::unavailable())?;
        }
        // Only use an existing worker. Its async launch may be waiting on the host thread.
        let peer = self
            .resources
            .annotation_peer
            .lock()
            .expect("annotation peer poisoned")
            .upgrade();
        let Some(peer) = peer else {
            return if cleanup {
                Ok(())
            } else {
                Err(user_rpc::unavailable().into())
            };
        };
        match peer.annotation(update) {
            Ok(()) => Ok(()),
            Err(error) if cleanup && error.kind() == io::ErrorKind::NotConnected => Ok(()),
            Err(error) => Err(error.into()),
        }
    }
}

fn current_user(target: Option<&Target>) -> io::Result<UserContext> {
    match target {
        Some(target) => target.user().map(|(context, _)| context),
        None => process::active_user(),
    }
}

async fn workspace_ready(peer: &Endpoint, timeout: Duration) -> bool {
    tokio::time::timeout(
        timeout,
        peer.call(Operation::Workspace(Workspace::Ready), Vec::new()),
    )
    .await
    .is_ok_and(|result| result.is_ok_and(|bytes| user_rpc::decode(&bytes).unwrap_or(false)))
}

#[async_trait::async_trait]
impl WorkspaceProvider for Resources {
    async fn acquire(
        &self,
        session: String,
        events: tokio::sync::broadcast::Sender<kd_core::HostEvent>,
    ) -> Option<ProxiedWorkspace> {
        let worker = self.worker.try_lock().ok()?.as_ref()?.clone();
        let expected = (worker.context.clone(), worker.epoch);
        if !*worker.workspace.borrow()
            || self.context().ok()? != expected
            || !workspace_ready(&worker.peer, Duration::from_millis(400)).await
            || self.context().ok()? != expected
        {
            return None;
        }
        Some(proxied_workspace(worker, session, events))
    }
}

fn proxied_workspace(
    worker: Worker,
    session: String,
    events: tokio::sync::broadcast::Sender<kd_core::HostEvent>,
) -> ProxiedWorkspace {
    let lease = Arc::new(user_workspace::Lease::new(worker.peer));
    let capture = lease.clone();
    ProxiedWorkspace {
        operations: workspace_operations(),
        desktop: Box::new(user_workspace::DesktopProxy {
            lease: lease.clone(),
            session,
            events,
            adjusted: None,
        }),
        window_capture: Arc::new(move || {
            Ok(Box::new(user_workspace::WindowProxy::new(capture.clone())))
        }),
        screenshot: lease,
        available: worker.workspace,
    }
}

#[async_trait::async_trait]
impl FeatureAvailability for Resources {
    async fn acquire(&self) -> kd_session::Result<FeatureLease> {
        let worker = self
            .worker()
            .await
            .map_err(|_| kd_session::Error::Unavailable)?;
        if self.context().ok() != Some((worker.context.clone(), worker.epoch)) {
            return Err(kd_session::Error::Unavailable);
        }
        let peer = worker.peer;
        let server = worker.server;
        let bound = Arc::new(BoundResources { peer: peer.clone() });
        Ok(FeatureLease {
            available: worker.available,
            files: bound.clone(),
            voice: Some(bound.clone()),
            camera: Some(bound.clone()),
            terminal: bound,
            clipboard: Arc::new(move || RemoteClipboard::open(peer.clone(), server.clone())),
        })
    }
}

/// Runs only after the parent pipe and the login-user identity have been checked.
pub fn run(name: String, parent: u32) -> anyhow::Result<()> {
    let token = process::Token::current()?;
    anyhow::ensure!(
        !token.is_system()? && process::session_connected(token.session()?),
        "user worker requires an active interactive user's token"
    );
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()?;
    runtime.block_on(async {
        let pipe = pipe::connect(&name, parent).await?;
        let peer = Endpoint::start(pipe, Server::new(true));
        peer.closed().await;
        Ok(())
    })
}
