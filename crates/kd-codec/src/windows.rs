//! Media Foundation transforms run on an owned MTA thread, including teardown.

use std::{
    ffi::OsString,
    mem::ManuallyDrop,
    os::windows::ffi::OsStringExt,
    path::Path,
    ptr, slice,
    sync::{Arc, Mutex, MutexGuard, PoisonError, TryLockError, mpsc},
    thread,
    time::{Duration, Instant},
};

use windows::{
    Win32::{
        Foundation::{E_NOTIMPL, E_POINTER, HMODULE},
        Graphics::Direct3D11::{ID3D11Device, ID3D11Texture2D},
        Media::MediaFoundation::*,
        Storage::FileSystem::{
            GetFileVersionInfoSizeW, GetFileVersionInfoW, VS_FIXEDFILEINFO, VerQueryValueW,
        },
        System::{
            Com::{COINIT_MULTITHREADED, CoInitializeEx, CoTaskMemFree, CoUninitialize},
            LibraryLoader::{
                GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS,
                GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, GetModuleFileNameW,
                GetModuleHandleExW,
            },
            Variant::VARIANT,
        },
    },
    core::{GUID, HRESULT, IUnknown, Interface, PCWSTR, Ref, implement, w},
};

use crate::{
    CodecInfo, CodecKind, DecodeTarget, DecodedFrame, DecoderOutput, EncodeStageTiming,
    EncodedPacket, EncoderConfig, Error, NativeFrame, NativeSurface, PixelFormat, RawFrame, Result,
    VideoDecoder, VideoEncoder,
    native::{self, EncoderState},
};

#[cfg(test)]
#[path = "windows/decode_diagnostics.rs"]
mod decode_diagnostics;
#[path = "windows_decode_gpu.rs"]
mod decode_gpu;
#[path = "windows/decoder.rs"]
mod decoder;
#[path = "windows_gpu.rs"]
mod gpu;
use decode_gpu::DecodeDevice;
pub use decode_gpu::{D3dDecodedSurface, D3dOutputTextureCount, default_d3d11_adapter};

const WORKER_TIMEOUT: Duration = Duration::from_secs(5);
const STARTUP_POLL_INTERVAL: Duration = Duration::from_millis(2);
const SOFTWARE_H264_BURST_US: i64 = 1_000_000;
const CBR: u32 = eAVEncCommonRateControlMode_CBR.0 as u32;
const PEAK_CONSTRAINED_VBR: u32 = eAVEncCommonRateControlMode_PeakConstrainedVBR.0 as u32;
const SYSTEM_H264_ENCODER: GUID = GUID::from_u128(0x6ca50344_051a_4ded_9779_a43305165e35);
const AMD_H264_ENCODER: GUID = GUID::from_u128(0xadc9bc80_0f41_46c6_ab75_d693d793597d);
const AMD_H264_AFFECTED_VERSION: [u32; 4] = [32, 0, 21030, 2001];

// The owner MTA holds this through native setup or teardown, even when the
// caller has stopped waiting. Regular frame encoding can run concurrently.
static ENCODER_LIFECYCLE: Mutex<()> = Mutex::new(());

// A synchronous MFT can ask for input while a frame is still being decoded.
const DECODE_OUTPUT_POLL_INTERVAL: Duration = Duration::from_millis(1);
const DECODE_OUTPUT_WAIT_LIMIT: Duration = Duration::from_millis(100);
static REPORTED_D3D11_FALLBACKS: Mutex<Vec<(CodecInfo, u64)>> = Mutex::new(Vec::new());

fn error(operation: &'static str, value: impl std::fmt::Display) -> Error {
    Error::Codec {
        operation,
        message: value.to_string(),
    }
}

fn mf<T>(operation: &'static str, result: windows::core::Result<T>) -> Result<T> {
    result.map_err(|value| error(operation, value))
}

fn rate_control_name(mode: u32) -> &'static str {
    if mode == PEAK_CONSTRAINED_VBR {
        "PeakConstrainedVBR"
    } else {
        "CBR"
    }
}

fn initial_rate_control(info: CodecInfo, vbr_rejected: bool) -> u32 {
    if info.hardware && !vbr_rejected {
        PEAK_CONSTRAINED_VBR
    } else {
        CBR
    }
}

fn amd_h264_encoder_version(transform: &IMFTransform) -> Option<[u32; 4]> {
    let mut module = HMODULE::default();
    let mut path = vec![0u16; 32768];
    // SAFETY: FROM_ADDRESS interprets the method address as an address in the
    // loaded DLL. The live transform holds the DLL for the handle's use here.
    let path_len = unsafe {
        GetModuleHandleExW(
            GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
            PCWSTR(transform.vtable().ProcessMessage as *const u16),
            &mut module,
        )
        .ok()?;
        GetModuleFileNameW(Some(module), &mut path) as usize
    };
    if path_len == 0 || path_len == path.len() {
        return None;
    }
    // A proxy's version cannot identify the underlying encoder driver.
    let module_path = OsString::from_wide(&path[..path_len]);
    if !Path::new(&module_path)
        .file_name()
        .is_some_and(|name| name.eq_ignore_ascii_case("amdh264enc64.dll"))
    {
        return None;
    }
    let path = PCWSTR(path.as_ptr());
    // SAFETY: the path is NUL-terminated and the block is writable for size
    // bytes. VerQueryValueW's root value is a VS_FIXEDFILEINFO in that block.
    unsafe {
        let size = GetFileVersionInfoSizeW(path, None);
        if size == 0 {
            return None;
        }
        let mut block = vec![0u32; (size as usize).div_ceil(size_of::<u32>())];
        GetFileVersionInfoW(path, None, size, block.as_mut_ptr().cast()).ok()?;
        let mut value = ptr::null_mut();
        let mut len = 0;
        if !VerQueryValueW(block.as_ptr().cast(), w!("\\"), &mut value, &mut len).as_bool()
            || value.is_null()
            || (len as usize) < size_of::<VS_FIXEDFILEINFO>()
        {
            return None;
        }
        let version = value.cast::<VS_FIXEDFILEINFO>().read_unaligned();
        Some([
            version.dwFileVersionMS >> 16,
            version.dwFileVersionMS & 0xffff,
            version.dwFileVersionLS >> 16,
            version.dwFileVersionLS & 0xffff,
        ])
    }
}

fn amd_h264_encoder_allowed(version: Option<[u32; 4]>) -> bool {
    version.is_some_and(|version| version != AMD_H264_AFFECTED_VERSION)
}

fn encoder_lifecycle_until(
    encoding: bool,
    deadline: Instant,
) -> Result<Option<MutexGuard<'static, ()>>> {
    if !encoding {
        return Ok(None);
    }
    loop {
        let guard = match ENCODER_LIFECYCLE.try_lock() {
            Ok(guard) => Some(guard),
            Err(TryLockError::Poisoned(error)) => Some(error.into_inner()),
            Err(TryLockError::WouldBlock) => None,
        };
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Err(Error::WorkerTimedOut {
                operation: "wait for Media Foundation encoder lifecycle",
            });
        }
        if guard.is_some() {
            return Ok(guard);
        }
        thread::sleep(remaining.min(STARTUP_POLL_INTERVAL));
    }
}

#[derive(Clone, Copy)]
struct SetupTrace {
    info: CodecInfo,
    rate_control: u32,
}

