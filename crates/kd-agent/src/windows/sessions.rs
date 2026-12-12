use super::{broker::Broker, process, tray, user};
use crate::proxy;
use kd_core::internal::kd_session::{
    self,
    runtime::{WindowsDesktop, WindowsWorkspace},
};
use kd_core::{
    ApprovalRequest, HostEvent, WindowsSessionCandidate, WindowsSessionConnection as Connection,
    WindowsSessionKind as Kind, WindowsSessionProvider,
};
use std::{
    collections::{HashMap, HashSet},
    io,
    mem::size_of,
    path::PathBuf,
    ptr,
    sync::{Arc, Mutex, Weak, atomic::AtomicBool},
    time::{Duration, Instant},
};
use tokio::sync::broadcast;
use windows_service::service::SessionChangeReason;
use windows_sys::Win32::{
    Foundation::{ERROR_CTX_WINSTATION_NOT_FOUND, ERROR_NO_SUCH_LOGON_SESSION},
    System::RemoteDesktop::*,
};

const FILETIME_UNIX_EPOCH: i64 = 116_444_736_000_000_000;
const RPC_S_INVALID_TAG: i32 = 1733;

#[derive(Clone, Debug, PartialEq, Eq)]
struct Login {
    username: String,
    logon_time: i64,
}

#[derive(Default)]
struct Inventory {
    records: Vec<Record>,
    remote_sessions: HashSet<u32>,
    next_key: u64,
    refreshed: Option<Instant>,
    revision: u64,
}

#[derive(Clone)]
struct Record {
    candidate: WindowsSessionCandidate,
    login: Login,
}

/// A shared view of WTS, with login identities retained across disconnect and reconnect.
#[derive(Default)]
pub(super) struct Catalog(Mutex<Inventory>);

impl Catalog {
    pub fn changed(&self, session: u32, reason: SessionChangeReason) {
        let mut inventory = self.0.lock().expect("session inventory poisoned");
        inventory.refreshed = None;
        inventory.revision += 1;
        match reason {
            SessionChangeReason::RemoteConnect | SessionChangeReason::RemoteDisconnect => {
                inventory.remote_sessions.insert(session);
            }
            SessionChangeReason::ConsoleConnect => {
                inventory.remote_sessions.remove(&session);
            }
            SessionChangeReason::SessionLogon
            | SessionChangeReason::SessionLogoff
            | SessionChangeReason::SessionTerminate => {
                inventory.remote_sessions.remove(&session);
                inventory
                    .records
                    .retain(|record| record.candidate.id != session);
            }
            _ => {}
        }
    }

    pub(super) fn snapshot(&self) -> io::Result<Vec<WindowsSessionCandidate>> {
        self.read(|inventory| {
            inventory
                .records
                .iter()
                .map(|record| record.candidate.clone())
                .collect()
        })
    }

    pub(super) fn console_login(&self, user: &process::UserContext) -> Option<u64> {
        self.read(|inventory| {
            inventory
                .records
                .iter()
                .find(|record| {
                    record.candidate.id == user.session
                        && record.login.logon_time == user.logon_time
                        && kd_session::runtime::windows_console_user(&record.candidate)
                })
                .map(|record| record.candidate.key)
        })
        .ok()
        .flatten()
    }

    fn read<T>(&self, read: impl FnOnce(&Inventory) -> T) -> io::Result<T> {
        let (revision, previous, remote_sessions) = {
            let inventory = self.0.lock().expect("session inventory poisoned");
            if inventory
                .refreshed
                .is_some_and(|time| time.elapsed() < Duration::from_millis(100))
            {
                return Ok(read(&inventory));
            }
            (
                inventory.revision,
                inventory.records.clone(),
                inventory.remote_sessions.clone(),
            )
        };
        let mut records = enumerate(&previous, &remote_sessions)?;
        let mut inventory = self.0.lock().expect("session inventory poisoned");
        if inventory.revision != revision {
            return Err(io::Error::new(
                io::ErrorKind::Interrupted,
                "Windows sessions changed during enumeration",
            ));
        }
        if inventory
            .refreshed
            .is_none_or(|time| time.elapsed() >= Duration::from_millis(100))
        {
            for record in &mut records {
                record.candidate.key = if let Some(previous) =
                    inventory.records.iter().find(|previous| {
                        previous.candidate.id == record.candidate.id
                            && previous.login == record.login
                    }) {
                    previous.candidate.key
                } else {
                    inventory.next_key += 1;
                    inventory.next_key
                };
            }
            inventory.records = records;
            inventory.refreshed = Some(Instant::now());
        }
        Ok(read(&inventory))
    }
}

/// Identifies one logon even if its WTS number is later reused.
#[derive(Clone)]
pub(super) struct Target {
    catalog: Arc<Catalog>,
    pub candidate: WindowsSessionCandidate,
}

impl Target {
    pub fn check(&self) -> io::Result<()> {
        self.active_logon().map(|_| ())
    }

