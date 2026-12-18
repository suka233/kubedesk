use kd_proto::v1::{self as wire, kvm_packet::Action, session_message::Payload};
use prost::Message;

#[derive(PartialEq, Message)]
struct OlderHello {
    #[prost(uint32, tag = "1")]
    protocol_version: u32,
    #[prost(message, optional, tag = "4")]
    capabilities: Option<wire::Capabilities>,
}

#[derive(PartialEq, Message)]
struct OlderControl {
    #[prost(message, optional, tag = "1")]
    hello: Option<OlderHello>,
    #[prost(message, optional, tag = "12")]
    ping: Option<wire::Ping>,
}

#[derive(PartialEq, Message)]
struct OlderKvmAck {
    #[prost(bool, tag = "940")]
    accepted: bool,
    #[prost(bytes = "vec", tag = "941")]
    join_signature: Vec<u8>,
}

#[test]
fn kvm_pair_failure_is_additive() {
    let declined = OlderKvmAck::default();
    let ack = wire::KvmAck::decode(declined.encode_to_vec().as_slice()).unwrap();
    assert_eq!(ack.pair_failure(), wire::KvmPairFailure::Unspecified);

    let ack = wire::KvmAck {
        pair_failure: wire::KvmPairFailure::AccessibilityMissing as i32,
        ..Default::default()
    };
    let encoded = ack.encode_to_vec();
    assert_eq!(wire::KvmAck::decode(encoded.as_slice()).unwrap(), ack);
    assert_eq!(OlderKvmAck::decode(encoded.as_slice()).unwrap(), declined);
}

#[test]
fn kvm_capability_is_additive_and_older_peers_ignore_the_control_envelope() {
    let old = OlderHello {
        protocol_version: kd_proto::PROTOCOL_VERSION,
        capabilities: Some(wire::Capabilities::default()),
    };
    let mut current = wire::Hello::decode(old.encode_to_vec().as_slice()).unwrap();
    assert!(!current.kvm);
    current.kvm = true;
    assert_eq!(
        OlderHello::decode(current.encode_to_vec().as_slice()).unwrap(),
        old
    );
    let envelope = wire::SessionMessage {
        payload: Some(Payload::Kvm(wire::KvmPacket {
            transfer_id: 1,
            action: Some(Action::Heartbeat(wire::KvmAck::default())),
        })),
    };
    let bytes = envelope.encode_to_vec();
    assert_eq!(
        prost::decode_length_delimiter(bytes.as_slice()).unwrap(),
        (940 << 3) | 2
    );
    assert_eq!(
        OlderControl::decode(bytes.as_slice()).unwrap(),
        OlderControl::default()
    );
}

#[test]
fn kvm_packets_preserve_screen_geometry_and_input_edges() {
    let screen = wire::KvmScreen {
        display_id: 9,
        width: 2560,
        height: 1440,
        x: -2560.0,
        y: 180.25,
    };
    let actions = [
        Action::Group(wire::KvmGroup {
            id: vec![3; 16],
            revision: 7,
            editor_key: vec![5; 32],
            founder_key: vec![5; 32],
            members: vec![wire::KvmMember {
                device_id: "example-desktop".into(),
                screens: vec![screen],
                ..Default::default()
            }],
            ..Default::default()
        }),
        Action::Enter(wire::KvmEnter {
            source: Some(wire::KvmPosition {
                display_id: 2,
                edge: wire::KvmEdge::Left as i32,
                fraction: 0.75,
            }),
            destination: Some(wire::KvmPosition {
                display_id: 9,
                edge: wire::KvmEdge::Right as i32,
                fraction: 0.25,
            }),
            modifiers: 0x82,
            swap_ctrl_command: true,
        }),
        Action::Leave(wire::KvmLeave::default()),
        Action::Release(wire::InputRelease::default()),
        Action::Motion(wire::RelativeMouseMove {
            display_id: 9,
            dx: -14,
            dy: 7,
        }),
        Action::Wheel(wire::MouseWheel {
            delta_x: -2.5,
            delta_y: 0.5,
            unit: wire::WheelUnit::Line as i32,
            ..Default::default()
        }),
        Action::Key(wire::KvmKey {
            key: Some(wire::KeyEvent {
                usage_code: 0xe4,
                state: wire::KeyState::Up as i32,
                mode: wire::KeyMode::Mapped as i32,
                ..Default::default()
            }),
            scan_code: 0xe01d,
            virtual_key: 163,
        }),
    ];
    for action in actions {
        let packet = wire::KvmPacket {
            transfer_id: 17,
            action: Some(action),
        };
        assert_eq!(
            wire::KvmPacket::decode(packet.encode_to_vec().as_slice()).unwrap(),
            packet
        );
    }
}
