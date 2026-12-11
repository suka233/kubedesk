use kd_proto::v1::{self as wire, Feature, session_message::Payload};
use prost::Message;

#[test]
fn title_bar_geometry_is_optional_for_older_window_readers() {
    #[derive(PartialEq, Message)]
    struct OlderWindow {
        #[prost(uint64, tag = "1")]
        window_id: u64,
        #[prost(uint64, optional, tag = "14")]
        stream_id: Option<u64>,
    }

    let old = OlderWindow {
        window_id: 10,
        stream_id: Some(5),
    };
    let mut window = wire::AppViewWindow::decode(old.encode_to_vec().as_slice()).unwrap();
    assert!(window.title_bar.is_none() && window.window_buttons.is_none());
    window.title_bar = Some(wire::AppViewWindowRect {
        width: 320.0,
        height: 28.0,
        ..Default::default()
    });
    window.window_buttons = Some(wire::AppViewWindowRect {
        x: 8.0,
        y: 5.0,
        width: 58.0,
        height: 14.0,
    });
    assert_eq!(
        OlderWindow::decode(window.encode_to_vec().as_slice()).unwrap(),
        old
    );
}

#[test]
fn display_extensions_keep_their_control_tags() {
    assert_eq!(Feature::MultiDisplay as i32, 23);
    assert_eq!(Feature::VirtualDisplay as i32, 24);
    let messages = [
        Payload::SubscribeDisplays(wire::SubscribeDisplays {
            display_ids: vec![1, 3],
            ..Default::default()
        }),
        Payload::DisplayStreamFailure(wire::DisplayStreamFailure {
            display_id: 3,
            status: wire::DisplayStreamStatus::CaptureFailed as i32,
        }),
        Payload::AddVirtualDisplay(wire::AddVirtualDisplay {
            request_id: 1,
            width: 640,
            height: 480,
        }),
        Payload::VirtualDisplayResult(wire::VirtualDisplayResult {
            request_id: 1,
            display_id: 3,
            status: wire::VirtualDisplayStatus::Success as i32,
        }),
        Payload::RemoveVirtualDisplay(wire::RemoveVirtualDisplay {
            request_id: 2,
            display_id: 3,
        }),
    ];
    for (offset, payload) in messages.into_iter().enumerate() {
        let message = wire::SessionMessage {
            payload: Some(payload),
        };
        let bytes = message.encode_to_vec();
        let tag = prost::decode_length_delimiter(&bytes[..]).unwrap();
        assert_eq!(tag, ((850 + offset) << 3) | 2);
        assert_eq!(
            wire::SessionMessage::decode(bytes.as_slice()).unwrap(),
            message
        );
    }
    assert_eq!(
        wire::Display {
            is_virtual: true,
            ..Default::default()
        }
        .encode_to_vec(),
        [0xb8, 0x35, 1],
    );
}

#[test]
fn display_kinds_and_ordinals_are_compatible_with_the_original_fields() {
    #[derive(Clone, PartialEq, Message)]
    struct LegacyDisplay {
        #[prost(uint64, tag = "1")]
        id: u64,
        #[prost(string, tag = "2")]
        name: String,
        #[prost(bool, tag = "855")]
        is_virtual: bool,
    }

    assert_eq!(Feature::MatchWindowMultiDisplay as i32, 32);
    for (kind, name, is_virtual, virtual_ordinal) in [
        (
            wire::DisplayKind::Physical,
            "Built-in Retina Display",
            false,
            None,
        ),
        (wire::DisplayKind::WindowMatch, "Window Match", true, None),
        (
            wire::DisplayKind::RemoteVirtual,
            "Virtual Display",
            true,
            Some(2),
        ),
        (
            wire::DisplayKind::Workspace,
            "Workspace Display",
            false,
            None,
        ),
        (wire::DisplayKind::AppView, "Browser", true, None),
    ] {
        let display = wire::Display {
            id: 7,
            name: name.into(),
            is_virtual,
            kind: kind as i32,
            virtual_ordinal,
            ..Default::default()
        };
        let bytes = display.encode_to_vec();
        assert_eq!(wire::Display::decode(&bytes[..]).unwrap(), display);

        let legacy = LegacyDisplay::decode(&bytes[..]).unwrap();
        assert_eq!(
            (legacy.id, legacy.name.as_str(), legacy.is_virtual),
            (7, name, is_virtual)
        );
        let from_legacy = wire::Display::decode(&legacy.encode_to_vec()[..]).unwrap();
        assert_eq!(from_legacy.kind(), wire::DisplayKind::Unspecified);
        assert_eq!(from_legacy.virtual_ordinal, None);
        assert_eq!(from_legacy.name, name);
        assert_eq!(from_legacy.is_virtual, is_virtual);
    }
}

