use std::sync::Condvar;

use super::*;

const SNAPSHOT_AGE: Duration = Duration::from_millis(250);
const ERROR_RETRY_DELAY: Duration = Duration::from_millis(100);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Request {
    started: Instant,
    generation: u64,
}

struct Inventory<T> {
    pending: Option<Request>,
    snapshot: Option<(Request, Instant, T)>,
    failed: Option<(Instant, CaptureError)>,
}

struct Cache<T> {
    inventory: Mutex<Inventory<T>>,
    changed: Condvar,
}

impl<T: Clone> Cache<T> {
    const fn new() -> Self {
        Self {
            inventory: Mutex::new(Inventory {
                pending: None,
                snapshot: None,
                failed: None,
            }),
            changed: Condvar::new(),
        }
    }

    fn get(
        &self,
        timeout: Duration,
        max_age: Duration,
        after: Option<Instant>,
        generation: impl Fn() -> u64,
        submit: impl Fn(Request),
    ) -> Result<(T, Instant)> {
        let start = Instant::now();
        let deadline = start + timeout;
        let mut inventory = self.inventory.lock().expect("shareable content cache");
        loop {
            let generation = generation();
            let now = Instant::now();
            if let Some((request, completed, value)) = &inventory.snapshot
                && request.generation == generation
                && (*completed >= start || now.duration_since(*completed) <= max_age)
                && after.is_none_or(|after| request.started > after)
            {
                tracing::trace!(generation, "reused shareable content snapshot");
                return Ok((value.clone(), request.started));
            }
            if let Some((completed, error)) = &inventory.failed
                && (*completed >= start || now.duration_since(*completed) < ERROR_RETRY_DELAY)
            {
                return Err(error.clone());
            }
            if now >= deadline {
                let pending_ms = inventory
                    .pending
                    .map(|request| request.started.elapsed().as_millis() as u64);
                let joined = inventory
                    .pending
                    .is_some_and(|request| request.started < start);
                tracing::debug!(
                    generation,
                    joined,
                    ?pending_ms,
                    wait_ms = timeout.as_millis() as u64,
                    "timed out waiting for shareable content"
                );
                return Err(CaptureError::Timeout("enumerating capture content"));
            }
            if let Some(request) = inventory.pending {
                let expires = request.started + CALLBACK_TIMEOUT;
                if now < expires {
                    (inventory, _) = self
                        .changed
                        .wait_timeout(inventory, expires.min(deadline) - now)
                        .expect("shareable content cache");
                    continue;
                }
                // ScreenCaptureKit has no cancellation call. Retire an unresponsive
                // request and discard its completion if it arrives after replacement.
                tracing::warn!(
                    ?request,
                    "replacing an unresponsive shareable content request"
                );
            }
            let request = Request {
                started: now,
                generation,
            };
            inventory.pending = Some(request);
            drop(inventory);
            submit(request);
            inventory = self.inventory.lock().expect("shareable content cache");
        }
    }

    fn complete(&self, request: Request, result: Result<T>) {
        let mut inventory = self.inventory.lock().expect("shareable content cache");
        if inventory.pending != Some(request) {
            return;
        }
        inventory.pending = None;
        let completed = Instant::now();
        tracing::debug!(
            generation = request.generation,
            elapsed_ms = request.started.elapsed().as_millis() as u64,
            error = ?result.as_ref().err(),
            "shareable content enumeration completed"
        );
        match result {
            Ok(value) => {
                inventory.snapshot = Some((request, completed, value));
                inventory.failed = None;
            }
            Err(error) => inventory.failed = Some((completed, error)),
        }
        self.changed.notify_all();
    }
}

#[derive(Clone)]
struct Snapshot(Retained<SCShareableContent>);

// SAFETY: The cache shares only completed, read-only ScreenCaptureKit snapshots.
// Their NSArray properties are immutable, and retain/release is thread-safe.
unsafe impl Send for Snapshot {}

pub(super) fn get(
    timeout: Duration,
    after: Option<Instant>,
) -> Result<(Retained<SCShareableContent>, Instant)> {
    read(timeout, SNAPSHOT_AGE, after)
}

