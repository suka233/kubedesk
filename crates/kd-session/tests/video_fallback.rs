#![cfg(all(feature = "screen", not(any(target_os = "android", target_os = "ios"))))]

mod support;

use std::{
    sync::{Arc, Mutex},
    time::Duration,
};

use kd_capture::{CaptureOptions, FrameReceiver, FrameSender};
use kd_codec::{CodecKind, EncodedPacket, EncoderConfig, RawFrame, VideoEncoder};
use kd_proto::v1::{
    self as wire, CloseReason, Codec, Feature, Permission, session_message::Payload,
};
use kd_session::{
    Error, HostSession, SecureSession, ViewerSession,
    runtime::{
        EncoderFactory, SessionEnd, SessionEvent, VideoCodecSwitchResult, VideoTimingOptions,
        ViewerHandle, host_hello, prefer_video_codec, viewer_hello, with_video_timing_options,
    },
};
use kd_testkit::{MemoryOptions, pattern::PatternCapturer};
use support::{HostUi, ViewerUi, pair, policy, resources, wait_for};
use tokio::sync::mpsc;

// Holds the capture channel open after publishing its only frame.
#[derive(Default)]
struct StaticDisplay {
    pattern: PatternCapturer,
    capture: Option<FrameSender>,
}

impl kd_capture::Capturer for StaticDisplay {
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

struct StubHardware {
    delay: Duration,
}

impl VideoEncoder for StubHardware {
    fn encode(&mut self, frame: &RawFrame<'_>, _: bool) -> kd_codec::Result<Vec<EncodedPacket>> {
        if !self.delay.is_zero() {
            std::thread::sleep(self.delay);
        }
        Ok(vec![EncodedPacket {
            data: vec![u8::MAX],
            keyframe: true,
            pts: frame.pts,
        }])
    }

    fn set_bitrate(&mut self, _: u32) -> kd_codec::Result<()> {
        Ok(())
    }
    fn set_framerate(&mut self, _: u32) -> kd_codec::Result<()> {
        Ok(())
    }
    fn request_keyframe(&mut self) {}
}

#[derive(Default)]
struct Encoders {
    formats: &'static [CodecKind],
    refuse_vp9: bool,
    slow_codec: Option<(CodecKind, Duration)>,
    creations: Option<mpsc::UnboundedSender<CodecKind>>,
}

impl EncoderFactory for Encoders {
    fn available(&self) -> &[CodecKind] {
        self.formats
    }

