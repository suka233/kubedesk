//! Application-triggered, demand-start desktop service and its local lifetime lease.

use super::{install, install_state, process, wide};
use crate::control_protocol::{read, write};
use anyhow::{Context, Result, bail, ensure};
use kd_core::Permission;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    ffi::OsString,
    fs,
    io::{self, Read},
    mem::size_of,
    net::SocketAddr,
    os::windows::{
        ffi::{OsStrExt, OsStringExt},
        fs::{MetadataExt, OpenOptionsExt},
        io::{AsRawHandle, FromRawHandle, OwnedHandle},
    },
    path::{Path, PathBuf},
    ptr,
    sync::Mutex,
    time::Duration,
};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::windows::named_pipe::{ClientOptions, NamedPipeServer, ServerOptions},
    process::{Child, Command},
    sync::watch,
    time::{Instant, sleep, timeout},
};
use windows_service::service::{
    Service, ServiceAccess, ServiceErrorControl, ServiceInfo, ServiceStartType, ServiceState,
    ServiceType,
};
use windows_sys::Win32::{
    Foundation::{
        FILETIME, GENERIC_WRITE, INVALID_HANDLE_VALUE, LocalFree, MAX_PATH, WAIT_OBJECT_0,
        WAIT_TIMEOUT,
    },
    Security::{
        Authorization::{ConvertStringSecurityDescriptorToSecurityDescriptorW, SDDL_REVISION_1},
        GetTokenInformation, SECURITY_ATTRIBUTES, TOKEN_ELEVATION, TokenElevation,
    },
    Storage::FileSystem::{
        CREATE_NEW, CreateFileW, FILE_ATTRIBUTE_NORMAL, FILE_ATTRIBUTE_REPARSE_POINT,
        FILE_FLAG_OPEN_REPARSE_POINT, FILE_SHARE_READ, SECURITY_IDENTIFICATION,
    },
    System::{
        Pipes::GetNamedPipeServerProcessId,
        RemoteDesktop::ProcessIdToSessionId,
        SystemInformation::GetSystemWindowsDirectoryW,
        Threading::{
            CREATE_NO_WINDOW, GetCurrentProcess, GetProcessTimes, OpenMutexW,
            SYNCHRONIZATION_SYNCHRONIZE, WaitForSingleObject,
        },
    },
};

const SETUP_TIMEOUT: Duration = Duration::from_secs(45);
const ACTIVATE: &str = "activate";
const ONLINE: &str = "online";

pub(super) fn service_name() -> String {
    format!("{}.temporary", kd_core::build_config().application_id)
}

/// The portable package identified by the launcher at process start.
#[derive(Clone)]
pub struct PortableLauncher {
    path: PathBuf,
    digest: String,
}

/// Returns the versioned portable launcher when this process was started by it.
pub fn portable_launcher() -> Option<PortableLauncher> {
    let digest = std::env::args_os().find_map(|argument| {
        let argument = argument.to_str()?.strip_prefix("--portable-admin=")?;
        (argument.len() == 64 && argument.bytes().all(|byte| byte.is_ascii_hexdigit()))
            .then(|| argument.to_owned())
    })?;
    let image = std::env::current_exe().ok()?;
    let root = image.parent()?.parent()?;
    let path = portable_launcher_path(root)?;
    Some(PortableLauncher { path, digest })
}

fn portable_launcher_path(root: &Path) -> Option<PathBuf> {
    let product = kd_core::build_config().product_name;
    let path = root.join(format!("{product} Setup.exe"));
    (root.parent()?.file_name()? == "run" && path.is_file()).then_some(path)
}

fn digest(mut file: &fs::File) -> io::Result<String> {
    let mut hash = Sha256::new();
    let mut buffer = [0; 16 * 1024];
    loop {
        let count = file.read(&mut buffer)?;
        if count == 0 {
            return Ok(hash
                .finalize()
                .iter()
                .map(|byte| format!("{byte:02x}"))
                .collect());
        }
        hash.update(&buffer[..count]);
    }
}

