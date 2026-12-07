//! Media Foundation transforms run on an owned MTA thread, including teardown.

use std::{
    mem::ManuallyDrop,
    ptr, slice,
    sync::mpsc,
    thread,
    time::{Duration, Instant},
};

use windows::{
    Win32::{
        Foundation::E_POINTER,
        Media::MediaFoundation::*,
        System::{
            Com::{COINIT_MULTITHREADED, CoInitializeEx, CoTaskMemFree, CoUninitialize},
            Variant::VARIANT,
        },
    },
    core::{GUID, HRESULT, IUnknown, Interface, Ref, implement},
};

use crate::{
    CodecInfo, CodecKind, DecodedFrame, EncodedPacket, EncoderConfig, Error, RawFrame, Result,
    VideoDecoder, VideoEncoder,
    native::{self, EncoderState},
};

const WORKER_TIMEOUT: Duration = Duration::from_secs(5);
const SOFTWARE_H264_BURST_US: i64 = 1_000_000;

// A synchronous MFT can ask for input while a frame is still being decoded.
const DECODE_OUTPUT_POLL_INTERVAL: Duration = Duration::from_millis(1);
const DECODE_OUTPUT_WAIT_LIMIT: Duration = Duration::from_millis(100);

fn error(operation: &'static str, value: impl std::fmt::Display) -> Error {
    Error::Codec {
        operation,
        message: value.to_string(),
    }
}

fn mf<T>(operation: &'static str, result: windows::core::Result<T>) -> Result<T> {
    result.map_err(|value| error(operation, value))
}

struct Runtime;
impl Runtime {
    fn new() -> Result<Self> {
        // SAFETY: each runtime is created and destroyed on one new MTA thread.
        unsafe {
            mf(
                "initialize COM",
                CoInitializeEx(None, COINIT_MULTITHREADED).ok(),
            )?;
            if let Err(value) = MFStartup(MF_VERSION, MFSTARTUP_FULL) {
                CoUninitialize();
                return Err(error("start Media Foundation", value));
            }
        }
        Ok(Self)
    }
}
impl Drop for Runtime {
    fn drop(&mut self) {
        // SAFETY: all transforms have been released before the runtime guard.
        unsafe {
            let _ = MFShutdown();
            CoUninitialize();
        }
    }
}

fn subtype(kind: CodecKind) -> GUID {
    match kind {
        CodecKind::H264 => MFVideoFormat_H264,
        CodecKind::H265 => MFVideoFormat_HEVC,
        CodecKind::Av1 => MFVideoFormat_AV1,
        _ => GUID::zeroed(),
    }
}

struct Activations {
    pointer: *mut Option<IMFActivate>,
    count: u32,
}
impl Activations {
    fn new(info: CodecInfo, encoding: bool) -> Result<Self> {
        let compressed = MFT_REGISTER_TYPE_INFO {
            guidMajorType: MFMediaType_Video,
            guidSubtype: subtype(info.kind),
        };
        let raw = MFT_REGISTER_TYPE_INFO {
            guidMajorType: MFMediaType_Video,
            guidSubtype: MFVideoFormat_NV12,
        };
        let category = if encoding {
            MFT_CATEGORY_VIDEO_ENCODER
        } else {
            MFT_CATEGORY_VIDEO_DECODER
        };
        let flags = (if info.hardware {
            MFT_ENUM_FLAG_HARDWARE
        } else {
            MFT_ENUM_FLAG_SYNCMFT
        }) | MFT_ENUM_FLAG_SORTANDFILTER;
        let mut result = Self {
            pointer: ptr::null_mut(),
            count: 0,
        };
        // SAFETY: filters and output storage are live; the returned COM array
        // is released, element by element, through the guard below.
        unsafe {
            mf(
                "enumerate transforms",
                MFTEnumEx(
                    category,
                    flags,
                    Some(if encoding { &raw } else { &compressed }),
                    Some(if encoding { &compressed } else { &raw }),
                    &mut result.pointer,
                    &mut result.count,
                ),
            )?;
        }
        Ok(result)
    }

    fn values(&self) -> &[Option<IMFActivate>] {
        if self.pointer.is_null() {
            return &[];
        }
        // SAFETY: MFTEnumEx returned count initialized COM slots in this array.
        unsafe { slice::from_raw_parts(self.pointer, self.count as usize) }
    }
}
impl Drop for Activations {
    fn drop(&mut self) {
        if !self.pointer.is_null() {
            // SAFETY: drop the returned owning COM pointers, then their array.
            unsafe {
                ptr::drop_in_place(ptr::slice_from_raw_parts_mut(
                    self.pointer,
                    self.count as usize,
                ));
                CoTaskMemFree(Some(self.pointer.cast()));
            }
        }
    }
}

pub(crate) fn encoders() -> Vec<CodecInfo> {
    probe(true)
}
pub(crate) fn decoders() -> Vec<CodecInfo> {
    probe(false)
}

