use std::{
    collections::{HashMap, HashSet, VecDeque},
    sync::{
        Arc, Mutex,
        atomic::{AtomicI64, Ordering},
    },
    time::{Duration, Instant as WallClock},
};

use kd_codec::{DecodePath, DecodeTarget, DecoderOutput, EncodedPacket, VideoDecoder};
use kd_proto::v1::{self as wire, Codec, Permission, session_message::Payload};
use tokio::{
    sync::{broadcast, mpsc, watch},
    time::Instant,
};

use super::presentation::{
    SurfaceDecodeError, SurfaceDecoder, SurfaceDecoderFactory, SurfaceTarget,
};
use super::{Inbound, MessageReceiver, PresentationFrame, PresentedFrame, SecureSession, message};
use crate::{
    Error, Result,
    runtime::{
        DecodedVideoTiming, VideoFramePoint, codec_kind,
        codec_worker::{CODEC_TIMEOUT, SessionCodec, uses_media_foundation},
        media::decoder_rejection,
    },
};
use kd_capture::popup_trace;

const MAX_DECODE_LAG: Duration = Duration::from_millis(150);
const OUTPUT_POLL: Duration = Duration::from_millis(5);
const SWITCH_TIMEOUT: Duration = Duration::from_secs(3);
const MAX_PENDING_PTS: usize = 256;
const DECODE_REPORT_INTERVAL: Duration = Duration::from_millis(100);
const DECODE_PRESSURE_INTERVAL: Duration = Duration::from_millis(30);
const SURFACE_INPUT_BUSY: &str = "queue mobile surface input";

pub(super) struct FrameArrival {
    pub(super) channel: usize,
    pub(super) codec: Codec,
    pub(super) frame: Arc<PresentationFrame>,
    pub(super) workspace_input_id: u64,
    pub(super) totals: DecodeTotals,
}

pub(super) struct DecodeTotals {
    pub(super) frames: u64,
    pub(super) bytes: u64,
    pub(super) decode_us: u128,
}

#[derive(Default)]
pub(super) struct FrameSlot(Mutex<Option<FrameArrival>>);

impl FrameSlot {
    fn publish(self: &Arc<Self>, mut arrival: FrameArrival) -> Option<FrameDelivery> {
        let mut pending = self.0.lock().expect("decoded frame slot poisoned");
        if let Some(previous) = pending.take() {
            if previous.codec == arrival.codec
                && previous.workspace_input_id == arrival.workspace_input_id
            {
                arrival.totals.frames += previous.totals.frames;
                arrival.totals.bytes += previous.totals.bytes;
                arrival.totals.decode_us += previous.totals.decode_us;
            }
            *pending = Some(arrival);
            None
        } else {
            *pending = Some(arrival);
            Some(FrameDelivery::Latest(self.clone()))
        }
    }
}

pub(super) enum FrameDelivery {
    Latest(Arc<FrameSlot>),
    Individual(Box<FrameArrival>),
}

impl FrameDelivery {
    pub(super) fn take(self) -> FrameArrival {
        match self {
            Self::Latest(slot) => slot
                .0
                .lock()
                .expect("decoded frame slot poisoned")
                .take()
                .expect("pending decoded frame"),
            Self::Individual(arrival) => *arrival,
        }
    }
}

struct PendingSwitch {
    display: u64,
    deadline: Instant,
}

#[derive(Default)]
struct CodecSelection {
    index: usize,
    pending: Option<PendingSwitch>,
    failed: bool,
    software_only: bool,
}

pub(super) struct VideoCodecs {
    offered: Vec<Codec>,
    separate: bool,
    can_switch: bool,
    selections: Mutex<HashMap<u64, CodecSelection>>,
}

impl VideoCodecs {
    pub(super) fn new(offered: Vec<Codec>, separate: bool, can_switch: bool) -> Self {
        Self {
            offered,
            separate,
            can_switch,
            selections: Mutex::default(),
        }
    }

    fn key(&self, display: u64) -> u64 {
        // The reliable streams can drain independently during a display change.
        if self.separate || self.can_switch {
            display
        } else {
            0
        }
    }

    pub(super) fn current(&self, display: u64) -> Option<Codec> {
        let selections = self
            .selections
            .lock()
            .expect("video codec selection poisoned");
        self.offered
            .get(
                selections
                    .get(&self.key(display))
                    .map_or(0, |selection| selection.index),
            )
            .copied()
    }

    fn software_only(&self, display: u64) -> bool {
        self.selections
            .lock()
            .expect("video codec selection poisoned")
            .get(&self.key(display))
            .is_some_and(|selection| selection.software_only)
    }

    fn accept(
        &self,
        frame: &wire::VideoFrame,
        requested: impl FnOnce() -> bool,
    ) -> Result<Option<Codec>> {
        let mut selections = self
            .selections
            .lock()
            .expect("video codec selection poisoned");
        if self.separate && !requested() {
            return Ok(None);
        }
        let selection = selections.entry(self.key(frame.display_id)).or_default();
        let Some(index) = self
            .offered
            .iter()
            .position(|&codec| codec as i32 == frame.codec)
        else {
            return Err(Error::Protocol("video uses an unnegotiated codec"));
        };
        if index == selection.index {
            return Ok(
                (!selection.failed && selection.pending.is_none()).then_some(self.offered[index])
            );
        }
        if !self.can_switch && (selection.failed || index < selection.index) {
            return Ok(None);
        }
        if self.can_switch && !frame.keyframe {
            return Ok(None);
        }
        if !frame.keyframe || !self.can_switch && selection.pending.is_none() {
            return Err(Error::Protocol("unexpected video codec change"));
        }
        *selection = CodecSelection {
            index,
            software_only: selection.software_only,
            ..Default::default()
        };
        Ok(Some(self.offered[index]))
    }

    fn reject(
        &self,
        codec: Codec,
        display_id: u64,
        error: &kd_codec::Error,
    ) -> Result<Option<wire::VideoFeedback>> {
        let mut selections = self
            .selections
            .lock()
            .expect("video codec selection poisoned");
        let selection = selections.entry(self.key(display_id)).or_default();
        if self.offered.get(selection.index) != Some(&codec) || selection.pending.is_some() {
            return Ok(None);
        }
        selection.software_only |= matches!(error, kd_codec::Error::WorkerTimedOut { .. });
        let Some(next) = self.offered.get(selection.index + 1) else {
            selection.failed = true;
            tracing::info!(target: "kd_codec", ?codec, display_id, reason = %error, "no compatible fallback video codec");
            return Err(Error::VideoDecode(format!("{codec:?}: {error}")));
        };
        selection.pending = Some(PendingSwitch {
            display: display_id,
            deadline: Instant::now() + SWITCH_TIMEOUT,
        });
        tracing::info!(target: "kd_codec", from = ?codec, next = ?next, display_id, reason = %error, "requesting video codec fallback");
        Ok(Some(decoder_rejection(display_id, codec)))
    }

    pub(super) fn retry_requests(&self) -> Vec<wire::VideoFeedback> {
        let mut selections = self
            .selections
            .lock()
            .expect("video codec selection poisoned");
        selections
            .values_mut()
            .filter_map(|selection| {
                let codec = *self.offered.get(selection.index)?;
                let pending = selection.pending.as_mut()?;
                pending.deadline = Instant::now() + SWITCH_TIMEOUT;
                Some(decoder_rejection(pending.display, codec))
            })
            .collect()
    }

    pub(super) fn retain(&self, mut present: impl FnMut(u64) -> bool) {
        if self.separate || self.can_switch {
            self.selections
                .lock()
                .expect("video codec selection poisoned")
                .retain(|&id, _| present(id));
        }
    }

    pub(super) fn retry_displays(&self, displays: &[u64]) {
        if self.separate {
            let mut selections = self
                .selections
                .lock()
                .expect("video codec selection poisoned");
            for id in displays {
                if let Some(selection) = selections.get_mut(id) {
                    selection.failed = false;
                }
            }
        }
    }

    pub(super) fn check_timeouts(
        &self,
        mut subscribed: impl FnMut(u64) -> bool,
    ) -> Result<Vec<u64>> {
        let mut selections = self
            .selections
            .lock()
            .expect("video codec selection poisoned");
        let mut failed = Vec::new();
        for selection in selections.values_mut() {
            if !selection.failed
                && let Some(pending) = &selection.pending
                && subscribed(pending.display)
                && Instant::now() >= pending.deadline
            {
                let codec = self.offered[selection.index];
                tracing::info!(target: "kd_codec", from = ?codec, display_id = pending.display, "video codec fallback timed out");
                if !self.separate {
                    return Err(Error::VideoDecode(format!(
                        "the host did not send a replacement keyframe after {codec:?}"
                    )));
                }
                selection.failed = true;
                failed.push(pending.display);
            }
        }
        Ok(failed)
    }
}