    fn active_logon(&self) -> io::Result<i64> {
        self.catalog
            .read(|inventory| {
                inventory
                    .records
                    .iter()
                    .find(|record| {
                        record.candidate.id == self.candidate.id
                            && record.candidate.key == self.candidate.key
                            && record.candidate.connection() == Connection::Active
                    })
                    .map(|record| record.login.logon_time)
            })?
            .ok_or_else(unavailable)
    }

    pub fn user(&self) -> io::Result<(process::UserContext, process::Token)> {
        let logon_time = self.active_logon()?;
        let logged = process::session_user(self.candidate.id)?;
        self.check()?;
        if logon_time != logged.0.logon_time {
            return Err(unavailable());
        }
        Ok(logged)
    }

    pub fn secure_attention(&self) -> io::Result<()> {
        self.check()?;
        if self.candidate.username.is_empty() {
            // The console can receive SAS before there is a user token.
            if process::active_session() != Some(self.candidate.id) {
                return Err(unavailable());
            }
            return process::secure_attention();
        }
        let (_, token) = self.user()?;
        process::secure_attention_as(&token)
    }
}

fn unavailable() -> io::Error {
    io::Error::new(
        io::ErrorKind::NotConnected,
        "selected Windows session is unavailable",
    )
}

fn unix_ms(time: i64) -> i64 {
    (time - FILETIME_UNIX_EPOCH).div_euclid(10_000)
}

fn read_wide(value: &[u16]) -> String {
    let end = value
        .iter()
        .position(|&unit| unit == 0)
        .unwrap_or(value.len());
    String::from_utf16_lossy(&value[..end])
}

pub(super) fn protocol_type(session: u32) -> io::Result<u16> {
    let mut buffer = ptr::null_mut();
    let mut length = 0;
    // SAFETY: local WTS query returns a buffer owned by the caller.
    process::check(unsafe {
        WTSQuerySessionInformationW(
            ptr::null_mut(),
            session,
            WTSClientProtocolType,
            &mut buffer,
            &mut length,
        )
    })?;
    // SAFETY: the record is a USHORT when the query succeeds with sufficient bytes.
    let protocol = (length as usize >= size_of::<u16>() && !buffer.is_null())
        .then(|| unsafe { buffer.cast::<u16>().read_unaligned() });
    // SAFETY: buffer was returned by WTS.
    unsafe { WTSFreeMemory(buffer.cast()) };
    protocol.ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "invalid WTS protocol type"))
}

fn enumerate(previous: &[Record], remote_sessions: &HashSet<u32>) -> io::Result<Vec<Record>> {
    let console = process::active_session();
    let mut buffer = ptr::null_mut();
    let mut count = 0;
    // SAFETY: the call fills the count and an owned pointer to WTS_SESSION_INFOW records.
    process::check(unsafe {
        WTSEnumerateSessionsW(ptr::null_mut(), 0, 1, &mut buffer, &mut count)
    })
    .inspect_err(|error| tracing::debug!(%error, "WTSEnumerateSessionsW failed"))?;
    let ids = if count == 0 || buffer.is_null() {
        Vec::new()
    } else {
        // SAFETY: WTS owns the returned records until WTSFreeMemory below.
        unsafe { std::slice::from_raw_parts(buffer, count as usize) }
            .iter()
            .filter(|entry| !matches!(entry.SessionId, 0 | u32::MAX) && entry.State != WTSListen)
            .map(|entry| entry.SessionId)
            .collect::<Vec<_>>()
    };
    // SAFETY: no pointers into the array survive this point.
    unsafe { WTSFreeMemory(buffer.cast()) };
    let mut records = Vec::new();
    for id in ids
        .iter()
        .copied()
        .chain(console.filter(|id| !ids.contains(id)))
    {
        let previous = previous.iter().find(|record| record.candidate.id == id);
        let remote = remote_sessions.contains(&id);
        let info = match process::session_info(id) {
            Ok(info) => info,
            Err(error) if error.raw_os_error() == Some(RPC_S_INVALID_TAG) => {
                tracing::debug!(%error, session = id, "WTSSessionInfoEx temporarily unavailable");
                // Enumeration still contains this ID. Keep the known login visible,
                // but require fresh details before granting access to its resources.
                if let Some(previous) = previous {
                    let mut record = previous.clone();
                    record.candidate.connection = Connection::Disconnected as i32;
                    if remote && !record.login.username.is_empty() {
                        record.candidate.kind = Kind::Rdp as i32;
                    }
                    records.push(record);
                }
                continue;
            }
            Err(error)
                if Some(id) != console
                    && error.raw_os_error().is_some_and(|code| {
                        [ERROR_CTX_WINSTATION_NOT_FOUND, ERROR_NO_SUCH_LOGON_SESSION]
                            .contains(&(code as u32))
                    }) =>
            {
                continue;
            }
            Err(error) => return Err(error),
        };
        if info.Level != 1 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "invalid WTS session level",
            ));
        }
        // SAFETY: Level 1 selects the initialized record.
        let info = unsafe { info.Data.WTSInfoExLevel1 };
        if info.SessionId != id {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "invalid WTS session ID",
            ));
        }
        let user = read_wide(&info.UserName);
        let console_session = Some(id) == console;
        if user.is_empty() && !console_session {
            continue;
        }
        let domain = read_wide(&info.DomainName);
        let username = if domain.is_empty() || user.is_empty() {
            user
        } else {
            format!("{domain}\\{user}")
        };
        let connection = if info.SessionState == WTSActive || console_session && username.is_empty()
        {
            Connection::Active
        } else {
            Connection::Disconnected
        };
        let logon_time = if username.is_empty() {
            0
        } else {
            info.LogonTime
        };
        let login = Login {
            username,
            logon_time,
        };
        let station = read_wide(&info.WinStationName);
        let console_attached = console_session && connection == Connection::Active;
        let previous_rdp = previous
            .is_some_and(|record| record.login == login && record.candidate.kind() == Kind::Rdp);
        let rdp = !login.username.is_empty()
            && (remote
                || (!console_attached
                    && (previous_rdp
                        || station.to_ascii_uppercase().starts_with("RDP-")
                        || protocol_type(id).ok() == Some(2))));
        records.push(Record {
            candidate: WindowsSessionCandidate {
                id,
                kind: if rdp { Kind::Rdp } else { Kind::Console } as i32,
                connection: connection as i32,
                key: 0,
                logon_time_ms: (!login.username.is_empty()).then(|| unix_ms(logon_time)),
                username: login.username.clone(),
            },
            login,
        });
    }
    records.sort_by_key(|record| (Some(record.candidate.id) != console, record.candidate.id));
    Ok(records)
}

