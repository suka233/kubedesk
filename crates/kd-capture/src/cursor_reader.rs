use std::{
    sync::{Arc, Mutex, mpsc},
    thread,
    time::{Duration, Instant},
};

use crate::{CursorState, Result};

const SAMPLE_INTERVAL: Duration = Duration::from_nanos(1_000_000_000 / 60);
const DEMAND_TIMEOUT: Duration = Duration::from_millis(50);

type Snapshot = Arc<Mutex<Option<Arc<CursorState>>>>;

/// Publishes the latest cursor state from a capture or cursor worker.
#[derive(Clone)]
pub struct CursorPublisher(Snapshot);

/// A nonblocking subscription to the latest cursor state.
#[derive(Clone)]
pub struct CursorReader {
    snapshot: Snapshot,
    last: Option<Arc<CursorState>>,
    request: Option<mpsc::SyncSender<()>>,
}

/// Creates a cursor subscription for a producer that already receives updates.
pub fn cursor_channel() -> (CursorPublisher, CursorReader) {
    let snapshot = Snapshot::default();
    (
        CursorPublisher(snapshot.clone()),
        CursorReader {
            snapshot,
            last: None,
            request: None,
        },
    )
}

impl CursorPublisher {
    /// Replaces the shared snapshot when the cursor changes.
    pub fn publish(&self, state: CursorState) {
        self.update(|_| Some(state));
    }

    pub(crate) fn update(&self, update: impl FnOnce(Option<&CursorState>) -> Option<CursorState>) {
        let mut current = self
            .0
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if let Some(next) = update(current.as_deref())
            && current.as_deref() != Some(&next)
        {
            *current = Some(Arc::new(next));
        }
    }
}

impl CursorReader {
    /// Returns a subscription with a fixed snapshot.
    pub fn fixed(state: CursorState) -> Self {
        let (publisher, reader) = cursor_channel();
        publisher.publish(state);
        reader
    }

    /// Runs a single 60 Hz sampler while readers are active. Clones share its work.
    /// The factory runs on that thread, allowing it to own thread-bound platform resources.
    pub fn polling<F>(factory: impl FnOnce() -> F + Send + 'static) -> Self
    where
        F: FnMut() -> Result<Option<CursorState>>,
    {
        let (publisher, mut reader) = cursor_channel();
        // Coalesce demand from all readers, including while the platform stalls.
        let (request, requests) = mpsc::sync_channel(1);
        match thread::Builder::new()
            .name("cursor-sampler".into())
            .spawn(move || {
                let mut sample = factory();
                let mut unavailable = false;
                let mut active_until = Instant::now();
                loop {
                    if Instant::now() >= active_until {
                        if requests.recv().is_err() {
                            break;
                        }
                        active_until = Instant::now() + DEMAND_TIMEOUT;
                    }
                    let next = Instant::now() + SAMPLE_INTERVAL;
                    match sample() {
                        Ok(Some(state)) => {
                            unavailable = false;
                            publisher.publish(state);
                        }
                        Ok(None) => {}
                        Err(error) if !unavailable => {
                            tracing::debug!(%error, "cursor sample unavailable");
                            unavailable = true;
                        }
                        Err(_) => {}
                    }
                    let remaining = next.saturating_duration_since(Instant::now());
                    if !remaining.is_zero() {
                        thread::sleep(remaining);
                    }
                    match requests.try_recv() {
                        Ok(()) => active_until = Instant::now() + DEMAND_TIMEOUT,
                        Err(mpsc::TryRecvError::Empty) => {}
                        Err(mpsc::TryRecvError::Disconnected) => break,
                    }
                }
            }) {
            Ok(_) => reader.request = Some(request),
            Err(error) => tracing::warn!(%error, "could not start the cursor sampler"),
        }
        reader
    }

    /// Returns the last available snapshot, including during a slow or failed read.
    pub fn latest(&mut self) -> Option<Arc<CursorState>> {
        if let Some(request) = &self.request {
            let _ = request.try_send(());
        }
        if let Ok(snapshot) = self.snapshot.try_lock() {
            self.last.clone_from(&snapshot);
        }
        self.last.clone()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{CaptureError, Point};

    #[test]
    fn subscriptions_coalesce_demand_while_a_sample_is_running() {
        for subscribers in [1, 4] {
            let (started, samples) = mpsc::channel();
            let (finish, pending) = mpsc::channel();
            let reader = CursorReader::polling(move || {
                move || {
                    started.send(()).unwrap();
                    pending.recv().unwrap();
                    Ok(Some(CursorState::hidden()))
                }
            });
            let mut readers = vec![reader; subscribers];
            assert!(readers[0].latest().is_none());
            samples.recv_timeout(Duration::from_secs(2)).unwrap();

            for _ in 0..10 {
                for reader in &mut readers {
                    assert!(reader.latest().is_none());
                }
            }
            drop(readers);
            finish.send(()).unwrap();
            samples.recv_timeout(Duration::from_secs(2)).unwrap();
            finish.send(()).unwrap();
            assert_eq!(
                samples.recv_timeout(Duration::from_secs(2)),
                Err(mpsc::RecvTimeoutError::Disconnected)
            );
        }
    }

    #[test]
    fn readers_keep_the_last_sample_through_an_error_and_a_stall() {
        let (started, samples) = mpsc::channel();
        let (finish, pending) = mpsc::channel();
        let mut reader = CursorReader::polling(move || {
            let mut sample = 0;
            move || {
                sample += 1;
                started.send(sample).unwrap();
                pending.recv_timeout(Duration::from_secs(2)).unwrap();
                match sample {
                    1 => Ok(Some(CursorState::hidden())),
                    2 => Err(CaptureError::Timeout("reading cursor")),
                    _ => Ok(None),
                }
            }
        });
        assert!(reader.latest().is_none());
        assert_eq!(samples.recv_timeout(Duration::from_secs(2)).unwrap(), 1);
        reader.latest();
        finish.send(()).unwrap();
        assert_eq!(samples.recv_timeout(Duration::from_secs(2)).unwrap(), 2);
        let last = reader.latest().unwrap();
        finish.send(()).unwrap();
        assert_eq!(samples.recv_timeout(Duration::from_secs(2)).unwrap(), 3);
        assert!(Arc::ptr_eq(&last, &reader.latest().unwrap()));
        drop(reader);
        // The final read can request one more sample while the third is stalled.
        finish.send(()).unwrap();
        finish.send(()).unwrap();
    }

    #[test]
    fn identical_snapshots_keep_the_same_value_and_contention_keeps_the_last_value() {
        let (publisher, mut reader) = cursor_channel();
        let hidden = CursorState::hidden();
        publisher.publish(hidden.clone());
        let first = reader.latest().unwrap();
        publisher.publish(hidden);
        let snapshot = reader.snapshot.clone();
        let locked = snapshot.lock().unwrap();
        assert!(Arc::ptr_eq(&first, locked.as_ref().unwrap()));
        assert!(Arc::ptr_eq(&first, &reader.latest().unwrap()));
        drop(locked);

        publisher.publish(CursorState {
            position_pixels: Point { x: 1, y: 0 },
            ..CursorState::hidden()
        });
        let changed = reader.latest().unwrap();
        assert_eq!(changed.position_pixels.x, 1);
        assert_eq!(changed.shape.id, first.shape.id);
    }
}
