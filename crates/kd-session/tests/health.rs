#![cfg(feature = "runtime")]
mod support;

use kd_input::{HidUsage, InputInjector, MouseButton, ScrollUnit};
use kd_proto::v1::{
    self as wire, CloseReason, HostInputIssue, Permission, session_message::Payload,
};
use kd_session::{
    HostSession, ViewerSession,
    runtime::{
        LinkHealth, RegistryEncoderFactory, SessionEnd, SessionEvent, host_hello, viewer_hello,
    },
};
use std::{
    sync::{
        Arc, Mutex,
        atomic::{AtomicU8, Ordering},
    },
    time::Duration,
};
use support::*;

async fn wait_health(mut predicate: impl FnMut() -> bool) {
    tokio::time::timeout(Duration::from_secs(6), async {
        while !predicate() {
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
    })
    .await
    .expect("health did not reach the expected state");
}

struct StatusInput {
    state: Arc<AtomicU8>,
    inner: FakeInput,
}
impl InputInjector for StatusInput {
    fn status(&mut self) -> Option<kd_input::InputIssue> {
        match self.state.load(Ordering::SeqCst) {
            1 => Some(kd_input::InputIssue::AccessibilityMissing),
            2 => Some(kd_input::InputIssue::SecureDesktop),
            3 => Some(kd_input::InputIssue::ElevatedWindow),
            _ => None,
        }
    }
    fn mouse_move(&mut self, display: u64, x: f64, y: f64) -> kd_input::Result<()> {
        self.inner.mouse_move(display, x, y)
    }
    fn mouse_button(&mut self, button: MouseButton, down: bool) -> kd_input::Result<()> {
        self.inner.mouse_button(button, down)
    }
    fn mouse_wheel(&mut self, dx: f64, dy: f64, unit: ScrollUnit) -> kd_input::Result<()> {
        self.inner.mouse_wheel(dx, dy, unit)
    }
    fn key(&mut self, key: HidUsage, down: bool) -> kd_input::Result<()> {
        self.inner.key(key, down)
    }
    fn key_char(&mut self, ch: char, down: bool) -> kd_input::Result<()> {
        self.inner.key_char(ch, down)
    }
    fn text(&mut self, text: &str) -> kd_input::Result<()> {
        if self.state.load(Ordering::SeqCst) == 4 {
            Err(kd_input::InputError::PermissionDenied)
        } else {
            self.inner.text(text)
        }
    }
    fn release_all(&mut self) -> kd_input::Result<()> {
        self.inner.release_all()
    }
}

#[tokio::test]
async fn input_obstacles_and_repeated_failures_report_changes_and_recover() {
    let mut pair = pair(Default::default()).await;
    let (a, b) = authenticate(
        &mut pair,
        policy(true),
        &HostUi::default(),
        &ViewerUi::default(),
        &[Permission::View, Permission::Input],
    )
    .await;
    a.unwrap();
    b.unwrap();
    let state = Arc::new(AtomicU8::new(1));
    let actions = Arc::new(Mutex::new(vec![]));
    let mut resources = resources(actions.clone(), 320, 180);
    resources.input = Box::new(StatusInput {
        state: state.clone(),
        inner: FakeInput(actions),
    });
    let (host, _) = HostSession::new(pair.host, resources, Box::new(HostUi::default())).unwrap();
    let (viewer, handle, _) = ViewerSession::new(pair.viewer).unwrap();
    let mut events = handle.subscribe();
    let exercise = async {
        wait_health(|| handle.host_input_status() == HostInputIssue::AccessibilityMissing).await;
        tokio::time::timeout(Duration::from_secs(6), async {
            loop {
                if matches!(
                    events.recv().await.unwrap(),
                    SessionEvent::HostInputStatus(HostInputIssue::AccessibilityMissing)
                ) {
                    break;
                }
            }
        })
        .await
        .expect("initial input status was not published");
        let deadline = tokio::time::sleep(Duration::from_millis(1100));
        tokio::pin!(deadline);
        loop {
            tokio::select! {
                _ = &mut deadline => break,
                event = events.recv() => assert!(!matches!(event.unwrap(), SessionEvent::HostInputStatus(HostInputIssue::AccessibilityMissing)), "unchanged input status was published again"),
            }
        }
        for (code, expected) in [
            (2, HostInputIssue::SecureDesktop),
            (3, HostInputIssue::ElevatedWindow),
            (0, HostInputIssue::Ok),
        ] {
            state.store(code, Ordering::SeqCst);
            wait_health(|| handle.host_input_status() == expected).await;
        }
        state.store(4, Ordering::SeqCst);
        for _ in 0..3 {
            handle
                .send_input(Payload::TextInput(wire::TextInput { text: "x".into() }))
                .await
                .unwrap();
        }
        wait_health(|| handle.host_input_status() == HostInputIssue::InjectionFailed).await;
        state.store(0, Ordering::SeqCst);
        handle
            .send_input(Payload::TextInput(wire::TextInput {
                text: "recovered".into(),
            }))
            .await
            .unwrap();
        wait_health(|| handle.host_input_status() == HostInputIssue::Ok).await;
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (a, b, _) = tokio::time::timeout(Duration::from_secs(12), async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    a.unwrap();
    b.unwrap();
}

#[tokio::test]
async fn idle_link_stalls_without_peer_packets_then_recovers_without_video() {
    let mut pair = pair(Default::default()).await;
    let (a, b) = authenticate(
        &mut pair,
        policy(false),
        &HostUi::default(),
        &ViewerUi::default(),
        &[],
    )
    .await;
    a.unwrap();
    b.unwrap();
    let (host, _) = HostSession::new(
        pair.host,
        resources(Arc::default(), 320, 180),
        Box::new(HostUi::default()),
    )
    .unwrap();
    let (viewer, handle, _) = ViewerSession::new(pair.viewer).unwrap();
    let delayed_host = async {
        tokio::time::sleep(Duration::from_secs(4)).await;
        host.run().await
    };
    let exercise = async {
        wait_health(|| handle.link_status().health == LinkHealth::Stalled).await;
        wait_health(|| handle.link_status().health == LinkHealth::Good).await;
        assert_eq!(handle.stats().decoded_frames, 0);
        tokio::time::sleep(Duration::from_secs(1)).await;
        assert_eq!(handle.link_status().health, LinkHealth::Good);
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (a, b, _) = tokio::time::timeout(Duration::from_secs(10), async {
        tokio::join!(delayed_host, viewer.run(), exercise)
    })
    .await
    .unwrap();
    a.unwrap();
    b.unwrap();
}

#[tokio::test]
async fn explicit_host_close_reasons_and_old_peer_fallback_cross_the_encrypted_protocol() {
    for supported in [true, false] {
        for reason in [
            CloseReason::DisconnectedByHost,
            CloseReason::HostShutdown,
            CloseReason::EndedByPolicy,
        ] {
            let mut pair = pair(Default::default()).await;
            let mut hello = viewer_hello(&[]);
            hello.session_health = supported;
            let host_ui = HostUi::default();
            let viewer_ui = ViewerUi::default();
            let (a, b) = tokio::join!(
                pair.host.authenticate_host(
                    host_hello(&RegistryEncoderFactory),
                    policy(false),
                    &host_ui
                ),
                pair.viewer
                    .authenticate_viewer(hello, &viewer_ui, &mut pair.viewer_cache)
            );
            assert_eq!(a.unwrap().session_health, supported);
            assert_eq!(b.unwrap().session_health, supported);
            let (host, host_handle) = HostSession::new(
                pair.host,
                resources(Arc::default(), 320, 180),
                Box::new(HostUi::default()),
            )
            .unwrap();
            let (viewer, handle, _) = ViewerSession::new(pair.viewer).unwrap();
            let close = async {
                host_handle.close(reason).await.unwrap();
            };
            let (a, b, _) = tokio::time::timeout(Duration::from_secs(5), async {
                tokio::join!(host.run(), viewer.run(), close)
            })
            .await
            .unwrap();
            let expected = if supported {
                reason
            } else if reason == CloseReason::EndedByPolicy {
                CloseReason::PermissionDenied
            } else {
                CloseReason::Normal
            };
            assert_eq!(a.unwrap(), SessionEnd::Closed(expected));
            assert_eq!(b.unwrap(), SessionEnd::Closed(expected));
            assert_eq!(handle.host_input_status(), HostInputIssue::Ok);
        }
    }
}
