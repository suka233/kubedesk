use std::{
    sync::{Arc, Mutex},
    time::Duration,
};

use kd_crypto::{
    DeviceIdentity, EstablishedSession, PasswordParams, PasswordVerifier, SessionHandshake,
};
use kd_proto::v1::{self as wire, session_message::Payload};
use kd_session::{
    Error,
    core::{
        ApprovalDecision, AuthContext, AuthPolicy, ChannelKind, Channels, HostAuth, Password,
        PeerLabel, ViewerAuth, decode_datagram, encode_datagram,
    },
};

fn sessions() -> (
    EstablishedSession,
    EstablishedSession,
    AuthContext,
    AuthContext,
) {
    let a = DeviceIdentity::from_seed([11; 32]);
    let b = DeviceIdentity::from_seed([22; 32]);
    let mut client = SessionHandshake::initiator(&a, Some(b.public_identity())).unwrap();
    let mut host = SessionHandshake::responder(&b).unwrap();
    host.read_message(&client.write_message(&[]).unwrap())
        .unwrap();
    client
        .read_message(&host.write_message(&[]).unwrap())
        .unwrap();
    host.read_message(&client.write_message(&[]).unwrap())
        .unwrap();
    let client = client.finish().unwrap();
    let host = host.finish().unwrap();
    let client_context = AuthContext {
        local: a.public_identity(),
        peer: b.public_identity(),
        handshake_hash: *client.handshake_hash(),
    };
    let host_context = AuthContext {
        local: b.public_identity(),
        peer: a.public_identity(),
        handshake_hash: *host.handshake_hash(),
    };
    (client, host, client_context, host_context)
}

fn message(payload: Payload) -> wire::SessionMessage {
    wire::SessionMessage {
        payload: Some(payload),
    }
}
fn verifier(password: &[u8]) -> PasswordVerifier {
    PasswordVerifier::with_params(password, PasswordParams::new(64, 1, 1).unwrap()).unwrap()
}

#[test]
fn messages_cross_records_and_every_record_boundary_is_authenticated() {
    let (client, host, _, _) = sessions();
    let (mut client, _, _) = Channels::new(client).unwrap();
    let (mut host, _, _) = Channels::new(host).unwrap();
    let (preamble, mut encoder, _) = host.open(ChannelKind::Video).unwrap();
    let (_, _, mut decoder) = client.accept(preamble.to_bytes()).unwrap().unwrap();
    let expected = message(Payload::VideoFrame(wire::VideoFrame {
        display_id: 1,
        codec: wire::Codec::Vp9 as i32,
        keyframe: true,
        pts_us: 19,
        width: 640,
        height: 360,
        data: vec![37; 200_000],
        workspace_input_id: 0,
        timing: None,
        layout_generation: 0,
    }));
    let records = encoder.encode(&expected).unwrap();
    assert_eq!(records.len(), 4);
    assert!(records.iter().all(|record| record.len() <= 65_556));
    let mut decoded = Vec::new();
    for chunk in records.concat().chunks(777) {
        decoder.feed(chunk).unwrap();
        while let Some(message) = decoder.next_message().unwrap() {
            decoded.push(message);
        }
    }
    assert_eq!(decoded, [expected]);
    decoder.finish().unwrap();
    assert!(client.accept(preamble.to_bytes()).is_err());
}