impl PortableLauncher {
    fn lock_image(&self) -> Result<fs::File> {
        let file = fs::OpenOptions::new()
            .read(true)
            .share_mode(FILE_SHARE_READ)
            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
            .open(&self.path)?;
        let metadata = file.metadata()?;
        ensure!(
            metadata.is_file() && metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0,
            "invalid portable launcher image"
        );
        ensure!(
            digest(&file)?.eq_ignore_ascii_case(&self.digest),
            "portable launcher changed since startup"
        );
        Ok(file)
    }
}

/// Routing, identity and permission limits to use for this handoff.
#[derive(Serialize, Deserialize)]
pub struct HostOptions {
    pub server: String,
    pub pin: Option<[u8; 32]>,
    pub proxy: Option<String>,
    pub listen: Option<SocketAddr>,
    pub lan_discovery: bool,
    pub permissions: Vec<i32>,
    pub controller_key: [u8; 32],
    pub controller_grants: Vec<i32>,
}

impl HostOptions {
    pub(super) fn permissions(&self) -> Vec<Permission> {
        self.permissions
            .iter()
            .filter_map(|value| Permission::try_from(*value).ok())
            .filter(|value| {
                *value != Permission::Agent && kd_core::available_permissions().contains(value)
            })
            .collect()
    }
}

#[derive(Serialize, Deserialize)]
struct Transfer {
    identity: [u8; 32],
    settings: String,
    options: HostOptions,
}

#[derive(Serialize, Deserialize)]
enum Stage {
    Hello,
    Prepared,
    Online,
}

fn pipe_name(token: &str) -> String {
    format!(
        r"\\.\pipe\{}.temporary.{token}",
        kd_core::build_config().application_id
    )
}

fn request_token() -> Result<String> {
    let mut bytes = [0; 16];
    getrandom::getrandom(&mut bytes).map_err(|error| anyhow::anyhow!("{error}"))?;
    let hex: String = bytes.iter().map(|byte| format!("{byte:02X}")).collect();
    Ok(format!(
        "{{{}-{}-{}-{}-{}}}",
        &hex[..8],
        &hex[8..12],
        &hex[12..16],
        &hex[16..20],
        &hex[20..]
    ))
}

fn valid_token(token: &str) -> bool {
    token.len() == 38
        && token.starts_with('{')
        && token.ends_with('}')
        && token[1..37]
            .bytes()
            .all(|byte| byte.is_ascii_hexdigit() || byte == b'-')
}

fn with_security<T>(
    policy: &str,
    create: impl FnOnce(*mut SECURITY_ATTRIBUTES) -> io::Result<T>,
) -> io::Result<T> {
    let policy = wide(policy);
    let mut descriptor = ptr::null_mut();
    // SAFETY: the security descriptor is retained until the synchronous create call returns.
    unsafe {
        process::check(ConvertStringSecurityDescriptorToSecurityDescriptorW(
            policy.as_ptr(),
            SDDL_REVISION_1,
            &mut descriptor,
            ptr::null_mut(),
        ))?;
        let mut attributes = SECURITY_ATTRIBUTES {
            nLength: size_of::<SECURITY_ATTRIBUTES>() as u32,
            lpSecurityDescriptor: descriptor,
            bInheritHandle: 0,
        };
        let result = create(&mut attributes);
        LocalFree(descriptor);
        result
    }
}

fn create_pipe(token: &str) -> io::Result<NamedPipeServer> {
    with_security(
        "D:P(A;;GA;;;OW)(A;;GRGW;;;BA)(A;;GRGW;;;SY)",
        |attributes| {
            // SAFETY: the attributes and security descriptor outlive this synchronous call.
            unsafe {
                ServerOptions::new()
                    .first_pipe_instance(true)
                    .reject_remote_clients(true)
                    .max_instances(1)
                    .create_with_security_attributes_raw(pipe_name(token), attributes.cast())
            }
        },
    )
}

