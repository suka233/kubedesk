#![cfg(all(feature = "screen", not(any(target_os = "android", target_os = "ios"))))]

mod support;

use std::{
    cell::RefCell,
    collections::BTreeMap,
    rc::Rc,
    sync::{Arc, Mutex},
    time::Duration,
};

use async_trait::async_trait;
use kd_capture::{CaptureOptions, Capturer, DisplayInfo, FrameReceiver};
use kd_codec::{CodecKind, DecodedFrame, EncodedPacket, EncoderConfig, RawFrame, VideoEncoder};
use kd_proto::v1::{
    self as wire, CloseReason, Codec, DisplayStreamStatus, Permission, VirtualDisplayStatus,
    session_message::Payload,
};
use kd_session::{
    Error, HostSession, ViewerSession,
    core::ChannelKind,
    runtime::{
        EncoderFactory, HostHandle, HostResources, RemoteVirtualDisplay, SessionEnd, SessionEvent,
        VideoCodecSwitchResult, ViewerHandle, VirtualDisplayBackend, VirtualDisplayLease,
        advertise_multi_display, advertise_virtual_display, host_hello, viewer_hello,
    },
};
use kd_testkit::{MemoryOptions, pattern::PatternCapturer};
use support::encode_failure::EncodeFailures;
use support::{HostUi, ViewerUi, pair, policy, resources};
use tokio::sync::broadcast::error::TryRecvError;

const TIMEOUT: Duration = Duration::from_secs(10);

async fn connect(
    resources: HostResources,
    virtual_display: bool,
    input: bool,
) -> (HostSession, HostHandle, ViewerSession, ViewerHandle) {
    let host_ui = HostUi::default();
    let mut host = host_hello(&*resources.encoders);
    if resources.capturer.independent_display_capturer().is_some() {
        advertise_multi_display(&mut host);
    }
    if virtual_display {
        advertise_virtual_display(&mut host);
    }
    let pair = authenticate(host, input, &host_ui).await;
    let (host, host_handle) = HostSession::new(pair.host, resources, Box::new(host_ui)).unwrap();
    let (viewer, viewer_handle, _) = ViewerSession::new(pair.viewer).unwrap();
    (host, host_handle, viewer, viewer_handle)
}

async fn authenticate(host: wire::Hello, input: bool, host_ui: &HostUi) -> support::Pair {
    let mut pair = pair(MemoryOptions::default()).await;
    let viewer_ui = ViewerUi::default();
    let grants = if input {
        vec![Permission::View, Permission::Input]
    } else {
        vec![Permission::View]
    };
    let mut viewer = viewer_hello(&grants);
    viewer.capabilities.as_mut().unwrap().codecs = vec![Codec::Vp9 as i32, Codec::Vp8 as i32];
    let (host, viewer) = tokio::join!(
        pair.host.authenticate_host(host, policy(input), host_ui),
        pair.viewer
            .authenticate_viewer(viewer, &viewer_ui, &mut pair.viewer_cache),
    );
    host.unwrap();
    viewer.unwrap();
    pair
}

fn two_displays() -> HostResources {
    let mut host = resources(Arc::new(Mutex::new(Vec::new())), 320, 180);
    host.capturer = Box::new(PatternCapturer::default().with_second_display());
    host
}

