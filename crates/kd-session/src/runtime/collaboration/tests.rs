use super::*;
use wire::{PresenceAction as Action, PresenceCommand, PresenceResult as Status};

fn displays() -> DisplayMap {
    DisplayMap::new(vec![kd_capture::DisplayInfo {
        id: "display".into(),
        name: "Display".into(),
        width: 101,
        height: 201,
        scale_factor: 1.0,
        position_pixels: kd_capture::Point { x: 0, y: 0 },
        position_points: kd_capture::LogicalPoint { x: 0.0, y: 0.0 },
        is_primary: true,
        is_virtual: false,
    }])
    .unwrap()
}

fn join(
    host: &CollaborationHost,
    name: &str,
    desktop: u64,
    can_input: bool,
    kind: ParticipantKind,
    release: impl Fn() + 'static,
) -> Membership {
    let mut member = host.register(name.into(), name.into(), Platform::Linux, kind);
    let mut grants = vec![wire::Permission::View];
    if can_input {
        grants.push(wire::Permission::Input);
    }
    member.attach(
        desktop,
        displays(),
        &grants,
        Rc::new(move || {
            release();
            Ok(())
        }),
        None,
    );
    member
}

fn locate(x: i32, y: i32) -> Input {
    Input::Move(Location::from_mouse(
        &displays(),
        &wire::MouseMove {
            display_id: 1,
            x,
            y,
        },
    ))
}

fn press(click: bool) -> Input {
    Input::Press { click }
}

fn command(member: &Membership, action: Action, target: u64) -> Status {
    member.command(PresenceCommand {
        action: action as i32,
        participant_id: target,
        ..Default::default()
    })
}

#[tokio::test(start_paused = true)]
async fn a_single_controller_publishes_only_changes_to_control() {
    let (host, handle) = CollaborationHost::new();
    let a = join(&host, "A", 0, true, ParticipantKind::Remote, || {});
    let mut remote = a.peer.state.subscribe();
    let mut desktops = handle.changes();
    let initial = remote.borrow_and_update().clone();
    assert_eq!(initial.mode(), ControlMode::Idle);
    assert_eq!(initial.holder_id, None);
    assert_eq!(initial.participants.len(), 2);
    assert_eq!(initial.participants[0].id, LOCAL_ID);

    assert!(matches!(
        a.input(locate(3, 7)).unwrap(),
        InputDecision::Inject(None)
    ));
    assert!(remote.has_changed().unwrap());
    let active = remote.borrow_and_update().clone();
    assert_eq!(active.mode(), ControlMode::Automatic);
    assert_eq!(active.holder_id, Some(a.peer.id));
    assert_eq!(desktops.latest()[0].state.holder_id, active.holder_id);

    tokio::time::advance(Duration::from_secs(2)).await;
    for input in [locate(4, 8), press(true)] {
        assert!(matches!(
            a.input(input).unwrap(),
            InputDecision::Inject(None)
        ));
    }
    host.apply(0, HostControl::Transfer(a.peer.id)).unwrap();
    host.apply(0, HostControl::Unlock).unwrap();
    assert!(!remote.has_changed().unwrap());
    assert!(!desktops.0.has_changed().unwrap());
    assert_eq!(remote.borrow().since_ms, active.since_ms);
}

