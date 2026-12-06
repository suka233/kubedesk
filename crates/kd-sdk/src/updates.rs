//! Update checking, verified downloads and explicit platform installer handoff.

use std::{
    ffi::{CString, c_char},
    path::PathBuf,
    sync::{Arc, Mutex, OnceLock},
};

pub(crate) fn session_gate() -> &'static Arc<kd_core::UpdateGate> {
    static GATE: OnceLock<Arc<kd_core::UpdateGate>> = OnceLock::new();
    GATE.get_or_init(|| Arc::new(kd_core::UpdateGate::default()))
}

/// Closes session admission atomically only while idle; false leaves sessions intact.
/// Pass false to reopen admission after a cancelled handoff. Call this in the
/// SDK library that owns the sessions, even if a separate library downloads updates.
#[unsafe(no_mangle)]
pub extern "C" fn kd_update_lock_sessions(lock: bool) -> bool {
    if lock {
        session_gate().lock_if_idle()
    } else {
        session_gate().unlock();
        true
    }
}

use serde_json::{Value, json};

pub use kd_core::update::{
    AvailableUpdate, CHECK_INTERVAL, Channel, DownloadedUpdate, Error, Result, Updater, is_newer,
    platform, verify_channel,
};

/// Installs a verified artifact only after the caller has quiesced all session owners.
/// Returns after starting a detached worker; the caller must then exit normally.
pub fn install(download: DownloadedUpdate, active_sessions: usize) -> crate::Result<()> {
    if active_sessions != 0 {
        return Err(crate::Error::Connection(
            "end active sessions before updating".into(),
        ));
    }
    download
        .verify()
        .map_err(|e| crate::Error::Operation(Box::new(e)))?;
    let executable = std::env::current_exe()?;
    #[cfg(target_os = "macos")]
    {
        use std::io::Write;
        let app = executable
            .ancestors()
            .find(|path| path.extension().is_some_and(|ext| ext == "app"))
            .ok_or_else(|| {
                crate::Error::Connection("run the updater from an installed app bundle".into())
            })?;
        let parent = app
            .parent()
            .ok_or_else(|| crate::Error::Connection("missing installation directory".into()))?;
        let probe = tempfile::Builder::new()
            .prefix(".update-probe-")
            .tempdir_in(parent)?;
        drop(probe);
        let version = download.update().channel().version.clone();
        let artifact = download
            .persist()
            .map_err(|e| crate::Error::Operation(Box::new(e)))?;
        let script_path = artifact.with_extension("sh");
        let mut script = std::fs::File::create(&script_path)?;
        script.write_all(include_bytes!("../../../tools/macos/apply-update.sh"))?;
        script.sync_all()?;
        let log = std::fs::File::create(artifact.with_extension("log"))?;
        std::process::Command::new("/bin/sh")
            .arg(&script_path)
            .arg(&artifact)
            .arg(app)
            .arg(std::process::id().to_string())
            .arg(crate::build_config().application_id)
            .arg(version)
            .stdin(std::process::Stdio::null())
            .stdout(log.try_clone()?)
            .stderr(log)
            .spawn()?;
        Ok(())
    }
    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;
        let directory = executable
            .parent()
            .ok_or_else(|| crate::Error::Connection("missing install directory".into()))?;
        let install_directory = if directory.file_name().is_some_and(|name| name == "desktop") {
            directory.parent().unwrap_or(directory)
        } else {
            directory
        };
        let artifact = download
            .persist()
            .map_err(|e| crate::Error::Operation(Box::new(e)))?;
        let script = artifact.with_extension("ps1");
        std::fs::write(
            &script,
            include_bytes!("../../../tools/release/apply-windows.ps1"),
        )?;
        std::process::Command::new("powershell.exe")
            .args([
                "-NoProfile",
                "-NonInteractive",
                "-ExecutionPolicy",
                "Bypass",
                "-File",
            ])
            .arg(&script)
            .arg("-Installer")
            .arg(&artifact)
            .arg("-InstallDirectory")
            .arg(install_directory)
            .arg("-Application")
            .arg(&executable)
            .arg("-ApplicationId")
            .arg(crate::build_config().application_id)
            .arg("-ParentProcess")
            .arg(std::process::id().to_string())
            .creation_flags(0x08000000 | 0x00000200)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn()?;
        Ok(())
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        let _ = executable;
        Err(crate::Error::Connection(
            "installer handoff is unsupported on this platform".into(),
        ))
    }
}

struct State {
    runtime: tokio::runtime::Runtime,
    updater: Option<Updater>,
    available: Option<AvailableUpdate>,
    downloaded: Option<DownloadedUpdate>,
    directory: PathBuf,
}

/// Opaque, thread-safe updater. Serialize requests and destroy after all requests finish.
pub struct KdUpdater(Mutex<State>);