fn probe(encoding: bool) -> Vec<CodecInfo> {
    let (sender, receiver) = mpsc::channel();
    let Ok(_probe) = thread::Builder::new()
        .name("video-codec-probe".into())
        .spawn(move || {
            let Ok(_runtime) = Runtime::new() else {
                return;
            };
            for kind in [CodecKind::H264, CodecKind::H265, CodecKind::Av1] {
                for hardware in [true, false] {
                    // Only the system H.264 encoder is offered as a software fallback.
                    // AV1 software decoding belongs to dav1d, never an enumerated MFT.
                    if !hardware
                        && (kind == CodecKind::Av1 || (encoding && kind != CodecKind::H264))
                    {
                        continue;
                    }
                    let info = CodecInfo { kind, hardware };
                    let config = encoding.then(EncoderConfig::default);
                    if let Ok(mut transform) = Transform::new(info, config) {
                        let usable = if encoding {
                            let mut pixels = vec![128; 1280 * 720 * 3 / 2];
                            pixels[..1280 * 720].fill(16);
                            transform
                                .encode(&pixels, 0, true)
                                .is_ok_and(|packets| !packets.is_empty())
                        } else {
                            true
                        };
                        if usable && sender.send(info).is_err() {
                            return;
                        }
                    }
                }
            }
        })
    else {
        return Vec::new();
    };
    let deadline = Instant::now() + WORKER_TIMEOUT;
    let mut codecs = Vec::new();
    while let Ok(info) = receiver.recv_timeout(deadline.saturating_duration_since(Instant::now())) {
        codecs.push(info);
    }
    codecs
}

enum Command {
    Encode(Vec<u8>, i64, bool),
    Decode(EncodedPacket),
    Bitrate(u32),
    Framerate(u32),
}
enum Response {
    Packets(Vec<EncodedPacket>),
    Frame(Option<DecodedFrame>),
    Changed,
}
struct Request {
    command: Command,
    result: mpsc::SyncSender<Result<Response>>,
}

struct Worker {
    // Closing this channel lets the owner MTA tear down the transform. Its
    // thread is detached because teardown itself can block inside the driver.
    sender: mpsc::Sender<Request>,
}
impl Worker {
    fn new(info: CodecInfo, config: Option<EncoderConfig>) -> Result<Self> {
        let (sender, receiver) = mpsc::channel::<Request>();
        let (ready, initialized) = mpsc::sync_channel(1);
        thread::Builder::new()
            .name("video-codec".into())
            .spawn(move || {
                let runtime = Runtime::new();
                let mut transform = match runtime
                    .as_ref()
                    .map_err(|value| error("codec runtime", value))
                    .and_then(|_| Transform::new(info, config))
                {
                    Ok(value) => {
                        if ready.send(Ok(())).is_err() {
                            return;
                        }
                        value
                    }
                    Err(value) => {
                        let _ = ready.send(Err(value));
                        return;
                    }
                };
                for request in receiver {
                    let response = match request.command {
                        Command::Encode(bytes, pts, force) => {
                            transform.encode(&bytes, pts, force).map(Response::Packets)
                        }
                        Command::Decode(packet) => transform.decode(&packet).map(Response::Frame),
                        Command::Bitrate(bitrate) => {
                            transform.bitrate(bitrate).map(|()| Response::Changed)
                        }
                        Command::Framerate(framerate) => {
                            let config = EncoderConfig {
                                framerate,
                                ..transform.config.as_ref().expect("encoder worker").clone()
                            };
                            Transform::new(info, Some(config)).map(|updated| {
                                transform = updated;
                                Response::Changed
                            })
                        }
                    };
                    if request.result.send(response).is_err() {
                        break;
                    }
                }
                drop(transform);
                drop(runtime);
            })
            .map_err(|value| error("spawn codec worker", value))?;
        worker_reply(initialized, "start codec worker")?;
        Ok(Self { sender })
    }

    fn call(&self, command: Command) -> Result<Response> {
        let (result, receiver) = mpsc::sync_channel(1);
        self.sender
            .send(Request { command, result })
            .map_err(|value| error("codec worker", value))?;
        worker_reply(receiver, "codec worker call")
    }
}

fn worker_reply<T>(receiver: mpsc::Receiver<Result<T>>, operation: &'static str) -> Result<T> {
    match receiver.recv_timeout(WORKER_TIMEOUT) {
        Ok(result) => result,
        Err(mpsc::RecvTimeoutError::Timeout) => Err(Error::WorkerTimedOut { operation }),
        Err(value) => Err(error(operation, value)),
    }
}

pub(crate) struct Encoder {
    worker: Worker,
    state: EncoderState,
    bitrate_budget: Option<BitrateBudget>,
}

#[derive(Clone, Copy)]
struct BitrateBudget {
    pts: i64,
    credit_millibits: i64,
}

impl BitrateBudget {
    fn replenish(&mut self, pts: i64, bitrate_kbps: u32) {
        let rate = i64::from(bitrate_kbps);
        let elapsed = pts - self.pts;
        // Microseconds times kilobits per second gives thousandths of a bit.
        self.credit_millibits = self
            .credit_millibits
            .saturating_add(elapsed.saturating_mul(rate))
            .min(SOFTWARE_H264_BURST_US * rate);
        self.pts = pts;
    }
}

