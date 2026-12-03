use std::{
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicBool, Ordering},
        mpsc,
    },
    thread,
    time::{Duration, Instant},
};

use tokio::sync::watch;

use super::{MatchStatus, Outcome};

type Action = Arc<dyn Fn() + Send + Sync>;

/// Serializes desktop changes across the native controls and the session.
pub(super) struct Recovery<D, C> {
    active: Mutex<Active<D, C>>,
    started: AtomicBool,
    result: OnceLock<Outcome<()>>,
    completed: watch::Sender<bool>,
    restore: fn(D) -> Outcome<()>,
    timeout: Duration,
    exit: Action,
}

struct Active<D, C> {
    desktop: Option<D>,
    controls: Option<C>,
}

impl<D: Send + 'static, C: Send + 'static> Recovery<D, C> {
    pub(super) fn start(
        desktop: D,
        primary: u32,
        present: impl FnOnce(u32, Action) -> C,
        restore: fn(D) -> Outcome<()>,
        timeout: Duration,
        exit: Action,
    ) -> Arc<Self> {
        let recovery = Arc::new(Self {
            active: Mutex::new(Active {
                desktop: Some(desktop),
                controls: None,
            }),
            started: AtomicBool::new(false),
            result: OnceLock::new(),
            completed: watch::channel(false).0,
            restore,
            timeout,
            exit,
        });
        let weak = Arc::downgrade(&recovery);
        let controls = present(
            primary,
            Arc::new(move || {
                if let Some(recovery) = weak.upgrade() {
                    // Cocoa events must never wait for a second restoration.
                    if !recovery.started.swap(true, Ordering::AcqRel) {
                        let _ = recovery.restore_once();
                    }
                }
            }),
        );
        {
            let mut active = recovery.active.lock().expect("desktop recovery");
            // A control can fire as soon as it is installed on the AppKit thread.
            if active.desktop.is_some() {
                active.controls = Some(controls);
            }
        }
        recovery
    }

    pub(super) fn with_desktop<T>(&self, work: impl FnOnce(&mut D) -> Outcome<T>) -> Outcome<T> {
        if self.started.load(Ordering::Acquire) {
            return Err(MatchStatus::NotFound);
        }
        let mut active = self.active.lock().expect("desktop recovery");
        if self.started.load(Ordering::Acquire) {
            return Err(MatchStatus::NotFound);
        }
        work(active.desktop.as_mut().expect("active desktop"))
    }

    pub(super) fn subscribe(&self) -> watch::Receiver<bool> {
        self.completed.subscribe()
    }

    pub(super) fn restore(&self) -> Outcome<()> {
        if self.started.swap(true, Ordering::AcqRel) {
            *self.result.wait()
        } else {
            self.restore_once()
        }
    }

    fn restore_once(&self) -> Outcome<()> {
        let deadline = Instant::now() + self.timeout;
        let (finished, timer) = mpsc::channel();
        let exit = self.exit.clone();
        let exiting = Arc::new(AtomicBool::new(false));
        let watchdog = exiting.clone();
        // The desktop journal is durable before the controls can be activated. The
        // watchdog needs neither the desktop mutex nor another filesystem operation.
        if let Err(error) = thread::Builder::new()
            .name("desktop-restore-watchdog".into())
            .spawn(move || {
                if timer
                    .recv_timeout(deadline.saturating_duration_since(Instant::now()))
                    .is_err()
                    && !watchdog.swap(true, Ordering::AcqRel)
                {
                    exit();
                }
            })
        {
            tracing::error!(%error, "could not start desktop restoration watchdog");
            exiting.store(true, Ordering::Release);
            (self.exit)();
        }

        let (desktop, controls) = {
            let mut active = self.active.lock().expect("desktop recovery");
            (
                active.desktop.take().expect("first desktop restoration"),
                active.controls.take(),
            )
        };
        let result = (self.restore)(desktop);
        drop(controls);
        if Instant::now() >= deadline && !exiting.swap(true, Ordering::AcqRel) {
            (self.exit)();
        }
        let _ = finished.send(());
        let _ = self.result.set(result);
        self.completed.send_replace(true);
        result
    }
}
