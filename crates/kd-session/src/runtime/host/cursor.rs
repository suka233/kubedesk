use std::{collections::VecDeque, time::Duration};

use kd_capture::Point;
use kd_proto::v1::CursorPosition;
use tokio::time::Instant;

const ECHO_WINDOW: Duration = Duration::from_millis(80);
const ECHO_TOLERANCE: u32 = 2;
const MAX_INJECTIONS: usize = 32;

/// Tracks only the moves applied by the session that owns this cursor channel.
#[derive(Default)]
pub(super) struct CursorFeedback {
    injections: VecDeque<(u64, Point, Instant)>,
    observed: Option<(u64, Point)>,
    hidden: bool,
    snapshot_requested: bool,
    pub(super) pending: Option<CursorPosition>,
}

impl CursorFeedback {
    pub(super) fn injected(&mut self, display: u64, point: Point, now: Instant) {
        self.expire(now);
        if self.injections.len() == MAX_INJECTIONS {
            self.injections.pop_front();
        }
        self.injections.push_back((display, point, now));
    }

    pub(super) fn refresh(&mut self) {
        self.snapshot_requested = true;
    }

    pub(super) fn hide(&mut self) {
        self.hidden = true;
        self.pending = None;
    }

    /// The viewer has [`Self::pending`] and draws the cursor again.
    pub(super) fn delivered(&mut self) {
        self.hidden = false;
        self.pending = None;
    }

    pub(super) fn leave_desktop(&mut self) {
        self.observed = None;
        self.hide();
    }

    pub(super) fn observe(&mut self, display: u64, point: Point, now: Instant) {
        let current = (display, point);
        let previous = self.observed;
        let changed = previous != Some(current);
        if !changed && !self.hidden && !self.snapshot_requested {
            return;
        }
        self.observed = Some(current);
        self.expire(now);
        let own = self.injections.iter().rposition(|&(id, target, _)| {
            id == display
                && target.x.abs_diff(point.x) <= ECHO_TOLERANCE
                && target.y.abs_diff(point.y) <= ECHO_TOLERANCE
        });
        if let Some(index) = own {
            // The OS can coalesce moves before the next sample.
            self.injections.drain(..=index);
        }
        // Ordered input can reach the injector before its last move reaches the OS.
        let snapshot = self.snapshot_requested && self.injections.is_empty();
        if snapshot {
            self.snapshot_requested = false;
        }
        if !changed && !self.hidden && !snapshot {
            return;
        }
        // A viewer draws a hidden cursor again only once it receives a position,
        // so the move that reveals it is sent even when it is the viewer's own.
        self.pending = if own.is_none() || snapshot || self.hidden {
            Some(CursorPosition {
                display_id: display,
                x: point.x,
                y: point.y,
                external_move: own.is_none() && changed && previous.is_some() && !snapshot,
            })
        } else {
            None
        };
    }

    fn expire(&mut self, now: Instant) {
        while self
            .injections
            .front()
            .is_some_and(|&(_, _, sent)| now.duration_since(sent) > ECHO_WINDOW)
        {
            self.injections.pop_front();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn matching_uses_display_time_and_pixel_tolerance() {
        let mut cursor = CursorFeedback::default();
        let now = Instant::now();
        let origin = Point { x: 20, y: 30 };
        let target = Point { x: 60, y: 70 };
        let near = Point { x: 62, y: 68 };
        cursor.observe(1, origin, now);
        assert!(!cursor.pending.take().unwrap().external_move);

        cursor.injected(1, target, now);
        cursor.observe(2, near, now);
        assert!(cursor.pending.take().unwrap().external_move);
        cursor.observe(1, near, now + ECHO_WINDOW);
        assert!(cursor.pending.is_none());

        cursor.injected(1, target, now + ECHO_WINDOW);
        cursor.observe(1, target, now + ECHO_WINDOW * 2 + Duration::from_millis(1));
        assert!(cursor.pending.take().unwrap().external_move);
    }

    #[test]
    fn view_only_refresh_waits_for_a_move_that_is_still_reaching_the_os() {
        let mut cursor = CursorFeedback::default();
        let now = Instant::now();
        let origin = Point { x: 20, y: 30 };
        let target = Point { x: 60, y: 70 };
        cursor.observe(1, origin, now);
        cursor.pending.take().unwrap();
        cursor.injected(1, target, now);
        cursor.refresh();
        cursor.observe(1, origin, now + Duration::from_millis(5));
        assert!(cursor.pending.is_none());
        cursor.observe(1, target, now + Duration::from_millis(12));
        let snapshot = cursor.pending.take().unwrap();
        assert_eq!((snapshot.x, snapshot.y), (target.x, target.y));
        assert!(!snapshot.external_move);
    }

    #[test]
    fn a_reveal_by_the_viewers_own_move_is_sent_until_delivered() {
        let mut cursor = CursorFeedback::default();
        let now = Instant::now();
        cursor.observe(1, Point { x: 20, y: 30 }, now);
        cursor.delivered();
        cursor.hide();

        let target = Point { x: 60, y: 70 };
        cursor.injected(1, target, now);
        cursor.observe(1, target, now + Duration::from_millis(5));
        let shown = cursor.pending.unwrap();
        assert_eq!((shown.x, shown.y), (target.x, target.y));
        assert!(!shown.external_move);

        // A full queue keeps it pending; the next own move still carries it.
        let next = Point { x: 64, y: 72 };
        cursor.injected(1, next, now + Duration::from_millis(6));
        cursor.observe(1, next, now + Duration::from_millis(10));
        let shown = cursor.pending.unwrap();
        assert_eq!((shown.x, shown.y), (next.x, next.y));
        assert!(!shown.external_move);
        cursor.delivered();

        let last = Point { x: 70, y: 80 };
        cursor.injected(1, last, now + Duration::from_millis(11));
        cursor.observe(1, last, now + Duration::from_millis(15));
        assert!(cursor.pending.is_none());
    }
}