#[test]
fn window_match_fields_use_new_control_tags() {
    assert_eq!(Feature::MatchWindow as i32, 26);
    let status = wire::VirtualDisplayStatus::AccessibilityDenied;
    let payloads = [
        (
            859,
            Payload::MatchWindowRequest(wire::MatchWindowRequest {
                request_id: 1,
                action: wire::MatchWindowAction::Resize as i32,
                size: Some(wire::MatchWindowSize {
                    width: 1920,
                    height: 1080,
                    hi_dpi: true,
                    max_width: 3840,
                    max_height: 2160,
                }),
            }),
        ),
        (
            860,
            Payload::MatchWindowResult(wire::MatchWindowResult {
                request_id: 0,
                status: status as i32,
                display: None,
                subscription: Some(wire::SubscribeDisplays {
                    display_ids: vec![2, 1],
                    ..Default::default()
                }),
                ..Default::default()
            }),
        ),
    ];
    for (tag, payload) in payloads {
        let message = wire::SessionMessage {
            payload: Some(payload),
        };
        let encoded = message.encode_to_vec();
        assert_eq!(
            prost::decode_length_delimiter(encoded.as_slice()).unwrap(),
            tag << 3 | 2
        );
        assert_eq!(
            wire::SessionMessage::decode(encoded.as_slice()).unwrap(),
            message
        );
    }
    let list = wire::DisplayList {
        match_window_status: status as i32,
        ..Default::default()
    };
    assert_eq!(
        prost::decode_length_delimiter(list.encode_to_vec().as_slice()).unwrap(),
        861 << 3
    );
}

#[test]
fn window_takeover_extends_the_existing_wire_messages() {
    use wire::{MatchWindowAction as Action, VirtualDisplayStatus as Status};
    assert_eq!(Action::TakeOver as i32, 4);
    assert_eq!(Status::ControlRequired as i32, 13);
    assert_eq!(Status::TakenOver as i32, 14);

    let participant = u64::from(u32::MAX) + 1;
    let hello = wire::Hello {
        match_window_takeover: true,
        ..Default::default()
    };
    let list = wire::DisplayList {
        match_window_status: Status::Occupied as i32,
        match_window_occupant_participant_id: Some(participant),
        ..Default::default()
    };
    assert_eq!(
        wire::Hello::decode(hello.encode_to_vec().as_slice()).unwrap(),
        hello
    );
    assert_eq!(
        wire::DisplayList::decode(list.encode_to_vec().as_slice()).unwrap(),
        list
    );
    for result in [
        wire::MatchWindowResult {
            request_id: 1,
            status: Status::Occupied as i32,
            occupant_participant_id: Some(participant),
            ..Default::default()
        },
        wire::MatchWindowResult {
            status: Status::TakenOver as i32,
            taken_over_by_participant_id: Some(participant),
            ..Default::default()
        },
    ] {
        assert_eq!(
            wire::MatchWindowResult::decode(result.encode_to_vec().as_slice()).unwrap(),
            result
        );
    }
}

