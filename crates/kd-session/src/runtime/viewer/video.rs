use std::{
    collections::{HashMap, HashSet, VecDeque},
    sync::Mutex,
    time::{Duration, Instant as WallClock},
};

use kd_codec::{DecodedFrame, EncodedPacket, VideoDecoder};
use kd_proto::v1::{self as wire, Codec, Permission, session_message::Payload};
use tokio::{
    sync::{mpsc, watch},
    time::Instant,
};

use super::{Inbound, MessageReceiver, PresentedFrame, SecureSession, message};
use crate::{
    Error, Result,
    runtime::{
        codec_kind,
        codec_worker::{CODEC_TIMEOUT, SessionCodec, uses_media_foundation},
        media::decoder_rejection,
    },
};
use kd_capture::popup_trace;

const MAX_DECODE_LAG: Duration = Duration::from_millis(150);
const OUTPUT_POLL: Duration = Duration::from_millis(5);
const SWITCH_TIMEOUT: Duration = Duration::from_secs(3);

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
    bytes: usize,
    at: Instant,
    received_at: WallClock,
}

struct Output {
    pixels: DecodedFrame,
    bytes: usize,
    decode_time: Duration,
    decoded_at: WallClock,
    received_at: WallClock,
}

#[derive(Default)]
struct BufferedFrames {
    first_input: Option<Instant>,
    last_output: Option<i64>,
    waiting: VecDeque<Submitted>,
}

impl BufferedFrames {
    fn take(&mut self, codec: Codec, pixels: &DecodedFrame) -> kd_codec::Result<Option<Submitted>> {
        if self.last_output.is_some_and(|pts| pixels.pts <= pts) {
            return Ok(None);
        }
        while self
            .waiting
            .front()
            .is_some_and(|input| input.pts < pixels.pts)
        {
            self.waiting.pop_front();
        }
        let input = self
            .waiting
            .pop_front()
            .filter(|input| input.pts == pixels.pts)
            .ok_or(kd_codec::Error::InvalidFrame(
                "decoder returned an unknown timestamp",
            ))?;
        if (pixels.width, pixels.height) != input.dimensions {
            return Err(kd_codec::Error::InvalidFrame(
                "decoded dimensions disagree with metadata",
            ));
        }
        if self.last_output.replace(pixels.pts).is_none()
            && let Some(first) = self.first_input
        {
            tracing::info!(target: "kd_codec", ?codec, elapsed_ms = first.elapsed().as_millis(),
                "decoded first video frame");
        }
        Ok(Some(input))
    }

    fn lag(&self, now: Instant) -> Option<kd_codec::Error> {
        let oldest = self.waiting.front()?;
        let elapsed = now.saturating_duration_since(oldest.at);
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

pub(super) struct StreamDecoder {
    codec: Codec,
    decoder: SessionCodec<Box<dyn VideoDecoder>>,
    hardware: bool,
    buffered: Option<BufferedFrames>,
    pending_frames: usize,
}

impl StreamDecoder {
    pub(super) async fn create(codec: Codec, software_only: bool) -> Result<Self> {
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
            Ok((kd_codec::create_decoder_with_info(info)?, info.hardware))
        })
        .await;
        if let Err(error @ kd_codec::Error::WorkerTimedOut { .. }) = &decoder {
            tracing::warn!(target: "kd_codec", ?codec, %error, "video decoder initialization timed out");
        }
        Ok(decoder?)
    }

    fn new(codec: Codec, decoder: Box<dyn VideoDecoder>) -> Self {
        let buffered = decoder.buffers_frames().then(BufferedFrames::default);
        Self {
            codec,
            decoder: SessionCodec::Inline(decoder),
            hardware: false,
            buffered,
            pending_frames: 0,
        }
    }

    async fn threaded(
        codec: Codec,
        initialize: impl FnOnce() -> kd_codec::Result<(Box<dyn VideoDecoder>, bool)> + Send + 'static,
    ) -> kd_codec::Result<Self> {
        let (decoder, (buffered, hardware)) =
            SessionCodec::start("initialize video decoder", CODEC_TIMEOUT, move || {
                let (decoder, hardware) = initialize()?;
                let buffered = decoder.buffers_frames();
                Ok((decoder, (buffered, hardware)))
            })
            .await?;
        Ok(Self {
            codec,
            decoder,
            hardware,
            buffered: buffered.then(BufferedFrames::default),
            pending_frames: 0,
        })
    }

