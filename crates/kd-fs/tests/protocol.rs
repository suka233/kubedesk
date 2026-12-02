use kd_proto::v1::{self as proto, session_message::Payload};
use prost::Message;

#[test]
fn conflict_messages_have_stable_tags_and_resume_fields_round_trip() {
    let conflict = proto::SessionMessage {
        payload: Some(Payload::FileConflict(proto::FileConflict {
            request_id: 2,
            path: "a".into(),
        })),
    };
    assert_eq!(conflict.encode_to_vec(), [0xca, 0x04, 5, 8, 2, 18, 1, b'a']);
    let resolution = proto::SessionMessage {
        payload: Some(Payload::FileConflictResolution(
            proto::FileConflictResolution {
                request_id: 2,
                policy: proto::ConflictPolicy::Rename as i32,
                apply_to_all: true,
            },
        )),
    };
    assert_eq!(
        resolution.encode_to_vec(),
        [0xd2, 0x04, 6, 8, 2, 16, 3, 24, 1]
    );
    let prefix = blake3::hash(b"prefix").as_bytes().to_vec();
    for payload in [
        Payload::OpenRead(proto::OpenRead {
            request_id: 2,
            path: "file".into(),
            offset: 6,
            prefix_checksum: prefix.clone(),
            ..Default::default()
        }),
        Payload::FileAck(proto::FileAck {
            request_id: 2,
            path: "file".into(),
            offset: 6,
            skipped: false,
            prefix_checksum: prefix,
            total_size: 100,
        }),
        conflict.payload.unwrap(),
        resolution.payload.unwrap(),
    ] {
        let message = proto::SessionMessage {
            payload: Some(payload),
        };
        assert_eq!(
            proto::SessionMessage::decode(message.encode_to_vec().as_slice()).unwrap(),
            message
        );
    }
}
