mod common;

use std::time::Duration;

use common::{identities, session_between, sessions};
use kd_crypto::{
    AttemptLimiter, DeviceIdentity, Error, MAX_HANDSHAKE_MESSAGE_LEN, PakeClient, PakeServer,
    PasswordParams, PasswordVerifier, ServerConnection, ServerHandshake, SessionHandshake,
    SessionRole,
};

fn fast_verifier() -> PasswordVerifier {
    PasswordVerifier::with_params(b"shared password", PasswordParams::new(32, 1, 1).unwrap())
        .unwrap()
}

#[test]
fn normal_handshake_agrees_on_peer_transcript_and_sas() {
    let (controller, device) = identities();
    let (a, b) = session_between(&controller, &device);
    assert_eq!(a.peer_identity(), device.public_identity());
    assert_eq!(b.peer_identity(), controller.public_identity());
    assert_eq!(a.role(), SessionRole::Controller);
    assert_eq!(b.role(), SessionRole::Device);
    assert_eq!(a.handshake_hash(), b.handshake_hash());
    assert_eq!(a.sas(), b.sas());
    assert_eq!(a.sas().len(), 6);
    assert!(a.sas().bytes().all(|byte| byte.is_ascii_digit()));
}

#[test]
fn expected_key_mismatch_reports_both_identities_and_aborts() {
    let (controller, device) = identities();
    let expected = DeviceIdentity::from_seed([3; 32]).public_identity();
    let mut a = SessionHandshake::initiator(&controller, Some(expected)).unwrap();
    let mut b = SessionHandshake::responder(&device).unwrap();
    b.read_message(&a.write_message(&[]).unwrap()).unwrap();
    assert!(matches!(a.read_message(&b.write_message(&[]).unwrap()),
        Err(Error::PeerKeyMismatch { expected: e, presented: p })
            if e == expected && p == device.public_identity()));
    assert!(!a.is_finished());
    assert!(matches!(a.write_message(&[]), Err(Error::InvalidState)));
    assert!(matches!(a.finish(), Err(Error::InvalidState)));
}

#[test]
fn handshake_state_order_and_input_bounds_are_enforced() {
    let (controller, device) = identities();
    let mut a = SessionHandshake::initiator(&controller, None).unwrap();
    assert!(matches!(a.read_message(&[]), Err(Error::InvalidState)));
    assert!(matches!(
        a.write_message(&vec![0; MAX_HANDSHAKE_MESSAGE_LEN]),
        Err(Error::MessageTooLarge)
    ));
    let first = a.write_message(&[]).unwrap();
    assert!(matches!(a.write_message(&[]), Err(Error::InvalidState)));
    let mut b = SessionHandshake::responder(&device).unwrap();
    b.read_message(&first).unwrap();
    let mut second = b.write_message(&[]).unwrap();
    second.pop();
    assert!(a.read_message(&second).is_err());
    assert!(matches!(a.read_message(&second), Err(Error::InvalidState)));
    assert!(matches!(b.finish(), Err(Error::InvalidState)));
    let mut b = SessionHandshake::responder(&device).unwrap();
    assert!(matches!(
        b.read_message(&vec![0; MAX_HANDSHAKE_MESSAGE_LEN + 1]),
        Err(Error::MessageTooLarge)
    ));
    assert!(matches!(b.read_message(&first), Err(Error::InvalidState)));
}

#[test]
fn normal_pake_accepts_only_after_mutual_confirmation() {
    let (a, b) = sessions();
    let (controller, device) = identities();
    let verifier = fast_verifier();
    let (client, client_message) = PakeClient::start(
        b"shared password",
        verifier.salt(),
        verifier.params(),
        controller.public_identity(),
        device.public_identity(),
        a.handshake_hash(),
    )
    .unwrap();
    let (server, server_message) = PakeServer::start(
        &verifier,
        device.public_identity(),
        controller.public_identity(),
        b.handshake_hash(),
    )
    .unwrap();
    let (client, c_confirm) = client.receive_message(&server_message).unwrap();
    let (server, d_confirm) = server.receive_message(&client_message).unwrap();
    client.finish(&d_confirm).unwrap();
    server.finish(&c_confirm).unwrap();
}

