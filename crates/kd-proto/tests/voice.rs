use kd_proto::v1::{
    ChannelKind, Feature, Hello, Permission, SessionMessage, VoiceAction, VoicePacket, VoiceSignal,
    session_message::Payload,
};
use prost::Message;

#[test]
fn voice_wire_ids_and_envelope_tags_are_stable() {
    assert_eq!(ChannelKind::Voice as i32, 13);
    assert_eq!(Permission::Voice as i32, 14);
    assert_eq!(Feature::Voice as i32, 18);
    assert_eq!(Feature::GroupVoice as i32, 31);
    assert_eq!(VoiceAction::ForceMute as i32, 7);
    let invite = SessionMessage {
        payload: Some(Payload::VoiceSignal(VoiceSignal {
            action: VoiceAction::Invite as i32,
            ..Default::default()
        })),
    };
    assert_eq!(invite.encode_to_vec(), [0xb2, 0x31, 2, 8, 1]);
    let media = SessionMessage {
        payload: Some(Payload::VoicePacket(VoicePacket {
            sequence: 2,
            timestamp_us: 40_000,
            opus: vec![1, 2],
        })),
    };
    let bytes = media.encode_to_vec();
    assert_eq!(&bytes[0..2], &[0xba, 0x31]);
    assert_eq!(SessionMessage::decode(bytes.as_slice()).unwrap(), media);
    let hello = Hello {
        request_voice: true,
        ..Default::default()
    };
    assert_eq!(hello.encode_to_vec(), [0xc0, 0x31, 1]);
}
