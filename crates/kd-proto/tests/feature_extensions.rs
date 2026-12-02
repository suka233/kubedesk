use kd_proto::v1::{self as wire, session_message::Payload};
use prost::Message;

#[derive(Clone, PartialEq, Message)]
struct LegacyInputEnvelope {
    #[prost(oneof = "LegacyInputPayload", tags = "33, 34, 35")]
    payload: Option<LegacyInputPayload>,
}

#[derive(Clone, PartialEq, prost::Oneof)]
enum LegacyInputPayload {
    #[prost(message, tag = "33")]
    Key(wire::KeyEvent),
    #[prost(message, tag = "34")]
    Text(wire::TextInput),
    #[prost(message, tag = "35")]
    Release(wire::InputRelease),
}

#[test]
fn input_method_modes_and_sources_extend_the_existing_envelope() {
    assert_eq!(wire::Feature::InputMethod as i32, 25);
    for (payload, tag) in [
        (
            Payload::SetInputMethodMode(wire::SetInputMethodMode {
                mode: wire::InputMethodMode::Local as i32,
                view_only: false,
            }),
            [0xa2, 0x02],
        ),
        (
            Payload::SetInputMethodMode(wire::SetInputMethodMode {
                mode: wire::InputMethodMode::Remote as i32,
                view_only: true,
            }),
            [0xa2, 0x02],
        ),
        (
            Payload::SwitchInputSource(wire::SwitchInputSource {}),
            [0xaa, 0x02],
        ),
        (
            Payload::InputSourceStatus(wire::InputSourceStatus {
                current: Some(wire::InputSource {
                    id: "example-pinyin".into(),
                    localized_name: "简体拼音".into(),
                    ascii_capable: false,
                }),
            }),
            [0xb2, 0x08],
        ),
        (
            Payload::InputSourceStatus(wire::InputSourceStatus { current: None }),
            [0xb2, 0x08],
        ),
    ] {
        let current = wire::SessionMessage {
            payload: Some(payload),
        };
        let bytes = current.encode_to_vec();
        assert_eq!(bytes[..2], tag);
        assert_eq!(
            wire::SessionMessage::decode(bytes.as_slice()).unwrap(),
            current
        );
        assert!(
            LegacyInputEnvelope::decode(bytes.as_slice())
                .unwrap()
                .payload
                .is_none()
        );
    }

    let text = wire::TextInput {
        text: "hello".into(),
    };
    let bytes = LegacyInputEnvelope {
        payload: Some(LegacyInputPayload::Text(text.clone())),
    }
    .encode_to_vec();
    assert_eq!(
        wire::SessionMessage::decode(bytes.as_slice())
            .unwrap()
            .payload,
        Some(Payload::TextInput(text)),
    );

    let legacy = wire::Capabilities {
        channels: vec![wire::ChannelKind::Input as i32],
        features: vec![wire::Feature::TextInput as i32],
        ..Default::default()
    };
    let mut current = legacy.clone();
    current.features.push(wire::Feature::InputMethod as i32);
    for (viewer, host) in [(&current, &legacy), (&legacy, &current)] {
        let negotiated = kd_proto::negotiate_capabilities(viewer, host);
        assert_eq!(negotiated.channels, [wire::ChannelKind::Input]);
        assert_eq!(negotiated.features, [wire::Feature::TextInput]);
    }
    assert!(
        kd_proto::negotiate_capabilities(&current, &current)
            .features
            .contains(&wire::Feature::InputMethod)
    );
}