fn subscribed(selection: &Option<Vec<u64>>, id: u64) -> bool {
    id == 1 << 40
        || selection
            .as_ref()
            .is_some_and(|selected| selected.contains(&id))
}

struct Submitted {
    pts: i64,
    dimensions: (u32, u32),
    layout_generation: u64,
    bytes: usize,
    at: Instant,
    received_at: WallClock,
}

pub(super) struct Output {
    pub(super) pixels: DecodePixels,
    pub(super) layout_generation: u64,
    pub(super) bytes: usize,
    pub(super) decode_time: Duration,
    pub(super) decoded_at: WallClock,
    received_at: WallClock,
    native_fallback: Option<Arc<str>>,
}

pub(super) enum DecodePixels {
    Owned(DecoderOutput),
    Submitted((u32, u32), i64),
}

impl DecodePixels {
    pub(super) fn geometry(&self) -> (u32, u32, i64) {
        match self {
            Self::Owned(output) => output.geometry(),
            Self::Submitted((width, height), pts) => (*width, *height, *pts),
        }
    }

    fn path(&self) -> Option<DecodePath> {
        match self {
            Self::Owned(output) => Some(output.path()),
            Self::Submitted(..) => None,
        }
    }
}

struct DecodeCompletion {
    pixels: Option<DecodePixels>,
    at: WallClock,
    native_fallback: Option<Arc<str>>,
}

#[derive(Default)]
struct BufferedFrames {
    first_input: Option<Instant>,
    last_processed: Option<(i64, Instant)>,
    waiting: VecDeque<Submitted>,
}

impl BufferedFrames {
    fn take(&mut self, codec: Codec, pixels: &DecodePixels) -> kd_codec::Result<Option<Submitted>> {
        let (width, height, pts) = pixels.geometry();
        if self.last_processed.is_some_and(|(last, _)| pts <= last) {
            return Ok(None);
        }
        let input = self
            .retire_through(pts)
            .ok_or(kd_codec::Error::InvalidFrame(
                "decoder returned an unknown timestamp",
            ))?;
        if (width, height) != input.dimensions {
            return Err(kd_codec::Error::InvalidFrame(
                "decoded dimensions disagree with metadata",
            ));
        }
        if let Some(first) = self.first_input.take() {
            tracing::info!(target: "kd_codec", ?codec, elapsed_ms = first.elapsed().as_millis(),
                "decoded first video frame");
        }
        Ok(Some(input))
    }

    fn retire_through(&mut self, pts: i64) -> Option<Submitted> {
        let last = self.last_processed.map_or(pts, |(last, _)| last.max(pts));
        self.last_processed = Some((last, Instant::now()));
        while self.waiting.front().is_some_and(|input| input.pts < pts) {
            self.waiting.pop_front();
        }
        if self.waiting.front().is_some_and(|input| input.pts == pts) {
            self.waiting.pop_front()
        } else {
            None
        }
    }

    fn lag(&self, now: Instant, target: DecodeTarget) -> Option<kd_codec::Error> {
        let oldest = self.waiting.front()?;
        let since = match (target, self.last_processed) {
            // The GPU completion query has its own deadline. Count the time
            // without output progress after a finished or discarded conversion.
            (DecodeTarget::D3d11(_), Some((_, at))) => at.max(oldest.at),
            _ => oldest.at,
        };
        let elapsed = now.saturating_duration_since(since);
        (elapsed >= MAX_DECODE_LAG).then(|| kd_codec::Error::Codec {
            operation: "realtime decode",
            message: format!(
                "{} frame(s) ahead of decoder output, oldest waiting {} ms",
                self.waiting.len(),
                elapsed.as_millis(),
            ),
        })
    }
}

#[derive(Default)]
struct DecodeFeedback {
    work: Duration,
    total: Duration,
    frames: u32,
    previous_output: Option<(WallClock, usize)>,
    last_report: Option<(WallClock, Duration)>,
}

impl DecodeFeedback {
    fn report(&mut self, at: WallClock, pending_frames: usize) -> Option<u64> {
        let mut elapsed = std::mem::take(&mut self.work);
        if let Some((previous, pending)) = self.previous_output.replace((at, pending_frames))
            && pending_frames >= 2
            && pending_frames > pending
        {
            // When inputs are accumulating inside an asynchronous decoder, the
            // output cadence also includes work performed between calls.
            elapsed = elapsed.max(at.duration_since(previous));
        }
        self.total += elapsed;
        self.frames += 1;
        if let Some((last, delay)) = self.last_report {
            let interval = at.duration_since(last);
            let rising = elapsed >= Duration::from_millis(8) && elapsed > delay * 2;
            if interval < DECODE_REPORT_INTERVAL
                && !(interval >= DECODE_PRESSURE_INTERVAL && rising)
            {
                return None;
            }
        }
        let mean = std::mem::take(&mut self.total) / std::mem::take(&mut self.frames);
        self.last_report = Some((at, mean));
        Some((mean.as_micros() as u64).max(1))
    }
}

pub(super) struct DecoderResources {
    session_id: String,
    pub(super) active: watch::Sender<std::collections::BTreeMap<u64, usize>>,
}

impl DecoderResources {
    pub(super) fn new(session: &SecureSession) -> Self {
        Self {
            session_id: session.info().handshake_hash[..8]
                .iter()
                .map(|byte| format!("{byte:02x}"))
                .collect(),
            active: watch::channel(Default::default()).0,
        }
    }

    fn change(&self, id: u64, opening: bool) {
        self.active.send_modify(|active| {
            let count = active.entry(id).or_default();
            if opening {
                *count += 1;
            } else {
                *count -= 1;
                if *count == 0 {
                    active.remove(&id);
                }
            }
            tracing::info!(event = "video_resources", session_id = %self.session_id, display_id = id,
                decoder_count = active.values().sum::<usize>(), decoder_displays = ?active.keys(),
                "viewer video decoders changed");
        });
    }
}

struct DecoderLease {
    resources: Arc<DecoderResources>,
    id: u64,
}

impl Drop for DecoderLease {
    fn drop(&mut self) {
        self.resources.change(self.id, false);
    }
}

pub(super) struct StreamDecoder {
    codec: Codec,
    decoder: SessionCodec<Backend>,
    hardware: bool,
    surface: bool,
    buffered: BufferedFrames,
    polls: bool,
    feedback: Option<DecodeFeedback>,
    minimum_decode_time: Duration,
    lease: Option<DecoderLease>,
}

enum Backend {
    Pixels(Box<dyn VideoDecoder>),
    Surface(Box<dyn SurfaceDecoder>, (u32, u32)),
}

impl Backend {
    fn output(&mut self, packet: Option<&EncodedPacket>) -> kd_codec::Result<Option<DecodePixels>> {
        match self {
            Self::Pixels(decoder) => {
                let output = match packet {
                    Some(packet) => decoder.decode_for_presentation(packet),
                    None => decoder.poll_for_presentation(),
                }?;
                Ok(output.map(DecodePixels::Owned))
            }
            Self::Surface(decoder, size) => {
                let result = match packet {
                    Some(packet) => decoder.decode(packet),
                    None => decoder.poll(),
                };
                result
                    .map(|pts| pts.map(|pts| DecodePixels::Submitted(*size, pts)))
                    .map_err(|error| match error {
                        SurfaceDecodeError::Backlog => kd_codec::Error::Codec {
                            operation: SURFACE_INPUT_BUSY,
                            message: "no input buffer available".into(),
                        },
                        SurfaceDecodeError::Failed => {
                            kd_codec::Error::NativeDecode(Box::new(kd_codec::Error::Codec {
                                operation: "decode into mobile texture",
                                message: "platform decoder or texture rejected the frame".into(),
                            }))
                        }
                    })
            }
        }
    }
}

