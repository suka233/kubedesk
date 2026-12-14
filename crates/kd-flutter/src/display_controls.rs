use std::{
    collections::{BTreeMap, BTreeSet},
    sync::{
        Arc, Mutex,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};

use base64::{Engine, prelude::BASE64_STANDARD};
use futures::FutureExt;
#[cfg(any(target_os = "macos", target_os = "windows"))]
use kd_sdk::unstable_internal::internal::kd_codec::DecodeTarget;
use kd_sdk::unstable_internal::{
    SessionDiagnostics,
    internal::kd_session::runtime::{
        DisplayPresentationReceiver, PresentationFrame, VideoMeasurement, VideoPresentation,
    },
};
use kd_sdk::{
    AppViewDisplay, AppViewEndReason, AppViewKeyMapping, AppViewNotice, AppViewState,
    AppViewStatus, MatchWindowSize, MatchWindowState, MatchedDisplay, RemoteSession, Statistics,
    VideoCodec, VirtualDisplayStatus,
};
use serde::Deserialize;
use serde_json::json;
use tokio::{sync::watch, task::JoinHandle};

use crate::{
    api::{BridgeError, NativeEvent},
    runtime::emit,
    texture,
};

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub(crate) enum Request {
    SubscribeDisplays {
        ids: Vec<u64>,
    },
    AddVirtualDisplay {
        width: u32,
        height: u32,
    },
    RemoveVirtualDisplay {
        id: u64,
    },
    StartMatchWindow {
        size: Viewport,
        generation: u64,
    },
    TakeOverMatchWindow {
        size: Viewport,
        generation: u64,
    },
    ResizeMatchWindow {
        size: Viewport,
        generation: u64,
    },
    EndMatchWindow {
        generation: u64,
    },
    ListAppViewApps,
    StartAppView {
        app_id: u64,
        size: Viewport,
        #[serde(default)]
        seamless: bool,
    },
    ResizeAppView {
        size: Viewport,
        app_view_id: Option<u64>,
    },
    EndAppView {
        app_view_id: Option<u64>,
    },
    FocusAppViewDisplay {
        display_id: Option<u64>,
    },
    SetAppViewKeyMapping {
        enabled: bool,
        app_view_id: Option<u64>,
    },
    AppViewWindowOperation {
        window_id: u64,
        app_view_id: Option<u64>,
        action: WindowOperation,
        #[serde(default)]
        width_px: u32,
        #[serde(default)]
        height_px: u32,
    },
    ReportAppViewWindowVisibility {
        window_id: u64,
        stream_id: u64,
        visible: bool,
        presence: Option<WindowPresence>,
    },
    SetAppViewWindowsSubscribed {
        app_view_id: Option<u64>,
        window_ids: Vec<u64>,
        subscribed: bool,
    },
    RefreshAppViewWindow {
        stream_id: u64,
    },
    ProbeAppViewDrag {
        stream_id: u64,
        x: i32,
        y: i32,
    },
    SendAppViewPointer {
        stream_id: u64,
        x: i32,
        y: i32,
        event: WindowPointer,
    },
    SetPreferredVideoCodec {
        codec: String,
    },
}

#[derive(Clone, Copy)]
pub(crate) enum MatchAction {
    Start(Viewport),
    TakeOver(Viewport),
    Resize(Viewport),
    End,
}

#[cfg(test)]
type MatchTestJob<'a> =
    futures::future::LocalBoxFuture<'a, Result<Option<MatchedDisplay>, BridgeError>>;
#[cfg(test)]
type MatchTestHandler = Box<dyn for<'a> Fn(MatchAction, &'a RemoteSession) -> MatchTestJob<'a>>;
#[cfg(test)]
thread_local! {
    pub(crate) static MATCH_TEST_JOB: std::cell::RefCell<Option<MatchTestHandler>> =
        const { std::cell::RefCell::new(None) };
}

impl MatchAction {
    pub(crate) async fn apply(
        self,
        session: &RemoteSession,
    ) -> Result<Option<MatchedDisplay>, BridgeError> {
        #[cfg(test)]
        if let Some(job) =
            MATCH_TEST_JOB.with(|slot| slot.borrow().as_ref().map(|run| run(self, session)))
        {
            return job.await;
        }
        Ok(match self {
            Self::Start(size) => Some(session.start_match_window(size.into()).await?),
            Self::TakeOver(size) => Some(
                session
                    .features()
                    .take_over_match_window(size.into())
                    .await
                    .map_err(crate::features::failure)?,
            ),
            Self::Resize(size) => Some(session.resize_match_window(size.into()).await?),
            Self::End => {
                session.end_match_window().await?;
                None
            }
        })
    }
}

