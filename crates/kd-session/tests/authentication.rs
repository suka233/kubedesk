#![cfg(feature = "runtime")]

mod support;

use std::{
    sync::{Arc, Mutex, atomic::Ordering},
    time::Duration,
};

use kd_crypto::{DeviceIdentity, KnownPeers, MemoryKnownPeers, TofuResult};
use kd_proto::v1::{AuthStatus, PasswordKind, Permission};
use kd_session::{
    Error,
    core::AuthPolicy,
    runtime::{RegistryEncoderFactory, host_hello, viewer_hello},
};
use kd_testkit::{MemoryOptions, memory_link_pair};
use support::*;

struct ApprovalOnlyViewer;
#[async_trait::async_trait(?Send)]
impl kd_session::runtime::ViewerDelegate for ApprovalOnlyViewer {
    async fn password(&self, _: &[PasswordKind]) -> Option<kd_session::core::Password> {
        None
    }
    async fn show_sas(&self, _: &kd_session::runtime::SessionInfo) {}
}

#[tokio::test]
async fn optional_password_can_be_replaced_by_approval_but_required_password_cannot() {
    for require_all in [false, true] {
        let mut pair = pair(MemoryOptions::default()).await;
        let policy = policy(false);
        policy.lock().unwrap().require_all = require_all;
        policy.lock().unwrap().require_local_approval = true;
        let host_ui = HostUi::default();
        let viewer_ui = ApprovalOnlyViewer;
        let (host, viewer) = tokio::join!(
            pair.host
                .authenticate_host(host_hello(&RegistryEncoderFactory), policy, &host_ui),
            pair.viewer.authenticate_viewer(
                viewer_hello(&[Permission::View]),
                &viewer_ui,
                &mut pair.viewer_cache
            ),
        );
        if require_all {
            assert!(host.is_err());
            assert!(viewer.is_err());
            assert!(host_ui.callbacks.requests.lock().unwrap().is_empty());
        } else {
            host.unwrap();
            viewer.unwrap();
            assert_eq!(host_ui.callbacks.requests.lock().unwrap().len(), 1);
            close_pair(&mut pair).await;
        }
    }
}

#[tokio::test]
async fn bad_passwords_are_denied_and_shared_quota_blocks_the_sixth_guess() {
    let policy = policy(false);
    for attempt in 0..6 {
        let mut pair = pair(MemoryOptions::default()).await;
        let viewer_ui = ViewerUi {
            password: b"incorrect",
            ..Default::default()
        };
        let (host, viewer) = authenticate(
            &mut pair,
            policy.clone(),
            &HostUi::default(),
            &viewer_ui,
            &[Permission::View],
        )
        .await;
        assert!(host.is_err());
        assert!(viewer.is_err());
        if attempt == 5 {
            assert!(matches!(
                host,
                Err(Error::Crypto(kd_crypto::Error::RateLimited))
            ));
        }
        assert!(pair.host.ready().is_none());
        assert!(pair.viewer.ready().is_none());
        assert_eq!(pair.host.active_tasks(), 0);
        assert_eq!(pair.viewer.active_tasks(), 0);
    }
    assert!(!policy.lock().unwrap().limiter.is_locked());
}

#[tokio::test]
async fn local_decisions_receive_authenticated_metadata_and_sas() {
    for allow in [true, false] {
        let mut pair = pair(MemoryOptions::default()).await;
        let sas = pair.host.info().sas.clone();
        let host_ui = HostUi {
            allow,
            ..Default::default()
        };
        let policy = policy(true);
        policy.lock().unwrap().require_local_approval = true;
        let (host, viewer) = authenticate(
            &mut pair,
            policy,
            &host_ui,
            &ViewerUi::default(),
            &[Permission::View, Permission::Input],
        )
        .await;
        let requests = host_ui.callbacks.requests.lock().unwrap().clone();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].sas, sas);
        assert_eq!(requests[0].controller_name, "Viewer One");
        assert_eq!(requests[0].controller_id, "viewer-one");
        assert_eq!(
            requests[0].fingerprint,
            DeviceIdentity::from_seed([11; 32])
                .public_identity()
                .fingerprint()
        );
        assert_eq!(
            requests[0].requested_permissions,
            [Permission::View, Permission::Input]
        );
        if allow {
            host.unwrap();
            viewer.unwrap();
            close_pair(&mut pair).await;
        } else {
            assert!(matches!(
                host,
                Err(Error::Authentication(AuthStatus::Denied))
            ));
            assert!(viewer.is_err());
        }
    }
}

