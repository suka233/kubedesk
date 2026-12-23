#![cfg(all(feature = "screen", not(any(target_os = "android", target_os = "ios"))))]

mod support;

use std::{
    sync::{Arc, Mutex},
    time::Duration,
};

use kd_capture::{CaptureOptions, FrameReceiver, FrameSender};
use kd_proto::v1::{self as wire, CloseReason, Permission};
use kd_session::{
    HostSession, ViewerSession,
    runtime::{RegistryEncoderFactory, SessionEnd, host_hello, viewer_hello},
};
use kd_testkit::{MemoryOptions, pattern::PatternCapturer};
use support::{HostUi, Pair, ViewerUi, pair, policy, resources, wait_for};

/// Captures one picture, like a display on which nothing changes.
#[derive(Default)]
struct IdleDisplay {
    pattern: PatternCapturer,
    capture: Option<FrameSender>,
}

impl kd_capture::Capturer for IdleDisplay {
    fn displays(&self) -> kd_capture::Result<Vec<kd_capture::DisplayInfo>> {
        self.pattern.displays()
    }

    fn start(&mut self, _: &str, _: CaptureOptions) -> kd_capture::Result<FrameReceiver> {
        let (sender, receiver) = kd_capture::frame_channel();
        assert!(sender.send(self.pattern.frame_at(0)));
        self.capture = Some(sender);
        Ok(receiver)
    }

    fn stop(&mut self) -> kd_capture::Result<()> {
        self.capture = None;
        Ok(())
    }
}

async fn authenticated(host_pauses: bool) -> Pair {
    let mut pair = pair(MemoryOptions::default()).await;
    let host_ui = HostUi::default();
    let viewer_ui = ViewerUi::default();
    let mut host_hello = host_hello(&RegistryEncoderFactory);
    assert!(host_hello.video_pause);
    host_hello.video_pause = host_pauses;
    let (host, viewer) = tokio::join!(
        pair.host
            .authenticate_host(host_hello, policy(false), &host_ui),
        pair.viewer.authenticate_viewer(
            viewer_hello(&[Permission::View]),
            &viewer_ui,
            &mut pair.viewer_cache
        ),
    );
    for negotiated in [host.unwrap().negotiated, viewer.unwrap().negotiated] {
        assert_eq!(negotiated.video_pause, host_pauses);
    }
    pair
}

#[tokio::test]
async fn a_paused_picture_stops_and_comes_back_at_once() {
    for idle in [false, true] {
        let pair = authenticated(true).await;
        let mut resources = resources(Arc::new(Mutex::new(Vec::new())), 320, 180);
        if idle {
            resources.capturer = Box::<IdleDisplay>::default();
        }
        let (host, _) = HostSession::new(pair.host, resources, Box::<HostUi>::default()).unwrap();
        let (viewer, handle, mut frames) = ViewerSession::new(pair.viewer).unwrap();
        let exercise = async {
            let id = handle.wait_displays().await.unwrap().displays[0].id;
            handle.select_display(id).await.unwrap();
            assert!(frames.recv().await.is_some());

            handle.set_video_paused(true).await.unwrap();
            // What was already on its way still arrives.
            while tokio::time::timeout(Duration::from_millis(300), frames.recv())
                .await
                .is_ok()
            {}
            let quiet = tokio::time::timeout(Duration::from_millis(700), frames.recv()).await;
            assert!(quiet.is_err(), "a paused host sent a picture");

            handle.set_video_paused(false).await.unwrap();
            let frame = tokio::time::timeout(Duration::from_secs(1), frames.recv())
                .await
                .expect("the picture did not come back")
                .unwrap();
            assert_eq!((frame.pixels.width, frame.pixels.height), (320, 180));
            handle.close(CloseReason::Normal).await.unwrap();
        };
        let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(20), async {
            tokio::join!(host.run(), viewer.run(), exercise)
        })
        .await
        .unwrap();
        assert_eq!(host.unwrap(), SessionEnd::Closed(CloseReason::Normal));
        assert_eq!(viewer.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    }
}

#[tokio::test]
async fn an_older_host_slows_down_to_one_frame_and_gets_its_quality_back() {
    let pair = authenticated(false).await;
    let resources = resources(Arc::new(Mutex::new(Vec::new())), 320, 180);
    let (host, host_handle) =
        HostSession::new(pair.host, resources, Box::<HostUi>::default()).unwrap();
    let (viewer, handle, mut frames) = ViewerSession::new(pair.viewer).unwrap();
    let exercise = async {
        let id = handle.wait_displays().await.unwrap().displays[0].id;
        handle.select_display(id).await.unwrap();
        handle
            .request_quality(wire::QualityRequest {
                target_fps: 24,
                max_bitrate_bps: 2_000_000,
                ..Default::default()
            })
            .await
            .unwrap();
        wait_for(|| host_handle.stats().fps == 24).await;

        handle.set_video_paused(true).await.unwrap();
        wait_for(|| host_handle.stats().fps == 1).await;

        handle.set_video_paused(false).await.unwrap();
        wait_for(|| host_handle.stats().fps == 24).await;
        assert_eq!(host_handle.stats().bitrate_bps, 2_000_000);
        assert!(frames.recv().await.is_some());
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(20), async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    assert_eq!(host.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    assert_eq!(viewer.unwrap(), SessionEnd::Closed(CloseReason::Normal));
}
