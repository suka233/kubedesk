use crate::{CaptureError, Result};
use ::windows::Win32::System::{StationsAndDesktops::*, Threading::GetCurrentThreadId};
use std::{marker::PhantomData, rc::Rc};

/// Temporarily attaches a windowless worker thread to the current input desktop.
/// Create and drop this guard on the same thread, before creating windows or hooks.
/// Access to protected desktops depends on the caller's security token.
pub struct InputDesktopGuard {
    original: HDESK,
    current: HDESK,
    _thread_bound: PhantomData<Rc<()>>,
}

impl InputDesktopGuard {
    /// Opens the active input desktop and attaches the calling thread to it.
    pub fn attach_current_thread() -> Result<Self> {
        // SAFETY: This only queries the caller's thread and opens a new owned handle.
        let original = unsafe { GetThreadDesktop(GetCurrentThreadId()) }.map_err(platform)?;
        let current = open()?;
        // SAFETY: The guard is thread-bound and documents the windowless-thread requirement.
        if let Err(error) = unsafe { SetThreadDesktop(current) } {
            // SAFETY: current was opened here and was not attached successfully.
            let _ = unsafe { CloseDesktop(current) };
            return Err(platform(error));
        }
        Ok(Self {
            original,
            current,
            _thread_bound: PhantomData,
        })
    }

    /// Reattaches to the input desktop after an access-lost event. Drop all capture
    /// resources before calling this method, then recreate duplication afterwards.
    pub fn refresh(&mut self) -> Result<()> {
        let next = open()?;
        // SAFETY: The guard stays on its creating thread; next is a live desktop handle.
        if let Err(error) = unsafe { SetThreadDesktop(next) } {
            // SAFETY: next has not been attached and is owned by this method.
            let _ = unsafe { CloseDesktop(next) };
            return Err(platform(error));
        }
        let previous = std::mem::replace(&mut self.current, next);
        // SAFETY: The previous owned desktop is no longer attached to the thread.
        unsafe { CloseDesktop(previous) }.map_err(platform)
    }
}

fn open() -> Result<HDESK> {
    // SAFETY: No inherited handle or pointers are supplied; OS access checks apply.
    unsafe {
        OpenInputDesktop(
            DESKTOP_CONTROL_FLAGS(0),
            false,
            DESKTOP_ACCESS_FLAGS(DESKTOP_READOBJECTS.0 | DESKTOP_WRITEOBJECTS.0),
        )
    }
    .map_err(platform)
}

fn platform(error: ::windows::core::Error) -> CaptureError {
    CaptureError::Platform(error.to_string())
}

impl Drop for InputDesktopGuard {
    fn drop(&mut self) {
        // SAFETY: original is borrowed from this thread; current is owned. Restore
        // before closing, as Windows disallows closing an attached desktop.
        unsafe {
            if SetThreadDesktop(self.original).is_ok() {
                let _ = CloseDesktop(self.current);
            }
        }
    }
}
