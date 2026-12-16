use std::time::{Duration, Instant};

use futures::future::{BoxFuture, LocalBoxFuture};
use kd_capture::Frame;
use kd_codec::{EncodeStageTiming, EncodedPacket, VideoEncoder};
use kd_proto::v1::{VideoEncodeStages, VideoFrameTiming};

use super::super::{
    DesktopEncoder, DesktopFrame, capture_frame, codec_worker::SessionCodec, diagnostics::Timing,
    secure::PopupVideoTiming, video_timing::clock_us,
};
use super::CONGESTION_INTERVAL;
use crate::{Error, Result};

type Reply<T> = BoxFuture<'static, kd_codec::Result<T>>;
type Packets = (Vec<EncodedPacket>, Option<EncodeStageTiming>);
pub(super) type EncoderRebuild = LocalBoxFuture<'static, Result<CaptureEncoder>>;

enum EncoderWork {
    Frame {
        started: Instant,
        reply: Reply<(Duration, bool, Result<EncodedFrame>)>,
    },
    Rate(Reply<kd_codec::Result<()>>),
}

pub(super) enum VideoEvent {
    AppViewCaptureDelayed,
    Captured(Option<(VideoInput, bool)>),
    Encoded(Result<EncodedFrame>),
    Rate(kd_codec::Result<()>),
    EncoderRebuilt(Result<CaptureEncoder>),
}

pub(super) struct EncodedFrame {
    pub(super) generation: u64,
    pub(super) layout_generation: u64,
    pub(super) pts: i64,
    pub(super) timestamp: Instant,
    pub(super) packets: Vec<EncodedPacket>,
    pub(super) popup: Option<PopupVideoTiming>,
    pub(super) timing: Option<VideoFrameTiming>,
    pub(super) completed: Instant,
}

#[derive(Clone)]
pub(super) enum VideoInput {
    Local(Frame),
    Desktop(DesktopFrame),
}

impl VideoInput {
    pub(super) fn dimensions(&self) -> (u32, u32) {
        match self {
            Self::Local(frame) => (frame.width, frame.height),
            Self::Desktop(frame) => frame.dimensions,
        }
    }

    pub(super) fn timestamp(&self) -> Instant {
        match self {
            Self::Local(frame) => frame.timestamp,
            Self::Desktop(frame) => frame.timestamp,
        }
    }

    pub(super) fn local(&self) -> Option<&Frame> {
        match self {
            Self::Local(frame) => Some(frame),
            Self::Desktop(_) => None,
        }
    }

    pub(super) fn refresh(&mut self, now: Instant) {
        match self {
            Self::Local(frame) => frame.timestamp = now,
            Self::Desktop(frame) => {
                frame.timestamp = now;
                frame.timing = None;
            }
        }
    }
}

pub(super) enum Encoder {
    Local(Box<dyn VideoEncoder>),
    Desktop(Box<dyn DesktopEncoder>),
}

impl Encoder {
    fn control(&mut self) -> &mut dyn VideoEncoder {
        match self {
            Self::Local(encoder) => &mut **encoder,
            Self::Desktop(encoder) => &mut **encoder,
        }
    }
}

pub(super) struct CaptureEncoder {
    codec: Option<SessionCodec<Encoder>>,
    pending: Option<EncoderWork>,
    next_rate: Option<(u32, u32)>,
    rate: (u32, u32),
    load: EncodeLoad,
    accepts_native: bool,
    desktop_id: Option<u64>,
    #[cfg(windows)]
    pub(super) native_rejected: bool,
    #[cfg(target_os = "macos")]
    game_mode: bool,
}

impl CaptureEncoder {
    pub(super) fn new(
        codec: SessionCodec<Encoder>,
        rate: (u32, u32),
        accepts_native: bool,
        desktop_id: Option<u64>,
    ) -> Self {
        Self {
            codec: Some(codec),
            pending: None,
            next_rate: None,
            rate,
            load: EncodeLoad::default(),
            accepts_native,
            desktop_id,
            #[cfg(windows)]
            native_rejected: false,
            #[cfg(target_os = "macos")]
            game_mode: false,
        }
    }