fn setup_step<T>(trace: Option<SetupTrace>, step: &'static str, run: impl FnOnce() -> T) -> T {
    let Some(trace) = trace.filter(|_| tracing::enabled!(tracing::Level::DEBUG)) else {
        return run();
    };
    let worker = thread::current().id();
    let codec = trace.info.kind;
    let hardware = trace.info.hardware;
    let rate_control = rate_control_name(trace.rate_control);
    tracing::debug!(
        ?worker,
        ?codec,
        hardware,
        rate_control,
        step,
        "starting Media Foundation encoder setup step"
    );
    let started = Instant::now();
    let result = run();
    tracing::debug!(
        ?worker,
        ?codec,
        hardware,
        rate_control,
        step,
        elapsed_us = started.elapsed().as_micros(),
        "finished Media Foundation encoder setup step"
    );
    result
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
    fn new(info: CodecInfo, encoding: bool, adapter: Option<&IMFAttributes>) -> Result<Self> {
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
        let sized_decoder = !encoding && matches!(info.kind, CodecKind::H265 | CodecKind::Av1);
        let flags = (if info.hardware {
            MFT_ENUM_FLAG_HARDWARE
        } else if sized_decoder {
            MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_ASYNCMFT
        } else {
            MFT_ENUM_FLAG_SYNCMFT
        }) | MFT_ENUM_FLAG_SORTANDFILTER;
        let mut result = Self {
            pointer: ptr::null_mut(),
            count: 0,
        };
        let input = Some(if encoding { &raw } else { &compressed } as *const _);
        // Verify actual NV12 output for these decoders, even if their
        // registration lists only a generic video output type.
        let output =
            (!sized_decoder).then_some(if encoding { &compressed } else { &raw } as *const _);
        // SAFETY: filters and output storage are live; the returned COM array
        // is released, element by element, through the guard below.
        mf("enumerate transforms", unsafe {
            if let Some(adapter) = adapter {
                MFTEnum2(
                    category,
                    flags,
                    input,
                    output,
                    adapter,
                    &mut result.pointer,
                    &mut result.count,
                )
            } else {
                MFTEnumEx(
                    category,
                    flags,
                    input,
                    output,
                    &mut result.pointer,
                    &mut result.count,
                )
            }
        })?;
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
    probe_candidates(encoding, WORKER_TIMEOUT, move |info| {
        let trace = encoding.then_some(SetupTrace {
            info,
            rate_control: initial_rate_control(info, false),
        });
        let Ok(_runtime) = setup_step(trace, "initialize Media Foundation", Runtime::new) else {
            return false;
        };
        if !encoding {
            return Transform::select_decoder(info, None).is_ok();
        }
        let mut transform = match Transform::new(info, Some(EncoderConfig::default())) {
            Ok(transform) => transform,
            Err(error) => {
                tracing::debug!(codec = ?info.kind, hardware = info.hardware, encoding, %error, "Media Foundation codec probe rejected");
                return false;
            }
        };
        setup_step(
            transform.setup_trace(),
            "encode capability probe frame",
            || {
                let mut pixels = vec![128; 1280 * 720 * 3 / 2];
                pixels[..1280 * 720].fill(16);
                transform
                    .encode(&pixels, 0, true, None)
                    .is_ok_and(|(packets, _)| !packets.is_empty())
            },
        )
    })
}

fn probe_candidates(
    encoding: bool,
    timeout: Duration,
    probe_one: impl Fn(CodecInfo) -> bool + Clone + Send + 'static,
) -> Vec<CodecInfo> {
    let mut codecs = Vec::new();
    for kind in [CodecKind::H264, CodecKind::H265, CodecKind::Av1] {
        // The session must pass its visible size to the decoder before offering AV1.
        if !encoding && kind == CodecKind::Av1 {
            continue;
        }
        for hardware in if encoding {
            [false, true]
        } else {
            [true, false]
        } {
            // Only the system H.264 encoder is offered as a software fallback.
            if !hardware && encoding && kind != CodecKind::H264 {
                continue;
            }
            let info = CodecInfo { kind, hardware };
            let (sender, receiver) = mpsc::channel();
            let probe_one = probe_one.clone();
            let deadline = Instant::now() + timeout;
            let worker = match thread::Builder::new()
                .name("video-codec-probe".into())
                .spawn(move || {
                    // Keep the lock through the probe frame and its COM releases.
                    let usable = encoder_lifecycle_until(encoding, deadline)
                        .is_ok_and(|_lifecycle| probe_one(info));
                    let _ = sender.send((Instant::now(), usable));
                }) {
                Ok(worker) => worker.thread().id(),
                Err(error) => {
                    tracing::warn!(codec = ?kind, hardware, encoding, %error, "could not start Media Foundation codec probe");
                    continue;
                }
            };
            // Wait for each candidate before starting the next. A stalled MFT
            // keeps its lock and later encoder candidates can wait up to their own deadline.
            match receive_during_startup(&receiver, deadline) {
                Ok((finished, usable)) if finished <= deadline => {
                    if usable {
                        codecs.push(info);
                    }
                }
                Ok(_) | Err(mpsc::RecvTimeoutError::Timeout) => {
                    tracing::warn!(?worker, codec = ?kind, hardware, encoding, "Media Foundation codec probe timed out");
                }
                Err(mpsc::RecvTimeoutError::Disconnected) => {}
            }
        }
    }
    codecs
}

fn receive_during_startup<T>(
    receiver: &mpsc::Receiver<T>,
    deadline: Instant,
) -> std::result::Result<T, mpsc::RecvTimeoutError> {
    // Check the clock even when a stalled transform never signals its channel.
    // Startup runs off the session executor, so this wait cannot stall network I/O.
    loop {
        match receiver.try_recv() {
            Ok(value) => return Ok(value),
            Err(mpsc::TryRecvError::Disconnected) => {
                return Err(mpsc::RecvTimeoutError::Disconnected);
            }
            Err(mpsc::TryRecvError::Empty) => {}
        }
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Err(mpsc::RecvTimeoutError::Timeout);
        }
        thread::sleep(remaining.min(STARTUP_POLL_INTERVAL));
    }
}

enum Command {
    Encode(Vec<u8>, i64, bool, Option<Duration>),
    EncodeD3d11(ID3D11Texture2D, i64, bool),
    NativeSupport,
    Decode(Option<EncodedPacket>),
    Bitrate(u32),
    Framerate(u32),
}
enum Response {
    Packets(Vec<EncodedPacket>, Option<EncodeStageTiming>),
    NativeSupport(bool),
    Frame(Option<DecoderOutput>),
    Changed,
    RecreatedEncoder { d3d11_rejected: bool },
}
struct Request {
    command: Command,
    deadline: Instant,
    result: mpsc::SyncSender<Result<Response>>,
}

struct Worker {
    // Closing this channel lets the owner MTA tear down the transform. Its
    // thread is detached because teardown itself can block inside the driver.
    sender: mpsc::Sender<Request>,
}
impl Worker {
    fn new(
        info: CodecInfo,
        config: Option<EncoderConfig>,
        vbr_rejected: Option<Error>,
    ) -> Result<Self> {
        let encoding = config.is_some();
        let trace = encoding.then_some(SetupTrace {
            info,
            rate_control: initial_rate_control(info, vbr_rejected.is_some()),
        });
        Self::start(
            info,
            encoding,
            WORKER_TIMEOUT,
            move || {
                let runtime = setup_step(trace, "initialize Media Foundation", Runtime::new)
                    .map_err(|value| error("codec runtime", value))?;
                let transform = Transform::with_cbr_fallback(info, config, vbr_rejected)?;
                transform.log_encoder(None);
                Ok(RunningCodec {
                    native: Some((transform, runtime)),
                })
            },
            RunningCodec::run,
        )
    }

    fn start<T>(
        info: CodecInfo,
        encoding: bool,
        timeout: Duration,
        initialize: impl FnOnce() -> Result<T> + Send + 'static,
        run: impl FnOnce(T, mpsc::Receiver<Request>) + Send + 'static,
    ) -> Result<Self> {
        let (sender, receiver) = mpsc::channel();
        let (ready, initialized) = mpsc::channel();
        let started = Instant::now();
        let deadline = started + timeout;
        let worker = thread::Builder::new()
            .name("video-codec".into())
            .spawn(move || {
                let state =
                    encoder_lifecycle_until(encoding, deadline).and_then(|_lifecycle| initialize());
                match state {
                    Ok(state) => {
                        if ready.send(Ok(())).is_ok() {
                            run(state, receiver);
                        }
                    }
                    Err(error) => {
                        let _ = ready.send(Err(error));
                    }
                }
            })
            .map_err(|value| error("spawn codec worker", value))?;
        // Media Foundation calls into the vendor MFT synchronously during
        // setup. The caller can stop waiting while the owner MTA keeps the lock.
        let initialized =
            receive_during_startup(&initialized, deadline).unwrap_or_else(|value| match value {
                mpsc::RecvTimeoutError::Timeout => Err(Error::WorkerTimedOut {
                    operation: "start codec worker",
                }),
                mpsc::RecvTimeoutError::Disconnected => Err(error("start codec worker", value)),
            });
        if encoding
            && let Err(error) = &initialized
            && !matches!(error, Error::UnsupportedCodec(_))
        {
            tracing::warn!(worker = ?worker.thread().id(), codec = ?info.kind, hardware = info.hardware, elapsed_us = started.elapsed().as_micros(), %error, "Media Foundation encoder worker failed to start");
        }
        initialized?;
        Ok(Self { sender })
    }

    fn call(&self, command: Command) -> Result<Response> {
        let (result, receiver) = mpsc::sync_channel(1);
        let deadline = Instant::now() + WORKER_TIMEOUT;
        self.sender
            .send(Request {
                command,
                deadline,
                result,
            })
            .map_err(|value| error("codec worker", value))?;
        worker_reply(receiver, "codec worker call", deadline)
    }
}

struct RunningCodec {
    native: Option<(Transform, Runtime)>,
}

impl RunningCodec {
    fn run(mut self, receiver: mpsc::Receiver<Request>) {
        for request in receiver {
            let response = self.request(request.command, request.deadline);
            if request.result.send(response).is_err() || self.native.is_none() {
                break;
            }
        }
    }

    fn decode(&mut self, packet: &EncodedPacket) -> Result<Option<DecoderOutput>> {
        let (transform, _) = self.native.as_mut().expect("initialized decoder worker");
        if !transform.streaming {
            let info = transform.info;
            let input = decoder::InputType::from_packet(info.kind, &packet.data)?;
            if let Err(reason) = transform.configure(None, Some(&input)) {
                let activation = transform.activation.clone();
                let device = transform.decode_device.take();
                let visible_size = transform.visible_size;
                let (previous, runtime) = self.native.take().expect("decoder worker");
                drop(previous);
                // A failed setup can leave partially applied media types.
                let mut replacement = Transform::activate_decoder(&activation, info, device)?;
                replacement.visible_size = visible_size;
                self.native = Some((replacement, runtime));
                return Err(reason);
            }
        }
        transform.decode(packet)
    }

