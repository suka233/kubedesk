//! Local Windows control and public status pipes, with independent peer validation.

use super::{
    process::{self, ConsoleLogin, Token},
    sessions::Catalog,
    updates::{Activity, InstallRequest, Installer},
    wide,
};
use crate::{
    config::Names,
    control::{Panel, PanelPeer},
    control_client::WindowsServiceAccess,
    control_protocol::{
        self as wire, ClientMessage, ConsoleAccount, Failure, WindowsHostStatus, WindowsPanelAccess,
    },
};
use std::{
    fs::{File, OpenOptions},
    future::Future,
    io,
    mem::size_of,
    os::windows::{
        fs::OpenOptionsExt,
        io::{AsHandle, AsRawHandle, IntoRawHandle, OwnedHandle},
    },
    ptr,
    rc::Rc,
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    time::Duration,
};
use tokio::{
    net::windows::named_pipe::{ClientOptions, NamedPipeClient, NamedPipeServer, ServerOptions},
    task::JoinSet,
};
use windows_sys::Win32::{
    Foundation::{HANDLE, LocalFree, WAIT_TIMEOUT},
    Security::{
        Authorization::{ConvertStringSecurityDescriptorToSecurityDescriptorW, SDDL_REVISION_1},
        SECURITY_ATTRIBUTES,
    },
    Storage::FileSystem::{
        FILE_FLAG_OVERLAPPED, FILE_GENERIC_READ, FILE_WRITE_DATA, SECURITY_IDENTIFICATION,
    },
    System::{
        Pipes::{
            GetNamedPipeClientProcessId, GetNamedPipeClientSessionId, GetNamedPipeServerProcessId,
        },
        RemoteDesktop::ProcessIdToSessionId,
        Threading::{GetCurrentProcessId, GetProcessId, WaitForSingleObject},
    },
};

const MAX_INSTANCES: usize = 32;
const CONTROL_RIGHTS: u32 = FILE_GENERIC_READ | FILE_WRITE_DATA;
const STATUS_TIMEOUT: Duration = Duration::from_secs(1);

fn name(suffix: &str) -> String {
    format!(
        r"\\.\pipe\{}.{suffix}",
        kd_core::build_config().application_id
    )
}

fn create(name: &str, sid: &str, read_only: bool, first: bool) -> io::Result<NamedPipeServer> {
    // Generic write would also grant the right to create a server instance.
    let rights = if read_only {
        FILE_GENERIC_READ
    } else {
        CONTROL_RIGHTS
    };
    let sddl = wide(&format!("D:P(A;;GA;;;SY)(A;;0x{rights:x};;;{sid})"));
    let mut descriptor = ptr::null_mut();
    // SAFETY: fixed SDDL syntax and an OS-supplied SID; descriptor is released below.
    process::check(unsafe {
        ConvertStringSecurityDescriptorToSecurityDescriptorW(
            sddl.as_ptr(),
            SDDL_REVISION_1,
            &mut descriptor,
            ptr::null_mut(),
        )
    })?;
    let mut attributes = SECURITY_ATTRIBUTES {
        nLength: size_of::<SECURITY_ATTRIBUTES>() as u32,
        lpSecurityDescriptor: descriptor,
        bInheritHandle: 0,
    };
    // SAFETY: CreateNamedPipe copies this non-inheritable descriptor synchronously.
    let pipe = unsafe {
        ServerOptions::new()
            .access_inbound(!read_only)
            .first_pipe_instance(first)
            .reject_remote_clients(true)
            .max_instances(MAX_INSTANCES)
            .create_with_security_attributes_raw(
                name,
                (&mut attributes as *mut SECURITY_ATTRIBUTES).cast(),
            )
    };
    // SAFETY: the descriptor is no longer borrowed by CreateNamedPipe.
    unsafe {
        LocalFree(descriptor);
    }
    pipe
}

struct Peer {
    process: OwnedHandle,
    sid: String,
    is_administrator: bool,
    session: u32,
}

impl Peer {
    fn query(pipe: &NamedPipeServer) -> io::Result<Self> {
        let mut pid = 0;
        let mut session = 0;
        let handle = pipe.as_raw_handle();
        // SAFETY: the pipe is connected and both outputs are writable.
        process::check(unsafe { GetNamedPipeClientProcessId(handle, &mut pid) })?;
        let process = process::query_process(pid)?;
        // SAFETY: the pipe is still connected and the peer process is pinned.
        process::check(unsafe { GetNamedPipeClientSessionId(handle, &mut session) })?;
        let token = Token::for_process(process.as_handle())?;
        if session == 0 || token.session()? != session || !token.is_interactive()? {
            return Err(io::ErrorKind::PermissionDenied.into());
        }
        Ok(Self {
            process,
            sid: token.sid()?,
            is_administrator: token.is_administrator()?,
            session,
        })
    }