impl Encoder {
    pub(crate) fn new(info: CodecInfo, config: EncoderConfig) -> Result<Self> {
        if !matches!(
            info.kind,
            CodecKind::H264 | CodecKind::H265 | CodecKind::Av1
        ) || (!info.hardware && info.kind != CodecKind::H264)
        {
            return Err(Error::UnsupportedCodec(info.kind));
        }
        let state = EncoderState::new(config)?;
        let worker = Worker::new(info, Some(state.config.clone()))?;
        let bitrate_budget =
            (!info.hardware && info.kind == CodecKind::H264).then_some(BitrateBudget {
                pts: 0,
                credit_millibits: SOFTWARE_H264_BURST_US * i64::from(state.config.bitrate_kbps),
            });
        Ok(Self {
            worker,
            state,
            bitrate_budget,
        })
    }
}
impl VideoEncoder for Encoder {
    fn encode(&mut self, frame: &RawFrame<'_>, force_keyframe: bool) -> Result<Vec<EncodedPacket>> {
        let (relative, force) = self.state.prepare(frame, force_keyframe)?;
        let mut budget = self.bitrate_budget;
        // CBR can exceed its target at the H.264 QP limit. Skip input when
        // previous packets spent the budget, while allowing requested keyframes.
        let mut packets = if budget.as_mut().is_none_or(|budget| {
            budget.replenish(relative, self.state.config.bitrate_kbps);
            budget.credit_millibits >= 0 || force
        }) {
            let bytes = native::nv12(frame)?;
            let Response::Packets(packets) =
                self.worker.call(Command::Encode(bytes, relative, force))?
            else {
                unreachable!("encoder response")
            };
            packets
        } else {
            Vec::new()
        };
        if let Some(budget) = &mut budget {
            let bytes = packets
                .iter()
                .map(|packet| packet.data.len() as i64)
                .sum::<i64>();
            budget.credit_millibits = budget
                .credit_millibits
                .saturating_sub(bytes.saturating_mul(8_000));
        }
        self.bitrate_budget = budget;
        self.state.submitted(frame.pts, force);
        if packets.is_empty() && force {
            self.state.requested = true;
        }
        for packet in &mut packets {
            packet.pts = packet
                .pts
                .checked_add(self.state.first_pts.expect("submitted timestamp"))
                .ok_or(Error::InvalidPacket("encoded timestamp overflow"))?;
        }
        Ok(packets)
    }
    fn set_bitrate(&mut self, bitrate_kbps: u32) -> Result<()> {
        if self.state.config.bitrate_kbps == bitrate_kbps {
            return Ok(());
        }
        let config = EncoderConfig {
            bitrate_kbps,
            ..self.state.config.clone()
        };
        config.validate()?;
        self.worker.call(Command::Bitrate(bitrate_kbps))?;
        self.state.config = config;
        Ok(())
    }
    fn set_framerate(&mut self, framerate: u32) -> Result<()> {
        if self.state.config.framerate == framerate {
            return Ok(());
        }
        let config = EncoderConfig {
            framerate,
            ..self.state.config.clone()
        };
        config.validate()?;
        self.worker.call(Command::Framerate(framerate))?;
        self.state.config = config;
        self.state.requested = true;
        Ok(())
    }
    fn request_keyframe(&mut self) {
        self.state.requested = true;
    }
}

pub(crate) struct Decoder {
    worker: Worker,
}
impl Decoder {
    pub(crate) fn new(info: CodecInfo) -> Result<Self> {
        if !matches!(
            info.kind,
            CodecKind::H264 | CodecKind::H265 | CodecKind::Av1
        ) || (info.kind == CodecKind::Av1 && !info.hardware)
        {
            return Err(Error::UnsupportedCodec(info.kind));
        }
        Ok(Self {
            worker: Worker::new(info, None)?,
        })
    }
}
impl VideoDecoder for Decoder {
    fn decode(&mut self, packet: &EncodedPacket) -> Result<Option<DecodedFrame>> {
        if packet.data.is_empty() {
            return Err(Error::InvalidPacket("empty compressed data"));
        }
        let Response::Frame(frame) = self.worker.call(Command::Decode(packet.clone()))? else {
            unreachable!("decoder response")
        };
        Ok(frame)
    }
}

struct Transform {
    activation: IMFActivate,
    transform: IMFTransform,
    events: Option<TransformEvents>,
    input: u32,
    output: u32,
    need_input: u32,
    have_output: u32,
    info: CodecInfo,
    config: Option<EncoderConfig>,
    base_pts: Option<i64>,
    parameters: Vec<Vec<u8>>,
}

enum TransformOutput {
    Produced(Option<IMFSample>),
    NeedInput,
}

#[derive(Default)]
struct OutputDiagnostics {
    first: Option<OutputStatus>,
    renegotiated: bool,
}

struct OutputStatus {
    hresult: HRESULT,
    status: u32,
    buffer_status: u32,
}

struct MtaResult(IMFAsyncResult);

// SAFETY: MF invokes this callback on a multithreaded work queue. Its result
// stays within that COM apartment when handed to the transform's MTA worker.
unsafe impl Send for MtaResult {}

#[implement(IMFAsyncCallback)]
struct EventCallback(mpsc::SyncSender<MtaResult>);

impl IMFAsyncCallback_Impl for EventCallback_Impl {
    fn GetParameters(&self, flags: *mut u32, queue: *mut u32) -> windows::core::Result<()> {
        // SAFETY: these output parameters are supplied by Media Foundation.
        unsafe {
            *flags = 0;
            *queue = MFASYNC_CALLBACK_QUEUE_MULTITHREADED;
        }
        Ok(())
    }

    fn Invoke(&self, result: Ref<IMFAsyncResult>) -> windows::core::Result<()> {
        let result = result.as_ref().ok_or(E_POINTER)?;
        // At most one event request is outstanding. Never block the MF work queue.
        let _ = self.0.try_send(MtaResult(result.clone()));
        Ok(())
    }
}

struct TransformEvents {
    source: IMFMediaEventGenerator,
    callback: IMFAsyncCallback,
    results: mpsc::Receiver<MtaResult>,
    pending: bool,
}