    fn request(&mut self, command: Command, deadline: Instant) -> Result<Response> {
        let (transform, _) = self.native.as_mut().expect("initialized codec worker");
        match command {
            Command::Encode(bytes, pts, force, conversion) => {
                let using_gpu = transform.gpu.is_some();
                let transform = if using_gpu {
                    let _lifecycle = encoder_lifecycle_until(true, deadline)?;
                    let info = transform.info;
                    let config = transform.config.clone();
                    let vbr_rejected = transform.vbr_fallback.take();
                    let (previous, runtime) = self.native.take().expect("encoder worker");
                    drop(previous);
                    let updated =
                        Transform::with_input(info, config, vbr_rejected.as_deref(), None)?;
                    updated.log_encoder(Some("capture supplied CPU pixels"));
                    &mut self.native.insert((updated, runtime)).0
                } else {
                    transform
                };
                transform
                    .encode(&bytes, pts, force || using_gpu, conversion)
                    .map(|(packets, timing)| Response::Packets(packets, timing))
            }
            Command::NativeSupport => Ok(Response::NativeSupport(transform.native_capable)),
            Command::EncodeD3d11(texture, pts, force) => {
                let device = gpu::texture_device(&texture)?;
                let changed = transform
                    .gpu
                    .as_ref()
                    .is_none_or(|input| input.device != device);
                if changed {
                    let _lifecycle = encoder_lifecycle_until(true, deadline)?;
                    let updated = Transform::with_input(
                        transform.info,
                        transform.config.clone(),
                        transform.vbr_fallback.as_deref(),
                        Some(&device),
                    )?;
                    updated.log_encoder(None);
                    *transform = updated;
                }
                transform
                    .encode_d3d11(&texture, pts, force || changed)
                    .map(|(packets, timing)| Response::Packets(packets, timing))
            }
            Command::Decode(packet) => {
                let d3d11 = transform.decode_device.is_some();
                if transform
                    .decode_device
                    .as_ref()
                    .is_some_and(DecodeDevice::cpu_requested)
                {
                    return Err(Error::NativeDecode(Box::new(error(
                        "present decoder texture",
                        "the renderer requested CPU output",
                    ))));
                }
                match packet {
                    Some(packet) => self.decode(&packet),
                    None => transform.poll_decoder(),
                }
                .map(Response::Frame)
                .map_err(|error| {
                    if d3d11
                        && !matches!(
                            error,
                            Error::InvalidPacket(_)
                                | Error::DecodeOutputTimedOut { .. }
                                | Error::NativeDecode(_)
                        )
                    {
                        Error::NativeDecode(Box::new(error))
                    } else {
                        error
                    }
                })
            }
            Command::Bitrate(bitrate) => {
                let _lifecycle = encoder_lifecycle_until(true, deadline)?;
                match transform.bitrate(bitrate) {
                    Ok(()) => Ok(Response::Changed),
                    Err(reason) if transform.rate_control == PEAK_CONSTRAINED_VBR => {
                        let info = transform.info;
                        let config = EncoderConfig {
                            bitrate_kbps: bitrate,
                            ..transform.config.as_ref().expect("encoder worker").clone()
                        };
                        let device = transform.gpu.as_ref().map(|input| input.device.clone());
                        // A driver can reject one property after applying another.
                        // Release this stream before configuring the CBR replacement.
                        let (previous, runtime) = self.native.take().expect("encoder worker");
                        drop(previous);
                        let (updated, d3d11_rejected) = Transform::recreate_encoder(
                            info,
                            config,
                            Some(&reason.to_string()),
                            device.as_ref(),
                        )?;
                        self.native = Some((updated, runtime));
                        Ok(Response::RecreatedEncoder { d3d11_rejected })
                    }
                    Err(error) => Err(error),
                }
            }
            Command::Framerate(framerate) => {
                let _lifecycle = encoder_lifecycle_until(true, deadline)?;
                let config = EncoderConfig {
                    framerate,
                    ..transform.config.as_ref().expect("encoder worker").clone()
                };
                let device = transform.gpu.as_ref().map(|input| &input.device);
                let (updated, d3d11_rejected) =
                    Transform::recreate_encoder(transform.info, config, None, device)?;
                *transform = updated;
                Ok(Response::RecreatedEncoder { d3d11_rejected })
            }
        }
    }
}

impl Drop for RunningCodec {
    fn drop(&mut self) {
        if let Some(native) = self.native.take() {
            let (transform, _) = &native;
            let _lifecycle = transform.config.is_some().then(|| {
                ENCODER_LIFECYCLE
                    .lock()
                    .unwrap_or_else(PoisonError::into_inner)
            });
            // The tuple releases the transform and its COM fields before the runtime.
            drop(native);
        }
    }
}

fn worker_reply<T>(
    receiver: mpsc::Receiver<Result<T>>,
    operation: &'static str,
    deadline: Instant,
) -> Result<T> {
    match receiver.recv_timeout(deadline.saturating_duration_since(Instant::now())) {
        Ok(result) => result,
        Err(mpsc::RecvTimeoutError::Timeout) => Err(Error::WorkerTimedOut { operation }),
        Err(value) => Err(error(operation, value)),
    }
}

pub(crate) struct Encoder {
    worker: Worker,
    state: EncoderState,
    bitrate_budget: Option<BitrateBudget>,
    info: CodecInfo,
    native_available: bool,
    restart_cpu_worker: bool,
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
        Self::open(info, config, false)
    }

    pub(crate) fn preferred(kind: CodecKind, config: EncoderConfig) -> Result<Self> {
        // Capabilities were probed separately. Creating a stream only needs
        // its selected format and the actual stream settings.
        Self::open(
            CodecInfo {
                kind,
                hardware: true,
            },
            config,
            kind == CodecKind::H264,
        )
    }

    fn open(info: CodecInfo, config: EncoderConfig, allow_software: bool) -> Result<Self> {
        if !matches!(
            info.kind,
            CodecKind::H264 | CodecKind::H265 | CodecKind::Av1
        ) || (!info.hardware && info.kind != CodecKind::H264)
        {
            return Err(Error::UnsupportedCodec(info.kind));
        }
        let state = EncoderState::new(config)?;
        let (worker, info) = open_encoder_worker(info, allow_software, |backend, rejection| {
            Worker::new(backend, Some(state.config.clone()), rejection)
        })?;
        let Response::NativeSupport(native_available) = worker.call(Command::NativeSupport)? else {
            unreachable!("encoder response")
        };
        let bitrate_budget =
            (!info.hardware && info.kind == CodecKind::H264).then_some(BitrateBudget {
                pts: 0,
                credit_millibits: SOFTWARE_H264_BURST_US * i64::from(state.config.bitrate_kbps),
            });
        Ok(Self {
            worker,
            state,
            bitrate_budget,
            info,
            native_available,
            restart_cpu_worker: false,
        })
    }

    fn encode_frame(
        &mut self,
        frame: &RawFrame<'_>,
        force_keyframe: bool,
        measured: bool,
    ) -> Result<(Vec<EncodedPacket>, Option<EncodeStageTiming>)> {
        let (relative, force) = self.state.prepare(frame, force_keyframe)?;
        if self.restart_cpu_worker {
            self.worker = Worker::new(self.info, Some(self.state.config.clone()), None)?;
            self.restart_cpu_worker = false;
        }
        let mut budget = self.bitrate_budget;
        // CBR can exceed its target at the H.264 QP limit. Skip input when
        // previous packets spent the budget, while allowing requested keyframes.
        let (packets, timing) = if budget.as_mut().is_none_or(|budget| {
            budget.replenish(relative, self.state.config.bitrate_kbps);
            budget.credit_millibits >= 0 || force
        }) {
            let converting = measured.then(Instant::now);
            let bytes = native::nv12(frame)?;
            let conversion = converting.map(|start| start.elapsed());
            let Response::Packets(packets, timing) = self
                .worker
                .call(Command::Encode(bytes, relative, force, conversion))?
            else {
                unreachable!("encoder response")
            };
            (packets, timing)
        } else {
            (Vec::new(), None)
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
        self.finish_encode(frame.pts, force, packets, timing)
    }

    fn finish_encode(
        &mut self,
        pts: i64,
        force: bool,
        mut packets: Vec<EncodedPacket>,
        timing: Option<EncodeStageTiming>,
    ) -> Result<(Vec<EncodedPacket>, Option<EncodeStageTiming>)> {
        self.state.submitted(pts, force);
        if packets.is_empty() && force {
            self.state.requested = true;
        }
        for packet in &mut packets {
            packet.pts = packet
                .pts
                .checked_add(self.state.first_pts.expect("submitted timestamp"))
                .ok_or(Error::InvalidPacket("encoded timestamp overflow"))?;
        }
        Ok((packets, timing))
    }

    fn reject_native(&mut self, reason: Error) -> Error {
        self.restart_cpu_worker = matches!(
            reason,
            Error::WorkerTimedOut {
                operation: "codec worker call"
            } | Error::Codec {
                operation: "codec worker" | "codec worker call",
                ..
            }
        );
        self.native_available = false;
        self.state.requested = true;
        tracing::warn!(codec = ?self.info.kind, %reason, input_path = "cpu",
            "Media Foundation D3D11 input failed; falling back to CPU frames");
        Error::UnsupportedNativeFrame
    }

    fn update_rate(&mut self, config: EncoderConfig, command: Command) -> Result<()> {
        config.validate()?;
        if !self.restart_cpu_worker
            && let Response::RecreatedEncoder { d3d11_rejected } = self.worker.call(command)?
        {
            self.native_available &= !d3d11_rejected;
            self.state.requested = true;
        }
        self.state.config = config;
        Ok(())
    }
}

fn open_encoder_worker<T>(
    info: CodecInfo,
    allow_software: bool,
    mut start: impl FnMut(CodecInfo, Option<Error>) -> Result<T>,
) -> Result<(T, CodecInfo)> {
    let started = Instant::now();
    let reason = match start(info, None) {
        Ok(worker) => return Ok((worker, info)),
        Err(reason) => reason,
    };
    let retry = if allow_software {
        // If the hardware worker is still inside the driver, the retry also
        // waits for the lifecycle lock within its own startup window.
        CodecInfo {
            hardware: false,
            ..info
        }
    } else if info.hardware && matches!(reason, Error::WorkerTimedOut { .. }) {
        info
    } else {
        return Err(reason);
    };
    tracing::debug!(codec = ?info.kind, hardware = retry.hardware, elapsed_us = started.elapsed().as_micros(), %reason, "retrying Media Foundation encoder with CBR on a new worker");
    setup_step(
        Some(SetupTrace {
            info: retry,
            rate_control: CBR,
        }),
        "retry CBR on a new worker",
        || start(retry, Some(reason)),
    )
    .map(|worker| (worker, retry))
}
impl VideoEncoder for Encoder {
    fn encode(&mut self, frame: &RawFrame<'_>, force_keyframe: bool) -> Result<Vec<EncodedPacket>> {
        self.encode_frame(frame, force_keyframe, false)
            .map(|(packets, _)| packets)
    }

    fn encode_timed(
        &mut self,
        frame: &RawFrame<'_>,
        force_keyframe: bool,
    ) -> Result<(Vec<EncodedPacket>, Option<EncodeStageTiming>)> {
        self.encode_frame(frame, force_keyframe, true)
    }

    fn supports_native_frames(&self) -> bool {
        self.native_available
    }

