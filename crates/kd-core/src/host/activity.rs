use std::sync::Mutex;

use objc2::{
    rc::{Retained, autoreleasepool},
    runtime::ProtocolObject,
};
use objc2_foundation::{NSActivityOptions, NSObjectProtocol, NSProcessInfo, ns_string};

struct ActivityToken(Retained<ProtocolObject<dyn NSObjectProtocol>>);

// SAFETY: the retained token is opaque and only passed back to the thread-safe
// NSProcessInfo API. The mutex serializes its creation, use and release.
unsafe impl Send for ActivityToken {}

static ACTIVITY: Mutex<Option<(usize, ActivityToken)>> = Mutex::new(None);

pub(super) struct HostActivity;

impl HostActivity {
    pub(super) fn acquire() -> Self {
        let mut activity = ACTIVITY.lock().expect("host activity poisoned");
        if let Some((sessions, _)) = &mut *activity {
            *sessions += 1;
        } else {
            let token = autoreleasepool(|_| {
                NSProcessInfo::processInfo().beginActivityWithOptions_reason(
                    NSActivityOptions::UserInitiated | NSActivityOptions::LatencyCritical,
                    ns_string!("Hosting a remote session"),
                )
            });
            *activity = Some((1, ActivityToken(token)));
            tracing::info!("macOS host activity started");
        }
        Self
    }
}

impl Drop for HostActivity {
    fn drop(&mut self) {
        let mut activity = ACTIVITY.lock().expect("host activity poisoned");
        let (sessions, _) = activity.as_mut().expect("active host session");
        *sessions -= 1;
        if *sessions == 0 {
            let (_, token) = activity.take().expect("active host token");
            autoreleasepool(|_| {
                // SAFETY: the token was returned by beginActivityWithOptions.
                unsafe { NSProcessInfo::processInfo().endActivity(&token.0) }
            });
            tracing::info!("macOS host activity ended");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn activity_lasts_until_the_last_host_session_ends() {
        let first = HostActivity::acquire();
        let second = HostActivity::acquire();
        assert_eq!(ACTIVITY.lock().unwrap().as_ref().unwrap().0, 2);
        drop(first);
        assert_eq!(ACTIVITY.lock().unwrap().as_ref().unwrap().0, 1);
        drop(second);
        assert!(ACTIVITY.lock().unwrap().is_none());
    }
}
