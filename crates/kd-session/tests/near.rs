#![cfg(feature = "runtime")]

mod support;

use std::time::Duration;

use kd_proto::v1::{self as wire, CloseReason, SessionMessage, session_message::Payload};
use kd_session::{
    Error, SecureSession,
    runtime::{NearChannels, SessionEnd, forward_near_session},
};
use tokio::sync::oneshot;

async fn receive_close(session: &SecureSession) -> CloseReason {
    loop {
        if let Some(Payload::Close(close)) = session.recv_control().await.unwrap().payload {
            return close.reason();
        }
    }
}

#[cfg(all(feature = "screen", feature = "input"))]
#[tokio::test]
async fn second_screen_handoff_keeps_the_network_path_with_video_timing() {
    use kd_codec::CodecKind;
    use kd_session::runtime::{CastAuthorization, CastReceiver, host_hello_with_codecs};

    struct Display;

    #[async_trait::async_trait(?Send)]
    impl CastReceiver for Display {
        fn authorize(&self, _: &wire::CastRequest) -> kd_session::Result<CastAuthorization> {
            Ok(CastAuthorization::Trusted)
        }

        async fn confirm(&self, _: &wire::CastRequest) -> kd_session::Result<bool> {
            panic!("a trusted sender does not require confirmation");
        }

        async fn accept(&self, _: bool) -> kd_session::Result<wire::CastScreen> {
            Ok(wire::CastScreen {
                pixel_width: 800,
                pixel_height: 600,
                scale: 1.0,
                refresh_hz: 60.0,
                platform: wire::Platform::Macos as i32,
                touch: false,
            })
        }
    }

    let _ = tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::from_default_env())
        .try_init();
    let mut network = support::resumable_pair(Default::default()).await;
    let mut desktop = support::pair(Default::default()).await;
    let mut path = network.viewer.migration_status().unwrap();
    let generation = path.borrow().generation;
    let (ready, started) = oneshot::channel();
    let relay = forward_near_session(
        &network.viewer,
        &desktop.host,
        None,
        NearChannels::Cast,
        ready,
        std::future::pending(),
    );
    let use_second_screen = async {
        let hello = wire::Hello {
            second_screen: true,
            ..host_hello_with_codecs(&[CodecKind::Vp8])
        };
        let request = wire::CastRequest {
            source_kind: wire::CastSourceKind::Display as i32,
            source_name: "Extended display".into(),
            allow_control: true,
            second_screen: Some(wire::SecondScreenSetup::default()),
            ..Default::default()
        };
        let ui = support::HostUi::default();
        let (sender, display) = tokio::join!(
            desktop
                .viewer
                .authenticate_cast_sender(hello.clone(), request, None, |_| {}),
            network.host.authenticate_host_with_cast(
                hello,
                support::policy(true),
                &ui,
                Some(&Display)
            ),
        );
        assert!(sender.unwrap().negotiated.video_timing);
        assert!(display.unwrap().negotiated.video_timing);
        started.await.unwrap();
        desktop.viewer.start_keepalive().await;
        network.host.start_keepalive().await;

        let interrupted = tokio::time::timeout(
            Duration::from_secs(40),
            path.wait_for(|status| !status.connected || status.generation != generation),
        )
        .await;
        assert!(
            interrupted.is_err(),
            "network path changed: {interrupted:?}"
        );
    };
    tokio::select! {
        result = relay => panic!("service handoff ended: {result:?}"),
        _ = use_second_screen => {}
    }
}

#[tokio::test]
async fn cast_handoff_preserves_close_when_media_and_control_end_together() {
    for close_on_desktop in [true, false] {
        tokio::time::timeout(Duration::from_secs(5), async {
            let network = support::pair(Default::default()).await;
            let desktop = support::pair(Default::default()).await;
            let (ready, started) = oneshot::channel();
            let relay = forward_near_session(
                &network.viewer,
                &desktop.host,
                None,
                NearChannels::Cast,
                ready,
                std::future::pending(),
            );
            tokio::pin!(relay);
            let accepted = SessionMessage {
                payload: Some(Payload::CastResult(wire::CastResult {
                    status: wire::CastStatus::Accepted as i32,
                    ..Default::default()
                })),
            };
            network
                .host
                .control_sender()
                .send(accepted.clone())
                .await
                .unwrap();
            tokio::select! {
                result = &mut relay => panic!("relay ended before startup: {result:?}"),
                result = started => result.unwrap(),
            }
            assert_eq!(desktop.viewer.recv_control().await.unwrap(), accepted);

            let (origin, carrier, peer) = if close_on_desktop {
                (desktop.viewer, &desktop.host, network.host)
            } else {
                (network.host, &network.viewer, desktop.viewer)
            };
            // Leave a control message ahead of Close while the relay is unscheduled.
            // The heartbeat driver still reads and acknowledges the Close, so the
            // feature channel acceptor can report closure before control drains.
            origin
                .control_sender()
                .send(SessionMessage {
                    payload: Some(Payload::KeyframeRequest(Default::default())),
                })
                .await
                .unwrap();
            let reason = CloseReason::EndedByPolicy;
            origin
                .control_sender()
                .send_wait(SessionMessage {
                    payload: Some(Payload::Close(wire::Close {
                        reason: reason as i32,
                        ..Default::default()
                    })),
                })
                .await
                .unwrap();
            assert_eq!(receive_close(&origin).await, reason);
            drop(origin);
            carrier
                .ended()
                .wait_for(|end| *end == SessionEnd::Closed(reason))
                .await
                .unwrap();

            tokio::join!(
                async { relay.await.expect("an authenticated Close ends the relay") },
                async {
                    assert_eq!(receive_close(&peer).await, reason);
                    peer.physical_link_closed().await;
                },
            );
        })
        .await
        .unwrap();
    }
}

#[tokio::test]
async fn kvm_handoff_closes_the_surviving_leg_after_a_transport_disconnect() {
    for disconnect_desktop in [true, false] {
        tokio::time::timeout(Duration::from_secs(5), async {
            let network = support::pair(Default::default()).await;
            let desktop = support::pair(Default::default()).await;
            let (ready, started) = oneshot::channel();
            let (origin, peer) = if disconnect_desktop {
                (desktop.viewer, network.host)
            } else {
                (network.host, desktop.viewer)
            };
            let relay = forward_near_session(
                &network.viewer,
                &desktop.host,
                None,
                NearChannels::Kvm,
                ready,
                std::future::pending(),
            );
            let (result, ()) = tokio::join!(relay, async {
                started.await.unwrap();
                drop(origin);
                assert_eq!(receive_close(&peer).await, CloseReason::InternalError);
                peer.physical_link_closed().await;
            });
            assert!(
                matches!(
                    result,
                    Err(Error::Closed | Error::Disconnected | Error::Io(_))
                ),
                "{result:?}"
            );
        })
        .await
        .unwrap();
    }
}
