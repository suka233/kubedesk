use std::{
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};
use tokio::task::LocalSet;

/// Watches for stalls on a Tokio LocalSet from a separate system thread.
pub fn start_runtime_watchdog(local: &LocalSet) {
    let period = Duration::from_secs(1);
    let started = Instant::now();
    let last_beat_ns = Arc::new(AtomicU64::new(0));
    let watched = Arc::downgrade(&last_beat_ns);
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
                check_runtime_heartbeat(&mut stalled, started.elapsed().saturating_sub(last_beat));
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
    let timed_out = idle > Duration::from_secs(10);
    match (*stalled, timed_out) {
        (false, true) => tracing::error!(
            idle_ms = idle.as_millis() as u64,
            "native runtime heartbeat stalled"
        ),
        (true, false) => tracing::info!("native runtime heartbeat resumed"),
        _ => {}
    }
    *stalled = timed_out;
}
