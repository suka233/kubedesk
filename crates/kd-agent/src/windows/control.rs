//! Console-user-only desktop control pipe, with independent peer validation.

use super::{
    process::{self, Token},
    sessions::Catalog,
    wide,
};
use crate::{config::Names, control::Panel, control_client::WindowsServiceAccess};
use std::{
    io,
    mem::size_of,
    os::windows::io::AsRawHandle,
    ptr,
    rc::Rc,
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    time::Duration,
};
use tokio::net::windows::named_pipe::{
    ClientOptions, NamedPipeClient, NamedPipeServer, ServerOptions,
};
use windows_sys::Win32::{
    Foundation::{LocalFree, WAIT_TIMEOUT},
    Security::{
        Authorization::{ConvertStringSecurityDescriptorToSecurityDescriptorW, SDDL_REVISION_1},
        SECURITY_ATTRIBUTES,
    },
    Storage::FileSystem::SECURITY_IDENTIFICATION,
    System::{
        Pipes::{GetNamedPipeClientProcessId, GetNamedPipeServerProcessId},
        RemoteDesktop::ProcessIdToSessionId,
        Threading::{GetCurrentProcessId, WaitForSingleObject},
    },
};

fn name() -> String {
    format!(
        r"\\.\pipe\{}.control",
        kd_core::build_config().application_id
    )
}

fn create(sid: &str) -> io::Result<NamedPipeServer> {
    let sddl = wide(&format!("D:P(A;;GA;;;SY)(A;;GRGW;;;{sid})"));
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
            .first_pipe_instance(true)
            .reject_remote_clients(true)
            .max_instances(1)
            .create_with_security_attributes_raw(
                name(),
                (&mut attributes as *mut SECURITY_ATTRIBUTES).cast(),
            )
    };
    // SAFETY: the descriptor is no longer borrowed by CreateNamedPipe.
    unsafe {
        LocalFree(descriptor);
    }
    pipe
}

/// Serves only the current console login and retires its connection on any login change.
pub(super) async fn serve(
    panel: Rc<Panel>,
    stop: Arc<AtomicBool>,
    epoch: Arc<AtomicU64>,
    catalog: Arc<Catalog>,
) {
    while !stop.load(Ordering::Acquire) {
        let result = async {
            let user = process::active_user()?;
            let generation = epoch.load(Ordering::Acquire);
            let pipe = create(&user.sid)?;
            let valid = || {
                !stop.load(Ordering::Acquire)
                    && epoch.load(Ordering::Acquire) == generation
                    && process::active_user().is_ok_and(|current| current == user)
            };
            let mut tick = tokio::time::interval(Duration::from_millis(100));
            loop {
                tokio::select! {
                    result = pipe.connect() => { result?; break; }
                    _ = tick.tick() => if !valid() { return Ok::<_, io::Error>(()); },
                }
            }
            let mut pid = 0;
            // SAFETY: connected server handle and writable PID output.
            process::check(unsafe { GetNamedPipeClientProcessId(pipe.as_raw_handle(), &mut pid) })?;
            let process = process::query_process(pid)?;
            let pipe_handle = pipe.as_raw_handle() as usize;
            let mut session = 0;
            // SAFETY: the authenticated process object is pinned and session is writable.
            process::check(unsafe { ProcessIdToSessionId(pid, &mut session) })?;
            if session != user.session || !valid() {
                return Err(io::Error::from(io::ErrorKind::PermissionDenied));
            }
            let stop = stop.clone();
            let epoch = epoch.clone();
            let console_login = catalog.console_login(&user);
            panel
                .clone()
                .serve_with_console(pipe, console_login, move || {
                    // SAFETY: query-only wait on the live, owned peer process handle.
                    let alive =
                        unsafe { WaitForSingleObject(process.as_raw_handle(), 0) } == WAIT_TIMEOUT;
                    alive
                        && !stop.load(Ordering::Acquire)
                        && epoch.load(Ordering::Acquire) == generation
                        && process::active_user().is_ok_and(|current| current == user)
                        // SAFETY: the pipe remains owned by serve throughout this synchronous check.
                        && unsafe { Token::pipe_client(pipe_handle as _) }
                            .and_then(|token| token.sid())
                            .is_ok_and(|sid| sid == user.sid)
                })
                .await
        }
        .await;
        if let Err(error) = result {
            tracing::debug!(%error, "desktop control connection unavailable");
        }
        tokio::time::sleep(Duration::from_millis(200)).await;
    }
}

/// Validates the pipe server against the running, SYSTEM-configured SCM service.
pub async fn connect() -> io::Result<NamedPipeClient> {
    let pipe = ClientOptions::new()
        .security_qos_flags(SECURITY_IDENTIFICATION)
        .open(name())?;
    let mut pid = 0;
    // SAFETY: connected client handle and writable PID output.
    process::check(unsafe { GetNamedPipeServerProcessId(pipe.as_raw_handle(), &mut pid) })?;
    let expected = service_pid()?;
    if pid == 0 || pid != expected {
        return Err(io::Error::from(io::ErrorKind::PermissionDenied));
    }
    Ok(pipe)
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
    async fn identification_peer_query_restores_the_service_thread_identity() {
        let name = format!(
            r"\\.\pipe\{}.control-test-{}",
            kd_core::build_config().application_id,
            std::process::id()
        );
        let mut server = ServerOptions::new()
            .first_pipe_instance(true)
            .reject_remote_clients(true)
            .create(&name)
            .unwrap();
        let mut client = ClientOptions::new()
            .security_qos_flags(SECURITY_IDENTIFICATION)
            .open(&name)
            .unwrap();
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
