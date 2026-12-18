//! Interactive desktop input capture. Monitoring never suppresses local input.

use std::{
    sync::mpsc::{self, Receiver, SyncSender},
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    thread::JoinHandle,
    time::Instant,
};

use crate::{HidUsage, MouseButton, ScrollUnit, mapping};

#[cfg(target_os = "macos")]
mod macos;
#[cfg(target_os = "windows")]
mod windows;
#[cfg(target_os = "macos")]
use macos as platform;
#[cfg(target_os = "windows")]
use windows as platform;

#[cfg(any(target_os = "macos", target_os = "windows"))]
pub(crate) const INJECTED_TAG: u32 = 0x4b44_4950;

/// Maximum time a capture owner may go without renewing its lease.
pub const LEASE_TIMEOUT: std::time::Duration = std::time::Duration::from_millis(500);

/// Operating-system permission for global capture.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Permission {
    /// Both required permissions are present.
    Granted,
    /// Accessibility is missing.
    NeedAccessibility,
    /// Input Monitoring is missing.
    NeedInputMonitoring,
    /// Both permissions are missing.
    NeedBoth,
    /// This platform does not request capture permissions.
    NotApplicable,
}

/// Observable safety conditions on the current desktop.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct Status {
    /// This OS implements capture.
    pub supported: bool,
    /// Local capture permission.
    pub permission: Permission,
    /// macOS Secure Input is active.
    /// On Windows, the foreground process has higher integrity or the comparison is unavailable.
    pub secure_input: bool,
    /// The interactive desktop is unavailable or locked.
    pub locked: bool,
}

/// A cursor position in the OS desktop coordinate space.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Point {
    /// Horizontal coordinate.
    pub x: f64,
    /// Vertical coordinate.
    pub y: f64,
}

/// Non-intercepting cursor and shortcut state.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Cursor {
    /// Current desktop position.
    pub point: Point,
    /// USB keyboard modifier mask.
    pub modifiers: u8,
    /// Ctrl+Alt+Shift+1 through 4, if currently pressed.
    pub switch_slot: Option<u8>,
    /// At least one pointer button is held locally.
    pub dragging: bool,
}

/// A platform-independent emergency release chord.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct Hotkey {
    modifiers: u8,
    key: HidUsage,
}

impl Default for Hotkey {
    fn default() -> Self {
        Self {
            modifiers: 0b0111,
            key: HidUsage::keyboard(0x29),
        }
    }
}

impl Hotkey {
    /// Parses a chord such as Ctrl+Alt+Shift+Esc or Ctrl+F12.
    pub fn parse(value: &str) -> Result<Self, Error> {
        let mut modifiers = 0;
        let mut keys = value.split('+').peekable();
        while let Some(part) = keys.next() {
            let part = part.trim();
            if keys.peek().is_some() {
                let bit = match part.to_ascii_lowercase().as_str() {
                    "ctrl" | "control" => 1,
                    "shift" => 2,
                    "alt" | "option" => 4,
                    "meta" | "super" | "command" | "cmd" => 8,
                    _ => return Err(Error::InvalidHotkey),
                };
                if modifiers & bit != 0 {
                    return Err(Error::InvalidHotkey);
                }
                modifiers |= bit;
            } else {
                let code = match part.to_ascii_lowercase().as_str() {
                    "esc" | "escape" => "Escape".to_owned(),
                    "space" => "Space".to_owned(),
                    _ if part.len() == 1 && part.as_bytes()[0].is_ascii_alphabetic() => {
                        format!("Key{}", part.to_ascii_uppercase())
                    }
                    _ if part.len() == 1 && part.as_bytes()[0].is_ascii_digit() => {
                        format!("Digit{part}")
                    }
                    _ => part.to_owned(),
                };
                let key = mapping::code_to_hid(&code)
                    .filter(|key| !key.is_modifier() && key.page() == 7)
                    .ok_or(Error::InvalidHotkey)?;
                if modifiers == 0 {
                    return Err(Error::InvalidHotkey);
                }
                return Ok(Self { modifiers, key });
            }
        }
        Err(Error::InvalidHotkey)
    }

    #[cfg(any(target_os = "macos", target_os = "windows", test))]
    fn matches(self, key: HidUsage, modifiers: u8) -> bool {
        self.key == key && self.modifiers == collapsed(modifiers)
    }
}

#[cfg(any(target_os = "macos", target_os = "windows", test))]
fn collapsed(mask: u8) -> u8 {
    (mask & 0x0f) | (mask >> 4)
}

/// Reason the native backend has returned control.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Release {
    /// Emergency hotkey was pressed.
    Hotkey,
    /// A desktop switch, lock or system sleep started.
    Desktop,
    /// Secure Input, a missing hook or an overloaded input path.
    CaptureLost,
}

