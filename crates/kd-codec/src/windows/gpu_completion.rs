use std::collections::VecDeque;

use crate::{Error, Result};

const MAX_CONSECUTIVE_TIMEOUTS: u8 = 3;
pub(crate) const WAIT_OPERATION: &str = "wait for decoder GPU completion";

#[derive(Clone)]
pub(crate) struct GpuCompletion<T> {
    consecutive_timeouts: u8,
    pending: VecDeque<T>,
}

impl<T> GpuCompletion<T> {
    pub(crate) fn new() -> Self {
        Self {
            consecutive_timeouts: 0,
            pending: VecDeque::new(),
        }
    }

    pub(crate) fn finish(&mut self, frame: T, pts: i64, completed: Result<bool>) -> Result<()> {
        if let Ok(true) = completed {
            // An event on the immediate context also covers earlier conversions.
            self.pending.clear();
            self.consecutive_timeouts = 0;
            return Ok(());
        }

        // Keep the input sample alive until the GPU finishes reading its slice.
        self.pending.push_back(frame);
        completed?;
        self.consecutive_timeouts = self.consecutive_timeouts.saturating_add(1);
        if self.consecutive_timeouts < MAX_CONSECUTIVE_TIMEOUTS {
            Err(Error::DecodeOutputTimedOut { pts })
        } else {
            Err(Error::Codec {
                operation: WAIT_OPERATION,
                message: format!("{MAX_CONSECUTIVE_TIMEOUTS} consecutive timeouts"),
            })
        }
    }

    pub(crate) fn release_completed(
        &mut self,
        mut completed: impl FnMut(&T) -> Result<bool>,
    ) -> Result<()> {
        while let Some(frame) = self.pending.front() {
            if !completed(frame)? {
                break;
            }
            self.pending.pop_front();
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn occasional_gpu_completion_timeouts_drop_frames_without_fallback() {
        let mut completion = GpuCompletion::new();
        let queries = [false, true, false, false, true, false];
        for (pts, ready) in (1..).zip(queries) {
            let result = completion.finish(pts, pts, Ok(ready));
            if ready {
                result.unwrap();
                assert!(completion.pending.is_empty());
            } else {
                assert!(
                    matches!(result, Err(Error::DecodeOutputTimedOut { pts: dropped }) if dropped == pts)
                );
                assert_eq!(completion.pending.back(), Some(&pts));
            }
        }
    }

    #[test]
    fn three_consecutive_gpu_completion_timeouts_trigger_fallback() {
        let mut completion = GpuCompletion::new();
        for pts in 1..=2 {
            assert!(matches!(
                completion.finish(pts, pts, Ok(false)),
                Err(Error::DecodeOutputTimedOut { .. })
            ));
        }
        completion.release_completed(|pts| Ok(*pts == 1)).unwrap();
        assert_eq!(completion.pending, [2]);

        // Retiring a frame that missed its deadline does not reset the streak.
        assert!(matches!(
            completion.finish(3, 3, Ok(false)),
            Err(Error::Codec { operation: WAIT_OPERATION, message })
                if message == "3 consecutive timeouts"
        ));
    }

    #[test]
    fn removed_gpu_triggers_fallback_on_the_first_wait() {
        let mut completion = GpuCompletion::new();
        let removed = Error::Codec {
            operation: "check decoder D3D11 device",
            message: "device removed".into(),
        };
        assert!(matches!(
            completion.finish(1, 1, Err(removed)),
            Err(Error::Codec { message, .. }) if message == "device removed"
        ));
    }
}