pub(super) fn logging(token: &str, component: &str) -> Result<()> {
    ensure!(valid_token(token), "invalid administrator request token");
    let mut windows = [0; MAX_PATH as usize];
    // SAFETY: the array is writable for the given length.
    let length = unsafe { GetSystemWindowsDirectoryW(windows.as_mut_ptr(), MAX_PATH) } as usize;
    ensure!(
        (1..windows.len()).contains(&length),
        "could not resolve the Windows directory"
    );
    let path = PathBuf::from(OsString::from_wide(&windows[..length]))
        .join("Temp")
        .join(format!(
            "{}-{token}-{component}.log",
            kd_core::build_config().application_id
        ));
    let path: Vec<_> = path.as_os_str().encode_wide().chain(Some(0)).collect();
    let file = with_security("O:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)", |attributes| {
        // SAFETY: the path is NUL-terminated and the security attributes remain live.
        let handle = unsafe {
            CreateFileW(
                path.as_ptr(),
                GENERIC_WRITE,
                FILE_SHARE_READ,
                attributes,
                CREATE_NEW,
                FILE_ATTRIBUTE_NORMAL,
                ptr::null_mut(),
            )
        };
        if handle == INVALID_HANDLE_VALUE {
            return Err(io::Error::last_os_error());
        }
        // SAFETY: CreateFileW transferred ownership of the file handle.
        Ok(unsafe { fs::File::from_raw_handle(handle) })
    })?;
    tracing_subscriber::fmt()
        .with_ansi(false)
        .with_max_level(tracing::Level::INFO)
        .with_writer(Mutex::new(file))
        .try_init()
        .map_err(|error| anyhow::anyhow!("{error}"))
}

fn elevated(token: &process::Token) -> io::Result<bool> {
    let mut result = TOKEN_ELEVATION::default();
    let mut length = 0;
    // SAFETY: the token is live and the query writes into the initialized record.
    process::check(unsafe {
        GetTokenInformation(
            token.raw(),
            TokenElevation,
            (&mut result as *mut TOKEN_ELEVATION).cast(),
            size_of::<TOKEN_ELEVATION>() as u32,
            &mut length,
        )
    })?;
    Ok(result.TokenIsElevated != 0)
}

/// Holds the temporary host alive until the app closes the pipe.
pub struct Lease {
    pipe: NamedPipeServer,
    launcher: Child,
}

impl Lease {
    /// Commits the switch after the original portable host has stopped.
    pub async fn activate(&mut self) -> Result<()> {
        tracing::info!("activating temporary service");
        self.pipe.write_u8(1).await?;
        let reply = timeout(SETUP_TIMEOUT, read(&mut self.pipe)).await??;
        ensure!(
            matches!(reply, Stage::Online),
            "unexpected temporary host reply"
        );
        Ok(())
    }

    /// Detects a service or launcher that stopped independently.
    pub fn finished(&mut self) -> bool {
        match self.launcher.try_wait() {
            Ok(None) => false,
            status => {
                tracing::info!(?status, "temporary administrator launcher exited");
                true
            }
        }
    }

    /// Ends the lease and waits for service shutdown and file cleanup.
    pub async fn stop(self) -> Result<()> {
        let Self { pipe, mut launcher } = self;
        drop(pipe);
        let status = timeout(SETUP_TIMEOUT, launcher.wait()).await??;
        tracing::info!(%status, "temporary administrator launcher stopped");
        ensure!(
            status.success(),
            "temporary host stopped with status {status}"
        );
        Ok(())
    }
}

