//! Update checking, verified downloads and platform installer handoff.

use std::{
    ffi::{CString, c_char},
    path::{Path, PathBuf},
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicU32, Ordering},
    },
    time::Duration,
};

#[cfg(any(windows, target_os = "macos", test))]
mod install_outcome;
#[cfg(target_os = "macos")]
mod macos;
#[cfg(windows)]
mod windows;
#[cfg(all(windows, feature = "unstable-internal"))]
pub(crate) use windows::{registered_directory, registered_executable, registration_complete};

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
    AvailableUpdate, CHECK_INTERVAL, Channel, DownloadedUpdate, Error, Result, Updater,
    file_error_code, is_newer, platform, verify_channel,
};

/// Desktop presentation after the installer exits.
#[derive(Clone, Copy)]
pub enum RestartMode {
    /// Open the main window.
    Window,
    /// Run in the tray or menu bar.
    Tray,
    /// Leave the desktop closed.
    Quit,
}

impl RestartMode {
    /// Interprets the desktop install operations, including explicit session shutdown.
    pub fn from_operation(operation: u32) -> Option<(Self, bool, Duration)> {
        let quiet = Duration::from_secs(3);
        Some(match operation {
            3 => (Self::Window, false, Duration::ZERO),
            8 => (Self::Tray, false, Duration::ZERO),
            9 => (Self::Quit, true, Duration::ZERO),
            14 => (Self::Window, true, Duration::ZERO),
            15 => (Self::Tray, true, Duration::ZERO),
            17 => (Self::Window, false, quiet),
            18 => (Self::Tray, false, quiet),
            _ => return None,
        })
    }

    #[cfg(any(windows, target_os = "macos"))]
    fn argument(self) -> &'static str {
        match self {
            Self::Window => "window",
            Self::Tray => "tray",
            Self::Quit => "quit",
        }
    }
}

/// Installs a verified artifact only after the caller has quiesced all session owners.
/// Returns after starting a detached worker; the caller must then exit normally.
pub fn install(download: DownloadedUpdate, active_sessions: usize) -> crate::Result<()> {
    if active_sessions != 0 {
        return Err(crate::Error::Operation(Box::new(Error::Busy)));
    }
    download
        .verify()
        .map_err(|error| crate::Error::Operation(Box::new(error)))?;
    handoff(&download, RestartMode::Window, None)?;
    download
        .persist()
        .map_err(|error| crate::Error::Operation(Box::new(error)))?;
    Ok(())
}