    fn encode_native(
        &mut self,
        frame: &NativeFrame<'_>,
        force_keyframe: bool,
    ) -> Result<(Vec<EncodedPacket>, Option<EncodeStageTiming>)> {
        if !self.native_available {
            return Err(Error::UnsupportedNativeFrame);
        }
        if frame.format != PixelFormat::Bgra {
            return Err(
                self.reject_native(Error::InvalidFrame("D3D11 encoder requires BGRA input"))
            );
        }
        let NativeSurface::D3d11(texture) = frame.surface;
        let (relative, force) =
            self.state
                .prepare_input((frame.width, frame.height), frame.pts, force_keyframe)?;
        match self
            .worker
            .call(Command::EncodeD3d11(texture.clone(), relative, force))
        {
            Ok(Response::Packets(packets, timing)) => {
                self.finish_encode(frame.pts, force, packets, timing)
            }
            Ok(_) => unreachable!("encoder response"),
            Err(error) => Err(self.reject_native(error)),
        }
    }

    fn set_bitrate(&mut self, bitrate_kbps: u32) -> Result<()> {
        if self.state.config.bitrate_kbps == bitrate_kbps {
            return Ok(());
        }
        let config = EncoderConfig {
            bitrate_kbps,
            ..self.state.config.clone()
        };
        self.update_rate(config, Command::Bitrate(bitrate_kbps))
    }
    fn set_framerate(&mut self, framerate: u32) -> Result<()> {
        if self.state.config.framerate == framerate {
            return Ok(());
        }
        let config = EncoderConfig {
            framerate,
            ..self.state.config.clone()
        };
        self.update_rate(config, Command::Framerate(framerate))
    }
    fn request_keyframe(&mut self) {
        self.state.requested = true;
    }
}

pub(crate) struct Decoder {
    worker: Worker,
    polls: bool,
    native_fallback: Option<Arc<str>>,
}
impl Decoder {
    pub(crate) fn for_presentation(
        info: CodecInfo,
        target: DecodeTarget,
        visible_size: Option<(u32, u32)>,
    ) -> Result<Self> {
        if !matches!(
            info.kind,
            CodecKind::H264 | CodecKind::H265 | CodecKind::Av1
        ) {
            return Err(Error::UnsupportedCodec(info.kind));
        }
        let mut native_fallback = None;
        // Software-registered system decoders can also expose DXVA surfaces.
        if let DecodeTarget::D3d11(adapter) = target {
            match Self::start(info, Some(adapter), visible_size) {
                Ok(decoder) => return Ok(decoder),
                Err(error) => {
                    native_fallback = Some(error.to_string().into());
                    let key = (info, adapter);
                    let mut reported = REPORTED_D3D11_FALLBACKS
                        .lock()
                        .unwrap_or_else(PoisonError::into_inner);
                    if !reported.contains(&key) {
                        reported.push(key);
                        drop(reported);
                        tracing::info!(codec = ?info.kind, hardware = info.hardware, adapter, path = "cpu", %error,
                            "Media Foundation native output unavailable");
                    }
                }
            }
        }
        let mut decoder = Self::start(info, None, visible_size)?;
        decoder.native_fallback = native_fallback;
        Ok(decoder)
    }

    fn start(
        info: CodecInfo,
        adapter: Option<u64>,
        visible_size: Option<(u32, u32)>,
    ) -> Result<Self> {
        let worker = Worker::start(
            info,
            false,
            WORKER_TIMEOUT,
            move || {
                let runtime = Runtime::new()?;
                let device = adapter.map(DecodeDevice::new).transpose()?;
                let mut transform = Transform::open_decoder(info, device)?;
                transform.visible_size = visible_size;
                Ok(RunningCodec {
                    native: Some((transform, runtime)),
                })
            },
            RunningCodec::run,
        )?;
        Ok(Self {
            worker,
            polls: adapter.is_some(),
            native_fallback: None,
        })
    }

    fn output(&self, packet: Option<EncodedPacket>) -> Result<Option<DecoderOutput>> {
        let Response::Frame(frame) = self.worker.call(Command::Decode(packet))? else {
            unreachable!("decoder response")
        };
        Ok(frame)
    }
}
impl VideoDecoder for Decoder {
    fn native_output_fallback(&self) -> Option<Arc<str>> {
        self.native_fallback.clone()
    }

    fn decode(&mut self, packet: &EncodedPacket) -> Result<Option<DecodedFrame>> {
        crate::decode_output::decode_cpu(self, packet)
    }

    fn decode_for_presentation(&mut self, packet: &EncodedPacket) -> Result<Option<DecoderOutput>> {
        if packet.data.is_empty() {
            return Err(Error::InvalidPacket("empty compressed data"));
        }
        self.output(Some(packet.clone()))
    }

    fn buffers_frames(&self) -> bool {
        self.polls
    }

    fn poll_for_presentation(&mut self) -> Result<Option<DecoderOutput>> {
        self.output(None)
    }

    fn poll(&mut self) -> Result<Option<DecodedFrame>> {
        self.poll_for_presentation()?
            .map(DecoderOutput::into_cpu)
            .transpose()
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
    event_wait_limit: Duration,
    info: CodecInfo,
    config: Option<EncoderConfig>,
    rate_control: u32,
    vbr_fallback: Option<String>,
    identity: Option<MftIdentity>,
    b_frames_set: Option<u32>,
    gop_set: Option<u32>,
    native_capable: bool,
    gpu: Option<gpu::GpuInput>,
    streaming: bool,
    base_pts: Option<i64>,
    parameters: Vec<Vec<u8>>,
    decode_device: Option<DecodeDevice>,
    decoder_manager_attached: bool,
    visible_size: Option<(u32, u32)>,
    #[cfg(test)]
    diagnose_decoder: bool,
}

struct MftIdentity {
    name: Option<String>,
    vendor: Option<String>,
    clsid: Option<GUID>,
}

impl MftIdentity {
    fn read(activation: &IMFActivate, attributes: &IMFAttributes) -> Self {
        let attribute =
            |key| attribute_string(activation, key).or_else(|| attribute_string(attributes, key));
        Self {
            name: attribute(&MFT_FRIENDLY_NAME_Attribute),
            vendor: attribute(&MFT_ENUM_HARDWARE_VENDOR_ID_Attribute),
            // SAFETY: CLSID is a typed attribute on the live activation object.
            clsid: unsafe { activation.GetGUID(&MFT_TRANSFORM_CLSID_Attribute) }.ok(),
        }
    }
}

enum TransformOutput {
    Produced(Option<IMFSample>),
    NeedInput,
}

struct DecodedGeometry {
    width: u32,
    height: u32,
    aperture: (u32, u32, u32, u32),
    pts: i64,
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
        Self::with_cbr_fallback(info, config, None)
    }

    fn with_cbr_fallback(
        info: CodecInfo,
        config: Option<EncoderConfig>,
        vbr_rejected: Option<Error>,
    ) -> Result<Self> {
        let vbr_rejected = vbr_rejected.map(|reason| reason.to_string());
        Self::with_input(info, config, vbr_rejected.as_deref(), None)
    }

    fn recreate_encoder(
        info: CodecInfo,
        config: EncoderConfig,
        vbr_rejected: Option<&str>,
        device: Option<&ID3D11Device>,
    ) -> Result<(Self, bool)> {
        match Self::with_input(info, Some(config.clone()), vbr_rejected, device) {
            Ok(updated) => {
                updated.log_encoder(None);
                Ok((updated, false))
            }
            Err(reason) if device.is_some() => {
                let updated = Self::with_input(info, Some(config), vbr_rejected, None)?;
                updated.log_encoder(Some(&reason.to_string()));
                Ok((updated, true))
            }
            Err(error) => Err(error),
        }
    }

    fn with_input(
        info: CodecInfo,
        config: Option<EncoderConfig>,
        vbr_rejected: Option<&str>,
        device: Option<&ID3D11Device>,
    ) -> Result<Self> {
        let encoding = config.is_some();
        let rate_control = if encoding {
            initial_rate_control(info, vbr_rejected.is_some())
        } else {
            CBR
        };
        let trace = encoding.then_some(SetupTrace { info, rate_control });
        let adapter = device.map(gpu::adapter_filter).transpose()?;
        let activations = setup_step(trace, "enumerate transforms", || {
            Activations::new(info, encoding, adapter.as_ref())
        })?;
        tracing::debug!(
            codec = ?info.kind, hardware = info.hardware, encoding,
            adapter_filtered = device.is_some(), candidates = activations.count,
            "Media Foundation transform candidates"
        );
        let mut last_error = if device.is_some() {
            error(
                "select D3D11 encoder",
                "no matching hardware MFT on the capture adapter",
            )
        } else {
            Error::UnsupportedCodec(info.kind)
        };
        for activation in activations.values().iter().flatten() {
            let result = Self::activate(activation, info, config.clone(), rate_control)
                .and_then(|mut instance| match instance.configure(device, None) {
                    Ok(()) => Ok(instance),
                    Err(reason) if rate_control == PEAK_CONSTRAINED_VBR
                        && (device.is_none() || instance.gpu.is_some()) => {
                        if device.is_none() {
                            tracing::warn!(codec = ?info.kind, hardware = info.hardware, %reason, "Media Foundation encoder rejected peak-constrained VBR; retrying with CBR");
                        }
                        // Shutdown releases the rejected transform. Use the same
                        // activation to create a clean instance for CBR.
                        let cbr_trace = Some(SetupTrace { info, rate_control: CBR });
                        setup_step(cbr_trace, "retry CBR", || {
                            drop(instance);
                            let mut fallback = Self::activate(activation, info, config.clone(), CBR)?;
                            fallback.configure(device, None)?;
                            fallback.vbr_fallback = Some(reason.to_string());
                            Ok(fallback)
                        })
                    }
                    Err(error) => Err(error),
                });
            match result {
                Ok(mut instance) => {
                    if instance.vbr_fallback.is_none() {
                        instance.vbr_fallback = vbr_rejected.map(str::to_owned);
                    }
                    return Ok(instance);
                }
                Err(error) if encoding => {
                    if device.is_none() {
                        tracing::warn!(codec = ?info.kind, hardware = info.hardware, %error, "could not configure Media Foundation encoder candidate");
                    }
                    last_error = error;
                }
                Err(error) => {
                    tracing::debug!(codec = ?info.kind, hardware = info.hardware, mft = ?attribute_string(activation, &MFT_FRIENDLY_NAME_Attribute), %error, "could not configure Media Foundation decoder candidate");
                }
            }
        }
        Err(last_error)
    }

