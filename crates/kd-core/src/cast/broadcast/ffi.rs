use std::{
    ffi::{CStr, c_char},
    path::PathBuf,
    ptr, slice,
    sync::{
        Arc, Mutex,
        atomic::{AtomicU32, Ordering},
        mpsc,
    },
    thread,
    time::Duration,
};

use kd_capture::DisplayInfo;
use kd_proto::v1::{
    Capabilities, CastRequest, CastSourceKind, ChannelKind, Codec, Hello, Platform, VideoFrame,
};
use kd_session::runtime::{CastVideo, CastVideoInput};
use serde::Serialize;
use tokio::{sync::watch, task::LocalSet, time::timeout};
use zeroize::Zeroizing;

use super::{
    super::{
        Screen, SelectedDisplay, Sender, SourceKind, Status, failure, platform_name, safe_name,
    },
    Setup,
};
use crate::{Node, NodeConfig, Result};

const H264: u32 = 1;
const HEVC: u32 = 2;
const MAX_CONFIG_BYTES: usize = 16 * 1024;
const MAX_FRAME_BYTES: usize = 512 * 1024;

#[derive(Serialize)]
struct ReceiverScreen {
    pixel_width: u32,
    pixel_height: u32,
    scale: f64,
    refresh_hz: f64,
    platform: &'static str,
    touch: bool,
}

impl From<Screen> for ReceiverScreen {
    fn from(screen: Screen) -> Self {
        Self {
            pixel_width: screen.pixel_width,
            pixel_height: screen.pixel_height,
            scale: screen.scale,
            refresh_hz: screen.refresh_hz,
            platform: platform_name(screen.platform()),
            touch: screen.touch,
        }
    }
}

#[derive(Serialize)]
struct Snapshot {
    phase: &'static str,
    reason: Option<String>,
    screen: Option<ReceiverScreen>,
}

struct LiveState {
    snapshot: Mutex<Snapshot>,
    codec: AtomicU32,
    input: CastVideoInput,
}

impl LiveState {
    fn publish(&self, phase: &'static str, reason: Option<&str>, screen: Option<Screen>) {
        let mut state = self.snapshot.lock().expect("broadcast snapshot");
        state.phase = phase;
        state.reason = reason.map(str::to_owned);
        if let Some(screen) = screen {
            state.screen = Some(screen.into());
        }
    }

    fn waiting_for_approval(&self, sas: &str) {
        // The extension forwards the existing snapshot fields to the app. This
        // field carries the SAS only for the waiting phase.
        self.publish("waitingApproval", Some(sas), None);
    }
}

/// Opaque sender handle owned by the extension.
pub struct Broadcast {
    state: Arc<LiveState>,
    stop: watch::Sender<bool>,
    finished: mpsc::Receiver<()>,
}

fn selected_codecs(mask: u32) -> Vec<i32> {
    [(H264, Codec::H264), (HEVC, Codec::H265)]
        .into_iter()
        .filter(|(flag, _)| mask & flag != 0)
        .map(|(_, codec)| codec as i32)
        .collect()
}

impl Broadcast {
    fn start(setup: Setup, data_dir: PathBuf, codecs: Vec<i32>) -> Option<Self> {
        let (video, input) = CastVideo::encoded();
        let state = Arc::new(LiveState {
            snapshot: Mutex::new(Snapshot {
                phase: "connecting",
                reason: None,
                screen: None,
            }),
            codec: AtomicU32::new(0),
            input,
        });
        let (stop, stopped) = watch::channel(false);
        let (done, finished) = mpsc::channel();
        let worker_state = state.clone();
        thread::Builder::new()
            .name("broadcast-upload".into())
            .spawn(move || {
                if let Ok(runtime) = tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .max_blocking_threads(2)
                    .thread_keep_alive(Duration::from_secs(1))
                    .build()
                {
                    let reason = runtime.block_on(LocalSet::new().run_until(run(
                        setup,
                        data_dir,
                        codecs,
                        video,
                        &worker_state,
                        stopped,
                    )));
                    worker_state.codec.store(0, Ordering::Release);
                    worker_state.publish("ended", Some(reason), None);
                    runtime.shutdown_timeout(Duration::from_millis(100));
                } else {
                    worker_state.publish("ended", Some("castUnreachable"), None);
                }
                let _ = done.send(());
            })
            .ok()?;
        Some(Self {
            state,
            stop,
            finished,
        })
    }
}