impl TransformEvents {
    fn new(source: IMFMediaEventGenerator) -> Self {
        let (ready, results) = mpsc::sync_channel(1);
        Self {
            source,
            callback: EventCallback(ready).into(),
            results,
            pending: false,
        }
    }

    fn next(&mut self, timeout: Duration) -> Result<IMFMediaEvent> {
        // SAFETY: the source is live on the owner MTA and the retained callback
        // passes each async result back to this MTA for its matching EndGetEvent.
        unsafe {
            if !self.pending {
                match self.source.GetEvent(MF_EVENT_FLAG_NO_WAIT) {
                    Ok(event) => return Ok(event),
                    Err(value) if value.code() == MF_E_NO_EVENTS_AVAILABLE => {}
                    Err(value) => return Err(error("codec event", value)),
                }
                mf(
                    "request codec event",
                    self.source.BeginGetEvent(&self.callback, None::<&IUnknown>),
                )?;
                self.pending = true;
            }
            // Keep the subscription after a timeout so a later call can finish it.
            let MtaResult(result) =
                self.results
                    .recv_timeout(timeout)
                    .map_err(|value| match value {
                        mpsc::RecvTimeoutError::Timeout => Error::WorkerTimedOut {
                            operation: "wait for codec event",
                        },
                        value => error("wait for codec event", value),
                    })?;
            self.pending = false;
            mf("read codec event", self.source.EndGetEvent(&result))
        }
    }
}

impl Transform {
    fn new(info: CodecInfo, config: Option<EncoderConfig>) -> Result<Self> {
        let activations = Activations::new(info, config.is_some())?;
        for activation in activations.values().iter().flatten() {
            // SAFETY: activation is a live enumerated COM object on this MTA.
            let Ok(transform) = (unsafe { activation.ActivateObject::<IMFTransform>() }) else {
                continue;
            };
            let mut instance = Self {
                activation: activation.clone(),
                transform,
                events: None,
                input: 0,
                output: 0,
                need_input: 0,
                have_output: 0,
                info,
                config: config.clone(),
                base_pts: None,
                parameters: Vec::new(),
            };
            if instance.configure().is_ok() {
                return Ok(instance);
            }
        }
        Err(Error::UnsupportedCodec(info.kind))
    }

