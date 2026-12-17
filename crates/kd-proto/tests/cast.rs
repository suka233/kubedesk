use kd_proto::v1::{
    Capabilities, CastRequest, CastResult, CastScreen, CastSourceKind, CastStatus, Hello,
    MouseMove, PenEvent, PenPhase, Platform, SessionMessage, session_message::Payload,
};
use prost::Message;

// The portion of Hello known before casts existed.
#[derive(Clone, PartialEq, Message)]
struct LegacyHello {
    #[prost(uint32, tag = "1")]
    protocol_version: u32,
    #[prost(message, optional, tag = "4")]
    capabilities: Option<Capabilities>,
}

#[test]
fn cast_capability_is_optional_in_both_directions() {
    let hello = Hello {
        protocol_version: kd_proto::PROTOCOL_VERSION,
        capabilities: Some(Capabilities::default()),
        cast: true,
        second_screen_pen: true,
        mobile_display_latency: true,
        ..Default::default()
    };
    let legacy = LegacyHello::decode(hello.encode_to_vec().as_slice()).unwrap();
    assert_eq!(legacy.protocol_version, hello.protocol_version);
    assert_eq!(legacy.capabilities, hello.capabilities);
    let decoded = Hello::decode(legacy.encode_to_vec().as_slice()).unwrap();
    assert!(!decoded.cast);
    assert!(!decoded.second_screen_pen && !decoded.mobile_display_latency);
}

#[derive(Clone, PartialEq, Message)]
struct LegacyInput {
    #[prost(message, optional, tag = "30")]
    mouse_move: Option<MouseMove>,
}

#[test]
fn pen_envelope_round_trips_and_older_receivers_ignore_it() {
    let message = SessionMessage {
        payload: Some(Payload::PenEvent(PenEvent {
            display_id: 2,
            x: 54.25,
            y: 120.,
            phase: PenPhase::Down as i32,
            pressure: Some(0.),
            tilt_x: Some(-38),
            tilt_y: None,
        })),
    };
    let bytes = message.encode_to_vec();
    let key = u16::from(bytes[0] & 0x7f) | u16::from(bytes[1]) << 7;
    assert_eq!(key >> 3, 1000);
    assert_eq!(SessionMessage::decode(bytes.as_slice()).unwrap(), message);
    assert!(
        LegacyInput::decode(bytes.as_slice())
            .unwrap()
            .mouse_move
            .is_none()
    );
    let legacy = LegacyInput {
        mouse_move: Some(MouseMove {
            display_id: 2,
            x: 8,
            y: 16,
        }),
    };
    assert_eq!(
        SessionMessage::decode(legacy.encode_to_vec().as_slice())
            .unwrap()
            .payload,
        legacy.mouse_move.map(Payload::MouseMove),
    );
}

#[test]
fn cast_metadata_round_trips_in_the_reserved_range() {
    let request = CastRequest {
        source_kind: CastSourceKind::Display as i32,
        source_name: "Second display".into(),
        with_audio: false,
        allow_control: true,
        display_id: Some("display-two".into()),
        with_code: true,
        code_generation: vec![1; 16],
        second_screen: None,
        cast_replaced_close: true,
    };
    let response = CastResult {
        status: CastStatus::Accepted as i32,
        screen: Some(CastScreen {
            pixel_width: 2388,
            pixel_height: 1668,
            scale: 2.0,
            refresh_hz: 120.0,
            platform: Platform::Ios as i32,
            touch: true,
        }),
        viewer: Some(Capabilities::default()),
        ..Default::default()
    };
    for payload in [Payload::CastRequest(request), Payload::CastResult(response)] {
        let message = SessionMessage {
            payload: Some(payload),
        };
        let bytes = message.encode_to_vec();
        let key = u16::from(bytes[0] & 0x7f) | u16::from(bytes[1]) << 7;
        assert!((900..=939).contains(&(key >> 3)));
        assert_eq!(SessionMessage::decode(bytes.as_slice()).unwrap(), message);
    }
}