    pub(super) fn accepts_native(&self) -> bool {
        self.accepts_native
    }

    pub(super) fn desktop_id(&self) -> Option<u64> {
        self.desktop_id
    }

    pub(super) fn stop(&mut self) {
        self.codec = None;
        self.pending = None;
        self.load = EncodeLoad::default();
    }

    #[cfg(windows)]
    pub(super) fn disable_native(&mut self) {
        self.accepts_native = false;
    }

    pub(super) fn set_rate(&mut self, bitrate_kbps: u32, fps: u32) {
        let rate = (bitrate_kbps, fps);
        self.next_rate = (rate != self.rate).then_some(rate);
    }

    pub(super) fn encode(
        &mut self,
        frame: VideoInput,
        pts: i64,
        force: bool,
        generation: u64,
        boost: bool,
        (popup_sample, measurement, layout_generation): (
            Option<Instant>,
            Option<(Instant, VideoFrameTiming)>,
            u64,
        ),
    ) {
        debug_assert!(self.pending.is_none());
        let queued = Instant::now();
        let bitrate = self.rate.0;
        let mut accepts_native = self.accepts_native;
        let codec = self.codec.as_mut().expect("active capture encoder");
        let reply = codec.submit("encode video", move |encoder| {
            let started = Instant::now();
            let mut desktop_timing = None;
            let result = (|| -> Result<_> {
                if force {
                    encoder.control().request_keyframe();
                }
                let boosted = boost.then(|| bitrate.saturating_mul(3).clamp(8_000, 100_000));
                if let Some(boosted) = boosted {
                    encoder.control().set_bitrate(boosted)?;
                }
                let result = match (&mut *encoder, &frame) {
                    (Encoder::Local(encoder), VideoInput::Local(frame)) => encode_capture_frame(
                        &mut **encoder,
                        frame,
                        pts,
                        force,
                        measurement.is_some(),
                        &mut accepts_native,
                    ),
                    (Encoder::Desktop(encoder), VideoInput::Desktop(frame)) => encoder
                        .encode_display(frame, pts, force, measurement.is_some())
                        .map(|output| {
                            desktop_timing = Some((output.elapsed, output.capture_to_encode));
                            (output.packets, output.stages)
                        })
                        .map_err(Error::from),
                    _ => unreachable!("capture and encoder must use the same desktop"),
                };
                if boosted.is_some() {
                    encoder.control().set_bitrate(bitrate)?;
                }
                result
            })();
            let returned = Instant::now();
            let (encode_started, completed) =
                if let Some((elapsed, capture_to_encode)) = desktop_timing {
                    let latest_start = returned.checked_sub(elapsed).unwrap_or(started);
                    let encode_started = match (&frame, capture_to_encode) {
                        (VideoInput::Desktop(frame), Some(queue)) => frame
                            .timing
                            .and_then(|(ready, _, _)| ready.checked_add(queue))
                            .unwrap_or(latest_start)
                            .min(latest_start),
                        _ => latest_start,
                    };
                    let completed = encode_started
                        .checked_add(elapsed)
                        .unwrap_or(returned)
                        .min(returned);
                    (encode_started, completed)
                } else {
                    (started, returned)
                };
            let encoded = result.map(|(packets, stages)| EncodedFrame {
                generation,
                layout_generation,
                pts,
                timestamp: frame.timestamp(),
                packets,
                popup: popup_sample.map(|sample| PopupVideoTiming {
                    sample,
                    encode_queued: queued,
                    encode_started: started,
                    encoded: completed,
                }),
                timing: measurement.map(|(origin, mut timing)| {
                    timing.encode_started_us =
                        clock_us(origin, encode_started).max(timing.capture_ready_us);
                    timing.encode_stages = stages.map(|stages| {
                        let color_conversion_us = stages.color_conversion.as_micros() as u64;
                        let input_sample_us = stages.input_sample.as_micros() as u64;
                        let codec_processing_us = stages.codec_processing.as_micros() as u64;
                        let total =
                            clock_us(origin, completed).saturating_sub(timing.encode_started_us);
                        VideoEncodeStages {
                            color_conversion_us,
                            input_sample_us,
                            codec_processing_us,
                            other_us: total.saturating_sub(
                                color_conversion_us + input_sample_us + codec_processing_us,
                            ),
                        }
                    });
                    timing
                }),
                completed,
            });
            (returned.duration_since(started), accepts_native, encoded)
        });
        self.pending = Some(EncoderWork::Frame {
            started: queued,
            reply,
        });
    }