#[test]
fn app_view_hello_field_is_compatible_with_legacy_peers() {
    #[derive(Clone, PartialEq, Message)]
    struct LegacyHello {
        #[prost(message, optional, tag = "4")]
        capabilities: Option<wire::Capabilities>,
    }

    let app_view_only = wire::Hello {
        app_view: true,
        ..Default::default()
    };
    assert_eq!(app_view_only.encode_to_vec(), [0xe8, 0x35, 0x01]); // Field 861, varint true.

    let legacy = LegacyHello {
        capabilities: Some(wire::Capabilities {
            channels: vec![
                wire::ChannelKind::Control as i32,
                wire::ChannelKind::Video as i32,
            ],
            ..Default::default()
        }),
    };
    let legacy_bytes = legacy.encode_to_vec();
    let mut hello = wire::Hello::decode(legacy_bytes.as_slice()).unwrap();
    assert!(!hello.app_view);

    hello.app_view = true;
    let bytes = hello.encode_to_vec();
    assert_eq!(wire::Hello::decode(bytes.as_slice()).unwrap(), hello);
    assert_eq!(LegacyHello::decode(bytes.as_slice()).unwrap(), legacy);

    #[derive(Clone, PartialEq, Message)]
    struct SingleWindowHello {
        #[prost(bool, tag = "861")]
        app_view: bool,
    }
    let seamless = wire::Hello {
        app_view_windows: true,
        ..Default::default()
    };
    assert_eq!(seamless.encode_to_vec(), [0xc0, 0x36, 0x01]);
    hello.app_view_windows = true;
    assert!(
        SingleWindowHello::decode(hello.encode_to_vec().as_slice())
            .unwrap()
            .app_view
    );
    let old = SingleWindowHello { app_view: true }.encode_to_vec();
    assert!(
        !wire::Hello::decode(old.as_slice())
            .unwrap()
            .app_view_windows
    );
    assert!(
        !wire::Hello::decode(old.as_slice())
            .unwrap()
            .app_view_notifications
    );
    let notifications = wire::Hello {
        app_view_notifications: true,
        ..Default::default()
    };
    assert_eq!(notifications.encode_to_vec(), [0xc8, 0x36, 0x01]);
    hello.app_view_notifications = true;
    assert!(
        SingleWindowHello::decode(hello.encode_to_vec().as_slice())
            .unwrap()
            .app_view
    );
}

#[test]
fn application_activity_payloads_keep_their_control_tags() {
    app_view_round_trip(
        866,
        Payload::AppViewNotification(wire::AppViewNotification {
            app_view_id: 0,
            app_name: "Example".into(),
            title: "New message".into(),
            body: "Hello".into(),
            timestamp_ms: 1_800_000_000_000,
            sequence: 3,
        }),
    );
    for text in ["7", "99+", ""] {
        app_view_round_trip(
            867,
            Payload::AppViewBadge(wire::AppViewBadge {
                text: text.into(),
                app_view_id: 0,
            }),
        );
    }
}

#[test]
fn app_window_visibility_keeps_its_hello_and_control_tags() {
    let hello = wire::Hello {
        app_view_window_visibility: true,
        ..Default::default()
    };
    assert_eq!(hello.encode_to_vec(), [0xe0, 0x36, 0x01]);
    for visible in [false, true] {
        app_view_round_trip(
            873,
            Payload::AppViewWindowVisibility(wire::AppViewWindowVisibility {
                window_id: 14,
                stream_id: 80,
                visible,
                ..Default::default()
            }),
        );
    }
}

#[test]
fn window_presence_and_subscription_are_additive_control_fields() {
    #[derive(Clone, PartialEq, prost::Message)]
    struct OlderVisibility {
        #[prost(uint64, tag = "1")]
        window_id: u64,
        #[prost(uint64, tag = "2")]
        stream_id: u64,
        #[prost(bool, tag = "3")]
        visible: bool,
    }
    let update = wire::AppViewWindowVisibility {
        window_id: 14,
        stream_id: 80,
        visible: true,
        presence: wire::AppViewWindowPresence::Background as i32,
    };
    let legacy = OlderVisibility::decode(update.encode_to_vec().as_slice()).unwrap();
    assert_eq!(
        (legacy.window_id, legacy.stream_id, legacy.visible),
        (14, 80, true)
    );
    app_view_round_trip(873, Payload::AppViewWindowVisibility(update));
    app_view_round_trip(
        850,
        Payload::SubscribeDisplays(wire::SubscribeDisplays {
            app_view_windows: Some(wire::AppViewWindowSubscription {
                app_view_id: 3,
                window_ids: vec![14],
                subscribed: false,
            }),
            ..Default::default()
        }),
    );
}