    fn configure(&mut self) -> Result<()> {
        // SAFETY: all COM calls are confined to the initialized worker thread;
        // pointers reference live typed objects and writable local outputs.
        unsafe {
            let attributes = mf("transform attributes", self.transform.GetAttributes())?;
            if attributes.GetUINT32(&MF_TRANSFORM_ASYNC).unwrap_or(0) != 0 {
                mf(
                    "unlock asynchronous transform",
                    attributes.SetUINT32(&MF_TRANSFORM_ASYNC_UNLOCK, 1),
                )?;
                self.events = Some(TransformEvents::new(mf(
                    "transform event source",
                    self.transform.cast(),
                )?));
            }
            let mut input_count = 0;
            let mut output_count = 0;
            mf(
                "transform streams",
                self.transform
                    .GetStreamCount(&mut input_count, &mut output_count),
            )?;
            if (input_count, output_count) != (1, 1) {
                return Err(error(
                    "transform streams",
                    "one input and one output required",
                ));
            }
            let mut inputs = [0];
            let mut outputs = [0];
            if self
                .transform
                .GetStreamIDs(&mut inputs, &mut outputs)
                .is_ok()
            {
                self.input = inputs[0];
                self.output = outputs[0];
            }
            if let Some(config) = &self.config {
                let codec: ICodecAPI = mf("encoder controls", self.transform.cast())?;
                set_control(&codec, &CODECAPI_AVLowLatencyMode, &VARIANT::from(true))?;
                set_control(
                    &codec,
                    &CODECAPI_AVEncCommonRateControlMode,
                    &VARIANT::from(eAVEncCommonRateControlMode_CBR.0 as u32),
                )?;
                set_control(
                    &codec,
                    &CODECAPI_AVEncCommonMeanBitRate,
                    &VARIANT::from(config.bitrate_kbps * 1000),
                )?;
                set_control(
                    &codec,
                    &CODECAPI_AVEncVideoForceKeyFrame,
                    &VARIANT::from(1u32),
                )?;
                if supports_control(&codec, &CODECAPI_AVEncMPVDefaultBPictureCount) {
                    set_control(
                        &codec,
                        &CODECAPI_AVEncMPVDefaultBPictureCount,
                        &VARIANT::from(0u32),
                    )?;
                }
                if supports_control(&codec, &CODECAPI_AVEncMPVGOPSize) {
                    set_control(
                        &codec,
                        &CODECAPI_AVEncMPVGOPSize,
                        &VARIANT::from(config.keyframe_interval),
                    )?;
                }
                let output = media_type(subtype(self.info.kind), Some(config))?;
                output
                    .SetUINT32(&MF_MT_AVG_BITRATE, config.bitrate_kbps * 1000)
                    .map_err(|value| error("bitrate media type", value))?;
                let input = media_type(MFVideoFormat_NV12, Some(config))?;
                mf(
                    "encoder output type",
                    self.transform.SetOutputType(self.output, &output, 0),
                )?;
                mf(
                    "encoder NV12 input",
                    self.transform.SetInputType(self.input, &input, 0),
                )?;
            } else {
                // Some system decoders expose low latency as an attribute only.
                let _ = attributes.SetUINT32(&MF_LOW_LATENCY, 1);
                if let Ok(codec) = self.transform.cast::<ICodecAPI>() {
                    // The system H.264 decoder uses UI4 here, while the other
                    // documented implementations use BOOL. Accommodate either.
                    let value = if self.info.kind == CodecKind::H264 {
                        VARIANT::from(1u32)
                    } else {
                        VARIANT::from(true)
                    };
                    if set_control(&codec, &CODECAPI_AVLowLatencyMode, &value).is_err()
                        && self.info.kind == CodecKind::H264
                    {
                        let _ =
                            set_control(&codec, &CODECAPI_AVLowLatencyMode, &VARIANT::from(true));
                    }
                }
                let input = media_type(subtype(self.info.kind), None)?;
                mf(
                    "decoder input type",
                    self.transform.SetInputType(self.input, &input, 0),
                )?;
                self.output_type()?;
            }
            mf(
                "begin codec stream",
                self.transform
                    .ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0),
            )?;
            mf(
                "start codec stream",
                self.transform
                    .ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0),
            )?;
        }
        Ok(())
    }

    fn output_type(&self) -> Result<()> {
        // SAFETY: available types are owned COM results; NV12 is the only layout
        // accepted here, and dimensions/strides are checked before pixel reads.
        unsafe {
            for index in 0..128 {
                let media = mf(
                    "decoder output types",
                    self.transform.GetOutputAvailableType(self.output, index),
                )?;
                if media.GetGUID(&MF_MT_SUBTYPE).ok() == Some(MFVideoFormat_NV12)
                    && self.transform.SetOutputType(self.output, &media, 0).is_ok()
                {
                    return Ok(());
                }
            }
        }
        Err(error("decoder output type", "NV12 unavailable"))
    }

    fn wait(&mut self, input: bool) -> Result<()> {
        let Some(events) = &mut self.events else {
            return Ok(());
        };
        let deadline = Instant::now() + Duration::from_secs(2);
        while if input {
            self.need_input == 0
        } else {
            self.have_output == 0
        } {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return Err(Error::WorkerTimedOut {
                    operation: "wait for codec event",
                });
            }
            let event = events.next(remaining)?;
            // SAFETY: event is an owned COM result on this MTA.
            unsafe {
                mf(
                    "codec event status",
                    mf("codec event status", event.GetStatus())?.ok(),
                )?;
                match mf("codec event type", event.GetType())? as i32 {
                    value if value == METransformNeedInput.0 => self.need_input += 1,
                    value if value == METransformHaveOutput.0 => self.have_output += 1,
                    _ => {}
                }
            }
        }
        Ok(())
    }

    fn submit(&mut self, sample: &IMFSample) -> Result<()> {
        self.wait(true)?;
        // SAFETY: sample owns its buffers; ProcessInput retains it as needed.
        unsafe {
            mf(
                "codec input",
                self.transform.ProcessInput(self.input, sample, 0),
            )?;
        }
        self.need_input = self.need_input.saturating_sub(1);
        Ok(())
    }

    fn process_output(
        &mut self,
        mut diagnostics: Option<&mut OutputDiagnostics>,
    ) -> Result<TransformOutput> {
        self.wait(false)?;
        loop {
            // SAFETY: the transform returns its required output buffer layout.
            let info = unsafe {
                mf(
                    "output stream info",
                    self.transform.GetOutputStreamInfo(self.output),
                )?
            };
            let sample = if info.dwFlags & MFT_OUTPUT_STREAM_PROVIDES_SAMPLES.0 as u32 == 0 {
                // SAFETY: returned owning sample and aligned buffer use the
                // transform's exact requested capacity and alignment mask.
                unsafe {
                    let sample = mf("allocate output sample", MFCreateSample())?;
                    let buffer = mf(
                        "allocate output buffer",
                        MFCreateAlignedMemoryBuffer(
                            info.cbSize.max(1),
                            info.cbAlignment.saturating_sub(1),
                        ),
                    )?;
                    mf("attach output buffer", sample.AddBuffer(&buffer))?;
                    Some(sample)
                }
            } else {
                None
            };
            let mut output = MFT_OUTPUT_DATA_BUFFER {
                dwStreamID: self.output,
                pSample: ManuallyDrop::new(sample),
                ..Default::default()
            };
            let mut status = 0;
            // Keep the raw HRESULT for diagnostics before converting it to a Result.
            // SAFETY: the transform is on its owner MTA, with one live output slot
            // and writable status storage for ProcessOutput.
            let hresult = unsafe {
                (self.transform.vtable().ProcessOutput)(
                    self.transform.as_raw(),
                    0,
                    1,
                    &mut output,
                    &mut status,
                )
            };
            // SAFETY: ProcessOutput initializes the optional owning COM results.
            let sample = unsafe { ManuallyDrop::take(&mut output.pSample) };
            // SAFETY: events must be released even on a failed ProcessOutput call.
            unsafe {
                ManuallyDrop::drop(&mut output.pEvents);
            }
            if let Some(diagnostics) = diagnostics.as_deref_mut() {
                diagnostics.first.get_or_insert(OutputStatus {
                    hresult,
                    status,
                    buffer_status: output.dwStatus,
                });
            }
            match hresult {
                value if value.is_ok() => {
                    self.have_output = self.have_output.saturating_sub(1);
                    // If we supplied the sample, the MFT can leave it untouched.
                    return Ok(TransformOutput::Produced(sample.filter(|_| {
                        output.dwStatus != MFT_OUTPUT_DATA_BUFFER_NO_SAMPLE.0 as u32
                    })));
                }
                MF_E_TRANSFORM_NEED_MORE_INPUT => {
                    return Ok(TransformOutput::NeedInput);
                }
                MF_E_TRANSFORM_STREAM_CHANGE if self.config.is_none() => {
                    self.output_type()?;
                    if let Some(diagnostics) = diagnostics.as_deref_mut() {
                        diagnostics.renegotiated = true;
                    }
                }
                value => {
                    return Err(error(
                        "codec output",
                        windows::core::Error::from_hresult(value),
                    ));
                }
            }
        }
    }

    fn encode(&mut self, bytes: &[u8], pts: i64, force: bool) -> Result<Vec<EncodedPacket>> {
        let config = self.config.as_ref().expect("encoder transform");
        // SAFETY: encoder supports this control, verified during configuration.
        if force {
            let codec = mf("encoder controls", self.transform.cast::<ICodecAPI>())?;
            set_control(
                &codec,
                &CODECAPI_AVEncVideoForceKeyFrame,
                &VARIANT::from(1u32),
            )?;
        }
        let sample = input_sample(bytes, pts * 10, 10_000_000 / i64::from(config.framerate))?;
        self.submit(&sample)?;
        let TransformOutput::Produced(Some(sample)) = self.process_output(None)? else {
            return Ok(Vec::new());
        };
        let mut data = sample_bytes(&sample)?;
        // SAFETY: native output sample stores its timestamp and clean-point flag.
        let (pts, mut keyframe) = unsafe {
            (
                mf("encoded timestamp", sample.GetSampleTime())? / 10,
                sample.GetUINT32(&MFSampleExtension_CleanPoint).unwrap_or(0) != 0,
            )
        };
        if self.info.kind == CodecKind::Av1 {
            if let Some(sequence) = native::av1_sequence(&data)? {
                self.parameters = vec![sequence.to_vec()];
            }
            if keyframe && native::av1_sequence(&data)?.is_none() {
                let sequence = self
                    .parameters
                    .first()
                    .ok_or(Error::InvalidPacket("AV1 encoder omitted sequence header"))?;
                data.splice(..0, sequence.iter().copied());
            }
        } else {
            let required: &[u8] = if self.info.kind == CodecKind::H264 {
                &[7, 8]
            } else {
                &[32, 33, 34]
            };
            let mut present = Vec::new();
            for nal in native::annex_b(&data)? {
                let typ = native::nal_type(self.info.kind, nal);
                keyframe |= if self.info.kind == CodecKind::H264 {
                    typ == 5
                } else {
                    (16..=21).contains(&typ)
                };
                if required.contains(&typ) {
                    present.push(typ);
                    self.parameters
                        .retain(|old| native::nal_type(self.info.kind, old) != typ);
                    self.parameters.push(nal.to_vec());
                }
            }
            if keyframe
                && required.iter().any(|typ| {
                    !self
                        .parameters
                        .iter()
                        .any(|nal| native::nal_type(self.info.kind, nal) == *typ)
                })
            {
                // Some encoders expose parameter sets through their media type.
                // SAFETY: the blob belongs to the live output type and is copied.
                let header = unsafe {
                    let media = mf(
                        "encoded media type",
                        self.transform.GetOutputCurrentType(self.output),
                    )?;
                    let length = mf(
                        "sequence header size",
                        media.GetBlobSize(&MF_MT_MPEG_SEQUENCE_HEADER),
                    )?;
                    let mut header = vec![0; length as usize];
                    mf(
                        "sequence header",
                        media.GetBlob(&MF_MT_MPEG_SEQUENCE_HEADER, &mut header, None),
                    )?;
                    header
                };
                for nal in native::annex_b(&header)? {
                    let typ = native::nal_type(self.info.kind, nal);
                    if required.contains(&typ) {
                        self.parameters
                            .retain(|old| native::nal_type(self.info.kind, old) != typ);
                        self.parameters.push(nal.to_vec());
                    }
                }
            }
            if keyframe {
                let mut prefix = Vec::new();
                for typ in required {
                    if present.contains(typ) {
                        continue;
                    }
                    let nal = self
                        .parameters
                        .iter()
                        .find(|nal| native::nal_type(self.info.kind, nal) == *typ)
                        .ok_or(Error::InvalidPacket(
                            "keyframe missing codec parameter sets",
                        ))?;
                    prefix.extend_from_slice(&[0, 0, 0, 1]);
                    prefix.extend_from_slice(nal);
                }
                prefix.extend_from_slice(&data);
                data = prefix;
            }
        }
        Ok(vec![EncodedPacket {
            data,
            keyframe,
            pts,
        }])
    }

    fn bitrate(&mut self, bitrate: u32) -> Result<()> {
        // SAFETY: runtime encoder controls were verified at configuration.
        let codec = mf("encoder controls", self.transform.cast::<ICodecAPI>())?;
        set_control(
            &codec,
            &CODECAPI_AVEncCommonMeanBitRate,
            &VARIANT::from(bitrate * 1000),
        )?;
        self.config
            .as_mut()
            .expect("encoder transform")
            .bitrate_kbps = bitrate;
        Ok(())
    }

    fn decode(&mut self, packet: &EncodedPacket) -> Result<Option<DecodedFrame>> {
        let nals = if self.info.kind == CodecKind::Av1 {
            Vec::new()
        } else {
            native::annex_b(&packet.data)?
        };
        let first_keyframe = self.base_pts.is_none() && packet.keyframe;
        let base = self.base_pts.unwrap_or(packet.pts);
        let time = packet
            .pts
            .checked_sub(base)
            .and_then(|time| time.checked_mul(10))
            .ok_or(Error::InvalidPacket("timestamp span exceeds codec clock"))?;
        let sample = input_sample(&packet.data, time, 0)?;
        // SAFETY: clean point is a typed attribute of this owning COM sample.
        unsafe {
            mf(
                "keyframe attribute",
                sample.SetUINT32(&MFSampleExtension_CleanPoint, u32::from(packet.keyframe)),
            )?;
        }
        self.submit(&sample)?;
        self.base_pts = Some(base);

        let mut diagnostics = OutputDiagnostics::default();
        let mut frame = None;
        while let TransformOutput::Produced(sample) =
            self.process_output(first_keyframe.then_some(&mut diagnostics))?
        {
            if let Some(sample) = sample {
                frame = Some(self.decoded_frame(&sample, base)?);
            }
            // An asynchronous MFT permits one call per HaveOutput event.
            // Synchronous MFTs can be pulled until they report NeedMoreInput.
            if self.events.is_some() {
                break;
            }
        }

        let started = Instant::now();
        while frame.is_none()
            && self.events.is_none()
            && started.elapsed() < DECODE_OUTPUT_WAIT_LIMIT
        {
            thread::sleep(DECODE_OUTPUT_POLL_INTERVAL);
            if let TransformOutput::Produced(Some(sample)) = self.process_output(None)? {
                frame = Some(self.decoded_frame(&sample, base)?);
            }
        }
        let waited = started.elapsed();

        if frame.is_none()
            && let Some(first) = diagnostics.first
        {
            let nal_types: Vec<_> = nals
                .iter()
                .take(32)
                .map(|nal| native::nal_type(self.info.kind, nal))
                .collect();
            tracing::warn!(
                codec = ?self.info.kind,
                hardware = self.info.hardware,
                first_hresult = %first.hresult,
                first_output_status = %format_args!("{:#010x}", first.status),
                first_buffer_status = %format_args!("{:#010x}", first.buffer_status),
                renegotiated = diagnostics.renegotiated,
                waited_ms = waited.as_millis(),
                packet_bytes = packet.data.len(),
                nal_count = nals.len(),
                ?nal_types,
                "Media Foundation decoder returned no frame for its first keyframe"
            );
        }
        Ok(frame)
    }

    fn decoded_frame(&self, sample: &IMFSample, base: i64) -> Result<DecodedFrame> {
        // SAFETY: the selected output is NV12. All reported geometry is checked
        // before indexing the copied buffer, including padded row strides.
        unsafe {
            let media = mf(
                "decoded media type",
                self.transform.GetOutputCurrentType(self.output),
            )?;
            let dimensions = mf("decoded dimensions", media.GetUINT64(&MF_MT_FRAME_SIZE))?;
            let width = (dimensions >> 32) as u32;
            let height = dimensions as u32;
            crate::frame::validate_dimensions(width, height)?;
            let stride = media.GetUINT32(&MF_MT_DEFAULT_STRIDE).unwrap_or(width) as i32;
            if stride < width as i32 || !width.is_multiple_of(2) || !height.is_multiple_of(2) {
                return Err(Error::InvalidFrame(
                    "decoder returned unsupported NV12 stride or dimensions",
                ));
            }
            let bytes = sample_bytes(sample)?;
            let pts = (mf("decoded timestamp", sample.GetSampleTime())? / 10)
                .checked_add(base)
                .ok_or(Error::InvalidPacket("decoded timestamp overflow"))?;
            let rect = display_aperture(&media, width, height)?;
            native::visible_nv12(&bytes, (width, height), stride as usize, rect, pts)
        }
    }
}