#[test]
fn wrong_channel_tampering_truncation_and_unknown_stream_order() {
    let (client, host, _, _) = sessions();
    let (mut client, _, _) = Channels::new(client).unwrap();
    let (mut host, _, _) = Channels::new(host).unwrap();
    let (preamble, mut encoder, _) = client.open(ChannelKind::Input).unwrap();
    let (_, _, mut decoder) = host.accept(preamble.to_bytes()).unwrap().unwrap();
    assert!(
        encoder
            .encode(&message(Payload::Ping(wire::Ping {
                timestamp_us: 1,
                ..Default::default()
            })))
            .is_err()
    );
    let input = message(Payload::TextInput(wire::TextInput {
        text: "session-text".into(),
    }));
    let record = encoder.encode(&input).unwrap().remove(0);
    decoder.feed(&record[..3]).unwrap();
    assert!(decoder.finish().is_err());
    decoder.feed(&record[3..]).unwrap();
    assert_eq!(decoder.next_message().unwrap(), Some(input));
    let mut modified = encoder
        .encode(&message(Payload::TextInput(wire::TextInput {
            text: "more".into(),
        })))
        .unwrap()
        .remove(0);
    *modified.last_mut().unwrap() ^= 1;
    assert!(decoder.feed(&modified).is_err());
    assert!(decoder.next_message().is_err());
    let mut unknown = [0; 12];
    unknown[..8].copy_from_slice(&4_u64.to_be_bytes());
    unknown[8..].copy_from_slice(&77_u32.to_be_bytes());
    assert!(host.accept(unknown).unwrap().is_none());
    assert!(host.accept(unknown).is_err());
    let (preamble, _, _) = client.open(ChannelKind::Chat).unwrap();
    assert_eq!(preamble.logical_id(), 4);
    assert!(host.accept(preamble.to_bytes()).is_err());
}

#[test]
fn channels_accept_reordered_ids_and_reserve_unknown_ids() {
    let (client, host, _, _) = sessions();
    let (mut client, _, _) = Channels::new(client).unwrap();
    let (mut host, _, _) = Channels::new(host).unwrap();
    for host_opens in [true, false] {
        let (sender, receiver) = if host_opens {
            (&mut host, &mut client)
        } else {
            (&mut client, &mut host)
        };
        let (first, _, _) = sender.open(ChannelKind::Video).unwrap();
        let (second, _, _) = sender.open(ChannelKind::Cursor).unwrap();
        let (third, _, _) = sender.open(ChannelKind::Chat).unwrap();
        let mut unknown = second.to_bytes();
        unknown[8..].copy_from_slice(&77_u32.to_be_bytes());
        assert!(receiver.accept(unknown).unwrap().is_none());
        assert!(receiver.accept(third.to_bytes()).unwrap().is_some());
        assert!(receiver.accept(first.to_bytes()).unwrap().is_some());
        for bytes in [
            unknown,
            second.to_bytes(),
            first.to_bytes(),
            third.to_bytes(),
        ] {
            assert!(receiver.accept(bytes).is_err());
        }
    }
}

#[test]
fn datagram_mtu_and_replay_window_do_not_reset_nonces() {
    let (client, host, _, _) = sessions();
    let (mut client, _, _) = Channels::new(client).unwrap();
    let (mut host, _, _) = Channels::new(host).unwrap();
    let (mut sender, _) = client.datagrams().unwrap();
    assert!(client.datagrams().is_err());
    let (_, mut receiver) = host.datagrams().unwrap();
    let expected = message(Payload::CursorPosition(wire::CursorPosition {
        display_id: 1,
        x: 17,
        y: 25,
        external_move: false,
    }));
    let packet = encode_datagram(&mut sender, &expected, 1200).unwrap();
    assert_eq!(
        decode_datagram(&mut receiver, &packet, 1200).unwrap(),
        expected
    );
    assert!(decode_datagram(&mut receiver, &packet, 1200).is_err());
    let too_large = message(Payload::TextInput(wire::TextInput {
        text: "x".repeat(1176),
    }));
    assert!(encode_datagram(&mut sender, &too_large, 1200).is_err());
    let next = encode_datagram(&mut sender, &expected, 1200).unwrap();
    assert_eq!(u64::from_be_bytes(next[..8].try_into().unwrap()), 1);
    assert_eq!(
        decode_datagram(&mut receiver, &next, 1200).unwrap(),
        expected
    );
}