impl Request {
    pub(crate) fn matching(&self) -> Option<(u64, MatchAction)> {
        Some(match *self {
            Self::StartMatchWindow { generation, size } => (generation, MatchAction::Start(size)),
            Self::TakeOverMatchWindow { generation, size } => {
                (generation, MatchAction::TakeOver(size))
            }
            Self::ResizeMatchWindow { generation, size } => (generation, MatchAction::Resize(size)),
            Self::EndMatchWindow { generation } => (generation, MatchAction::End),
            _ => return None,
        })
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum WindowOperation {
    Resize,
    Activate,
    Close,
    Zoom,
    Minimize,
    QuitApplication,
}

impl From<WindowOperation> for kd_sdk::AppViewWindowAction {
    fn from(action: WindowOperation) -> Self {
        match action {
            WindowOperation::Resize => Self::Resize,
            WindowOperation::Activate => Self::Activate,
            WindowOperation::Close => Self::Close,
            WindowOperation::Zoom => Self::Zoom,
            WindowOperation::Minimize => Self::Minimize,
            WindowOperation::QuitApplication => Self::QuitApplication,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum WindowPresence {
    Foreground,
    Background,
    Hidden,
}

impl From<WindowPresence> for kd_sdk::AppViewWindowPresence {
    fn from(presence: WindowPresence) -> Self {
        match presence {
            WindowPresence::Foreground => Self::Foreground,
            WindowPresence::Background => Self::Background,
            WindowPresence::Hidden => Self::Hidden,
        }
    }
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub(crate) enum WindowPointer {
    Move,
    Button {
        button: u32,
        down: bool,
    },
    Wheel {
        dx: f64,
        dy: f64,
        #[serde(default)]
        pixels: bool,
        phase: Option<i32>,
        momentum: Option<i32>,
    },
}

#[derive(Clone, Copy, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Viewport {
    width: u32,
    height: u32,
    hi_dpi: bool,
    max_width: u32,
    max_height: u32,
}

impl From<Viewport> for MatchWindowSize {
    fn from(value: Viewport) -> Self {
        Self {
            width: value.width,
            height: value.height,
            hi_dpi: value.hi_dpi,
            max_width: value.max_width,
            max_height: value.max_height,
        }
    }
}

pub(crate) fn request(payload: &str) -> Option<Result<Request, BridgeError>> {
    let value: serde_json::Value = serde_json::from_str(payload).ok()?;
    match value.get("kind")?.as_str()? {
        "subscribe_displays"
        | "add_virtual_display"
        | "remove_virtual_display"
        | "start_match_window"
        | "take_over_match_window"
        | "resize_match_window"
        | "end_match_window"
        | "list_app_view_apps"
        | "start_app_view"
        | "resize_app_view"
        | "end_app_view"
        | "focus_app_view_display"
        | "set_app_view_key_mapping"
        | "app_view_window_operation"
        | "report_app_view_window_visibility"
        | "probe_app_view_drag"
        | "send_app_view_pointer"
        | "set_preferred_video_codec" => Some(
            serde_json::from_value(value)
                .map_err(|error| BridgeError::new("invalid_argument", error.to_string())),
        ),
        _ => None,
    }
}

pub(crate) fn video_codec_name(codec: VideoCodec) -> Option<&'static str> {
    match codec {
        VideoCodec::Av1 => Some("av1"),
        VideoCodec::Vp9 => Some("vp9"),
        VideoCodec::H264 => Some("h264"),
        VideoCodec::H265 => Some("hevc"),
        VideoCodec::Vp8 | VideoCodec::Unspecified => None,
    }
}

pub(crate) fn parse_video_codec(name: &str) -> Result<Option<VideoCodec>, BridgeError> {
    match name {
        "auto" => Ok(None),
        "av1" => Ok(Some(VideoCodec::Av1)),
        "vp9" => Ok(Some(VideoCodec::Vp9)),
        "h264" => Ok(Some(VideoCodec::H264)),
        "hevc" => Ok(Some(VideoCodec::H265)),
        _ => Err(BridgeError::new("invalid_argument", "Unknown video codec")),
    }
}

pub(crate) fn emit_failure(id: &str, display: u64, code: &str) {
    emit(NativeEvent {
        kind: "display_failed".into(),
        session_id: id.into(),
        text: json!({ "id": display, "code": code }).to_string(),
        ..Default::default()
    });
}

pub(crate) fn emit_recovery(id: &str, display: u64) {
    emit(NativeEvent {
        kind: "display_recovered".into(),
        session_id: id.into(),
        text: json!({ "id": display }).to_string(),
        ..Default::default()
    });
}

pub(crate) fn emit_host(id: String, display: Option<kd_sdk::RemoteVirtualDisplay>) {
    emit(NativeEvent {
        kind: "host_virtual_display".into(),
        session_id: id,
        text: json!(display).to_string(),
        ..Default::default()
    });
}

pub(crate) fn virtual_display_available(status: VirtualDisplayStatus) -> bool {
    status == VirtualDisplayStatus::Success
}

pub(crate) fn virtual_display_code(status: VirtualDisplayStatus) -> String {
    let suffix = status
        .as_str_name()
        .trim_start_matches("VIRTUAL_DISPLAY_STATUS_")
        .to_ascii_lowercase();
    format!("virtual_display_{suffix}")
}

pub(crate) fn emit_match_window(id: &str, state: MatchWindowState) {
    let available = state.availability == VirtualDisplayStatus::Success;
    let unavailable = (state.availability != VirtualDisplayStatus::Unspecified && !available)
        .then(|| virtual_display_code(state.availability));
    emit(NativeEvent {
        kind: "match_window".into(),
        session_id: id.into(),
        text: json!({
            "supported": state.supported, "available": available, "display": state.display,
            "multi_display": state.multi_display,
            "unavailable_code": unavailable,
            "failure_code": if state.restored_locally {
                Some("match_window_host_restored".into())
            } else {
                state.failure.map(virtual_display_code)
            },
            "occupant_participant_id": state.occupant_participant_id,
            "taken_over_by_participant_id": state.taken_over_by_participant_id,
        })
        .to_string(),
        ..Default::default()
    });
}

pub(crate) fn app_view_window(window: &kd_sdk::AppViewWindow) -> serde_json::Value {
    let kind = window
        .kind()
        .as_str_name()
        .trim_start_matches("APP_VIEW_WINDOW_KIND_")
        .to_ascii_lowercase();
    let rect = |bounds: &kd_sdk::AppViewWindowRect| json!({ "x": bounds.x, "y": bounds.y, "width": bounds.width, "height": bounds.height });
    json!({
        "window_id": window.window_id, "kind": kind, "parent_window_id": window.parent_window_id,
        "title": window.title, "width_px": window.width_px, "height_px": window.height_px,
        "width_points": window.width_points, "height_points": window.height_points,
        "x_points": window.x_points, "y_points": window.y_points, "z_order": window.z_order,
        "active": window.active, "corner_radius_points": window.corner_radius_points,
        "stream_id": window.stream_id, "capture_x_px": window.capture_x_px,
        "capture_y_px": window.capture_y_px, "capture_width_px": window.capture_width_px,
        "capture_height_px": window.capture_height_px,
        "title_bar": window.title_bar.as_ref().map(rect),
        "window_buttons": window.window_buttons.as_ref().map(rect),
    })
}

fn app_view_windows(snapshot: &kd_sdk::AppViewWindows, send_icon: bool) -> serde_json::Value {
    let windows: Vec<_> = snapshot.windows.iter().map(app_view_window).collect();
    let mut payload = json!({
        "app_view_id": snapshot.app_view_id, "display_id": snapshot.display_id, "windows": windows,
        "stream_limit_reached": snapshot.stream_limit_reached,
    });
    if send_icon {
        payload["icon_png"] = json!(BASE64_STANDARD.encode(&snapshot.icon_png));
    }
    payload
}

pub(crate) fn emit_app_view_window_lists(
    id: &str,
    snapshots: &BTreeMap<u64, kd_sdk::AppViewWindows>,
    icons_sent: &mut BTreeSet<u64>,
    subscription: Vec<u64>,
    multi: bool,
) {
    icons_sent.retain(|id| snapshots.contains_key(id));
    let mut payload = if multi {
        json!({
            "views": snapshots.values().map(|snapshot| {
                app_view_windows(snapshot, icons_sent.insert(snapshot.app_view_id))
            }).collect::<Vec<_>>(),
        })
    } else {
        snapshots
            .get(&0)
            .map_or(serde_json::Value::Null, |snapshot| {
                app_view_windows(snapshot, icons_sent.insert(0))
            })
    };
    if !payload.is_null() {
        payload["subscribed_display_ids"] = json!(subscription);
    }
    emit(NativeEvent {
        kind: "app_view_windows".into(),
        session_id: id.into(),
        text: payload.to_string(),
        ..Default::default()
    });
}

pub(crate) fn emit_app_view_notification(id: &str, notification: kd_sdk::AppViewNotification) {
    emit(NativeEvent {
        kind: "app_view_notification".into(),
        session_id: id.into(),
        text: json!({
            "app_name": notification.app_name, "title": notification.title, "body": notification.body,
            "app_view_id": notification.app_view_id, "timestamp_ms": notification.timestamp_ms, "sequence": notification.sequence,
        }).to_string(),
        ..Default::default()
    });
}

pub(crate) fn emit_app_view_badge(id: &str, badge: kd_sdk::AppViewBadge) {
    emit(NativeEvent {
        kind: "app_view_badge".into(),
        session_id: id.into(),
        text: json!({"text": badge.text, "app_view_id": badge.app_view_id}).to_string(),
        ..Default::default()
    });
}

pub(crate) fn emit_host_match_window(id: String, display: Option<MatchedDisplay>) {
    emit(NativeEvent {
        kind: "host_match_window".into(),
        session_id: id,
        text: json!(display).to_string(),
        ..Default::default()
    });
}

pub(crate) fn app_view_code(status: AppViewStatus) -> String {
    let suffix = status
        .as_str_name()
        .trim_start_matches("APP_VIEW_STATUS_")
        .to_ascii_lowercase();
    format!("app_view_{suffix}")
}

pub(crate) fn app_view_key_mapping_result(mapping: AppViewKeyMapping) -> String {
    json!(mapping).to_string()
}

pub(crate) fn emit_app_view(id: &str, state: &AppViewState, subscription: Vec<u64>) {
    emit_app_view_notice(id, state, subscription, None);
}

pub(crate) fn emit_app_view_notice(
    id: &str,
    state: &AppViewState,
    subscription: Vec<u64>,
    notice: Option<AppViewNotice>,
) {
    let available = state.availability == AppViewStatus::Success;
    let unavailable = (state.availability != AppViewStatus::Unspecified && !available)
        .then(|| app_view_code(state.availability));
    let views: BTreeMap<_, _> = state
        .views
        .iter()
        .map(|(id, view)| {
            (
                id,
                json!({
                    "display": view.display,
                    "failure_code": view.failure.map(app_view_code),
                    "end_reason": app_view_end_reason(view.end_reason),
                    "taken_over_by_participant_id": view.taken_over_by_participant_id,
                    "key_mapping": view.key_mapping,
                }),
            )
        })
        .collect();
    emit(NativeEvent {
        kind: "app_view".into(),
        session_id: id.into(),
        text: json!({
            "supported": state.supported, "windows_supported": state.windows_supported,
            "quit_application_supported": state.quit_application_supported,
            "multi_supported": state.multi_supported, "views": views,
            "available": available, "display": state.display,
            "unavailable_code": unavailable, "failure_code": state.failure.map(app_view_code),
            "occupant_participant_id": state.occupant_participant_id,
            "taken_over_by_participant_id": state.taken_over_by_participant_id,
            "end_reason": app_view_end_reason(state.end_reason), "subscribed_display_ids": subscription,
            "key_mapping": state.key_mapping, "notice": notice,
        })
        .to_string(),
        ..Default::default()
    });
}

fn app_view_end_reason(reason: AppViewEndReason) -> Option<String> {
    (reason != AppViewEndReason::Unspecified).then(|| {
        reason
            .as_str_name()
            .trim_start_matches("APP_VIEW_END_REASON_")
            .to_ascii_lowercase()
    })
}

pub(crate) fn emit_host_app_view(id: String, display: Option<AppViewDisplay>) {
    emit(NativeEvent {
        kind: "host_app_view".into(),
        session_id: id,
        text: json!(display).to_string(),
        ..Default::default()
    });
}

#[derive(Clone, Copy, Default)]
pub(crate) struct Presentation {
    pub(crate) frames: u64,
    pub(crate) decode_ms: f64,
    pub(crate) conversion_ms: f64,
    pub(crate) submit_ms: f64,
}

pub(crate) struct Output {
    texture_id: i64,
    frames: watch::Sender<Option<Arc<TextureFrame>>>,
    worker: JoinHandle<()>,
    metrics: Arc<Mutex<Presentation>>,
    logged_frames: u64,
}

struct TextureFrame {
    frame: Arc<PresentationFrame>,
    match_generation: Option<(u64, Arc<AtomicU64>)>,
}

impl TextureFrame {
    fn stale_reason(
        &self,
        received: &watch::Receiver<Option<Arc<Self>>>,
        needs_frame: bool,
    ) -> Option<&'static str> {
        stale_reason(
            received.has_changed(),
            self.match_generation.as_ref(),
            needs_frame,
            || self.frame.is_latest(),
        )
    }
}

const MAX_SUPERSESSION_WAIT: Duration = Duration::from_millis(250);

fn stale_reason(
    queued: Result<bool, watch::error::RecvError>,
    matching: Option<&(u64, Arc<AtomicU64>)>,
    needs_frame: bool,
    is_latest: impl FnOnce() -> bool,
) -> Option<&'static str> {
    let Ok(newer_queued) = queued else {
        return Some("texture_closed");
    };
    // The worker takes the newest queued frame. Once it starts submitting a
    // match frame, only a different match generation can invalidate it.
    if let Some((generation, latest)) = matching {
        return (latest.load(Ordering::Acquire) != *generation).then_some("match_generation");
    }
    if needs_frame {
        return None;
    }
    if newer_queued {
        Some("newer_queued_frame")
    } else {
        (!is_latest()).then_some("newer_decoded_frame")
    }
}

#[cfg(test)]
#[test]
fn the_match_frame_can_finish_while_new_frames_are_queued_and_decoded() {
    let generation = (1, Arc::new(AtomicU64::new(1)));
    let (frames, received) = watch::channel(0);
    assert_eq!(
        stale_reason(received.has_changed(), None, false, || false),
        Some("newer_decoded_frame")
    );
    frames.send_replace(1);
    assert_eq!(
        stale_reason(received.has_changed(), None, false, || true),
        Some("newer_queued_frame")
    );
    assert_eq!(
        stale_reason(received.has_changed(), None, true, || false),
        None
    );
    assert_eq!(
        stale_reason(received.has_changed(), Some(&generation), false, || false),
        None
    );
    generation.1.store(2, Ordering::Release);
    assert_eq!(
        stale_reason(received.has_changed(), Some(&generation), true, || false),
        Some("match_generation")
    );
    drop(frames);
    assert_eq!(
        stale_reason(received.has_changed(), Some(&generation), true, || true),
        Some("texture_closed")
    );
}

pub(crate) fn frame_drop_log_due(
    last: &mut BTreeMap<&'static str, Instant>,
    reason: &'static str,
) -> bool {
    let now = Instant::now();
    if last
        .get(reason)
        .is_some_and(|at| now.duration_since(*at) < Duration::from_secs(5))
    {
        return false;
    }
    last.insert(reason, now);
    true
}

struct Submission {
    path: &'static str,
    conversion_ms: f64,
    submit_ms: f64,
}

fn mark_submitted(frame: &PresentationFrame, timing: Option<&VideoMeasurement>) {
    if let Some(timing) = timing {
        timing.presented(frame.display_id, frame.pts_us, frame.decoded_at);
    }
}

async fn submit_cpu(
    texture_id: i64,
    next: Arc<TextureFrame>,
    received: watch::Receiver<Option<Arc<TextureFrame>>>,
    timing: Option<VideoMeasurement>,
    needs_frame: bool,
) -> Result<Submission, (&'static str, Option<String>)> {
    tokio::task::spawn_blocking(move || {
        if let Some(reason) = next.stale_reason(&received, needs_frame) {
            return Err((reason, None));
        }
        let frame = &next.frame;
        let start = Instant::now();
        let pixels = match frame.bgra() {
            Ok(pixels) => pixels,
            Err(error) => {
                if frame.native().is_some() {
                    frame.request_cpu_output();
                }
                return Err(("bgra_conversion", Some(error.to_string())));
            }
        };
        let converted = Instant::now();
        if !texture::submit_current(texture_id, &pixels, frame.width, frame.height, || {
            next.stale_reason(&received, needs_frame).is_none()
        }) {
            return Err((
                next.stale_reason(&received, needs_frame)
                    .unwrap_or("cpu_texture_rejected"),
                None,
            ));
        }
        mark_submitted(frame, timing.as_ref());
        Ok(Submission {
            path: "cpu",
            conversion_ms: (converted - start).as_secs_f64() * 1000.0,
            submit_ms: converted.elapsed().as_secs_f64() * 1000.0,
        })
    })
    .await
    .map_err(|error| ("submission_worker", Some(error.to_string())))?
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
async fn submit_native(
    texture_id: i64,
    next: Arc<TextureFrame>,
    received: watch::Receiver<Option<Arc<TextureFrame>>>,
    timing: Option<VideoMeasurement>,
    needs_frame: bool,
) -> Result<Option<Submission>, String> {
    let submit = move || {
        let start = Instant::now();
        let frame = &next.frame;
        let surface = frame.native().expect("native decoded frame");
        if !texture::submit_native(texture_id, surface, || {
            next.stale_reason(&received, needs_frame).is_none()
        })? {
            return Ok(None);
        }
        mark_submitted(frame, timing.as_ref());
        Ok(Some(Submission {
            path: if cfg!(target_os = "macos") {
                "iosurface"
            } else {
                "dxgi_shared"
            },
            conversion_ms: 0.0,
            submit_ms: start.elapsed().as_secs_f64() * 1000.0,
        }))
    };
    #[cfg(target_os = "macos")]
    return submit();
    #[cfg(target_os = "windows")]
    tokio::task::spawn_blocking(submit)
        .await
        .map_err(|error| error.to_string())?
}

impl Output {
    pub(crate) fn new(
        texture_id: i64,
        session_id: &str,
        timing: Option<VideoMeasurement>,
        match_presented: watch::Sender<u64>,
    ) -> Self {
        let (frames, mut received) = watch::channel::<Option<Arc<TextureFrame>>>(None);
        let metrics = Arc::new(Mutex::new(Presentation::default()));
        let worker_metrics = metrics.clone();
        let started = Instant::now();
        let session_id: Arc<str> = Arc::from(session_id);
        let worker = tokio::task::spawn_local(async move {
            let mut presented_geometry: Option<(u64, u32, u32)> = None;
            let mut last_presented = started;
            let mut presented_match = 0;
            let mut presented_path = None;
            let mut dropped = BTreeMap::new();
            let mut match_dropped = BTreeMap::new();
            #[cfg(any(target_os = "macos", target_os = "windows"))]
            let mut cpu_fallback = false;
            while received.changed().await.is_ok() {
                let Some(next) = received.borrow_and_update().clone() else {
                    continue;
                };
                let PresentationFrame {
                    display_id,
                    width,
                    height,
                    ..
                } = *next.frame;
                let generation = next
                    .match_generation
                    .as_ref()
                    .map(|(generation, _)| *generation);
                let mut log_drop = |reason, error: Option<&str>| {
                    if generation.is_some() {
                        if frame_drop_log_due(&mut match_dropped, reason) {
                            tracing::info!(%session_id, display_id, texture_id, generation, reason, error,
                                "video frame skipped before texture presentation");
                        }
                    } else if frame_drop_log_due(&mut dropped, reason) {
                        tracing::debug!(%session_id, display_id, texture_id, generation, reason, error,
                            "video frame skipped before texture presentation");
                    }
                };
                // Coalesce on receive, while letting a stalled texture publish
                // even when the decoder outpaces conversion or GPU import.
                let geometry = (display_id, width, height);
                let needs_frame = presented_geometry != Some(geometry)
                    || last_presented.elapsed() >= MAX_SUPERSESSION_WAIT;
                if let Some(reason) = next.stale_reason(&received, needs_frame) {
                    log_drop(reason, None);
                    continue;
                }
                #[cfg(any(target_os = "macos", target_os = "windows"))]
                let native = if !cpu_fallback && next.frame.native().is_some() {
                    match submit_native(
                        texture_id,
                        next.clone(),
                        received.clone(),
                        timing.clone(),
                        needs_frame,
                    )
                    .await
                    {
                        Ok(Some(submission)) => Some(submission),
                        Ok(None) => {
                            let reason = next
                                .stale_reason(&received, needs_frame)
                                .unwrap_or("native_frame_stale");
                            log_drop(reason, None);
                            continue;
                        }
                        Err(error) => {
                            cpu_fallback = true;
                            // A CPU texture can read back native frames without changing
                            // the decoder target shared with the main video texture.
                            if texture::target(texture_id) != DecodeTarget::Cpu {
                                next.frame.request_cpu_output();
                            }
                            tracing::info!(target: "kd_codec", %session_id, display_id, texture_id, path = "cpu", %error,
                                "native texture submission switched to CPU pixels");
                            None
                        }
                    }
                } else {
                    None
                };
                #[cfg(not(any(target_os = "macos", target_os = "windows")))]
                let native = None;
                let submission = match native {
                    Some(submission) => Ok(submission),
                    None => {
                        submit_cpu(
                            texture_id,
                            next.clone(),
                            received.clone(),
                            timing.clone(),
                            needs_frame,
                        )
                        .await
                    }
                };
                let submission = match submission {
                    Ok(submission) => submission,
                    Err((reason, error)) => {
                        log_drop(reason, error.as_deref());
                        continue;
                    }
                };
                last_presented = Instant::now();
                {
                    let mut metrics = worker_metrics
                        .lock()
                        .expect("presentation metrics poisoned");
                    metrics.frames += 1;
                    metrics.decode_ms = next.frame.decode_time.as_secs_f64() * 1000.0;
                    metrics.conversion_ms = submission.conversion_ms;
                    metrics.submit_ms = submission.submit_ms;
                }
                if presented_path != Some(submission.path) {
                    presented_path = Some(submission.path);
                    tracing::info!(target: "kd_codec", %session_id, display_id, texture_id, path = submission.path,
                        "video texture presentation path");
                }
                if let Some((generation, latest)) = &next.match_generation
                    && latest.load(Ordering::Acquire) != *generation
                {
                    continue;
                }
                let new_match = generation.is_some_and(|generation| generation != presented_match);
                let old_geometry = presented_geometry.replace(geometry);
                if old_geometry.map(|(display_id, _, _)| display_id) != Some(display_id)
                    || new_match
                {
                    tracing::info!(target: "kd_codec", event = "first_frame", %session_id,
                        display_id, texture_id, generation, pts_us = next.frame.pts_us,
                        elapsed_ms = started.elapsed().as_millis(),
                        "submitted first video frame to texture");
                    emit(NativeEvent {
                        kind: "first_frame".into(),
                        session_id: session_id.to_string(),
                        text: json!({"display_id": display_id, "texture_id": texture_id, "width": width,
                            "height": height, "match_generation": generation})
                            .to_string(),
                        ..Default::default()
                    });
                }
                if new_match {
                    presented_match = generation.expect("match frame generation");
                    match_presented.send_if_modified(|current| {
                        if *current >= presented_match {
                            return false;
                        }
                        *current = presented_match;
                        true
                    });
                }
            }
        });
        Self {
            texture_id,
            frames,
            worker,
            metrics,
            logged_frames: 0,
        }
    }

    pub(crate) fn present(&self, frame: Arc<PresentationFrame>) {
        self.frames.send_replace(Some(Arc::new(TextureFrame {
            frame,
            match_generation: None,
        })));
    }

    pub(crate) fn present_match(
        &self,
        frame: Arc<PresentationFrame>,
        generation: u64,
        latest: Arc<AtomicU64>,
    ) {
        self.frames.send_replace(Some(Arc::new(TextureFrame {
            frame,
            match_generation: Some((generation, latest)),
        })));
    }

    pub(crate) fn presentation(&self) -> Presentation {
        *self.metrics.lock().expect("presentation metrics poisoned")
    }

    pub(crate) fn log_presentation(
        &mut self,
        session_id: &str,
        display_id: Option<u64>,
        elapsed: Duration,
        stats: &Statistics,
        diagnostics: Option<&SessionDiagnostics>,
    ) {
        let metrics = self.presentation();
        let native_fps = (metrics.frames - self.logged_frames) as f64 / elapsed.as_secs_f64();
        self.logged_frames = metrics.frames;
        let quic = diagnostics.and_then(|value| value.quic);
        tracing::info!(
            session = %session_id,
            display_id,
            texture_id = self.texture_id,
            submitted_frames = metrics.frames,
            native_fps,
            session_decoded_fps = stats.fps,
            codec = %stats.codec,
            bitrate_bps = stats.bitrate_bps,
            rtt_ms = stats.rtt_ms,
            local_addr = ?diagnostics.and_then(|value| value.local_addr),
            peer_addr = ?diagnostics.and_then(|value| value.peer_addr),
            interval_ms = elapsed.as_millis(),
            path_generation = diagnostics.map(|value| value.path_generation),
            heartbeat_max_ms = diagnostics.map(|value| value.heartbeat_max.as_secs_f64() * 1000.0),
            quic_rtt_ms = quic.map(|path| path.rtt.as_secs_f64() * 1000.0),
            quic_cwnd_bytes = quic.map(|path| path.cwnd),
            quic_lost_packets = quic.map(|path| path.lost_packets),
            quic_congestion_events = quic.map(|path| path.congestion_events),
            quic_mtu = quic.map(|path| path.mtu),
            video_read_max_ms = diagnostics.map(|value| value.video_read_max.as_secs_f64() * 1000.0),
            decode_max_ms = diagnostics.map(|value| value.decode_max.as_secs_f64() * 1000.0),
            decode_pending_max_frames = diagnostics.map(|value| value.decode_pending_max_frames),
            control_write_max_ms = diagnostics.map(|value| value.control_write_max.as_secs_f64() * 1000.0),
            decode_ms = metrics.decode_ms,
            conversion_ms = metrics.conversion_ms,
            submit_ms = metrics.submit_ms,
            dart_pixel_bytes = 0,
            "native texture presentation"
        );
    }

    async fn stop(self) -> i64 {
        drop(self.frames);
        let _ = self.worker.await;
        self.texture_id
    }

    /// Starts counting frames again on the same texture after reconnecting.
    pub(crate) async fn restart(
        self,
        session_id: &str,
        timing: Option<VideoMeasurement>,
        match_presented: watch::Sender<u64>,
    ) -> Self {
        Self::new(self.stop().await, session_id, timing, match_presented)
    }

    pub(crate) async fn close(self) {
        texture::unregister(self.stop().await);
    }
}

pub(crate) struct Textures {
    pub(crate) enabled: bool,
    ids: Vec<u64>,
    streams: BTreeMap<u64, (DisplayPresentationReceiver, Output)>,
    match_presented: watch::Sender<u64>,
}

impl Textures {
    pub(crate) fn new(match_presented: watch::Sender<u64>) -> Self {
        Self {
            enabled: false,
            ids: Vec::new(),
            streams: BTreeMap::new(),
            match_presented,
        }
    }

    pub(crate) fn output_for(&self, id: u64) -> Option<&Output> {
        self.streams.get(&id).map(|(_, output)| output)
    }

    /// Registers a display texture before publishing the new subscription.
    pub(crate) async fn prepare_output(
        &mut self,
        id: u64,
        presentation: &VideoPresentation,
        session_id: &str,
    ) {
        if let std::collections::btree_map::Entry::Vacant(entry) = self.streams.entry(id) {
            match texture::register_video().await {
                Ok(texture_id) => {
                    entry.insert((
                        presentation.for_display(id),
                        Output::new(texture_id, session_id, None, self.match_presented.clone()),
                    ));
                }
                Err(error) => {
                    tracing::warn!(session = %session_id, display_id = id, %error, "could not register display texture");
                    emit_failure(session_id, id, "texture_unavailable");
                }
            }
        }
    }

    pub(crate) async fn reconcile(
        &mut self,
        session: &RemoteSession,
        presentation: &VideoPresentation,
        session_id: &str,
        generation: u64,
    ) {
        let ids = session.subscribed_displays();
        if ids == self.ids && self.streams.keys().all(|id| ids.contains(id)) {
            return;
        }
        if self.enabled {
            let removed: Vec<_> = self
                .streams
                .keys()
                .filter(|id| !ids.contains(id))
                .copied()
                .collect();
            for id in removed {
                if let Some((_, output)) = self.streams.remove(&id) {
                    output.close().await;
                }
            }
            for &id in &ids {
                self.prepare_output(id, presentation, session_id).await;
            }
        }
        self.ids = ids;
        tracing::info!(target: "kd_flutter::app_view", event = "stream_subscription", %session_id,
            display_ids = ?self.ids, per_display_textures = self.enabled);
        let textures: BTreeMap<_, _> = self
            .streams
            .iter()
            .map(|(&id, (_, output))| (id, output.texture_id))
            .collect();
        emit(NativeEvent {
            kind: "display_textures".into(),
            session_id: session_id.into(),
            text: json!({ "ids": self.ids, "textures": textures, "match_generation": generation })
                .to_string(),
            ..Default::default()
        });
    }

    /// Presents the next decoded frame of any subscribed display as soon as it
    /// arrives, so a frame never waits for another display or session frame.
    pub(crate) async fn present_next(
        &mut self,
        main: &Output,
        main_id: Option<u64>,
        match_display: Option<u64>,
    ) {
        let mut waits = self
            .streams
            .iter_mut()
            .filter(|&(&id, _)| Some(id) != match_display)
            .map(|(&id, (frames, output))| {
                Box::pin(async move { (id, frames.recv().await, output) })
            })
            .peekable();
        if waits.peek().is_none() {
            return std::future::pending().await;
        }
        let ((id, frame, output), _, _) = futures::future::select_all(waits).await;
        // A closed stream means the session is ending; its other branches finish it.
        let Some(frame) = frame else {
            return std::future::pending().await;
        };
        if Some(id) == main_id {
            main.present(frame.clone());
        }
        output.present(frame);
    }

    pub(crate) fn present(&mut self, main: &Output, main_id: Option<u64>) {
        for (&id, (frames, output)) in &mut self.streams {
            if let Some(Some(frame)) = frames.recv().now_or_never() {
                if Some(id) == main_id {
                    main.present(frame.clone());
                }
                output.present(frame);
            }
        }
    }

    pub(crate) fn log_presentation(
        &mut self,
        session_id: &str,
        elapsed: Duration,
        stats: &Statistics,
        diagnostics: Option<&SessionDiagnostics>,
    ) -> bool {
        for (&id, (_, output)) in &mut self.streams {
            output.log_presentation(session_id, Some(id), elapsed, stats, diagnostics);
        }
        !self.streams.is_empty()
    }

    pub(crate) fn enable(&mut self) {
        if !self.enabled {
            self.enabled = true;
            self.ids.clear();
        }
    }

    pub(crate) async fn clear(&mut self) {
        for (_, (_, output)) in std::mem::take(&mut self.streams) {
            output.close().await;
        }
        self.enabled = false;
        self.ids.clear();
    }
}
