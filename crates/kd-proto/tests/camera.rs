use kd_proto::v1::{
    CameraReply, CameraRequest, ChannelKind, Feature, Permission, SessionMessage, VideoFrame,
    camera_request::Action, session_message::Payload,
};
use prost::Message;

#[test]
fn camera_wire_ids_and_envelope_tags_are_stable() {
    assert_eq!(ChannelKind::Camera as i32, 14);
    assert_eq!(Permission::Camera as i32, 15);
    assert_eq!(Feature::Camera as i32, 19);

    for (payload, tag) in [
        (
            Payload::CameraRequest(CameraRequest {
                action: Some(Action::Open(2)),
            }),
            0x82,
        ),
        (Payload::CameraReply(CameraReply::default()), 0x8a),
        (Payload::CameraFrame(VideoFrame::default()), 0x92),
    ] {
        let message = SessionMessage {
            payload: Some(payload),
        };
        let encoded = message.encode_to_vec();
        assert_eq!(&encoded[..2], &[tag, 0x32]);
        assert_eq!(SessionMessage::decode(encoded.as_slice()).unwrap(), message);
    }
}