#[test]
fn password_choice_one_time_consumption_and_confirmation_gate() {
    let (_, _, client_context, host_context) = sessions();
    let policy = Arc::new(Mutex::new(AuthPolicy {
        one_time_password: Some(verifier(b"once")),
        fixed_password: Some(verifier(b"fixed")),
        require_local_approval: false,
        permissions: vec![wire::Permission::View, wire::Permission::Input],
        ..Default::default()
    }));
    let requested = [wire::Permission::View as i32];
    let (mut host, challenge) = HostAuth::begin(host_context, policy.clone(), &requested).unwrap();
    assert_eq!(
        ViewerAuth::password_options(&challenge).unwrap(),
        [wire::PasswordKind::OneTime, wire::PasswordKind::Fixed]
    );
    let (mut viewer, pake) = ViewerAuth::begin(
        client_context,
        &challenge,
        Some(Password::new(wire::PasswordKind::OneTime, b"once".to_vec())),
        &requested,
    )
    .unwrap();
    assert!(
        host.complete(ApprovalDecision::Allow(vec![wire::Permission::View]))
            .is_err()
    );
    let (response, confirm) = host.receive_pake(&pake.unwrap(), Duration::ZERO).unwrap();
    let client_confirm = viewer.receive_pake(&response).unwrap();
    viewer.receive_confirm(&confirm).unwrap();
    assert!(host.receive_confirm(&client_confirm).unwrap());
    assert!(policy.lock().unwrap().one_time_password.is_none());
    assert!(policy.lock().unwrap().fixed_password.is_some());
    let result = host
        .complete(ApprovalDecision::Allow(vec![wire::Permission::Input]))
        .unwrap();
    assert_eq!(viewer.finish(&result).unwrap(), [wire::Permission::View]);
}

#[test]
fn desktop_refusal_remains_a_denial_without_a_known_reason() {
    let (_, _, client, host) = sessions();
    let reason = wire::DesktopUnavailable::HelperPending;
    let requested = [wire::Permission::View as i32];
    for (detail, typed) in [(reason as i32, true), (0, false), (100, false)] {
        let (mut host, challenge) = HostAuth::begin(
            host,
            Arc::new(Mutex::new(AuthPolicy::default())),
            &requested,
        )
        .unwrap();
        let (viewer, _) = ViewerAuth::begin(client, &challenge, None, &requested).unwrap();
        assert!(matches!(
            host.complete(ApprovalDecision::DesktopUnavailable(reason)),
            Err(Error::DesktopUnavailable(
                wire::DesktopUnavailable::HelperPending
            ))
        ));
        let result = viewer.finish(&wire::AuthResult {
            status: wire::AuthStatus::Denied as i32,
            granted_permissions: vec![],
            desktop_unavailable: detail,
            not_permitted: false,
        });
        assert!(if typed {
            matches!(
                result,
                Err(Error::DesktopUnavailable(
                    wire::DesktopUnavailable::HelperPending
                ))
            )
        } else {
            matches!(result, Err(Error::Authentication(wire::AuthStatus::Denied)))
        });
    }
}

#[test]
fn abandoned_attempts_lock_and_refresh_preserves_rolling_quota() {
    let (_, _, client_context, host_context) = sessions();
    let policy = Arc::new(Mutex::new(AuthPolicy {
        fixed_password: Some(verifier(b"fixed")),
        require_local_approval: false,
        ..Default::default()
    }));
    for attempt in 0..10 {
        let context = AuthContext {
            peer: DeviceIdentity::from_seed([attempt + 30; 32]).public_identity(),
            ..host_context
        };
        let viewer_context = AuthContext {
            local: context.peer,
            ..client_context
        };
        let (mut host, challenge) = HostAuth::begin(context, policy.clone(), &[]).unwrap();
        let (_, pake) = ViewerAuth::begin(
            viewer_context,
            &challenge,
            Some(Password::new(wire::PasswordKind::Fixed, b"wrong".to_vec())),
            &[],
        )
        .unwrap();
        host.receive_pake(&pake.unwrap(), Duration::ZERO).unwrap();
        drop(host);
    }
    assert!(policy.lock().unwrap().limiter.is_locked());
    policy
        .lock()
        .unwrap()
        .refresh_one_time_password(verifier(b"new"));
    assert!(!policy.lock().unwrap().limiter.is_locked());
    for _ in 0..110 {
        policy
            .lock()
            .unwrap()
            .limiter
            .check_and_record(host_context.peer, Duration::ZERO)
            .unwrap();
    }
    assert!(
        policy
            .lock()
            .unwrap()
            .limiter
            .check_and_record(host_context.peer, Duration::ZERO)
            .is_err()
    );
    policy
        .lock()
        .unwrap()
        .refresh_one_time_password(verifier(b"another"));
    assert!(
        policy
            .lock()
            .unwrap()
            .limiter
            .check_and_record(host_context.peer, Duration::ZERO)
            .is_err()
    );
}

