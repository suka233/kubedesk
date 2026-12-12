use std::{
    collections::HashMap,
    sync::{
        Arc, OnceLock, RwLock,
        atomic::{AtomicU64, Ordering},
    },
};

use kd_sdk::unstable_internal::internal::kd_session::{
    Error as SessionError, runtime::GameModeControl,
};

type SendDelta = dyn Fn(i32, i32) -> Result<(), SessionError> + Send + Sync;
type Routes = RwLock<HashMap<u64, Arc<SendDelta>>>;

fn routes() -> &'static Routes {
    static ROUTES: OnceLock<Routes> = OnceLock::new();
    ROUTES.get_or_init(Routes::default)
}

pub(crate) struct Route(u64);

impl Route {
    pub(crate) fn register(game: GameModeControl) -> Self {
        Self::register_sender(Arc::new(move |dx, dy| game.try_send_relative_mouse(dx, dy)))
    }

    fn register_sender(sender: Arc<SendDelta>) -> Self {
        static NEXT: AtomicU64 = AtomicU64::new(1);
        let handle = NEXT.fetch_add(1, Ordering::Relaxed);
        routes()
            .write()
            .expect("input routes poisoned")
            .insert(handle, sender);
        Self(handle)
    }

    pub(crate) fn handle(&self) -> u64 {
        self.0
    }
}

impl Drop for Route {
    fn drop(&mut self) {
        routes()
            .write()
            .expect("input routes poisoned")
            .remove(&self.0);
    }
}

/// Queues an ordered relative move from any native thread. The session owns the handle.
/// Returns 0 on success, 1 for a closed/stale handle, 2 for unsupported input,
/// 3 for unavailable or denied input, and 4 for a full send queue.
#[unsafe(no_mangle)]
pub extern "C" fn kd_flutter_send_relative_mouse(handle: u64, dx: i32, dy: i32) -> i32 {
    let sender = routes()
        .read()
        .ok()
        .and_then(|routes| routes.get(&handle).cloned());
    let Some(sender) = sender else {
        return 1;
    };
    match sender(dx, dy) {
        Ok(()) => 0,
        Err(SessionError::Closed) => 1,
        Err(SessionError::Unsupported(_)) => 2,
        Err(SessionError::QueueFull) => 4,
        Err(_) => 3,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn native_thread_delivers_every_signed_delta_and_rejects_retired_handles() {
        let (sender, deltas) = std::sync::mpsc::channel();
        let route = Route::register_sender(Arc::new(move |dx, dy| {
            sender.send((dx, dy)).unwrap();
            Ok(())
        }));
        let handle = route.handle();
        std::thread::spawn(move || {
            let started = std::time::Instant::now();
            for offset in 1..=1000 {
                assert_eq!(kd_flutter_send_relative_mouse(handle, offset, -offset), 0);
            }
            assert!(started.elapsed() < std::time::Duration::from_secs(1));
        })
        .join()
        .unwrap();
        assert_eq!(
            deltas.try_iter().collect::<Vec<_>>(),
            (1..=1000)
                .map(|offset| (offset, -offset))
                .collect::<Vec<_>>()
        );
        drop(route);
        assert_eq!(kd_flutter_send_relative_mouse(handle, 1, -1), 1);
    }
}