    pub(super) async fn next_work(
        &mut self,
        timing: &Timing,
        #[cfg(target_os = "macos")] game_mode: bool,
    ) -> Option<VideoEvent> {
        #[cfg(target_os = "macos")]
        let profile_changed = game_mode != self.game_mode;
        #[cfg(not(target_os = "macos"))]
        let profile_changed = false;
        // While an encoder is busy, retain only the most recent requested rate.
        if self.pending.is_none() && (self.next_rate.is_some() || profile_changed) {
            let (bitrate, fps) = self.next_rate.take().unwrap_or(self.rate);
            let (previous_bitrate, previous_fps) =
                std::mem::replace(&mut self.rate, (bitrate, fps));
            #[cfg(target_os = "macos")]
            {
                self.game_mode = game_mode;
            }
            let reply = self
                .codec
                .as_mut()?
                .submit("update video encoder rate", move |encoder| {
                    if bitrate != previous_bitrate {
                        encoder.control().set_bitrate(bitrate)?;
                    }
                    if fps != previous_fps {
                        encoder.control().set_framerate(fps)?;
                    }
                    #[cfg(target_os = "macos")]
                    if profile_changed {
                        encoder.control().set_game_mode(game_mode)?;
                    }
                    Ok(())
                });
            self.pending = Some(EncoderWork::Rate(reply));
        }
        let event = match self.pending.as_mut()? {
            EncoderWork::Rate(reply) => VideoEvent::Rate(reply.await.and_then(|result| result)),
            EncoderWork::Frame { started, reply } => {
                let result = match reply.await {
                    Ok((elapsed, accepts_native, result)) => {
                        timing.record(elapsed);
                        if self.accepts_native && !accepts_native {
                            #[cfg(not(windows))]
                            tracing::warn!(
                                "encoder rejected native input; using CPU capture frames"
                            );
                            #[cfg(windows)]
                            {
                                self.native_rejected = true;
                            }
                            self.accepts_native = false;
                        }
                        if result.is_ok() {
                            self.load.observe(*started, Instant::now(), elapsed);
                        }
                        result
                    }
                    Err(error) => {
                        timing.record(started.elapsed());
                        Err(Error::from(error))
                    }
                };
                VideoEvent::Encoded(result)
            }
        };
        self.pending = None;
        Some(event)
    }

    pub(super) fn sustained_time(&self, now: Instant) -> Duration {
        // An in-flight frame can keep existing evidence fresh, but contributes
        // only after it finishes. A single long frame cannot trigger a cut.
        self.load
            .sustained_time(self.encode_started().unwrap_or(now))
    }

    pub(super) fn pending_encode_time(&self, now: Instant) -> Duration {
        self.encode_started()
            .map_or(Duration::ZERO, |start| now.saturating_duration_since(start))
    }

    fn encode_started(&self) -> Option<Instant> {
        match self.pending {
            Some(EncoderWork::Frame { started, .. }) => Some(started),
            _ => None,
        }
    }
}

pub(super) fn configured_rate(bitrate_bps: u64, fps: u32, fixed_fps: Option<u32>) -> (u32, u32) {
    let Some(configured_fps) = fixed_fps else {
        return ((bitrate_bps / 1_000).max(1) as u32, fps);
    };
    // Keep the requested bits per submitted frame when the MFT uses a fixed
    // nominal frame rate and the session paces input at a lower rate.
    let bitrate_bps = bitrate_bps * u64::from(configured_fps) / u64::from(fps);
    (
        (bitrate_bps / 1_000).clamp(1, 100_000) as u32,
        configured_fps,
    )
}