    fn access(&self, console: Option<&ConsoleLogin>) -> WindowsPanelAccess {
        let account = match console {
            Some(ConsoleLogin {
                user: Some(user), ..
            }) => ConsoleAccount::SignedIn(&user.sid),
            Some(_) => ConsoleAccount::Vacant,
            None => ConsoleAccount::Unknown,
        };
        WindowsPanelAccess::for_peer(&self.sid, self.is_administrator, account)
    }

    fn alive(&self) -> bool {
        // SAFETY: query-only wait on the live, owned process handle.
        (unsafe { WaitForSingleObject(self.process.as_raw_handle(), 0) }) == WAIT_TIMEOUT
    }

    // The caller has read from the connected pipe and still owns it.
    unsafe fn matches_pipe(&self, pipe: HANDLE) -> bool {
        // SAFETY: the pipe remains connected and was read by Panel before authorization.
        unsafe { Token::pipe_client(pipe) }.is_ok_and(|token| {
            token.session().is_ok_and(|id| id == self.session)
                && token.sid().is_ok_and(|sid| sid == self.sid)
        })
    }
}

/// Serves privileged panels and a status pipe that only writes public data.
pub(super) async fn serve(
    panel: Rc<Panel>,
    stop: Arc<AtomicBool>,
    epoch: Arc<AtomicU64>,
    catalog: Arc<Catalog>,
    installer: Rc<Installer>,
) {
    tokio::join!(
        serve_control(&panel, &stop, &epoch, &catalog, &installer),
        serve_status(&panel, &stop, &catalog),
    );
}

async fn serve_control(
    panel: &Rc<Panel>,
    stop: &Arc<AtomicBool>,
    epoch: &Arc<AtomicU64>,
    catalog: &Arc<Catalog>,
    installer: &Rc<Installer>,
) {
    let name = name("control");
    while !stop.load(Ordering::Acquire) {
        let result = async {
            let generation = epoch.load(Ordering::Acquire);
            let console = Rc::new(process::console_login()?);
            let sid = console.user.as_ref().map_or("IU", |user| user.sid.as_str());
            let authorized_console = |console: &ConsoleLogin| {
                !stop.load(Ordering::Acquire)
                    && process::console_login().is_ok_and(|current| current == *console)
                    && epoch.load(Ordering::Acquire) == generation
            };
            listen(
                |first| create(&name, sid, false, first),
                || authorized_console(&console),
                |mut pipe| {
                    let (panel, console, catalog, stop, epoch, installer) = (
                        panel.clone(),
                        console.clone(),
                        catalog.clone(),
                        stop.clone(),
                        epoch.clone(),
                        installer.clone(),
                    );
                    async move {
                        let peer = Peer::query(&pipe)?;
                        if peer.access(Some(&console)) != WindowsPanelAccess::Full {
                            return Err(io::ErrorKind::PermissionDenied.into());
                        }
                        let console_login = console
                            .user
                            .as_ref()
                            .and_then(|user| catalog.console_login(user));
                        let handle = pipe.as_raw_handle();
                        // SAFETY: the peer process handle is still owned by this connection.
                        let pid = unsafe { GetProcessId(peer.process.as_raw_handle()) };
                        let session = peer.session;
                        let sid = peer.sid.clone();
                        let display_console = (session == console.session
                            && console.user.as_ref().is_some_and(|user| user.sid == sid))
                        .then_some(session);
                        let authorized = move || {
                            peer.alive()
                                && !stop.load(Ordering::Acquire)
                                && process::console_login().is_ok_and(|current| current == *console)
                                && epoch.load(Ordering::Acquire) == generation
                                // SAFETY: the connected pipe was read before checking the peer.
                                && unsafe { peer.matches_pipe(handle) }
                        };
                        let hello = timed(wire::read(&mut pipe)).await?;
                        if !authorized() {
                            return Err(io::ErrorKind::PermissionDenied.into());
                        }
                        match hello {
                            ClientMessage::UpdateActivity => {
                                timed(wire::write(&mut pipe, &installer.activity())).await
                            }
                            ClientMessage::InstallUpdate(request) => {
                                installer
                                    .serve(&mut pipe, request, pid, &sid, authorized)
                                    .await
                            }
                            hello => {
                                panel
                                    .serve_peer_after_hello(
                                        pipe,
                                        PanelPeer {
                                            session: Some(session),
                                            console_login,
                                            interactive: true,
                                            settings_read_only: false,
                                            near_console: display_console.is_some(),
                                            display_console,
                                        },
                                        authorized,
                                        |_| Ok(()),
                                        hello,
                                    )
                                    .await
                            }
                        }
                    }
                },
            )
            .await
        }
        .await;
        if let Err(error) = result {
            tracing::debug!(%error, "desktop control connection unavailable");
        }
        tokio::time::sleep(Duration::from_millis(200)).await;
    }
}

