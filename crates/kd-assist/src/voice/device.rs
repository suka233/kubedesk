use super::*;
use std::{
    collections::VecDeque,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
};

static IN_USE: AtomicBool = AtomicBool::new(false);

pub(super) struct DeviceLease;
impl DeviceLease {
    pub(super) fn acquire() -> Result<Self> {
        IN_USE
            .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
            .map_err(|_| Error::VoiceBusy)?;
        Ok(Self)
    }
}
impl Drop for DeviceLease {
    fn drop(&mut self) {
        IN_USE.store(false, Ordering::Release);
    }
}

/// Converts callbacks of arbitrary length to fixed-size, bounded frames.
pub(super) struct Capture {
    phase: u64,
    pending: Vec<f32>,
    sequence: u64,
    frames: mpsc::Sender<Frame>,
}
impl Capture {
    pub(super) fn new(frames: mpsc::Sender<Frame>) -> Self {
        Self {
            phase: 0,
            pending: Vec::with_capacity(FRAME_SAMPLES),
            sequence: 0,
            frames,
        }
    }
    pub(super) fn push(&mut self, samples: impl IntoIterator<Item = f32>, rate: u32) {
        for sample in samples {
            self.phase += u64::from(SAMPLE_RATE);
            while self.phase >= u64::from(rate) {
                self.phase -= u64::from(rate);
                self.pending.push(sample);
                if self.pending.len() == FRAME_SAMPLES {
                    let samples =
                        std::mem::replace(&mut self.pending, Vec::with_capacity(FRAME_SAMPLES));
                    let _ = self.frames.try_send(Frame {
                        sequence: self.sequence,
                        samples,
                    });
                    self.sequence += 1;
                }
            }
        }
    }
}

/// Drops oldest playback samples if the device falls behind.
#[derive(Default, Clone)]
pub(super) struct Speaker(Arc<Mutex<VecDeque<f32>>>);
impl Speaker {
    pub(super) fn push(&self, pcm: &[f32]) {
        let capacity = FRAME_SAMPLES * 3;
        let pcm = &pcm[pcm.len().saturating_sub(capacity)..];
        let mut queue = self.0.lock().expect("voice playback poisoned");
        let excess = (queue.len() + pcm.len()).saturating_sub(capacity);
        queue.drain(..excess);
        queue.extend(pcm);
    }
    pub(super) fn fill<T>(&self, output: &mut [T], convert: impl Fn(f32) -> T) {
        let mut queue = self.0.lock().expect("voice playback poisoned");
        for sample in output {
            *sample = convert(queue.pop_front().unwrap_or(0.0));
        }
    }
}