/// Waits for local UAC and prepares the service without registering a second host.
pub async fn prepare(
    launcher: PortableLauncher,
    directory: &Path,
    options: HostOptions,
) -> Result<Lease, &'static str> {
    // Deny modification or replacement while the original installer invokes runas.
    tracing::info!("verifying portable launcher image");
    let image = tokio::task::spawn_blocking({
        let launcher = launcher.clone();
        move || launcher.lock_image()
    })
    .await
    .map_err(anyhow::Error::from)
    .and_then(|result| result)
    .map_err(|error| {
        tracing::info!(%error, "portable launcher verification failed");
        "launcher_changed"
    })?;
    let result = (|| {
        let token = request_token()?;
        let pipe = create_pipe(&token).context("create temporary host pipe")?;
        tracing::info!("launching portable setup to request UAC");
        let child = Command::new(launcher.path)
            .arg(format!("/ADMIN-MODE={token}"))
            .creation_flags(CREATE_NO_WINDOW)
            .spawn()
            .context("start portable setup")?;
        tracing::info!(
            launcher_pid = child.id(),
            "awaiting local UAC confirmation and helper handshake"
        );
        Ok::<_, anyhow::Error>((
            Lease {
                pipe,
                launcher: child,
            },
            token,
        ))
    })();
    let (mut lease, token) = result.map_err(|error| {
        tracing::info!(error = %format_args!("{error:#}"), "could not launch portable administrator mode");
        "launcher_failed"
    })?;

    let hello = timeout(Duration::from_secs(90), async {
        tokio::select! {
            result = async {
                lease.pipe.connect().await?;
                let stage: Stage = read(&mut lease.pipe).await?;
                // SAFETY: the pipe is live and has read the elevated helper's handshake.
                let token = unsafe { process::Token::pipe_client(lease.pipe.as_raw_handle()) }?;
                if !matches!(stage, Stage::Hello) || !elevated(&token)? {
                    return Err(io::Error::from(io::ErrorKind::PermissionDenied));
                }
                Ok(())
            } => result.map_err(|error| {
                tracing::info!(%error, "administrator helper handshake failed");
                "helper_unavailable"
            }),
            status = lease.launcher.wait() => {
                tracing::info!(?status, "portable setup exited before helper handshake");
                Err(match status.ok().and_then(|status| status.code()) {
                    Some(1223) => "uac_cancelled",
                    Some(170) => "busy",
                    _ => "launcher_failed",
                })
            },
        }
    })
    .await
    .map_err(|_| "uac_timeout")?;
    hello?;
    drop(image);
    tracing::info!(
        trace_id = token,
        "administrator helper authenticated after UAC"
    );

    let staged = timeout(SETUP_TIMEOUT, async {
        let identity = install_state::read_source(&directory.join("identity.key"), 32)?
            .try_into()
            .ok()
            .context("invalid portable identity")?;
        let settings =
            match install_state::read_source(&directory.join("settings.toml"), 512 * 1024) {
                Ok(bytes) => String::from_utf8(bytes)?,
                Err(error)
                    if error
                        .downcast_ref::<io::Error>()
                        .is_some_and(|error| error.kind() == io::ErrorKind::NotFound) =>
                {
                    String::new()
                }
                Err(error) => return Err(error),
            };
        write(
            &mut lease.pipe,
            &Transfer {
                identity,
                settings,
                options,
            },
        )
        .await
        .context("send portable host state to helper")?;
        tracing::info!("portable host state sent; waiting for service preparation");
        ensure!(
            matches!(read(&mut lease.pipe).await?, Stage::Prepared),
            "unexpected temporary host reply"
        );
        Ok::<_, anyhow::Error>(())
    })
    .await;
    match staged {
        Ok(Ok(())) => {
            tracing::info!("temporary service prepared and waiting for activation");
            Ok(lease)
        }
        Ok(Err(error)) => {
            tracing::info!(error = %format_args!("{error:#}"), "temporary service preparation failed");
            Err("service_start_failed")
        }
        Err(_) => Err("service_start_timeout"),
    }
}

fn alive(process: &OwnedHandle) -> bool {
    // SAFETY: nonblocking wait on an owned process handle.
    unsafe { WaitForSingleObject(process.as_raw_handle(), 0) == WAIT_TIMEOUT }
}