#[test]
fn default_argon2_record_can_be_restored_without_storing_a_plaintext_password() {
    let verifier = PasswordVerifier::new(b"shared password").unwrap();
    assert_eq!(verifier.params().memory_kib(), 19 * 1024);
    assert_eq!(verifier.params().iterations(), 2);
    assert_eq!(verifier.params().parallelism(), 1);
    let restored =
        PasswordVerifier::from_parts(*verifier.salt(), verifier.params(), *verifier.export_hash())
            .unwrap();
    assert_eq!(*restored.export_hash(), *verifier.export_hash());
    assert_ne!(restored.export_hash().as_slice(), b"shared password");
    for (m, t, p) in [
        (0, 1, 1),
        (32, 0, 1),
        (32, 1, 0),
        (19 * 1024 + 1, 2, 1),
        (32, 3, 1),
        (32, 1, 2),
    ] {
        assert!(PasswordParams::new(m, t, p).is_err());
    }
}

#[test]
fn wrong_password_and_tampered_confirmations_fail_identically() {
    let (controller, device) = identities();
    let verifier = fast_verifier();
    for (password, alter_confirmation, reflect) in [
        (b"wrong password".as_slice(), false, false),
        (b"shared password".as_slice(), true, false),
        (b"shared password".as_slice(), false, true),
    ] {
        let (client, c_msg) = PakeClient::start(
            password,
            verifier.salt(),
            verifier.params(),
            controller.public_identity(),
            device.public_identity(),
            &[3; 32],
        )
        .unwrap();
        let (server, d_msg) = PakeServer::start(
            &verifier,
            device.public_identity(),
            controller.public_identity(),
            &[3; 32],
        )
        .unwrap();
        let (client, c_confirm) = client.receive_message(&d_msg).unwrap();
        let (server, mut d_confirm) = server.receive_message(&c_msg).unwrap();
        if alter_confirmation {
            d_confirm[0] ^= 1;
        }
        if reflect {
            d_confirm = c_confirm;
        }
        assert!(matches!(
            client.finish(&d_confirm),
            Err(Error::AuthenticationFailed)
        ));
        if password == b"wrong password" {
            assert!(matches!(
                server.finish(&c_confirm),
                Err(Error::AuthenticationFailed)
            ));
        }
    }
}

#[test]
fn malformed_pake_messages_and_confirmations_have_one_failure_code() {
    let (controller, device) = identities();
    let verifier = fast_verifier();
    for message in [
        vec![],
        vec![0; 32],
        vec![0; 33],
        vec![0xff; 33],
        vec![0; 34],
    ] {
        let (server, _) = PakeServer::start(
            &verifier,
            device.public_identity(),
            controller.public_identity(),
            &[3; 32],
        )
        .unwrap();
        assert!(matches!(
            server.receive_message(&message),
            Err(Error::AuthenticationFailed)
        ));
    }
    for confirmation in [vec![], vec![0; 31], vec![0; 32], vec![0; 33]] {
        let (client, _) = PakeClient::start(
            b"shared password",
            verifier.salt(),
            verifier.params(),
            controller.public_identity(),
            device.public_identity(),
            &[3; 32],
        )
        .unwrap();
        let (_, d_msg) = PakeServer::start(
            &verifier,
            device.public_identity(),
            controller.public_identity(),
            &[3; 32],
        )
        .unwrap();
        let (pending, _) = client.receive_message(&d_msg).unwrap();
        assert!(matches!(
            pending.finish(&confirmation),
            Err(Error::AuthenticationFailed)
        ));
    }
}

