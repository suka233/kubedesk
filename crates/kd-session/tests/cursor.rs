#![cfg(feature = "runtime")]

mod support;

use std::{
    cell::Cell,
    rc::Rc,
    sync::{Arc, Mutex},
    time::Duration,
};

use kd_capture::{CursorPublisher, CursorReader, LogicalPoint, Point, cursor_channel};
use kd_input::{HidUsage, InputInjector, MouseButton, ScrollUnit};
use kd_proto::v1::{self as wire, CloseReason, Permission, session_message::Payload};
use kd_session::{
    HostSession, ViewerSession,
    runtime::{
        RegistryEncoderFactory, SessionEnd, SessionEvent, ViewerHandle, advertise_cursor_follow,
        host_hello, viewer_hello,
    },
};
use kd_testkit::MemoryOptions;
use support::{HostUi, ViewerUi, fake_cursor, pair, policy, resources};
use tokio::sync::broadcast;

#[derive(Clone)]
struct Pointer {
    position: Rc<Cell<Point>>,
    visible: Rc<Cell<bool>>,
    updates: CursorPublisher,
    reader: CursorReader,
    /// Like macOS and Windows after typing: a moved pointer shows itself again.
    reveal_on_move: bool,
}

impl Pointer {
    fn new(reveal_on_move: bool) -> Self {
        let (updates, reader) = cursor_channel();
        let pointer = Self {
            position: Rc::new(Cell::new(Point { x: 17, y: 23 })),
            visible: Rc::new(Cell::new(true)),
            updates,
            reader,
            reveal_on_move,
        };
        pointer.publish();
        pointer
    }

    fn publish(&self) {
        let point = self.position.get();
        let mut state = fake_cursor();
        state.visible = self.visible.get();
        state.position_pixels = point;
        state.position_points = LogicalPoint {
            x: f64::from(point.x),
            y: f64::from(point.y),
        };
        self.updates.publish(state);
    }

    fn move_to(&self, point: Point) {
        self.position.set(point);
        self.publish();
    }

    fn set_visible(&self, visible: bool) {
        self.visible.set(visible);
        self.publish();
    }
}

impl InputInjector for Pointer {
    fn mouse_move(&mut self, _: u64, x: f64, y: f64) -> kd_input::Result<()> {
        if self.reveal_on_move {
            self.visible.set(true);
        }
        self.move_to(Point {
            x: x as i32,
            y: y as i32,
        });
        Ok(())
    }
    fn mouse_button(&mut self, _: MouseButton, _: bool) -> kd_input::Result<()> {
        Ok(())
    }
    fn mouse_wheel(&mut self, _: f64, _: f64, _: ScrollUnit) -> kd_input::Result<()> {
        Ok(())
    }
    fn key(&mut self, _: HidUsage, _: bool) -> kd_input::Result<()> {
        Ok(())
    }
    fn key_char(&mut self, _: char, _: bool) -> kd_input::Result<()> {
        Ok(())
    }
    fn text(&mut self, _: &str) -> kd_input::Result<()> {
        Ok(())
    }
    fn release_all(&mut self) -> kd_input::Result<()> {
        Ok(())
    }
}

async fn connected(pointer: &Pointer, follow: bool) -> (HostSession, ViewerSession, ViewerHandle) {
    let mut pair = pair(MemoryOptions::default()).await;
    let host_ui = HostUi::default();
    let viewer_ui = ViewerUi::default();
    let mut device = host_hello(&RegistryEncoderFactory);
    advertise_cursor_follow(&mut device);
    let mut controller = viewer_hello(&[Permission::View, Permission::Input]);
    if follow {
        advertise_cursor_follow(&mut controller);
    }
    let (host, viewer) = tokio::join!(
        pair.host.authenticate_host(device, policy(true), &host_ui),
        pair.viewer
            .authenticate_viewer(controller, &viewer_ui, &mut pair.viewer_cache),
    );
    for ready in [host.unwrap(), viewer.unwrap()] {
        assert_eq!(
            ready
                .negotiated
                .features
                .contains(&wire::Feature::CursorFollow),
            follow
        );
    }

    let mut resources = resources(Arc::new(Mutex::new(Vec::new())), 320, 180);
    resources.input = Box::new(pointer.clone());
    resources.cursor = pointer.reader.clone();
    let (host, _) = HostSession::new(pair.host, resources, Box::new(host_ui)).unwrap();
    let (viewer, handle, _) = ViewerSession::new(pair.viewer).unwrap();
    (host, viewer, handle)
}

async fn position(events: &mut broadcast::Receiver<SessionEvent>) -> wire::CursorPosition {
    loop {
        if let SessionEvent::CursorPosition(position) = events.recv().await.unwrap() {
            return position;
        }
    }
}

async fn send_move(viewer: &ViewerHandle, display: u64, x: i32, y: i32) {
    viewer
        .send_input(Payload::MouseMove(wire::MouseMove {
            display_id: display,
            x,
            y,
        }))
        .await
        .unwrap();
}