#[test]
fn windows_session_selection_keeps_its_wire_assignments() {
    assert_eq!(wire::Feature::WindowsSessions as i32, 21);
    for (payload, tag) in [
        (Payload::WindowsSessionList(Default::default()), 0xa2),
        (Payload::SelectWindowsSession(Default::default()), 0xaa),
        (Payload::WindowsSessionStatus(Default::default()), 0xb2),
        (Payload::WindowsSessionResult(Default::default()), 0xba),
        (Payload::WindowsSessionEpoch(Default::default()), 0xc2),
    ] {
        let message = wire::SessionMessage {
            payload: Some(payload),
        };
        let bytes = [tag, 0x33, 0];
        assert_eq!(message.encode_to_vec(), bytes);
        assert_eq!(
            wire::SessionMessage::decode(bytes.as_slice()).unwrap(),
            message
        );
    }
}

#[test]
fn reverse_control_keeps_its_allocated_capability_and_tags() {
    assert_eq!(wire::Feature::ControlSwitch as i32, 20);
    let request = wire::SessionMessage {
        payload: Some(Payload::ControlSwitch(wire::ControlSwitch {
            request_id: 1,
            payload: Some(wire::control_switch::Payload::Request(
                wire::SwitchRequest {},
            )),
        })),
    };
    let bytes = [0xd2, 0x32, 4, 8, 1, 0x12, 0];
    assert_eq!(request.encode_to_vec(), bytes);
    assert_eq!(
        wire::SessionMessage::decode(bytes.as_slice()).unwrap(),
        request
    );
    let hello = wire::Hello {
        switch_credential: vec![1; 32],
        ..Default::default()
    };
    assert_eq!(&hello.encode_to_vec()[..3], &[0xda, 0x32, 32]);
}

#[test]
fn clipboard_switch_has_a_fixed_envelope_tag() {
    let message = wire::SessionMessage {
        payload: Some(Payload::ClipboardControl(wire::ClipboardControl {
            enabled: true,
        })),
    };
    let bytes = [0xaa, 0x03, 0x02, 0x08, 0x01];
    assert_eq!(message.encode_to_vec(), bytes);
    assert_eq!(
        wire::SessionMessage::decode(bytes.as_slice()).unwrap(),
        message
    );
}

#[test]
fn deferred_file_address_and_html_alternative_round_trip() {
    let read = wire::OpenRead {
        request_id: 1,
        clipboard_sequence: 19,
        clipboard_file_index: 3,
        ..Default::default()
    };
    assert_eq!(read.encode_to_vec(), [0x08, 1, 0x28, 19, 0x30, 3]);
    assert_eq!(
        wire::OpenRead::decode(read.encode_to_vec().as_slice()).unwrap(),
        read
    );
    let html = wire::ClipboardData {
        sequence: 2,
        format: wire::ClipboardFormat::Html as i32,
        content: Some(wire::clipboard_data::Content::Data(b"<b>text</b>".to_vec())),
        alt_text: "text".into(),
    };
    assert_eq!(
        wire::ClipboardData::decode(html.encode_to_vec().as_slice()).unwrap(),
        html
    );
}

#[test]
fn assistance_messages_keep_fixed_tags_and_permission_values() {
    let cases = [
        (
            Payload::Audio(wire::Audio {
                payload: Some(wire::audio::Payload::Enabled(true)),
                sequence: 0,
            }),
            vec![0xf2, 0x06, 2, 8, 1],
        ),
        (
            Payload::SystemRequest(wire::SystemRequest {
                action: wire::SystemAction::Restart as i32,
                block_input: false,
                ..Default::default()
            }),
            vec![0x92, 0x08, 2, 8, 4],
        ),
        (
            Payload::InputRelease(wire::InputRelease::default()),
            vec![0x9a, 0x02, 0],
        ),
    ];
    for (payload, expected) in cases {
        let message = wire::SessionMessage {
            payload: Some(payload),
        };
        assert_eq!(message.encode_to_vec(), expected);
        assert_eq!(
            wire::SessionMessage::decode(expected.as_slice()).unwrap(),
            message
        );
    }
    assert_eq!(wire::Permission::Restart as i32, 12);
    assert_eq!(wire::Permission::Privacy as i32, 13);
    assert_eq!(wire::ChannelKind::System as i32, 11);
}
