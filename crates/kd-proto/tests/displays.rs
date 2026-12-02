use kd_proto::v1::{self as wire, Feature, session_message::Payload};
use prost::Message;

#[test]
fn display_extensions_keep_their_control_tags() {
    assert_eq!(Feature::MultiDisplay as i32, 23);
    assert_eq!(Feature::VirtualDisplay as i32, 24);
    let messages = [
        Payload::SubscribeDisplays(wire::SubscribeDisplays {
            display_ids: vec![1, 3],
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
                }),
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
