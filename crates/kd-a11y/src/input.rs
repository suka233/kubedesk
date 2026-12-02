use crate::{Error, Result, platform, platform_error};
use std::{
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
        mpsc,
    },
    thread,
    time::{Duration, Instant},
};

/// Available input observation granularity.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InputMode {
    /// Native hardware events, with injected and unknown sources filtered out.
    NativeEvents,
    /// macOS permission fallback: HID idle time only, without individual events.
    HardwareIdlePolling,
}

/// The category of a hardware event. Key contents are deliberately not collected.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InputKind {
    /// Key press, release, or modifier change.
    Keyboard,
    /// Pointer button press or release.
    Button,
    /// Pointer movement.
    Motion,
    /// Scroll wheel or touchpad scrolling.
    Scroll,
    /// Activity inferred from a hardware idle-time reset; no event detail exists.
    Activity,
}

/// One observed hardware input, timestamped with the process's monotonic clock.
#[derive(Clone, Copy, Debug)]
pub struct InputEvent {
    /// Most recent observable hardware event time.
    pub time: Instant,
    /// Input category, without key contents or pointer coordinates.
    pub kind: InputKind,
}

/// Observation counters and the last known hardware input time.
#[derive(Clone, Debug, Default)]
pub struct InputStatistics {
    /// `None` until hardware input is observed or HID idle time is sampled.
    pub last_input: Option<Instant>,
    /// Latest input observation that could not be correlated with native hooks.
    /// This is an activity signal without proof of a hardware source.
    pub unattributed_input: Option<Instant>,
    /// Accepted hardware events (polling counts detected activity resets).
    pub hardware_events: u64,
    /// Events rejected because the OS marked them as injected.
    pub injected_events: u64,
    /// Input observations whose source could not be established.
    pub unknown_events: u64,
    /// Accepted events dropped from the bounded stream because it was full.
    pub dropped_events: u64,
    /// Fatal listener failure, if the worker exited after startup.
    pub failure: Option<String>,
}

#[derive(Clone, Copy)]
pub(crate) enum Origin {
    Hardware,
    Injected,
    Unknown,
}

#[derive(Clone)]
pub(crate) struct Recorder {
    statistics: Arc<Mutex<InputStatistics>>,
    sender: mpsc::SyncSender<InputEvent>,
}

impl Recorder {
    #[cfg(target_os = "windows")]
    pub fn unattributed(&self) {
        let mut statistics = self.statistics.lock().unwrap_or_else(|e| e.into_inner());
        statistics.unknown_events = statistics.unknown_events.saturating_add(1);
        statistics.unattributed_input = Some(Instant::now());
    }
    pub fn record(&self, origin: Origin, kind: InputKind) {
        let mut statistics = self.statistics.lock().unwrap_or_else(|e| e.into_inner());
        match origin {
            Origin::Injected => {
                statistics.injected_events = statistics.injected_events.saturating_add(1);
                return;
            }
            Origin::Unknown => {
                statistics.unknown_events = statistics.unknown_events.saturating_add(1);
                return;
            }
            Origin::Hardware => {}
        }
        let event = InputEvent {
            time: Instant::now(),
            kind,
        };
        statistics.last_input = Some(event.time);
        statistics.hardware_events = statistics.hardware_events.saturating_add(1);
        if let Err(mpsc::TrySendError::Full(_)) = self.sender.try_send(event) {
            statistics.dropped_events = statistics.dropped_events.saturating_add(1);
        }
    }

    #[cfg(target_os = "macos")]
    pub fn sample_idle(&self, idle: f64) {
        let Some(time) = Duration::try_from_secs_f64(idle)
            .ok()
            .and_then(|duration| Instant::now().checked_sub(duration))
        else {
            return;
        };
        let mut statistics = self.statistics.lock().unwrap_or_else(|e| e.into_inner());
        if statistics.last_input.is_some_and(|previous| {
            time.saturating_duration_since(previous) > Duration::from_millis(5)
        }) {
            // Polling cannot recover separate events or their categories.
            statistics.last_input = Some(time);
            statistics.hardware_events = statistics.hardware_events.saturating_add(1);
            if let Err(mpsc::TrySendError::Full(_)) = self.sender.try_send(InputEvent {
                time,
                kind: InputKind::Activity,
            }) {
                statistics.dropped_events = statistics.dropped_events.saturating_add(1);
            }
        }
        if statistics.last_input.is_none() {
            statistics.last_input = Some(time);
        }
    }

    pub fn fail(&self, error: Error) {
        tracing::warn!(%error, "hardware input listener stopped");
        self.statistics
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .failure = Some(error.to_string());
    }
}

/// A bounded background hardware-input stream and an always-current idle timestamp.
///
/// OS metadata distinguishes normal user-space injection. Privileged drivers,
/// virtual HID devices, or a compromised display server can impersonate hardware;
/// this is a cooperative activity signal, not a security attestation.
pub struct InputMonitor {
    mode: InputMode,
    statistics: Arc<Mutex<InputStatistics>>,
    receiver: mpsc::Receiver<InputEvent>,
    stop: Arc<AtomicBool>,
    active: Arc<AtomicBool>,
    worker: Option<thread::JoinHandle<()>>,
}