async fn serve_status(panel: &Rc<Panel>, stop: &AtomicBool, catalog: &Arc<Catalog>) {
    let name = name("host-status");
    while !stop.load(Ordering::Acquire) {
        if let Err(error) = listen(
            |first| create(&name, "IU", true, first),
            || !stop.load(Ordering::Acquire),
            |mut pipe| {
                let (panel, catalog) = (panel.clone(), catalog.clone());
                async move {
                    let peer = Peer::query(&pipe)?;
                    if !peer.alive() {
                        return Err(io::ErrorKind::NotConnected.into());
                    }
                    let sessions = catalog.snapshot().ok();
                    let access = peer.access(process::console_login().ok().as_ref());
                    let status =
                        panel.windows_host_status(sessions.as_deref(), peer.session, access)?;
                    tokio::time::timeout(STATUS_TIMEOUT, wire::write(&mut pipe, &status))
                        .await
                        .map_err(|_| io::Error::from(io::ErrorKind::TimedOut))?
                }
            },
        )
        .await
        {
            tracing::debug!(%error, "desktop status connection unavailable");
        }
        tokio::time::sleep(Duration::from_millis(200)).await;
    }
}

async fn listen<F: Future<Output = io::Result<()>> + 'static>(
    create: impl Fn(bool) -> io::Result<NamedPipeServer>,
    valid: impl Fn() -> bool,
    serve: impl Fn(NamedPipeServer) -> F,
) -> io::Result<()> {
    let mut connections = JoinSet::new();
    let result = async {
        let mut pipe = create(true)?;
        let mut tick = tokio::time::interval(Duration::from_millis(100));
        loop {
            tokio::select! {
                _ = tick.tick() => if !valid() { return Ok(()); },
                result = pipe.connect(), if connections.len() < MAX_INSTANCES - 1 => {
                    result?;
                    let next = create(false)?;
                    connections.spawn_local(serve(pipe));
                    pipe = next;
                },
                Some(result) = connections.join_next(), if !connections.is_empty() => {
                    if let Ok(Err(error)) = result {
                        tracing::debug!(%error, "desktop pipe connection closed");
                    }
                },
            }
        }
    }
    .await;
    connections.shutdown().await;
    result
}

/// Validates the pipe server against the running, SYSTEM-configured SCM service.
pub async fn connect() -> io::Result<NamedPipeClient> {
    tokio::task::spawn_blocking(|| {
        let pipe = open_command_pipe(&name("control"))?;
        verify_server(&pipe)?;
        Ok(pipe)
    })
    .await
    .map_err(io::Error::other)?
}

async fn timed<T>(request: impl Future<Output = io::Result<T>>) -> io::Result<T> {
    tokio::time::timeout(Duration::from_secs(5), request)
        .await
        .map_err(|_| io::Error::from(io::ErrorKind::TimedOut))?
}

/// Reads the installed service's session count and quiet time over the authenticated pipe.
pub async fn update_activity() -> anyhow::Result<Option<(usize, u64)>> {
    if !installed_for_update()? {
        return Ok(None);
    }
    let mut pipe = connect().await?;
    timed(wire::write(&mut pipe, &ClientMessage::UpdateActivity)).await?;
    let activity: Activity = timed(wire::read(&mut pipe)).await?;
    Ok(Some((activity.active, activity.idle_millis)))
}