#[test]
fn modified_well_formed_pake_message_does_not_authenticate() {
    let (controller, device) = identities();
    let verifier = fast_verifier();
    let (_, substitute) = PakeClient::start(
        b"shared password",
        verifier.salt(),
        verifier.params(),
        controller.public_identity(),
        device.public_identity(),
        &[3; 32],
    )
    .unwrap();
    let (client, _) = PakeClient::start(
        b"shared password",
        verifier.salt(),
        verifier.params(),
        controller.public_identity(),
        device.public_identity(),
        &[3; 32],
    )
    .unwrap();
    let (server, d_msg) = PakeServer::start(
        &verifier,
        device.public_identity(),
        controller.public_identity(),
        &[3; 32],
    )
    .unwrap();
    let (client, _) = client.receive_message(&d_msg).unwrap();
    let (_, confirmation) = server.receive_message(&substitute).unwrap();
    assert!(matches!(
        client.finish(&confirmation),
        Err(Error::AuthenticationFailed)
    ));
}

#[test]
fn confirmations_bind_the_noise_hash_and_the_two_identities() {
    let (controller, device) = identities();
    let other = DeviceIdentity::from_seed([3; 32]).public_identity();
    let verifier = fast_verifier();
    for (server_h, client_key) in [([4; 32], controller.public_identity()), ([3; 32], other)] {
        let (client, c_msg) = PakeClient::start(
            b"shared password",
            verifier.salt(),
            verifier.params(),
            controller.public_identity(),
            device.public_identity(),
            &[3; 32],
        )
        .unwrap();
        let (server, d_msg) =
            PakeServer::start(&verifier, device.public_identity(), client_key, &server_h).unwrap();
        let (client, c_confirm) = client.receive_message(&d_msg).unwrap();
        let (server, d_confirm) = server.receive_message(&c_msg).unwrap();
        assert!(matches!(
            client.finish(&d_confirm),
            Err(Error::AuthenticationFailed)
        ));
        assert!(matches!(
            server.finish(&c_confirm),
            Err(Error::AuthenticationFailed)
        ));
    }
}

#[test]
fn mitm_completes_two_noise_sessions_but_cannot_relay_password_authentication() {
    let (controller, device) = identities();
    let middle = DeviceIdentity::from_seed([3; 32]);
    let (left, _) = session_between(&controller, &middle);
    // A six-digit SAS has collisions; choose an independently established attack
    // transcript with a different SAS so this test never asserts uniqueness.
    let (_, mut right) = session_between(&middle, &device);
    for _ in 0..4 {
        if left.sas() != right.sas() {
            break;
        }
        right = session_between(&middle, &device).1;
    }
    assert_ne!(left.handshake_hash(), right.handshake_hash());
    assert_ne!(left.sas(), right.sas());
    let verifier = fast_verifier();
    let (client, c_msg) = PakeClient::start(
        b"shared password",
        verifier.salt(),
        verifier.params(),
        controller.public_identity(),
        left.peer_identity(),
        left.handshake_hash(),
    )
    .unwrap();
    let (server, d_msg) = PakeServer::start(
        &verifier,
        device.public_identity(),
        right.peer_identity(),
        right.handshake_hash(),
    )
    .unwrap();
    let (client, c_confirm) = client.receive_message(&d_msg).unwrap();
    let (server, d_confirm) = server.receive_message(&c_msg).unwrap();
    assert!(matches!(
        client.finish(&d_confirm),
        Err(Error::AuthenticationFailed)
    ));
    assert!(matches!(
        server.finish(&c_confirm),
        Err(Error::AuthenticationFailed)
    ));
}

#[test]
fn repeated_password_exchanges_have_randomized_messages() {
    let (controller, device) = identities();
    let verifier = fast_verifier();
    let mut messages = Vec::new();
    for _ in 0..2 {
        let (_, c_msg) = PakeClient::start(
            b"shared password",
            verifier.salt(),
            verifier.params(),
            controller.public_identity(),
            device.public_identity(),
            &[3; 32],
        )
        .unwrap();
        let (_, d_msg) = PakeServer::start(
            &verifier,
            device.public_identity(),
            controller.public_identity(),
            &[3; 32],
        )
        .unwrap();
        assert_eq!(c_msg.len(), 33);
        assert_eq!(d_msg.len(), 33);
        messages.push((c_msg, d_msg));
    }
    assert_ne!(messages[0].0, messages[1].0);
    assert_ne!(messages[0].1, messages[1].1);
}