#[tokio::test(start_paused = true)]
async fn spectator_motion_can_be_sampled_without_stealing_and_latest_point_places_first_press() {
    let (host, _) = CollaborationHost::new();
    let released = Rc::new(RefCell::new(Vec::new()));
    let record = released.clone();
    let a = join(&host, "A", 0, true, ParticipantKind::Remote, move || {
        record.borrow_mut().push("released A")
    });
    assert!(matches!(
        a.input(locate(3, 7)).unwrap(),
        InputDecision::Inject(None)
    ));
    let b = join(&host, "B", 0, true, ParticipantKind::Remote, || {});
    let c = join(&host, "C", 0, false, ParticipantKind::Remote, || {});
    let b_id = b.peer.id;
    let mut observed_a = a.peer.pointers.subscribe();
    let mut observed_b = b.peer.pointers.subscribe();
    let mut observed_c = c.peer.pointers.subscribe();
    let mut events = b.peer.shared.events.subscribe();
    assert!(matches!(
        b.input(locate(20, 6)).unwrap(),
        InputDecision::Drop
    ));
    assert!(matches!(
        b.input(locate(75, 90)).unwrap(),
        InputDecision::Drop
    ));
    let (_, signal, first) = observed_a.try_recv().unwrap();
    assert!(!signal);
    assert_eq!(first.participant_id, b_id);
    assert_eq!(first.point.unwrap().x, 0.2);
    assert_eq!(observed_c.try_recv().unwrap().2, first);
    assert!(observed_a.try_recv().is_err());
    assert!(observed_b.try_recv().is_err());

    tokio::time::advance(HANDOFF - Duration::from_millis(1)).await;
    assert!(matches!(
        b.input(Input::Other).unwrap(),
        InputDecision::Drop
    ));
    assert!(matches!(b.input(press(true)).unwrap(), InputDecision::Drop));
    assert!(matches!(
        b.input(press(false)).unwrap(),
        InputDecision::Drop
    ));
    let notice = events.try_recv().unwrap();
    assert_eq!(notice.event.kind(), Event::Blocked);
    assert_eq!(notice.event.participant.unwrap().id, a.peer.id);
    assert!(events.try_recv().is_err());
    for stream in [&mut observed_a, &mut observed_b, &mut observed_c] {
        let (_, signal, point) = stream.try_recv().unwrap();
        assert!(signal);
        assert_eq!(point.point.unwrap().x, 0.75);
    }
    tokio::time::advance(Duration::from_millis(1)).await;
    assert!(matches!(c.input(press(true)).unwrap(), InputDecision::Drop));
    assert_eq!(b.peer.state.borrow().holder_id, Some(a.peer.id));
    let InputDecision::Inject(Some(position)) = b.input(press(true)).unwrap() else {
        panic!("first press should be delivered at the saved pointer");
    };
    assert_eq!(position.mouse(&displays()).unwrap().x, 75);
    assert_eq!(position.mouse(&displays()).unwrap().y, 90);
    assert_eq!(&*released.borrow(), &["released A"]);
    assert_eq!(a.peer.state.borrow().holder_id, Some(b_id));
    assert!(a.peer.clipboard().is_none());
    assert!(b.peer.clipboard().is_some());
    assert!(matches!(
        a.peer.shared_action(),
        Err(Error::ControlRequired)
    ));
    assert_eq!(b.peer.shared_action().unwrap(), 2);
}

#[tokio::test(start_paused = true)]
async fn lock_requests_local_priority_and_departure_preserve_eligibility() {
    let (host, _) = CollaborationHost::new();
    let mut a = join(&host, "A", 0, true, ParticipantKind::Remote, || {});
    let b = join(&host, "B", 0, true, ParticipantKind::Remote, || {});
    let c = join(&host, "C", 0, false, ParticipantKind::Remote, || {});
    assert_eq!(command(&a, Action::Request, 0), Status::Ok);
    assert_eq!(command(&a, Action::Lock, 0), Status::Ok);
    tokio::time::advance(Duration::from_secs(3)).await;
    assert!(matches!(
        b.input(press(false)).unwrap(),
        InputDecision::Drop
    ));
    assert_eq!(command(&c, Action::Request, 0), Status::Denied);
    assert_eq!(command(&b, Action::Request, 0), Status::Ok);
    assert_eq!(a.peer.state.borrow().requesting_ids, [b.peer.id]);
    assert_eq!(command(&a, Action::Reject, b.peer.id), Status::Ok);
    assert_eq!(command(&a, Action::Accept, b.peer.id), Status::Stale);
    assert_eq!(command(&b, Action::Request, 0), Status::Ok);
    assert_eq!(command(&a, Action::Accept, b.peer.id), Status::Ok);
    assert_eq!(command(&b, Action::Lock, 0), Status::Ok);
    host.local_input(0, Instant::now());
    assert_eq!(a.peer.state.borrow().mode(), ControlMode::Local);
    assert!(matches!(b.input(press(true)).unwrap(), InputDecision::Drop));
    tokio::time::advance(Duration::from_secs(1)).await;
    host.local_input(0, Instant::now());
    tokio::time::advance(Duration::from_secs(1)).await;
    assert!(matches!(
        b.input(press(false)).unwrap(),
        InputDecision::Drop
    ));
    tokio::time::advance(Duration::from_millis(500)).await;
    host.tick();
    assert_eq!(a.peer.state.borrow().mode(), ControlMode::Locked);
    host.apply(0, HostControl::Unlock).unwrap();
    assert_eq!(a.peer.state.borrow().mode(), ControlMode::Automatic);
    assert!(host.apply(0, HostControl::Transfer(c.peer.id)).is_err());
    host.apply(0, HostControl::Transfer(a.peer.id)).unwrap();
    assert_eq!(command(&a, Action::GiveBack, 0), Status::Ok);
    assert_eq!(b.peer.state.borrow().mode(), ControlMode::Idle);
    assert!(a.peer.clipboard().is_some());
    assert_eq!(command(&a, Action::Request, 0), Status::Ok);
    assert_eq!(command(&a, Action::Lock, 0), Status::Ok);
    a.detach();
    assert_eq!(b.peer.state.borrow().mode(), ControlMode::Idle);
    assert_eq!(b.peer.state.borrow().participants.len(), 3);
    host.apply(0, HostControl::Transfer(b.peer.id)).unwrap();
    host.apply(0, HostControl::Reclaim).unwrap();
    tokio::time::advance(HANDOFF).await;
    host.tick();
    assert_eq!(b.peer.state.borrow().mode(), ControlMode::Idle);
}