    async fn decode(
        &mut self,
        operation: &'static str,
        call: impl FnOnce(&mut dyn VideoDecoder) -> kd_codec::Result<Option<DecodedFrame>>
        + Send
        + 'static,
    ) -> kd_codec::Result<(Option<DecodedFrame>, WallClock)> {
        let result = self
            .decoder
            .call(operation, move |decoder| {
                call(decoder.as_mut()).map(|pixels| (pixels, WallClock::now()))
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
            bytes: frame.data.len(),
            at: Instant::now(),
            received_at,
        };
        let packet = EncodedPacket {
            data: frame.data,
            keyframe: frame.keyframe,
            pts: input.pts,
        };
        let (pixels, decoded_at) = self
            .decode("decode video", move |decoder| decoder.decode(&packet))
            .await?;
        let decode_time = decoded_at.duration_since(start);
        if let Some(buffered) = &mut self.buffered {
            buffered.first_input.get_or_insert(input.at);
            // Startup timing includes configure/start. Allow a full output
            // budget after the first packet has made it through startup.
            buffered.waiting.push_back(Submitted {
                at: Instant::now(),
                ..input
            });
            return buffered_output(buffered, self.codec, pixels, start, decoded_at);
        }
        let Some(pixels) = pixels else {
            self.pending_frames = self.pending_frames.saturating_add(1);
            return Ok(None);
        };
        // Each call submits one packet and returns at most one frame.
        if (pixels.width, pixels.height) != input.dimensions {
            return Err(Error::Protocol("decoded dimensions disagree with metadata"));
        }
        Ok(Some(Output {
            pixels,
            bytes: input.bytes,
            decode_time,
            decoded_at,
            received_at,
        }))
    }

    async fn poll(&mut self) -> Result<Option<Output>> {
        let start = WallClock::now();
        let (pixels, decoded_at) = self
            .decode("poll video decoder", |decoder| decoder.poll())
            .await?;
        buffered_output(
            self.buffered.as_mut().expect("buffered decoder"),
            self.codec,
            pixels,
            start,
            decoded_at,
        )
    }

    fn waiting(&self) -> bool {
        self.buffered
            .as_ref()
            .is_some_and(|buffered| !buffered.waiting.is_empty())
    }

    fn pending_frames(&self) -> usize {
        self.buffered
            .as_ref()
            .map_or(self.pending_frames, |buffered| buffered.waiting.len())
    }

    fn lag(&self, now: Instant) -> Option<kd_codec::Error> {
        self.buffered.as_ref()?.lag(now)
    }
}

fn buffered_output(
    buffered: &mut BufferedFrames,
    codec: Codec,
    pixels: Option<DecodedFrame>,
    started: WallClock,
    decoded_at: WallClock,
) -> Result<Option<Output>> {
    let Some(pixels) = pixels else {
        return Ok(None);
    };
    Ok(buffered.take(codec, &pixels)?.map(|input| Output {
        pixels,
        bytes: input.bytes,
        decode_time: decoded_at.duration_since(started),
        decoded_at,
        received_at: input.received_at,
    }))
}

pub(super) async fn receive<F: Future<Output = Result<StreamDecoder>> + Send>(
    (channel, mut receiver): (usize, MessageReceiver),
    session: &SecureSession,
    codecs: &VideoCodecs,
    incoming: &mpsc::Sender<Inbound>,
    (mut selection, mut hidden): (
        watch::Receiver<Option<Vec<u64>>>,
        watch::Receiver<HashSet<u64>>,
    ),
    #[cfg(feature = "recording")] recording: super::super::recording::RecordingControl,
    create_decoder: impl Fn(Codec, bool) -> F + Send,
) -> Result<()> {
    let control = session.control_sender();
    let generation = receiver.video_generation();
    let measurement = session.video_timing().and_then(|timing| {
        timing
            .measurement
            .as_ref()
            .map(|observer| (observer, timing.origin))
    });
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
    loop {
        let waiting = decoder.as_ref().is_some_and(StreamDecoder::waiting);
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
                #[cfg(feature = "recording")]
                if (!codecs.separate || workspace_input_id != 0
                    || selection.borrow().as_ref().and_then(|ids| ids.first()).copied() == Some(frame.display_id))
                    && recording.video(&frame, WallClock::now())? {
                    control.send(message(Payload::KeyframeRequest(wire::KeyframeRequest { display_id: frame.display_id }))).await?;
                }
                let _decode = session.timings().decode.start();
                if let Some(active) = &mut decoder {
                    active.submit(frame, received_at).await
                } else {
                    match create_decoder(codec, codecs.software_only(frame.display_id)).await {
                        Ok(created) => {
                            tracing::debug!(display_id = frame.display_id, ?codec,
                                hardware = created.hardware, "video decoder started");
                            decoder.insert(created).submit(frame, received_at).await
                        }
                        Err(error) => Err(error),
                    }
                }
            }
            _ = tokio::time::sleep(OUTPUT_POLL), if waiting => {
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
                if let Some(active) = &decoder {
                    decode_pending.record(active.pending_frames());
                }
                if let Some(Output {
                    pixels,
                    bytes,
                    decode_time,
                    decoded_at,
                    received_at,
                }) = output
                {
                    can_retry = true;
                    if let Some((observer, _)) = measurement {
                        observer.decoded(display_id, pixels.pts, decoded_at, received_at);
                    }
                    if !traced_popup
                        && popup_trace::enabled()
                        && popup_trace::in_i420(
                            pixels.width.div_ceil(2) as usize,
                            &pixels.planes[1],
                            &pixels.planes[2],
                            pixels.strides[1],
                            pixels.strides[2],
                        )
                    {
                        traced_popup = true;
                        tracing::info!(
                            stream_id = display_id,
                            pts_us = pixels.pts,
                            video_received_us = popup_trace::uptime_us(received_at),
                            decoded_us = popup_trace::uptime_us(decoded_at),
                            "app view popup video decoded"
                        );
                    }
                    incoming
                        .send(Inbound::Frame {
                            channel,
                            generation,
                            codec,
                            frame: PresentedFrame {
                                display_id,
                                path_generation: generation,
                                pixels,
                                decode_time,
                                decoded_at,
                                encoded_bytes: bytes,
                            },
                            workspace_input_id,
                        })
                        .await
                        .map_err(|_| Error::Closed)?;
                }
                decoder
                    .as_ref()
                    .and_then(|decoder| decoder.lag(Instant::now()))
            }
            Err(Error::Codec(error)) => Some(error),
            Err(error) => return Err(error),
        };
        if let Some(error) = failure {
            decode_pending.record(0);
            let synchronous = decoder
                .take()
                .is_some_and(|decoder| decoder.buffered.is_none());
            if !session.permissions().contains(&Permission::View) {
                continue;
            }
            incoming
                .send(Inbound::Dropped)
                .await
                .map_err(|_| Error::Closed)?;
            if synchronous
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
                        &incoming,
                        (selection, hidden),
                        #[cfg(feature = "recording")]
                        recording,
                        |codec, software_only| {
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
                                    StreamDecoder::create(codec, software_only).await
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
                    assert!(matches!(
                        received.recv().await,
                        Some(Inbound::Frame {
                            codec: Codec::H264,
                            ..
                        })
                    ));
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
                    assert!(matches!(
                        received.recv().await,
                        Some(Inbound::Frame {
                            codec: Codec::Vp9,
                            ..
                        })
                    ));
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
                assert_eq!(output.pixels.pts, (pts - 2) as i64);
                assert_eq!(output.bytes, (pts - 2) as usize);
            }
            assert!(decoder.lag(Instant::now()).is_none());
            tokio::time::advance(Duration::from_millis(33)).await;
        }
        // A decoder that continues to hold the tail of a now-static screen
        // must be replaced even if it already displayed some frames.
        assert!(decoder.poll().await.unwrap().is_none());
        tokio::time::advance(MAX_DECODE_LAG).await;
        assert!(decoder.lag(Instant::now()).is_some());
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
            assert!(decoder.lag(Instant::now()).is_none());
            tokio::time::advance(Duration::from_millis(40)).await;
        }
        let failure = decoder
            .lag(Instant::now())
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
            assert_eq!(output.pixels.pts, pts as i64);
            assert!(!decoder.waiting());
            tokio::time::advance(MAX_DECODE_LAG).await;
            assert!(decoder.lag(Instant::now()).is_none());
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
        assert_eq!(decoder.poll().await.unwrap().unwrap().pixels.pts, 2);
        assert_eq!(decoder.pending_frames(), 0);
        assert!(!decoder.waiting());
        tokio::time::advance(MAX_DECODE_LAG).await;
        assert!(decoder.lag(Instant::now()).is_none());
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
