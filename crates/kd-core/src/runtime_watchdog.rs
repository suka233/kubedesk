use std::{
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};
use tokio::task::LocalSet;

/// Raises the priority of a native runtime owner thread.
pub fn prioritize_runtime_thread() {
    #[cfg(target_os = "macos")]
    {
        // SAFETY: Sets the QoS of the calling thread with a valid relative priority.
        let error = unsafe {
            libc::pthread_set_qos_class_self_np(libc::qos_class_t::QOS_CLASS_USER_INITIATED, 0)
        };
        if error != 0 {
            tracing::warn!(error, "could not set native runtime thread QoS");
        }
    }
    #[cfg(windows)]
    {
        use windows_sys::Win32::System::Threading::{
            GetCurrentThread, SetThreadPriority, THREAD_PRIORITY_ABOVE_NORMAL,
        };
        // SAFETY: GetCurrentThread returns a valid pseudo-handle for this call.
        if unsafe { SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_ABOVE_NORMAL) } == 0 {
            tracing::warn!(error = %std::io::Error::last_os_error(), "could not set native runtime thread priority");
        }
    }
}

/// Watches for stalls on a Tokio LocalSet from a separate system thread.
pub fn start_runtime_watchdog(local: &LocalSet) {
    let period = Duration::from_secs(1);
    let started = Instant::now();
    let last_beat_ns = Arc::new(AtomicU64::new(0));
    let watched = Arc::downgrade(&last_beat_ns);
    let activity = kd_session::runtime::RuntimeActivity::attach();
    let subscriber = tracing::dispatcher::get_default(Clone::clone);
    if let Err(error) = std::thread::Builder::new()
        .name("runtime-watchdog".into())
        .spawn(move || {
            let mut stalled = false;
            loop {
                std::thread::sleep(period);
                let Some(last_beat_ns) = watched.upgrade() else {
                    break;
                };
                let last_beat = Duration::from_nanos(last_beat_ns.load(Ordering::Relaxed));
                tracing::dispatcher::with_default(&subscriber, || {
                    report_heartbeat(
                        &mut stalled,
                        started.elapsed().saturating_sub(last_beat),
                        activity.operation(),
                    );
                });
            }
        })
    {
        tracing::warn!(%error, "could not start native runtime watchdog");
        return;
    }
    local.spawn_local(async move {
        let mut tick = tokio::time::interval(period);
        tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        loop {
            tick.tick().await;
            last_beat_ns.store(started.elapsed().as_nanos() as u64, Ordering::Relaxed);
        }
    });
}

/// Emits one diagnostic per stall and another when the heartbeat resumes.
pub fn check_runtime_heartbeat(stalled: &mut bool, idle: Duration) {
    report_heartbeat(stalled, idle, "unmarked");
}

fn report_heartbeat(stalled: &mut bool, idle: Duration, operation: &'static str) {
    let timed_out = idle > Duration::from_secs(10);
    match (*stalled, timed_out) {
        (false, true) => tracing::error!(
            idle_ms = idle.as_millis() as u64,
            operation,
            "native runtime heartbeat stalled"
        ),
        (true, false) => tracing::info!("native runtime heartbeat resumed"),
        _ => {}
    }
    *stalled = timed_out;
}