impl Drop for Transform {
    fn drop(&mut self) {
        // SAFETY: teardown stays on the owner MTA, before MFShutdown/CoUninitialize.
        unsafe {
            let _ = self.transform.ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
            let _ = self
                .transform
                .ProcessMessage(MFT_MESSAGE_NOTIFY_END_STREAMING, 0);
            let _ = self.activation.ShutdownObject();
        }
    }
}

fn display_aperture(media: &IMFMediaType, width: u32, height: u32) -> Result<(u32, u32, u32, u32)> {
    // A decoder can expose a padded coded frame and a smaller display aperture.
    // SAFETY: MFVideoArea is a C-layout structure of integers; bytes are copied
    // into an exact-size array, then read unaligned without retaining pointers.
    unsafe {
        for key in [MF_MT_MINIMUM_DISPLAY_APERTURE, MF_MT_GEOMETRIC_APERTURE] {
            let Ok(length) = media.GetBlobSize(&key) else {
                continue;
            };
            let mut bytes = [0u8; std::mem::size_of::<MFVideoArea>()];
            if length as usize != bytes.len() {
                return Err(Error::InvalidFrame("invalid display aperture size"));
            }
            mf("display aperture", media.GetBlob(&key, &mut bytes, None))?;
            let area = ptr::read_unaligned(bytes.as_ptr().cast::<MFVideoArea>());
            if area.Area.cx == 0 && area.Area.cy == 0 {
                continue;
            }
            if area.OffsetX.fract != 0
                || area.OffsetY.fract != 0
                || area.OffsetX.value < 0
                || area.OffsetY.value < 0
                || area.Area.cx <= 0
                || area.Area.cy <= 0
            {
                return Err(Error::InvalidFrame("unsupported display aperture"));
            }
            return Ok((
                area.OffsetX.value as u32,
                area.OffsetY.value as u32,
                area.Area.cx as u32,
                area.Area.cy as u32,
            ));
        }
    }
    Ok((0, 0, width, height))
}