/// Encodes a capture frame, withdrawing native demand if the codec rejects it.
pub fn encode_capture_frame(
    encoder: &mut dyn VideoEncoder,
    frame: &Frame,
    pts: i64,
    force: bool,
    measured: bool,
    accepts_native: &mut bool,
) -> Result<Packets> {
    #[cfg(all(
        feature = "screen",
        feature = "codec-platform",
        any(target_os = "macos", target_os = "windows")
    ))]
    if let Some(surface) = &frame.native
        && let Some(result) = try_encode_native(accepts_native, || {
            use kd_capture::{NativeFrame, PixelFormat};
            use kd_codec::{NativeFrame as NativeInput, NativeSurface};

            let mut encode = |surface: NativeSurface<'_>| {
                let input = NativeInput {
                    surface,
                    width: frame.width,
                    height: frame.height,
                    format: match frame.format {
                        PixelFormat::Bgra => kd_codec::PixelFormat::Bgra,
                        PixelFormat::Nv12 => kd_codec::PixelFormat::Nv12,
                        PixelFormat::I420 => kd_codec::PixelFormat::I420,
                    },
                    pts,
                };
                encoder.encode_native(&input, force)
            };
            match surface {
                #[cfg(target_os = "macos")]
                NativeFrame::Macos(buffer) => {
                    buffer.with_pixel_buffer(|inner| encode(NativeSurface::Macos(inner)))
                }
                #[cfg(target_os = "windows")]
                NativeFrame::D3d11(texture) => encode(NativeSurface::D3d11(texture)),
            }
        })
    {
        return Ok(result?);
    }
    #[cfg(not(all(
        feature = "screen",
        feature = "codec-platform",
        any(target_os = "macos", target_os = "windows")
    )))]
    let _ = accepts_native;
    if frame.is_native_only() {
        return Ok((Vec::new(), None));
    }
    let raw = capture_frame(frame, pts)?;
    Ok(if measured {
        encoder.encode_timed(&raw, force)?
    } else {
        (encoder.encode(&raw, force)?, None)
    })
}

#[cfg(any(
    test,
    all(
        feature = "screen",
        feature = "codec-platform",
        any(target_os = "macos", target_os = "windows")
    )
))]
fn try_encode_native(
    accepts_native: &mut bool,
    encode: impl FnOnce() -> kd_codec::Result<Packets>,
) -> Option<kd_codec::Result<Packets>> {
    if !*accepts_native {
        return None;
    }
    match encode() {
        Err(kd_codec::Error::UnsupportedNativeFrame) => {
            *accepts_native = false;
            None
        }
        result => Some(result),
    }
}

#[derive(Default)]
struct EncodeLoad {
    recent: [Duration; 3],
    last_completion: Option<Instant>,
}

impl EncodeLoad {
    fn observe(&mut self, started: Instant, completed: Instant, elapsed: Duration) {
        if !self.is_recent(started) {
            self.recent = [Duration::ZERO; 3];
        }
        self.recent.rotate_right(1);
        self.recent[0] = elapsed;
        self.last_completion = Some(completed);
    }

    fn sustained_time(&self, reference: Instant) -> Duration {
        if self.is_recent(reference) {
            self.recent.into_iter().min().expect("three samples")
        } else {
            Duration::ZERO
        }
    }

