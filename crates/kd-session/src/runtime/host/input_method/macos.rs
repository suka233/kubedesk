use std::{
    cell::RefCell,
    sync::{
        OnceLock,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};

use dispatch2::DispatchQueue;
use kd_input::macos_input_source::{
    InputSourceObserver, KeyboardInputSource, KeyboardInputSources,
};
use kd_proto::v1::InputSource;
use objc2::MainThreadMarker;
use tokio::sync::{oneshot, watch};

use super::sources::{Backend, LocalLease, Sources};

struct SystemSources {
    keyboards: KeyboardInputSources,
    _observer: Option<InputSourceObserver>,
}

impl Backend for SystemSources {
    type Source = KeyboardInputSource;

    fn current(&self) -> Option<Self::Source> {
        self.keyboards.current()
    }

    fn ascii(&self) -> Option<Self::Source> {
        self.keyboards.ascii()
    }

    fn enabled_keyboards(&self) -> Vec<Self::Source> {
        self.keyboards.enabled_keyboards()
    }

    fn describe(&self, source: &Self::Source) -> Option<InputSource> {
        let source = self.keyboards.describe(source)?;
        Some(InputSource {
            id: source.id,
            localized_name: source.localized_name,
            ascii_capable: source.ascii_capable,
        })
    }

    fn select(&mut self, source: &Self::Source) -> bool {
        match self.keyboards.select(source) {
            Ok(()) => true,
            Err(error) => {
                tracing::warn!(%error, "macOS input source selection failed");
                false
            }
        }
    }
}

fn changes() -> &'static watch::Sender<Option<InputSource>> {
    static STATUS: OnceLock<watch::Sender<Option<InputSource>>> = OnceLock::new();
    STATUS.get_or_init(|| watch::channel(None).0)
}

thread_local! {
    static SOURCES: RefCell<Sources<SystemSources>> = {
        let keyboards = KeyboardInputSources::new(MainThreadMarker::new().expect("main queue"));
        let observer = keyboards.observe(selected_source_changed);
        RefCell::new(Sources::new(SystemSources { keyboards, _observer: observer }))
    };
}

fn selected_source_changed() {
    // Defer to the main queue so a notification cannot reenter the operation
    // that triggered it.
    DispatchQueue::main().exec_async(|| {
        if changes().receiver_count() > 0 {
            update(|_| {});
        }
    });
}

fn update(apply: impl FnOnce(&mut Sources<SystemSources>)) {
    SOURCES.with_borrow_mut(|sources| {
        apply(sources);
        let current = sources.refresh();
        changes().send_if_modified(|previous| {
            if *previous == current {
                return false;
            }
            *previous = current;
            true
        });
    });
}

fn schedule(
    apply: impl FnOnce(&mut Sources<SystemSources>) + Send + 'static,
) -> oneshot::Receiver<()> {
    let (done, received) = oneshot::channel();
    let operation = move || {
        update(apply);
        let _ = done.send(());
    };
    // The SDK's native host can already run on the main thread. Flutter runs
    // the Rust session on a worker and services the main queue in its event loop.
    if MainThreadMarker::new().is_some() {
        operation();
    } else {
        DispatchQueue::main().exec_async(operation);
    }
    received
}

async fn wait(operation: oneshot::Receiver<()>) {
    if !matches!(
        tokio::time::timeout(Duration::from_secs(1), operation).await,
        Ok(Ok(()))
    ) {
        tracing::warn!("macOS main thread did not complete input source operation");
    }
}

pub(super) struct Session {
    id: u64,
    source: watch::Receiver<Option<InputSource>>,
    lease: Option<LocalLease>,
}

impl Session {
    pub(super) async fn new() -> Self {
        static NEXT_SESSION: AtomicU64 = AtomicU64::new(1);
        let mut source = changes().subscribe();
        wait(schedule(|_| {})).await;
        source.mark_changed();
        Self {
            id: NEXT_SESSION.fetch_add(1, Ordering::Relaxed),
            source,
            lease: None,
        }
    }

    pub(super) async fn set_local(&mut self, active: bool) {
        if active && self.lease.is_none() {
            let id = self.id;
            self.lease = Some(LocalLease::new(move || {
                schedule(move |sources| sources.set_local(id, false))
            }));
            wait(schedule(move |sources| sources.set_local(id, true))).await;
        } else if !active && let Some(lease) = self.lease.take() {
            wait(lease.release()).await;
        }
    }

    pub(super) async fn switch(&self) {
        wait(schedule(Sources::switch)).await;
    }

    pub(super) async fn changed(&mut self) -> Option<InputSource> {
        // The process keeps the status sender alive for every session.
        if self.source.changed().await.is_ok() {
            self.source.borrow_and_update().clone()
        } else {
            std::future::pending().await
        }
    }
}