#[test]
fn seamless_windows_wire_round_trips() {
    let position = wire::MouseMove {
        display_id: 5,
        x: -12,
        y: 78,
    };
    for (action, operation, pointer) in [
        (wire::AppViewAction::Start, None, None),
        (
            wire::AppViewAction::Window,
            Some(wire::AppViewWindowOperation {
                window_id: 100,
                action: wire::AppViewWindowAction::Resize as i32,
                width_px: 590,
                height_px: 400,
            }),
            None,
        ),
        (wire::AppViewAction::ProbeDrag, None, Some(position)),
    ] {
        app_view_round_trip(
            861,
            Payload::AppViewRequest(wire::AppViewRequest {
                request_id: 1,
                action: action as i32,
                seamless: action == wire::AppViewAction::Start,
                window_operation: operation,
                pointer,
                ..Default::default()
            }),
        );
    }
    app_view_round_trip(
        863,
        Payload::AppViewWindows(wire::AppViewWindows {
            app_view_id: 0,
            stream_limit_reached: false,
            display_id: 4,
            windows: vec![
                wire::AppViewWindow {
                    window_id: 100,
                    kind: wire::AppViewWindowKind::Normal as i32,
                    width_px: 600,
                    width_points: 300.0,
                    stream_id: Some(5),
                    capture_x_px: -12,
                    title_bar: Some(wire::AppViewWindowRect {
                        width: 300.0,
                        height: 28.0,
                        ..Default::default()
                    }),
                    window_buttons: Some(wire::AppViewWindowRect {
                        x: 8.0,
                        y: 5.0,
                        width: 58.0,
                        height: 14.0,
                    }),
                    ..Default::default()
                },
                wire::AppViewWindow {
                    window_id: 101,
                    kind: wire::AppViewWindowKind::Sheet as i32,
                    parent_window_id: Some(100),
                    stream_id: Some(5),
                    ..Default::default()
                },
            ],
            icon_png: vec![137, 80, 78, 71],
            subscription: Some(wire::SubscribeDisplays {
                display_ids: vec![1, 5],
                ..Default::default()
            }),
        }),
    );
    app_view_round_trip(
        864,
        Payload::AppViewDrag(wire::AppViewDrag {
            app_view_id: 0,
            window_id: 100,
            stream_id: 5,
            phase: wire::AppViewDragPhase::Move as i32,
            dx_points: -7.5,
            dy_points: 12.0,
        }),
    );
    app_view_round_trip(
        865,
        Payload::AppViewPointer(wire::AppViewPointer {
            position: Some(position),
            action: Some(wire::app_view_pointer::Action::Button(wire::MouseButton {
                button: wire::MouseButtonKind::Left as i32,
                state: wire::KeyState::Down as i32,
            })),
        }),
    );
}