fn supports_control(codec: &ICodecAPI, key: &GUID) -> bool {
    // SAFETY: preserve the native HRESULT: S_FALSE means unsupported, but the
    // projected Result<()> treats both S_FALSE and S_OK as success.
    unsafe { (Interface::vtable(codec).IsSupported)(Interface::as_raw(codec), key).0 == 0 }
}

fn set_control(codec: &ICodecAPI, key: &GUID, value: &VARIANT) -> Result<()> {
    // SAFETY: each call passes the property's documented VARIANT scalar type.
    unsafe { mf("encoder control", codec.SetValue(key, value)) }
}

fn media_type(format: GUID, config: Option<&EncoderConfig>) -> Result<IMFMediaType> {
    // SAFETY: owning media types contain typed attributes with scalar values.
    unsafe {
        let media = mf("allocate media type", MFCreateMediaType())?;
        mf(
            "video major type",
            media.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video),
        )?;
        mf("video subtype", media.SetGUID(&MF_MT_SUBTYPE, &format))?;
        mf(
            "progressive video",
            media.SetUINT32(&MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive.0 as u32),
        )?;
        if let Some(config) = config {
            mf(
                "frame dimensions",
                media.SetUINT64(
                    &MF_MT_FRAME_SIZE,
                    (u64::from(config.width) << 32) | u64::from(config.height),
                ),
            )?;
            mf(
                "frame rate",
                media.SetUINT64(&MF_MT_FRAME_RATE, (u64::from(config.framerate) << 32) | 1),
            )?;
            mf(
                "pixel aspect",
                media.SetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, (1u64 << 32) | 1),
            )?;
            mf(
                "color matrix",
                media.SetUINT32(&MF_MT_YUV_MATRIX, MFVideoTransferMatrix_BT709.0 as u32),
            )?;
            mf(
                "color primaries",
                media.SetUINT32(&MF_MT_VIDEO_PRIMARIES, MFVideoPrimaries_BT709.0 as u32),
            )?;
            mf(
                "color transfer",
                media.SetUINT32(&MF_MT_TRANSFER_FUNCTION, MFVideoTransFunc_709.0 as u32),
            )?;
            mf(
                "video range",
                media.SetUINT32(&MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_16_235.0 as u32),
            )?;
        }
        Ok(media)
    }
}

