use std::sync::{Mutex, PoisonError};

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
        if acquire_activity(&mut activity, || {
            let token = autoreleasepool(|_| {
                NSProcessInfo::processInfo().beginActivityWithOptions_reason(
                    NSActivityOptions::UserInitiated | NSActivityOptions::LatencyCritical,
                    ns_string!("Hosting a remote session"),
                )
            });
            ActivityToken(token)
        }) {
            tracing::info!("macOS host activity started");
        }
        Self
    }
}

impl Drop for HostActivity {
    fn drop(&mut self) {
        let mut activity = ACTIVITY.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(token) = release_activity(&mut activity) {
            autoreleasepool(|_| {
                // SAFETY: the token was returned by beginActivityWithOptions.
                unsafe { NSProcessInfo::processInfo().endActivity(&token.0) }
            });
            tracing::info!("macOS host activity ended");
        }
    }
}

fn acquire_activity<T>(activity: &mut Option<(usize, T)>, begin: impl FnOnce() -> T) -> bool {
    if let Some((sessions, _)) = activity {
        *sessions += 1;
        false
    } else {
        *activity = Some((1, begin()));
        true
    }
}

fn release_activity<T>(activity: &mut Option<(usize, T)>) -> Option<T> {
    let (sessions, _) = activity.as_mut().expect("active host session");
    *sessions -= 1;
    if *sessions == 0 {
        activity.take().map(|(_, token)| token)
    } else {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::{acquire_activity, release_activity};

    #[test]
    fn activity_lasts_until_the_last_host_session_ends() {
        let mut activity = None;
        assert!(acquire_activity(&mut activity, || "token"));
        assert!(!acquire_activity(&mut activity, || panic!(
            "activity already started"
        )));
        assert_eq!(release_activity(&mut activity), None);
        assert_eq!(release_activity(&mut activity), Some("token"));
        assert!(activity.is_none());
    }
}