impl KdUpdater {
    /// Creates an updater without opening device identity or hosting a session.
    pub fn new() -> crate::Result<Self> {
        let directory = crate::default_data_dir(false)?.join("updates");
        std::fs::create_dir_all(&directory)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&directory, std::fs::Permissions::from_mode(0o700))?;
        }
        Ok(Self(Mutex::new(State {
            runtime: tokio::runtime::Builder::new_multi_thread()
                .worker_threads(1)
                .enable_all()
                .build()?,
            updater: Updater::from_build().ok(),
            available: None,
            downloaded: None,
            directory,
        })))
    }

    /// Runs 0=configuration, 1=check, 2=download, 3=install on a blocking thread.
    pub fn request(
        &self,
        operation: u32,
        active_sessions: u32,
        proxy: Option<&crate::ProxyConfig>,
    ) -> crate::Result<Value> {
        let mut state = self
            .0
            .lock()
            .map_err(|_| crate::Error::Connection("updater lock poisoned".into()))?;
        if operation == 0 {
            return Ok(
                json!({"enabled":state.updater.is_some(), "brand":crate::build_config(), "version":env!("CARGO_PKG_VERSION")}),
            );
        }
        let updater = state
            .updater
            .as_ref()
            .ok_or_else(|| crate::Error::Operation(Box::new(Error::Disabled)))?;
        let convert = |error| match error {
            Error::Proxy(error) => error.into(),
            error => crate::Error::Operation(Box::new(error)),
        };
        match operation {
            1 => {
                let available = state
                    .runtime
                    .block_on(updater.check_with_proxy(proxy))
                    .map_err(convert)?;
                let retained = state.downloaded.as_ref().is_some_and(|download| {
                    available.as_ref().is_some_and(|update| {
                        download.update().channel().version == update.channel().version
                            && download.update().artifact().sha256 == update.artifact().sha256
                            && download.update().artifact().size == update.artifact().size
                    })
                });
                let value = json!({"available":available,"downloaded":retained});
                state.available = available;
                if !retained {
                    state.downloaded = None;
                }
                Ok(value)
            }
            2 => {
                let update = state
                    .available
                    .as_ref()
                    .ok_or_else(|| crate::Error::Connection("check for an update first".into()))?;
                let downloaded = state
                    .runtime
                    .block_on(updater.download_with_proxy(update, &state.directory, proxy))
                    .map_err(convert)?;
                state.downloaded = Some(downloaded);
                Ok(json!({"downloaded":true}))
            }
            3 => {
                if active_sessions != 0 {
                    return Err(crate::Error::Connection(
                        "end active sessions before updating".into(),
                    ));
                }
                let download = state
                    .downloaded
                    .take()
                    .ok_or_else(|| crate::Error::Connection("download the update first".into()))?;
                install(download, active_sessions as usize)?;
                Ok(json!({"installing":true}))
            }
            _ => Err(crate::Error::Connection("unknown updater operation".into())),
        }
    }
}

/// Creates an updater without opening device identity or hosting a session.
#[unsafe(no_mangle)]
pub extern "C" fn kd_updater_create() -> *mut KdUpdater {
    std::panic::catch_unwind(KdUpdater::new)
        .ok()
        .and_then(std::result::Result::ok)
        .map_or(std::ptr::null_mut(), |state| Box::into_raw(Box::new(state)))
}

/// Runs 0=configuration, 1=check, 2=download, 3=install. Returns owned JSON;
/// free with kd_string_free. Check/download block and belong on a worker thread.
///
/// # Safety
/// The pointer must come from kd_updater_create and remain alive for the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_updater_request(
    pointer: *mut KdUpdater,
    operation: u32,
    active_sessions: u32,
) -> *mut c_char {
    let result = std::panic::catch_unwind(|| {
        // SAFETY: guaranteed by this exported function's caller.
        let updater = unsafe { pointer.as_ref() }
            .ok_or_else(|| crate::Error::Connection("null updater".into()))?;
        updater.request(operation, active_sessions, None)
    });
    let value = match result {
        Ok(Ok(value)) => json!({"ok":true,"result":value}),
        Ok(Err(error)) => json!({"ok":false,"error":error.to_string()}),
        Err(_) => json!({"ok":false,"error":"updater panicked"}),
    };
    CString::new(value.to_string()).map_or(std::ptr::null_mut(), CString::into_raw)
}

/// Destroys an updater and removes any uninstalled temporary download.
///
/// # Safety
/// The pointer must be null or a live updater with no requests in flight, and
/// must not be used again after this function returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_updater_destroy(pointer: *mut KdUpdater) {
    if !pointer.is_null() {
        // SAFETY: caller transfers exclusive ownership back to Rust.
        drop(unsafe { Box::from_raw(pointer) });
    }
}
