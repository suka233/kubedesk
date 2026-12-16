//! Measures the legacy and shared desktop cursor paths with two 60 Hz sessions.

#[cfg(all(target_os = "macos", feature = "native"))]
mod macos {
    use std::{
        sync::{
            atomic::{AtomicU64, Ordering::Relaxed},
            mpsc,
        },
        time::{Duration, Instant},
    };

    use anyhow::{Result, bail};
    use dispatch2::DispatchQueue;
    use kd_capture::{
        CursorReader, CursorState, default_cursor_source, run_macos_accessory, shared_cursor,
        with_platform_context,
    };
    use tracing::{
        Event, Metadata, Subscriber,
        field::{Field, Visit},
        span::{Attributes, Id, Record},
    };

    static DISPATCHES: AtomicU64 = AtomicU64::new(0);
    static MAIN_NS: AtomicU64 = AtomicU64::new(0);
    static COMPLETED: AtomicU64 = AtomicU64::new(0);

    struct CursorTrace;
    impl Subscriber for CursorTrace {
        fn enabled(&self, metadata: &Metadata<'_>) -> bool {
            metadata.is_event() && metadata.target() == "cursor_sampling"
        }
        fn new_span(&self, _: &Attributes<'_>) -> Id {
            Id::from_u64(1)
        }
        fn record(&self, _: &Id, _: &Record<'_>) {}
        fn record_follows_from(&self, _: &Id, _: &Id) {}
        fn event(&self, event: &Event<'_>) {
            event.record(&mut CursorEvent);
        }
        fn enter(&self, _: &Id) {}
        fn exit(&self, _: &Id) {}
    }

    struct CursorEvent;
    impl Visit for CursorEvent {
        fn record_bool(&mut self, field: &Field, value: bool) {
            if field.name() == "scheduled" && value {
                DISPATCHES.fetch_add(1, Relaxed);
            }
        }
        fn record_u64(&mut self, field: &Field, value: u64) {
            if field.name() == "main_ns" {
                MAIN_NS.fetch_add(value, Relaxed);
                COMPLETED.fetch_add(1, Relaxed);
            }
        }
        fn record_debug(&mut self, _: &Field, _: &dyn std::fmt::Debug) {}
    }

    fn synchronous_read() -> Result<(CursorState, Duration)> {
        let (send, receive) = mpsc::sync_channel(1);
        DISPATCHES.fetch_add(1, Relaxed);
        DispatchQueue::main().exec_async(move || {
            with_platform_context(|| {
                let started = Instant::now();
                let cursor = default_cursor_source().and_then(|mut source| source.poll());
                MAIN_NS.fetch_add(started.elapsed().as_nanos() as u64, Relaxed);
                COMPLETED.fetch_add(1, Relaxed);
                let _ = send.send(cursor);
            });
        });
        let blocked = Instant::now();
        let cursor = receive.recv_timeout(Duration::from_secs(10))?;
        Ok((cursor?, blocked.elapsed()))
    }

    #[derive(Default)]
    struct Samples {
        reads: u32,
        available: u32,
        position_changes: u32,
        read_time: Duration,
        wait_time: Duration,
    }

    async fn measure(
        mut reader: Option<CursorReader>,
        deadline: tokio::time::Instant,
    ) -> Result<Samples> {
        let mut timer = tokio::time::interval(Duration::from_nanos(1_000_000_000 / 60));
        timer.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        let mut stats = Samples::default();
        let mut last_position = None;
        while timer.tick().await < deadline && tokio::time::Instant::now() < deadline {
            let start = Instant::now();
            let position = if let Some(reader) = &mut reader {
                reader.latest().map(|cursor| cursor.position_points)
            } else {
                let (cursor, waiting) = synchronous_read()?;
                stats.wait_time += waiting;
                Some(cursor.position_points)
            };
            stats.read_time += start.elapsed();
            stats.reads += 1;
            if let Some(position) = position {
                stats.available += 1;
                stats.position_changes +=
                    u32::from(last_position.is_some_and(|last| last != position));
                last_position = Some(position);
            }
        }
        Ok(stats)
    }

    pub fn run() -> Result<()> {
        let mode = std::env::args().nth(1);
        let shared = match mode.as_deref() {
            Some("shared") => true,
            None | Some("synchronous") => false,
            Some(_) => bail!("expected 'synchronous' or 'shared'"),
        };
        tracing::subscriber::set_global_default(CursorTrace)?;
        run_macos_accessory(move || {
            tokio::runtime::Builder::new_current_thread()
                .enable_time()
                .build()?
                .block_on(async {
                    let started = Instant::now();
                    let deadline = tokio::time::Instant::now() + Duration::from_secs(30);
                    let (a, b) = tokio::join!(
                        measure(shared.then(shared_cursor), deadline),
                        measure(shared.then(shared_cursor), deadline),
                    );
                    let (a, b) = (a?, b?);
                    let wall = started.elapsed().as_secs_f64();
                    let dispatches = DISPATCHES.load(Relaxed);
                    let completions = COMPLETED.load(Relaxed);
                    let available = a.available + b.available;
                    let reads = a.reads + b.reads;
                    let moves = a.position_changes + b.position_changes;
                    let main_ms = MAIN_NS.load(Relaxed) as f64 / 1_000_000.0;
                    let core_wait_ms = (a.wait_time + b.wait_time).as_secs_f64() * 1000.0;
                    let core_read_ms = (a.read_time + b.read_time).as_secs_f64() * 1000.0;
                    println!(
                        "seconds={wall:.3} reads={reads} available={available} position_changes={moves} \
                         main_dispatches={dispatches} main_dispatches_per_second={:.2} \
                         main_completed={completions} main_busy_ms={main_ms:.3} \
                         core_read_ms={core_read_ms:.3} core_wait_ms={core_wait_ms:.3}",
                        dispatches as f64 / wall,
                    );
                    if available == 0 {
                        bail!("no cursor snapshots reached either consumer");
                    }
                    Ok(())
                })
        })?
    }
}

#[cfg(all(target_os = "macos", feature = "native"))]
fn main() -> anyhow::Result<()> {
    macos::run()
}

#[cfg(not(all(target_os = "macos", feature = "native")))]
fn main() {
    eprintln!("This measurement requires macOS with native capture enabled.");
}