/// Transfers an authenticated release to the installed service and returns its result-file location.
pub async fn install_update(
    download: &kd_core::update::DownloadedUpdate,
    force: bool,
    quiet: Duration,
) -> anyhow::Result<Option<std::path::PathBuf>> {
    use std::io::Read;
    use tokio::io::AsyncWriteExt;

    if !installed_for_update()? {
        return Ok(None);
    }
    let mut file = File::open(download.path()).map_err(kd_core::update::Error::Io)?;
    let mut pipe = connect().await?;
    let (channel, signature) = download.update().signed_channel();
    let request = ClientMessage::InstallUpdate(InstallRequest {
        channel: std::str::from_utf8(channel)?.into(),
        signature: signature.to_vec(),
        force,
        require_quiet: !quiet.is_zero(),
    });
    timed(wire::write(&mut pipe, &request)).await?;
    let accepted: Result<u64, Failure> = timed(wire::read(&mut pipe)).await?;
    let mut remaining = accepted?;
    anyhow::ensure!(
        remaining == download.update().artifact().size,
        kd_core::update::Error::Integrity
    );
    let mut buffer = [0; 64 * 1024];
    while remaining > 0 {
        let count = remaining.min(buffer.len() as u64) as usize;
        file.read_exact(&mut buffer[..count])
            .map_err(kd_core::update::Error::Io)?;
        timed(pipe.write_all(&buffer[..count])).await?;
        remaining -= count as u64;
    }
    let staged: Result<std::path::PathBuf, Failure> =
        tokio::time::timeout(Duration::from_secs(20), wire::read(&mut pipe)).await??;
    Ok(Some(staged?))
}

fn installed_for_update() -> io::Result<bool> {
    use windows_service::{
        service::ServiceAccess,
        service_manager::{ServiceManager, ServiceManagerAccess},
    };
    use windows_sys::Win32::Foundation::ERROR_SERVICE_DOES_NOT_EXIST;

    let manager = ServiceManager::local_computer(None::<&str>, ServiceManagerAccess::CONNECT)
        .map_err(io::Error::other)?;
    match manager.open_service(Names::default().service, ServiceAccess::QUERY_STATUS) {
        Ok(_) => Ok(true),
        Err(windows_service::Error::Winapi(error))
            if error.raw_os_error() == Some(ERROR_SERVICE_DOES_NOT_EXIST as i32) =>
        {
            Ok(false)
        }
        Err(error) => Err(io::Error::other(error)),
    }
}

fn open_command_pipe(name: &str) -> io::Result<NamedPipeClient> {
    let file = OpenOptions::new()
        .access_mode(CONTROL_RIGHTS)
        .custom_flags(FILE_FLAG_OVERLAPPED)
        .security_qos_flags(SECURITY_IDENTIFICATION)
        .open(name)?;
    // SAFETY: the handle was opened for overlapped I/O and ownership transfers to Tokio.
    unsafe { NamedPipeClient::from_raw_handle(file.into_raw_handle()) }
}

/// Reads public status from the installed service without opening its command pipe.
pub async fn host_status() -> io::Result<WindowsHostStatus> {
    let mut pipe = tokio::task::spawn_blocking(|| {
        let pipe = ClientOptions::new()
            .write(false)
            .security_qos_flags(SECURITY_IDENTIFICATION)
            .open(name("host-status"))?;
        verify_server(&pipe)?;
        Ok::<_, io::Error>(pipe)
    })
    .await
    .map_err(io::Error::other)??;
    tokio::time::timeout(STATUS_TIMEOUT, wire::read(&mut pipe))
        .await
        .map_err(|_| io::Error::from(io::ErrorKind::TimedOut))?
}

fn verify_server(pipe: &NamedPipeClient) -> io::Result<()> {
    let mut pid = 0;
    // SAFETY: connected client handle and writable PID output.
    process::check(unsafe { GetNamedPipeServerProcessId(pipe.as_raw_handle(), &mut pid) })?;
    let expected = service_pid()?;
    if pid == 0 || pid != expected {
        return Err(io::Error::from(io::ErrorKind::PermissionDenied));
    }
    Ok(())
}

fn service_pid() -> io::Result<u32> {
    use windows_service::service::ServiceState;
    let status = service()?.query_status().map_err(io::Error::other)?;
    if status.current_state != ServiceState::Running {
        return Err(io::Error::from(io::ErrorKind::NotConnected));
    }
    status
        .process_id
        .ok_or_else(|| io::Error::from(io::ErrorKind::NotConnected))
}

/// Whether the installed background service is available, including while stopped.
pub fn service_available() -> bool {
    service().is_ok()
}

/// Whether the background service is currently running.
pub fn service_running() -> bool {
    matches!(
        service_state(),
        Some(windows_service::service::ServiceState::Running)
    )
}

/// Checks local SCM and console metadata without acquiring a console user token.
pub fn desktop_access() -> WindowsServiceAccess {
    use windows_service::service::ServiceState;
    let state = service_state();
    let running = state == Some(ServiceState::Running);
    let mut session = 0;
    // SAFETY: the PID is for the calling process and session is writable.
    let current = (running
        && unsafe { ProcessIdToSessionId(GetCurrentProcessId(), &mut session) } != 0)
        .then_some(session);
    WindowsServiceAccess::classify(
        running,
        state == Some(ServiceState::StartPending),
        current,
        process::active_session(),
    )
}

