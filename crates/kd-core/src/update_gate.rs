use std::sync::{Arc, Mutex};

use crate::{Error, Result};

#[derive(Default)]
struct State {
    active: usize,
    installing: bool,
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
        let mut state = self.0.lock().expect("update gate poisoned");
        if state.active != 0 {
            return false;
        }
        state.installing = true;
        true
    }
    /// Reopens admission after a cancelled or failed installer handoff.
    pub fn unlock(&self) {
        self.0.lock().expect("update gate poisoned").installing = false;
    }
}

/// Active connection lease. Dropping it allows a later idle update handoff.
pub struct SessionLease(Arc<UpdateGate>);
impl Drop for SessionLease {
    fn drop(&mut self) {
        self.0.0.lock().expect("update gate poisoned").active -= 1;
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
}