    fn is_recent(&self, reference: Instant) -> bool {
        self.last_completion
            .is_some_and(|last| reference.saturating_duration_since(last) <= CONGESTION_INTERVAL)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc;

    use crate::runtime::DesktopEncode;

    #[test]
    fn adaptive_game_rate_keeps_the_nominal_mft_framerate() {
        assert_eq!(configured_rate(30_000_000, 120, Some(120)), (30_000, 120));
        assert_eq!(configured_rate(30_000_000, 60, Some(120)), (60_000, 120));
        assert_eq!(configured_rate(75_000_000, 60, Some(120)), (100_000, 120));
        assert_eq!(configured_rate(30_000_000, 60, None), (30_000, 60));
    }

    struct RateProbe(mpsc::Sender<(&'static str, u32)>);

    impl VideoEncoder for RateProbe {
        fn encode(
            &mut self,
            _: &kd_codec::RawFrame<'_>,
            _: bool,
        ) -> kd_codec::Result<Vec<EncodedPacket>> {
            unreachable!("rate changes do not encode frames")
        }

        fn set_bitrate(&mut self, bitrate: u32) -> kd_codec::Result<()> {
            self.0.send(("bitrate", bitrate)).unwrap();
            Ok(())
        }

        fn set_framerate(&mut self, fps: u32) -> kd_codec::Result<()> {
            self.0.send(("framerate", fps)).unwrap();
            Ok(())
        }

        fn request_keyframe(&mut self) {}
    }

    impl DesktopEncoder for RateProbe {
        fn id(&self) -> u64 {
            1
        }

        fn encode_display(
            &mut self,
            _: &DesktopFrame,
            _: i64,
            _: bool,
            _: bool,
        ) -> kd_codec::Result<DesktopEncode> {
            unreachable!("rate changes do not encode frames")
        }
    }

    #[tokio::test]
    async fn fixed_framerate_only_changes_bitrate_for_local_and_desktop_encoders() {
        let timing = Timing::default();
        for desktop_id in [None, Some(1)] {
            let (changes, observed) = mpsc::channel();
            let probe = Box::new(RateProbe(changes));
            let encoder = match desktop_id {
                Some(_) => Encoder::Desktop(probe),
                None => Encoder::Local(probe),
            };
            let mut encoder = CaptureEncoder::new(
                SessionCodec::Inline(encoder),
                (30_000, 120),
                false,
                desktop_id,
            );

            let (bitrate, fps) = configured_rate(30_000_000, 60, Some(120));
            encoder.set_rate(bitrate, fps);
            assert!(matches!(
                encoder
                    .next_work(
                        &timing,
                        #[cfg(target_os = "macos")]
                        false,
                    )
                    .await,
                Some(VideoEvent::Rate(Ok(())))
            ));
            assert_eq!(
                observed.try_iter().collect::<Vec<_>>(),
                [("bitrate", 60_000)]
            );

            let (bitrate, fps) = configured_rate(30_000_000, 60, None);
            encoder.set_rate(bitrate, fps);
            assert!(matches!(
                encoder
                    .next_work(
                        &timing,
                        #[cfg(target_os = "macos")]
                        false,
                    )
                    .await,
                Some(VideoEvent::Rate(Ok(())))
            ));
            assert_eq!(
                observed.try_iter().collect::<Vec<_>>(),
                [("bitrate", 30_000), ("framerate", 60)]
            );
        }
    }

    #[test]
    fn a_native_rejection_switches_to_cpu_and_is_not_retried() {
        let mut accepts_native = true;
        assert!(
            try_encode_native(&mut accepts_native, || Ok((Vec::new(), None)))
                .unwrap()
                .is_ok()
        );
        assert!(accepts_native);
        assert!(
            try_encode_native(&mut accepts_native, || Err(
                kd_codec::Error::UnsupportedNativeFrame
            ))
            .is_none()
        );
        assert!(!accepts_native);
        assert!(
            try_encode_native(&mut accepts_native, || panic!(
                "native was already rejected"
            ))
            .is_none()
        );
    }

    #[test]
    fn encode_load_requires_three_distinct_frames_and_expires_when_idle() {
        let mut load = EncodeLoad::default();
        let start = Instant::now();
        let slow = Duration::from_secs(1);
        load.observe(start, start + slow, slow);
        assert_eq!(load.sustained_time(start + slow), Duration::ZERO);
        load.observe(start + slow, start + slow * 2, slow);
        assert_eq!(load.sustained_time(start + slow * 2), Duration::ZERO);
        load.observe(start + slow * 2, start + slow * 3, slow);
        assert_eq!(load.sustained_time(start + slow * 3), slow);
        let next = start + slow * 4;
        assert_eq!(load.sustained_time(next), Duration::ZERO);
        load.observe(next, next + slow, slow);
        assert_eq!(load.sustained_time(next + slow), Duration::ZERO);
    }
}