#[test]
fn successful_attempts_only_consume_the_global_quota() {
    let key = DeviceIdentity::from_seed([1; 32]).public_identity();
    let mut limiter = AttemptLimiter::new();
    for _ in 0..120 {
        limiter.check_and_record(key, Duration::ZERO).unwrap();
        limiter.record_success(key);
    }
    assert!(matches!(
        limiter.check_and_record(key, Duration::from_secs(59)),
        Err(Error::RateLimited)
    ));
    limiter
        .check_and_record(key, Duration::from_secs(60))
        .unwrap();
    assert!(matches!(
        limiter.check_and_record(key, Duration::from_secs(59)),
        Err(Error::ClockReversed)
    ));
}

#[test]
fn global_quota_is_shared_and_password_refresh_does_not_clear_it() {
    let mut limiter = AttemptLimiter::new();
    for i in 1..=120 {
        let key = DeviceIdentity::from_seed([i; 32]).public_identity();
        limiter.check_and_record(key, Duration::ZERO).unwrap();
        limiter.record_success(key);
    }
    let key = DeviceIdentity::from_seed([121; 32]).public_identity();
    assert!(matches!(
        limiter.check_and_record(key, Duration::ZERO),
        Err(Error::RateLimited)
    ));
    limiter.password_refreshed();
    assert!(matches!(
        limiter.check_and_record(key, Duration::ZERO),
        Err(Error::RateLimited)
    ));
    limiter
        .check_and_record(key, Duration::from_secs(60))
        .unwrap();
}

#[test]
fn five_failures_lock_only_that_key_for_a_full_minute_after_completion() {
    let key = DeviceIdentity::from_seed([1; 32]).public_identity();
    let other = DeviceIdentity::from_seed([2; 32]).public_identity();
    let mut limiter = AttemptLimiter::new();
    for second in 0..5 {
        limiter
            .check_and_record(key, Duration::from_secs(second * 10))
            .unwrap();
        limiter.record_failure(key, Duration::from_secs(second * 10 + 5));
    }
    // Admission times do not shorten the lock, even after the oldest failure expires.
    limiter.password_refreshed();
    assert!(matches!(
        limiter.check_and_record(key, Duration::from_secs(104)),
        Err(Error::RateLimited)
    ));
    limiter
        .check_and_record(other, Duration::from_secs(104))
        .unwrap();
    limiter
        .check_and_record(key, Duration::from_secs(105))
        .unwrap();
    assert!(!limiter.is_locked());
}

#[test]
fn success_clears_only_its_keys_failures_and_old_failures_expire() {
    let key = DeviceIdentity::from_seed([1; 32]).public_identity();
    let other = DeviceIdentity::from_seed([2; 32]).public_identity();
    let mut limiter = AttemptLimiter::new();
    for peer in [key, other] {
        for _ in 0..4 {
            limiter.check_and_record(peer, Duration::ZERO).unwrap();
            limiter.record_failure(peer, Duration::ZERO);
        }
    }
    limiter.check_and_record(key, Duration::ZERO).unwrap();
    limiter.record_success(key);
    for _ in 0..4 {
        limiter.check_and_record(key, Duration::ZERO).unwrap();
        limiter.record_failure(key, Duration::ZERO);
    }
    limiter.check_and_record(key, Duration::ZERO).unwrap();
    limiter.record_success(key);
    limiter.check_and_record(other, Duration::ZERO).unwrap();
    limiter.record_failure(other, Duration::ZERO);
    assert!(matches!(
        limiter.check_and_record(other, Duration::ZERO),
        Err(Error::RateLimited)
    ));

    let mut limiter = AttemptLimiter::new();
    for _ in 0..4 {
        limiter.check_and_record(key, Duration::ZERO).unwrap();
        limiter.record_failure(key, Duration::ZERO);
    }
    limiter
        .check_and_record(key, Duration::from_secs(60))
        .unwrap();
    limiter.record_failure(key, Duration::from_secs(60));
    limiter
        .check_and_record(key, Duration::from_secs(60))
        .unwrap();
}