async fn run(
    mut setup: Setup,
    data_dir: PathBuf,
    codecs: Vec<i32>,
    video: CastVideo,
    state: &LiveState,
    mut stopped: watch::Receiver<bool>,
) -> &'static str {
    if *stopped.borrow() {
        return "local";
    }
    let connected = tokio::select! {
        biased;
        _ = stopped.wait_for(|&stop| stop) => return "local",
        connected = timeout(Duration::from_secs(95), connect(&mut setup, data_dir, codecs, state)) => connected,
    };
    let (sender, connected) = match connected {
        Ok(Ok(connected)) => connected,
        Ok(Err(error)) => {
            tracing::debug!(%error, "broadcast connection ended");
            return match super::super::status(&error) {
                Status::CodeWrong => "castCodeWrong",
                Status::CodeExpired => "castCodeExpired",
                Status::Rejected => "castRejected",
                Status::Busy => "castBusy",
                Status::ReceiveDisabled => "castReceiveDisabled",
                Status::Unsupported => "castUnsupported",
                Status::PolicyDenied => "castPolicyDenied",
                Status::AppClosed => "nearAppClosed",
                _ => "castUnreachable",
            };
        }
        Err(_) => return "castUnreachable",
    };
    let codec = match connected.codec {
        Codec::H264 => H264,
        Codec::H265 => HEVC,
        _ => return "castUnsupported",
    };
    let display = DisplayInfo {
        id: "screen".into(),
        name: safe_name(&setup.source.name),
        width: setup.source.width.clamp(1, 32768),
        height: setup.source.height.clamp(1, 32768),
        scale_factor: 1.0,
        position_pixels: Default::default(),
        position_points: Default::default(),
        is_primary: true,
        is_virtual: false,
    };
    let resources = crate::resources::video_only_resources(Box::new(SelectedDisplay(display)));
    let Ok(outgoing) = connected.serve(
        resources,
        video.clone(),
        sender.collaboration,
        None,
        sender.node.cast_policy.subscribe(),
    ) else {
        return "castUnreachable";
    };

    // Keep Argon2 and video allocations in separate phases.
    state.codec.store(codec, Ordering::Release);
    let ready = tokio::select! {
        biased;
        _ = stopped.wait_for(|&stop| stop) => {
            // The FFI wait can finish first. Keep the worker alive through the
            // authenticated Close exchange and its own transport timeout.
            outgoing.stop().await;
            return "local";
        }
        reason = outgoing.wait_closed() => return close_reason(&reason),
        ready = video.wait_ready() => ready,
    };
    if ready.is_err() {
        return "castUnsupported";
    }
    state.publish("live", None, Some(outgoing.screen));
    tokio::select! {
        reason = outgoing.wait_closed() => close_reason(&reason),
        _ = stopped.wait_for(|&stop| stop) => {
            outgoing.stop().await;
            "local"
        }
    }
}

fn close_reason(reason: &str) -> &'static str {
    match reason {
        "normal" | "host_shutdown" | "disconnected_by_host" => "normal",
        "replaced" => "replaced",
        "network" => "network",
        "protocol_error" => "protocol_error",
        "auth_failed" => "auth_failed",
        "permission_denied" => "permission_denied",
        "idle_timeout" => "idle_timeout",
        "internal_error" => "internal_error",
        "windows_session_ended" => "windows_session_ended",
        "ended_by_policy" => "castPolicyDenied",
        _ => "castUnreachable",
    }
}

async fn connect(
    setup: &mut Setup,
    data_dir: PathBuf,
    codecs: Vec<i32>,
    state: &LiveState,
) -> Result<(Sender, super::super::ConnectedCast)> {
    let code = setup.code.take().map(Zeroizing::new);
    let proxy = setup.proxy.take().map(Zeroizing::new);
    let proxy = proxy
        .as_ref()
        .map(|url| url.parse::<crate::ProxyConfig>())
        .transpose()
        .map_err(|_| failure(Status::Unreachable))?;
    let node = Node::new(NodeConfig {
        data_dir: Some(data_dir),
        device_name: Some(std::mem::take(&mut setup.device_name)),
        server: Some(setup.server.take().unwrap_or_default()),
        server_key: setup.server_key,
        proxy,
        ..Default::default()
    })?;
    node.set_controller_only(true).await?;
    let sender = Sender::new(&node)?;
    let hello = Hello {
        protocol_version: kd_proto::PROTOCOL_VERSION,
        platform: Platform::Ios as i32,
        session_health: true,
        capabilities: Some(Capabilities {
            codecs,
            channels: vec![ChannelKind::Control as i32, ChannelKind::Video as i32],
            ..Default::default()
        }),
        ..Default::default()
    };
    let request = CastRequest {
        source_kind: CastSourceKind::Display as i32,
        source_name: safe_name(&setup.source.name),
        display_id: Some("screen".into()),
        with_code: code.is_some(),
        code_generation: std::mem::take(&mut setup.generation),
        ..Default::default()
    };
    let connected = sender
        .connect(
            setup.route.clone(),
            hello,
            request,
            code.as_deref().map(String::as_str),
            |sas| {
                state.waiting_for_approval(sas);
            },
        )
        .await?;
    Ok((sender, connected))
}

