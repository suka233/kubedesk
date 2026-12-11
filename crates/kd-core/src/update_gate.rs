use std::{
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use crate::{Error, Result};

struct State {
    active: usize,
    installing: bool,
    last_idle: Instant,
}

impl Default for State {
    fn default() -> Self {
        Self {
            active: 0,
            installing: false,
            last_idle: Instant::now(),
        }
    }
}

/// Atomically excludes new sessions while an idle application hands off an update.
#[derive(Default)]
pub struct UpdateGate(Mutex<State>);

impl UpdateGate {
    /// Counts a connection attempt or a running session until its lease is dropped.
    pub fn enter(self: &Arc<Self>) -> Result<SessionLease> {
        let mut state = self.0.lock().expect("update gate poisoned");
        if state.installing {
            return Err(Error::Configuration("an update is being installed".into()));
        }
        state.active += 1;
        Ok(SessionLease(self.clone()))
    }
    /// Closes admission only when every session and attempt has ended.
    pub fn lock_if_idle(&self) -> bool {
        self.lock_for_update(false, Duration::ZERO)
    }

    /// Reserves admission for one installer, optionally allowing graceful shutdown of active sessions.
    pub fn lock_for_update(&self, force: bool, quiet: Duration) -> bool {
        let mut state = self.0.lock().expect("update gate poisoned");
        if state.installing || (!force && (state.active != 0 || state.last_idle.elapsed() < quiet))
        {
            return false;
        }
        state.installing = true;
        true
    }
    /// Reopens admission after a cancelled or failed installer handoff.
    pub fn unlock(&self) {
        self.0.lock().expect("update gate poisoned").installing = false;
    }

    /// Counts live leases and measures elapsed time since the last one ended.
    pub fn activity(&self) -> (usize, Duration) {
        let state = self.0.lock().expect("update gate poisoned");
        let idle = if state.active == 0 {
            state.last_idle.elapsed()
        } else {
            Duration::ZERO
        };
        (state.active, idle)
    }
}

/// Active connection lease. Dropping it allows a later idle update handoff.
pub struct SessionLease(Arc<UpdateGate>);
impl Drop for SessionLease {
    fn drop(&mut self) {
        let mut state = self.0.0.lock().expect("update gate poisoned");
        state.active -= 1;
        if state.active == 0 {
            state.last_idle = Instant::now();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn an_active_session_survives_refused_handoff_and_closed_gate_rejects_new_sessions() {
        let gate = Arc::new(UpdateGate::default());
        let session = gate.enter().unwrap();
        assert!(!gate.lock_if_idle());
        let concurrent = gate.enter().unwrap();
        drop(session);
        assert!(!gate.lock_if_idle());
        drop(concurrent);
        assert!(gate.lock_if_idle());
        assert!(gate.enter().is_err());
        gate.unlock();
        assert!(gate.enter().is_ok());
    }

    #[test]
    fn forced_admission_lock_keeps_existing_leases_until_they_drain() {
        let gate = Arc::new(UpdateGate::default());
        let session = gate.enter().unwrap();
        assert!(gate.lock_for_update(true, Duration::ZERO));
        assert_eq!(gate.activity(), (1, Duration::ZERO));
        assert!(gate.enter().is_err());
        drop(session);
        assert_eq!(gate.activity().0, 0);
        assert!(!gate.lock_if_idle());
        gate.unlock();
        assert!(!gate.lock_for_update(false, Duration::from_secs(3)));
        assert!(gate.lock_if_idle());
    }
}
