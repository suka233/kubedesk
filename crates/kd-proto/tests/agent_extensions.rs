use kd_proto::v1::{self as wire, session_message::Payload};
use prost::Message;

#[test]
fn agent_request_retains_the_existing_envelope_tag() {
    let request = wire::SessionMessage {
        payload: Some(Payload::Agent(wire::Agent {
            request_id: 9,
            method: "exec".into(),
            params_json: "{}".into(),
            ..Default::default()
        })),
    };
    let bytes = [
        0xc2, 0x07, 12, 8, 9, 0x12, 4, b'e', b'x', b'e', b'c', 0x1a, 2, b'{', b'}',
    ];
    assert_eq!(request.encode_to_vec(), bytes);
    assert_eq!(
        wire::SessionMessage::decode(bytes.as_slice()).unwrap(),
        request
    );
    let reply = wire::Agent {
        request_id: 9,
        result_json: "null".into(),
        status: wire::AgentStatus::Paused as i32,
        error: "paused".into(),
        ..Default::default()
    };
    assert_eq!(
        wire::Agent::decode(reply.encode_to_vec().as_slice()).unwrap(),
        reply
    );
}

#[test]
fn authorization_and_audit_append_fields_without_changing_old_messages() {
    let incoming = wire::IncomingConnection {
        agent_authorization: Some(Box::new(wire::AgentAuthorization {
            token_id: "t".into(),
            scopes: vec!["s".into()],
            device_ids: vec!["d".into()],
            expires_at_ms: 1,
        })),
        ..Default::default()
    };
    let bytes = [
        0x4a, 11, 0x0a, 1, b't', 0x12, 1, b's', 0x1a, 1, b'd', 0x20, 1,
    ];
    assert_eq!(incoming.encode_to_vec(), bytes);
    assert_eq!(
        wire::IncomingConnection::decode(bytes.as_slice()).unwrap(),
        incoming
    );
    let report = wire::SessionReport {
        agent_action: Some(wire::AgentAudit {
            request_id: 1,
            method: "m".into(),
            stage: "ok".into(),
            detail_json: "{}".into(),
        }),
        ..Default::default()
    };
    let bytes = [
        0x2a, 13, 8, 1, 0x12, 1, b'm', 0x1a, 2, b'o', b'k', 0x22, 2, b'{', b'}',
    ];
    assert_eq!(report.encode_to_vec(), bytes);
    assert_eq!(
        wire::SessionReport::decode(bytes.as_slice()).unwrap(),
        report
    );
    assert!(wire::Agent::default().encode_to_vec().is_empty());
}