/// Starts an independent sender. The configuration and path are copied on entry.
///
/// # Safety
/// The path is a NUL-terminated UTF-8 string and the configuration points to
/// `len` readable bytes for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_broadcast_start(
    data_dir: *const c_char,
    config: *const u8,
    len: usize,
    codec_mask: u32,
) -> *mut Broadcast {
    if data_dir.is_null() || config.is_null() || len == 0 || len > MAX_CONFIG_BYTES {
        return ptr::null_mut();
    }
    let codecs = selected_codecs(codec_mask);
    if codecs.is_empty() {
        return ptr::null_mut();
    }
    // SAFETY: These buffers are borrowed for the duration of the call.
    let Ok(data_dir) = (unsafe { CStr::from_ptr(data_dir) }).to_str() else {
        return ptr::null_mut();
    };
    let Ok(setup) = serde_json::from_slice::<Setup>(unsafe { slice::from_raw_parts(config, len) })
    else {
        return ptr::null_mut();
    };
    if setup.source.kind != SourceKind::Display
        || setup
            .code
            .as_ref()
            .is_some_and(|code| !super::super::valid_code(code))
        || !(setup.generation.is_empty() || setup.code.is_some() && setup.generation.len() == 16)
    {
        return ptr::null_mut();
    }
    Broadcast::start(setup, data_dir.into(), codecs)
        .map_or(ptr::null_mut(), |handle| Box::into_raw(Box::new(handle)))
}

/// Writes a JSON state snapshot, returning the number of bytes written.
///
/// # Safety
/// The handle is live and the output points to `capacity` writable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_broadcast_status(
    handle: *const Broadcast,
    output: *mut u8,
    capacity: usize,
) -> usize {
    // SAFETY: The caller keeps the handle alive.
    let Some(handle) = (unsafe { handle.as_ref() }) else {
        return 0;
    };
    let snapshot = handle.state.snapshot.lock().expect("broadcast snapshot");
    let Ok(bytes) = serde_json::to_vec(&*snapshot) else {
        return 0;
    };
    if output.is_null() || capacity < bytes.len() {
        return 0;
    }
    // SAFETY: The destination is writable and does not alias the serialized data.
    unsafe { ptr::copy_nonoverlapping(bytes.as_ptr(), output, bytes.len()) };
    bytes.len()
}

/// Returns the negotiated codec, or zero before authorization.
///
/// # Safety
/// The handle must be live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_broadcast_codec(handle: *const Broadcast) -> u32 {
    unsafe { handle.as_ref() }.map_or(0, |handle| handle.state.codec.load(Ordering::Acquire))
}

/// Consumes the latest request to send an independent frame.
///
/// # Safety
/// The handle must be live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_broadcast_take_keyframe(handle: *const Broadcast) -> bool {
    unsafe { handle.as_ref() }.is_some_and(|handle| handle.state.input.take_keyframe_request())
}

/// Submits one Annex B access unit. Keyframes include parameter sets.
///
/// # Safety
/// The handle is live and the input points to `len` readable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_broadcast_video(
    handle: *const Broadcast,
    input: *const u8,
    len: usize,
    width: u32,
    height: u32,
    pts_us: u64,
    keyframe: bool,
) -> bool {
    // SAFETY: The caller keeps the handle alive until all video callbacks finish.
    let Some(handle) = (unsafe { handle.as_ref() }) else {
        return false;
    };
    if input.is_null()
        || !(5..=MAX_FRAME_BYTES).contains(&len)
        || !(2..=1920).contains(&width)
        || !(2..=1920).contains(&height)
        || *handle.stop.borrow()
    {
        return false;
    }
    let codec = match handle.state.codec.load(Ordering::Acquire) {
        H264 => Codec::H264,
        HEVC => Codec::H265,
        _ => return false,
    };
    // SAFETY: The producer owns this slice for the duration of the call.
    let input = unsafe { slice::from_raw_parts(input, len) };
    handle.state.input.send(VideoFrame {
        display_id: 1,
        codec: codec as i32,
        keyframe,
        pts_us,
        width,
        height,
        data: input.to_vec(),
        ..Default::default()
    });
    true
}

/// Returns false because this sender version negotiates video only.
#[unsafe(no_mangle)]
pub extern "C" fn kd_broadcast_audio(
    _handle: *const Broadcast,
    _input: *const u8,
    _len: usize,
    _pts_us: u64,
) -> bool {
    false
}

/// Cancels setup or requests an authenticated close, then releases the handle.
/// The worker may finish closing after this call returns.
///
/// # Safety
/// The handle came from start and must not be used by any other call after stop.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_broadcast_stop(handle: *mut Broadcast) {
    if !handle.is_null() {
        // SAFETY: Stop takes ownership exactly once after the encoder is drained.
        let handle = unsafe { Box::from_raw(handle) };
        handle.stop.send_replace(true);
        let _ = handle.finished.recv_timeout(Duration::from_millis(750));
    }
}

#[cfg(test)]
mod tests;