fn assert_no_positions(events: &mut broadcast::Receiver<SessionEvent>) {
    loop {
        match events.try_recv() {
            Err(broadcast::error::TryRecvError::Empty) => return,
            Ok(SessionEvent::CursorPosition(unexpected)) => {
                panic!("received a cursor echo: {unexpected:?}")
            }
            Ok(SessionEvent::CursorShape(_)) => panic!("received the same cursor shape again"),
            Ok(_) => {}
            Err(error) => panic!("cursor events unavailable: {error}"),
        }
    }
}

#[tokio::test(start_paused = true)]
async fn cursor_feedback_is_per_controller_and_opt_in() {
    let pointer = Pointer::new(false);
    let (host_a, viewer_a, a) = connected(&pointer, true).await;
    let (host_b, viewer_b, b) = connected(&pointer, true).await;
    let (old_host, old_viewer, old) = connected(&pointer, false).await;
    let (mut a_events, mut b_events, mut old_events) =
        (a.subscribe(), b.subscribe(), old.subscribe());

    let exercise = async {
        let id = a.wait_displays().await.unwrap().displays[0].id;
        let expected = |x, y, external_move| wire::CursorPosition {
            display_id: id,
            x,
            y,
            external_move,
        };
        for events in [&mut a_events, &mut b_events, &mut old_events] {
            assert_eq!(position(events).await, expected(17, 23, false));
        }
        assert!(a.cursor_follow());
        assert!(!old.cursor_follow());
        assert!(a.cursor_snapshot().shape.is_some());

        send_move(&a, id, 50, 60).await;
        assert_eq!(position(&mut b_events).await, expected(50, 60, true));
        // Keep polling after the matching window expires. A stationary echo
        // must stay suppressed when there is no longer an injection to match.
        tokio::time::sleep(Duration::from_millis(120)).await;
        assert_no_positions(&mut a_events);

        // Switching A to view-only obtains the true position after its last input.
        a.release_input().await.unwrap();
        assert_eq!(position(&mut a_events).await, expected(50, 60, false));

        send_move(&b, id, 80, 90).await;
        assert_eq!(position(&mut a_events).await, expected(80, 90, true));
        tokio::time::sleep(Duration::from_millis(120)).await;
        assert_no_positions(&mut b_events);

        // Move the same pointer without any injection. Both upgraded viewers
        // see the host-side movement.
        pointer.move_to(Point { x: 110, y: 120 });
        assert_eq!(position(&mut a_events).await, expected(110, 120, true));
        assert_eq!(position(&mut b_events).await, expected(110, 120, true));

        send_move(&old, id, 140, 150).await;
        assert_eq!(position(&mut a_events).await, expected(140, 150, true));
        assert_eq!(position(&mut b_events).await, expected(140, 150, true));
        loop {
            if position(&mut old_events).await == expected(140, 150, false) {
                break;
            }
        }
        // Legacy clients still receive periodic positions for their own movement.
        assert_eq!(position(&mut old_events).await, expected(140, 150, false));

        pointer.set_visible(false);
        for events in [&mut a_events, &mut b_events, &mut old_events] {
            loop {
                if matches!(events.recv().await.unwrap(), SessionEvent::CursorHidden) {
                    break;
                }
            }
        }
        pointer.move_to(Point { x: 150, y: 160 });
        pointer.set_visible(true);
        assert_eq!(position(&mut a_events).await, expected(150, 160, true));
        assert_eq!(position(&mut b_events).await, expected(150, 160, true));

        for viewer in [a, b, old] {
            viewer.close(CloseReason::Normal).await.unwrap();
        }
    };
    let (host_a, viewer_a, host_b, viewer_b, old_host, old_viewer, ()) =
        tokio::time::timeout(Duration::from_secs(5), async {
            tokio::join!(
                host_a.run(),
                viewer_a.run(),
                host_b.run(),
                viewer_b.run(),
                old_host.run(),
                old_viewer.run(),
                exercise,
            )
        })
        .await
        .unwrap();
    for result in [host_a, viewer_a, host_b, viewer_b, old_host, old_viewer] {
        assert_eq!(result.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    }
}

#[tokio::test(start_paused = true)]
async fn a_cursor_hidden_by_typing_returns_when_the_controller_moves_it() {
    let pointer = Pointer::new(true);
    let (host, viewer, handle) = connected(&pointer, true).await;
    let mut events = handle.subscribe();

    let exercise = async {
        let id = handle.wait_displays().await.unwrap().displays[0].id;
        position(&mut events).await;

        // The system hides the pointer while the user types.
        pointer.set_visible(false);
        loop {
            if matches!(events.recv().await.unwrap(), SessionEvent::CursorHidden) {
                break;
            }
        }
        // The controller's own move shows it again. Its position is not news to
        // the controller, but it is the only sign that the cursor is back.
        send_move(&handle, id, 50, 60).await;
        assert_eq!(
            position(&mut events).await,
            wire::CursorPosition {
                display_id: id,
                x: 50,
                y: 60,
                external_move: false,
            }
        );
        assert!(handle.cursor_snapshot().position.is_some());
        // Once shown, the controller's moves are not echoed back.
        send_move(&handle, id, 70, 80).await;
        tokio::time::sleep(Duration::from_millis(120)).await;
        assert_no_positions(&mut events);

        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(5), async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    for result in [host, viewer] {
        assert_eq!(result.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    }
}
