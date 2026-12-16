#[cfg(not(target_os = "macos"))]
fn main() {}

#[cfg(target_os = "macos")]
fn main() {
    use kd_core::internal::{kd_capture, kd_session::runtime::DisplayMap};
    use std::{
        sync::mpsc,
        time::{Duration, Instant},
    };
    use tokio::{sync::oneshot, task::LocalSet};

    // SAFETY: pthread_main_np only reports whether the caller is the process main thread.
    assert_ne!(unsafe { libc::pthread_main_np() }, 0);
    let (stop, stopped) = oneshot::channel();
    let (begin, waiting) = oneshot::channel();
    let (beats, observed) = mpsc::channel();
    let core = std::thread::spawn(move || {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let local = LocalSet::new();
        kd_core::internal::prioritize_runtime_thread();
        kd_core::internal::start_runtime_watchdog(&local);
        let reads = local.block_on(&runtime, async {
            tokio::task::spawn_local(async move {
                let mut heartbeat = tokio::time::interval(Duration::from_secs(1));
                heartbeat.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
                while {
                    heartbeat.tick().await;
                    beats.send(Instant::now()).is_ok()
                } {}
            });
            waiting.await.unwrap();
            let capturer = kd_capture::default_capturer().unwrap();
            let mut reads = 0;
            let refresh = async {
                loop {
                    // The AppKit queue cannot run its callbacks until main wakes up.
                    let _ = DisplayMap::from_capturer_async(capturer.as_ref()).await;
                    reads += 1;
                    tokio::time::sleep(Duration::from_millis(100)).await;
                }
            };
            tokio::select! {
                _ = stopped => {},
                _ = refresh => unreachable!("display refresh loop"),
            }
            reads
        });
        drop(local);
        runtime.shutdown_background();
        reads
    });

    observed.recv_timeout(Duration::from_secs(5)).unwrap();
    let start = Instant::now();
    begin.send(()).unwrap();
    std::thread::sleep(Duration::from_secs(15));
    let end = Instant::now();
    stop.send(()).unwrap();
    let reads = core.join().unwrap();
    assert!(
        reads > 0,
        "native display inventory did not complete while AppKit was blocked"
    );
    let mut beats: Vec<_> = observed
        .into_iter()
        .filter(|beat| (start..=end).contains(beat))
        .collect();
    assert!(
        beats.len() >= 14,
        "only {} core heartbeats during the main-thread pause",
        beats.len()
    );
    beats.insert(0, start);
    beats.push(end);
    let gap = beats
        .windows(2)
        .map(|pair| pair[1] - pair[0])
        .max()
        .unwrap();
    assert!(
        gap <= Duration::from_millis(1250),
        "maximum core heartbeat gap {gap:?}"
    );
    println!(
        "15-second macOS main-thread pause: {reads} inventory reads, maximum core heartbeat gap {gap:?}"
    );
}
