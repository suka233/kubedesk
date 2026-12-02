use std::{thread, time::Duration};
use tokio::{sync::watch, time::Instant};

// Keep native permission checks and hook shutdown independent of the session
// runtime. System desktop APIs can stall while the desktop is unavailable.
pub(super) fn activity() -> watch::Receiver<Option<Instant>> {
    let (observed, receiver) = watch::channel(None);
    let worker = thread::Builder::new()
        .name("host.local_input".into())
        .spawn(move || {
            let monitor = match kd_a11y::InputMonitor::start_native() {
                Ok(monitor) => monitor,
                Err(error) => {
                    tracing::debug!(%error, "hardware input observation unavailable");
                    return;
                }
            };
            let mut last = None;
            while !observed.is_closed() && monitor.is_active() {
                let _ = monitor.recv_timeout(Duration::from_millis(20));
                let current = monitor.statistics().last_input;
                if current != last {
                    last = current;
                    observed.send_replace(current.map(Instant::from_std));
                }
            }
        });
    if let Err(error) = worker {
        tracing::debug!(%error, "could not start hardware input observation");
    }
    receiver
}