struct BufferLock<'a> {
    buffer: &'a IMFMediaBuffer,
    pointer: *mut u8,
    capacity: u32,
    length: u32,
}
impl<'a> BufferLock<'a> {
    fn new(buffer: &'a IMFMediaBuffer) -> Result<Self> {
        let mut pointer = ptr::null_mut();
        let mut capacity = 0;
        let mut length = 0;
        // SAFETY: the lock returns writable output storage. A guard is constructed
        // only after success, so a failed lock is never followed by Unlock.
        unsafe {
            mf(
                "lock media buffer",
                buffer.Lock(&mut pointer, Some(&mut capacity), Some(&mut length)),
            )?;
        }
        let result = Self {
            buffer,
            pointer,
            capacity,
            length,
        };
        if result.pointer.is_null() || result.length > result.capacity {
            return Err(Error::InvalidFrame("invalid media buffer"));
        }
        Ok(result)
    }
}
impl Drop for BufferLock<'_> {
    fn drop(&mut self) {
        // SAFETY: this guard represents a successful lock on this live buffer.
        unsafe {
            let _ = self.buffer.Unlock();
        }
    }
}

fn input_sample(bytes: &[u8], time: i64, duration: i64) -> Result<IMFSample> {
    let length =
        u32::try_from(bytes.len()).map_err(|_| Error::InvalidPacket("sample exceeds u32"))?;
    // SAFETY: Media Foundation owns sample/buffer storage; the locked capacity
    // is checked before copying, and all COM references remain on the owner MTA.
    unsafe {
        let buffer = mf("allocate input buffer", MFCreateMemoryBuffer(length))?;
        let lock = BufferLock::new(&buffer)?;
        if lock.capacity < length {
            return Err(Error::InvalidFrame("input buffer too small"));
        }
        ptr::copy_nonoverlapping(bytes.as_ptr(), lock.pointer, bytes.len());
        drop(lock);
        mf("input buffer length", buffer.SetCurrentLength(length))?;
        let sample = mf("allocate input sample", MFCreateSample())?;
        mf("attach input buffer", sample.AddBuffer(&buffer))?;
        mf("input timestamp", sample.SetSampleTime(time))?;
        if duration > 0 {
            mf("input duration", sample.SetSampleDuration(duration))?;
        }
        Ok(sample)
    }
}

fn sample_bytes(sample: &IMFSample) -> Result<Vec<u8>> {
    // SAFETY: contiguous conversion retains an owned system-memory buffer;
    // bytes are copied while locked, before the sample and lock can be released.
    unsafe {
        let buffer = mf("contiguous sample", sample.ConvertToContiguousBuffer())?;
        let lock = BufferLock::new(&buffer)?;
        Ok(slice::from_raw_parts(lock.pointer, lock.length as usize).to_vec())
    }
}
