use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};

// Keep one slot available for conversion while customers hold up to eight
// decoded outputs, including frames held by concurrent texture registrations.
const CAPACITY: usize = 9;

pub(super) struct OutputTextures<T> {
    slots: Vec<Arc<OutputTexture<T>>>,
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
    pub(super) fn acquire<E>(
        &mut self,
        size: (u32, u32),
        allocate: impl FnOnce() -> Result<T, E>,
    ) -> Result<Option<Arc<OutputTexture<T>>>, E> {
        // Outstanding leases still count toward the limit after a resize.
        self.slots.retain(|slot| {
            Arc::strong_count(slot) > 1
                || (slot.size == size && slot.reusable.load(Ordering::Acquire))
        });
        // The pool issues all leases. Only it can create another reference when
        // it holds the sole reference to the slot.
        if let Some(slot) = self.slots.iter().find(|slot| {
            slot.size == size
                && Arc::strong_count(slot) == 1
                && slot.reusable.load(Ordering::Acquire)
        }) {
            return Ok(Some(slot.clone()));
        }
        if self.slots.len() == CAPACITY {
            return Ok(None);
        }
        let slot = Arc::new(OutputTexture {
            size,
            reusable: AtomicBool::new(true),
            value: allocate()?,
        });
        self.slots.push(slot.clone());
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
        let mut held = std::collections::VecDeque::<Arc<OutputTexture<Cell<usize>>>>::new();
        for frame in 0..36_000 {
            let slot = pool
                .acquire(size, || Ok::<_, ()>(Cell::new(0)))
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
        let mut held = (0..CAPACITY)
            .map(|i| pool.acquire(old, || Ok::<_, ()>(i)).unwrap().unwrap())
            .collect::<Vec<_>>();
        assert!(pool.acquire(old, || Err(())).unwrap().is_none());
        assert!(pool.acquire(new, || Err(())).unwrap().is_none());
        held.pop();
        let resized = pool.acquire(new, || Ok::<_, ()>(100)).unwrap().unwrap();
        resized.retire();
        drop(resized);
        let replacement = pool.acquire(new, || Ok::<_, ()>(200)).unwrap().unwrap();
        assert_eq!(replacement.value, 200);
        drop(pool);
        assert_eq!(Arc::strong_count(&replacement), 1);
        assert!(held.iter().all(|slot| Arc::strong_count(slot) == 1));
    }
}