/// Captured physical input. No events are emitted while only monitoring.
#[derive(Clone, Debug, PartialEq)]
pub enum Event {
    /// Relative mouse movement.
    Motion { dx: i32, dy: i32 },
    /// Button press or release.
    Button { button: MouseButton, down: bool },
    /// Wheel or trackpad scroll.
    Wheel { dx: f64, dy: f64, unit: ScrollUnit },
    /// Physical key edge with source-native codes and optional translated scalar.
    Key {
        usage: HidUsage,
        down: bool,
        modifiers: u8,
        scan_code: u32,
        virtual_key: u32,
        character: Option<char>,
    },
    /// Ctrl+Alt+Shift+1 through 4 while captured.
    Switch(u8),
    /// Hardware is local again. No more input events follow.
    Released(Release),
}

/// Failure to obtain exclusive input capture.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// The OS does not implement capture.
    #[error("global input capture is unsupported")]
    Unsupported,
    /// The OS denied a necessary permission.
    #[error("global input capture permission is missing: {0:?}")]
    Permission(Permission),
    /// The active desktop does not allow capture.
    #[error("the interactive desktop is unavailable")]
    Desktop,
    /// Secure Input prevents complete keyboard capture.
    #[error("secure keyboard input is active")]
    SecureInput,
    /// Another capture or pointer lock is active.
    #[error("input capture is already in use")]
    Busy,
    /// The requested release shortcut is invalid.
    #[error("invalid release hotkey")]
    InvalidHotkey,
    /// The native capture API failed.
    #[error("input capture: {0}")]
    Os(#[from] std::io::Error),
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
struct Settings {
    hotkey: Hotkey,
    anchor: Point,
    modifiers: u8,
    #[cfg(windows)]
    clip_cursor: bool,
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
struct Events {
    input: SyncSender<Event>,
    released: SyncSender<Release>,
    lease: Arc<Lease>,
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
impl Events {
    fn expired(&self) -> bool {
        self.lease.age() >= LEASE_TIMEOUT
    }

    fn push(&self, event: Event) -> Result<(), Release> {
        self.input.try_send(event).map_err(|_| Release::CaptureLost)
    }

    fn released(&self, reason: Release) {
        let _ = self.released.try_send(reason);
    }
}

struct Lease {
    since: Instant,
    renewed: AtomicU64,
}

impl Lease {
    fn elapsed(&self) -> u64 {
        self.since.elapsed().as_millis() as u64
    }
    #[cfg(any(target_os = "macos", target_os = "windows"))]
    fn age(&self) -> std::time::Duration {
        std::time::Duration::from_millis(
            self.elapsed()
                .saturating_sub(self.renewed.load(Ordering::Acquire)),
        )
    }
}

/// Keeps the capture worker usable even if its owner stalls.
/// Active capture. Dropping it joins the worker and restores the cursor.
pub struct Capture {
    stop: SyncSender<Option<Point>>,
    worker: Option<JoinHandle<()>>,
    input: Receiver<Event>,
    released: Receiver<Release>,
    lease: Arc<Lease>,
}

impl Capture {
    /// Starts capturing at the current cursor position and waits for native setup.
    pub fn start(hotkey: Hotkey) -> Result<Self, Error> {
        #[cfg(not(any(target_os = "macos", target_os = "windows")))]
        {
            let _ = hotkey;
            Err(Error::Unsupported)
        }
        #[cfg(any(target_os = "macos", target_os = "windows"))]
        return Self::start_with_status(
            hotkey,
            status(),
            #[cfg(windows)]
            true,
        );
    }

    /// Starts capture in a LocalSystem desktop helper on the default input desktop.
    #[cfg(windows)]
    pub fn start_for_service(hotkey: Hotkey) -> Result<Self, Error> {
        Self::start_with_status(hotkey, service_status(), false)
    }

    #[cfg(any(target_os = "macos", target_os = "windows"))]
    fn start_with_status(
        hotkey: Hotkey,
        status: Status,
        #[cfg(windows)] clip_cursor: bool,
    ) -> Result<Self, Error> {
        if !matches!(
            status.permission,
            Permission::Granted | Permission::NotApplicable
        ) {
            return Err(Error::Permission(status.permission));
        }
        if status.locked {
            return Err(Error::Desktop);
        }
        if status.secure_input {
            return Err(Error::SecureInput);
        }
        let cursor = cursor().ok_or(Error::Desktop)?;
        if cursor.dragging {
            return Err(Error::Busy);
        }
        let settings = Settings {
            hotkey,
            anchor: cursor.point,
            modifiers: cursor.modifiers,
            #[cfg(windows)]
            clip_cursor,
        };
        let (stop, commands) = mpsc::sync_channel(1);
        let (events, input) = mpsc::sync_channel(512);
        let (released_tx, released) = mpsc::sync_channel(1);
        let (ready, started) = mpsc::sync_channel(1);
        let lease = Arc::new(Lease {
            since: Instant::now(),
            renewed: AtomicU64::new(0),
        });
        let worker_lease = lease.clone();
        let worker = std::thread::Builder::new()
            .name("input.capture".into())
            .spawn(move || {
                let events = Events {
                    input: events,
                    released: released_tx,
                    lease: worker_lease,
                };
                platform::run(settings, &events, &commands, ready);
            })?;
        let capture = Self {
            stop,
            worker: Some(worker),
            input,
            released,
            lease,
        };
        started
            .recv()
            .map_err(|error| Error::Os(std::io::Error::other(error)))??;
        Ok(capture)
    }

    /// Renews the local capture lease. Without a renewal, capture returns to the desktop.
    pub fn renew(&self) {
        self.lease
            .renewed
            .store(self.lease.elapsed(), Ordering::Release);
    }

    /// Reads the next event without blocking. Local release takes priority over queued input.
    pub fn try_event(&self) -> Option<Event> {
        if let Ok(reason) = self.released.try_recv() {
            return Some(Event::Released(reason));
        }
        match self.input.try_recv() {
            Ok(event) => {
                #[cfg(target_os = "windows")]
                let event = platform::translate(event);
                Some(event)
            }
            Err(mpsc::TryRecvError::Disconnected) => Some(Event::Released(Release::CaptureLost)),
            Err(mpsc::TryRecvError::Empty) => None,
        }
    }

    /// Stops capture and optionally moves the cursor to a desktop coordinate.
    pub fn stop(mut self, restore: Option<Point>) {
        self.finish(restore);
    }

    fn finish(&mut self, restore: Option<Point>) {
        if let Some(worker) = self.worker.take() {
            let _ = self.stop.try_send(restore);
            let _ = worker.join();
        }
    }
}

impl Drop for Capture {
    fn drop(&mut self) {
        self.finish(None);
    }
}

/// Current permission and desktop safety state.
pub fn status() -> Status {
    #[cfg(any(target_os = "macos", target_os = "windows"))]
    return platform::status();
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    Status {
        supported: false,
        permission: Permission::NotApplicable,
        secure_input: false,
        locked: false,
    }
}

/// Safety status for a LocalSystem helper whose ability to capture is verified by hooks.
#[cfg(windows)]
pub fn service_status() -> Status {
    windows::service_status()
}

/// Asks macOS for permission to listen to other applications' input.
#[cfg(target_os = "macos")]
pub fn request_input_monitoring() {
    platform::request_input_monitoring();
}

/// Reads cursor position without intercepting input.
pub fn cursor() -> Option<Cursor> {
    #[cfg(any(target_os = "macos", target_os = "windows"))]
    return platform::cursor();
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    None
}

/// Converts a relative display pixel to the coordinate expected by the capture backend.
pub fn desktop_point(display: crate::DisplayGeometry, x: f64, y: f64) -> Point {
    let scale = if cfg!(target_os = "macos") {
        display.scale_factor
    } else {
        1.0
    };
    Point {
        x: display.origin_x + x / scale,
        y: display.origin_y + y / scale,
    }
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
fn shortcut(key: HidUsage, modifiers: u8) -> Option<u8> {
    (collapsed(modifiers) == 0b0111 && key.page() == 7 && (0x1e..=0x21).contains(&key.usage()))
        .then(|| key.usage() as u8 - 0x1e)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(target_os = "macos")]
    #[test]
    fn observes_permissions_without_capturing() {
        let state = status();
        assert!(state.supported);
        eprintln!(
            "capture permissions: {:?}, secure input: {}, desktop locked: {}",
            state.permission, state.secure_input, state.locked
        );
        if state.permission != Permission::Granted {
            assert!(matches!(
                Capture::start(Hotkey::default()),
                Err(Error::Permission(_))
            ));
        }
    }

    #[test]
    fn release_chord_accepts_either_side_and_rejects_other_modifiers() {
        let hotkey = Hotkey::parse("Ctrl+Alt+Shift+Esc").unwrap();
        assert_eq!(hotkey, Hotkey::default());
        assert!(hotkey.matches(HidUsage::keyboard(0x29), 0x52));
        assert!(!hotkey.matches(HidUsage::keyboard(0x29), 0x5a));
        assert!(Hotkey::parse("Escape").is_err());
        assert!(Hotkey::parse("Ctrl+Control+Escape").is_err());
    }
}
