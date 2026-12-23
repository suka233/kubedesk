use std::{sync::OnceLock, time::Duration};

use super::*;
use wire::VirtualDisplayStatus as Status;

const RELEASE_TIMEOUT: Duration = Duration::from_secs(10);

/// Shares the match reservation among sessions in one host's participant roster.
#[derive(Clone)]
pub(in crate::runtime) struct MatchWindowSlot(watch::Sender<SlotState>);

impl Default for MatchWindowSlot {
    fn default() -> Self {
        Self(watch::channel(SlotState::default()).0)
    }
}

#[derive(Default)]
pub(super) struct SlotState {
    owner: Option<MatchWindowOwner>,
    takeover: Option<TakeoverNotice>,
}

impl SlotState {
    pub(super) fn takeover_for(&self, participant: u64) -> Option<TakeoverNotice> {
        self.takeover
            .as_ref()
            .filter(|takeover| {
                self.owner.as_ref().is_some_and(|owner| {
                    owner.participant == participant && takeover.from == participant
                }) && takeover.completed.has_changed().is_ok()
            })
            .cloned()
    }
}

#[derive(Clone)]
pub(super) struct MatchWindowOwner {
    pub(super) participant: u64,
    pub(super) source: String,
    pub(super) restored: Arc<OnceLock<Status>>,
}

/// Keeps a host's match reserved through native creation, restoration and lock release.
/// Backends must retain it until their native lease has been cleaned up, even on cancellation.
pub struct MatchWindowReservation {
    slot: MatchWindowSlot,
    restored: Arc<OnceLock<Status>>,
    cancellation: watch::Receiver<Option<Status>>,
}

impl MatchWindowReservation {
    pub(super) fn with_cancellation(
        mut self,
        cancellation: watch::Receiver<Option<Status>>,
    ) -> Self {
        self.cancellation = cancellation;
        self
    }

    /// Signals that creation should stop and the desktop should be restored.
    pub fn cancellation(&self) -> watch::Receiver<Option<Status>> {
        self.cancellation.clone()
    }

    /// Records the native restoration outcome before releasing the reservation.
    pub fn mark_restored(&self, status: Status) {
        let _ = self.restored.set(status);
    }
}

impl Drop for MatchWindowReservation {
    fn drop(&mut self) {
        self.slot.0.send_modify(|state| state.owner = None);
    }
}

/// The requester's claim on the next match while the old lease is being restored.
pub(super) struct TakeoverAttempt {
    slot: MatchWindowSlot,
    previous: MatchWindowOwner,
    completed: watch::Sender<bool>,
}

impl TakeoverAttempt {
    pub(super) async fn wait_for_release(&self) -> Status {
        let mut state = self.slot.subscribe();
        if tokio::time::timeout(
            RELEASE_TIMEOUT,
            state.wait_for(|state| state.owner.is_none()),
        )
        .await
        .is_ok_and(|result| result.is_ok())
        {
            self.previous
                .restored
                .get()
                .copied()
                .unwrap_or(Status::Success)
        } else {
            Status::MoveFailed
        }
    }

    pub(super) fn complete(self) {
        self.completed.send_replace(true);
    }
}

impl Drop for TakeoverAttempt {
    fn drop(&mut self) {
        self.slot.0.send_modify(|state| state.takeover = None);
    }
}

#[derive(Clone)]
pub(super) struct TakeoverNotice {
    from: u64,
    by: u64,
    completed: watch::Receiver<bool>,
}

impl TakeoverNotice {
    pub(super) fn participant(&self) -> u64 {
        self.by
    }

    pub(super) async fn next(notice: &mut Option<Self>) -> Option<u64> {
        let Some(pending) = notice.as_mut() else {
            return std::future::pending().await;
        };
        let result = pending
            .completed
            .wait_for(|&done| done)
            .await
            .ok()
            .map(|_| pending.by);
        *notice = None;
        result
    }
}

impl MatchWindowSlot {
    pub(super) fn subscribe(&self) -> watch::Receiver<SlotState> {
        self.0.subscribe()
    }

    pub(super) fn owner(&self) -> Option<MatchWindowOwner> {
        self.0.borrow().owner.clone()
    }

    /// Participant that owns the match, if any.
    pub(in crate::runtime) fn participant(&self) -> Option<u64> {
        self.0
            .borrow()
            .owner
            .as_ref()
            .map(|owner| owner.participant)
    }

    pub(super) fn occupant(&self, participant: u64) -> Option<u64> {
        let state = self.0.borrow();
        state
            .owner
            .as_ref()
            .map(|owner| owner.participant)
            .or_else(|| state.takeover.as_ref().map(|takeover| takeover.by))
            .filter(|&id| id != participant)
    }

    pub(super) fn reserve(
        &self,
        participant: u64,
        source: String,
        takeover: Option<&TakeoverAttempt>,
    ) -> std::result::Result<(MatchWindowReservation, MatchWindowOwner), Status> {
        let owner = MatchWindowOwner {
            participant,
            source,
            restored: Arc::default(),
        };
        if !self.0.send_if_modified(|state| {
            if state.owner.is_some() || (state.takeover.is_some() && takeover.is_none()) {
                return false;
            }
            state.owner = Some(owner.clone());
            true
        }) {
            return Err(Status::Occupied);
        }
        let reservation = MatchWindowReservation {
            slot: self.clone(),
            restored: owner.restored.clone(),
            cancellation: watch::channel(None).1,
        };
        Ok((reservation, owner))
    }

    pub(super) fn begin_takeover(
        &self,
        participant: u64,
    ) -> std::result::Result<Option<TakeoverAttempt>, Status> {
        let (completed, observed) = watch::channel(false);
        let mut previous = Err(Status::Occupied);
        self.0.send_if_modified(|state| {
            if state.takeover.is_some() {
                return false;
            }
            previous = Ok(state.owner.clone());
            let Some(owner) = &state.owner else {
                return false;
            };
            state.takeover = Some(TakeoverNotice {
                from: owner.participant,
                by: participant,
                completed: observed,
            });
            true
        });
        Ok(previous?.map(|previous| TakeoverAttempt {
            slot: self.clone(),
            previous,
            completed,
        }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test(start_paused = true)]
    async fn waiting_for_a_release_is_bounded_without_revoking_the_reservation() {
        let slot = MatchWindowSlot::default();
        let (lease, _) = slot.reserve(1, "display".into(), None).unwrap();
        let takeover = slot.begin_takeover(2).unwrap().unwrap();
        let started = tokio::time::Instant::now();
        assert_eq!(takeover.wait_for_release().await, Status::MoveFailed);
        assert_eq!(started.elapsed(), RELEASE_TIMEOUT);
        drop(takeover);
        assert_eq!(slot.occupant(2), Some(1));
        assert!(slot.subscribe().borrow().takeover_for(1).is_none());
        assert!(matches!(
            slot.reserve(2, "display".into(), None),
            Err(Status::Occupied)
        ));
        drop(lease);
        assert_eq!(slot.occupant(2), None);
        assert!(slot.reserve(2, "display".into(), None).is_ok());
    }
}