#[test]
fn repeated_password_successes_clear_failures_for_the_authenticated_key() {
    let (_, _, client_context, host_context) = sessions();
    let policy = Arc::new(Mutex::new(AuthPolicy {
        fixed_password: Some(verifier(b"fixed")),
        require_local_approval: false,
        ..Default::default()
    }));
    // More than five successful connections with the same identity must work.
    for _ in 0..10 {
        for _ in 0..4 {
            let (mut host, _) = HostAuth::begin(host_context, policy.clone(), &[]).unwrap();
            assert!(
                host.receive_pake(&wire::AuthPake::default(), Duration::ZERO)
                    .is_err()
            );
            drop(host);
        }
        let (mut host, challenge) = HostAuth::begin(host_context, policy.clone(), &[]).unwrap();
        let (mut viewer, pake) = ViewerAuth::begin(
            client_context,
            &challenge,
            Some(Password::new(wire::PasswordKind::Fixed, b"fixed".to_vec())),
            &[],
        )
        .unwrap();
        let (response, confirm) = host.receive_pake(&pake.unwrap(), Duration::ZERO).unwrap();
        let client_confirm = viewer.receive_pake(&response).unwrap();
        viewer.receive_confirm(&confirm).unwrap();
        assert!(!host.receive_confirm(&client_confirm).unwrap());
        let result = host.complete(ApprovalDecision::Allow(vec![])).unwrap();
        assert!(viewer.finish(&result).unwrap().is_empty());
    }
    assert!(!policy.lock().unwrap().limiter.is_locked());
}

#[test]
fn authentication_cannot_skip_pake_or_expand_grants() {
    let (_, _, context, host_context) = sessions();
    let policy = Arc::new(Mutex::new(AuthPolicy {
        fixed_password: Some(verifier(b"fixed")),
        require_local_approval: false,
        ..Default::default()
    }));
    let (_, challenge) =
        HostAuth::begin(host_context, policy, &[wire::Permission::View as i32]).unwrap();
    let (viewer, _) = ViewerAuth::begin(
        context,
        &challenge,
        Some(Password::new(wire::PasswordKind::Fixed, b"fixed".to_vec())),
        &[1],
    )
    .unwrap();
    assert!(
        viewer
            .finish(&wire::AuthResult {
                status: wire::AuthStatus::Success as i32,
                granted_permissions: vec![1],
                desktop_unavailable: 0,
                not_permitted: false,
            })
            .is_err()
    );
    let mut challenge = challenge;
    challenge.passwords[0].argon2.as_mut().unwrap().memory_kib = u32::MAX;
    assert!(ViewerAuth::password_options(&challenge).is_err());
    let label = PeerLabel {
        id: "viewer-one".into(),
        name: "Viewer".into(),
    };
    assert_eq!(PeerLabel::decode(&label.encode().unwrap()).unwrap(), label);
    assert!(PeerLabel::decode(&[255, 0]).is_err());
    assert!(matches!(
        kd_session::core::permissions(&[999]),
        Err(Error::Protocol(_))
    ));
}
