use kd_proto::v1::{
    Capabilities, CastRequest, CastResult, CastScreen, CastSourceKind, CastStatus, Hello, Platform,
    SessionMessage, session_message::Payload,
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
        ..Default::default()
    };
    let legacy = LegacyHello::decode(hello.encode_to_vec().as_slice()).unwrap();
    assert_eq!(legacy.protocol_version, hello.protocol_version);
    assert_eq!(legacy.capabilities, hello.capabilities);
    let decoded = Hello::decode(legacy.encode_to_vec().as_slice()).unwrap();
    assert!(!decoded.cast);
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