#[tokio::test]
async fn a_concurrent_display_recovers_then_reports_persistent_encode_failure() {
    let faults = EncodeFailures::default();
    let mut resources = two_displays();
    resources.encoders = faults.wrap(resources.encoders);
    let (host, _, viewer, handle) = connect(resources, false, false).await;
    let mut events = handle.subscribe();
    let exercise = async {
        let list = handle.wait_displays().await.unwrap();
        let first = &list.displays[0];
        let second = list.displays[1].id;
        handle
            .subscribe_displays(vec![first.id, second])
            .await
            .unwrap();
        let mut affected = handle.frames_for_display(first.id);
        let mut sibling = handle.frames_for_display(second);
        let before = affected.recv().await.unwrap().pixels.pts;
        let sibling_before = sibling.recv().await.unwrap().pixels.pts;
        let size = (first.width, first.height);
        faults.timeout_next(size);
        assert!(faults.recovered_keyframe(&mut affected).await > before);
        assert_eq!(faults.counts(), (1, 1));

        faults.fail_every_frame(size);
        loop {
            if let SessionEvent::DisplayStreamFailed(failure) = events.recv().await.unwrap() {
                assert_eq!(faults.counts(), (4, 3));
                assert_eq!(failure.display_id, first.id);
                assert_eq!(failure.status(), DisplayStreamStatus::EncodeFailed);
                break;
            }
        }
        assert!(sibling.recv().await.unwrap().pixels.pts > sibling_before);
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(TIMEOUT, async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    host.unwrap();
    viewer.unwrap();
}

#[derive(Default)]
struct EncodingLog {
    created: RefCell<Vec<(CodecKind, u32, u32)>>,
    released: Arc<Mutex<Vec<u32>>>,
    corrupt_primary: bool,
    slow_primary: bool,
    rates: Arc<Mutex<Vec<(u32, u32)>>>,
}

struct Encoders(Rc<EncodingLog>);

impl EncoderFactory for Encoders {
    fn available(&self) -> &[CodecKind] {
        &[CodecKind::Vp9, CodecKind::Vp8]
    }

    fn create(
        &self,
        kind: CodecKind,
        config: EncoderConfig,
    ) -> kd_codec::Result<Box<dyn VideoEncoder>> {
        self.0
            .created
            .borrow_mut()
            .push((kind, config.width, config.bitrate_kbps));
        if self.0.corrupt_primary && config.width == 320 && kind == CodecKind::Vp9 {
            Ok(Box::new(Corrupt))
        } else {
            self.0
                .rates
                .lock()
                .unwrap()
                .push((config.width, config.framerate));
            Ok(Box::new(TrackedEncoder {
                width: config.width,
                slow: self.0.slow_primary && config.width == 320,
                rates: self.0.rates.clone(),
                released: self.0.released.clone(),
                encoder: kd_codec::create_encoder(kind, config)?,
            }))
        }
    }
}

struct TrackedEncoder {
    width: u32,
    slow: bool,
    rates: Arc<Mutex<Vec<(u32, u32)>>>,
    released: Arc<Mutex<Vec<u32>>>,
    encoder: Box<dyn VideoEncoder>,
}

impl VideoEncoder for TrackedEncoder {
    fn encode(
        &mut self,
        frame: &RawFrame<'_>,
        force: bool,
    ) -> kd_codec::Result<Vec<EncodedPacket>> {
        if self.slow {
            std::thread::sleep(Duration::from_millis(45));
        }
        self.encoder.encode(frame, force)
    }

    fn set_bitrate(&mut self, kbps: u32) -> kd_codec::Result<()> {
        self.encoder.set_bitrate(kbps)
    }

    fn set_framerate(&mut self, fps: u32) -> kd_codec::Result<()> {
        self.rates.lock().unwrap().push((self.width, fps));
        self.encoder.set_framerate(fps)
    }

    fn request_keyframe(&mut self) {
        self.encoder.request_keyframe();
    }
}

impl Drop for TrackedEncoder {
    fn drop(&mut self) {
        self.released.lock().unwrap().push(self.width);
    }
}

struct Corrupt;
impl VideoEncoder for Corrupt {
    fn encode(&mut self, frame: &RawFrame<'_>, _: bool) -> kd_codec::Result<Vec<EncodedPacket>> {
        Ok(vec![EncodedPacket {
            data: vec![255],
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

#[tokio::test]
async fn a_slow_encoder_lowers_only_its_own_stream_rate() {
    let mut resources = two_displays();
    let log = Rc::new(EncodingLog {
        slow_primary: true,
        ..Default::default()
    });
    resources.encoders = Box::new(Encoders(log.clone()));
    let (host, _, viewer, handle) = connect(resources, false, false).await;
    let exercise = async {
        let displays = handle.wait_displays().await.unwrap();
        handle
            .request_quality(wire::QualityRequest {
                preset: wire::QualityPreset::High.into(),
                automatic: true,
                ..Default::default()
            })
            .await
            .unwrap();
        handle
            .subscribe_displays(displays.displays.iter().map(|display| display.id).collect())
            .await
            .unwrap();
        let secondary = displays.displays[1].id;
        handle.frames_for_display(secondary).recv().await.unwrap();
        support::wait_for(|| {
            log.rates
                .lock()
                .unwrap()
                .iter()
                .any(|&(width, fps)| width == 320 && fps < 60)
        })
        .await;
        let rates = log.rates.lock().unwrap().clone();
        assert!(rates.contains(&(160, 60)), "{rates:?}");
        assert!(
            rates.iter().all(|&(width, fps)| width != 160 || fps == 60),
            "{rates:?}"
        );
        handle.close(CloseReason::Normal).await.unwrap();
    };
    tokio::time::timeout(TIMEOUT, async {
        let (host, viewer, ()) = tokio::join!(host.run(), viewer.run(), exercise);
        host.unwrap();
        viewer.unwrap();
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn streams_decode_independently_and_unsubscribing_does_not_restart_survivor() {
    let mut resources = two_displays();
    let log = Rc::new(EncodingLog::default());
    resources.encoders = Box::new(Encoders(log.clone()));
    let (host, _, viewer, handle) = connect(resources, false, false).await;
    let mut decoders = handle.video_decoder_resources();
    let exercise = async {
        assert!(handle.supports_multiple_displays());
        let list = handle.wait_displays().await.unwrap();
        assert_eq!(list.displays[1].x, 320);
        let first = list.displays[0].id;
        let second = list.displays[1].id;
        assert!(handle.subscribe_displays(vec![first; 5]).await.is_err());
        assert!(handle.subscribe_displays(vec![first, first]).await.is_err());
        handle
            .subscribe_displays(vec![first, second])
            .await
            .unwrap();
        let mut a = handle.frames_for_display(first);
        let mut b = handle.frames_for_display(second);
        let (a1, b1) = tokio::join!(a.recv(), b.recv());
        assert_eq!(
            (
                a1.as_ref().unwrap().display_id,
                a1.as_ref().unwrap().pixels.width
            ),
            (first, 320)
        );
        let b1 = b1.unwrap();
        assert_eq!((b1.display_id, b1.pixels.width), (second, 160));
        assert_eq!(
            *decoders.borrow(),
            BTreeMap::from([(first, 1), (second, 1)])
        );
        assert_eq!(
            &*log.created.borrow(),
            &[(CodecKind::Vp9, 320, 3200), (CodecKind::Vp9, 160, 800)]
        );
        handle.subscribe_displays(vec![second]).await.unwrap();
        assert!(a.latest().is_none());
        decoders
            .wait_for(|active| *active == BTreeMap::from([(second, 1)]))
            .await
            .unwrap();
        support::wait_for(|| *log.released.lock().unwrap() == [320]).await;
        assert!(b.recv().await.unwrap().pixels.pts > b1.pixels.pts);
        assert_eq!(log.created.borrow().len(), 2);
        let resumed_at = std::time::Instant::now();
        handle
            .subscribe_displays(vec![first, second])
            .await
            .unwrap();
        assert_eq!(a.recv().await.unwrap().display_id, first);
        eprintln!(
            "display resubscribed to first decoded frame: {:?}",
            resumed_at.elapsed()
        );
        assert_eq!(
            *decoders.borrow(),
            BTreeMap::from([(first, 1), (second, 1)])
        );
        assert_eq!(
            log.created
                .borrow()
                .iter()
                .filter(|(_, width, _)| *width == 160)
                .count(),
            1
        );
        handle.select_display(first).await.unwrap();
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(TIMEOUT, async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    assert_eq!(host.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    assert_eq!(viewer.unwrap(), SessionEnd::Closed(CloseReason::Normal));
}

#[tokio::test]
async fn a_rejected_codec_is_replaced_only_on_its_display() {
    let mut resources = two_displays();
    let log = Rc::new(EncodingLog {
        corrupt_primary: true,
        ..Default::default()
    });
    resources.encoders = Box::new(Encoders(log.clone()));
    let (host, _, viewer, handle) = connect(resources, false, false).await;
    let mut events = handle.subscribe();
    let exercise = async {
        let list = handle.wait_displays().await.unwrap();
        let first = list.displays[0].id;
        let second = list.displays[1].id;
        handle
            .subscribe_displays(vec![first, second])
            .await
            .unwrap();
        let mut a = handle.frames_for_display(first);
        let mut b = handle.frames_for_display(second);
        let b1 = b.recv().await.unwrap();
        loop {
            if let SessionEvent::DisplayCodecChanged { display_id, codec } =
                events.recv().await.unwrap()
            {
                assert_eq!((display_id, codec), (first, Codec::Vp8));
                break;
            }
        }
        assert_eq!(a.recv().await.unwrap().display_id, first);
        assert!(b.recv().await.unwrap().pixels.pts > b1.pixels.pts);
        let created = log
            .created
            .borrow()
            .iter()
            .map(|&(codec, width, _)| (codec, width))
            .collect::<Vec<_>>();
        assert_eq!(
            created,
            [
                (CodecKind::Vp9, 320),
                (CodecKind::Vp9, 160),
                (CodecKind::Vp8, 320)
            ]
        );
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(TIMEOUT, async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    host.unwrap();
    viewer.unwrap();
}

#[tokio::test]
async fn a_late_replacement_keyframe_recovers_a_display_once() {
    let mut hello = host_hello(&Encoders(Rc::default()));
    advertise_multi_display(&mut hello);
    let pair = authenticate(hello, false, &HostUi::default()).await;
    let host = pair.host;
    let (viewer, handle, _) = ViewerSession::new(pair.viewer).unwrap();
    assert!(handle.supports_multiple_displays());
    let mut events = handle.subscribe();
    let exercise = async {
        let (display_id, width, height) = (1, 2, 2);
        host.control_sender()
            .send(wire::SessionMessage {
                payload: Some(Payload::DisplayList(wire::DisplayList {
                    displays: vec![wire::Display {
                        id: display_id,
                        width,
                        height,
                        scale: 1.0,
                        primary: true,
                        ..Default::default()
                    }],
                    ..Default::default()
                })),
            })
            .await
            .unwrap();
        handle.wait_displays().await.unwrap();
        handle.subscribe_displays(vec![display_id]).await.unwrap();
        let mut frames = handle.frames_for_display(display_id);
        let (video, _receive) = host.open_channel(ChannelKind::Video).await.unwrap();
        let send_frame = |codec: Codec, pts_us, keyframe, data| {
            video.send(wire::SessionMessage {
                payload: Some(Payload::VideoFrame(wire::VideoFrame {
                    display_id,
                    codec: codec as i32,
                    pts_us,
                    keyframe,
                    width,
                    height,
                    data,
                    ..Default::default()
                })),
            })
        };
        send_frame(Codec::Vp9, 1, true, vec![255]).await.unwrap();
        loop {
            if let Some(Payload::VideoFeedback(feedback)) =
                host.recv_control().await.unwrap().payload
                && let Some(codec) = feedback.rejected_codec
            {
                assert_eq!(
                    (feedback.display_id, codec),
                    (display_id, Codec::Vp9 as i32)
                );
                break;
            }
        }
        // Withhold the replacement until the viewer reports the fallback timeout.
        loop {
            if let SessionEvent::DisplayStreamFailed(failure) = events.recv().await.unwrap() {
                assert_eq!(
                    (failure.display_id, failure.status()),
                    (display_id, DisplayStreamStatus::DecodeFailed)
                );
                break;
            }
        }
        assert!(frames.latest().is_none());

        let config = EncoderConfig {
            width,
            height,
            ..Default::default()
        };
        let mut encoder = kd_codec::create_encoder(CodecKind::Vp8, config).unwrap();
        for (pts, keyframe) in [(20_000, true), (40_000, false), (60_000, true)] {
            let pixels = DecodedFrame::new(width, height, pts).unwrap();
            let packet = encoder
                .encode(&pixels.as_raw(), keyframe)
                .unwrap()
                .remove(0);
            assert_eq!(packet.keyframe, keyframe);
            send_frame(Codec::Vp8, pts as u64, packet.keyframe, packet.data)
                .await
                .unwrap();
            let frame = frames.recv().await.unwrap();
            assert_eq!((frame.display_id, frame.pixels.pts), (display_id, pts));
            if pts == 20_000 {
                loop {
                    if let SessionEvent::DisplayStreamRecovered {
                        display_id: recovered,
                    } = events.recv().await.unwrap()
                    {
                        assert_eq!(recovered, display_id);
                        break;
                    }
                }
            }
        }
        loop {
            match events.try_recv() {
                Ok(SessionEvent::DisplayStreamRecovered { .. }) => panic!("duplicate recovery"),
                Ok(_) => {}
                Err(TryRecvError::Empty) => break,
                Err(error) => panic!("could not read session events: {error}"),
            }
        }
        host.close(CloseReason::Normal).await.unwrap();
    };
    let (viewer, ()) =
        tokio::time::timeout(TIMEOUT, async { tokio::join!(viewer.run(), exercise) })
            .await
            .unwrap();
    assert_eq!(viewer.unwrap(), SessionEnd::Closed(CloseReason::Normal));
}

#[tokio::test]
async fn a_manual_preference_switches_both_displays_and_applies_to_later_subscriptions() {
    let (host, _, viewer, handle) = connect(two_displays(), false, false).await;
    let mut events = handle.subscribe();
    let decoders = handle.video_decoder_resources();
    let exercise = async {
        let list = handle.wait_displays().await.unwrap();
        let first = list.displays[0].id;
        let second = list.displays[1].id;
        handle
            .subscribe_displays(vec![first, second])
            .await
            .unwrap();
        let mut a = handle.frames_for_display(first);
        let mut b = handle.frames_for_display(second);
        let (a1, b1) = tokio::join!(a.recv(), b.recv());
        let (a1, b1) = (a1.unwrap(), b1.unwrap());
        assert_eq!(
            *decoders.borrow(),
            BTreeMap::from([(first, 1), (second, 1)])
        );

        assert_eq!(
            handle
                .set_preferred_video_codec(Some(Codec::Vp8))
                .await
                .unwrap(),
            VideoCodecSwitchResult::Sent
        );
        let mut switched = Vec::new();
        while switched.len() < 2 {
            if let SessionEvent::DisplayCodecChanged { display_id, codec } =
                events.recv().await.unwrap()
            {
                assert_eq!(codec, Codec::Vp8);
                switched.push(display_id);
            }
        }
        switched.sort_unstable();
        assert_eq!(switched, [first, second]);
        let (a2, b2) = tokio::join!(a.recv(), b.recv());
        assert!(a2.unwrap().pixels.pts > a1.pixels.pts);
        assert!(b2.unwrap().pixels.pts > b1.pixels.pts);
        assert_eq!(
            *decoders.borrow(),
            BTreeMap::from([(first, 1), (second, 1)])
        );

        handle.subscribe_displays(vec![first]).await.unwrap();
        assert_eq!(
            handle.set_preferred_video_codec(None).await.unwrap(),
            VideoCodecSwitchResult::Sent
        );
        handle
            .subscribe_displays(vec![first, second])
            .await
            .unwrap();
        let mut switched = Vec::new();
        while switched.len() < 2 {
            if let SessionEvent::DisplayCodecChanged { display_id, codec } =
                events.recv().await.unwrap()
            {
                assert_eq!(codec, Codec::Vp9);
                switched.push(display_id);
            }
        }
        switched.sort_unstable();
        assert_eq!(switched, [first, second]);
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(TIMEOUT, async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    host.unwrap();
    viewer.unwrap();
}

#[derive(Default)]
struct VirtualState {
    status: Option<VirtualDisplayStatus>,
    effective_size: Option<(u32, u32)>,
    hide_secondary: bool,
    next: u64,
    active: BTreeMap<String, DisplayInfo>,
    events: Vec<Option<RemoteVirtualDisplay>>,
}

struct TestVirtualDisplay(Rc<RefCell<VirtualState>>, String);
impl VirtualDisplayLease for TestVirtualDisplay {
    fn native_id(&self) -> &str {
        &self.1
    }
}
impl Drop for TestVirtualDisplay {
    fn drop(&mut self) {
        self.0.borrow_mut().active.remove(&self.1);
    }
}

struct TestVirtualBackend(Rc<RefCell<VirtualState>>);
#[async_trait(?Send)]
impl VirtualDisplayBackend for TestVirtualBackend {
    fn availability(&self) -> VirtualDisplayStatus {
        self.0
            .borrow()
            .status
            .unwrap_or(VirtualDisplayStatus::Success)
    }
    async fn create(
        &self,
        width: u32,
        height: u32,
    ) -> Result<Box<dyn VirtualDisplayLease>, VirtualDisplayStatus> {
        let mut state = self.0.borrow_mut();
        if state.active.len() >= 2 {
            return Err(VirtualDisplayStatus::HostLimit);
        }
        state.next += 1;
        let id = format!("virtual-{}", state.next);
        let (width, height) = state.effective_size.take().unwrap_or((width, height));
        let mut display = PatternCapturer::new(width, height)
            .unwrap()
            .displays()
            .unwrap()
            .remove(0);
        display.id.clone_from(&id);
        display.name = "Test virtual display".into();
        display.position_pixels.x = 480;
        display.position_points.x = 480.0;
        display.is_primary = false;
        display.is_virtual = true;
        state.active.insert(id.clone(), display);
        Ok(Box::new(TestVirtualDisplay(self.0.clone(), id)))
    }
    fn changed(&self, display: Option<RemoteVirtualDisplay>) {
        self.0.borrow_mut().events.push(display);
    }
}

struct TestDisplays {
    state: Rc<RefCell<VirtualState>>,
    physical: PatternCapturer,
    virtual_capture: Option<PatternCapturer>,
    reject_second: bool,
}
impl Capturer for TestDisplays {
    fn displays(&self) -> kd_capture::Result<Vec<DisplayInfo>> {
        let mut displays = self.physical.displays()?;
        if self.state.borrow().hide_secondary {
            displays.truncate(1);
        }
        displays.extend(self.state.borrow().active.values().cloned());
        Ok(displays)
    }
    fn independent_display_capturer(&self) -> Option<Box<dyn Capturer>> {
        Some(Box::new(Self {
            state: self.state.clone(),
            physical: PatternCapturer::default().with_second_display(),
            virtual_capture: None,
            reject_second: self.reject_second,
        }))
    }
    fn start(&mut self, id: &str, options: CaptureOptions) -> kd_capture::Result<FrameReceiver> {
        if self.reject_second && id == self.physical.displays()?[1].id {
            return Err(kd_capture::CaptureError::PermissionDenied);
        }
        if let Some(display) = self.state.borrow().active.get(id) {
            let mut source = PatternCapturer::new(display.width, display.height)?;
            let native_id = source.displays()?.remove(0).id;
            let frames = source.start(&native_id, options)?;
            self.virtual_capture = Some(source);
            return Ok(frames);
        }
        self.physical.start(id, options)
    }
    fn stop(&mut self) -> kd_capture::Result<()> {
        self.virtual_capture.take();
        self.physical.stop()
    }
}

#[tokio::test]
async fn hot_unplug_prunes_one_subscription_and_preserves_the_remaining_stream() {
    let state = Rc::new(RefCell::new(VirtualState::default()));
    let (host, _, viewer, handle) =
        connect(test_displays(state.clone(), false), false, false).await;
    let mut events = handle.subscribe();
    let exercise = async {
        let list = handle.wait_displays().await.unwrap();
        let first = list.displays[0].id;
        let second = list.displays[1].id;
        handle
            .subscribe_displays(vec![first, second])
            .await
            .unwrap();
        let mut a = handle.frames_for_display(first);
        let mut b = handle.frames_for_display(second);
        let (first_frame, _) = tokio::join!(a.recv(), b.recv());
        state.borrow_mut().hide_secondary = true;
        loop {
            if matches!(events.recv().await.unwrap(), SessionEvent::Displays(list) if list.displays.len() == 1)
            {
                break;
            }
        }
        assert_eq!(handle.subscribed_displays(), [first]);
        assert!(b.latest().is_none());
        assert!(a.recv().await.unwrap().pixels.pts > first_frame.unwrap().pixels.pts);
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(TIMEOUT, async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    host.unwrap();
    viewer.unwrap();
}

fn test_displays(state: Rc<RefCell<VirtualState>>, reject_second: bool) -> HostResources {
    let mut resources = two_displays();
    resources.capturer = Box::new(TestDisplays {
        state,
        physical: PatternCapturer::default().with_second_display(),
        virtual_capture: None,
        reject_second,
    });
    resources
}

#[tokio::test]
async fn a_capture_failure_preserves_the_other_display() {
    let (host, _, viewer, handle) = connect(test_displays(Rc::default(), true), false, false).await;
    let mut events = handle.subscribe();
    let exercise = async {
        let list = handle.wait_displays().await.unwrap();
        let a = list.displays[0].id;
        let b = list.displays[1].id;
        handle.subscribe_displays(vec![a, b]).await.unwrap();
        loop {
            if let SessionEvent::DisplayStreamFailed(failure) = events.recv().await.unwrap() {
                assert_eq!(
                    (failure.display_id, failure.status()),
                    (b, DisplayStreamStatus::CaptureFailed)
                );
                break;
            }
        }
        assert_eq!(
            handle
                .frames_for_display(a)
                .recv()
                .await
                .unwrap()
                .display_id,
            a
        );
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(TIMEOUT, async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    host.unwrap();
    viewer.unwrap();
}

#[tokio::test]
async fn an_added_virtual_display_reports_and_captures_its_effective_size() {
    let state = Rc::new(RefCell::new(VirtualState {
        effective_size: Some((512, 384)),
        ..Default::default()
    }));
    let (host, _, viewer, handle) = connect(test_displays(state.clone(), false), true, true).await;
    let host = host.with_virtual_displays(Box::new(TestVirtualBackend(state.clone())));
    let exercise = async {
        let primary = handle.wait_displays().await.unwrap().displays[0].id;
        handle.select_display(primary).await.unwrap();
        let mut primary_frames = handle.frames_for_display(primary);
        assert!(primary_frames.recv().await.is_some());
        let id = handle.add_virtual_display(640, 480).await.unwrap();
        let list = handle.wait_displays().await.unwrap();
        let display = list
            .displays
            .iter()
            .find(|display| display.id == id)
            .unwrap();
        assert_eq!(
            (display.width, display.height, display.scale),
            (512, 384, 1.0)
        );
        assert_eq!(
            state.borrow().events.last(),
            Some(&Some(RemoteVirtualDisplay {
                id,
                width: 512,
                height: 384
            }))
        );
        handle.select_display(id).await.unwrap();
        let frame = handle.frames_for_display(id).recv().await.unwrap();
        assert_eq!(
            (frame.display_id, frame.pixels.width, frame.pixels.height),
            (id, 512, 384)
        );
        handle.remove_virtual_display(id).await.unwrap();
        assert_eq!(handle.subscribed_displays(), [primary]);
        assert!(primary_frames.recv().await.is_some());
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(TIMEOUT, async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    host.unwrap();
    viewer.unwrap();
    assert!(state.borrow().active.is_empty());
}

#[tokio::test]
async fn virtual_displays_enforce_policy_limits_and_ownership_and_are_released() {
    use VirtualDisplayStatus::{
        Disabled, HostLimit, InvalidSize, NotFound, PermissionDenied, SessionLimit, Unsupported,
    };
    let state = Rc::new(RefCell::new(VirtualState {
        status: Some(Disabled),
        ..Default::default()
    }));
    let (a, ha, va, ca) = connect(test_displays(state.clone(), false), true, true).await;
    let (b, _, vb, cb) = connect(test_displays(state.clone(), false), true, true).await;
    let (c, _, vc, cc) = connect(test_displays(state.clone(), false), true, true).await;
    let (denied, _, vd, cd) = connect(test_displays(state.clone(), false), true, false).await;
    let backend = || Box::new(TestVirtualBackend(state.clone()));
    let failure = |result: Result<u64, Error>, expected| {
        assert!(
            matches!(result, Err(Error::VirtualDisplay(status)) if status == expected),
            "{result:?}"
        );
    };
    let exercise = async {
        ca.wait_displays().await.unwrap();
        assert_eq!(ca.virtual_display_status(), Disabled);
        failure(ca.add_virtual_display(640, 480).await, Disabled);
        state.borrow_mut().status = Some(Unsupported);
        failure(ca.add_virtual_display(640, 480).await, Unsupported);
        failure(cd.add_virtual_display(640, 480).await, PermissionDenied);
        state.borrow_mut().status = None;
        failure(ca.add_virtual_display(0, 480).await, InvalidSize);
        let a = ca.add_virtual_display(640, 480).await.unwrap();
        let list = ca.wait_displays().await.unwrap();
        assert!(list.displays.iter().any(|display| display.id == a
            && display.is_virtual
            && (display.width, display.height, display.x) == (640, 480, 480)));
        ca.subscribe_displays(vec![list.displays[0].id, a])
            .await
            .unwrap();
        let frame = ca.frames_for_display(a).recv().await.unwrap();
        assert_eq!(
            (frame.display_id, frame.pixels.width, frame.pixels.height),
            (a, 640, 480)
        );
        failure(ca.add_virtual_display(640, 480).await, SessionLimit);
        let b = cb.add_virtual_display(800, 600).await.unwrap();
        failure(cc.add_virtual_display(640, 480).await, HostLimit);
        assert!(matches!(
            cc.remove_virtual_display(b).await,
            Err(Error::VirtualDisplay(NotFound))
        ));
        ha.remove_virtual_display(a).await.unwrap();
        while ca
            .wait_displays()
            .await
            .unwrap()
            .displays
            .iter()
            .any(|display| display.id == a)
        {
            tokio::time::sleep(Duration::from_millis(1)).await;
        }
        let c = cc.add_virtual_display(640, 480).await.unwrap();
        cc.remove_virtual_display(c).await.unwrap();
        assert_eq!(state.borrow().active.len(), 1);
        for handle in [ca, cb, cc, cd] {
            handle.close(CloseReason::Normal).await.unwrap();
        }
    };
    let (a, b, c, denied, va, vb, vc, vd, ()) = tokio::time::timeout(TIMEOUT, async {
        tokio::join!(
            a.with_virtual_displays(backend()).run(),
            b.with_virtual_displays(backend()).run(),
            c.with_virtual_displays(backend()).run(),
            denied.with_virtual_displays(backend()).run(),
            va.run(),
            vb.run(),
            vc.run(),
            vd.run(),
            exercise,
        )
    })
    .await
    .unwrap();
    for result in [a, b, c, denied, va, vb, vc, vd] {
        result.unwrap();
    }
    let state = state.borrow();
    assert!(state.active.is_empty());
    assert_eq!(
        state.events.iter().filter(|event| event.is_some()).count(),
        3
    );
    assert_eq!(
        state.events.iter().filter(|event| event.is_none()).count(),
        3
    );
}

#[tokio::test]
async fn an_unannounced_disconnect_releases_the_virtual_display() {
    let state = Rc::new(RefCell::new(VirtualState::default()));
    let (host, _, viewer, handle) = connect(test_displays(state.clone(), false), true, true).await;
    let host = host.with_virtual_displays(Box::new(TestVirtualBackend(state.clone())));
    let disconnect = async {
        tokio::select! {
            result = viewer.run() => panic!("viewer ended before it could disconnect: {result:?}"),
            result = handle.add_virtual_display(640, 480) => {
                assert!(result.is_ok());
                assert_eq!(state.borrow().active.len(), 1);
            }
        }
    };
    let (result, ()) =
        tokio::time::timeout(TIMEOUT, async { tokio::join!(host.run(), disconnect) })
            .await
            .unwrap();
    assert!(matches!(result.unwrap(), SessionEnd::Disconnected(_)));
    assert!(state.borrow().active.is_empty());
    assert_eq!(state.borrow().events.last(), Some(&None));
}
