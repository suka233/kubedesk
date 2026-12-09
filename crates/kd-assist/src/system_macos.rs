use std::{cell::OnceCell, sync::LazyLock};

use dispatch2::DispatchQueue;
use objc2::{AnyThread, define_class, msg_send, rc::Retained, rc::autoreleasepool, sel};
use objc2_foundation::{NSDistributedNotificationCenter, NSNotification, NSObject, NSString};
use tokio::sync::watch;

#[path = "system_macos/privacy.rs"]
mod privacy;
pub(super) use privacy::privacy;

static LOCK_CHANGES: LazyLock<watch::Sender<()>> = LazyLock::new(|| {
    DispatchQueue::main().exec_async(|| autoreleasepool(|_| register_lock_observer()));
    watch::Sender::new(())
});

pub(super) fn screen_lock_changes() -> watch::Receiver<()> {
    LOCK_CHANGES.subscribe()
}

define_class!(
    // SAFETY: NSObject requires no additional initialization.
    #[unsafe(super(NSObject))]
    #[name = "KDScreenLockObserver"]
    struct LockObserver;

    impl LockObserver {
        #[unsafe(method(screenLockChanged:))]
        fn changed(&self, _: &NSNotification) {
            // Distributed notifications can be missed or posted by other processes.
            // Query Quartz at the receiver before acting on a notification.
            LOCK_CHANGES.send_modify(|_| {});
        }
    }
);

fn register_lock_observer() {
    thread_local! {
        static OBSERVER: OnceCell<Retained<LockObserver>> = const { OnceCell::new() };
    }
    OBSERVER.with(|observer| {
        observer.get_or_init(|| {
            let center = NSDistributedNotificationCenter::defaultCenter();
            // SAFETY: The notification selector has the required signature and the
            // observer is retained on the main thread for the life of the process.
            unsafe {
                let observer: Retained<LockObserver> =
                    msg_send![super(LockObserver::alloc().set_ivars(())), init];
                for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
                    center.addObserver_selector_name_object(
                        observer.as_ref(),
                        sel!(screenLockChanged:),
                        Some(&NSString::from_str(name)),
                        None,
                    );
                }
                observer
            }
        });
    });
}