#[test]
fn ten_consecutive_failures_lock_until_password_refresh_and_success_resets_streak() {
    let mut limiter = AttemptLimiter::new();
    for i in 1..=9 {
        let key = DeviceIdentity::from_seed([i; 32]).public_identity();
        limiter.check_and_record(key, Duration::ZERO).unwrap();
        limiter.record_failure(key, Duration::ZERO);
    }
    assert!(!limiter.is_locked());
    let key = DeviceIdentity::from_seed([20; 32]).public_identity();
    limiter.check_and_record(key, Duration::ZERO).unwrap();
    limiter.record_success(key);
    for i in 10..=19 {
        let key = DeviceIdentity::from_seed([i; 32]).public_identity();
        limiter.check_and_record(key, Duration::ZERO).unwrap();
        limiter.record_failure(key, Duration::ZERO);
    }
    assert!(limiter.is_locked());
    // A previously admitted success cannot release an already locked password.
    limiter.record_success(key);
    assert!(matches!(
        limiter.check_and_record(key, Duration::from_secs(600)),
        Err(Error::RateLimited)
    ));
    limiter.password_refreshed();
    limiter
        .check_and_record(key, Duration::from_secs(600))
        .unwrap();
}

fn server_connections() -> (ServerConnection, ServerConnection) {
    let (client, server) = identities();
    let mut a = ServerHandshake::initiator(&client, server.public_identity()).unwrap();
    let mut b = ServerHandshake::responder(&server).unwrap();
    assert_eq!(
        b.read_message(&a.write_message(b"register").unwrap())
            .unwrap(),
        b"register"
    );
    assert_eq!(
        a.read_message(&b.write_message(b"accepted").unwrap())
            .unwrap(),
        b"accepted"
    );
    assert!(a.is_finished());
    assert!(b.is_finished());
    let (a, b) = (a.finish().unwrap(), b.finish().unwrap());
    assert_eq!(a.peer_identity(), server.public_identity());
    assert_eq!(b.peer_identity(), client.public_identity());
    assert_eq!(a.handshake_hash(), b.handshake_hash());
    (a, b)
}

#[test]
fn pinned_server_handshake_and_bidirectional_ordered_transport() {
    let (mut a, mut b) = server_connections();
    for payload in [b"".as_slice(), b"request", &[4; 8192]] {
        assert_eq!(
            b.read_message(&a.write_message(payload).unwrap()).unwrap(),
            payload
        );
        assert_eq!(
            a.read_message(&b.write_message(payload).unwrap()).unwrap(),
            payload
        );
    }
    assert!(matches!(
        a.write_message(&vec![0; MAX_HANDSHAKE_MESSAGE_LEN - 15]),
        Err(Error::MessageTooLarge)
    ));
    let payload = vec![7; MAX_HANDSHAKE_MESSAGE_LEN - 16];
    assert_eq!(
        b.read_message(&a.write_message(&payload).unwrap()).unwrap(),
        payload
    );
}

#[test]
fn wrong_server_pin_and_transport_replays_tampering_and_truncation_fail() {
    let (client, server) = identities();
    let wrong = DeviceIdentity::from_seed([3; 32]);
    let mut a = ServerHandshake::initiator(&client, wrong.public_identity()).unwrap();
    let mut b = ServerHandshake::responder(&server).unwrap();
    assert!(matches!(
        b.read_message(&a.write_message(&[]).unwrap()),
        Err(Error::HandshakeFailed)
    ));
    assert!(matches!(b.finish(), Err(Error::InvalidState)));
    for attack in 0..4 {
        let (mut a, mut b) = server_connections();
        let mut first = a.write_message(b"first").unwrap();
        let second = a.write_message(b"second").unwrap();
        match attack {
            0 => {
                b.read_message(&first).unwrap();
            }
            1 => {
                first[0] ^= 1;
            }
            2 => {
                first = second;
            }
            _ => {
                first.pop();
            }
        }
        assert!(b.read_message(&first).is_err());
        assert!(matches!(b.read_message(&first), Err(Error::InvalidState)));
        assert!(matches!(
            b.write_message(b"reply"),
            Err(Error::InvalidState)
        ));
    }
}