#[tokio::test]
async fn approval_timeout_denies_and_trusted_keys_bypass_the_dialog() {
    let mut pair = pair(MemoryOptions::default()).await;
    let policy = Arc::new(Mutex::new(AuthPolicy {
        approval_timeout: Duration::from_millis(20),
        ..Default::default()
    }));
    let host_ui = HostUi {
        delay: Duration::from_secs(30),
        ..Default::default()
    };
    let (host, viewer) = authenticate(
        &mut pair,
        policy,
        &host_ui,
        &ViewerUi::default(),
        &[Permission::View],
    )
    .await;
    assert!(matches!(
        host,
        Err(Error::Authentication(AuthStatus::TimedOut))
    ));
    assert!(viewer.is_err());
    assert_eq!(host_ui.callbacks.requests.lock().unwrap().len(), 1);

    let mut pair = support::pair(MemoryOptions::default()).await;
    let host_ui = HostUi {
        allow: false,
        ..Default::default()
    };
    let policy = Arc::new(Mutex::new(AuthPolicy {
        trusted_controllers: vec![pair.host.info().peer_identity],
        ..Default::default()
    }));
    let (host, viewer) = authenticate(
        &mut pair,
        policy,
        &host_ui,
        &ViewerUi::default(),
        &[Permission::View],
    )
    .await;
    host.unwrap();
    viewer.unwrap();
    assert!(host_ui.callbacks.requests.lock().unwrap().is_empty());
    close_pair(&mut pair).await;
}

#[tokio::test]
async fn cancelling_the_viewer_drops_pending_approval_on_the_memory_link() {
    use std::cell::RefCell;

    use kd_session::{
        core::ApprovalDecision,
        runtime::{ApprovalRequest, HostDelegate},
    };
    use tokio::sync::oneshot;

    struct PendingPrompt(RefCell<Option<oneshot::Sender<oneshot::Receiver<()>>>>);

    #[async_trait::async_trait(?Send)]
    impl HostDelegate for PendingPrompt {
        async fn approve(&self, _: ApprovalRequest) -> ApprovalDecision {
            let (_prompt, dismissed) = oneshot::channel();
            self.0.borrow_mut().take().unwrap().send(dismissed).unwrap();
            std::future::pending().await
        }
    }

    for resumable in [false, true] {
        let mut pair = if resumable {
            resumable_pair(MemoryOptions::default()).await
        } else {
            pair(MemoryOptions::default()).await
        };
        let policy = Arc::new(Mutex::new(AuthPolicy {
            approval_timeout: Duration::from_secs(30),
            ..Default::default()
        }));
        let (started, opening) = oneshot::channel();
        let host_ui = PendingPrompt(RefCell::new(Some(started)));
        let mut host = Box::pin(pair.host.authenticate_host(
            host_hello(&RegistryEncoderFactory),
            policy,
            &host_ui,
        ));
        let mut viewer = Box::pin(pair.viewer.authenticate_viewer(
            viewer_hello(&[Permission::View]),
            &ApprovalOnlyViewer,
            &mut pair.viewer_cache,
        ));
        let dismissed = tokio::select! {
            result = &mut host => panic!("host finished before approval: {result:?}"),
            result = &mut viewer => panic!("viewer finished before approval: {result:?}"),
            opening = opening => opening.unwrap(),
        };
        drop(viewer);
        let result = tokio::time::timeout(Duration::from_secs(2), host)
            .await
            .unwrap();
        assert!(result.is_err(), "a disconnected viewer was authorized");
        assert!(dismissed.await.is_err());
        assert!(pair.host.ready().is_none());
    }
}

#[tokio::test]
async fn one_time_password_is_consumed_and_refresh_callback_runs_once() {
    let mut pair = pair(MemoryOptions::default()).await;
    let policy = Arc::new(Mutex::new(AuthPolicy {
        one_time_password: Some(verifier(b"one-time")),
        fixed_password: Some(verifier(b"fixed")),
        require_local_approval: false,
        ..Default::default()
    }));
    let host_ui = HostUi::default();
    let viewer_ui = ViewerUi {
        password: b"one-time",
        kind: PasswordKind::OneTime,
        ..Default::default()
    };
    let (host, viewer) = authenticate(
        &mut pair,
        policy.clone(),
        &host_ui,
        &viewer_ui,
        &[Permission::View],
    )
    .await;
    host.unwrap();
    viewer.unwrap();
    assert_eq!(host_ui.callbacks.refreshed.load(Ordering::SeqCst), 1);
    assert!(policy.lock().unwrap().one_time_password.is_none());
    assert!(policy.lock().unwrap().fixed_password.is_some());
    close_pair(&mut pair).await;
    let mut pair = support::pair(MemoryOptions::default()).await;
    let viewer_ui = ViewerUi {
        password: b"fixed",
        kind: PasswordKind::Fixed,
        ..Default::default()
    };
    let (host, viewer) =
        authenticate(&mut pair, policy, &host_ui, &viewer_ui, &[Permission::View]).await;
    host.unwrap();
    viewer.unwrap();
    assert_eq!(host_ui.callbacks.refreshed.load(Ordering::SeqCst), 1);
    close_pair(&mut pair).await;
}