    fn activate(
        activation: &IMFActivate,
        info: CodecInfo,
        config: Option<EncoderConfig>,
        rate_control: u32,
    ) -> Result<Self> {
        let encoding = config.is_some();
        let trace = encoding.then_some(SetupTrace { info, rate_control });
        let transform = setup_step(trace, "activate transform", || {
            // SAFETY: activation is a live enumerated COM object on this MTA.
            mf("activate transform", unsafe { activation.ActivateObject() })
        })?;
        let instance = Self {
            activation: activation.clone(),
            transform,
            events: None,
            input: 0,
            output: 0,
            need_input: 0,
            have_output: 0,
            event_wait_limit: Duration::from_secs(2),
            info,
            config,
            rate_control,
            vbr_fallback: None,
            identity: None,
            b_frames_set: None,
            gop_set: None,
            native_capable: false,
            gpu: None,
            streaming: false,
            base_pts: None,
            parameters: Vec::new(),
            decode_device: None,
            decoder_manager_attached: false,
            visible_size: None,
            #[cfg(test)]
            diagnose_decoder: false,
        };
        // SAFETY: this is the class identifier on the live activation object.
        if encoding
            && info.hardware
            && info.kind == CodecKind::H264
            && unsafe { activation.GetGUID(&MFT_TRANSFORM_CLSID_Attribute) }
                .is_ok_and(|clsid| clsid == AMD_H264_ENCODER)
        {
            // This driver uses a failed adapter lookup as an array index during
            // START_OF_STREAM. Reject it before any stream setup or probe frame.
            let version = amd_h264_encoder_version(&instance.transform);
            if !amd_h264_encoder_allowed(version) {
                tracing::warn!(
                    ?version,
                    "skipping AMD H.264 encoder due to a driver start-of-stream crash"
                );
                return Err(Error::UnsupportedCodec(info.kind));
            }
        }
        Ok(instance)
    }

    fn setup_trace(&self) -> Option<SetupTrace> {
        self.config.is_some().then_some(SetupTrace {
            info: self.info,
            rate_control: self.rate_control,
        })
    }