impl InputMonitor {
    /// Starts a listener. On macOS, denied event-tap access selects HID polling.
    pub fn start() -> Result<Self> {
        Self::start_with(platform::watch_input)
    }

    /// Starts provenance-aware observation, returning an error if it is unavailable.
    pub fn start_native() -> Result<Self> {
        #[cfg(target_os = "macos")]
        let observe = platform::watch_native_input;
        #[cfg(not(target_os = "macos"))]
        let observe = platform::watch_input;
        Self::start_with(observe)
    }

    fn start_with(
        observe: impl FnOnce(Recorder, Arc<AtomicBool>, mpsc::SyncSender<Result<InputMode>>)
        + Send
        + 'static,
    ) -> Result<Self> {
        let statistics = Arc::new(Mutex::new(InputStatistics::default()));
        let (sender, receiver) = mpsc::sync_channel(256);
        let recorder = Recorder {
            statistics: statistics.clone(),
            sender,
        };
        let stop = Arc::new(AtomicBool::new(false));
        let stopped = stop.clone();
        let active = Arc::new(AtomicBool::new(true));
        let running = active.clone();
        let (ready, started) = mpsc::sync_channel(1);
        let worker = thread::Builder::new()
            .name("a11y.input".into())
            .spawn(move || {
                observe(recorder, stopped, ready);
                running.store(false, Ordering::Release);
            })
            .map_err(platform_error)?;
        let mode = match started.recv().unwrap_or(Err(Error::WorkerStopped)) {
            Ok(mode) => mode,
            Err(error) => {
                stop.store(true, Ordering::Release);
                worker.thread().unpark();
                let _ = worker.join();
                return Err(error);
            }
        };
        Ok(Self {
            mode,
            statistics,
            receiver,
            stop,
            active,
            worker: Some(worker),
        })
    }

    /// Reports the actual observation mode selected at startup.
    pub fn mode(&self) -> InputMode {
        self.mode
    }

    /// Returns counters and the most recent hardware timestamp, even if the stream is full.
    pub fn statistics(&self) -> InputStatistics {
        self.statistics
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }

    /// Returns whether the listener thread is still running.
    pub fn is_active(&self) -> bool {
        self.active.load(Ordering::Acquire)
    }

    /// Waits for a hardware event. Injected and unknown events are never returned.
    pub fn recv_timeout(
        &self,
        timeout: Duration,
    ) -> std::result::Result<InputEvent, mpsc::RecvTimeoutError> {
        self.receiver.recv_timeout(timeout)
    }

    /// Reads the next queued hardware event without blocking.
    pub fn try_recv(&self) -> std::result::Result<InputEvent, mpsc::TryRecvError> {
        self.receiver.try_recv()
    }
}

impl Drop for InputMonitor {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(worker) = self.worker.take() {
            worker.thread().unpark();
            if worker.join().is_err() {
                tracing::warn!("hardware input worker panicked");
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(target_os = "windows")]
    #[test]
    fn unattributed_input_does_not_claim_a_hardware_source() {
        let statistics = Arc::new(Mutex::new(InputStatistics::default()));
        let (sender, receiver) = mpsc::sync_channel(1);
        let recorder = Recorder {
            statistics: statistics.clone(),
            sender,
        };
        recorder.unattributed();
        let statistics = statistics.lock().unwrap();
        assert!(statistics.last_input.is_none());
        assert!(statistics.unattributed_input.is_some());
        assert_eq!(statistics.hardware_events, 0);
        assert_eq!(statistics.unknown_events, 1);
        assert!(receiver.try_recv().is_err());
    }

    #[test]
    fn injections_and_unknown_sources_never_change_the_hardware_clock() {
        let statistics = Arc::new(Mutex::new(InputStatistics::default()));
        let (sender, receiver) = mpsc::sync_channel(1);
        let recorder = Recorder {
            statistics: statistics.clone(),
            sender,
        };
        recorder.record(Origin::Injected, InputKind::Motion);
        recorder.record(Origin::Unknown, InputKind::Keyboard);
        assert!(receiver.try_recv().is_err());
        assert!(statistics.lock().unwrap().last_input.is_none());
        recorder.record(Origin::Hardware, InputKind::Button);
        let first = receiver.recv().unwrap();
        recorder.record(Origin::Hardware, InputKind::Keyboard);
        recorder.record(Origin::Hardware, InputKind::Motion);
        let statistics = statistics.lock().unwrap();
        assert_eq!(statistics.hardware_events, 3);
        assert_eq!(statistics.injected_events, 1);
        assert_eq!(statistics.unknown_events, 1);
        assert_eq!(statistics.dropped_events, 1);
        assert!(statistics.last_input.unwrap() >= first.time);
    }
}