#[tokio::test]
async fn peer_key_change_needs_explicit_viewer_approval_before_cache_replacement() {
    for approved in [false, true] {
        let mut cache = MemoryKnownPeers::new();
        let old = DeviceIdentity::from_seed([44; 32]).public_identity();
        cache.put("host-one", old).unwrap();
        let (a, b) = memory_link_pair(MemoryOptions::default()).unwrap();
        let mut pair = pair_on(a, b, &mut cache).await;
        assert!(matches!(pair.viewer.info().tofu, TofuResult::Changed { cached } if cached == old));
        let viewer_ui = ViewerUi {
            approve_key_change: approved,
            ..Default::default()
        };
        let (host, viewer) = authenticate(
            &mut pair,
            policy(false),
            &HostUi::default(),
            &viewer_ui,
            &[Permission::View],
        )
        .await;
        assert_eq!(viewer_ui.callbacks.changed.load(Ordering::SeqCst), 1);
        if approved {
            host.unwrap();
            viewer.unwrap();
            assert_eq!(
                pair.viewer_cache.get("host-one").unwrap(),
                Some(DeviceIdentity::from_seed([22; 32]).public_identity())
            );
            close_pair(&mut pair).await;
        } else {
            assert!(host.is_err());
            assert!(matches!(viewer, Err(Error::PeerKeyChanged { .. })));
            assert_eq!(pair.viewer_cache.get("host-one").unwrap(), Some(old));
        }
    }
}

#[tokio::test]
async fn incompatible_hello_is_refused_before_permissions_are_published() {
    let mut pair = pair(MemoryOptions::default()).await;
    let mut hello = viewer_hello(&[Permission::View]);
    hello.protocol_version += 1;
    let host_ui = HostUi::default();
    let viewer_ui = ViewerUi::default();
    let (host, viewer) = tokio::join!(
        pair.host
            .authenticate_host(host_hello(&RegistryEncoderFactory), policy(false), &host_ui),
        pair.viewer
            .authenticate_viewer(hello, &viewer_ui, &mut pair.viewer_cache),
    );
    assert!(host.is_err());
    assert!(viewer.is_err());
    assert!(pair.host.ready().is_none());
    assert!(pair.viewer.ready().is_none());
}

struct CastUnavailable;
#[async_trait::async_trait(?Send)]
impl kd_session::runtime::CastReceiver for CastUnavailable {
    fn authorize(
        &self,
        _: &kd_proto::v1::CastRequest,
    ) -> kd_session::Result<kd_session::runtime::CastAuthorization> {
        panic!("an ordinary viewer must not enter cast authorization")
    }

    async fn confirm(&self, _: &kd_proto::v1::CastRequest) -> Result<bool, Error> {
        panic!("an ordinary viewer cannot offer a cast")
    }

    async fn accept(&self, _: bool) -> kd_session::Result<kd_proto::v1::CastScreen> {
        panic!("an ordinary viewer cannot claim the cast slot")
    }
}

#[tokio::test]
async fn cast_sender_requires_the_receivers_capability_before_sending_new_messages() {
    use kd_proto::v1::{
        CastRequest, CastSourceKind, CastStatus, CloseReason, session_message::Payload,
    };

    let mut pair = pair(MemoryOptions::default()).await;
    let legacy = async {
        let hello = pair.host.recv_control().await.unwrap();
        assert!(matches!(hello.payload, Some(Payload::Hello(hello)) if hello.cast));
        pair.host
            .control_sender()
            .send_wait(kd_proto::v1::SessionMessage {
                payload: Some(Payload::Hello(host_hello(&RegistryEncoderFactory))),
            })
            .await
            .unwrap();
        let result = pair.host.recv_control().await;
        assert!(
            matches!(result, Ok(message) if matches!(&message.payload, Some(Payload::Close(close)) if close.reason() == CloseReason::AuthFailed))
        );
    };
    let request = CastRequest {
        source_kind: CastSourceKind::Display as i32,
        display_id: Some("display-one".into()),
        source_name: "Example display".into(),
        ..Default::default()
    };
    let (_, result) = tokio::join!(
        legacy,
        pair.viewer.authenticate_cast_sender(
            host_hello(&RegistryEncoderFactory),
            request,
            None,
            |_| panic!("legacy host cannot prompt for casts"),
        )
    );
    assert!(matches!(result, Err(Error::Cast(CastStatus::Unsupported))));
    assert!(pair.viewer.ready().is_none());
}

#[tokio::test]
async fn legacy_viewer_authenticates_normally_when_the_host_supports_cast() {
    let mut pair = pair(MemoryOptions::default()).await;
    let host_ui = HostUi::default();
    let view_ui = ViewerUi::default();
    let (host, viewer) = tokio::join!(
        pair.host.authenticate_host_with_cast(
            host_hello(&RegistryEncoderFactory),
            policy(false),
            &host_ui,
            Some(&CastUnavailable),
        ),
        pair.viewer.authenticate_viewer(
            viewer_hello(&[Permission::View]),
            &view_ui,
            &mut pair.viewer_cache
        )
    );
    assert!(host.unwrap().cast.is_none());
    assert!(viewer.unwrap().cast.is_none());
    close_pair(&mut pair).await;
}