    fn configure(
        &mut self,
        device: Option<&ID3D11Device>,
        decoder_input: Option<&decoder::InputType>,
    ) -> Result<()> {
        let trace = self.setup_trace();
        // SAFETY: all COM calls are confined to the initialized worker thread;
        // pointers reference live typed objects and writable local outputs.
        unsafe {
            let attributes = setup_step(trace, "configure transform streams and events", || {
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
                Ok(attributes)
            })?;
            let verify = if let Some(config) = &self.config {
                self.native_capable = self.info.hardware
                    && attributes.GetUINT32(&MF_SA_D3D11_AWARE).unwrap_or(0) != 0;
                if let Some(device) = device {
                    if !self.native_capable {
                        return Err(error(
                            "configure D3D11 encoder",
                            "MFT does not declare D3D11 support",
                        ));
                    }
                    self.gpu = Some(setup_step(trace, "attach encoder D3D11 device", || {
                        gpu::GpuInput::new(device, &self.transform, config)
                    })?);
                }
                let codec: ICodecAPI = setup_step(trace, "get encoder controls", || {
                    mf("encoder controls", self.transform.cast())
                })?;
                setup_step(trace, "set low latency", || {
                    set_control(&codec, &CODECAPI_AVLowLatencyMode, &VARIANT::from(true))
                })?;
                setup_step(trace, "set rate control", || {
                    set_control(
                        &codec,
                        &CODECAPI_AVEncCommonRateControlMode,
                        &VARIANT::from(self.rate_control),
                    )
                })?;
                let peak = (self.rate_control == PEAK_CONSTRAINED_VBR)
                    .then(|| PeakVbrRates::new(config.bitrate_kbps));
                if let Some(rates) = peak {
                    let previous = setup_step(trace, "read default mean bitrate", || {
                        read_control(&codec, &CODECAPI_AVEncCommonMeanBitRate)
                    });
                    rates.set(&codec, previous, trace)?;
                } else {
                    setup_step(trace, "set mean bitrate", || {
                        set_control(
                            &codec,
                            &CODECAPI_AVEncCommonMeanBitRate,
                            &VARIANT::from(config.bitrate_kbps * 1000),
                        )
                    })?;
                }
                setup_step(trace, "set keyframe controls", || -> Result<()> {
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
                        self.b_frames_set = Some(0);
                    }
                    if supports_control(&codec, &CODECAPI_AVEncMPVGOPSize) {
                        set_control(
                            &codec,
                            &CODECAPI_AVEncMPVGOPSize,
                            &VARIANT::from(config.keyframe_interval),
                        )?;
                        self.gop_set = Some(config.keyframe_interval);
                    }
                    Ok(())
                })?;
                setup_step(trace, "set encoder output type", || {
                    let output = media_type(subtype(self.info.kind), Some(config))?;
                    mf(
                        "bitrate media type",
                        output.SetUINT32(&MF_MT_AVG_BITRATE, config.bitrate_kbps * 1000),
                    )?;
                    mf(
                        "encoder output type",
                        self.transform.SetOutputType(self.output, &output, 0),
                    )
                })?;
                setup_step(trace, "set encoder input type", || {
                    let input = media_type(MFVideoFormat_NV12, Some(config))?;
                    mf(
                        "encoder NV12 input",
                        self.transform.SetInputType(self.input, &input, 0),
                    )
                })?;
                if tracing::enabled!(tracing::Level::INFO) {
                    self.identity = Some(setup_step(trace, "read encoder identity", || {
                        MftIdentity::read(&self.activation, &attributes)
                    }));
                }
                peak.map(|rates| (codec, rates))
            } else {
                // Some system decoders expose low latency as an attribute only.
                let attribute = attributes.SetUINT32(&MF_LOW_LATENCY, 1);
                let codec = self.transform.cast::<ICodecAPI>();
                let before_types = codec.as_ref().map(|codec| {
                    // The system H.264 decoder uses UI4 here, while the other
                    // documented implementations use BOOL. Accommodate either.
                    let value = if self.info.kind == CodecKind::H264 {
                        VARIANT::from(1u32)
                    } else {
                        VARIANT::from(true)
                    };
                    let result = codec.SetValue(&CODECAPI_AVLowLatencyMode, &value);
                    if result.is_err() && self.info.kind == CodecKind::H264 {
                        let _ = codec.SetValue(&CODECAPI_AVLowLatencyMode, &VARIANT::from(true));
                    }
                    result
                });
                if let Some(device) = &self.decode_device {
                    let aware = attributes.GetUINT32(&MF_SA_D3D11_AWARE);
                    #[cfg(test)]
                    if self.diagnose_decoder {
                        println!("  MF_SA_D3D11_AWARE={aware:?}");
                        decode_diagnostics::print_output_types(
                            self,
                            "before manager, before input type",
                        );
                    }
                    if aware.unwrap_or(0) == 0 {
                        #[cfg(test)]
                        if self.diagnose_decoder {
                            println!(
                                "  MFT_MESSAGE_SET_D3D_MANAGER skipped (MFT lacks D3D11 awareness)"
                            );
                        }
                        return Err(error(
                            "configure decoder D3D11 manager",
                            "MFT is not D3D11-aware",
                        ));
                    }
                    let status = device.set_manager(&self.transform);
                    #[cfg(test)]
                    if self.diagnose_decoder {
                        println!("  MFT_MESSAGE_SET_D3D_MANAGER HRESULT={status}");
                    }
                    mf("configure decoder D3D11 manager", status.ok())?;
                    self.decoder_manager_attached = true;
                    #[cfg(test)]
                    if self.diagnose_decoder {
                        decode_diagnostics::print_output_types(
                            self,
                            "after manager, before input type",
                        );
                    }
                }
                let input = match decoder_input {
                    Some(format) => format.media_type(self.info.kind)?,
                    None => media_type(subtype(self.info.kind), None)?,
                };
                mf(
                    "decoder input type",
                    self.transform.SetInputType(self.input, &input, 0),
                )?;
                self.output_type(decoder_input.map(|input| input.dimensions))?;
                if self.info.kind == CodecKind::H265 {
                    // Request the mode again with both media types in place,
                    // before the decoder starts accepting samples.
                    let after_types = codec.as_ref().map(|codec| {
                        codec.SetValue(&CODECAPI_AVLowLatencyMode, &VARIANT::from(true))
                    });
                    tracing::debug!(
                        ?attribute,
                        ?before_types,
                        ?after_types,
                        "HEVC decoder low latency requests"
                    );
                }
                None
            };
            self.streaming = true;
            setup_step(trace, "begin streaming", || {
                mf(
                    "begin codec stream",
                    self.transform
                        .ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0),
                )
            })?;
            setup_step(trace, "start stream", || {
                mf(
                    "start codec stream",
                    self.transform
                        .ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0),
                )
            })?;
            if let Some((codec, rates)) = verify {
                rates.verify(&codec, trace)?;
            }
        }
        Ok(())
    }

    fn log_encoder(&self, cpu_reason: Option<&str>) {
        let (Some(config), Some(identity)) = (&self.config, &self.identity) else {
            return;
        };
        let clsid = identity.clsid;
        let system_h264 = clsid == Some(SYSTEM_H264_ENCODER);
        // A VBR instance reaches this point only if every readback matched.
        let peak = (self.rate_control == PEAK_CONSTRAINED_VBR)
            .then(|| PeakVbrRates::new(config.bitrate_kbps));
        let input_fallback = cpu_reason.or({
            if !self.info.hardware {
                Some("software MFT")
            } else if !self.native_capable {
                Some("MFT does not declare D3D11 support")
            } else {
                None
            }
        });
        tracing::info!(
            mft = identity.name.as_deref().unwrap_or(if system_h264 { "H264 Encoder MFT" } else { "unavailable" }),
            vendor = identity.vendor.as_deref().unwrap_or(if system_h264 { "Microsoft" } else { "unavailable" }),
            ?clsid,
            hardware = self.info.hardware,
            codec = ?self.info.kind,
            width = config.width,
            height = config.height,
            fps = config.framerate,
            input_path = if self.gpu.is_some() { "d3d11" } else { "cpu" },
            native_capable = self.native_capable,
            ?input_fallback,
            rate_control_set = rate_control_name(self.rate_control),
            rate_control_readback = ?peak.map(|_| PEAK_CONSTRAINED_VBR),
            vbr_fallback = ?self.vbr_fallback.as_deref(),
            mean_bps_set = config.bitrate_kbps * 1000,
            mean_bps_readback = ?peak.map(|rates| rates.mean_bps),
            peak_bps_set = ?peak.map(|rates| rates.peak_bps),
            peak_bps_readback = ?peak.map(|rates| rates.peak_bps),
            low_latency_set = true,
            b_frames_set = ?self.b_frames_set,
            gop_set = ?self.gop_set,
            "Media Foundation video encoder configured"
        );
    }

    fn output_type(&self, initial_size: Option<(u32, u32)>) -> Result<()> {
        let needs_allocation_hints = self.decode_device.is_some()
            && !DecodeDevice::set_output_allocation(&self.transform, self.output);
        #[cfg(test)]
        if self.diagnose_decoder {
            decode_diagnostics::print_output_types(self, "after input type or stream change");
        }
        self.select_nv12_type(initial_size)?;
        if needs_allocation_hints {
            // Some MFTs expose their output attributes only once both types are set.
            DecodeDevice::set_output_allocation(&self.transform, self.output);
        }
        #[cfg(test)]
        if self.diagnose_decoder {
            decode_diagnostics::print_selected_output(self);
        }
        Ok(())
    }

    fn select_nv12_type(&self, initial_size: Option<(u32, u32)>) -> Result<()> {
        // SAFETY: available types are owned COM results; NV12 is the only layout
        // accepted here, and dimensions/strides are checked before pixel reads.
        unsafe {
            for index in 0..128 {
                let available = self.transform.GetOutputAvailableType(self.output, index);
                if initial_size.is_some()
                    && available
                        .as_ref()
                        .is_err_and(|value| matches!(value.code(), MF_E_NO_MORE_TYPES | E_NOTIMPL))
                {
                    break;
                }
                let media = mf("decoder output types", available)?;
                if media.GetGUID(&MF_MT_SUBTYPE).ok() == Some(MFVideoFormat_NV12)
                    && self.transform.SetOutputType(self.output, &media, 0).is_ok()
                {
                    return Ok(());
                }
            }
            if let Some(dimensions) = initial_size {
                // Supply an initial output type if the MFT needs a sample
                // before it can describe its preferred format and layout.
                let media = decoder::sized_video_type(MFVideoFormat_NV12, dimensions)?;
                return mf(
                    "initial decoder NV12 output type",
                    self.transform.SetOutputType(self.output, &media, 0),
                );
            }
        }
        Err(error("decoder output type", "NV12 unavailable"))
    }

    fn wait(&mut self, input: bool) -> Result<()> {
        let Some(events) = &mut self.events else {
            return Ok(());
        };
        let deadline = Instant::now() + self.event_wait_limit;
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
            let provided = MFT_OUTPUT_STREAM_PROVIDES_SAMPLES.0 as u32
                | if self.decode_device.is_some() {
                    MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES.0 as u32
                } else {
                    0
                };
            let sample = if info.dwFlags & provided == 0 {
                if self.decode_device.is_some() {
                    return Err(error(
                        "decoder DXGI output",
                        format_args!(
                            "MFT requires caller-provided samples (flags={:#010x})",
                            info.dwFlags
                        ),
                    ));
                }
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
                    let sample = sample
                        .filter(|_| output.dwStatus != MFT_OUTPUT_DATA_BUFFER_NO_SAMPLE.0 as u32);
                    #[cfg(test)]
                    if self.diagnose_decoder
                        && let Some(sample) = &sample
                    {
                        decode_diagnostics::print_sample(sample, info.dwFlags);
                    }
                    return Ok(TransformOutput::Produced(sample));
                }
                MF_E_TRANSFORM_NEED_MORE_INPUT => {
                    return Ok(TransformOutput::NeedInput);
                }
                MF_E_TRANSFORM_STREAM_CHANGE if self.config.is_none() => {
                    self.output_type(None)?;
                    if let Some(diagnostics) = diagnostics.as_deref_mut() {
                        diagnostics.renegotiated = true;
                    }
                    if self.events.is_some() {
                        self.have_output = self.have_output.saturating_sub(1);
                        if self.decode_device.is_none() {
                            self.wait(false)?;
                        } else if self.have_output == 0 {
                            // The next HaveOutput event is handled by the poller.
                            return Ok(TransformOutput::Produced(None));
                        }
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

    fn encode(
        &mut self,
        bytes: &[u8],
        pts: i64,
        force: bool,
        conversion: Option<Duration>,
    ) -> Result<(Vec<EncodedPacket>, Option<EncodeStageTiming>)> {
        let config = self.config.as_ref().expect("encoder transform");
        let preparing = conversion.map(|_| Instant::now());
        let sample = input_sample(bytes, pts * 10, 10_000_000 / i64::from(config.framerate))?;
        let stages = conversion.zip(preparing.map(|start| start.elapsed()));
        self.encode_sample(sample, pts, force, stages, None)
    }

    fn encode_d3d11(
        &mut self,
        texture: &ID3D11Texture2D,
        pts: i64,
        force: bool,
    ) -> Result<(Vec<EncodedPacket>, Option<EncodeStageTiming>)> {
        let config = self.config.as_ref().expect("encoder transform");
        let gpu = self.gpu.as_mut().expect("D3D11 encoder transform");
        let started = Instant::now();
        let surface = gpu.convert(texture, config)?;
        let preparing = Instant::now();
        let sample = surface.sample(pts * 10, 10_000_000 / i64::from(config.framerate))?;
        let stages = (preparing.duration_since(started), preparing.elapsed());
        self.encode_sample(sample, pts, force, Some(stages), Some(started))
    }

    fn encode_sample(
        &mut self,
        input: IMFSample,
        pts: i64,
        force: bool,
        stages: Option<(Duration, Duration)>,
        gpu_started: Option<Instant>,
    ) -> Result<(Vec<EncodedPacket>, Option<EncodeStageTiming>)> {
        // SAFETY: encoder supports this control, verified during configuration.
        if force {
            let codec = mf("encoder controls", self.transform.cast::<ICodecAPI>())?;
            set_control(
                &codec,
                &CODECAPI_AVEncVideoForceKeyFrame,
                &VARIANT::from(1u32),
            )?;
        }
        let processing = stages.map(|_| Instant::now());
        self.submit(&input)?;
        drop(input);
        let TransformOutput::Produced(Some(sample)) = self.process_output(None)? else {
            return Ok((Vec::new(), None));
        };
        let completed = Instant::now();
        let codec_processing = processing.map(|start| completed.duration_since(start));
        let mut data = sample_bytes(&sample)?;
        // SAFETY: native output sample stores its timestamp and clean-point flag.
        let (output_pts, mut keyframe) = unsafe {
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
        let timing = if pts == output_pts {
            stages.zip(codec_processing).map(
                |((color_conversion, input_sample), codec_processing)| {
                    if let Some(gpu_started) = gpu_started {
                        tracing::trace!(
                            pts_us = pts,
                            gpu_conversion_submit_us = color_conversion.as_micros(),
                            input_sample_us = input_sample.as_micros(),
                            gpu_conversion_to_output_us =
                                completed.duration_since(gpu_started).as_micros(),
                            "D3D11 encoder input timing"
                        );
                    }
                    EncodeStageTiming {
                        color_conversion,
                        input_sample,
                        codec_processing,
                    }
                },
            )
        } else {
            None
        };
        Ok((
            vec![EncodedPacket {
                data,
                keyframe,
                pts: output_pts,
            }],
            timing,
        ))
    }

    fn bitrate(&mut self, bitrate: u32) -> Result<()> {
        // SAFETY: runtime encoder controls were verified at configuration.
        let codec = mf("encoder controls", self.transform.cast::<ICodecAPI>())?;
        let config = self.config.as_mut().expect("encoder transform");
        if self.rate_control == PEAK_CONSTRAINED_VBR {
            let rates = PeakVbrRates::new(bitrate);
            rates.set(&codec, Some(config.bitrate_kbps * 1000), None)?;
            rates.verify(&codec, None)?;
        } else {
            set_control(
                &codec,
                &CODECAPI_AVEncCommonMeanBitRate,
                &VARIANT::from(bitrate * 1000),
            )?;
        }
        config.bitrate_kbps = bitrate;
        Ok(())
    }

    fn decode(&mut self, packet: &EncodedPacket) -> Result<Option<DecoderOutput>> {
        let nals = if self.info.kind == CodecKind::Av1 {
            native::av1_sequence(&packet.data)?;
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
        // SAFETY: these are typed attributes of the live COM sample. SetBlob
        // copies the NAL lengths.
        unsafe {
            mf(
                "keyframe attribute",
                sample.SetUINT32(&MFSampleExtension_CleanPoint, u32::from(packet.keyframe)),
            )?;
            if self.info.kind == CodecKind::H265 {
                mf(
                    "HEVC sample NAL lengths",
                    sample.SetBlob(
                        &MF_NALU_LENGTH_INFORMATION,
                        &decoder::hevc_sample_lengths(&packet.data, &nals),
                    ),
                )?;
            }
        }
        let completed = self
            .decode_device
            .as_mut()
            .map(DecodeDevice::before_input)
            .transpose()?
            .flatten();
        self.submit(&sample)?;
        self.base_pts = Some(base);
        if let Some(device) = &mut self.decode_device {
            device.accepted_input();
            return Ok(self.poll_decoder()?.or(completed));
        }

        let mut diagnostics = OutputDiagnostics::default();
        let mut frame = None;
        while let TransformOutput::Produced(sample) =
            self.process_output(first_keyframe.then_some(&mut diagnostics))?
        {
            if let Some(sample) = sample {
                frame = Some(sample);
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
                frame = Some(sample);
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
        let Some(sample) = frame else {
            return Ok(None);
        };
        let media = self.decoded_media_type()?;
        self.decoded_cpu_frame(&sample, base, &media).map(Some)
    }

    fn decoded_cpu_frame(
        &self,
        sample: &IMFSample,
        base: i64,
        media: &IMFMediaType,
    ) -> Result<DecoderOutput> {
        let DecodedGeometry {
            width,
            height,
            aperture,
            pts,
        } = self.decoded_geometry(sample, base, media)?;
        // SAFETY: the output type is NV12 and its stride is a scalar attribute.
        let stride = unsafe { media.GetUINT32(&MF_MT_DEFAULT_STRIDE) }.unwrap_or(width) as i32;
        if stride < width as i32 || !width.is_multiple_of(2) || !height.is_multiple_of(2) {
            return Err(Error::InvalidFrame(
                "decoder returned unsupported NV12 stride or dimensions",
            ));
        }
        let bytes = sample_bytes(sample)?;
        native::visible_nv12(&bytes, (width, height), stride as usize, aperture, pts)
            .map(DecoderOutput::Cpu)
    }

    fn poll_decoder(&mut self) -> Result<Option<DecoderOutput>> {
        let Some((base, device)) = self.base_pts.zip(self.decode_device.as_mut()) else {
            return Ok(None);
        };
        let completed = device.poll_completed()?;
        if let Some(events) = &mut self.events {
            loop {
                let event = match events.next(Duration::ZERO) {
                    Ok(event) => event,
                    Err(Error::WorkerTimedOut { .. }) => break,
                    Err(error) => return Err(error),
                };
                // SAFETY: this COM event belongs to the transform on its owner MTA.
                let kind = unsafe {
                    mf(
                        "decode event status",
                        mf("decode event status", event.GetStatus())?.ok(),
                    )?;
                    mf("decode event type", event.GetType())? as i32
                };
                if kind == METransformNeedInput.0 {
                    self.need_input += 1;
                }
                if kind == METransformHaveOutput.0 {
                    self.have_output += 1;
                }
            }
        }
        while self.events.is_none() || self.have_output > 0 {
            match self.process_output(None)? {
                TransformOutput::Produced(Some(sample)) => {
                    // Capture geometry before a later output can change the
                    // media type. Replacing this sample releases its NV12 slice.
                    let media = self.decoded_media_type()?;
                    let DecodedGeometry { aperture, pts, .. } =
                        self.decoded_geometry(&sample, base, &media)?;
                    self.decode_device
                        .as_mut()
                        .expect("native decoder")
                        .offer_sample(sample, aperture, pts);
                }
                TransformOutput::Produced(None) => {}
                TransformOutput::NeedInput => {
                    self.have_output = 0;
                    break;
                }
            }
        }
        let device = self.decode_device.as_mut().expect("native decoder");
        let completed = device.poll_completed()?.or(completed);
        device.start_latest_conversion()?;
        device.log_gpu_stats(false);
        Ok(completed)
    }

    fn decoded_media_type(&self) -> Result<IMFMediaType> {
        // SAFETY: the output media type is queried on the transform's owner MTA.
        mf("decoded media type", unsafe {
            self.transform.GetOutputCurrentType(self.output)
        })
    }

    fn decoded_geometry(
        &self,
        sample: &IMFSample,
        base: i64,
        media: &IMFMediaType,
    ) -> Result<DecodedGeometry> {
        // SAFETY: the media type and sample belong to this MTA.
        unsafe {
            let dimensions = mf("decoded dimensions", media.GetUINT64(&MF_MT_FRAME_SIZE))?;
            let width = (dimensions >> 32) as u32;
            let height = dimensions as u32;
            crate::frame::validate_dimensions(width, height)?;
            let pts = (mf("decoded timestamp", sample.GetSampleTime())? / 10)
                .checked_add(base)
                .ok_or(Error::InvalidPacket("decoded timestamp overflow"))?;
            let (x, y, visible_width, visible_height) = display_aperture(media, width, height)?;
            let (visible_width, visible_height) = crate::decode_output::crop_decoder_padding(
                (visible_width, visible_height),
                self.visible_size,
            );
            Ok(DecodedGeometry {
                width,
                height,
                aperture: (x, y, visible_width, visible_height),
                pts,
            })
        }
    }
}

impl Drop for Transform {
    fn drop(&mut self) {
        if let Some(device) = &mut self.decode_device {
            device.log_gpu_stats(true);
            // Driver teardown may block. Release idle BGRA allocations first
            // while in-flight conversions and readers keep their own leases.
            device.retire_output_pool();
        }
        // SAFETY: teardown stays on the owner MTA, before MFShutdown/CoUninitialize.
        setup_step(self.setup_trace(), "shut down transform", || unsafe {
            if self.streaming {
                let _ = self.transform.ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
                let _ = self
                    .transform
                    .ProcessMessage(MFT_MESSAGE_NOTIFY_END_STREAMING, 0);
            }
            if self.decoder_manager_attached {
                let _ = self
                    .transform
                    .ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, 0);
            }
            let _ = self.activation.ShutdownObject();
        });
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
            let rect = (
                area.OffsetX.value as u32,
                area.OffsetY.value as u32,
                area.Area.cx as u32,
                area.Area.cy as u32,
            );
            if rect.0 + rect.2 > width || rect.1 + rect.3 > height {
                return Err(Error::InvalidFrame(
                    "display aperture exceeds decoded frame",
                ));
            }
            return Ok(rect);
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

fn read_control<T: for<'a> TryFrom<&'a VARIANT>>(codec: &ICodecAPI, key: &GUID) -> Option<T> {
    // SAFETY: CodecAPI owns the call; the returned VARIANT clears on drop.
    let value = unsafe { codec.GetValue(key) }.ok()?;
    if value.is_empty() {
        return None;
    }
    T::try_from(&value).ok()
}

fn attribute_string(attributes: &IMFAttributes, key: &GUID) -> Option<String> {
    // SAFETY: GetString receives a writable buffer including space for the NUL.
    unsafe {
        let length = attributes.GetStringLength(key).ok()? as usize;
        let mut value = vec![0; length + 1];
        attributes.GetString(key, &mut value, None).ok()?;
        (length != 0).then(|| String::from_utf16_lossy(&value[..length]))
    }
}

#[derive(Clone, Copy)]
struct PeakVbrRates {
    mean_bps: u32,
    peak_bps: u32,
}

impl PeakVbrRates {
    fn new(bitrate_kbps: u32) -> Self {
        let mean_bps = bitrate_kbps * 1000;
        Self {
            mean_bps,
            peak_bps: mean_bps * 2,
        }
    }

    fn set(
        self,
        codec: &ICodecAPI,
        previous_mean: Option<u32>,
        trace: Option<SetupTrace>,
    ) -> Result<()> {
        let mut rates = [
            (
                "set mean bitrate",
                &CODECAPI_AVEncCommonMeanBitRate,
                self.mean_bps,
            ),
            (
                "set peak bitrate",
                &CODECAPI_AVEncCommonMaxBitRate,
                self.peak_bps,
            ),
        ];
        // Maintain peak >= mean even between the two writes.
        if previous_mean.is_some_and(|previous| previous < self.mean_bps) {
            rates.swap(0, 1);
        }
        for (step, key, value) in rates {
            setup_step(trace, step, || {
                set_control(codec, key, &VARIANT::from(value))
            })?;
        }
        Ok(())
    }

    fn verify(self, codec: &ICodecAPI, trace: Option<SetupTrace>) -> Result<()> {
        for (name, key, expected) in [
            (
                "read rate control",
                &CODECAPI_AVEncCommonRateControlMode,
                PEAK_CONSTRAINED_VBR,
            ),
            (
                "read mean bitrate",
                &CODECAPI_AVEncCommonMeanBitRate,
                self.mean_bps,
            ),
            (
                "read peak bitrate",
                &CODECAPI_AVEncCommonMaxBitRate,
                self.peak_bps,
            ),
        ] {
            let readback = setup_step(trace, name, || read_control::<u32>(codec, key));
            if readback != Some(expected) {
                return Err(error(
                    "verify peak-constrained VBR",
                    format_args!("{name}: set {expected}, read {readback:?}"),
                ));
            }
        }
        Ok(())
    }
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

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };

    // These tests deliberately hold the process-wide lock while another worker starts.
    static STARTUP_TESTS: Mutex<()> = Mutex::new(());

    #[test]
    fn amd_h264_encoder_requires_a_version_outside_the_workaround() {
        assert!(!amd_h264_encoder_allowed(Some([32, 0, 21030, 2001])));
        assert!(!amd_h264_encoder_allowed(None));
        assert!(amd_h264_encoder_allowed(Some([32, 0, 21030, 2000])));
        assert!(amd_h264_encoder_allowed(Some([32, 0, 21030, 2002])));
    }

    #[test]
    #[ignore = "prints Windows HEVC registration and capability diagnostics"]
    fn hevc_decoder_registration_diagnostics() {
        let _runtime = Runtime::new().unwrap();
        let nv12 = MFT_REGISTER_TYPE_INFO {
            guidMajorType: MFMediaType_Video,
            guidSubtype: MFVideoFormat_NV12,
        };
        for (name, subtype) in [
            ("HEVC", MFVideoFormat_HEVC),
            ("HEVC_ES", MFVideoFormat_HEVC_ES),
        ] {
            let hevc = MFT_REGISTER_TYPE_INFO {
                guidMajorType: MFMediaType_Video,
                guidSubtype: subtype,
            };
            for (mode, flags) in [
                ("hardware", MFT_ENUM_FLAG_HARDWARE),
                ("software-sync", MFT_ENUM_FLAG_SYNCMFT),
                ("software-async", MFT_ENUM_FLAG_ASYNCMFT),
            ] {
                for (output, filter) in [("any", None), ("NV12", Some(&nv12 as *const _))] {
                    let mut matches = Activations {
                        pointer: ptr::null_mut(),
                        count: 0,
                    };
                    // SAFETY: The guard owns every activated reference and the returned array.
                    let result = unsafe {
                        MFTEnumEx(
                            MFT_CATEGORY_VIDEO_DECODER,
                            flags | MFT_ENUM_FLAG_SORTANDFILTER,
                            Some(&hevc),
                            filter,
                            &mut matches.pointer,
                            &mut matches.count,
                        )
                    };
                    println!(
                        "{name} {mode} output={output}: {} candidate(s), {result:?}",
                        matches.count
                    );
                }
            }
        }
        let usable: Vec<_> = decoders()
            .into_iter()
            .filter(|info| info.kind == CodecKind::H265)
            .collect();
        println!("Application HEVC decoder probe: {usable:?}");
    }

    #[test]
    #[ignore = "requires the Windows HEVC video decoder"]
    fn hevc_decoder_probe_and_three_frames() -> Result<()> {
        verify_windows_decoder(CodecKind::H265)
    }

    #[test]
    #[ignore = "requires the Windows AV1 video decoder"]
    fn av1_decoder_probe_and_three_frames() -> Result<()> {
        verify_windows_decoder(CodecKind::Av1)
    }

    fn verify_windows_decoder(kind: CodecKind) -> Result<()> {
        // Test the installed MF decoders directly, independently of negotiation.
        let packets = decoder::probe_packets(kind).expect("decoder fixture");
        let mut passed = false;
        for hardware in [true, false] {
            let info = CodecInfo { kind, hardware };
            let mut decoder = match Decoder::for_presentation(info, DecodeTarget::Cpu, None) {
                Ok(decoder) => decoder,
                Err(error) => {
                    println!("{info:?}: {error}");
                    continue;
                }
            };
            decoder::verify_probe_frames(&packets, false, |packet| {
                decoder.decode_for_presentation(packet)
            })?;
            let (width, height) = decoder::PROBE_DIMENSIONS;
            println!("{info:?} decoded all three {width}x{height} frames before the next input");
            passed = true;
        }
        assert!(passed, "no usable {kind:?} Media Foundation decoder");
        Ok(())
    }

    #[test]
    fn windows_decoder_capabilities_exclude_av1() {
        let decoders = crate::available_decoders();
        assert!(decoders.iter().all(|info| info.kind != CodecKind::Av1));
    }

    #[test]
    #[ignore = "requires the Windows H.264 decoder and a D3D11 video adapter"]
    fn h264_system_d3d11_three_frames() -> Result<()> {
        verify_d3d11_decoder(CodecKind::H264)
    }

    #[test]
    #[ignore = "requires the Windows HEVC extension and a D3D11 video adapter"]
    fn hevc_extension_d3d11_three_frames() -> Result<()> {
        verify_d3d11_decoder(CodecKind::H265)
    }

    #[test]
    #[ignore = "requires the Windows AV1 extension and a D3D11 video adapter"]
    fn av1_extension_d3d11_three_frames() -> Result<()> {
        verify_d3d11_decoder(CodecKind::Av1)
    }

    fn verify_d3d11_decoder(kind: CodecKind) -> Result<()> {
        let adapter = default_d3d11_adapter()?;
        println!("Testing software-registered {kind:?} on DXGI adapter {adapter:#018x}");
        let info = CodecInfo {
            kind,
            hardware: false,
        };
        let mut decoder = crate::create_presentation_decoder(info, DecodeTarget::D3d11(adapter))?;
        let packets = decoder::probe_packets(kind).expect("decoder fixture");
        decoder::verify_probe_frames(&packets, true, |packet| {
            let frame = decoder.decode_for_presentation(packet)?;
            let frame = decoder::wait_for_probe_output(frame, || decoder.poll_for_presentation())?;
            if let Some(DecoderOutput::Native(frame)) = &frame {
                let crate::DecodedSurface::D3d11(surface) = &frame.surface;
                let shared = surface
                    .shared_bgra()
                    .map_err(|reason| error("share decoded BGRA surface", reason))?;
                assert_eq!(shared.adapter(), adapter);
            }
            Ok(frame)
        })?;
        let (width, height) = decoder::PROBE_DIMENSIONS;
        println!("{kind:?} verified {width}x{height} D3D11 probe output");
        Ok(())
    }

    #[test]
    fn concurrent_encoder_startups_do_not_overlap() {
        let _test = STARTUP_TESTS.lock().unwrap_or_else(PoisonError::into_inner);
        let active = Arc::new(AtomicUsize::new(0));
        let (entered, starts) = mpsc::channel();
        thread::scope(|scope| {
            let mut workers = Vec::new();
            let mut releases = Vec::new();
            for (index, kind) in [CodecKind::H264, CodecKind::Av1].into_iter().enumerate() {
                let entered = entered.clone();
                let active = active.clone();
                let (release, blocked) = mpsc::channel();
                releases.push(release);
                workers.push(scope.spawn(move || {
                    Worker::start(
                        CodecInfo {
                            kind,
                            hardware: true,
                        },
                        true,
                        WORKER_TIMEOUT,
                        move || {
                            let previous = active.fetch_add(1, Ordering::SeqCst);
                            entered.send((index, previous)).unwrap();
                            blocked.recv_timeout(WORKER_TIMEOUT).unwrap();
                            active.fetch_sub(1, Ordering::SeqCst);
                            Ok(())
                        },
                        |(), _| {},
                    )
                }));
            }
            let (first, previous) = starts.recv_timeout(WORKER_TIMEOUT).unwrap();
            assert_eq!(previous, 0);
            assert!(matches!(
                ENCODER_LIFECYCLE.try_lock(),
                Err(TryLockError::WouldBlock)
            ));
            assert!(matches!(
                starts.recv_timeout(Duration::from_millis(50)),
                Err(mpsc::RecvTimeoutError::Timeout)
            ));
            releases[first].send(()).unwrap();
            let (second, previous) = starts.recv_timeout(WORKER_TIMEOUT).unwrap();
            assert_ne!(first, second);
            assert_eq!(previous, 0);
            releases[second].send(()).unwrap();
            for worker in workers {
                worker.join().unwrap().unwrap();
            }
        });
    }

    #[test]
    fn stalled_encoder_probe_keeps_later_candidates_out_of_driver() {
        let _test = STARTUP_TESTS.lock().unwrap_or_else(PoisonError::into_inner);
        let (release, blocked) = mpsc::channel();
        let blocked = Arc::new(Mutex::new(blocked));
        let (entered, starts) = mpsc::channel();
        let codecs = probe_candidates(true, Duration::from_millis(200), move |info| {
            entered.send(info).unwrap();
            if info.kind == CodecKind::H264 && info.hardware {
                return blocked.lock().unwrap().recv_timeout(WORKER_TIMEOUT).is_ok();
            }
            true
        });
        release.send(()).unwrap();
        let software = CodecInfo {
            kind: CodecKind::H264,
            hardware: false,
        };
        assert_eq!(codecs, [software]);
        assert_eq!(starts.recv_timeout(WORKER_TIMEOUT).unwrap(), software);
        assert_eq!(
            starts.recv_timeout(WORKER_TIMEOUT).unwrap(),
            CodecInfo {
                hardware: true,
                ..software
            }
        );
        assert!(matches!(
            starts.recv_timeout(WORKER_TIMEOUT),
            Err(mpsc::RecvTimeoutError::Disconnected)
        ));
    }

    #[test]
    fn encoder_start_timeout_retries_with_cbr() {
        let _test = STARTUP_TESTS.lock().unwrap_or_else(PoisonError::into_inner);
        struct LateStartup {
            ran: bool,
            discarded: mpsc::Sender<bool>,
        }
        impl Drop for LateStartup {
            fn drop(&mut self) {
                let _ = self.discarded.send(!self.ran);
            }
        }

        let hardware = CodecInfo {
            kind: CodecKind::H264,
            hardware: true,
        };
        for allow_software in [false, true] {
            let mut attempts = Vec::new();
            let (release, stalled) = mpsc::channel();
            let (entered, started) = mpsc::channel();
            let (late, discarded) = mpsc::channel();
            let mut stall = Some((stalled, entered, late));
            let (worker, backend) =
                open_encoder_worker(hardware, allow_software, |info, reason| {
                    attempts.push((info.hardware, initial_rate_control(info, reason.is_some())));
                    if reason.is_none() {
                        let (stalled, entered, late) = stall.take().unwrap();
                        return Worker::start(
                            info,
                            true,
                            Duration::from_millis(100),
                            move || {
                                entered.send(()).unwrap();
                                stalled.recv_timeout(WORKER_TIMEOUT).unwrap();
                                Ok(LateStartup {
                                    ran: false,
                                    discarded: late,
                                })
                            },
                            |mut state, _| state.ran = true,
                        );
                    }
                    assert!(matches!(
                        reason,
                        Some(Error::WorkerTimedOut {
                            operation: "start codec worker",
                        })
                    ));
                    started.recv_timeout(WORKER_TIMEOUT).unwrap();
                    release.send(()).unwrap();
                    Worker::start(info, true, WORKER_TIMEOUT, || Ok(()), |(), _| {})
                })
                .unwrap();
            assert_eq!(
                attempts,
                [(true, PEAK_CONSTRAINED_VBR), (!allow_software, CBR)]
            );
            assert_eq!(backend.hardware, !allow_software);
            drop(worker);
            assert!(discarded.recv_timeout(WORKER_TIMEOUT).unwrap());
        }
    }
}
