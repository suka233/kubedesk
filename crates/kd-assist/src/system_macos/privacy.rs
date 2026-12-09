use std::{
    cell::RefCell,
    collections::BTreeMap,
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicU64, Ordering},
        mpsc,
    },
    time::{Duration, Instant},
};

use dispatch2::DispatchQueue;
use kd_capture::AnnotationWindow;
use objc2::{
    DefinedClass, MainThreadMarker, MainThreadOnly, define_class, msg_send,
    rc::{Retained, autoreleasepool},
    sel,
};
use objc2_app_kit::{NSApplication, NSApplicationDidChangeScreenParametersNotification};
use objc2_foundation::{
    NSDistributedNotificationCenter, NSNotification, NSNotificationCenter, NSObject, NSString,
};

use crate::{Error, Result, system::PrivacyGuard};

#[path = "privacy/window.rs"]
mod window;
use window::{Cover, screens};

static CURRENT: Mutex<Weak<Lease>> = Mutex::new(Weak::new());
static NEXT_OVERLAY: AtomicU64 = AtomicU64::new(1);
thread_local! {
    static OVERLAY: RefCell<Option<Overlay>> = const { RefCell::new(None) };
}

type Pending = Vec<(u32, Arc<AnnotationWindow>)>;

pub(in crate::system) fn privacy(block_input: bool) -> Result<Box<dyn PrivacyGuard>> {
    if block_input {
        return Err(Error::Unsupported("blocking local input on macOS"));
    }
    let mut current = CURRENT.lock().expect("privacy lease");
    if let Some(lease) = current.upgrade() {
        return Ok(Box::new(lease));
    }

    let id = NEXT_OVERLAY.fetch_add(1, Ordering::Relaxed);
    let lease = Arc::new(Lease(id));
    let pending = on_main(move |main| {
        let _ = NSApplication::sharedApplication(main);
        let mut overlay = Overlay {
            id,
            covers: BTreeMap::new(),
            observer: None,
        };
        let pending = overlay.prepare(main)?;
        OVERLAY.with_borrow_mut(|state| *state = Some(overlay));
        Ok(pending)
    })?;
    exclude(&pending)?;
    on_main(move |main| {
        OVERLAY.with_borrow_mut(|state| -> Result<()> {
            let overlay = state
                .as_mut()
                .filter(|overlay| overlay.id == id)
                .ok_or_else(|| Error::Platform("privacy overlay was released".into()))?;
            overlay.finish(&pending, true);
            overlay.observe(main);
            Ok(())
        })?;
        // A display may have changed while the capture filters were updating.
        refresh(main, id);
        Ok(())
    })?;
    *current = Arc::downgrade(&lease);
    Ok(Box::new(lease))
}

struct Lease(u64);

impl PrivacyGuard for Arc<Lease> {}

impl Drop for Lease {
    fn drop(&mut self) {
        let id = self.0;
        let (done, removed) = mpsc::sync_channel(1);
        dispatch_main(move |_| {
            OVERLAY.with_borrow_mut(|state| {
                if state.as_ref().is_some_and(|overlay| overlay.id == id) {
                    state.take();
                    tracing::info!("macOS privacy overlay removed");
                }
            });
            let _ = done.send(());
        });
        // The queued removal still runs if AppKit is temporarily busy.
        let _ = removed.recv_timeout(Duration::from_secs(1));
    }
}

struct Overlay {
    id: u64,
    covers: BTreeMap<u32, Cover>,
    observer: Option<Retained<ScreenObserver>>,
}

impl Overlay {
    fn prepare(&mut self, main: MainThreadMarker) -> Result<Pending> {
        let physical = kd_capture::macos_physical_bounds()
            .map_err(|error| Error::Platform(error.to_string()))?;
        let mut frames = screens(main);
        frames.retain(|id, _| physical.iter().any(|(physical, _)| physical == id));
        self.covers.retain(|id, cover| {
            let Some(frame) = frames.remove(id) else {
                return false;
            };
            cover.resize(frame);
            true
        });
        let added = frames
            .into_iter()
            .map(|(id, frame)| Cover::new(main, id, frame).map(|cover| (id, cover)))
            .collect::<Result<Vec<_>>>()?;
        let pending = added
            .iter()
            .map(|(id, cover)| (*id, cover.exclusion.clone()))
            .collect();
        self.covers.extend(added);
        Ok(pending)
    }

    fn finish(&mut self, pending: &Pending, excluded: bool) {
        for (id, exclusion) in pending {
            if let Some(cover) = self.covers.get(id)
                && Arc::ptr_eq(&cover.exclusion, exclusion)
            {
                if excluded {
                    cover.reveal();
                    tracing::info!(display_id = id, "macOS privacy overlay active");
                } else {
                    self.covers.remove(id);
                }
            }
        }
    }