fn creation_time(process: windows_sys::Win32::Foundation::HANDLE) -> io::Result<u64> {
    let mut created = FILETIME::default();
    let mut exited = FILETIME::default();
    let mut kernel = FILETIME::default();
    let mut user = FILETIME::default();
    // SAFETY: the caller supplies a live process handle and writable records are local.
    process::check(unsafe {
        GetProcessTimes(process, &mut created, &mut exited, &mut kernel, &mut user)
    })?;
    Ok((u64::from(created.dwHighDateTime) << 32) | u64::from(created.dwLowDateTime))
}

fn service_info(
    executable_path: PathBuf,
    directory: &Path,
    created: u64,
    log_id: &str,
) -> ServiceInfo {
    ServiceInfo {
        name: service_name().into(),
        display_name: format!("{} Temporary Host", kd_core::build_config().product_name).into(),
        service_type: ServiceType::OWN_PROCESS,
        start_type: ServiceStartType::OnDemand,
        error_control: ServiceErrorControl::Normal,
        executable_path,
        launch_arguments: vec![
            "--service".into(),
            "--data-dir".into(),
            directory.as_os_str().into(),
            "--temporary-parent".into(),
            std::process::id().to_string().into(),
            "--temporary-parent-created".into(),
            created.to_string().into(),
            "--temporary-log-id".into(),
            log_id.into(),
        ],
        dependencies: Vec::new(),
        account_name: None,
        account_password: None,
    }
}

/// Entrypoint for the verified copy extracted by the elevated portable launcher.
pub fn supervise(token: &str) -> Result<()> {
    ensure!(
        elevated(&process::Token::current()?)?,
        "administrator approval required"
    );
    ensure!(valid_token(token), "invalid administrator request token");
    if let Err(error) = logging(token, "supervisor") {
        let _ = tracing_subscriber::fmt().with_writer(io::stderr).try_init();
        tracing::info!(%error, "could not open temporary supervisor trace in Windows Temp");
    }
    tracing::info!("elevated temporary supervisor started");
    let result = run_supervisor(token);
    if let Err(error) = &result {
        tracing::info!(error = %format_args!("{error:#}"), "temporary supervisor failed");
    }
    result
}

fn run_supervisor(token: &str) -> Result<()> {
    let mutex = wide(&format!(
        r"Global\{}.Temporary",
        kd_core::build_config().application_id
    ));
    // SAFETY: the mutex exists only during launcher work. Holding a reference also
    // prevents another launcher from cleaning up during supervision.
    let lock = unsafe { OpenMutexW(SYNCHRONIZATION_SYNCHRONIZE, 0, mutex.as_ptr()) };
    if lock.is_null() {
        return Err(io::Error::last_os_error()).context("open temporary launcher mutex");
    }
    // SAFETY: OpenMutexW returned a newly owned handle.
    let _lock = unsafe { OwnedHandle::from_raw_handle(lock) };
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?
        .block_on(supervise_inner(token))
}