fn service_state() -> Option<windows_service::service::ServiceState> {
    service()
        .ok()?
        .query_status()
        .ok()
        .map(|status| status.current_state)
}

fn service() -> io::Result<windows_service::service::Service> {
    use windows_service::{
        service::{ServiceAccess, ServiceType},
        service_manager::{ServiceManager, ServiceManagerAccess},
    };
    // Ordinary desktop users query SCM metadata; they need no access to a SYSTEM token.
    let manager = ServiceManager::local_computer(None::<&str>, ServiceManagerAccess::CONNECT)
        .map_err(io::Error::other)?;
    let service = manager
        .open_service(
            Names::default().service,
            ServiceAccess::QUERY_STATUS | ServiceAccess::QUERY_CONFIG,
        )
        .map_err(io::Error::other)?;
    let config = service.query_config().map_err(io::Error::other)?;
    let system = config.account_name.as_ref().is_some_and(|name| {
        let name = name.to_string_lossy();
        name.eq_ignore_ascii_case("LocalSystem")
            || name.eq_ignore_ascii_case(r"NT AUTHORITY\SYSTEM")
    });
    if !system || config.service_type != ServiceType::OWN_PROCESS {
        return Err(io::Error::from(io::ErrorKind::PermissionDenied));
    }
    Ok(service)
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use windows_sys::Win32::{
        Foundation::ERROR_NO_TOKEN,
        Security::TOKEN_QUERY,
        System::Threading::{GetCurrentThread, OpenThreadToken},
    };

    #[tokio::test]
    async fn windows_status_pipe_rejects_handles_that_could_send_control_commands() {
        let name = name(&format!("host-status-test-{}", std::process::id()));
        let sid = Token::current().unwrap().sid().unwrap();
        let mut server = create(&name, &sid, true, true).unwrap();
        assert!(open_command_pipe(&name).is_err());
        let mut client = ClientOptions::new().write(false).open(&name).unwrap();
        server.connect().await.unwrap();
        let mut pid = 0;
        let mut session = 0;
        // SAFETY: the outbound pipe is connected and the two outputs are writable.
        process::check(unsafe { GetNamedPipeClientProcessId(server.as_raw_handle(), &mut pid) })
            .unwrap();
        // SAFETY: the same connected pipe carries the client session ID.
        process::check(unsafe {
            GetNamedPipeClientSessionId(server.as_raw_handle(), &mut session)
        })
        .unwrap();
        assert_eq!(pid, std::process::id());
        assert_eq!(session, Token::current().unwrap().session().unwrap());
        let status = wire::Snapshot {
            device_id: Some("example-device".into()),
            device_name: "Example PC".into(),
            status: "offline".into(),
            one_time_password: "private-password".into(),
            ..Default::default()
        }
        .windows_host_status(None, 2, WindowsPanelAccess::DifferentConsoleUser);
        let (sent, received) = tokio::join!(
            wire::write(&mut server, &status),
            wire::read::<serde_json::Value>(&mut client),
        );
        sent.unwrap();
        let received = received.unwrap();
        assert_eq!(received, serde_json::to_value(status).unwrap());
        assert!(received.get("one_time_password").is_none());
    }

    #[tokio::test]
    async fn identification_peer_query_restores_the_service_thread_identity() {
        let name = format!(
            r"\\.\pipe\{}.control-test-{}",
            kd_core::build_config().application_id,
            std::process::id()
        );
        let sid = Token::current().unwrap().sid().unwrap();
        let mut server = create(&name, &sid, false, true).unwrap();
        let mut client = open_command_pipe(&name).unwrap();
        server.connect().await.unwrap();
        client.write_all(b"hello").await.unwrap();
        server.read_exact(&mut [0; 5]).await.unwrap();
        // SAFETY: server is connected, live and has read the test handshake.
        let peer = unsafe { Token::pipe_client(server.as_raw_handle()) }.unwrap();
        assert_eq!(
            peer.sid().unwrap(),
            Token::current().unwrap().sid().unwrap()
        );
        let mut token = ptr::null_mut();
        // SAFETY: query-only access to this test thread, with writable output.
        assert_eq!(
            unsafe { OpenThreadToken(GetCurrentThread(), TOKEN_QUERY, 1, &mut token) },
            0
        );
        assert_eq!(
            io::Error::last_os_error().raw_os_error(),
            Some(ERROR_NO_TOKEN as i32)
        );
    }
}