    fn create(
        &self,
        codec: CodecKind,
        config: EncoderConfig,
    ) -> kd_codec::Result<Box<dyn VideoEncoder>> {
        if let Some(creations) = &self.creations {
            creations.send(codec).unwrap();
        }
        match codec {
            CodecKind::H264 | CodecKind::H265 => Ok(Box::new(StubHardware {
                delay: self
                    .slow_codec
                    .filter(|&(kind, _)| codec == kind)
                    .map_or(Duration::ZERO, |(_, delay)| delay),
            })),
            CodecKind::Vp9 if self.refuse_vp9 => Err(kd_codec::Error::UnsupportedCodec(codec)),
            _ => kd_codec::create_encoder(codec, config),
        }
    }
}

async fn authenticate(
    encoders: &Encoders,
    preference: Option<Codec>,
    host_switch: bool,
    viewer_switch: bool,
) -> support::Pair {
    let mut pair = pair(MemoryOptions::default()).await;
    let host_ui = HostUi::default();
    let viewer_ui = ViewerUi::default();
    let mut hello = viewer_hello(&[Permission::View]);
    let caps = hello.capabilities.as_mut().unwrap();
    caps.channels
        .retain(|&channel| channel != wire::ChannelKind::Cursor as i32);
    let desktop_order = [Codec::Av1, Codec::H265, Codec::H264, Codec::Vp9, Codec::Vp8];
    caps.codecs = desktop_order.map(|codec| codec as i32).into();
    if !viewer_switch {
        caps.features
            .retain(|&feature| feature != Feature::VideoCodecSwitch as i32);
    }
    if let Some(codec) = preference {
        prefer_video_codec(&mut hello, codec);
    }
    let mut host_hello = host_hello(encoders);
    if !host_switch {
        host_hello
            .capabilities
            .as_mut()
            .unwrap()
            .features
            .retain(|&feature| feature != Feature::VideoCodecSwitch as i32);
    }

    let (host, viewer) = tokio::join!(
        pair.host
            .authenticate_host(host_hello, policy(false), &host_ui),
        pair.viewer
            .authenticate_viewer(hello, &viewer_ui, &mut pair.viewer_cache),
    );
    let initial = preference.or_else(|| {
        desktop_order.into_iter().find(|&codec| {
            encoders
                .formats
                .contains(&kd_session::runtime::codec_kind(codec).unwrap())
        })
    });
    assert_eq!(host.unwrap().negotiated.codec, initial);
    assert_eq!(viewer.unwrap().negotiated.codec, initial);
    pair
}

fn static_host(session: SecureSession, encoders: Encoders) -> HostSession {
    let mut resources = resources(Arc::new(Mutex::new(Vec::new())), 320, 180);
    resources.capturer = Box::<StaticDisplay>::default();
    resources.encoders = Box::new(encoders);
    HostSession::new(session, resources, Box::<HostUi>::default())
        .unwrap()
        .0
}

async fn connect(
    encoders: Encoders,
    preference: Option<Codec>,
) -> (
    HostSession,
    ViewerSession,
    ViewerHandle,
    kd_session::runtime::FrameReceiver,
) {
    let pair = authenticate(&encoders, preference, true, true).await;
    let host = static_host(pair.host, encoders);
    let (viewer, handle, frames) = ViewerSession::new(pair.viewer).unwrap();
    (
        host,
        viewer.with_preferred_video_codec(preference),
        handle,
        frames,
    )
}

async fn select_display(handle: &ViewerHandle) -> u64 {
    let id = handle.wait_displays().await.unwrap().displays[0].id;
    handle.select_display(id).await.unwrap();
    id
}

#[tokio::test]
async fn a_codec_switch_can_refresh_a_display_that_has_stopped_capturing() {
    for (refuse_vp9, expected) in [(false, Codec::Vp9), (true, Codec::Vp8)] {
        let (host, viewer, handle, mut frames) = connect(
            Encoders {
                formats: &[CodecKind::H264, CodecKind::Vp9, CodecKind::Vp8],
                refuse_vp9,
                ..Default::default()
            },
            Some(Codec::H264),
        )
        .await;
        let mut events = handle.subscribe();
        let exercise = async {
            let id = select_display(&handle).await;
            let frame = frames.recv().await.unwrap();
            assert_eq!(frame.display_id, id);
            assert_eq!((frame.pixels.width, frame.pixels.height), (320, 180));
            assert!(*frame.pixels.planes[0].iter().max().unwrap() > frame.pixels.planes[0][319]);
            loop {
                if let SessionEvent::VideoCodecChanged(codec) = events.recv().await.unwrap() {
                    assert_eq!(codec, expected);
                    break;
                }
            }
            handle.close(CloseReason::Normal).await.unwrap();
        };
        let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(10), async {
            tokio::join!(host.run(), viewer.run(), exercise)
        })
        .await
        .unwrap();
        assert_eq!(host.unwrap(), SessionEnd::Closed(CloseReason::Normal));
        assert_eq!(viewer.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    }
}

#[tokio::test]
async fn a_failed_decoder_without_a_compatible_fallback_ends_with_a_video_error() {
    let (host, viewer, handle, mut frames) = connect(
        Encoders {
            formats: &[CodecKind::H264],
            ..Default::default()
        },
        Some(Codec::H264),
    )
    .await;
    let exercise = async {
        select_display(&handle).await;
        assert!(frames.recv().await.is_none());
    };
    let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(10), async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    assert_eq!(
        host.unwrap(),
        SessionEnd::Closed(CloseReason::InternalError)
    );
    assert!(matches!(viewer, Err(Error::VideoDecode(reason)) if reason.contains("H264")));
}

#[tokio::test]
async fn a_manual_switch_can_still_fall_back_when_its_decoder_rejects_the_stream() {
    let (host, viewer, handle, mut frames) = connect(
        Encoders {
            formats: &[CodecKind::Vp9, CodecKind::H264, CodecKind::Vp8],
            ..Default::default()
        },
        Some(Codec::Vp9),
    )
    .await;
    let mut events = handle.subscribe();
    let exercise = async {
        select_display(&handle).await;
        assert!(frames.recv().await.is_some());
        assert_eq!(handle.stats().codec, Some(Codec::Vp9));
        assert!(handle.supports_video_codec_switch());
        assert_eq!(
            handle.available_video_codecs(),
            [Codec::Vp9, Codec::H264, Codec::Vp8]
        );
        assert_eq!(
            handle
                .set_preferred_video_codec(Some(Codec::H264))
                .await
                .unwrap(),
            VideoCodecSwitchResult::Sent
        );
        loop {
            if let SessionEvent::VideoCodecChanged(codec) = events.recv().await.unwrap() {
                assert_eq!(codec, Codec::Vp8);
                break;
            }
        }
        assert_eq!(handle.stats().codec, Some(Codec::Vp8));
        assert_eq!(handle.preferred_video_codec(), Some(Codec::H264));
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(10), async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    host.unwrap();
    viewer.unwrap();
}

#[tokio::test]
async fn auto_uses_the_default_codec_and_reuses_an_active_default_encoder() {
    for (preference, initial_encoder) in
        [(Some(Codec::Vp8), CodecKind::Vp8), (None, CodecKind::Vp9)]
    {
        let (created, mut creations) = mpsc::unbounded_channel();
        let (host, viewer, handle, mut frames) = connect(
            Encoders {
                formats: &[CodecKind::Vp8, CodecKind::Vp9],
                creations: Some(created),
                ..Default::default()
            },
            preference,
        )
        .await;
        let exercise = async {
            select_display(&handle).await;
            assert_eq!(creations.recv().await, Some(initial_encoder));
            let first = frames.recv().await.unwrap();
            assert_eq!(handle.preferred_video_codec(), preference);
            assert_eq!(handle.stats().codec, Some(preference.unwrap_or(Codec::Vp9)));

            assert_eq!(
                handle.set_preferred_video_codec(None).await.unwrap(),
                VideoCodecSwitchResult::Sent
            );
            assert_eq!(handle.preferred_video_codec(), None);
            if preference.is_some() {
                assert_eq!(creations.recv().await, Some(CodecKind::Vp9));
                assert!(frames.recv().await.unwrap().pixels.pts > first.pixels.pts);
            }
            assert_eq!(handle.stats().codec, Some(Codec::Vp9));
            handle.close(CloseReason::Normal).await.unwrap();
        };
        let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(10), async {
            tokio::join!(host.run(), viewer.run(), exercise)
        })
        .await
        .unwrap();
        assert_eq!(host.unwrap(), SessionEnd::Closed(CloseReason::Normal));
        assert_eq!(viewer.unwrap(), SessionEnd::Closed(CloseReason::Normal));
        // The host has handled the request before acknowledging the ordered Close.
        assert_eq!(
            creations.try_recv(),
            Err(mpsc::error::TryRecvError::Disconnected)
        );
    }
}

#[tokio::test]
async fn game_mode_switches_a_live_display_and_restores_the_saved_codec() {
    let (host, viewer, handle, mut frames) = connect(
        Encoders {
            formats: &[CodecKind::Vp9, CodecKind::Vp8],
            ..Default::default()
        },
        Some(Codec::Vp8),
    )
    .await;
    tokio::time::timeout(Duration::from_secs(10), async {
        let exercise = async {
            select_display(&handle).await;
            assert!(frames.recv().await.is_some());
            assert_eq!(handle.stats().codec, Some(Codec::Vp8));

            handle.set_game_mode(true, 120).await.unwrap();
            wait_for(|| handle.stats().codec == Some(Codec::Vp9)).await;
            assert_eq!(handle.preferred_video_codec(), Some(Codec::Vp8));
            handle.set_game_mode(true, 60).await.unwrap();
            handle.set_game_mode(false, 0).await.unwrap();
            wait_for(|| handle.stats().codec == Some(Codec::Vp8)).await;
            assert_eq!(handle.preferred_video_codec(), Some(Codec::Vp8));
            handle.close(CloseReason::Normal).await.unwrap();
        };
        let (host, viewer, ()) = tokio::join!(host.run(), viewer.run(), exercise);
        assert_eq!(host.unwrap(), SessionEnd::Closed(CloseReason::Normal));
        assert_eq!(viewer.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn game_quality_prefers_hevc_then_restores_auto_only_on_switching_peers() {
    use Codec::{H265, Unspecified};

    for (host_switch, expected) in [(true, &[Unspecified, H265, Unspecified][..]), (false, &[])] {
        let encoders = Encoders {
            formats: &[
                CodecKind::Av1,
                CodecKind::H265,
                CodecKind::H264,
                CodecKind::Vp9,
            ],
            ..Default::default()
        };
        let pair = authenticate(&encoders, None, host_switch, true).await;
        let (viewer, handle, _) = ViewerSession::new(pair.viewer).unwrap();
        let exercise = async {
            handle
                .request_quality(wire::QualityRequest {
                    target_fps: 120,
                    game_mode: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            handle.set_game_mode(false, 0).await.unwrap();
            handle
                .request_quality(wire::QualityRequest {
                    target_fps: 24,
                    ..Default::default()
                })
                .await
                .unwrap();
        };
        let peer = async {
            let mut requests = Vec::new();
            loop {
                match pair.host.recv_control().await.unwrap().payload {
                    Some(Payload::VideoFeedback(feedback)) => {
                        requests.push(feedback.preferred_codec());
                    }
                    Some(Payload::QualityRequest(request)) if request.target_fps == 24 => break,
                    _ => {}
                }
            }
            assert_eq!(requests, expected);
            pair.host.close(CloseReason::Normal).await.unwrap();
        };
        let (viewer, (), ()) = tokio::time::timeout(Duration::from_secs(10), async {
            tokio::join!(viewer.run(), exercise, peer)
        })
        .await
        .unwrap();
        assert_eq!(viewer.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    }
}

#[tokio::test]
async fn host_applies_decode_feedback_only_when_negotiated() {
    for disable_decode_feedback in [false, true] {
        let encoders = Encoders {
            formats: &[CodecKind::Vp8],
            ..Default::default()
        };
        let pair = with_video_timing_options(
            VideoTimingOptions {
                disable_decode_feedback,
                ..Default::default()
            },
            authenticate(&encoders, None, true, true),
        )
        .await;
        let mut resources = resources(Arc::new(Mutex::new(Vec::new())), 320, 180);
        resources.capturer = Box::<StaticDisplay>::default();
        resources.encoders = Box::new(encoders);
        let (host, handle) =
            HostSession::new(pair.host, resources, Box::<HostUi>::default()).unwrap();
        let peer = async {
            let display_id = loop {
                if let Some(Payload::DisplayList(list)) =
                    pair.viewer.recv_control().await.unwrap().payload
                {
                    break list.displays[0].id;
                }
            };
            let sender = pair.viewer.control_sender();
            let send = |payload| {
                sender.send(wire::SessionMessage {
                    payload: Some(payload),
                })
            };
            send(Payload::QualityRequest(wire::QualityRequest {
                target_fps: 120,
                max_bitrate_bps: 30_000_000,
                game_mode: true,
                ..Default::default()
            }))
            .await
            .unwrap();
            send(Payload::SelectDisplay(wire::SelectDisplay { display_id }))
                .await
                .unwrap();
            let (_, _keepalive, mut video) = pair.viewer.accept_channel().await.unwrap();
            assert!(matches!(
                video.recv().await.unwrap().payload,
                Some(Payload::VideoFrame(_))
            ));
            wait_for(|| handle.stats().fps == 120).await;
            send(Payload::VideoFeedback(wire::VideoFeedback {
                display_id,
                decode_delay_us: 28_571,
                ..Default::default()
            }))
            .await
            .unwrap();
            send(Payload::KeyframeRequest(wire::KeyframeRequest {
                display_id,
            }))
            .await
            .unwrap();
            assert!(matches!(
                video.recv().await.unwrap().payload,
                Some(Payload::VideoFrame(_))
            ));
            if disable_decode_feedback {
                tokio::time::sleep(Duration::from_millis(550)).await;
                assert_eq!(handle.stats().fps, 120);
            } else {
                wait_for(|| handle.stats().fps == 31).await;
                send(Payload::VideoFeedback(wire::VideoFeedback {
                    display_id,
                    decode_delay_us: 2_000,
                    ..Default::default()
                }))
                .await
                .unwrap();
                wait_for(|| handle.stats().fps == 120).await;
            }
            pair.viewer.close(CloseReason::Normal).await.unwrap();
        };
        let (host, ()) = tokio::time::timeout(Duration::from_secs(10), async {
            tokio::join!(host.run(), peer)
        })
        .await
        .unwrap();
        assert_eq!(host.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    }
}

#[tokio::test]
async fn an_overloaded_encoder_switches_only_with_automatic_codec_selection() {
    use Codec::{H264, H265, Unspecified};

    for (initial, feedback, automatic) in [
        (None, &[Unspecified][..], true),
        (Some(H264), &[Unspecified, H265], true),
        (Some(H265), &[], false),
        (None, &[Unspecified, H265], false),
    ] {
        let encoders = Encoders {
            formats: &[CodecKind::H265, CodecKind::H264],
            slow_codec: Some((CodecKind::H265, Duration::from_millis(50))),
            ..Default::default()
        };
        let pair = authenticate(&encoders, initial, true, true).await;
        let mut host_resources = resources(Arc::default(), 320, 180);
        host_resources.encoders = Box::new(encoders);
        let (host, handle) =
            HostSession::new(pair.host, host_resources, Box::<HostUi>::default()).unwrap();
        let peer = async {
            let display_id = loop {
                if let Some(Payload::DisplayList(list)) =
                    pair.viewer.recv_control().await.unwrap().payload
                {
                    break list.displays[0].id;
                }
            };
            let sender = pair.viewer.control_sender();
            for &preferred in feedback {
                sender
                    .send(wire::SessionMessage {
                        payload: Some(Payload::VideoFeedback(wire::VideoFeedback {
                            preferred_codec: Some(preferred as i32),
                            ..Default::default()
                        })),
                    })
                    .await
                    .unwrap();
            }
            sender
                .send(wire::SessionMessage {
                    payload: Some(Payload::SelectDisplay(wire::SelectDisplay { display_id })),
                })
                .await
                .unwrap();
            let (kind, _keepalive, mut video) = pair.viewer.accept_channel().await.unwrap();
            assert_eq!(kind, kd_session::core::ChannelKind::Video);
            let mut last_pts = None;
            let mut frames_at_reduced_rate = 0;
            loop {
                let Some(Payload::VideoFrame(frame)) = video.recv().await.unwrap().payload else {
                    panic!("expected video frame");
                };
                assert!(last_pts.is_none_or(|last| frame.pts_us > last));
                assert!(last_pts.is_some() || frame.codec() == Codec::H265);
                last_pts = Some(frame.pts_us);
                if automatic && frame.codec() == Codec::H264 {
                    assert!(frame.keyframe);
                    assert!(handle.stats().fps <= 20);
                    break;
                }
                assert_eq!(frame.codec(), Codec::H265);
                if !automatic && handle.stats().fps <= 20 {
                    frames_at_reduced_rate += 1;
                    if frames_at_reduced_rate == 6 {
                        break;
                    }
                }
            }
            pair.viewer.close(CloseReason::Normal).await.unwrap();
        };
        let (host, ()) = tokio::time::timeout(Duration::from_secs(10), async {
            tokio::join!(host.run(), peer)
        })
        .await
        .unwrap();
        host.unwrap();
    }
}

#[tokio::test]
async fn viewer_signals_auto_and_preserves_the_default_for_older_hosts() {
    use Codec::{H264, H265, Unspecified};

    for (remembered, select_auto, expected) in [
        (None, false, &[Unspecified][..]),
        (Some(H265), false, &[]),
        (Some(H264), true, &[Unspecified, H265]),
    ] {
        let encoders = Encoders {
            formats: &[CodecKind::H265, CodecKind::H264],
            ..Default::default()
        };
        let pair = authenticate(&encoders, remembered, true, true).await;
        let (viewer, handle, _) = ViewerSession::new(pair.viewer).unwrap();
        let exercise = async {
            if select_auto {
                assert_eq!(
                    handle.set_preferred_video_codec(None).await.unwrap(),
                    VideoCodecSwitchResult::Sent
                );
            }
            handle
                .request_quality(wire::QualityRequest::default())
                .await
                .unwrap();
        };
        let peer = async {
            let mut requests = Vec::new();
            loop {
                match pair.host.recv_control().await.unwrap().payload {
                    Some(Payload::VideoFeedback(feedback)) => {
                        requests.push(Codec::try_from(feedback.preferred_codec.unwrap()).unwrap());
                    }
                    Some(Payload::QualityRequest(_)) => break,
                    _ => {}
                }
            }
            assert_eq!(requests, expected);
            pair.host.close(CloseReason::Normal).await.unwrap();
        };
        let (viewer, (), ()) = tokio::time::timeout(Duration::from_secs(10), async {
            tokio::join!(
                viewer.with_preferred_video_codec(remembered).run(),
                exercise,
                peer
            )
        })
        .await
        .unwrap();
        assert_eq!(viewer.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    }
}

#[tokio::test]
async fn a_legacy_host_receives_no_codec_preference() {
    let encoders = Encoders {
        formats: &[CodecKind::Vp9, CodecKind::Vp8],
        ..Default::default()
    };
    let pair = authenticate(&encoders, None, false, true).await;
    let (viewer, handle, _) = ViewerSession::new(pair.viewer).unwrap();
    let exercise = async {
        assert!(!handle.supports_video_codec_switch());
        assert_eq!(handle.available_video_codecs(), [Codec::Vp9, Codec::Vp8]);
        assert_eq!(
            handle
                .set_preferred_video_codec(Some(Codec::Vp8))
                .await
                .unwrap(),
            VideoCodecSwitchResult::NextConnection
        );
        assert_eq!(handle.preferred_video_codec(), Some(Codec::Vp8));
        assert_eq!(
            handle.set_preferred_video_codec(None).await.unwrap(),
            VideoCodecSwitchResult::NextConnection
        );
        assert_eq!(handle.preferred_video_codec(), None);
        handle
            .request_quality(wire::QualityRequest::default())
            .await
            .unwrap();
    };
    let peer = async {
        loop {
            match pair.host.recv_control().await.unwrap().payload {
                Some(Payload::VideoFeedback(feedback)) => {
                    assert_eq!(feedback.preferred_codec, None)
                }
                Some(Payload::QualityRequest(_)) => break,
                _ => {}
            }
        }
        pair.host.close(CloseReason::Normal).await.unwrap();
    };
    let (viewer, (), ()) = tokio::time::timeout(Duration::from_secs(10), async {
        tokio::join!(viewer.run(), exercise, peer)
    })
    .await
    .unwrap();
    assert_eq!(viewer.unwrap(), SessionEnd::Closed(CloseReason::Normal));
}

#[tokio::test]
async fn host_ignores_unusable_or_unnegotiated_codec_preferences() {
    for (initial, preference, viewer_switch, refuse_vp9) in [
        (Codec::Vp9, Codec::H264, true, false),
        (Codec::Vp9, Codec::Vp8, false, false),
        (Codec::Vp8, Codec::Vp9, true, true),
    ] {
        let encoders = Encoders {
            formats: &[CodecKind::Vp9, CodecKind::Vp8],
            refuse_vp9,
            ..Default::default()
        };
        let pair = authenticate(&encoders, Some(initial), true, viewer_switch).await;
        let host = static_host(pair.host, encoders);
        let peer = async {
            let display_id = loop {
                if let Some(Payload::DisplayList(list)) =
                    pair.viewer.recv_control().await.unwrap().payload
                {
                    break list.displays[0].id;
                }
            };
            let sender = pair.viewer.control_sender();
            let send = |payload| {
                sender.send(wire::SessionMessage {
                    payload: Some(payload),
                })
            };
            send(Payload::SelectDisplay(wire::SelectDisplay { display_id }))
                .await
                .unwrap();
            let (kind, _keepalive, mut video) = pair.viewer.accept_channel().await.unwrap();
            assert_eq!(kind, kd_session::core::ChannelKind::Video);
            let Some(Payload::VideoFrame(first)) = video.recv().await.unwrap().payload else {
                panic!("expected video frame")
            };
            assert_eq!(first.codec(), initial);
            send(Payload::VideoFeedback(wire::VideoFeedback {
                preferred_codec: Some(preference as i32),
                ..Default::default()
            }))
            .await
            .unwrap();
            send(Payload::KeyframeRequest(wire::KeyframeRequest {
                display_id,
            }))
            .await
            .unwrap();
            let Some(Payload::VideoFrame(next)) = video.recv().await.unwrap().payload else {
                panic!("expected video frame")
            };
            assert_eq!(next.codec(), initial);
            assert!(next.keyframe);
            assert!(next.pts_us > first.pts_us);
            pair.viewer.close(CloseReason::Normal).await.unwrap();
        };
        let (host, ()) = tokio::time::timeout(Duration::from_secs(10), async {
            tokio::join!(host.run(), peer)
        })
        .await
        .unwrap();
        host.unwrap();
    }
}

#[cfg(feature = "recording")]
#[tokio::test]
async fn manual_switch_and_auto_refresh_an_idle_display_and_split_recording_at_keyframes() {
    use webm_iterable::{
        WebmIterator,
        matroska_spec::{MatroskaSpec as Tag, SimpleBlock},
    };

    let (host, viewer, handle, mut frames) = connect(
        Encoders {
            formats: &[CodecKind::Vp9, CodecKind::Vp8],
            ..Default::default()
        },
        None,
    )
    .await;
    let directory = tempfile::tempdir().unwrap();
    let mut events = handle.subscribe();
    let exercise = async {
        select_display(&handle).await;
        assert!(frames.recv().await.is_some());
        handle
            .start_recording(directory.path().join("session.capture"))
            .await
            .unwrap();
        for (part, codec) in [(1, Codec::Vp9), (2, Codec::Vp8), (3, Codec::Vp9)] {
            if part > 1 {
                let preference = (part == 2).then_some(Codec::Vp8);
                assert_eq!(
                    handle.set_preferred_video_codec(preference).await.unwrap(),
                    VideoCodecSwitchResult::Sent
                );
                assert_eq!(handle.preferred_video_codec(), preference);
            }
            let name = if part == 1 {
                "session.webm".to_owned()
            } else {
                format!("session-{part}.webm")
            };
            loop {
                if let SessionEvent::RecordingSegment(path) = events.recv().await.unwrap() {
                    assert_eq!(path, directory.path().join(&name));
                    break;
                }
            }
            assert!(frames.recv().await.is_some());
            assert_eq!(handle.stats().codec, Some(codec));
        }
        handle.stop_recording().unwrap();
        let paths = handle.recorded_paths();
        assert_eq!(paths.len(), 3);
        for (path, codec_id) in paths.into_iter().zip(["V_VP9", "V_VP8", "V_VP9"]) {
            let mut tags =
                WebmIterator::new(std::fs::File::open(path).unwrap(), &[]).map(Result::unwrap);
            assert!(
                tags.by_ref()
                    .any(|tag| matches!(tag, Tag::CodecID(id) if id == codec_id))
            );
            let first = tags.find(|tag| matches!(tag, Tag::SimpleBlock(_))).unwrap();
            assert!(SimpleBlock::try_from(&first).unwrap().keyframe);
        }
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(10), async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    host.unwrap();
    viewer.unwrap();
}