#[tokio::test(start_paused = true)]
async fn login_rooms_are_isolated_and_color_wraps_without_renumbering() {
    let (host, handle) = CollaborationHost::new();
    let a = join(&host, "A", 11, true, ParticipantKind::Remote, || {});
    let b = join(&host, "B", 12, true, ParticipantKind::Remote, || {});
    let first_epoch = b.peer.clipboard().unwrap();
    assert!(matches!(
        a.input(press(true)).unwrap(),
        InputDecision::Inject(None)
    ));
    assert!(matches!(
        b.input(press(true)).unwrap(),
        InputDecision::Inject(None)
    ));
    let guests: Vec<_> = (0..9)
        .map(|idx| {
            join(
                &host,
                &format!("Viewer {idx}"),
                11,
                true,
                ParticipantKind::Remote,
                || {},
            )
        })
        .collect();
    assert_eq!(handle.changes().latest().len(), 2);
    assert_eq!(a.peer.state.borrow().participants.len(), 11);
    assert_eq!(b.peer.state.borrow().participants.len(), 2);
    assert_eq!(b.peer.state.borrow().holder_id, Some(b.peer.id));
    assert_eq!(b.peer.clipboard(), Some(first_epoch));
    let a_state = a.peer.state.borrow();
    assert_eq!(a_state.participants[1].color, 0);
    assert_eq!(a_state.participants[9].color, 0);
    drop(a_state);
    a.permissions(false, false);
    assert!(a.peer.state.borrow().participants.is_empty());
    assert_eq!(guests[0].peer.state.borrow().mode(), ControlMode::Idle);
}

#[cfg(feature = "agent")]
#[tokio::test(start_paused = true)]
async fn an_agent_waits_for_humans_and_a_human_takes_over_without_idle_delay() {
    let (host, _) = CollaborationHost::new();
    let agent = join(&host, "Agent", 0, true, ParticipantKind::Agent, || {});
    let human = join(&host, "Human", 0, true, ParticipantKind::Remote, || {});
    let permit = agent.agent().coordinate_input(0).unwrap();
    assert!(human.agent_wait().is_some());
    assert!(agent.agent().coordinate_input(0).is_err());
    drop(permit);
    assert!(human.agent_wait().is_none());
    assert!(matches!(
        human.input(locate(20, 20)).unwrap(),
        InputDecision::Drop
    ));
    assert!(matches!(
        human.input(press(false)).unwrap(),
        InputDecision::Inject(Some(_))
    ));
    assert!(agent.agent().coordinate_input(0).is_err());
    assert_eq!(command(&human, Action::Lock, 0), Status::Ok);
    tokio::time::advance(Duration::from_secs(2)).await;
    assert!(agent.agent().coordinate_input(0).is_err());
}
