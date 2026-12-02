use bytes::BytesMut;
use kd_proto::{
    framing::{decode_message, encode_message},
    v1::{
        self, Annotation, AnnotationPoint, AnnotationTool, SessionMessage, annotation::Action,
        session_message::Payload,
    },
};
use prost::Message;

#[test]
fn every_annotation_action_round_trips_in_the_session_envelope() {
    let point = AnnotationPoint { x: 0.25, y: 1.0 };
    for action in [
        Action::Start(v1::AnnotationStart {
            display_id: 2,
            tool: AnnotationTool::Arrow as i32,
            rgba: 0x1244eeff,
            width_px: 3.5,
            fade_after_ms: 5000,
            point: Some(point),
        }),
        Action::Points(v1::AnnotationPoints {
            points: vec![point, AnnotationPoint { x: 0.0, y: 0.75 }],
        }),
        Action::End(v1::AnnotationEnd {}),
        Action::Clear(v1::AnnotationClear {
            available: true,
            ink_in_video: true,
            scope: v1::AnnotationClearScope::Mine as i32,
            request_id: 1,
        }),
        Action::Close(v1::AnnotationClose {}),
    ] {
        let original = SessionMessage {
            payload: Some(Payload::Annotation(Annotation {
                revision: 8,
                action: Some(action),
            })),
        };
        let mut buffer = BytesMut::new();
        encode_message(&original, &mut buffer).unwrap();
        assert_eq!(decode_message(&mut buffer).unwrap(), Some(original));
        assert!(buffer.is_empty());
    }
}

#[test]
fn capture_policy_in_clear_is_compatible_with_older_peers() {
    #[derive(Clone, PartialEq, Message)]
    struct OlderClear {
        #[prost(bool, tag = "1")]
        available: bool,
    }

    let clear = v1::AnnotationClear {
        available: true,
        ink_in_video: true,
        ..Default::default()
    };
    let old = OlderClear::decode(clear.encode_to_vec().as_slice()).unwrap();
    assert!(old.available);

    let decoded = v1::AnnotationClear::decode(old.encode_to_vec().as_slice()).unwrap();
    assert!(decoded.available);
    assert!(!decoded.ink_in_video);
}

#[test]
fn older_envelopes_ignore_the_capture_status_payload() {
    #[derive(Clone, PartialEq, Message)]
    struct OlderEnvelope {
        #[prost(message, optional, tag = "830")]
        annotation: Option<Annotation>,
    }

    let status = SessionMessage {
        payload: Some(Payload::AnnotationCaptureStatus(
            v1::AnnotationCaptureStatus {
                revision: 8,
                ink_in_video: true,
            },
        )),
    };
    let bytes = status.encode_to_vec();
    assert_eq!(SessionMessage::decode(bytes.as_slice()).unwrap(), status);
    assert!(
        OlderEnvelope::decode(bytes.as_slice())
            .unwrap()
            .annotation
            .is_none()
    );
}
