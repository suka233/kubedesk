#![cfg(feature = "agent")]
#![cfg(feature = "runtime")]
mod support;

use kd_proto::v1::{self as wire, Permission, session_message::Payload};
use kd_session::{Error, HostSession, ViewerSession, runtime::SessionEvent};
use std::{
    sync::{Arc, Mutex},
    time::Duration,
};

#[tokio::test]
async fn agent_cannot_bypass_action_policy_with_raw_input_or_video() {
    let mut pair = support::pair(Default::default()).await;
    let permissions = vec![Permission::Agent, Permission::View, Permission::Input];
    let policy = support::policy(true);
    policy.lock().unwrap().permissions = permissions.clone();
    let (host, viewer) = support::authenticate(
        &mut pair,
        policy,
        &Default::default(),
        &Default::default(),
        &permissions,
    )
    .await;
    host.unwrap();
    viewer.unwrap();
    let actions = Arc::new(Mutex::new(Vec::new()));
    let (host, host_handle) = HostSession::new(
        pair.host,
        support::resources(actions.clone(), 32, 32),
        Box::new(support::HostUi::default()),
    )
    .unwrap();
    let mut events = host_handle.subscribe();
    let control = pair.viewer.control_sender();
    let (viewer, handle, _) = ViewerSession::new(pair.viewer).unwrap();
    let exercise = async {
        handle
            .send_input(Payload::KeyEvent(wire::KeyEvent {
                usage_code: 4,
                state: 1,
                mode: 1,
                ..Default::default()
            }))
            .await
            .unwrap();
        loop {
            if matches!(events.recv().await.unwrap(), SessionEvent::InputRejected) {
                break;
            }
        }
        assert!(
            !actions
                .lock()
                .unwrap()
                .iter()
                .any(|a| matches!(a, support::Action::Key(..)))
        );
        // Removing Agent does not convert this authenticated connection into
        // an ordinary desktop session that can inject unaudited input.
        host_handle
            .set_permissions(vec![Permission::View, Permission::Input])
            .await
            .unwrap();
        tokio::time::timeout(Duration::from_secs(3), async {
            while handle.permissions().contains(&Permission::Agent) {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        handle
            .send_input(Payload::KeyEvent(wire::KeyEvent {
                usage_code: 5,
                state: 1,
                mode: 1,
                ..Default::default()
            }))
            .await
            .unwrap();
        loop {
            if matches!(events.recv().await.unwrap(), SessionEvent::InputRejected) {
                break;
            }
        }
        assert!(
            !actions
                .lock()
                .unwrap()
                .iter()
                .any(|a| matches!(a, support::Action::Key(..)))
        );
        // Bypass the viewer's own inventory validation to exercise the device's
        // network trust boundary, even though agents receive no video inventory.
        control
            .send_wait(wire::SessionMessage {
                payload: Some(Payload::SelectDisplay(wire::SelectDisplay {
                    display_id: 1,
                })),
            })
            .await
            .unwrap();
    };
    let (host, _viewer, ()) = tokio::time::timeout(Duration::from_secs(10), async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    assert!(matches!(host, Err(Error::PermissionDenied)), "{host:?}");
    assert_eq!(handle.stats().decoded_frames, 0);
}
