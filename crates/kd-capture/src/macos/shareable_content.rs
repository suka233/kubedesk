use std::{collections::BTreeSet, sync::Condvar};

use super::*;

const ERROR_RETRY_DELAY: Duration = Duration::from_millis(100);
const APP_VIEW_REQUEST_LIFETIME: Duration = Duration::from_secs(30);

static CACHE: Cache<Snapshot> = Cache::new(CALLBACK_TIMEOUT);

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
    request_lifetime: Duration,
}

impl<T: Clone> Cache<T> {
    const fn new(request_lifetime: Duration) -> Self {
        Self {
            inventory: Mutex::new(Inventory {
                pending: None,
                snapshot: None,
                failed: None,
            }),
            changed: Condvar::new(),
            request_lifetime,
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
                let expires = request.started + self.request_lifetime;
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

    fn prefetch(&self, submit: impl FnOnce(Request)) {
        let mut inventory = self.inventory.lock().expect("shareable content cache");
        if inventory.pending.is_none() && inventory.snapshot.is_none() {
            let request = Request {
                generation: 0,
                started: Instant::now(),
            };
            inventory.pending = Some(request);
            drop(inventory);
            submit(request);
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

#[derive(Clone)]
pub(super) struct StageSnapshot {
    content: Snapshot,
    pub(super) observed_windows: Arc<BTreeSet<(u64, u32)>>,
}

impl StageSnapshot {
    pub(super) fn content(&self) -> &SCShareableContent {
        &self.content.0
    }
}

pub(super) struct Stage {
    cache: Cache<StageSnapshot>,
    native_display: u32,
    selected_roots: Mutex<Option<Arc<BTreeSet<u64>>>>,
}

impl Stage {
    pub(super) fn new(native_display: u32) -> Self {
        Self {
            cache: Cache::new(APP_VIEW_REQUEST_LIFETIME),
            native_display,
            selected_roots: Mutex::default(),
        }
    }

    pub(super) fn select_roots(&self, ids: impl IntoIterator<Item = u64>) {
        let mut roots = self.selected_roots.lock().expect("app view capture roots");
        let ids = ids.into_iter().collect();
        if roots.as_deref() != Some(&ids) {
            *roots = Some(Arc::new(ids));
        }
    }

    pub(super) fn selected_roots(&self) -> Option<Arc<BTreeSet<u64>>> {
        self.selected_roots
            .lock()
            .expect("app view capture roots")
            .clone()
    }

    pub(super) fn prefetch(self: &Arc<Self>) {
        self.cache.prefetch(|request| {
            let stage = self.clone();
            if std::thread::Builder::new()
                .name("capture.app-view-content".into())
                .spawn(move || crate::with_platform_context(|| stage.submit(request)))
                .is_err()
            {
                self.submit(request);
            }
        });
    }

    pub(super) fn read(
        self: &Arc<Self>,
        timeout: Duration,
        after: Option<Instant>,
    ) -> Result<(StageSnapshot, Instant)> {
        self.cache.get(
            timeout,
            Duration::MAX,
            after,
            || 0,
            |request| self.submit(request),
        )
    }

    fn submit(self: &Arc<Self>, request: Request) {
        let stage = Arc::downgrade(self);
        let observed_windows = match app_window::visible_window_keys(self.native_display) {
            Ok(windows) => Arc::new(windows),
            Err(error) => return self.cache.complete(request, Err(error)),
        };
        tracing::debug!(
            native_display = self.native_display,
            "enumerating app view shareable content"
        );
        let callback = RcBlock::new(
            move |content: *mut SCShareableContent, error: *mut NSError| {
                let Some(stage) = stage.upgrade() else {
                    return;
                };
                let result = retain_content(content, error).and_then(|content| {
                    // SAFETY: The completed snapshot retains its immutable display inventory.
                    if !unsafe {
                        content
                            .0
                            .displays()
                            .iter()
                            .any(|d| d.displayID() == stage.native_display)
                    } {
                        return Err(CaptureError::Timeout(
                            "waiting for the app view display in shareable content",
                        ));
                    }
                    Ok(StageSnapshot {
                        content,
                        observed_windows: observed_windows.clone(),
                    })
                });
                stage.cache.complete(request, result);
            },
        );
        // SAFETY: ScreenCaptureKit copies the callback before returning.
        unsafe {
            SCShareableContent::getShareableContentExcludingDesktopWindows_onScreenWindowsOnly_completionHandler(
                false,
                true,
                &callback,
            )
        };
    }
}

fn retain_content(content: *mut SCShareableContent, error: *mut NSError) -> Result<Snapshot> {
    // SAFETY: Called synchronously from the framework's completion callback.
    unsafe {
        if let Some(error) = error.as_ref() {
            Err(CaptureError::Platform(error.to_string()))
        } else {
            Retained::retain(content)
                .map(Snapshot)
                .ok_or_else(|| CaptureError::Platform("empty display snapshot".into()))
        }
    }
}

pub(super) fn fresh(timeout: Duration) -> Result<Retained<SCShareableContent>> {
    let (snapshot, _) = CACHE.get(
        timeout,
        Duration::ZERO,
        None,
        || DISPLAY_GENERATION.load(Ordering::Acquire),
        |request| {
            tracing::debug!(
                generation = request.generation,
                "enumerating shareable content"
            );
            let callback = RcBlock::new(
                move |content: *mut SCShareableContent, error: *mut NSError| {
                    CACHE.complete(request, retain_content(content, error));
                },
            );
            // SAFETY: ScreenCaptureKit copies the callback before returning.
            unsafe { SCShareableContent::getShareableContentWithCompletionHandler(&callback) };
        },
    )?;
    Ok(snapshot.0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::thread;

    const SNAPSHOT_AGE: Duration = Duration::from_millis(250);

    #[test]
    fn stage_readers_share_the_prefetch_and_refresh_only_for_new_exclusions() {
        let cache = Cache::new(APP_VIEW_REQUEST_LIFETIME);
        cache.prefetch(|request| cache.complete(request, Ok(1)));
        let before = Instant::now() - Duration::from_secs(5);
        cache.inventory.lock().unwrap().snapshot.as_mut().unwrap().1 = before;
        let wait = Duration::from_secs(1);
        let (value, requested) = cache
            .get(
                wait,
                Duration::MAX,
                None,
                || 0,
                |_| panic!("duplicate stage enumeration"),
            )
            .unwrap();
        assert_eq!(value, 1);
        let (value, _) = cache
            .get(
                wait,
                Duration::MAX,
                Some(requested),
                || 0,
                |request| {
                    cache.complete(request, Ok(2));
                },
            )
            .unwrap();
        assert_eq!(value, 2);
        cache.prefetch(|_| panic!("stage already has an inventory"));
        let (value, _) = cache
            .get(
                wait,
                Duration::MAX,
                Some(requested),
                || 0,
                |_| panic!("duplicate exclusion update"),
            )
            .unwrap();
        assert_eq!(value, 2);
    }

    #[test]
    fn short_timeout_and_parallel_readers_share_the_same_request() {
        let cache = Cache::new(CALLBACK_TIMEOUT);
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
        let cache = Cache::new(CALLBACK_TIMEOUT);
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
        let cache = Cache::new(CALLBACK_TIMEOUT);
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

    #[test]
    fn app_view_accepts_a_pending_enumeration_older_than_the_desktop_limit() {
        let cache = Cache::new(APP_VIEW_REQUEST_LIFETIME);
        let slow = Request {
            started: Instant::now() - Duration::from_secs(20),
            generation: 1,
        };
        cache.inventory.lock().unwrap().pending = Some(slow);
        assert!(matches!(
            cache.get(
                Duration::from_millis(10),
                SNAPSHOT_AGE,
                None,
                || 1,
                |_| { panic!("replaced a slow app view enumeration") }
            ),
            Err(CaptureError::Timeout(_))
        ));
        cache.complete(slow, Ok(72));
        assert_eq!(
            cache
                .get(
                    Duration::from_secs(1),
                    SNAPSHOT_AGE,
                    None,
                    || 1,
                    |_| { panic!("lost the slow app view enumeration") }
                )
                .unwrap(),
            (72, slow.started)
        );
    }
}