async fn supervise_inner(token: &str) -> Result<()> {
    tracing::info!("connecting to portable app lease pipe");
    let mut pipe = ClientOptions::new()
        .security_qos_flags(SECURITY_IDENTIFICATION)
        .open(pipe_name(token))
        .context("open portable app lease pipe")?;
    let mut pid = 0;
    // SAFETY: the opened pipe is live and the PID output is writable.
    process::check(unsafe { GetNamedPipeServerProcessId(pipe.as_raw_handle(), &mut pid) })?;
    let app = process::query_process(pid).context("open portable app process")?;
    let mut session = 0;
    // SAFETY: the parent process is pinned by app; session is writable.
    process::check(unsafe { ProcessIdToSessionId(pid, &mut session) })?;
    ensure!(
        process::active_session() == Some(session) && alive(&app),
        "the portable app must be on the active console"
    );
    write(&mut pipe, &Stage::Hello).await?;
    let transfer: Transfer = timeout(SETUP_TIMEOUT, read(&mut pipe))
        .await?
        .context("receive portable host state")?;
    tracing::info!("portable host state received; preparing the protected service image");
    let supervisor = std::env::current_exe()?;
    let root = supervisor
        .parent()
        .context("missing temporary program directory")?;
    use super::registry::{Key, Root};
    let program_files = Key::open(Root::Machine, r"SOFTWARE\Microsoft\Windows\CurrentVersion")?
        .string("ProgramFilesDir")?
        .context("missing native Program Files directory")?;
    let expected = Path::new(&program_files).join(service_name());
    ensure!(
        fs::canonicalize(root)? == fs::canonicalize(expected)?,
        "unexpected temporary program directory"
    );
    install_state::prepare_service_directory(root).context("check temporary program directory")?;
    let executable = root.join("kubedesk-agent.exe");
    fs::copy(&supervisor, &executable).context("copy temporary service image")?;
    ensure!(
        digest(&fs::File::open(&supervisor)?)? == digest(&fs::File::open(&executable)?)?,
        "temporary service copy failed verification"
    );
    // The service launches its tray and user workers with the console user's
    // token. They need to execute this image, while only administrators can write it.
    process::protect_program_directory(root).context("secure temporary service program files")?;
    tracing::info!("temporary service image copied and verified");
    let directory = root.join("data");
    install_state::prepare_service_directory(&directory)
        .context("create temporary service data directory")?;
    fs::write(directory.join("identity.key"), transfer.identity)?;
    fs::write(directory.join("settings.toml"), transfer.settings)?;
    fs::write(
        directory.join("temporary.json"),
        serde_json::to_vec(&transfer.options)?,
    )?;
    tracing::info!("temporary service identity and settings staged");

    // SAFETY: GetCurrentProcess returns a borrowed pseudo-handle for this process.
    let created = creation_time(unsafe { GetCurrentProcess() })?;
    let manager = install::manager(true).context("open SCM for temporary service")?;
    let service = manager
        .create_service(
            &service_info(executable, &directory, created, token),
            ServiceAccess::START
                | ServiceAccess::STOP
                | ServiceAccess::DELETE
                | ServiceAccess::QUERY_STATUS,
        )
        .context("register temporary service")?;
    tracing::info!("temporary service registered for manual start");
    let started = service
        .start::<OsString>(&[])
        .map_err(anyhow::Error::from)
        .and_then(|()| install::wait(&service, ServiceState::Running))
        .context("start temporary service");
    if started.is_ok() {
        tracing::info!("SCM reports that the temporary service is running");
    }
    // Mark as soon as the control handler is ready, including partial start failures.
    // The handle remains valid for a bounded stop and process exit wait.
    let deleted = service
        .delete()
        .context("mark temporary service for deletion");
    if deleted.is_ok() {
        tracing::info!("temporary service marked for deletion");
    } else if let Err(error) = &deleted {
        tracing::info!(error = %format_args!("{error:#}"), "could not mark temporary service for deletion");
    }
    let result = async {
        started?;
        deleted?;
        write(&mut pipe, &Stage::Prepared).await?;
        tracing::info!("waiting for the portable app to commit the handoff");
        ensure!(timeout(SETUP_TIMEOUT, pipe.read_u8()).await?.context("wait for portable app activation")? == 1, "temporary host was not activated");
        fs::write(directory.join(ACTIVATE), [])?;
        tracing::info!("temporary service activation requested");
        let activation = async {
            loop {
                if directory.join(ONLINE).exists() {
                    return Ok(());
                }
                ensure!(service.query_status()?.current_state == ServiceState::Running, "temporary host stopped");
                sleep(Duration::from_millis(100)).await;
            }
        };
        tokio::select! {
            result = timeout(SETUP_TIMEOUT, activation) => result??,
            _ = pipe.read_u8() => bail!("portable app closed before activation"),
        }
        write(&mut pipe, &Stage::Online).await?;
        tracing::info!("temporary service online; supervising portable app lease");
        loop {
            tokio::select! {
                _ = pipe.read_u8() => {
                    tracing::info!("portable app released the temporary service lease");
                    return Ok(());
                },
                _ = sleep(Duration::from_millis(200)) => {
                    if !alive(&app) || service.query_status()?.current_state != ServiceState::Running {
                        tracing::info!("portable app or temporary service exited");
                        return Ok(());
                    }
                }
            }
        }
    }.await;
    let stopped = stop_service(&service).context("stop temporary service");
    match &stopped {
        Ok(()) => tracing::info!("temporary service stopped; releasing SCM handle"),
        Err(error) => {
            tracing::info!(error = %format_args!("{error:#}"), "temporary service cleanup failed")
        }
    }
    result.and(stopped)
}