#[test]
fn app_view_protocol_has_stable_tags_and_preserves_catalog_and_end_updates() {
    use wire::{AppViewAction as Action, AppViewEndReason as Reason, AppViewStatus as Status};
    assert_eq!(Feature::AppView as i32, 33);
    assert_eq!(wire::DisplayKind::AppView as i32, 5);

    let size = wire::MatchWindowSize {
        width: 1920,
        height: 1080,
        max_width: 3840,
        max_height: 2160,
        hi_dpi: true,
    };
    for action in [
        Action::List,
        Action::Start,
        Action::Resize,
        Action::End,
        Action::TakeOver,
        Action::FocusDisplay,
        Action::SetKeyMapping,
    ] {
        let request = wire::AppViewRequest {
            request_id: 19,
            action: action as i32,
            app_id: if matches!(action, Action::Start | Action::TakeOver) {
                7
            } else {
                0
            },
            size: matches!(action, Action::Start | Action::Resize | Action::TakeOver)
                .then_some(size),
            display_id: (action == Action::FocusDisplay).then_some(4),
            key_mapping_enabled: (action == Action::SetKeyMapping).then_some(false),
            input_controls: true,
            ..Default::default()
        };
        app_view_round_trip(861, Payload::AppViewRequest(request));
    }
    for result in [
        wire::AppViewResult {
            request_id: 19,
            status: Status::Success as i32,
            apps: vec![wire::WorkspaceApp {
                id: 7,
                name: "Browser".into(),
                running: true,
                launchable: true,
                icon_png: vec![137, 80, 78, 71],
                identifier: Some("com.example.browser".into()),
            }],
            ..Default::default()
        },
        wire::AppViewResult {
            request_id: 20,
            status: Status::Success as i32,
            display: Some(wire::AppViewDisplay {
                app_view_id: 0,
                display_id: 4,
                width: 1920,
                height: 1080,
                hi_dpi: true,
                app_name: "Browser".into(),
                seamless: false,
            }),
            subscription: Some(wire::SubscribeDisplays {
                display_ids: vec![1, 4],
                ..Default::default()
            }),
            input_controls: true,
            key_mapping: Some(wire::AppViewKeyMapping {
                applies: true,
                enabled: true,
                default: true,
            }),
            ..Default::default()
        },
        wire::AppViewResult {
            status: Status::Success as i32,
            notice: Some(Box::new(wire::AppViewNotice {
                app_view_id: 0,
                kind: wire::AppViewNoticeKind::SystemWindow as i32,
                app_name: "Browser".into(),
                owner: "SecurityAgent".into(),
                seq: 12,
                display_id: Some(1),
            })),
            ..Default::default()
        },
        wire::AppViewResult {
            request_id: 21,
            status: Status::Occupied as i32,
            occupant_participant_id: Some(314),
            ..Default::default()
        },
        wire::AppViewResult {
            status: Status::Success as i32,
            end_reason: Reason::TakenOver as i32,
            taken_over_by_participant_id: Some(315),
            subscription: Some(wire::SubscribeDisplays {
                display_ids: vec![1],
                ..Default::default()
            }),
            ..Default::default()
        },
    ] {
        app_view_round_trip(862, Payload::AppViewResult(result));
    }
    let list = wire::DisplayList {
        app_view_status: Status::Occupied as i32,
        app_view_occupant_participant_id: Some(314),
        ..Default::default()
    };
    let encoded = list.encode_to_vec();
    assert_eq!(
        prost::decode_length_delimiter(encoded.as_slice()).unwrap(),
        863 << 3
    );
    assert_eq!(wire::DisplayList::decode(encoded.as_slice()).unwrap(), list);
}

#[test]
fn multi_view_envelopes_round_trip_an_addressed_end() {
    app_view_round_trip(
        871,
        Payload::AppViewMultiRequest(wire::AppViewRequest {
            request_id: 18,
            action: wire::AppViewAction::End as i32,
            app_view_id: 3,
            ..Default::default()
        }),
    );
    app_view_round_trip(
        872,
        Payload::AppViewMultiResult(wire::AppViewResult {
            request_id: 18,
            status: wire::AppViewStatus::Success as i32,
            end_reason: wire::AppViewEndReason::Requested as i32,
            app_view_id: 3,
            ..Default::default()
        }),
    );
    let hello = wire::Hello {
        app_view_multi: true,
        ..Default::default()
    };
    assert_eq!(hello.encode_to_vec(), vec![0xd8, 0x36, 1]);
    assert!(
        wire::Hello::decode(hello.encode_to_vec().as_slice())
            .unwrap()
            .app_view_multi
    );
}

fn app_view_round_trip(tag: usize, payload: Payload) {
    let message = wire::SessionMessage {
        payload: Some(payload),
    };
    let encoded = message.encode_to_vec();
    assert_eq!(
        prost::decode_length_delimiter(encoded.as_slice()).unwrap(),
        tag << 3 | 2
    );
    assert_eq!(
        wire::SessionMessage::decode(encoded.as_slice()).unwrap(),
        message
    );
}
