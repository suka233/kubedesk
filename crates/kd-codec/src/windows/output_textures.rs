use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

// Keep one slot available for conversion while customers hold up to eight
// decoded outputs, including frames held by concurrent texture registrations.
const CAPACITY: usize = 9;
const UHD_PIXELS: u64 = 3840 * 2160;
const IDLE_RESERVE: Duration = Duration::from_secs(2);

pub(super) struct OutputTextures<T> {
    slots: Vec<Slot<T>>,
}

struct Slot<T> {
    texture: Arc<OutputTexture<T>>,
    last_used: Instant,
}

impl<T> Default for OutputTextures<T> {
    fn default() -> Self {
        Self { slots: Vec::new() }
    }
}

pub(super) struct OutputTexture<T> {
    size: (u32, u32),
    reusable: AtomicBool,
    pub(super) value: T,
}

impl<T> OutputTexture<T> {
    pub(super) fn retire(&self) {
        self.reusable.store(false, Ordering::Release);
    }
}

impl<T> OutputTextures<T> {
    pub(super) fn clear(&mut self) {
        self.slots.clear();
    }

    pub(super) fn acquire<E>(
        &mut self,
        size: (u32, u32),
        now: Instant,
        allocate: impl FnOnce() -> Result<T, E>,
    ) -> Result<Option<Arc<OutputTexture<T>>>, E> {
        let large = u64::from(size.0) * u64::from(size.1) >= UHD_PIXELS;
        let mut has_spare = false;
        // Outstanding leases still count toward the limit after a resize.
        self.slots.retain(|slot| {
            let texture = &slot.texture;
            if Arc::strong_count(texture) > 1 {
                return true;
            }
            if texture.size != size || !texture.reusable.load(Ordering::Acquire) {
                return false;
            }
            // Keep one writable texture for a sparse stream, and give recently
            // used UHD slots time to cover fluctuations in renderer demand.
            let first_spare = !std::mem::replace(&mut has_spare, true);
            !large || first_spare || now.duration_since(slot.last_used) < IDLE_RESERVE
        });
        // The pool issues all leases. Only it can create another reference when
        // it holds the sole reference to the slot.
        if let Some(slot) = self.slots.iter_mut().find(|slot| {
            slot.texture.size == size
                && Arc::strong_count(&slot.texture) == 1
                && slot.texture.reusable.load(Ordering::Acquire)
        }) {
            slot.last_used = now;
            return Ok(Some(slot.texture.clone()));
        }
        if self.slots.len() == CAPACITY {
            return Ok(None);
        }
        let slot = Arc::new(OutputTexture {
            size,
            reusable: AtomicBool::new(true),
            value: allocate()?,
        });
        self.slots.push(Slot {
            texture: slot.clone(),
            last_used: now,
        });
        Ok(Some(slot))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    #[test]
    fn steady_stream_reuses_the_same_slots_while_frames_are_leased() {
        let mut pool = OutputTextures::default();
        let size = (3840, 2160);
        let start = Instant::now();
        let mut held = std::collections::VecDeque::<Arc<OutputTexture<Cell<usize>>>>::new();
        for frame in 0..36_000 {
            let slot = pool
                .acquire(
                    size,
                    start + Duration::from_millis(frame as u64 * 16),
                    || Ok::<_, ()>(Cell::new(0)),
                )
                .unwrap()
                .unwrap();
            slot.value.set(frame);
            for (index, slot) in held.iter().enumerate() {
                assert_eq!(slot.value.get(), frame - held.len() + index);
            }
            held.push_back(slot);
            if held.len() == 3 {
                held.pop_front();
            }
        }
        assert_eq!(pool.slots.len(), 3);
    }

    #[test]
    fn leases_bound_all_sizes_and_a_retired_texture_is_never_reused() {
        let mut pool = OutputTextures::default();
        let old = (3840, 2160);
        let new = (1920, 1080);
        let now = Instant::now();
        let mut held = (0..CAPACITY)
            .map(|i| pool.acquire(old, now, || Ok::<_, ()>(i)).unwrap().unwrap())
            .collect::<Vec<_>>();
        assert!(pool.acquire(old, now, || Err(())).unwrap().is_none());
        assert!(pool.acquire(new, now, || Err(())).unwrap().is_none());
        held.pop();
        let resized = pool
            .acquire(new, now, || Ok::<_, ()>(100))
            .unwrap()
            .unwrap();
        resized.retire();
        drop(resized);
        let replacement = pool
            .acquire(new, now, || Ok::<_, ()>(200))
            .unwrap()
            .unwrap();
        assert_eq!(replacement.value, 200);
        pool.clear();
        assert_eq!(Arc::strong_count(&replacement), 1);
        assert!(held.iter().all(|slot| Arc::strong_count(slot) == 1));
    }

    #[test]
    fn uhd_pool_releases_cold_spares_and_keeps_outstanding_leases() {
        let start = Instant::now();
        for (size, expected) in [((3840, 2160), 2), ((1920, 1080), 5)] {
            let mut pool = OutputTextures::default();
            let mut held: Vec<_> = (0..5)
                .map(|i| {
                    pool.acquire(size, start, || Ok::<_, ()>(i))
                        .unwrap()
                        .unwrap()
                })
                .collect();
            let last = held.pop().unwrap();
            drop(held);
            let spare = pool
                .acquire(size, start + IDLE_RESERVE / 2, || Err(()))
                .unwrap()
                .unwrap();
            assert_eq!(pool.slots.len(), 5);
            drop(spare);
            let spare = pool
                .acquire(size, start + IDLE_RESERVE, || Err(()))
                .unwrap()
                .unwrap();
            assert_eq!(pool.slots.len(), expected);
            assert_eq!(last.value, 4);
            let old_spare = Arc::downgrade(&spare);
            drop(spare);

            // A replacement decoder gets its own pool. The old pool releases
            // its allocation while the renderer can finish reading its frame.
            pool.clear();
            assert!(old_spare.upgrade().is_none());
            assert_eq!(Arc::strong_count(&last), 1);
            let next = pool
                .acquire(size, start + IDLE_RESERVE, || Ok::<_, ()>(9))
                .unwrap()
                .unwrap();
            assert_eq!(next.value, 9);
            assert_eq!(last.value, 4);
        }
    }
}