impl StreamDecoder {
    pub(super) async fn create(
        codec: Codec,
        software_only: bool,
        target: DecodeTarget,
    ) -> Result<Self> {
        let kind = codec_kind(codec)?;
        let software = kd_codec::CodecInfo {
            kind,
            hardware: false,
        };
        let apple = cfg!(target_os = "macos")
            && matches!(
                kind,
                kd_codec::CodecKind::H264 | kd_codec::CodecKind::H265 | kd_codec::CodecKind::Av1
            );
        if !uses_media_foundation(kind) && !apple {
            let decoder = if software_only {
                kd_codec::create_decoder_with_info(software)?
            } else {
                kd_codec::create_decoder(kind)?
            };
            return Ok(Self::new(codec, decoder));
        }
        let decoder = Self::threaded(codec, move || {
            let info = if software_only {
                software
            } else {
                kd_codec::available_decoders()
                    .into_iter()
                    .filter(|info| info.kind == kind)
                    .max_by_key(|info| info.hardware)
                    .ok_or(kd_codec::Error::UnsupportedCodec(kind))?
            };
            Ok((
                kd_codec::create_presentation_decoder(info, target)?,
                info.hardware,
            ))
        })
        .await;
        if let Err(error @ kd_codec::Error::WorkerTimedOut { .. }) = &decoder {
            tracing::warn!(target: "kd_codec", ?codec, %error, "video decoder initialization timed out");
        }
        Ok(decoder?)
    }

    fn new(codec: Codec, decoder: Box<dyn VideoDecoder>) -> Self {
        let polls = decoder.buffers_frames();
        Self {
            lease: None,
            codec,
            decoder: SessionCodec::Inline(Backend::Pixels(decoder)),
            hardware: false,
            surface: false,
            buffered: BufferedFrames::default(),
            polls,
            feedback: None,
            minimum_decode_time: Duration::ZERO,
        }
    }

    async fn threaded(
        codec: Codec,
        initialize: impl FnOnce() -> kd_codec::Result<(Box<dyn VideoDecoder>, bool)> + Send + 'static,
    ) -> kd_codec::Result<Self> {
        let (decoder, (polls, hardware)) =
            SessionCodec::start("initialize video decoder", CODEC_TIMEOUT, move || {
                let (decoder, hardware) = initialize()?;
                let polls = decoder.buffers_frames();
                Ok((Backend::Pixels(decoder), (polls, hardware)))
            })
            .await?;
        Ok(Self {
            lease: None,
            codec,
            decoder,
            hardware,
            surface: false,
            buffered: BufferedFrames::default(),
            polls,
            feedback: None,
            minimum_decode_time: Duration::ZERO,
        })
    }

    async fn surface(
        codec: Codec,
        size: (u32, u32),
        factory: SurfaceDecoderFactory,
    ) -> kd_codec::Result<Option<Self>> {
        let kind = codec_kind(codec)
            .map_err(|_| kd_codec::Error::InvalidPacket("invalid mobile codec"))?;
        let worker = SessionCodec::start(
            "initialize mobile surface decode",
            CODEC_TIMEOUT,
            move || {
                let decoder = factory(kind, size).ok_or(kd_codec::Error::UnsupportedCodec(kind))?;
                Ok((Backend::Surface(decoder, size), ()))
            },
        )
        .await;
        let (worker, ()) = match worker {
            Ok(worker) => worker,
            Err(kd_codec::Error::UnsupportedCodec(_)) => return Ok(None),
            Err(error) => return Err(error),
        };
        Ok(Some(Self {
            codec,
            decoder: worker,
            hardware: true,
            surface: true,
            polls: true,
            buffered: BufferedFrames::default(),
            feedback: None,
            minimum_decode_time: Duration::ZERO,
            lease: None,
        }))
    }

    async fn decode(
        &mut self,
        operation: &'static str,
        packet: Option<EncodedPacket>,
    ) -> kd_codec::Result<DecodeCompletion> {
        let result = self
            .decoder
            .call(operation, move |decoder| {
                let pixels = decoder.output(packet.as_ref())?;
                let at = WallClock::now();
                let native_fallback = match (&pixels, decoder) {
                    (
                        Some(DecodePixels::Owned(DecoderOutput::Cpu(_))),
                        Backend::Pixels(decoder),
                    ) => decoder.native_output_fallback(),
                    _ => None,
                };
                Ok(DecodeCompletion {
                    pixels,
                    at,
                    native_fallback,
                })
            })
            .await
            .and_then(|result| result);
        if matches!(result, Err(kd_codec::Error::WorkerTimedOut { .. })) {
            tracing::warn!(target: "kd_codec", codec = ?self.codec, hardware = self.hardware,
                operation, timeout_ms = CODEC_TIMEOUT.as_millis(), "video decoder timed out");
        }
        result
    }

    async fn submit(
        &mut self,
        frame: wire::VideoFrame,
        received_at: WallClock,
    ) -> Result<Option<Output>> {
        let start = WallClock::now();
        let input = Submitted {
            pts: frame.pts_us as i64,
            dimensions: (frame.width, frame.height),
            layout_generation: frame.layout_generation,
            bytes: frame.data.len(),
            at: Instant::now(),
            received_at,
        };
        let packet = EncodedPacket {
            data: frame.data,
            keyframe: frame.keyframe,
            pts: input.pts,
        };
        let mut completed = self.decode("decode video", Some(packet)).await;
        if let Ok(completed) = &mut completed {
            let delay = self
                .minimum_decode_time
                .saturating_sub(completed.at.duration_since(start));
            if !delay.is_zero() {
                tokio::time::sleep(delay).await;
                completed.at = WallClock::now();
            }
        }
        let buffered = &mut self.buffered;
        if buffered.last_processed.is_none() {
            buffered.first_input.get_or_insert(input.at);
        }
        // A conversion timeout can discard an older frame after accepting this input.
        if buffered.waiting.len() >= MAX_PENDING_PTS {
            buffered.waiting.pop_front();
        }
        buffered.waiting.push_back(Submitted {
            at: Instant::now(),
            ..input
        });
        self.finish_decode(completed, start)
    }

    async fn poll(&mut self) -> Result<Option<Output>> {
        let start = WallClock::now();
        let completed = self.decode("poll video decoder", None).await;
        self.finish_decode(completed, start)
    }

    fn finish_decode(
        &mut self,
        completed: kd_codec::Result<DecodeCompletion>,
        start: WallClock,
    ) -> Result<Option<Output>> {
        let DecodeCompletion {
            pixels,
            at: decoded_at,
            native_fallback,
        } = completed.inspect_err(|error| {
            if let kd_codec::Error::DecodeOutputTimedOut { pts } = error {
                self.buffered.retire_through(*pts);
            }
        })?;
        let decode_time = decoded_at.duration_since(start);
        if let Some(feedback) = &mut self.feedback {
            feedback.work += decode_time;
        }
        let Some(pixels) = pixels else {
            return Ok(None);
        };
        Ok(self
            .buffered
            .take(self.codec, &pixels)?
            .map(|input| Output {
                pixels,
                layout_generation: input.layout_generation,
                bytes: input.bytes,
                decode_time,
                decoded_at,
                received_at: input.received_at,
                native_fallback,
            }))
    }

    fn waiting(&self) -> bool {
        self.polls && !self.buffered.waiting.is_empty()
    }

    fn pending_frames(&self) -> usize {
        self.buffered.waiting.len()
    }

    fn lag(&self, now: Instant, target: DecodeTarget) -> Option<kd_codec::Error> {
        self.polls.then(|| self.buffered.lag(now, target)).flatten()
    }
}

type Delivery<'a> = (
    &'a mpsc::Sender<Inbound>,
    broadcast::Sender<Arc<PresentedFrame>>,
    Arc<Mutex<DecodeTarget>>,
    SurfaceTarget,
    Arc<DecoderResources>,
);

