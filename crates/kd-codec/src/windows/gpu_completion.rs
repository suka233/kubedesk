use std::time::{Duration, Instant};

use crate::{Error, Result};

pub(crate) const WAIT_OPERATION: &str = "wait for decoder GPU completion";
const STALL_LIMIT: Duration = Duration::from_millis(120);
const INPUTS_PER_BATCH: u8 = 4;

pub(crate) struct GpuCompletion<S, T> {
    pub(crate) latest: Option<S>,
    pending: Option<(Instant, T)>,
    inputs: u8,
}

impl<S, T> GpuCompletion<S, T> {
    pub(crate) fn new() -> Self {
        Self {
            latest: None,
            pending: None,
            inputs: 0,
        }
    }

    pub(crate) fn pending(&self) -> bool {
        self.pending.is_some()
    }

    pub(crate) fn input_budget_used(&self) -> bool {
        self.inputs == INPUTS_PER_BATCH
    }

    pub(crate) fn accepted_input(&mut self) {
        debug_assert!(!self.input_budget_used());
        self.inputs += 1;
    }

    pub(crate) fn start(&mut self, frame: T, now: Instant) {
        assert!(!self.pending());
        self.pending = Some((now, frame));
        self.inputs = 0;
    }

    pub(crate) fn poll(&mut self, now: Instant, ready: bool) -> Result<Option<(Duration, T)>> {
        let Some((started, _)) = self.pending.as_ref() else {
            return Ok(None);
        };
        let elapsed = now.saturating_duration_since(*started);
        if ready {
            return Ok(self.pending.take().map(|(_, frame)| (elapsed, frame)));
        }
        if elapsed >= STALL_LIMIT {
            // The caller tears down the transform before releasing the input sample.
            return Err(Error::WorkerTimedOut {
                operation: WAIT_OPERATION,
            });
        }
        Ok(None)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn busy_gpu_keeps_only_the_latest_unsubmitted_picture() {
        let mut completion = GpuCompletion::new();
        let now = Instant::now();
        completion.start(1, now);
        for pts in 2..=6 {
            completion.latest = Some(pts);
            assert!(completion.poll(now, false).unwrap().is_none());
        }
        assert_eq!(completion.poll(now, true).unwrap().unwrap().1, 1);
        assert!(!completion.pending());
        assert_eq!(completion.latest.take(), Some(6));
        assert!(completion.poll(now, true).unwrap().is_none());
    }

    #[test]
    fn a_gpu_marker_bounds_further_input_even_without_a_convertible_picture() {
        let mut completion = GpuCompletion::<(), Option<()>>::new();
        let now = Instant::now();
        for _ in 0..INPUTS_PER_BATCH {
            assert!(!completion.input_budget_used());
            completion.accepted_input();
        }
        assert!(completion.input_budget_used());
        completion.start(None, now);
        for _ in 0..INPUTS_PER_BATCH {
            completion.accepted_input();
        }
        assert!(completion.input_budget_used());
        assert_eq!(completion.poll(now, true).unwrap().unwrap().1, None);
        assert!(completion.input_budget_used());
        completion.start(None, now);
        assert!(!completion.input_budget_used());
    }

    #[test]
    fn a_stalled_query_keeps_the_gpu_sample_leased_until_teardown() {
        let sample = std::rc::Rc::new(());
        let mut completion = GpuCompletion::<(), _>::new();
        let now = Instant::now();
        completion.start(sample.clone(), now);
        assert!(
            completion
                .poll(now + STALL_LIMIT - Duration::from_millis(1), false)
                .unwrap()
                .is_none()
        );
        assert!(matches!(
            completion.poll(now + STALL_LIMIT, false),
            Err(Error::WorkerTimedOut {
                operation: WAIT_OPERATION
            })
        ));
        assert_eq!(std::rc::Rc::strong_count(&sample), 2);
        drop(completion);
        assert_eq!(std::rc::Rc::strong_count(&sample), 1);
    }
}