pub(super) struct Provider {
    pub catalog: Arc<Catalog>,
    pub stop: Arc<AtomicBool>,
    pub directory: PathBuf,
    console: Arc<Broker>,
    users: Mutex<HashMap<u64, Weak<user::Resources>>>,
}

impl Provider {
    pub fn new(
        catalog: Arc<Catalog>,
        stop: Arc<AtomicBool>,
        directory: PathBuf,
        console: Arc<Broker>,
    ) -> Self {
        Self {
            catalog,
            stop,
            directory,
            console,
            users: Mutex::new(HashMap::new()),
        }
    }

    fn target(&self, candidate: &WindowsSessionCandidate) -> Target {
        Target {
            catalog: self.catalog.clone(),
            candidate: candidate.clone(),
        }
    }

    fn user_resources(&self, target: Target) -> Arc<user::Resources> {
        let mut users = self.users.lock().expect("session resources poisoned");
        users.retain(|_, user| user.strong_count() > 0);
        if let Some(user) = users.get(&target.candidate.key).and_then(Weak::upgrade) {
            return user;
        }
        let key = target.candidate.key;
        let resources = user::Resources::for_session(self.stop.clone(), target, &self.directory);
        users.insert(key, Arc::downgrade(&resources));
        resources.supervise();
        resources
    }
}

#[async_trait::async_trait(?Send)]
impl WindowsSessionProvider for Provider {
    fn supports_multiple_displays(&self) -> bool {
        true
    }

    fn supports_relative_mouse(&self) -> bool {
        // The broker launches this executable with the native Windows injector.
        true
    }

    fn encoder_codecs(&self) -> Option<Vec<kd_core::internal::kd_codec::CodecKind>> {
        self.console.encoder_codecs()
    }

    fn candidates(&self) -> kd_session::Result<Vec<WindowsSessionCandidate>> {
        Ok(self.catalog.snapshot()?)
    }

    async fn confirm(&self, candidate: &WindowsSessionCandidate, request: ApprovalRequest) -> bool {
        let target = self.target(candidate);
        tray::approve_session(&target, request, &self.stop).await
    }

    async fn resources(
        &self,
        candidate: &WindowsSessionCandidate,
        session_id: &str,
        events: broadcast::Sender<HostEvent>,
    ) -> kd_session::Result<WindowsDesktop> {
        let target = self.target(candidate);
        target.check()?;
        let desktop = Broker::for_session(self.stop.clone(), target.clone())?;
        desktop.wait_ready().await?;
        let resources = proxy::resources(desktop.clone(), 1)
            .map_err(|error| kd_session::Error::Remote(error.to_string()))?;
        let local_input =
            (!candidate.username.is_empty()).then(|| proxy::local_activity(desktop.clone()));
        let assistance = proxy::Assistance::new(desktop);
        let user = self.user_resources(target.clone());
        // The same login shares its whiteboard across independent desktop attachments.
        let annotation = (!candidate.username.is_empty() && kd_assist::annotation::supported())
            .then(|| user.annotation());
        let workspace = user
            .workspace_for_session(session_id.to_owned(), events)
            .await
            .map(|workspace| WindowsWorkspace {
                desktop: workspace.desktop,
                capture: workspace.window_capture,
                screenshot: workspace.screenshot,
                available: workspace.available,
            });
        target.check()?;
        Ok(WindowsDesktop {
            local_input,
            resources,
            user,
            annotation,
            audio: assistance.clone(),
            system: assistance,
            workspace,
        })
    }
}