pub(super) async fn receive<F: Future<Output = Result<StreamDecoder>> + Send>(
    (channel, mut receiver): (usize, MessageReceiver),
    session: &SecureSession,
    codecs: &VideoCodecs,
    (incoming, diagnostic_frames, decode_target, surface_target, resources): Delivery<'_>,
    (mut selection, mut hidden): (
        watch::Receiver<Option<Vec<u64>>>,
        watch::Receiver<HashSet<u64>>,
    ),
    #[cfg(feature = "recording")] recording: super::super::recording::RecordingControl,
    create_decoder: impl Fn(Codec, bool, DecodeTarget) -> F + Send,
) -> Result<()> {
    let control = session.control_sender();
    let generation = receiver.video_generation();
    let timing = session.video_timing();
    let measurement = timing.and_then(|timing| {
        timing
            .measurement
            .as_ref()
            .map(|observer| (observer, timing.origin))
    });
    let minimum_decode_time = timing.map_or(Duration::ZERO, |timing| timing.minimum_decode_time);
    let discard_decoded_frames = timing.is_some_and(|timing| timing.discard_decoded_frames);
    let decode_feedback = session
        .ready()
        .is_some_and(|ready| ready.negotiated.video_decode_feedback);
    let stage_supported = session
        .ready()
        .is_some_and(|ready| ready.negotiated.app_view_stage);
    let configure = |mut decoder: StreamDecoder, id| {
        resources.change(id, true);
        decoder.lease = Some(DecoderLease {
            resources: resources.clone(),
            id,
        });
        decoder.feedback = decode_feedback.then(DecodeFeedback::default);
        decoder.minimum_decode_time = minimum_decode_time;
        decoder
    };
    let migration = session.migration_status();
    let mut decode_pending = session.timings().decode_pending.stream(channel);
    let mut decoder: Option<StreamDecoder> = None;
    let mut display = None;
    let mut last_pts = None;
    let mut stream_codec = None;
    let mut dimensions = None;
    let mut workspace_input_id = 0;
    let mut can_retry = false;
    let mut traced_popup = false;
    let frame_slot = Arc::new(FrameSlot::default());
    let latest_pts = Arc::new(AtomicI64::new(i64::MIN));
    let mut active_target = DecodeTarget::Cpu;
    let mut active_surface = false;
    let mut requested_target = None;
    let mut native_failure: Option<Arc<str>> = None;
    let mut last_surface_pressure = None::<(Instant, u64)>;
    loop {
        let waiting = decoder.as_ref().is_some_and(StreamDecoder::waiting);
        let poll_interval = if active_surface || matches!(active_target, DecodeTarget::D3d11(_)) {
            Duration::from_millis(1)
        } else {
            OUTPUT_POLL
        };
        let decoded = tokio::select! {
            _ = selection.changed(), if codecs.separate => {
                if display.is_some_and(|id| !subscribed(&selection.borrow_and_update(), id)) {
                    decode_pending.record(0);
                    decoder = None;
                    can_retry = false;
                }
                continue;
            }
            _ = hidden.changed() => {
                if display.is_some_and(|id| hidden.borrow_and_update().contains(&id)) {
                    decode_pending.record(0);
                    decoder = None;
                    can_retry = false;
                }
                continue;
            }

            envelope = receiver.recv() => {
                let received_at = WallClock::now();
                let Some(payload) = envelope?.payload else { continue; };
                let Payload::VideoFrame(frame) = payload else {
                    return Err(Error::Protocol("unexpected video payload"));
                };
                if frame.width == 0 || frame.height == 0 || frame.width > 16383 || frame.height > 16383
                    || u64::from(frame.width) * u64::from(frame.height) > 33_554_432
                    || frame.layout_generation != 0 && (!stage_supported || frame.width > 4096 || frame.height > 2304 || frame.workspace_input_id != 0)
                    || frame.data.is_empty() || frame.pts_us > i64::MAX as u64
                    || last_pts.is_some_and(|last| frame.pts_us <= last)
                    || display.is_some_and(|id| id != frame.display_id)
                {
                    return Err(Error::Protocol("invalid video frame metadata"));
                }
                display = Some(frame.display_id);
                last_pts = Some(frame.pts_us);
                if let Some((observer, origin)) = measurement {
                    observer.received(origin, channel, generation, &frame, received_at);
                }
                if hidden.borrow().contains(&frame.display_id) {
                    decode_pending.record(0);
                    decoder = None;
                    can_retry = false;
                    continue;
                }
                let Some(codec) = codecs.accept(&frame, || subscribed(&selection.borrow(), frame.display_id))? else {
                    decode_pending.record(0);
                    decoder = None;
                    continue;
                };
                let codec_changed = stream_codec.replace(codec) != Some(codec);
                let dimensions_changed = dimensions.replace((frame.width, frame.height)) != Some((frame.width, frame.height));
                if codec_changed {
                    can_retry = false;
                    native_failure = None;
                }
                if codec_changed || dimensions_changed || frame.workspace_input_id != workspace_input_id {
                    workspace_input_id = frame.workspace_input_id;
                    decode_pending.record(0);
                    decoder = None;
                }
                if decoder.is_none() && !frame.keyframe {
                    incoming.send(Inbound::Dropped).await.map_err(|_| Error::Closed)?;
                    continue;
                }
                let software_only = codecs.software_only(frame.display_id);
                let target = if native_failure.is_some() || software_only || matches!(codec, Codec::Vp8 | Codec::Vp9) {
                    DecodeTarget::Cpu
                } else {
                    *decode_target.lock().expect("decoder target poisoned")
                };
                let surface = if native_failure.is_none() && !software_only {
                    surface_target.lock().expect("surface decoder target poisoned").clone()
                } else {
                    None
                };
                let use_surface = surface.is_some();
                if decoder.is_some() && (target != active_target || use_surface != active_surface) {
                    if frame.keyframe {
                        decode_pending.record(0);
                        decoder = None;
                    } else if requested_target.replace((target, use_surface)) != Some((target, use_surface)) {
                        control.send(message(Payload::KeyframeRequest(wire::KeyframeRequest { display_id: frame.display_id }))).await?;
                    }
                }
                #[cfg(feature = "recording")]
                if (!codecs.separate || workspace_input_id != 0
                    || selection.borrow().as_ref().and_then(|ids| ids.first()).copied() == Some(frame.display_id))
                    && recording.video(&frame, WallClock::now())? {
                    control.send(message(Payload::KeyframeRequest(wire::KeyframeRequest { display_id: frame.display_id }))).await?;
                }
                let _decode = session.timings().decode.start();
                let retry_keyframe = (frame.keyframe && (target != DecodeTarget::Cpu || use_surface)).then(|| frame.clone());
                let mut decoded = if let Some(active) = &mut decoder {
                    active.submit(frame, received_at).await
                } else {
                    active_target = target;
                    active_surface = use_surface;
                    requested_target = None;
                    let surface = match surface {
                        Some(factory) => StreamDecoder::surface(codec, (frame.width, frame.height), factory).await,
                        None => Ok(None),
                    };
                    let created = match surface {
                        Ok(Some(decoder)) => Ok(decoder),
                        Ok(None) => create_decoder(codec, software_only, target).await,
                        Err(error) => Err(kd_codec::Error::NativeDecode(Box::new(error)).into()),
                    };
                    match created.map(|decoder| configure(decoder, frame.display_id)) {
                        Ok(created) => {
                            tracing::debug!(display_id = frame.display_id, ?codec,
                                hardware = created.hardware, "video decoder started");
                            decoder.insert(created).submit(frame, received_at).await
                        }
                        Err(error) => Err(error),
                    }
                };
                if let (Err(Error::Codec(kd_codec::Error::NativeDecode(error))), Some(keyframe)) = (&decoded, retry_keyframe) {
                    tracing::info!(target: "kd_codec", ?codec, path = "cpu", %error,
                        "retrying keyframe with CPU decoder output");
                    native_failure = Some(error.to_string().into());
                    active_target = DecodeTarget::Cpu;
                    active_surface = false;
                    drop(decoder.take());
                    decoded = match create_decoder(codec, software_only, active_target).await.map(|decoder| configure(decoder, display.expect("received video display"))) {
                        Ok(created) => decoder.insert(created).submit(keyframe, received_at).await,
                        Err(error) => Err(error),
                    };
                }
                decoded
            }
            _ = tokio::time::sleep(poll_interval), if waiting => {
                let _decode = session.timings().decode.start();
                decoder.as_mut().expect("pending video decoder").poll().await
            }
        };
        if migration
            .as_ref()
            .is_some_and(|status| status.borrow().generation != generation)
        {
            return Err(Error::ChannelReplaced);
        }

        let display_id = display.expect("validated video display");
        let codec = stream_codec.expect("accepted video codec");
        let failure = match decoded {
            Ok(output) => {
                if let Some(active) = &mut decoder {
                    let pending = active.pending_frames();
                    decode_pending.record(pending);
                    if let Some(output) = &output
                        && let Some(feedback) = &mut active.feedback
                        && let Some(delay) = feedback.report(output.decoded_at, pending)
                    {
                        let feedback = wire::VideoFeedback {
                            display_id,
                            decode_delay_us: delay,
                            ..Default::default()
                        };
                        match control.try_send(message(Payload::VideoFeedback(feedback))) {
                            Ok(()) | Err(Error::QueueFull) => {}
                            Err(error) => return Err(error),
                        }
                    }
                }
                if let Some(output) = &output {
                    let (_, _, pts) = output.pixels.geometry();
                    latest_pts.store(pts, Ordering::Release);
                    can_retry = true;
                    if let Some((observer, _)) = measurement
                        && let Some(path) = output.pixels.path()
                    {
                        let requested_native =
                            *decode_target.lock().expect("decoder target poisoned")
                                != DecodeTarget::Cpu;
                        let fallback_reason = if requested_native && path == DecodePath::Cpu {
                            Some(
                                native_failure
                                    .clone()
                                    .or_else(|| output.native_fallback.clone())
                                    .unwrap_or_else(|| {
                                        if matches!(codec, Codec::Vp8 | Codec::Vp9) {
                                            "the negotiated codec uses CPU output"
                                        } else if codecs.software_only(display_id) {
                                            "a decoder timeout forced software decoding"
                                        } else {
                                            "the decoder did not provide native output"
                                        }
                                        .into()
                                    }),
                            )
                        } else {
                            None
                        };
                        observer.decoded(
                            DecodedVideoTiming {
                                point: VideoFramePoint {
                                    display_id,
                                    pts_us: pts,
                                    at: output.decoded_at,
                                },
                                path,
                                fallback_reason,
                            },
                            output.received_at,
                        );
                    }
                }
                if let Some(output) = output.filter(|_| !discard_decoded_frames) {
                    let (_, _, pts) = output.pixels.geometry();
                    let received_at = output.received_at;
                    let frame = Arc::new(PresentationFrame::new(
                        display_id,
                        generation,
                        output,
                        latest_pts.clone(),
                        decode_target.clone(),
                    ));
                    if !traced_popup
                        && popup_trace::enabled()
                        && let Some(cpu) = frame.clone().cpu_async().await
                        && popup_trace::in_i420(
                            cpu.pixels.width.div_ceil(2) as usize,
                            &cpu.pixels.planes[1],
                            &cpu.pixels.planes[2],
                            cpu.pixels.strides[1],
                            cpu.pixels.strides[2],
                        )
                    {
                        traced_popup = true;
                        tracing::info!(
                            stream_id = display_id,
                            pts_us = pts,
                            video_received_us = popup_trace::uptime_us(received_at),
                            decoded_us = popup_trace::uptime_us(frame.decoded_at),
                            "app view popup video decoded"
                        );
                    }
                    let totals = DecodeTotals {
                        frames: 1,
                        bytes: frame.encoded_bytes as u64,
                        decode_us: frame.decode_time.as_micros(),
                    };
                    let arrival = FrameArrival {
                        channel,
                        codec,
                        frame,
                        workspace_input_id,
                        totals,
                    };
                    let delivery = if diagnostic_frames.receiver_count() > 0 {
                        Some(FrameDelivery::Individual(Box::new(arrival)))
                    } else {
                        frame_slot.publish(arrival)
                    };
                    if let Some(delivery) = delivery {
                        incoming
                            .send(Inbound::Frame(delivery))
                            .await
                            .map_err(|_| Error::Closed)?;
                    }
                }
                decoder
                    .as_ref()
                    .and_then(|decoder| decoder.lag(Instant::now(), active_target))
            }
            Err(Error::Codec(kd_codec::Error::DecodeOutputTimedOut { pts })) => {
                decode_pending.record(decoder.as_ref().map_or(0, StreamDecoder::pending_frames));
                if session.permissions().contains(&Permission::View) {
                    tracing::debug!(target: "kd_codec", ?codec, display_id, pts, "dropped frame waiting for decoder GPU completion");
                    incoming
                        .send(Inbound::Dropped)
                        .await
                        .map_err(|_| Error::Closed)?;
                    control
                        .send(message(Payload::KeyframeRequest(wire::KeyframeRequest {
                            display_id,
                        })))
                        .await?;
                }
                continue;
            }
            Err(Error::Codec(error)) => Some(error),
            Err(error) => return Err(error),
        };
        if let Some(error) = failure {
            decode_pending.record(0);
            let stopped = decoder.take();
            let synchronous = stopped.as_ref().is_some_and(|decoder| !decoder.polls);
            let mobile_surface = stopped.as_ref().is_some_and(|decoder| decoder.surface);
            let tried_native = match active_target {
                DecodeTarget::Cpu => false,
                DecodeTarget::Macos => stopped.as_ref().is_none_or(|decoder| decoder.hardware),
                DecodeTarget::D3d11(_) => stopped.as_ref().is_none_or(|decoder| decoder.polls),
            };
            drop(stopped);
            if !session.permissions().contains(&Permission::View) {
                continue;
            }
            incoming
                .send(Inbound::Dropped)
                .await
                .map_err(|_| Error::Closed)?;
            if mobile_surface
                && matches!(
                    error,
                    kd_codec::Error::Codec {
                        operation: SURFACE_INPUT_BUSY | "realtime decode",
                        ..
                    }
                )
            {
                let now = Instant::now();
                let previous = last_surface_pressure
                    .filter(|(at, _)| now.duration_since(*at) < Duration::from_secs(2));
                if decode_feedback
                    && previous
                        .is_none_or(|(at, _)| now.duration_since(at) >= DECODE_REPORT_INTERVAL)
                {
                    let delay = previous.map_or(18_000, |(_, delay)| (delay * 3 / 2).min(150_000));
                    last_surface_pressure = Some((now, delay));
                    control
                        .send(message(Payload::VideoFeedback(wire::VideoFeedback {
                            display_id,
                            decode_delay_us: delay,
                            ..Default::default()
                        })))
                        .await?;
                }
                control
                    .send(message(Payload::KeyframeRequest(wire::KeyframeRequest {
                        display_id,
                    })))
                    .await?;
            } else if matches!(error, kd_codec::Error::NativeDecode(_))
                || (mobile_surface && matches!(error, kd_codec::Error::WorkerTimedOut { .. }))
                || (tried_native
                    && matches!(
                        error,
                        kd_codec::Error::WorkerTimedOut { .. }
                            | kd_codec::Error::Codec {
                                operation: "realtime decode",
                                ..
                            }
                    ))
            {
                tracing::info!(target: "kd_codec", ?codec, path = "cpu", %error, "requesting a keyframe for CPU decoder output");
                native_failure = Some(error.to_string().into());
                control
                    .send(message(Payload::KeyframeRequest(wire::KeyframeRequest {
                        display_id,
                    })))
                    .await?;
            } else if synchronous
                && std::mem::take(&mut can_retry)
                && !matches!(error, kd_codec::Error::WorkerTimedOut { .. })
            {
                control
                    .send(message(Payload::KeyframeRequest(wire::KeyframeRequest {
                        display_id,
                    })))
                    .await?;
            } else {
                match codecs.reject(codec, display_id, &error) {
                    Ok(Some(feedback)) => {
                        control
                            .send(message(Payload::VideoFeedback(feedback)))
                            .await?
                    }
                    Err(Error::VideoDecode(_)) if codecs.separate => {
                        incoming
                            .send(Inbound::DecodeFailed(display_id))
                            .await
                            .map_err(|_| Error::Closed)?;
                    }
                    Err(error) => return Err(error),
                    Ok(None) => {}
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use std::sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    };

    use super::*;
    use kd_codec::DecodedFrame;

    #[test]
    fn staging_holds_future_pixels_until_their_window_snapshot() {
        use super::super::app_view::StageFrames;
        let mut layouts = StageFrames::default();
        let layout = |generation| wire::AppViewWindows {
            windows: vec![wire::AppViewWindow {
                window_id: 41,
                stream_id: Some(9),
                stage_crop: Some(wire::AppViewStageRect {
                    width: 2,
                    height: 2,
                    layout_generation: generation,
                    ..Default::default()
                }),
                ..Default::default()
            }],
            ..Default::default()
        };
        let frame = |generation| {
            Arc::new(PresentationFrame::new(
                9,
                1,
                Output {
                    pixels: DecodePixels::Owned(DecoderOutput::Cpu(
                        DecodedFrame::new(2, 2, generation as i64).unwrap(),
                    )),
                    layout_generation: generation,
                    bytes: 1,
                    decode_time: Duration::ZERO,
                    decoded_at: WallClock::now(),
                    received_at: WallClock::now(),
                    native_fallback: None,
                },
                Arc::new(AtomicI64::new(generation as i64)),
                Arc::default(),
            ))
        };

        assert_eq!(layouts.update(std::iter::once(&layout(1))).0, Some(9));
        let old = layouts.admit(frame(1)).unwrap();
        assert!(layouts.admit(frame(2)).is_none());
        assert_eq!(old.stage_layout().unwrap().generation, 1);
        let (id, ready) = layouts.update(std::iter::once(&layout(2)));
        assert_eq!(id, Some(9));
        assert_eq!(ready.unwrap().stage_layout().unwrap().generation, 2);
        assert!(layouts.admit(frame(1)).is_none());
        assert_eq!(layouts.update(std::iter::once(&layout(2))).0, None);
        layouts.retain(|_| false);
        assert!(layouts.admit(frame(2)).is_none());
    }

    struct FakeDecoder {
        delay: usize,
        can_poll: bool,
        queued: VecDeque<i64>,
        tail_ready: Arc<AtomicBool>,
    }

    impl VideoDecoder for FakeDecoder {
        fn decode(&mut self, packet: &EncodedPacket) -> kd_codec::Result<Option<DecodedFrame>> {
            self.queued.push_back(packet.pts);
            if self.queued.len() > self.delay {
                self.queued
                    .pop_front()
                    .map(|pts| DecodedFrame::new(2, 2, pts))
                    .transpose()
            } else {
                Ok(None)
            }
        }

        fn buffers_frames(&self) -> bool {
            self.can_poll
        }

        fn poll(&mut self) -> kd_codec::Result<Option<DecodedFrame>> {
            if !self.tail_ready.load(Ordering::Relaxed) {
                return Ok(None);
            }
            let latest = self.queued.pop_back();
            self.queued.clear();
            latest.map(|pts| DecodedFrame::new(2, 2, pts)).transpose()
        }
    }

    fn fake(delay: usize, can_poll: bool) -> (StreamDecoder, Arc<AtomicBool>) {
        let tail_ready = Arc::new(AtomicBool::new(false));
        (
            StreamDecoder::new(
                Codec::H264,
                Box::new(FakeDecoder {
                    delay,
                    can_poll,
                    queued: VecDeque::new(),
                    tail_ready: tail_ready.clone(),
                }),
            ),
            tail_ready,
        )
    }

    fn frame(pts: u64, codec: Codec, keyframe: bool) -> wire::VideoFrame {
        wire::VideoFrame {
            display_id: 1,
            codec: codec as i32,
            keyframe,
            pts_us: pts,
            width: 2,
            height: 2,
            data: vec![0; pts as usize],
            ..Default::default()
        }
    }

    #[tokio::test(flavor = "current_thread")]
    async fn mobile_surface_retires_old_timestamps_without_reading_pixels() {
        #[derive(Default)]
        struct Texture(Option<i64>);
        impl SurfaceDecoder for Texture {
            fn decode(
                &mut self,
                packet: &EncodedPacket,
            ) -> std::result::Result<Option<i64>, SurfaceDecodeError> {
                self.0 = Some(packet.pts);
                Ok(None)
            }
            fn poll(&mut self) -> std::result::Result<Option<i64>, SurfaceDecodeError> {
                Ok(self.0.take())
            }
        }
        let factory = Arc::new(|_, _| Some(Box::<Texture>::default() as Box<dyn SurfaceDecoder>));
        let mut decoder = StreamDecoder::surface(Codec::H264, (2, 2), factory)
            .await
            .unwrap()
            .unwrap();
        for pts in [1, 2, 3] {
            assert!(
                decoder
                    .submit(frame(pts, Codec::H264, pts == 1), WallClock::now())
                    .await
                    .unwrap()
                    .is_none()
            );
        }
        assert_eq!(decoder.pending_frames(), 3);
        let output = decoder.poll().await.unwrap().unwrap();
        assert_eq!(decoder.pending_frames(), 0);
        let frame =
            PresentationFrame::new(1, 0, output, Arc::new(AtomicI64::new(3)), Arc::default());
        assert_eq!((frame.width, frame.height, frame.pts_us), (2, 2, 3));
        assert!(frame.surface_submitted());
        assert!(frame.cpu().is_none());
    }

    struct Block {
        entered: tokio::sync::oneshot::Sender<()>,
        release: std::sync::mpsc::Receiver<()>,
    }

    impl Block {
        fn wait(self) {
            let _ = self.entered.send(());
            // Let the test exit even if a regression blocks its executor.
            let _ = self.release.recv_timeout(Duration::from_secs(8));
        }
    }

    struct BlockingDecoder {
        decode: Option<Block>,
        drop: Option<Block>,
    }

    impl VideoDecoder for BlockingDecoder {
        fn decode(&mut self, packet: &EncodedPacket) -> kd_codec::Result<Option<DecodedFrame>> {
            if packet.pts > 1
                && let Some(block) = self.decode.take()
            {
                block.wait();
            }
            DecodedFrame::new(2, 2, packet.pts).map(Some)
        }
    }

    impl Drop for BlockingDecoder {
        fn drop(&mut self) {
            if let Some(block) = self.drop.take() {
                block.wait();
            }
        }
    }

    async fn local_heartbeat() {
        let beat = tokio::task::spawn_local(async {
            tokio::time::sleep(Duration::from_millis(10)).await;
        });
        tokio::time::timeout(Duration::from_secs(1), beat)
            .await
            .unwrap()
            .unwrap();
    }

    #[test]
    fn decode_feedback_detects_accumulation_and_clears_when_output_catches_up() {
        let mut feedback = DecodeFeedback::default();
        let start = WallClock::now();
        let mut complete = |elapsed_ms, pending| {
            feedback.work = Duration::from_millis(2);
            feedback.report(start + Duration::from_millis(elapsed_ms), pending)
        };
        assert_eq!(complete(0, 1), Some(2_000));
        assert_eq!(complete(20, 1), None);
        assert_eq!(complete(50, 2), Some(16_000));
        assert_eq!(complete(80, 2), None);
        assert_eq!(complete(130, 2), None);
        assert_eq!(complete(151, 1), Some(2_000));
    }

    #[tokio::test]
    async fn cancelling_decode_task_does_not_wait_for_the_decoder_to_drop() {
        let local = tokio::task::LocalSet::new();
        local
            .run_until(async {
                let (entered, dropping) = tokio::sync::oneshot::channel();
                let (release, released) = std::sync::mpsc::channel();
                let (ready, running) = tokio::sync::oneshot::channel();
                let task = tokio::task::spawn_local(async move {
                    let mut decoder = StreamDecoder::threaded(Codec::H264, move || {
                        Ok((
                            Box::new(BlockingDecoder {
                                decode: None,
                                drop: Some(Block {
                                    entered,
                                    release: released,
                                }),
                            }),
                            true,
                        ))
                    })
                    .await
                    .unwrap();
                    assert!(
                        decoder
                            .submit(frame(1, Codec::H264, true), WallClock::now())
                            .await
                            .unwrap()
                            .is_some()
                    );
                    ready.send(()).unwrap();
                    std::future::pending::<()>().await;
                    drop(decoder);
                });
                tokio::time::timeout(Duration::from_secs(4), running)
                    .await
                    .unwrap()
                    .unwrap();
                task.abort();
                assert!(
                    tokio::time::timeout(Duration::from_secs(1), task)
                        .await
                        .unwrap()
                        .unwrap_err()
                        .is_cancelled()
                );
                tokio::time::timeout(Duration::from_secs(1), dropping)
                    .await
                    .unwrap()
                    .unwrap();
                local_heartbeat().await;
                release.send(()).unwrap();
            })
            .await;
    }

    #[cfg(all(feature = "screen", not(any(target_os = "android", target_os = "ios"))))]
    #[tokio::test]
    async fn blocked_video_call_warns_and_falls_back_while_local_tasks_run() {
        use crate::{
            Role,
            core::ChannelKind,
            runtime::{ExpectedPeer, SessionIdentity},
        };
        use kd_crypto::{DeviceIdentity, MemoryKnownPeers};

        struct Log(Arc<Mutex<Vec<u8>>>);
        impl std::io::Write for Log {
            fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
                self.0.lock().unwrap().write(bytes)
            }

            fn flush(&mut self) -> std::io::Result<()> {
                Ok(())
            }
        }

        let logs = Arc::new(Mutex::new(Vec::new()));
        let writer = logs.clone();
        let _subscriber = tracing::subscriber::set_default(
            tracing_subscriber::fmt()
                .with_ansi(false)
                .with_max_level(tracing::Level::WARN)
                .with_writer(move || Log(writer.clone()))
                .finish(),
        );
        let local = tokio::task::LocalSet::new();
        local
            .run_until(async {
                let (a, b) = kd_testkit::memory_link_pair(Default::default()).unwrap();
                let host_key = DeviceIdentity::from_seed([1; 32]);
                let viewer_key = DeviceIdentity::from_seed([2; 32]);
                let mut host_peers = MemoryKnownPeers::new();
                let mut viewer_peers = MemoryKnownPeers::new();
                let (host, viewer) = tokio::join!(
                    SecureSession::establish(
                        a,
                        Role::Device,
                        SessionIdentity {
                            key: &host_key,
                            id: "host",
                            name: "Host"
                        },
                        ExpectedPeer {
                            id: "viewer",
                            public_key: Some(viewer_key.public_identity())
                        },
                        &mut host_peers
                    ),
                    SecureSession::establish(
                        b,
                        Role::Controller,
                        SessionIdentity {
                            key: &viewer_key,
                            id: "viewer",
                            name: "Viewer"
                        },
                        ExpectedPeer {
                            id: "host",
                            public_key: Some(host_key.public_identity())
                        },
                        &mut viewer_peers
                    ),
                );
                let (host, viewer) = (host.unwrap(), viewer.unwrap());
                viewer.update_permissions(vec![Permission::View]);
                let (video, _host_read) = host.open_channel(ChannelKind::Video).await.unwrap();
                let (_, _viewer_write, reader) = viewer.accept_channel().await.unwrap();
                let (incoming, mut received) = mpsc::channel(8);
                let (_selected, selection) = watch::channel(None);
                let (_hidden, hidden) = watch::channel(HashSet::new());
                let (entered, decoding) = tokio::sync::oneshot::channel();
                let (release, released) = std::sync::mpsc::channel();
                let blocked = Mutex::new(Some(Block {
                    entered,
                    release: released,
                }));
                let task = tokio::task::spawn_local(async move {
                    let codecs = VideoCodecs::new(vec![Codec::H264, Codec::Vp9], false, false);
                    #[cfg(feature = "recording")]
                    let recording =
                        crate::runtime::recording::RecordingControl::new(&viewer, false);
                    receive(
                        (1, reader),
                        &viewer,
                        &codecs,
                        (
                            &incoming,
                            broadcast::channel(1).0,
                            Arc::default(),
                            Arc::default(),
                            Arc::new(DecoderResources::new(&viewer)),
                        ),
                        (selection, hidden),
                        #[cfg(feature = "recording")]
                        recording,
                        |codec, software_only, target| {
                            let block = blocked.lock().unwrap().take();
                            async move {
                                if codec == Codec::H264 {
                                    assert!(!software_only);
                                    assert!(
                                        block.is_some(),
                                        "a timed-out decoder must not be retried"
                                    );
                                    Ok(StreamDecoder::threaded(codec, move || {
                                        Ok((
                                            Box::new(BlockingDecoder {
                                                decode: block,
                                                drop: None,
                                            }),
                                            true,
                                        ))
                                    })
                                    .await?)
                                } else {
                                    assert!(software_only);
                                    StreamDecoder::create(codec, software_only, target).await
                                }
                            }
                        },
                    )
                    .await
                });

                tokio::time::timeout(Duration::from_secs(6), async {
                    for pts in 1..=2 {
                        video
                            .send(message(Payload::VideoFrame(frame(
                                pts,
                                Codec::H264,
                                pts == 1,
                            ))))
                            .await
                            .unwrap();
                    }
                    let Some(Inbound::Frame(delivery)) = received.recv().await else {
                        panic!("expected H.264 output");
                    };
                    assert_eq!(delivery.take().codec, Codec::H264);
                    decoding.await.unwrap();
                    local_heartbeat().await;
                    assert!(received.is_empty(), "the blocked call is still waiting");
                    assert!(matches!(received.recv().await, Some(Inbound::Dropped)));
                    assert_eq!(
                        host.recv_control().await.unwrap().payload,
                        Some(Payload::VideoFeedback(decoder_rejection(1, Codec::H264)))
                    );

                    let mut replacement = frame(3, Codec::Vp9, true);
                    replacement.data = vp9_keyframe();
                    video
                        .send(message(Payload::VideoFrame(replacement)))
                        .await
                        .unwrap();
                    let Some(Inbound::Frame(delivery)) = received.recv().await else {
                        panic!("expected VP9 output");
                    };
                    assert_eq!(delivery.take().codec, Codec::Vp9);
                })
                .await
                .unwrap();
                release.send(()).unwrap();
                task.abort();
                assert!(task.await.unwrap_err().is_cancelled());
            })
            .await;

        let logs = logs.lock().unwrap();
        let warnings = std::str::from_utf8(&logs)
            .unwrap()
            .lines()
            .filter(|line| line.contains("video decoder timed out"))
            .collect::<Vec<_>>();
        assert_eq!(warnings.len(), 1);
        assert!(
            warnings[0].contains("WARN")
                && warnings[0].contains("codec=H264")
                && warnings[0].contains("hardware=true")
        );
    }

    #[cfg(all(feature = "screen", not(any(target_os = "android", target_os = "ios"))))]
    fn vp9_keyframe() -> Vec<u8> {
        let config = kd_codec::EncoderConfig {
            width: 2,
            height: 2,
            ..Default::default()
        };
        let mut encoder = kd_codec::create_encoder(kd_codec::CodecKind::Vp9, config).unwrap();
        let pixels = DecodedFrame::new(2, 2, 3).unwrap();
        encoder
            .encode(&pixels.as_raw(), true)
            .unwrap()
            .remove(0)
            .data
    }

    #[tokio::test(start_paused = true)]
    async fn decoder_can_buffer_several_inputs_before_showing_a_frame() {
        let (mut decoder, _) = fake(2, true);
        for pts in 1..=4 {
            let output = decoder
                .submit(frame(pts, Codec::H264, pts == 1), WallClock::now())
                .await
                .unwrap();
            if pts < 3 {
                assert!(output.is_none());
            } else {
                let output = output.unwrap();
                assert_eq!(output.pixels.geometry().2, (pts - 2) as i64);
                assert_eq!(output.bytes, (pts - 2) as usize);
            }
            assert!(decoder.lag(Instant::now(), DecodeTarget::Cpu).is_none());
            tokio::time::advance(Duration::from_millis(33)).await;
        }
        // A decoder that continues to hold the tail of a now-static screen
        // must be replaced even if it already displayed some frames.
        assert!(decoder.poll().await.unwrap().is_none());
        tokio::time::advance(MAX_DECODE_LAG).await;
        assert!(decoder.lag(Instant::now(), DecodeTarget::Cpu).is_some());
    }

    #[tokio::test(start_paused = true)]
    async fn stuck_decoder_requests_each_compatible_fallback_at_most_once() {
        let (mut decoder, _) = fake(usize::MAX, true);
        for pts in 1..=4 {
            assert!(
                decoder
                    .submit(frame(pts, Codec::H264, pts == 1), WallClock::now())
                    .await
                    .unwrap()
                    .is_none()
            );
            assert!(decoder.lag(Instant::now(), DecodeTarget::Cpu).is_none());
            tokio::time::advance(Duration::from_millis(40)).await;
        }
        let failure = decoder
            .lag(Instant::now(), DecodeTarget::Cpu)
            .expect("no output within the lag budget");
        let codecs = VideoCodecs::new(vec![Codec::H264, Codec::Vp9, Codec::Vp8], false, false);
        assert!(codecs.accept(&frame(5, Codec::Vp9, true), || true).is_err());
        let feedback = codecs.reject(Codec::H264, 1, &failure).unwrap().unwrap();
        assert_eq!(
            feedback,
            wire::VideoFeedback {
                display_id: 1,
                rejected_codec: Some(Codec::H264 as i32),
                ..Default::default()
            }
        );
        assert_eq!(codecs.retry_requests(), [feedback]);
        assert!(codecs.reject(Codec::H264, 1, &failure).unwrap().is_none());
        assert_eq!(
            codecs
                .accept(&frame(5, Codec::H264, false), || true)
                .unwrap(),
            None
        );
        assert!(
            codecs
                .accept(&frame(6, Codec::Vp9, false), || true)
                .is_err()
        );
        assert_eq!(
            codecs.accept(&frame(7, Codec::Vp9, true), || true).unwrap(),
            Some(Codec::Vp9)
        );
        assert_eq!(
            codecs
                .accept(&frame(8, Codec::H264, true), || true)
                .unwrap(),
            None
        );
        assert!(codecs.reject(Codec::Vp9, 1, &failure).unwrap().is_some());
        assert_eq!(
            codecs.accept(&frame(9, Codec::Vp8, true), || true).unwrap(),
            Some(Codec::Vp8)
        );
        assert!(matches!(
            codecs.reject(Codec::Vp8, 1, &failure),
            Err(Error::VideoDecode(_))
        ));
    }

    #[test]
    fn codec_changes_wait_for_a_keyframe_and_keep_display_streams_independent() {
        let codecs = VideoCodecs::new(vec![Codec::Vp9, Codec::H264, Codec::Vp8], false, true);
        assert_eq!(
            codecs.accept(&frame(1, Codec::Vp9, true), || true).unwrap(),
            Some(Codec::Vp9)
        );
        assert_eq!(
            codecs
                .accept(&frame(2, Codec::H264, false), || true)
                .unwrap(),
            None
        );
        let second = wire::VideoFrame {
            display_id: 2,
            ..frame(3, Codec::H264, true)
        };
        assert_eq!(codecs.accept(&second, || true).unwrap(), Some(Codec::H264));
        assert_eq!(
            codecs
                .accept(&frame(4, Codec::Vp9, false), || true)
                .unwrap(),
            Some(Codec::Vp9)
        );
        assert_eq!(codecs.current(2), Some(Codec::H264));
        let automatic = wire::VideoFrame {
            display_id: 2,
            ..frame(5, Codec::Vp9, true)
        };
        assert_eq!(
            codecs.accept(&automatic, || true).unwrap(),
            Some(Codec::Vp9)
        );
        assert!(codecs.accept(&frame(6, Codec::Av1, true), || true).is_err());
    }

    #[tokio::test(start_paused = true)]
    async fn responsive_decoder_stays_current_during_an_idle_display() {
        let (mut decoder, _) = fake(0, true);
        for pts in 1..=3 {
            let output = decoder
                .submit(frame(pts, Codec::H264, pts == 1), WallClock::now())
                .await
                .unwrap()
                .unwrap();
            assert_eq!(output.pixels.geometry().2, pts as i64);
            assert!(!decoder.waiting());
            tokio::time::advance(MAX_DECODE_LAG).await;
            assert!(decoder.lag(Instant::now(), DecodeTarget::Cpu).is_none());
        }
    }

    #[tokio::test]
    async fn pending_depth_matches_decoder_delay_and_resets_on_rebuild() {
        for can_poll in [false, true] {
            let metrics = crate::runtime::diagnostics::DecodePending::default();
            let mut pending = metrics.stream(1);
            let (mut decoder, _) = fake(4, can_poll);
            for pts in 1..=8 {
                decoder
                    .submit(frame(pts, Codec::H264, pts == 1), WallClock::now())
                    .await
                    .unwrap();
                pending.record(decoder.pending_frames());
            }
            assert_eq!(metrics.take_max(), 4);
            assert_eq!(metrics.take_max(), 4, "idle decoder still has four frames");

            (decoder, _) = fake(0, can_poll);
            decoder
                .submit(frame(9, Codec::H264, true), WallClock::now())
                .await
                .unwrap();
            pending.record(decoder.pending_frames());
            assert_eq!(metrics.take_max(), 4, "retain the peak before rebuild");
            assert_eq!(
                metrics.take_max(),
                0,
                "each packet now outputs its own frame"
            );
        }
    }

    #[tokio::test(start_paused = true)]
    async fn polls_and_presents_the_latest_output_without_another_input() {
        let (mut decoder, tail_ready) = fake(3, true);
        for pts in 1..=2 {
            assert!(
                decoder
                    .submit(frame(pts, Codec::H264, pts == 1), WallClock::now())
                    .await
                    .unwrap()
                    .is_none()
            );
        }
        assert_eq!(decoder.pending_frames(), 2);
        tokio::time::advance(OUTPUT_POLL).await;
        tail_ready.store(true, Ordering::Relaxed);
        assert_eq!(
            decoder.poll().await.unwrap().unwrap().pixels.geometry().2,
            2
        );
        assert_eq!(decoder.pending_frames(), 0);
        assert!(!decoder.waiting());
        tokio::time::advance(MAX_DECODE_LAG).await;
        assert!(decoder.lag(Instant::now(), DecodeTarget::Cpu).is_none());
    }

    #[tokio::test(start_paused = true)]
    async fn gpu_output_timeouts_retire_frames_and_keep_newer_inputs_pending() {
        struct ScriptedDecoder(VecDeque<kd_codec::Result<Option<DecodedFrame>>>);

        impl VideoDecoder for ScriptedDecoder {
            fn decode(&mut self, _: &EncodedPacket) -> kd_codec::Result<Option<DecodedFrame>> {
                self.poll()
            }

            fn buffers_frames(&self) -> bool {
                true
            }

            fn poll(&mut self) -> kd_codec::Result<Option<DecodedFrame>> {
                self.0.pop_front().expect("scripted output")
            }
        }

        let target = DecodeTarget::D3d11(0);
        let mut decoder = StreamDecoder::new(
            Codec::H264,
            Box::new(ScriptedDecoder(VecDeque::from([
                Ok(None),
                Ok(None),
                Err(kd_codec::Error::DecodeOutputTimedOut { pts: 1 }),
                Err(kd_codec::Error::DecodeOutputTimedOut { pts: 2 }),
                Ok(Some(DecodedFrame::new(2, 2, 3).unwrap())),
            ]))),
        );
        for pts in 1..=2 {
            assert!(
                decoder
                    .submit(frame(pts, Codec::H264, pts == 1), WallClock::now())
                    .await
                    .unwrap()
                    .is_none()
            );
        }

        tokio::time::advance(Duration::from_millis(250)).await;
        let received_at = WallClock::now();
        assert!(matches!(
            decoder
                .submit(frame(3, Codec::H264, false), received_at)
                .await,
            Err(Error::Codec(kd_codec::Error::DecodeOutputTimedOut {
                pts: 1
            }))
        ));
        assert_eq!(decoder.pending_frames(), 2);
        assert!(decoder.lag(Instant::now(), target).is_none());

        tokio::time::advance(Duration::from_millis(250)).await;
        assert!(matches!(
            decoder.poll().await,
            Err(Error::Codec(kd_codec::Error::DecodeOutputTimedOut {
                pts: 2
            }))
        ));
        assert_eq!(decoder.pending_frames(), 1);
        assert!(decoder.lag(Instant::now(), target).is_none());
        tokio::time::advance(MAX_DECODE_LAG).await;
        assert!(decoder.lag(Instant::now(), target).is_some());

        let output = decoder.poll().await.unwrap().unwrap();
        assert_eq!(output.pixels.geometry().2, 3);
        assert_eq!(output.received_at, received_at);
        assert!(!decoder.waiting());
    }

    #[tokio::test]
    async fn stalled_presentation_coalesces_outputs_after_decoding_every_packet() {
        let (mut decoder, _) = fake(0, false);
        let latest_pts = Arc::new(AtomicI64::new(i64::MIN));
        let target = Arc::default();
        let slot = Arc::new(FrameSlot::default());
        let mut notification = None;
        let mut first = None;
        for pts in 1..=4 {
            let output = decoder
                .submit(frame(pts, Codec::H264, pts == 1), WallClock::now())
                .await
                .unwrap()
                .unwrap();
            assert_eq!(output.pixels.geometry().2, pts as i64);
            latest_pts.store(pts as i64, Ordering::Release);
            let frame = Arc::new(PresentationFrame::new(
                1,
                0,
                output,
                latest_pts.clone(),
                Arc::clone(&target),
            ));
            if pts == 1 {
                first = Some(frame.clone());
            }
            let totals = DecodeTotals {
                frames: 1,
                bytes: frame.encoded_bytes as u64,
                decode_us: 1,
            };
            let ready = slot.publish(FrameArrival {
                channel: 1,
                codec: Codec::H264,
                frame,
                workspace_input_id: 0,
                totals,
            });
            if pts == 1 {
                notification = ready;
            } else {
                assert!(ready.is_none());
            }
        }
        assert!(!first.unwrap().is_latest());
        let arrival = notification.unwrap().take();
        assert!(arrival.frame.is_latest());
        assert_eq!(arrival.frame.pts_us, 4);
        assert_eq!(arrival.totals.frames, 4);
        assert_eq!(arrival.totals.bytes, 10);
        assert_eq!(arrival.totals.decode_us, 4);
        assert_eq!(decoder.pending_frames(), 0);
    }

    #[tokio::test(start_paused = true)]
    async fn a_host_that_ignores_feedback_has_a_bounded_wait() {
        let codecs = VideoCodecs::new(vec![Codec::H264, Codec::Vp9], false, false);
        codecs
            .reject(
                Codec::H264,
                1,
                &kd_codec::Error::UnsupportedCodec(kd_codec::CodecKind::H264),
            )
            .unwrap();
        assert!(codecs.check_timeouts(|_| true).is_ok());
        tokio::time::advance(SWITCH_TIMEOUT).await;
        assert!(matches!(
            codecs.check_timeouts(|_| true),
            Err(Error::VideoDecode(_))
        ));
    }
}