fn stop_service(service: &Service) -> Result<()> {
    let status = service.query_status()?;
    let process = status
        .process_id
        .and_then(|pid| process::query_process(pid).ok());
    if matches!(
        status.current_state,
        ServiceState::Running | ServiceState::Paused
    ) {
        service.stop()?;
    }
    install::wait(service, ServiceState::Stopped)?;
    if let Some(process) = process {
        // SAFETY: the process handle is held until the service releases the executable.
        ensure!(
            unsafe { WaitForSingleObject(process.as_raw_handle(), 5_000) } == WAIT_OBJECT_0,
            "temporary service process did not exit"
        );
    }
    Ok(())
}

/// Waits for the protected activation marker and watches the original supervisor and login.
pub(super) async fn await_activation(
    directory: &Path,
    parent: (u32, u64),
    stop: watch::Sender<bool>,
) -> Result<HostOptions> {
    ensure!(
        process::Token::current()?.is_system()?,
        "temporary service requires LocalSystem"
    );
    let supervisor = process::query_process(parent.0)?;
    ensure!(
        creation_time(supervisor.as_raw_handle())? == parent.1,
        "temporary supervisor changed"
    );
    let login = process::active_user()?;
    tracing::info!(
        console_session = login.session,
        "temporary service verified supervisor and console login"
    );
    let valid =
        move || alive(&supervisor) && process::active_user().is_ok_and(|current| current == login);
    let deadline = Instant::now() + SETUP_TIMEOUT;
    while !directory.join(ACTIVATE).exists() {
        ensure!(
            valid() && !*stop.borrow() && Instant::now() < deadline,
            "temporary host activation expired"
        );
        sleep(Duration::from_millis(100)).await;
    }
    ensure!(
        valid() && !*stop.borrow(),
        "temporary host authorization ended"
    );
    let options = serde_json::from_slice(&fs::read(directory.join("temporary.json"))?)?;
    tracing::info!("temporary service accepted portable host handoff");
    tokio::task::spawn_local(async move {
        while valid() && !*stop.borrow() {
            sleep(Duration::from_millis(200)).await;
        }
        if !*stop.borrow() {
            tracing::info!("temporary supervisor exited or the console login changed");
        }
        stop.send_replace(true);
    });
    Ok(options)
}

pub(super) fn online(directory: &Path) -> io::Result<()> {
    fs::write(directory.join(ONLINE), [])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn launcher_verifies_original_bytes_and_prevents_writes_during_uac() {
        let directory = tempfile::tempdir().unwrap();
        let product = kd_core::build_config().product_name;
        let root = directory.path().join(product).join("run").join("1.2.3");
        fs::create_dir_all(&root).unwrap();
        let path = root.join(format!("{product} Setup.exe"));
        fs::write(&path, b"original package").unwrap();
        let signature = digest(&fs::File::open(&path).unwrap()).unwrap();
        let launcher = PortableLauncher {
            path: portable_launcher_path(&root).unwrap(),
            digest: signature,
        };
        let lock = launcher.lock_image().unwrap();
        assert!(fs::write(&path, b"other package").is_err());
        drop(lock);
        fs::write(&path, b"other package").unwrap();
        assert!(launcher.lock_image().is_err());
    }
}