pub(super) fn fresh(timeout: Duration) -> Result<Retained<SCShareableContent>> {
    read(timeout, Duration::ZERO, None).map(|(content, _)| content)
}

fn read(
    timeout: Duration,
    max_age: Duration,
    after: Option<Instant>,
) -> Result<(Retained<SCShareableContent>, Instant)> {
    static CACHE: Cache<Snapshot> = Cache::new();
    let (snapshot, requested) = CACHE.get(
        timeout,
        max_age,
        after,
        || DISPLAY_GENERATION.load(Ordering::Acquire),
        |request| {
            tracing::debug!(
                generation = request.generation,
                "enumerating shareable content"
            );
            let callback = RcBlock::new(
                move |content: *mut SCShareableContent, error: *mut NSError| {
                    // SAFETY: The arguments are live during the callback. Retain the
                    // snapshot before making it available to callers.
                    let result = unsafe {
                        if let Some(error) = error.as_ref() {
                            Err(CaptureError::Platform(error.to_string()))
                        } else {
                            Retained::retain(content).map(Snapshot).ok_or_else(|| {
                                CaptureError::Platform("empty display snapshot".into())
                            })
                        }
                    };
                    CACHE.complete(request, result);
                },
            );
            // SAFETY: ScreenCaptureKit copies the callback before returning.
            unsafe { SCShareableContent::getShareableContentWithCompletionHandler(&callback) };
        },
    )?;
    Ok((snapshot.0, requested))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::thread;

    #[test]
    fn short_timeout_and_parallel_readers_share_the_same_request() {
        let cache = Cache::new();
        let (submitted, requests) = mpsc::channel();
        assert!(matches!(
            cache.get(
                Duration::from_millis(30),
                SNAPSHOT_AGE,
                None,
                || 1,
                |request| {
                    submitted.send(request).unwrap();
                }
            ),
            Err(CaptureError::Timeout(_))
        ));
        let request = requests.try_recv().unwrap();
        let (reading, readers) = mpsc::channel();
        thread::scope(|scope| {
            let read = || {
                cache
                    .get(
                        Duration::from_secs(1),
                        SNAPSHOT_AGE,
                        None,
                        || {
                            reading.send(()).unwrap();
                            1
                        },
                        |_| panic!("duplicate content request"),
                    )
                    .unwrap()
            };
            let first = scope.spawn(read);
            let second = scope.spawn(read);
            readers.recv_timeout(Duration::from_secs(1)).unwrap();
            readers.recv_timeout(Duration::from_secs(1)).unwrap();
            cache.complete(request, Ok(72));
            assert_eq!(first.join().unwrap(), (72, request.started));
            assert_eq!(second.join().unwrap(), (72, request.started));
        });
    }

    #[test]
    fn changes_in_topology_and_missing_windows_refresh_a_recent_snapshot() {
        let cache = Cache::new();
        let wait = Duration::from_secs(1);
        let (value, previous) = cache
            .get(
                wait,
                SNAPSHOT_AGE,
                None,
                || 1,
                |request| cache.complete(request, Ok(1)),
            )
            .unwrap();
        assert_eq!(value, 1);

        let (value, _) = cache
            .get(
                wait,
                SNAPSHOT_AGE,
                Some(previous),
                || 1,
                |request| cache.complete(request, Ok(2)),
            )
            .unwrap();
        assert_eq!(value, 2);

        let (value, _) = cache
            .get(
                wait,
                SNAPSHOT_AGE,
                None,
                || 2,
                |request| cache.complete(request, Ok(3)),
            )
            .unwrap();
        assert_eq!(value, 3);
    }

    #[test]
    fn retired_request_cannot_overwrite_the_new_snapshot() {
        let cache = Cache::new();
        let overdue = Request {
            started: Instant::now() - CALLBACK_TIMEOUT,
            generation: 1,
        };
        cache.inventory.lock().unwrap().pending = Some(overdue);
        let (value, _) = cache
            .get(
                Duration::from_secs(1),
                SNAPSHOT_AGE,
                None,
                || 1,
                |current| {
                    cache.complete(current, Ok(2));
                    cache.complete(overdue, Ok(1));
                },
            )
            .unwrap();
        assert_eq!(value, 2);
    }
}
