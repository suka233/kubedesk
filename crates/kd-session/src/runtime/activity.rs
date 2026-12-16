use std::{
    cell::RefCell,
    sync::{
        Arc, Weak,
        atomic::{AtomicU8, Ordering},
    },
};

thread_local! {
    static ACTIVITY: RefCell<Weak<AtomicU8>> = const { RefCell::new(Weak::new()) };
}

/// Synchronous operations worth identifying in a runtime stall diagnostic.
#[derive(Clone, Copy)]
pub enum RuntimeOperation {
    /// Native display inventory, capture or teardown.
    Capture = 1,
    /// Native input or Accessibility API.
    Input,
    /// Device settings and credential storage.
    LocalState,
    /// Native or application callback running on its owner thread.
    Callback,
}

/// Observes the current synchronous operation on the thread that created it.
pub struct RuntimeActivity(Arc<AtomicU8>);

impl RuntimeActivity {
    /// Attaches an activity slot to the current thread.
    pub fn attach() -> Self {
        let current = Arc::new(AtomicU8::new(0));
        ACTIVITY.with(|activity| *activity.borrow_mut() = Arc::downgrade(&current));
        Self(current)
    }

    /// Returns the current operation's diagnostic name.
    pub fn operation(&self) -> &'static str {
        match self.0.load(Ordering::Relaxed) {
            value if value == RuntimeOperation::Capture as u8 => "capture",
            value if value == RuntimeOperation::Input as u8 => "input",
            value if value == RuntimeOperation::LocalState as u8 => "local_state",
            value if value == RuntimeOperation::Callback as u8 => "callback",
            _ => "unmarked",
        }
    }
}

/// Marks a synchronous call for the runtime watchdog, restoring any enclosing operation.
pub fn in_runtime_operation<T>(operation: RuntimeOperation, call: impl FnOnce() -> T) -> T {
    struct Restore(Arc<AtomicU8>, u8);

    impl Drop for Restore {
        fn drop(&mut self) {
            self.0.store(self.1, Ordering::Relaxed);
        }
    }

    let _restore = ACTIVITY.with(|activity| {
        let current = activity.borrow().upgrade()?;
        let previous = current.load(Ordering::Relaxed);
        current.store(operation as u8, Ordering::Relaxed);
        Some(Restore(current, previous))
    });
    call()
}