    fn observe(&mut self, main: MainThreadMarker) {
        // SAFETY: The callback has a notification selector's signature. The observer
        // is created and retained on the main thread and removed before destruction.
        unsafe {
            let observer: Retained<ScreenObserver> =
                msg_send![super(ScreenObserver::alloc(main).set_ivars(self.id)), init];
            NSNotificationCenter::defaultCenter().addObserver_selector_name_object(
                observer.as_ref(),
                sel!(screenParametersChanged:),
                Some(NSApplicationDidChangeScreenParametersNotification),
                None,
            );
            NSDistributedNotificationCenter::defaultCenter().addObserver_selector_name_object(
                observer.as_ref(),
                sel!(screenParametersChanged:),
                Some(&NSString::from_str("com.apple.screenIsUnlocked")),
                None,
            );
            self.observer = Some(observer);
        }
    }
}

impl Drop for Overlay {
    fn drop(&mut self) {
        if let Some(observer) = &self.observer {
            // SAFETY: This observer is still retained and was registered on both centers.
            unsafe {
                NSNotificationCenter::defaultCenter().removeObserver(observer.as_ref());
                NSDistributedNotificationCenter::defaultCenter().removeObserver(observer.as_ref());
            }
        }
    }
}

define_class!(
    // SAFETY: NSObject requires no additional initialization.
    #[unsafe(super(NSObject))]
    #[name = "KDPrivacyScreenObserver"]
    #[thread_kind = MainThreadOnly]
    #[ivars = u64]
    struct ScreenObserver;

    impl ScreenObserver {
        #[unsafe(method(screenParametersChanged:))]
        fn changed(&self, _: &NSNotification) {
            let id = *self.ivars();
            // AppKit can send notifications inside a window operation.
            DispatchQueue::main().exec_async(move || autoreleasepool(|_| {
                refresh(MainThreadMarker::new().expect("AppKit queue"), id);
            }));
        }
    }
);

fn refresh(main: MainThreadMarker, id: u64) {
    let pending = OVERLAY.with_borrow_mut(|state| {
        state
            .as_mut()
            .filter(|overlay| overlay.id == id)
            .map_or(Ok(Vec::new()), |overlay| overlay.prepare(main))
    });
    let pending = match pending {
        Ok(pending) if pending.is_empty() => return,
        Ok(pending) => pending,
        Err(error) => {
            tracing::warn!(%error, "could not update macOS privacy overlay layout");
            return;
        }
    };
    let work = pending.clone();
    if let Err(error) = std::thread::Builder::new()
        .name("privacy-capture-filter".into())
        .spawn(move || {
            let result = exclude(&work);
            if let Err(error) = &result {
                tracing::warn!(%error, "could not exclude new privacy covers from capture");
            }
            dispatch_main(move |_| finish_refresh(id, &work, result.is_ok()));
        })
    {
        finish_refresh(id, &pending, false);
        tracing::warn!(%error, "could not start privacy capture filter update");
    }
}

fn finish_refresh(id: u64, pending: &Pending, excluded: bool) {
    OVERLAY.with_borrow_mut(|state| {
        if let Some(overlay) = state.as_mut().filter(|overlay| overlay.id == id) {
            overlay.finish(pending, excluded);
        }
    });
}

fn exclude(pending: &Pending) -> Result<()> {
    autoreleasepool(|_| {
        for (_, exclusion) in pending {
            exclusion
                .exclude()
                .map_err(|error| Error::Platform(error.to_string()))?;
        }
        Ok(())
    })
}

fn dispatch_main(work: impl FnOnce(MainThreadMarker) + Send + 'static) {
    if let Some(main) = MainThreadMarker::new() {
        autoreleasepool(|_| work(main));
    } else {
        DispatchQueue::main().exec_async(move || {
            autoreleasepool(|_| work(MainThreadMarker::new().expect("AppKit queue")));
        });
    }
}

fn on_main<T: Send + 'static>(
    work: impl FnOnce(MainThreadMarker) -> Result<T> + Send + 'static,
) -> Result<T> {
    let (done, result) = mpsc::sync_channel(1);
    let timeout = Duration::from_secs(3);
    let deadline = Instant::now() + timeout;
    dispatch_main(move |main| {
        if Instant::now() < deadline {
            let _ = done.send(work(main));
        }
    });
    result
        .recv_timeout(timeout)
        .map_err(|_| Error::Platform("macOS privacy overlay main thread unavailable".into()))?
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn local_input_block_is_unsupported() {
        assert!(matches!(privacy(true), Err(Error::Unsupported(_))));
    }
}