fn handoff(
    download: &DownloadedUpdate,
    mode: RestartMode,
    service_result: Option<&Path>,
) -> crate::Result<()> {
    let executable = std::env::current_exe()?;
    #[cfg(target_os = "macos")]
    {
        let _ = service_result;
        macos::handoff(download, &executable, mode)
    }
    #[cfg(target_os = "windows")]
    {
        let install_directory = windows::registered_directory()?;
        windows::handoff(
            download.path(),
            install_directory.as_deref(),
            &executable,
            &download.update().channel().version,
            mode,
            service_result,
            true,
        )
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        let _ = (download, executable, mode, service_result);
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
    #[cfg(windows)]
    offer: Option<kd_core::update::InstallerOffer>,
    directory: PathBuf,
}

impl State {
    #[cfg(windows)]
    fn installer_request(
        &mut self,
        operation: u32,
        active_sessions: u32,
        path: Option<&Path>,
    ) -> crate::Result<Value> {
        let update_error = |error| crate::Error::Operation(Box::new(error));
        match operation {
            4 => {
                let path = path.ok_or_else(|| update_error(Error::UnrecognizedInstaller))?;
                let offer = kd_core::update::InstallerOffer::open(path, &self.directory)
                    .map_err(update_error)?;
                let value = json!(offer);
                self.offer = Some(offer);
                Ok(value)
            }
            5 => {
                if active_sessions != 0 {
                    return Err(update_error(Error::Busy));
                }
                let offer = self
                    .offer
                    .take()
                    .ok_or_else(|| crate::Error::Connection("open an installer first".into()))?;
                if let Err(error) = windows::handoff_registered(offer.path(), offer.version()) {
                    self.offer = Some(offer);
                    return Err(error);
                }
                offer.persist();
                Ok(json!({"installing":true}))
            }
            6 => {
                self.offer = None;
                Ok(json!({}))
            }
            7 => Ok(json!({"outcome":install_outcome::take(&self.directory)?})),
            _ => Err(crate::Error::Connection("unknown updater operation".into())),
        }
    }

    #[cfg(not(windows))]
    fn installer_request(&mut self, _: u32, _: u32, _: Option<&Path>) -> crate::Result<Value> {
        Err(crate::Error::Unsupported("installer offers"))
    }
}

/// Opaque, thread-safe updater. Serialize requests and destroy after all requests finish.
pub struct KdUpdater {
    state: Mutex<State>,
    progress: AtomicU32,
    cancel_download: tokio::sync::Notify,
}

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
        Ok(Self {
            state: Mutex::new(State {
                runtime: tokio::runtime::Builder::new_multi_thread()
                    .worker_threads(1)
                    .enable_all()
                    .build()?,
                updater: Updater::from_build().ok(),
                available: None,
                downloaded: None,
                #[cfg(windows)]
                offer: None,
                directory,
            }),
            progress: AtomicU32::new(0),
            cancel_download: tokio::sync::Notify::new(),
        })
    }

    /// Runs 0=configuration, 1=check, 2=download, 3=install on a blocking thread.
    pub fn request(
        &self,
        operation: u32,
        active_sessions: u32,
        proxy: Option<&str>,
    ) -> crate::Result<Value> {
        self.request_with_installer(operation, active_sessions, proxy, None)
    }

    /// Also handles 4=open installer at `path`, 5=install offer, 6=dismiss and 7=take outcome.
    pub fn request_with_installer(
        &self,
        operation: u32,
        active_sessions: u32,
        proxy: Option<&str>,
        path: Option<&Path>,
    ) -> crate::Result<Value> {
        match operation {
            10 => {
                return Ok(
                    json!({"progress":f32::from_bits(self.progress.load(Ordering::Relaxed))}),
                );
            }
            11 => {
                self.cancel_download.notify_one();
                return Ok(json!({}));
            }
            12 => {
                let (active, idle) = session_gate().activity();
                return Ok(json!({"active":active, "idleMillis":idle.as_millis()}));
            }
            13 => {
                return Ok(json!({
                    "locked":session_gate().lock_for_update(true, Duration::ZERO)
                }));
            }
            19 => {
                return Ok(json!({
                    "locked":session_gate().lock_for_update(false, Duration::from_secs(3))
                }));
            }
            _ => {}
        }
        if let Some((mode, _, _)) = RestartMode::from_operation(operation) {
            return self.request_install(active_sessions, mode, |_, _| Ok(None));
        }
        let mut state = self.lock_state()?;
        if operation == 0 {
            return Ok(
                json!({"enabled":state.updater.is_some(), "brand":crate::build_config(), "version":env!("CARGO_PKG_VERSION")}),
            );
        }
        if (4..=7).contains(&operation) {
            #[cfg(target_os = "macos")]
            if operation == 7 {
                return Ok(json!({"outcome":install_outcome::take(&state.directory)?}));
            }
            return state.installer_request(operation, active_sessions, path);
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
                let proxy = proxy.map(str::parse).transpose()?;
                let check = state
                    .runtime
                    .block_on(updater.check_with_details(proxy.as_ref()))
                    .map_err(convert)?;
                let available = check.available;
                let retained = state.downloaded.as_ref().is_some_and(|download| {
                    available.as_ref().is_some_and(|update| {
                        download.update().channel().version == update.channel().version
                            && download.update().artifact().sha256 == update.artifact().sha256
                            && download.update().artifact().size == update.artifact().size
                    })
                });
                let value = json!({"available":available,"downloaded":retained,"currentNotes":check.current_notes});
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
                self.progress.store(0, Ordering::Relaxed);
                let downloaded = state.runtime.block_on(async {
                    tokio::select! {
                        biased;
                        _ = self.cancel_download.notified() => Err(Error::Cancelled),
                        result = updater.download_with_progress(update, &state.directory, proxy, |progress| {
                            self.progress.store((progress as f32).to_bits(), Ordering::Relaxed);
                        }) => result,
                    }
                }).map_err(convert)?;
                state.downloaded = Some(downloaded);
                Ok(json!({"downloaded":true}))
            }
            _ => Err(crate::Error::Connection("unknown updater operation".into())),
        }
    }

    fn lock_state(&self) -> crate::Result<std::sync::MutexGuard<'_, State>> {
        self.state
            .lock()
            .map_err(|_| crate::Error::Connection("updater lock poisoned".into()))
    }

    /// Hands off an authenticated download after any platform service has accepted it.
    pub fn request_install(
        &self,
        active_sessions: u32,
        mode: RestartMode,
        service_handoff: impl FnOnce(
            &DownloadedUpdate,
            &tokio::runtime::Runtime,
        ) -> crate::Result<Option<PathBuf>>,
    ) -> crate::Result<Value> {
        if active_sessions != 0 {
            return Err(crate::Error::Operation(Box::new(Error::Busy)));
        }
        let mut state = self.lock_state()?;
        let download = state
            .downloaded
            .as_ref()
            .ok_or_else(|| crate::Error::Connection("download the update first".into()))?;
        download
            .verify()
            .map_err(|error| crate::Error::Operation(Box::new(error)))?;
        let service_result = service_handoff(download, &state.runtime)?;
        handoff(download, mode, service_result.as_deref())?;
        if let Some(download) = state.downloaded.take() {
            download
                .persist()
                .map_err(|error| crate::Error::Operation(Box::new(error)))?;
        }
        Ok(json!({"installing":true}))
    }

    /// Runs a platform service query on the updater's I/O runtime.
    pub fn query_service<T>(
        &self,
        query: impl std::future::Future<Output = T>,
    ) -> crate::Result<T> {
        Ok(self.lock_state()?.runtime.block_on(query))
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
