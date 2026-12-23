use std::{
    cell::{Cell, RefCell},
    collections::{BTreeMap, HashMap, VecDeque},
    rc::Rc,
    sync::Arc,
    time::{Duration, Instant},
};

use futures::FutureExt;
use kd_capture::{CaptureOptions, Capturer, CursorReader, FrameDemand};
use kd_codec::EncoderConfig;
use kd_input::{DisplayGeometry, InputInjector, MouseButton};
use kd_proto::v1::{
    self as wire, CloseReason, KeyMode, KeyState, Permission, session_message::Payload,
};
use kd_transport::QuicPathStats;
use tokio::{
    sync::{broadcast, mpsc, watch},
    task::JoinSet,
};

use super::collaboration::{
    self, CollaborationHost, Input as CollaborationInput, InputDecision, Location, Membership,
};
use super::secure::{RttSample, take_rtt};
use super::windows_sessions::HostWindowsSessions;
use super::{
    DesktopCapture, DesktopVideo, DisplayMap, EncoderFactory, HostDelegate, MessageReceiver,
    MessageSender, SecureSession, SessionEnd, SessionEvent, codec_kind,
    codec_worker::{SessionCodec, codec_timeout},
    media::{default_video_codec, hardware_encoder_codec},
    message,
};
use crate::{Error, Result, Role, core::ChannelKind};

mod app_view;
mod cursor;
mod displays;
mod input_method;
mod latency;
mod match_window;
mod match_window_slot;
mod pen;
mod screen_lock;
mod second_screen;
use second_screen::SecondScreenHost;
pub use second_screen::{SecondScreenHostControl, SecondScreenLease};
mod video;
mod virtual_display;
mod window_video;
mod windows_sessions;

#[cfg(all(target_os = "macos", feature = "files", feature = "clipboard"))]
use app_view::AppFileDrops;
pub(super) use app_view::AppViewSlot;
use app_view::{
    AppCaretUpdates, AppViewAvailability, AppViewEnd, AppViewInput, AppViewNotifications,
    AppViewOperation, AppViewStream, Key, OwnedAppView,
};
pub use app_view::{
    AppViewActivityRead, AppViewActivitySnapshot, AppViewBackend, AppViewCaretRead, AppViewDisplay,
    AppViewLease, AppViewNotificationSample, AppViewReservation, AppViewScreenCaret,
    AppViewStartWindows, AppViewTarget,
};
pub(super) use app_view::{MAX_APP_WINDOW_CHOICES, unique_window_ids};
use cursor::CursorFeedback;
use displays::DisplayRateAllocation;
use latency::LatencyReferences;
use match_window::{
    MatchWindowAvailability, MatchWindowOperation, MatchWindowVideo, OwnedMatchWindow,
};
pub use match_window::{MatchWindowBackend, MatchWindowLease, MatchedDisplay};
pub use match_window_slot::MatchWindowReservation;
pub(super) use match_window_slot::MatchWindowSlot;
use match_window_slot::TakeoverNotice;
pub use video::encode_capture_frame;
use video::{CaptureEncoder, Encoder, EncoderRebuild, VideoEvent, VideoInput};
use virtual_display::OwnedVirtualDisplay;
pub use virtual_display::{RemoteVirtualDisplay, VirtualDisplayBackend, VirtualDisplayLease};
use window_video::WindowVideo;
#[cfg(feature = "workspace")]
mod workspace;
#[cfg(feature = "workspace")]
pub use workspace::WorkspaceCaptureFactory;

/// Recreates input on the same owner thread after the full display layout changes.
pub type InputRebuilder =
    Box<dyn FnMut(Vec<DisplayGeometry>) -> kd_input::Result<Box<dyn InputInjector>>>;

/// Platform dependencies. Construct and poll them on their required owner thread.
pub struct HostResources {
    pub capturer: Box<dyn Capturer>,
    /// Cached desktop cursor, shared by sessions on the same desktop.
    pub cursor: CursorReader,
    pub input: Box<dyn InputInjector>,
    pub encoders: Box<dyn EncoderFactory>,
    /// Must build against every display in the supplied snapshot.
    pub rebuild_input: InputRebuilder,
}

pub(super) struct SessionResources {
    capturer: Box<dyn Capturer>,
    cursor: CursorReader,
    input: Rc<RefCell<Box<dyn InputInjector>>>,
    encoders: Rc<dyn EncoderFactory>,
    rebuild_input: InputRebuilder,
}

impl From<HostResources> for SessionResources {
    fn from(resources: HostResources) -> Self {
        Self {
            capturer: resources.capturer,
            cursor: resources.cursor,
            input: Rc::new(RefCell::new(resources.input)),
            encoders: resources.encoders.into(),
            rebuild_input: resources.rebuild_input,
        }
    }
}

/// Current congestion decision, with cumulative discarded frames.
#[derive(Clone, Debug)]
pub struct CongestionSample {
    pub bitrate_bps: u64,
    pub fps: u32,
    pub queue_depth: usize,
    pub rtt: Duration,
    pub dropped_frames: u64,
}

const CONGESTION_INTERVAL: Duration = Duration::from_millis(500);
const DECODE_FEEDBACK_MAX_AGE: Duration = Duration::from_millis(1500);
const FPS_DECREASE_SAMPLES: u8 = 6;
const FPS_RECOVERY_SAMPLES: u8 = 2;
const BITRATE_RECOVERY_SAMPLES: u8 = 2;
const TARGET_LOG_INTERVAL: Duration = Duration::from_secs(5);
const DIAGNOSTICS_INTERVAL: Duration = Duration::from_secs(10);

fn rtt_threshold(baseline: Duration) -> Duration {
    baseline.mul_f64(1.5).max(Duration::from_millis(150))
}

fn game_rtt_threshold(baseline: Duration) -> Duration {
    baseline
        .mul_f64(1.5)
        .max(baseline.saturating_add(Duration::from_millis(8)))
        .max(Duration::from_millis(12))
}

struct TargetChange {
    reason: &'static str,
    sample: CongestionSample,
}

#[derive(Default)]
struct TargetChangeLog {
    last: Option<Instant>,
    pending: Option<TargetChange>,
    merged_changes: u64,
}

impl TargetChangeLog {
    fn update(
        &mut self,
        now: Instant,
        change: Option<TargetChange>,
    ) -> Option<(TargetChange, u64)> {
        let limited = self
            .last
            .is_some_and(|last| now.duration_since(last) < TARGET_LOG_INTERVAL);
        if let Some(change) = change {
            self.pending = Some(change);
            self.merged_changes += u64::from(limited);
        }
        if limited {
            return None;
        }
        let change = self.pending.take()?;
        self.last = Some(now);
        Some((change, std::mem::take(&mut self.merged_changes)))
    }
}

/// Congestion control sampled every 500 ms, with a separate text profile for window video.
pub struct CongestionController {
    display_id: u64,
    sample: CongestionSample,
    max_bitrate: u64,
    max_fps: u32,
    second_screen_fps: Option<u32>,
    baseline: Option<Duration>,
    last_quic: Option<QuicPathStats>,
    decode_delay: Option<(Instant, u64)>,
    queue_busy: bool,
    rtt_busy: bool,
    transport_busy: bool,
    congested: u8,
    healthy: u8,
    automatic: bool,
    game_mode: bool,
    text: bool,
    requested_limits: Option<(u32, u64)>,
    target_log: TargetChangeLog,
}

impl Default for CongestionController {
    fn default() -> Self {
        Self {
            display_id: 0,
            sample: CongestionSample {
                bitrate_bps: 4_000_000,
                fps: 30,
                queue_depth: 0,
                rtt: Duration::ZERO,
                dropped_frames: 0,
            },
            max_bitrate: 4_000_000,
            max_fps: 30,
            second_screen_fps: None,
            baseline: None,
            last_quic: None,
            decode_delay: None,
            queue_busy: false,
            rtt_busy: false,
            transport_busy: false,
            congested: 0,
            healthy: 0,
            automatic: true,
            game_mode: false,
            text: false,
            requested_limits: None,
            target_log: TargetChangeLog::default(),
        }
    }
}

impl CongestionController {
    fn for_display(&self, display_id: u64, text: bool) -> Self {
        let mut controller = Self {
            display_id,
            ..Self::default()
        };
        controller.use_text_profile(text);
        controller.copy_quality(self);
        controller
    }

    fn copy_quality(&mut self, source: &Self) {
        if let Some(refresh) = source.second_screen_fps {
            self.second_screen_fps = Some(refresh);
        }
        if let Some(limits) = source.requested_limits {
            self.set_quality(limits, source.automatic, source.game_mode);
        } else if let Some(refresh) = source.second_screen_fps {
            self.set_second_screen_refresh(refresh);
        }
    }

    fn set_second_screen_refresh(&mut self, refresh: u32) {
        self.second_screen_fps = Some(refresh);
        let requested = self.requested_limits;
        let limits = requested.unwrap_or((refresh, 8_000_000));
        self.set_quality(
            limits,
            requested.is_none() || self.automatic,
            self.game_mode,
        );
        self.requested_limits = requested;
    }

    fn capture_fps(&self) -> u32 {
        if let Some(refresh) = self.second_screen_fps {
            refresh
        } else if self.game_mode {
            // Reopening DXGI would replace the device used by the encoder.
            if cfg!(windows) {
                self.max_fps
            } else {
                self.sample.fps
            }
        } else {
            60
        }
    }

    fn encoder_rate(&self, codec: wire::Codec, bitrate_bps: u64, fps: u32) -> (u32, u32) {
        let fixed = (cfg!(windows) && self.game_mode && hardware_encoder_codec(codec))
            .then_some(self.max_fps);
        video::configured_rate(bitrate_bps, fps, fixed)
    }

    /// Applies a bounded viewer quality target, retaining safety queue drops in manual mode.
    pub fn quality(
        &mut self,
        request: &wire::QualityRequest,
        game_mode_negotiated: bool,
    ) -> Result<()> {
        let limits = super::game_mode::validate_quality(
            request,
            game_mode_negotiated,
            self.second_screen_fps.is_some(),
        )?;
        self.set_quality(limits, request.automatic, request.game_mode);
        Ok(())
    }

    fn set_quality(&mut self, (fps, bitrate): (u32, u64), automatic: bool, game_mode: bool) {
        self.requested_limits = Some((fps, bitrate));
        let fps = self
            .second_screen_fps
            .map_or(fps, |refresh| fps.min(refresh));
        (self.max_fps, self.max_bitrate) = (fps, bitrate);
        (self.sample.fps, self.sample.bitrate_bps) = (fps, bitrate);
        self.game_mode = game_mode;
        self.automatic = automatic || game_mode;
        self.reset_streaks();
        self.limit_decode_rate(Instant::now());
    }

    fn fresh_decode_delay(&self, now: Instant) -> Option<u64> {
        self.decode_delay
            .filter(|(at, _)| now.duration_since(*at) <= DECODE_FEEDBACK_MAX_AGE)
            .map(|(_, delay)| delay)
    }

    fn decode_fps_cap(&self, delay_us: u64) -> u32 {
        // Leave time to drain queued frames and cover stream and scheduling work.
        (900_000 / delay_us).clamp(u64::from(self.max_fps.min(5)), u64::from(self.max_fps)) as u32
    }

    fn limit_decode_rate(&mut self, now: Instant) -> bool {
        if self.automatic
            && let Some(delay) = self.fresh_decode_delay(now)
            && delay.saturating_mul(u64::from(self.sample.fps)) > 950_000
        {
            let fps = self.decode_fps_cap(delay);
            if self.sample.fps > fps {
                self.sample.fps = fps;
                self.healthy = 0;
                self.update_text_bitrate();
                return true;
            }
        }
        false
    }

    fn observe_decode_feedback(&mut self, delay_us: u64) -> bool {
        if delay_us == 0 {
            return false;
        }
        let now = Instant::now();
        self.decode_delay = Some((now, delay_us));
        if !self.limit_decode_rate(now) {
            return false;
        }
        self.log_target_change(now, Some("decode"));
        true
    }

    /// Confirms queue or RTT pressure across two samples and applies bandwidth estimates immediately.
    /// Preserves the bits per frame in text mode and uses bitrate first otherwise.
    pub fn observe(
        &mut self,
        queue: usize,
        rtt: Duration,
        bandwidth_bytes: Option<u64>,
    ) -> CongestionSample {
        self.observe_sample(queue, Some(rtt), bandwidth_bytes, None, Duration::ZERO)
    }

    fn observe_sample(
        &mut self,
        queue: usize,
        rtt: Option<Duration>,
        bandwidth_bytes: Option<u64>,
        quic: Option<QuicPathStats>,
        encode_time: Duration,
    ) -> CongestionSample {
        let now = Instant::now();
        self.sample.queue_depth = queue;
        if let Some(rtt) = rtt {
            self.sample.rtt = rtt;
            if !rtt.is_zero() {
                self.baseline = Some(self.baseline.map_or(rtt, |old| old.min(rtt)));
            }
        }
        let rtt_limit = if self.game_mode {
            game_rtt_threshold
        } else {
            rtt_threshold
        };
        let threshold = rtt_limit(self.baseline.unwrap_or(Duration::from_millis(100)));
        let bandwidth_cap = bandwidth_bytes
            .filter(|_| !self.game_mode)
            .map(|rate| rate.saturating_mul(8).saturating_mul(4) / 5);
        let queue_busy = queue >= 2;
        let queue_congested = queue_busy && self.queue_busy;
        let last_quic = std::mem::replace(&mut self.last_quic, quic);
        // A lone loss episode is routine on Wi-Fi and QUIC already backs off its
        // window; only sustained loss across two samples lowers the encoder.
        let transport_busy = quic.zip(last_quic).is_some_and(|(now, last)| {
            now.congestion_events > last.congestion_events
                || now.lost_packets.saturating_sub(last.lost_packets) >= 3
        });
        let transport_congested = transport_busy && self.transport_busy;
        self.transport_busy = transport_busy;
        // On QUIC, only use app RTT as pressure if the transport also shows
        // queuing. A slow peer can delay Pong on a healthy path.
        let rtt_busy = rtt.map(|rtt| {
            rtt > threshold && quic.is_none_or(|path| path.rtt > rtt_limit(path.min_rtt))
        });
        let rtt_congested = rtt_busy == Some(true) && self.rtt_busy;
        self.queue_busy = queue_busy;
        if let Some(busy) = rtt_busy {
            self.rtt_busy = busy;
        }
        let reason = if bandwidth_cap.is_some_and(|cap| self.sample.bitrate_bps > cap) {
            Some("bandwidth")
        } else if queue_congested {
            Some("queue")
        } else if transport_congested {
            Some("quic")
        } else if rtt_congested {
            Some("rtt")
        } else {
            None
        };
        let previous = (self.sample.fps, self.sample.bitrate_bps);
        let encode_cap = if encode_time.is_zero() {
            self.max_fps
        } else {
            (Duration::from_secs(1).as_nanos() / encode_time.as_nanos())
                .clamp(u128::from(self.max_fps.min(5)), u128::from(self.max_fps)) as u32
        };
        let decode_cap = self
            .fresh_decode_delay(now)
            .map_or(self.max_fps, |delay| self.decode_fps_cap(delay));
        let encode_limited = self.automatic && self.sample.fps > encode_cap;
        if self.automatic {
            self.sample.fps = self.sample.fps.min(encode_cap);
            if reason.is_some() {
                // Include the first busy sample when a queue or RTT signal is confirmed.
                let samples = if queue_congested || rtt_congested {
                    2
                } else {
                    1
                };
                self.congested = self.congested.saturating_add(1).max(samples);
                self.decrease(bandwidth_cap);
            } else {
                self.congested = 0;
                if queue_busy || self.rtt_busy || transport_busy || encode_limited {
                    self.healthy = 0;
                } else {
                    self.recover(bandwidth_cap, encode_cap.min(decode_cap));
                }
            }
            self.update_text_bitrate();
        }
        let reason = reason.or(encode_limited.then_some("encode"));
        let changed = previous != (self.sample.fps, self.sample.bitrate_bps);
        self.log_target_change(now, changed.then_some(reason.unwrap_or("recovered")));
        tracing::debug!(
            display_id = self.display_id,
            queue,
            rtt = ?self.sample.rtt,
            ?threshold,
            ?bandwidth_cap,
            decode_cap,
            congested = reason.is_some(),
            fps = self.sample.fps,
            bitrate_bps = self.sample.bitrate_bps,
            "video congestion sample"
        );
        self.sample.clone()
    }

    fn update_text_bitrate(&mut self) {
        if self.text {
            self.sample.bitrate_bps =
                self.max_bitrate * u64::from(self.sample.fps) / u64::from(self.max_fps);
        }
    }

    fn log_target_change(&mut self, now: Instant, reason: Option<&'static str>) {
        let change = reason.map(|reason| TargetChange {
            reason,
            sample: self.sample.clone(),
        });
        if let Some((change, merged_changes)) = self.target_log.update(now, change) {
            tracing::info!(
                display_id = self.display_id,
                reason = change.reason,
                fps = change.sample.fps,
                bitrate_bps = change.sample.bitrate_bps,
                queue = change.sample.queue_depth,
                rtt = ?change.sample.rtt,
                merged_changes,
                "video congestion targets changed"
            );
        }
    }

    fn decrease(&mut self, bandwidth_cap: Option<u64>) {
        self.healthy = 0;
        if self.text {
            self.sample.fps = (self.sample.fps * 3 / 4)
                .min(self.text_fps_cap(bandwidth_cap))
                .max(self.max_fps.min(5));
            return;
        }
        let floor = self.max_bitrate.min(128_000);
        if self.sample.bitrate_bps == floor || self.congested >= FPS_DECREASE_SAMPLES {
            self.sample.fps = (self.sample.fps * 3 / 4).max(self.max_fps.min(5));
        }
        let bitrate = self.sample.bitrate_bps.saturating_mul(3) / 4;
        self.sample.bitrate_bps = bitrate.min(bandwidth_cap.unwrap_or(bitrate)).max(floor);
    }

    fn recover(&mut self, bandwidth_cap: Option<u64>, max_fps: u32) {
        let max_fps = if self.text {
            max_fps.min(self.text_fps_cap(bandwidth_cap))
        } else {
            max_fps
        };
        if self.text && self.sample.fps >= max_fps {
            self.healthy = 0;
            return;
        }
        self.healthy += 1;
        let (fps_samples, bitrate_samples, step) = if self.game_mode {
            (1, 1, 2)
        } else {
            (FPS_RECOVERY_SAMPLES, BITRATE_RECOVERY_SAMPLES, 4)
        };
        if self.sample.fps < max_fps {
            if self.healthy == fps_samples {
                self.sample.fps =
                    (self.sample.fps + (self.sample.fps / step as u32).max(1)).min(max_fps);
                self.healthy = 0;
            }
        } else if !self.text && self.healthy == bitrate_samples {
            let cap = bandwidth_cap
                .unwrap_or(self.max_bitrate)
                .min(self.max_bitrate);
            self.sample.bitrate_bps = (self.sample.bitrate_bps + self.sample.bitrate_bps / step)
                .min(cap)
                .max(self.max_bitrate.min(128_000));
            self.healthy = 0;
        }
    }

    fn text_fps_cap(&self, bandwidth_cap: Option<u64>) -> u32 {
        bandwidth_cap.map_or(self.max_fps, |cap| {
            (cap.min(self.max_bitrate) * u64::from(self.max_fps) / self.max_bitrate) as u32
        })
    }

    fn use_text_profile(&mut self, enabled: bool) -> bool {
        if self.text == enabled {
            return false;
        }
        self.text = enabled;
        (self.max_fps, self.max_bitrate) = self.requested_limits.unwrap_or(if enabled {
            (60, 8_000_000)
        } else {
            (30, 4_000_000)
        });
        self.sample.fps = self.max_fps;
        self.sample.bitrate_bps = self.max_bitrate;
        self.reset_streaks();
        self.limit_decode_rate(Instant::now());
        true
    }

    /// Current target and counters.
    pub fn sample(&self) -> CongestionSample {
        self.sample.clone()
    }
    fn reset_path(&mut self) {
        self.baseline = None;
        self.last_quic = None;
        self.decode_delay = None;
        self.sample.rtt = Duration::ZERO;
        self.reset_streaks();
    }
    fn reset_streaks(&mut self) {
        self.queue_busy = false;
        self.rtt_busy = false;
        self.transport_busy = false;
        self.congested = 0;
        self.healthy = 0;
    }
    fn dropped(&mut self) {
        self.sample.dropped_frames += 1;
    }
}

pub(super) enum HostCommand {
    Permissions(Vec<Permission>),
    Close(CloseReason),
    DisconnectBy(String),
    IdleTimeout(u32),
    RemoveVirtualDisplay(u64),
    EndMatchWindow,
    EndAppView,
    #[cfg(feature = "recording")]
    Recording(Option<Box<super::RecordingFile>>),
    #[cfg(feature = "workspace")]
    Workspace(super::features::workspace::Call),
}

/// Application controls and statistics for a running host.
#[derive(Clone)]
pub struct HostHandle {
    commands: mpsc::Sender<HostCommand>,
    stats: watch::Receiver<CongestionSample>,
    events: broadcast::Sender<SessionEvent>,
    session: Arc<SecureSession>,
}
impl HostHandle {
    /// Ends the remote application at the request of the local host panel.
    pub async fn end_app_view(&self) -> Result<()> {
        self.commands
            .send(HostCommand::EndAppView)
            .await
            .map_err(|_| Error::Closed)
    }

    /// Ends window matching at the request of the local host panel.
    pub async fn end_match_window(&self) -> Result<()> {
        self.commands
            .send(HostCommand::EndMatchWindow)
            .await
            .map_err(|_| Error::Closed)
    }

    /// Replaces grants within the original controller request; the embedding host also applies local policy.
    pub async fn set_permissions(&self, permissions: Vec<Permission>) -> Result<()> {
        self.commands
            .send(HostCommand::Permissions(permissions))
            .await
            .map_err(|_| Error::Closed)
    }
    /// Initiates an authenticated close.
    pub async fn close(&self, reason: CloseReason) -> Result<()> {
        self.commands
            .send(HostCommand::Close(reason))
            .await
            .map_err(|_| Error::Closed)
    }
    /// Ends the session for another controller, whose name the remote user is shown.
    pub async fn disconnect_by(&self, name: String) -> Result<()> {
        self.commands
            .send(HostCommand::DisconnectBy(name))
            .await
            .map_err(|_| Error::Closed)
    }
    /// Applies the effective inactivity timeout without restarting the session.
    pub async fn set_idle_timeout(&self, minutes: u32) -> Result<()> {
        self.commands
            .send(HostCommand::IdleTimeout(minutes))
            .await
            .map_err(|_| Error::Closed)
    }
    /// Removes the named display if it still belongs to this connection.
    pub async fn remove_virtual_display(&self, id: u64) -> Result<()> {
        self.commands
            .send(HostCommand::RemoveVirtualDisplay(id))
            .await
            .map_err(|_| Error::Closed)
    }
    /// Replaces the local outgoing recording without restarting capture.
    #[cfg(feature = "recording")]
    pub async fn set_recording(&self, file: Option<super::RecordingFile>) -> Result<()> {
        self.commands
            .send(HostCommand::Recording(file.map(Box::new)))
            .await
            .map_err(|_| Error::Closed)
    }
    /// Cumulative encrypted bytes sent and received after the handshake.
    pub fn transferred_bytes(&self) -> u64 {
        self.session.transferred_bytes()
    }
    /// Current complete authorization grants.
    pub fn permissions(&self) -> Vec<Permission> {
        self.session.permissions()
    }
    /// Last congestion decision.
    pub fn stats(&self) -> CongestionSample {
        self.stats.borrow().clone()
    }
    /// Subsequent session events.
    pub fn subscribe(&self) -> broadcast::Receiver<SessionEvent> {
        self.events.subscribe()
    }
}

struct VideoOutput {
    sender: MessageSender,
    _receiver: MessageReceiver,
    last_pts: i64,
    desktop_pacer: DesktopPacer,
    is_virtual: bool,
    measurement: Option<StreamTiming>,
}

#[derive(Default)]
struct DesktopPacer {
    fps: u32,
    next: i128,
}

impl DesktopPacer {
    fn admit(&mut self, pts: i64, fps: u32, restart: bool) -> bool {
        // Scale PTS by fps so a period is exact even at fractional microseconds.
        const PERIOD: i128 = 1_000_000;
        // A quarter period covers 2 ms of relative capture jitter at up to 120 fps.
        const EARLY_TOLERANCE: i128 = PERIOD / 4;
        let now = i128::from(pts) * i128::from(fps);
        if restart || self.fps != fps || now >= self.next + PERIOD {
            // Once a full period is overdue, discard the missed slots.
            self.fps = fps;
            self.next = now + PERIOD;
        } else if now + EARLY_TOLERANCE >= self.next {
            self.next += PERIOD;
        } else {
            return false;
        }
        true
    }
}

struct StreamTiming {
    origin: Instant,
    sequence: u64,
    capture_overwrites: u64,
    paced_out: u64,
    pending: VecDeque<(i64, wire::VideoFrameTiming)>,
}

impl StreamTiming {
    fn new(origin: Instant) -> Self {
        Self {
            origin,
            sequence: 0,
            capture_overwrites: 0,
            paced_out: 0,
            pending: VecDeque::new(),
        }
    }

    fn capture(
        &mut self,
        timing: Option<(Instant, u64, Option<kd_capture::DxgiCaptureTiming>)>,
        timestamp: Instant,
        paced: bool,
    ) -> Option<(Instant, wire::VideoFrameTiming)> {
        let (ready, overwritten, dxgi) = timing?;
        self.capture_overwrites += overwritten;
        if paced {
            self.paced_out += 1;
            return None;
        }
        self.sequence += 1;
        Some((
            self.origin,
            wire::VideoFrameTiming {
                capture_ready_us: super::video_timing::clock_us(self.origin, ready),
                capture_work_us: ready.saturating_duration_since(timestamp).as_micros() as u64,
                // Reserve the fixed-width field before message size validation.
                send_started_us: Some(0),
                sequence: self.sequence,
                capture_overwrites: self.capture_overwrites,
                paced_out: self.paced_out,
                dxgi_capture_stages: dxgi.map(|timing| wire::DxgiCaptureStages {
                    acquire_wait_us: timing.acquire_wait_us,
                    staging_copy_us: timing.staging_copy_us,
                    map_us: timing.map_us,
                    cpu_and_pointer_us: timing.cpu_and_pointer_us,
                }),
                ..Default::default()
            },
        ))
    }

    fn record_input(&mut self, pts: i64, timing: wire::VideoFrameTiming) {
        // Codec drops may leave inputs without output. Keep a bounded history.
        if self.pending.len() == 128 {
            self.pending.pop_front();
        }
        self.pending.push_back((pts, timing));
    }

    fn finish_packet(&mut self, pts: i64, completed: Instant) -> Option<wire::VideoFrameTiming> {
        while self.pending.front().is_some_and(|(input, _)| *input < pts) {
            self.pending.pop_front();
        }
        let (input, _) = self.pending.front()?;
        if *input != pts {
            return None;
        }
        let (_, mut timing) = self.pending.pop_front().expect("matching video input");
        timing.encoded_us = super::video_timing::clock_us(self.origin, completed);
        Some(timing)
    }
}

#[derive(Clone, Copy)]
enum AppWindowCaptureState {
    Starting,
    Delayed,
}

enum VideoFrames {
    Local(kd_capture::FrameReceiver),
    Desktop(Box<dyn DesktopCapture>),
}

impl VideoFrames {
    fn take_timing(
        &mut self,
        frame: &VideoInput,
    ) -> Option<(Instant, u64, Option<kd_capture::DxgiCaptureTiming>)> {
        match (self, frame) {
            (Self::Local(frames), VideoInput::Local(frame)) => {
                frames.take_timing_with_stages(frame.timestamp)
            }
            (Self::Desktop(_), VideoInput::Desktop(frame)) => frame.timing,
            _ => None,
        }
    }
}

struct Capture {
    id: u64,
    codec: wire::Codec,
    frames: VideoFrames,
    encoder: CaptureEncoder,
    encoder_rebuild: Option<EncoderRebuild>,
    encoder_retries: usize,
    congestion: CongestionController,
    dimensions: (u32, u32),
    last_pts: i64,
    need_keyframe: bool,
    ended: bool,
    recovering_from_lock: bool,
    workspace_input_id: u64,
    first: Option<VideoInput>,
    last_frame: Option<VideoInput>,
    bitrate_hint: u64,
    tried_overload_switch: bool,
    source: Option<Box<dyn Capturer>>,
    direct_capture_fps: Option<u32>,
    shared: Option<Rc<collaboration::capture::DisplayCapture>>,
    _app_view: Option<Rc<AppViewStream>>,
    app_window_state: Option<AppWindowCaptureState>,
    window_video: Option<WindowVideo>,
    latency_references: Option<LatencyReferences>,
    #[cfg(feature = "workspace")]
    worker: Option<workspace::CaptureLease>,
}
impl Capture {
    fn area(&self) -> u64 {
        self.window_video
            .as_ref()
            .and_then(|video| video.stage)
            .map_or(
                u64::from(self.dimensions.0) * u64::from(self.dimensions.1),
                |(_, area)| area,
            )
    }

    fn rate(&self, allocation: DisplayRateAllocation) -> CongestionSample {
        allocation.rate(
            &self.congestion.sample,
            self.area(),
            self.window_video.as_ref().map(|window| window.presence),
        )
    }

    fn record_drop(&mut self, session: &mut CongestionController) {
        self.congestion.dropped();
        session.dropped();
    }

    fn set_rate(&mut self, sample: &CongestionSample) {
        self.update_frame_demand();
        let bitrate = if self.bitrate_hint == 0 {
            sample.bitrate_bps
        } else {
            sample.bitrate_bps.min(self.bitrate_hint)
        };
        let (bitrate, fps) = if let Some(window) = &mut self.window_video {
            let hinted_fps = if sample.bitrate_bps == 0 {
                sample.fps
            } else {
                ((u64::from(sample.fps) * bitrate / sample.bitrate_bps) as u32)
                    .max(sample.fps.min(5))
            };
            window.set_rate(hinted_fps);
            (
                sample.bitrate_bps * u64::from(hinted_fps) / u64::from(sample.fps),
                hinted_fps,
            )
        } else {
            (bitrate, sample.fps)
        };
        let (bitrate_kbps, nominal_fps) = self.congestion.encoder_rate(self.codec, bitrate, fps);
        self.encoder.set_rate(bitrate_kbps, nominal_fps);
    }

    fn update_frame_demand(&mut self) {
        if (self.shared.is_some() || self.direct_capture_fps.is_some())
            && let VideoFrames::Local(frames) = &mut self.frames
        {
            let accepts_native = self.encoder.accepts_native();
            frames.set_demand(FrameDemand {
                target_fps: self.congestion.capture_fps(),
                accepts_native,
            });
            if !accepts_native {
                if self
                    .last_frame
                    .as_ref()
                    .and_then(VideoInput::local)
                    .is_some_and(kd_capture::Frame::is_native_only)
                {
                    self.last_frame = None;
                }
                if self
                    .first
                    .as_ref()
                    .and_then(VideoInput::local)
                    .is_some_and(kd_capture::Frame::is_native_only)
                {
                    self.first = None;
                }
            }
        }
    }

    fn request_keyframe(&mut self) {
        self.need_keyframe = true;
        if let Some(window) = &mut self.window_video {
            window.request_keyframe();
        } else if self.first.is_none()
            && let Some(mut frame) = self.last_frame.clone()
        {
            // Idle displays may have no fresh capture to supply the keyframe.
            frame.refresh(Instant::now());
            self.first = Some(frame);
        }
    }

    async fn next_video(
        &mut self,
        output: &VideoOutput,
        timing: &super::diagnostics::Timing,
        capture_frames: bool,
    ) -> (u64, VideoEvent) {
        if self.ended {
            return std::future::pending().await;
        }
        if let Some(rebuild) = &mut self.encoder_rebuild {
            if !capture_frames {
                return std::future::pending().await;
            }
            let result = rebuild.await;
            self.encoder_rebuild = None;
            return (self.id, VideoEvent::EncoderRebuilt(result));
        }
        let accepted_native = self.encoder.accepts_native();
        if let Some(event) = self
            .encoder
            .next_work(
                timing,
                #[cfg(target_os = "macos")]
                self.congestion.game_mode,
            )
            .await
        {
            if accepted_native && !self.encoder.accepts_native() {
                self.update_frame_demand();
                self.need_keyframe = true;
            }
            return (self.id, event);
        }
        if !capture_frames {
            return std::future::pending().await;
        }
        let measured = output.measurement.is_some();
        if let VideoFrames::Local(frames) = &mut self.frames
            && measured
        {
            frames.enable_timing();
        }
        let output = &output.sender;
        let receive = async {
            if let VideoFrames::Desktop(capture) = &mut self.frames {
                if self.first.is_some() {
                    output.wait_for_video_queue(1).await;
                    return self.first.take().map(|frame| (frame, false));
                }
                let encoder = self.encoder.desktop_id().expect("desktop encoder");
                return match capture.recv(encoder, measured).await {
                    Ok(frame) => Some((VideoInput::Desktop(frame), false)),
                    Err(error) => {
                        tracing::debug!(%error, "desktop capture ended");
                        None
                    }
                };
            }
            let VideoFrames::Local(frames) = &mut self.frames else {
                unreachable!()
            };
            if let Some(window) = &mut self.window_video {
                return window
                    .next(frames, output, self.need_keyframe)
                    .await
                    .map(|(frame, refresh)| (VideoInput::Local(frame), refresh));
            }
            let matches_size = |frame: &kd_capture::Frame| {
                !self
                    .shared
                    .as_ref()
                    .is_some_and(|stream| stream.window_match())
                    || (frame.width, frame.height) == self.dimensions
            };
            let frame = if self.first.is_some() {
                output.wait_for_video_queue(1).await;
                let cached = self.first.take();
                frames
                    .recv()
                    .now_or_never()
                    .flatten()
                    .filter(matches_size)
                    .map(VideoInput::Local)
                    .or(cached)
            } else {
                loop {
                    let frame = frames.recv().await?;
                    if matches_size(&frame) {
                        break Some(VideoInput::Local(frame));
                    }
                }
            };
            frame.map(|frame| (frame, false))
        };
        let frame = tokio::select! {
            biased;
            () = async {
                if let Some(stream) = &self._app_view {
                    stream.delayed().await;
                } else {
                    std::future::pending::<()>().await;
                }
            }, if matches!(self.app_window_state, Some(AppWindowCaptureState::Starting)) => {
                return (self.id, VideoEvent::AppViewCaptureDelayed);
            }
            frame = receive => frame,
        };
        (self.id, VideoEvent::Captured(frame))
    }
}

/// Host pipeline with independent encoders for each subscribed display.
pub struct HostSession {
    session: Arc<SecureSession>,
    video_codec: Option<wire::Codec>,
    display_codecs: HashMap<u64, wire::Codec>,
    #[cfg(windows)]
    native_video_failed: bool,
    resources: SessionResources,
    collaboration: Option<Membership>,
    collaboration_desktop: Option<u64>,
    delegate: Box<dyn HostDelegate>,
    cast_video: Option<super::CastVideo>,
    second_screen: Option<SecondScreenHost>,
    pen: Rc<RefCell<Option<pen::PenInput>>>,
    displays: DisplayMap,
    commands: mpsc::Receiver<HostCommand>,
    stats: watch::Sender<CongestionSample>,
    input_readers: JoinSet<()>,
    feature_channels: Option<mpsc::Sender<super::Channel>>,
    features: Option<super::features::Features>,
    macos_screen_locked: Option<bool>,
    windows_sessions: Option<HostWindowsSessions>,
    #[cfg(feature = "workspace")]
    workspace: Option<workspace::HostWorkspace>,
    #[cfg(feature = "workspace")]
    workspace_commands: mpsc::WeakSender<HostCommand>,
    #[cfg(feature = "workspace")]
    workspace_input_id: u64,
    deferred_resources: Option<Box<dyn FnOnce() -> Result<HostResources>>>,
    idle_timeout_minutes: u32,
    virtual_display_backend: Option<Box<dyn VirtualDisplayBackend>>,
    remote_display: Option<OwnedVirtualDisplay>,
    match_window_backend: Option<Rc<dyn MatchWindowBackend>>,
    matched_display: Option<OwnedMatchWindow>,
    match_window_operation: Option<MatchWindowOperation>,
    reported_match_window_status: Cell<MatchWindowAvailability>,
    app_view_backend: Option<Rc<dyn AppViewBackend>>,
    app_views: BTreeMap<u64, OwnedAppView>,
    next_app_view_id: u64,
    app_view_end_all: Option<AppViewEnd>,
    app_view_operation: Option<AppViewOperation>,
    app_view_input: Rc<RefCell<AppViewInput>>,
    reported_app_view_status: Cell<AppViewAvailability>,
    #[cfg(feature = "recording")]
    recording: super::recording::RecordingControl,
}

impl HostSession {
    /// Creates a runtime after `authenticate_host`; no platform work starts before authorization.
    pub fn new(
        session: SecureSession,
        resources: HostResources,
        delegate: Box<dyn HostDelegate>,
    ) -> Result<(Self, HostHandle)> {
        let video_codec = Self::validate_resources(&session, &resources)?;
        let displays = DisplayMap::from_capturer(resources.capturer.as_ref())?;
        Ok(Self::new_with_displays(
            session,
            resources,
            delegate,
            displays,
            video_codec,
        ))
    }

    /// Creates a host runtime and reads its initial inventory on the capture worker if available.
    pub async fn new_async(
        session: SecureSession,
        resources: HostResources,
        delegate: Box<dyn HostDelegate>,
    ) -> Result<(Self, HostHandle)> {
        let video_codec = Self::validate_resources(&session, &resources)?;
        let displays = DisplayMap::from_capturer_async(resources.capturer.as_ref()).await?;
        Ok(Self::new_with_displays(
            session,
            resources,
            delegate,
            displays,
            video_codec,
        ))
    }

    fn validate_resources(
        session: &SecureSession,
        resources: &HostResources,
    ) -> Result<Option<wire::Codec>> {
        let ready = session
            .ready()
            .ok_or(Error::Protocol("session is not authenticated"))?;
        if session.info().role != Role::Device {
            return Err(Error::Protocol("not a host session"));
        }
        let video_codec = ready.negotiated.codec;
        if ready.cast.is_none()
            && let Some(codec) = video_codec
            && !resources.encoders.available().contains(&codec_kind(codec)?)
        {
            return Err(Error::Protocol("negotiated encoder unavailable"));
        }
        Ok(video_codec)
    }

    fn new_with_displays(
        session: SecureSession,
        resources: HostResources,
        delegate: Box<dyn HostDelegate>,
        displays: DisplayMap,
        video_codec: Option<wire::Codec>,
    ) -> (Self, HostHandle) {
        let session = Arc::new(session);
        #[cfg(feature = "recording")]
        let recording = super::recording::RecordingControl::new(&session, false);
        let (commands, incoming) = mpsc::channel(16);
        let (stats, observed) = watch::channel(CongestionController::default().sample());
        let handle = HostHandle {
            #[cfg(feature = "workspace")]
            commands: commands.clone(),
            #[cfg(not(feature = "workspace"))]
            commands,
            stats: observed,
            events: session.events.clone(),
            session: session.clone(),
        };
        (
            Self {
                session,
                video_codec,
                display_codecs: HashMap::new(),
                #[cfg(windows)]
                native_video_failed: false,
                resources: resources.into(),
                collaboration: None,
                collaboration_desktop: Some(0),
                delegate,
                cast_video: None,
                second_screen: None,
                pen: Rc::default(),
                displays,
                commands: incoming,
                stats,
                input_readers: JoinSet::new(),
                feature_channels: None,
                features: None,
                macos_screen_locked: None,
                windows_sessions: None,
                #[cfg(feature = "workspace")]
                workspace: None,
                #[cfg(feature = "workspace")]
                workspace_commands: commands.downgrade(),
                #[cfg(feature = "workspace")]
                workspace_input_id: super::features::workspace::VIDEO_ID,
                deferred_resources: None,
                idle_timeout_minutes: 0,
                virtual_display_backend: None,
                remote_display: None,
                match_window_backend: None,
                matched_display: None,
                match_window_operation: None,
                reported_match_window_status: Cell::default(),
                app_view_backend: None,
                app_views: BTreeMap::new(),
                next_app_view_id: 0,
                app_view_end_all: None,
                app_view_operation: None,
                app_view_input: Rc::default(),
                reported_app_view_status: Cell::default(),
                #[cfg(feature = "recording")]
                recording,
            },
            handle,
        )
    }

    /// Shares input arbitration with the other authorized sessions of this host.
    pub fn with_collaboration(mut self, host: CollaborationHost, session_id: String) -> Self {
        let ready = self.session.ready().expect("authenticated constructor");
        let kind = if ready.permissions.contains(&Permission::Agent) {
            wire::ParticipantKind::Agent
        } else {
            wire::ParticipantKind::Remote
        };
        self.collaboration = Some(host.register(
            session_id,
            ready.peer_display_name.clone(),
            ready.peer_participant_platform,
            kind,
        ));
        self
    }

    /// Lets this controller disconnect the other ones while it holds the Input grant.
    pub fn with_disconnect_others(mut self) -> Self {
        self.collaboration
            .as_mut()
            .expect("collaboration initialized")
            .can_disconnect = true;
        self
    }

    /// Uses the cast producer for the only display in this session's inventory.
    pub fn with_cast_video(mut self, video: super::CastVideo) -> Self {
        self.cast_video = Some(video);
        self
    }

    /// Uses a verified interactive desktop for a separate agent input backend.
    #[cfg(feature = "agent")]
    pub fn with_agent_collaboration(
        mut self,
        desktop: Option<u64>,
    ) -> (Self, super::AgentCollaboration) {
        self.ensure_collaboration();
        self.collaboration_desktop = desktop;
        let agent = self.collaboration().agent();
        (self, agent)
    }

    fn ensure_collaboration(&mut self) {
        if self.collaboration.is_none() {
            let ready = self.session.ready().expect("authenticated constructor");
            let kind = if ready.permissions.contains(&Permission::Agent) {
                wire::ParticipantKind::Agent
            } else {
                wire::ParticipantKind::Remote
            };
            self.collaboration = Some(CollaborationHost::default().register(
                self.session.info().peer.id.clone(),
                ready.peer_display_name.clone(),
                ready.peer_participant_platform,
                kind,
            ));
        }
    }

    fn attach_collaboration(
        &mut self,
        desktop: u64,
        grants: &[Permission],
        activity: Option<watch::Receiver<Option<tokio::time::Instant>>>,
    ) {
        let input = Rc::downgrade(&self.resources.input);
        let app_view_input = Rc::downgrade(&self.app_view_input);
        let pen = Rc::downgrade(&self.pen);
        self.collaboration
            .as_mut()
            .expect("collaboration initialized")
            .attach(
                desktop,
                self.displays.clone(),
                grants,
                Rc::new(move || {
                    if let Some(pen) = pen.upgrade()
                        && let Some(pen) = pen.borrow_mut().as_mut()
                    {
                        pen.release();
                    }
                    if let (Some(input), Some(app_view_input)) =
                        (input.upgrade(), app_view_input.upgrade())
                    {
                        app_view_input
                            .borrow_mut()
                            .release(&mut **input.borrow_mut())?;
                    }
                    Ok(())
                }),
                activity,
            );
    }

    fn collaboration(&self) -> &Membership {
        self.collaboration
            .as_ref()
            .expect("collaboration initialized")
    }

    fn release_input(&self) -> kd_input::Result<()> {
        if let Some(pen) = self.pen.borrow_mut().as_mut() {
            pen.release();
        }
        let released = self
            .app_view_input
            .borrow_mut()
            .release(&mut **self.resources.input.borrow_mut());
        self.observe_window_move(true);
        released
    }

    fn refresh_collaboration_displays(&self) {
        self.collaboration().displays(self.displays.clone());
    }

    /// Sets the initial host inactivity limit.
    pub fn with_idle_timeout(mut self, minutes: u32) -> Self {
        self.idle_timeout_minutes = minutes;
        self
    }
    /// Records the exact outgoing encoded packets, without transcoding.
    #[cfg(feature = "recording")]
    pub fn with_recording(self, file: super::RecordingFile) -> Self {
        self.recording.set_initial(file);
        self
    }

    /// Defers real desktop resources until a later local grant enables video, input or annotation.
    /// The factory runs once on the host's owner thread, before publishing that grant.
    pub fn with_deferred_resources(
        mut self,
        factory: impl FnOnce() -> Result<HostResources> + 'static,
    ) -> Self {
        self.deferred_resources = Some(Box::new(factory));
        self
    }

    /// Routes negotiated feature channels other than Input to an application handler.
    /// The handler must enforce the feature's authorization grants; a full queue resets the stream.
    pub fn with_feature_channels(mut self, channels: mpsc::Sender<super::Channel>) -> Self {
        self.feature_channels = Some(channels);
        self
    }

    /// Attaches permission-aware clipboard, file, chat, PTY and tunnel services.
    pub fn with_features(mut self, options: super::FeatureOptions) -> (Self, super::FeatureHandle) {
        self.ensure_collaboration();
        let (features, handle) = super::features::Features::new(
            self.session.clone(),
            options,
            Some(self.collaboration().peer()),
            self.windows_sessions
                .as_ref()
                .map(|windows| windows.features.subscribe()),
            #[cfg(all(feature = "audio", feature = "recording"))]
            self.recording.clone(),
        );
        #[cfg(feature = "workspace")]
        if (self.workspace.is_some() || self.windows_sessions.is_some())
            && let Some(commands) = self.workspace_commands.upgrade()
        {
            features.workspace_host(commands);
        }
        #[cfg(feature = "audio")]
        if let Some(video) = &self.cast_video {
            features.set_cast_audio(video.audio());
        }
        features.annotation_displays(&self.displays);
        self.features = Some(features);
        (self, handle)
    }

    /// Runs until authenticated Close or disconnect, then joins I/O tasks and releases all input.
    pub async fn run(mut self) -> Result<SessionEnd> {
        let mut link_guard = self.session.cancellation_guard();
        let mut rtt = self.session.start_heartbeat().await;
        let grants = self
            .session
            .ready()
            .expect("authenticated constructor")
            .permissions
            .clone();
        self.ensure_collaboration();
        if self.windows_sessions.is_none()
            && let Some(desktop) = self.collaboration_desktop
        {
            self.attach_collaboration(desktop, &grants, None);
        }
        self.delegate
            .session_started(self.session.info(), &grants)
            .await;
        // Keep the event loop state off the stack when callers compose session futures.
        let mut second_screen = self.second_screen.take();
        let result = match Box::pin(self.run_inner(grants, &mut rtt, second_screen.as_mut())).await
        {
            // A writer may stop before this driver observes the recorded session end.
            Err(Error::Closed) if self.session.end() != SessionEnd::Open => Ok(()),
            result => result,
        };
        // Withdraw a requester that has no lease before waiting for desktop cleanup.
        if self
            .match_window_operation
            .as_ref()
            .is_some_and(|operation| operation.waiting_for_release)
        {
            self.match_window_operation = None;
        }
        if let Err(error) = &result {
            tracing::info!(%error, "host session driver failed");
        }
        if let Some(features) = &self.features {
            features.annotation_ended();
        }
        let released = self.release_input();
        self.collaboration
            .as_mut()
            .expect("collaboration initialized")
            .detach();
        #[cfg(feature = "workspace")]
        self.restore_workspace().await;
        if let Some(windows) = &self.windows_sessions {
            let _ = windows.retire();
        }
        let stopped = self.resources.capturer.stop();
        self.restore_app_view().await;
        self.restore_match_window().await;
        self.destroy_virtual_display().await;
        if let Some(screen) = second_screen {
            screen.release().await;
        }
        self.input_readers.abort_all();
        while self.input_readers.join_next().await.is_some() {}
        if result.is_err() && self.session.end() == SessionEnd::Open {
            let _ = self.session.close(CloseReason::ProtocolError).await;
        }
        if let Some(features) = &self.features {
            features.stop().await;
        }
        #[cfg(feature = "recording")]
        if let Err(error) = self.recording.finish() {
            tracing::warn!(%error, "host recording flush failed");
        }
        self.session.shutdown().await;
        link_guard.disarm();
        let end = self.session.end();
        self.delegate.session_ended(&end).await;
        result?;
        if self.windows_sessions.is_none() {
            released?;
            stopped?;
        }
        Ok(end)
    }

    async fn select_display(
        &mut self,
        id: u64,
        outputs: &mut HashMap<u64, VideoOutput>,
        congestion: &CongestionController,
    ) -> Result<Capture> {
        self.select_display_with_capture(id, outputs, congestion, None)
            .await
    }

    async fn select_display_with_capture(
        &mut self,
        id: u64,
        outputs: &mut HashMap<u64, VideoOutput>,
        congestion: &CongestionController,
        prepared: Option<(
            kd_capture::FrameReceiver,
            Rc<collaboration::capture::DisplayCapture>,
        )>,
    ) -> Result<Capture> {
        let display = self
            .displays
            .get(id)
            .ok_or(Error::Protocol("unknown display"))?
            .clone();
        let dimensions = (display.width, display.height);
        let congestion = congestion.for_display(id, false);
        let desktop = prepared.is_none().then(|| self.desktop_video(id)).flatten();
        let (codec, encoder) = self
            .create_display_encoder(
                id,
                dimensions,
                &congestion,
                congestion.sample.bitrate_bps,
                desktop,
            )
            .await?;
        let demand = FrameDemand {
            target_fps: congestion.capture_fps(),
            accepts_native: encoder.accepts_native(),
        };
        let (mut frames, shared, app_view) = if let Some((frames, shared)) = prepared {
            (VideoFrames::Local(frames), Some(shared), None)
        } else if self.displays.is_app_view(id) {
            let stream = self.app_view_stream(id)?;
            (
                VideoFrames::Local(stream.frames.subscribe()),
                None,
                Some(stream),
            )
        } else if let Some(desktop) = desktop {
            (
                VideoFrames::Desktop(desktop.start(&display.id, demand.target_fps, false)?),
                None,
                None,
            )
        } else if let Some((frames, shared)) = self.shared_capture(&display, demand) {
            (VideoFrames::Local(frames), Some(shared), None)
        } else {
            (
                VideoFrames::Local(self.resources.capturer.start(
                    &display.id,
                    CaptureOptions {
                        target_fps: demand.target_fps,
                        ..Default::default()
                    },
                )?),
                None,
                None,
            )
        };
        if app_view.is_none()
            && let VideoFrames::Local(frames) = &mut frames
        {
            frames.set_demand(demand);
        }
        let direct_capture_fps =
            (shared.is_none() && app_view.is_none()).then_some(demand.target_fps);
        self.video_output(id, outputs).await?;
        Ok(Capture {
            id,
            codec,
            frames,
            encoder,
            encoder_rebuild: None,
            encoder_retries: 0,
            congestion,
            dimensions: (display.width, display.height),
            last_pts: -1,
            need_keyframe: true,
            ended: false,
            recovering_from_lock: false,
            workspace_input_id: 0,
            first: None,
            last_frame: None,
            bitrate_hint: 0,
            tried_overload_switch: false,
            source: None,
            direct_capture_fps,
            shared,
            _app_view: app_view,
            app_window_state: None,
            window_video: None,
            latency_references: None,
            #[cfg(feature = "workspace")]
            worker: None,
        })
    }

    fn shared_capture(
        &self,
        display: &kd_capture::DisplayInfo,
        demand: FrameDemand,
    ) -> Option<(
        kd_capture::FrameReceiver,
        Rc<collaboration::capture::DisplayCapture>,
    )> {
        let window_match = self
            .displays
            .id(&display.id)
            .is_some_and(|id| self.displays.is_window_match(id));
        self.collaboration()
            .capture(display, &*self.resources.capturer, window_match, demand)
    }

    fn desktop_video(&self, id: u64) -> Option<&dyn DesktopVideo> {
        if !self.displays.is_app_view(id)
            && self
                .displays
                .get(id)
                .is_some_and(|display| !display.is_virtual)
        {
            self.resources.encoders.desktop_video()
        } else {
            None
        }
    }

    fn update_direct_capture_rate(&mut self, active: &mut Capture) {
        let fps = active.congestion.capture_fps();
        if active.ended || active.direct_capture_fps.is_none_or(|old| old == fps) {
            return;
        }
        let Some(display) = self.displays.get(active.id) else {
            return;
        };
        let result = match &mut active.frames {
            VideoFrames::Desktop(capture) => capture.set_fps(fps),
            VideoFrames::Local(frames) => {
                let source = active
                    .source
                    .as_deref_mut()
                    .unwrap_or(&mut *self.resources.capturer);
                source
                    .start(
                        &display.id,
                        CaptureOptions {
                            target_fps: fps,
                            ..Default::default()
                        },
                    )
                    .map(|next| *frames = next)
            }
        };
        match result {
            Ok(()) => {
                active.direct_capture_fps = Some(fps);
                active.first = None;
                active.last_frame = None;
                active.need_keyframe = true;
                active.update_frame_demand();
            }
            Err(error) => {
                tracing::warn!(display_id = active.id, %error, "could not change display capture rate")
            }
        }
    }

    async fn create_display_encoder(
        &self,
        id: u64,
        dimensions: (u32, u32),
        congestion: &CongestionController,
        bitrate_bps: u64,
        desktop: Option<&dyn DesktopVideo>,
    ) -> Result<(wire::Codec, CaptureEncoder)> {
        let ready = self.session.ready().expect("authenticated constructor");
        if !ready
            .negotiated
            .channels
            .contains(&wire::ChannelKind::Video)
        {
            return Err(Error::Protocol("video channel not negotiated"));
        }
        let codec = self
            .display_codecs
            .get(&id)
            .copied()
            .or(self.video_codec)
            .ok_or(Error::Protocol("no common video codec"))?;
        Ok((
            codec,
            self.create_encoder_for(
                codec,
                dimensions,
                congestion.encoder_rate(codec, bitrate_bps, congestion.sample.fps),
                self.displays.is_app_view_window(id) && !LatencyReferences::baseline_requested(),
                desktop.is_some(),
            )
            .await?,
        ))
    }

    fn create_encoder_for(
        &self,
        codec: wire::Codec,
        (width, height): (u32, u32),
        rate: (u32, u32),
        text_content: bool,
        on_desktop: bool,
    ) -> impl Future<Output = Result<CaptureEncoder>> + use<> {
        let factory = self.resources.encoders.clone();
        #[cfg(windows)]
        let native_video_failed = self.native_video_failed;
        async move {
            let kind = codec_kind(codec)?;
            let config = EncoderConfig {
                width,
                height,
                bitrate_kbps: rate.0,
                framerate: rate.1,
                text_content,
                ..Default::default()
            };
            let (encoder, accepts_native, desktop_id) = if on_desktop {
                let desktop = factory.desktop_video().expect("desktop video factory");
                let encoder = desktop.create_encoder(kind, config).await?;
                let id = encoder.id();
                (Encoder::Desktop(encoder), false, Some(id))
            } else {
                let encoder = factory.create_async(kind, config).await?;
                let accepts_native = cfg!(all(
                    feature = "screen",
                    feature = "codec-platform",
                    any(target_os = "macos", target_os = "windows")
                )) && encoder.supports_native_frames();
                (Encoder::Local(encoder), accepts_native, None)
            };
            let work_timeout = if cfg!(windows)
                && (accepts_native || desktop_id.is_some() && hardware_encoder_codec(codec))
            {
                // A native input can time out, reopen the CPU worker, and retry.
                // The helper determines native support inside its own process.
                Duration::from_secs(16)
            } else {
                codec_timeout(kind)
            };
            #[cfg(windows)]
            let accepts_native = accepts_native && !native_video_failed;
            let (codec, ()) =
                SessionCodec::start("start video encoder worker", work_timeout, move || {
                    Ok((encoder, ()))
                })
                .await?;
            Ok(CaptureEncoder::new(codec, rate, accepts_native, desktop_id))
        }
    }

    fn retry_display_encoder(
        &self,
        active: &mut Capture,
        target: &CongestionSample,
        error: &Error,
    ) -> bool {
        const BACKOFF_MS: [u64; 3] = [250, 500, 1000];
        active.encoder.stop();
        let Some(&delay_ms) = BACKOFF_MS.get(active.encoder_retries) else {
            return false;
        };
        active.encoder_retries += 1;
        let retry_at = tokio::time::Instant::now() + Duration::from_millis(delay_ms);
        let rebuild = self.create_encoder_for(
            active.codec,
            active.dimensions,
            active
                .congestion
                .encoder_rate(active.codec, target.bitrate_bps, target.fps),
            active.congestion.text,
            active.encoder.desktop_id().is_some(),
        );
        active.encoder_rebuild = Some(Box::pin(async move {
            tokio::time::sleep_until(retry_at).await;
            tokio::time::timeout(Duration::from_secs(16), rebuild)
                .await
                .map_err(|_| kd_codec::Error::WorkerTimedOut {
                    operation: "rebuild video encoder",
                })?
        }));
        tracing::warn!(display_id = active.id, %error, attempt = active.encoder_retries, delay_ms,
            "retrying display encoder");
        true
    }

    async fn encode_display_frame(
        &self,
        active: &mut Capture,
        frame: VideoInput,
        target: &CongestionSample,
        pts: i64,
        generation: u64,
        measurement: Option<(Instant, wire::VideoFrameTiming)>,
    ) -> Result<()> {
        let dimensions = frame.dimensions();
        if dimensions != active.dimensions {
            let _encode = self.session.timings().encode.start();
            active.encoder = self
                .create_encoder_for(
                    active.codec,
                    dimensions,
                    active
                        .congestion
                        .encoder_rate(active.codec, target.bitrate_bps, target.fps),
                    active.window_video.is_some(),
                    active.encoder.desktop_id().is_some(),
                )
                .await?;
            active.dimensions = dimensions;
            active.need_keyframe = true;
            active.set_rate(target);
        }
        let force = active.need_keyframe;
        #[cfg(target_os = "macos")]
        if active.last_pts < 0
            && active.window_video.is_some()
            && super::window_pixel_trace::enabled()
            && let Some(frame) = frame.local()
        {
            super::window_pixel_trace::encoder_input(active.id, active.codec, pts, frame);
        }
        if let Some(references) = &mut active.latency_references
            && let Some(frame) = frame.local()
        {
            references.capture(active.id, frame, pts, force);
        }
        let popup = active
            .window_video
            .as_ref()
            .and_then(|window| frame.local().and_then(|frame| window.popup_sample(frame)));
        active.encoder.encode(
            frame,
            pts,
            force,
            generation,
            force && active.window_video.is_some(),
            (
                popup,
                measurement,
                active
                    .window_video
                    .as_ref()
                    .map_or(0, WindowVideo::generation),
            ),
        );
        Ok(())
    }

    async fn fallback_video_codec(
        &mut self,
        rejected: wire::Codec,
        active: &mut Capture,
        target: &CongestionSample,
    ) {
        if active.codec != rejected {
            return;
        }
        // Keep decoder rejection ahead of any performance-driven switch.
        active.tried_overload_switch = true;
        let session = self.session.clone();
        let candidates = session
            .ready()
            .expect("authenticated constructor")
            .video_fallback_codecs()
            .skip_while(|&codec| codec != rejected)
            .skip(1);
        if !self
            .try_video_codecs(active, target, candidates, "decoder_rejection")
            .await
        {
            tracing::info!(display_id = active.id, codec = ?rejected, "no compatible replacement video encoder");
        }
    }

    async fn switch_overloaded_encoder(&mut self, active: &mut Capture, target: &CongestionSample) {
        active.tried_overload_switch = true;
        let session = self.session.clone();
        let ready = session.ready().expect("authenticated constructor");
        let current = active.codec;
        let candidates = ready
            .video_codecs
            .iter()
            .copied()
            .filter(|&codec| codec != current && hardware_encoder_codec(codec));
        self.try_video_codecs(active, target, candidates, "encode")
            .await;
    }

    async fn try_video_codecs(
        &mut self,
        active: &mut Capture,
        target: &CongestionSample,
        candidates: impl Iterator<Item = wire::Codec>,
        reason: &'static str,
    ) -> bool {
        for codec in candidates {
            let kind = codec_kind(codec).expect("known video codec");
            if !self.resources.encoders.available().contains(&kind) {
                continue;
            }
            match self
                .create_encoder_for(
                    codec,
                    active.dimensions,
                    active
                        .congestion
                        .encoder_rate(codec, target.bitrate_bps, target.fps),
                    active.window_video.is_some(),
                    active.encoder.desktop_id().is_some(),
                )
                .await
            {
                Ok(encoder) => {
                    self.switch_video_codec(active, codec, encoder, reason);
                    return true;
                }
                Err(error) => {
                    tracing::info!(?codec, %error, reason, "could not create replacement video encoder");
                }
            }
        }
        false
    }

    async fn prefer_video_codec(
        &mut self,
        preferred: wire::Codec,
        capture: &mut Option<Capture>,
        concurrent: &mut [Capture],
    ) {
        let ready = self.session.ready().expect("authenticated constructor");
        let codec = match preferred {
            wire::Codec::Unspecified => ready.negotiated.codec,
            codec => Some(codec),
        };
        let Some(codec) = codec.filter(|&codec| {
            ready.video_codecs.contains(&codec)
                && self
                    .resources
                    .encoders
                    .available()
                    .contains(&codec_kind(codec).expect("known video codec"))
        }) else {
            tracing::info!(?preferred, "requested video codec is unavailable");
            return;
        };

        let allocation = DisplayRateAllocation::new(concurrent);
        let changing = capture
            .iter_mut()
            .chain(concurrent.iter_mut())
            .filter(|active| active.codec != codec)
            .collect::<Vec<_>>();
        // Prepare all replacement encoders before changing any active stream.
        let mut encoders = Vec::with_capacity(changing.len());
        for active in &changing {
            let rate = active.rate(allocation);
            match self
                .create_encoder_for(
                    codec,
                    active.dimensions,
                    active
                        .congestion
                        .encoder_rate(codec, rate.bitrate_bps, rate.fps),
                    active.window_video.is_some(),
                    active.encoder.desktop_id().is_some(),
                )
                .await
            {
                Ok(encoder) => encoders.push(encoder),
                Err(error) => {
                    tracing::info!(?codec, %error, "could not create requested video encoder");
                    return;
                }
            }
        }

        // New subscriptions inherit the latest session-wide preference.
        self.video_codec = Some(codec);
        self.display_codecs.clear();
        for (active, encoder) in changing.into_iter().zip(encoders) {
            self.switch_video_codec(active, codec, encoder, "viewer_request");
        }
        for active in capture.iter_mut().chain(concurrent) {
            active.tried_overload_switch = false;
        }
    }

    fn switch_video_codec(
        &mut self,
        active: &mut Capture,
        codec: wire::Codec,
        encoder: CaptureEncoder,
        reason: &'static str,
    ) {
        let previous = std::mem::replace(&mut active.codec, codec);
        active.encoder_rebuild = None;
        active.encoder = encoder;
        active.update_frame_demand();
        active.request_keyframe();
        if self.multi_display() {
            self.display_codecs.insert(active.id, codec);
        } else {
            self.video_codec = Some(codec);
        }
        tracing::info!(display_id = active.id, from = ?previous, to = ?codec, reason, "switched video encoder");
    }

    async fn video_output(&self, id: u64, outputs: &mut HashMap<u64, VideoOutput>) -> Result<()> {
        if let std::collections::hash_map::Entry::Vacant(entry) = outputs.entry(id) {
            let (sender, receiver) = self.session.open_channel(ChannelKind::Video).await?;
            entry.insert(VideoOutput {
                sender,
                _receiver: receiver,
                last_pts: -1,
                desktop_pacer: DesktopPacer::default(),
                measurement: self
                    .session
                    .video_timing()
                    .filter(|_| {
                        !self.displays.is_app_view(id) && !self.displays.is_window_match(id)
                    })
                    .map(|timing| StreamTiming::new(timing.origin)),
                is_virtual: self
                    .displays
                    .get(id)
                    .is_some_and(|display| display.is_virtual),
            });
        }
        Ok(())
    }

    #[cfg(feature = "workspace")]
    async fn install_capture(
        &mut self,
        id: u64,
        frames: kd_capture::FrameReceiver,
        dimensions: (u32, u32),
        outputs: &mut HashMap<u64, VideoOutput>,
        congestion: &CongestionController,
    ) -> Result<Capture> {
        let congestion = congestion.for_display(id, false);
        let (codec, encoder) = self
            .create_display_encoder(
                id,
                dimensions,
                &congestion,
                congestion.sample.bitrate_bps,
                None,
            )
            .await?;
        self.video_output(id, outputs).await?;
        Ok(Capture {
            id,
            codec,
            frames: VideoFrames::Local(frames),
            encoder,
            encoder_rebuild: None,
            encoder_retries: 0,
            congestion,
            dimensions,
            last_pts: -1,
            need_keyframe: true,
            ended: false,
            recovering_from_lock: false,
            workspace_input_id: 0,
            first: None,
            last_frame: None,
            bitrate_hint: 0,
            tried_overload_switch: false,
            source: None,
            direct_capture_fps: None,
            shared: None,
            _app_view: None,
            app_window_state: None,
            window_video: None,
            latency_references: None,
            worker: None,
        })
    }

    async fn report_input(
        &mut self,
        monitor: &mut super::health::InputMonitor,
        reported: &mut Option<wire::HostInputStatus>,
        granted: bool,
        report_lock: bool,
    ) -> Result<()> {
        if !self
            .session
            .ready()
            .expect("authenticated constructor")
            .session_health
        {
            return Ok(());
        }
        let issue = if granted {
            monitor.status(self.resources.input.borrow_mut().status())
        } else {
            wire::HostInputIssue::Ok
        };
        let status = wire::HostInputStatus {
            issue: issue as i32,
            macos_screen_locked: self.macos_screen_locked.filter(|_| report_lock),
        };
        if *reported != Some(status) {
            self.session
                .control_sender()
                .send(message(Payload::HostInputStatus(status)))
                .await?;
            *reported = Some(status);
        }
        Ok(())
    }

    async fn run_inner(
        &mut self,
        mut grants: Vec<Permission>,
        rtt: &mut watch::Receiver<Option<RttSample>>,
        mut second_screen: Option<&mut SecondScreenHost>,
    ) -> Result<()> {
        let ceiling = self
            .session
            .ready()
            .expect("authenticated")
            .requested_permissions
            .clone();
        let agent_session = grants.contains(&Permission::Agent);
        let mut lock_changes = self
            .features
            .as_ref()
            .and_then(super::features::Features::macos_screen_lock_changes);
        let mut next_lock_poll = Instant::now();
        self.macos_screen_locked = self.read_macos_screen_lock().await;
        let sender = self.session.control_sender();
        let multi_display = self.multi_display();
        let ready = self.session.ready().expect("authenticated");
        let game_mode_negotiated = ready.negotiated.game_mode;
        let decode_feedback = ready.negotiated.video_decode_feedback;
        let cast_rate = self
            .cast_video
            .as_ref()
            .filter(|_| {
                game_mode_negotiated
                    && matches!(
                        ready.peer_platform,
                        wire::Platform::Android | wire::Platform::Ios
                    )
            })
            .map(super::CastVideo::rate_request);
        let relative_mouse_negotiated = ready.negotiated.relative_mouse;
        let supports_video_codec_switch = ready.supports_video_codec_switch();
        let presence = collaboration::negotiated(&ready.negotiated);
        let windows_negotiated = ready
            .negotiated
            .features
            .contains(&wire::Feature::WindowsSessions);
        // What the controller is told where no login will be shown.
        let windows_status = if ready.tunnel_only() {
            super::windows_sessions::detached_status(ready.windows_session_hint.as_ref())
        } else {
            wire::WindowsSessionStatus {
                phase: wire::WindowsSessionPhase::Unavailable as i32,
                ..Default::default()
            }
        };
        let automatic_default = default_video_codec(ready.peer_platform, &ready.video_codecs);
        let initial_codec = ready.negotiated.codec;
        let mut automatic_codec = false;
        let mut automatic_followup = None;
        let mut virtual_status = self.virtual_display_status(&grants);
        let match_negotiated = self.match_window_negotiated();
        let multi_match = self.match_window_multi_display();
        let member = self.collaboration();
        let participant = member.peer().id();
        let mut match_slot = member.match_window_slot().subscribe();
        let app_view_negotiated = self.app_view_negotiated();
        let app_view_multi = self.app_view_multi();
        let app_view_notifications = app_view_negotiated && ready.negotiated.app_view_notifications;
        let app_view_input_details = app_view_negotiated && ready.negotiated.app_view_input_details;
        let app_view_caret = app_view_input_details
            || app_view_negotiated && ready.negotiated.app_view_single_display;
        let app_view_window_visibility =
            app_view_negotiated && ready.negotiated.app_view_window_visibility;
        let mut caret = AppCaretUpdates::default();
        #[cfg(all(target_os = "macos", feature = "files", feature = "clipboard"))]
        let mut file_drops = AppFileDrops::default();
        let mut details_tick = tokio::time::interval(Duration::from_millis(34));
        details_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
        let mut app_view_activity = AppViewNotifications::default();
        let mut app_view_slot = member.app_view_slot().reservation.subscribe();
        if app_view_negotiated {
            if !self.macos_locked() {
                self.refresh_display_inventory().await?;
            }
            if self.app_view_backend.is_some() {
                sender
                    .send(message(self.app_view_result_payload(wire::AppViewResult {
                        status: wire::AppViewStatus::Success as i32,
                        input_controls: true,
                        ..Default::default()
                    })))
                    .await?;
            }
        }
        if let Some(screen) = &second_screen {
            screen.publish().await?;
        }
        if windows_negotiated && self.windows_sessions.is_none() {
            // The controller waits for a state even then.
            sender
                .send(message(Payload::WindowsSessionStatus(windows_status)))
                .await?;
        }
        if has_display_access(&grants) && !agent_session && self.windows_ready() {
            sender
                .send(message(Payload::DisplayList(
                    self.display_list(&grants).await,
                )))
                .await?;
        }
        let (input_tx, mut input_rx) = mpsc::channel(16);
        let mut next_input = 0u64;
        let mut active_input = None;
        let mut cast_selected = false;
        let mut queued_input = None;
        let mut input_epoch = 0;
        let (presence_tx, mut presence_rx) = mpsc::channel::<collaboration::HostCall>(16);
        let mut presence_tasks = JoinSet::new();
        let mut input_method = input_method::InputMethod::new(
            self.session
                .ready()
                .expect("authenticated")
                .negotiated
                .features
                .contains(&wire::Feature::InputMethod),
        );
        let mut capture: Option<Capture> = None;
        let mut concurrent = Vec::<Capture>::new();
        let mut pending_app_video_ends = VecDeque::new();
        let mut next_frame = 0;
        let retain_capture = multi_display
            || cfg!(feature = "recording")
            || self
                .session
                .ready()
                .expect("authenticated constructor")
                .video_fallback_codecs()
                .nth(1)
                .is_some();
        let mut outputs = HashMap::<u64, VideoOutput>::new();
        let mut cursor: Option<(MessageSender, MessageReceiver)> = None;
        let mut shape_id = None;
        let mut cursor_visible = false;
        let mut cursor_feedback = self
            .session
            .ready()
            .expect("authenticated")
            .negotiated
            .features
            .contains(&wire::Feature::CursorFollow)
            .then(CursorFeedback::default);
        let mut congestion = CongestionController::default();
        if let Some(screen) = second_screen.as_deref() {
            congestion.set_second_screen_refresh(screen.refresh_hz());
        }
        let mut restored_video_after: Option<(u64, Instant)> = None;
        macro_rules! match_video {
            () => {
                MatchWindowVideo {
                    capture: &mut capture,
                    concurrent: &mut concurrent,
                    outputs: &mut outputs,
                    congestion: &congestion,
                    restored_video_after: &mut restored_video_after,
                }
            };
        }
        let started = Instant::now();
        let mut last_diagnostics = started;
        let mut last_tick = started;
        let mut tick_gap_max = Duration::ZERO;
        let mut tick = tokio::time::interval(CONGESTION_INTERVAL);
        let mut cursor_tick = tokio::time::interval(Duration::from_nanos(1_000_000_000 / 60));
        let mut layout_tick = tokio::time::interval(Duration::from_secs(1));
        #[cfg(feature = "workspace")]
        let mut geometry_tick = tokio::time::interval(Duration::from_millis(100));
        tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        cursor_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        layout_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        #[cfg(feature = "workspace")]
        geometry_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        let mut ended = self.session.ended();
        let mut commands_open = true;
        let mut input_monitor = super::health::InputMonitor::default();
        let mut reported_input = None;
        let mut consent_pending = false;
        let portable = self
            .features
            .as_ref()
            .is_some_and(super::features::Features::portable_elevation);
        let mut desktop_paused = false;
        let mut video_paused = false;
        let mut retry_display = None;
        let mut migration = self.session.migration_status();
        let mut video_generation = migration
            .as_ref()
            .map_or(0, |status| status.borrow().generation);
        let mut match_requests = VecDeque::new();
        let mut app_view_requests = VecDeque::new();
        let mut selection_after_match = None;
        let mut end_match_requested = false;
        let mut match_takeover_notice = None;
        #[cfg(feature = "workspace")]
        let mut workspace_after_match: Option<super::features::workspace::Call> = None;
        loop {
            if *ended.borrow() != SessionEnd::Open {
                return Ok(());
            }
            let report_lock = !agent_session
                && (grants.contains(&Permission::View) || grants.contains(&Permission::Input));
            if report_lock && Instant::now() >= next_lock_poll {
                next_lock_poll = Instant::now() + CONGESTION_INTERVAL;
                if self.poll_screen_lock(&mut capture, &mut concurrent).await {
                    queued_input = None;
                    input_monitor = super::health::InputMonitor::default();
                    self.report_input(
                        &mut input_monitor,
                        &mut reported_input,
                        self.windows_ready() && grants.contains(&Permission::Input),
                        report_lock,
                    )
                    .await?;
                }
            }
            let desktop_locked = self.macos_locked();
            let scoped_input = !self.app_views.is_empty()
                || self.app_view_operation.is_some()
                || self.matched_display.is_some()
                || self.match_window_operation.is_some()
                || capture.iter().chain(&concurrent).any(|active| {
                    self.displays
                        .get(active.id)
                        .is_some_and(|display| display.is_virtual)
                });
            let restoring_match = self
                .match_window_operation
                .as_ref()
                .is_some_and(|operation| operation.restoring);
            let matching = self.match_window_operation.is_some();
            let applying_match = matching && !restoring_match;
            let app_view_pending = self.app_view_operation.is_some();
            let display_operating = matching || app_view_pending;
            if !display_operating {
                if let Some((target, end)) = pending_app_video_ends.pop_front() {
                    self.begin_app_view_end(0, target, end, &mut match_video!());
                    continue;
                }
                if let Some(notice) = app_view_slot.borrow().takeover_for(participant)
                    && !self.app_views.is_empty()
                {
                    self.end_app_view(AppViewEnd::takeover(notice.participant()), match_video!());
                    continue;
                }
                if self.continue_ending_apps(&mut match_video!()) {
                    continue;
                }
                if let Some((request, requested)) = app_view_requests.pop_front() {
                    self.app_view_request(request, requested, &grants, match_video!())
                        .boxed_local()
                        .await?;
                    continue;
                }
            }
            if let Some(notice) = match_slot.borrow().takeover_for(participant) {
                match_takeover_notice = Some(notice);
                if !display_operating && self.matched_display.is_some() {
                    self.end_match_window(wire::VirtualDisplayStatus::Success);
                    continue;
                }
            }
            if !display_operating {
                if let Some(Some(by)) =
                    TakeoverNotice::next(&mut match_takeover_notice).now_or_never()
                {
                    self.notify_match_taken_over(by).await?;
                }
                if std::mem::take(&mut end_match_requested) && self.matched_display.is_some() {
                    self.restore_match_locally();
                    continue;
                }
                #[cfg(feature = "workspace")]
                if let Some(call) = workspace_after_match.take() {
                    if self.matched_display.is_some() {
                        self.end_match_window(wire::VirtualDisplayStatus::Success);
                        workspace_after_match = Some(call);
                    } else {
                        self.workspace_call(call, &grants, &mut capture).await?;
                        if self
                            .workspace
                            .as_ref()
                            .is_some_and(|workspace| workspace.active() || workspace.selecting())
                        {
                            concurrent.clear();
                        }
                    }
                    continue;
                }
                if let Some((request, canceling)) = match_requests.pop_front() {
                    self.match_window_request(request, canceling, &grants, match_video!())
                        .boxed_local()
                        .await?;
                    continue;
                }
            }
            let suspended = self
                .features
                .as_ref()
                .is_some_and(|features| features.input_suspended());
            if suspended && !consent_pending {
                let released = self.release_input();
                if let Err(error) = released {
                    if portable {
                        tracing::info!(%error, "could not release input before local consent");
                    } else {
                        self.desktop_error(error.into(), &mut capture, &mut outputs)
                            .await?;
                    }
                }
            }
            consent_pending = suspended;
            let input_granted = grants.contains(&Permission::Input) && !agent_session;
            #[cfg(target_os = "macos")]
            let system_sources = self.resources.input.borrow().uses_system_input_sources();
            #[cfg(not(target_os = "macos"))]
            let system_sources = false;
            let operating = self.collaboration().peer().can_inject();
            input_method
                .update_access(
                    system_sources,
                    input_granted,
                    suspended || !operating || desktop_locked && scoped_input,
                )
                .await;
            let preparing = self.elevation_preparing();
            if desktop_paused != preparing {
                tracing::info!(
                    paused = preparing,
                    "portable desktop capture state during administrator mode request"
                );
                desktop_paused = preparing;
            }
            let desktop_ready = self.windows_ready();
            let window_updates = if !display_operating && !desktop_locked {
                self.app_window_updates()
            } else {
                Vec::new()
            };
            let window_catalog_updates = if !display_operating && !desktop_locked {
                self.app_window_catalog_updates()
            } else {
                Vec::new()
            };
            let window_move_deadline = self.window_move_deadline();
            if !desktop_ready {
                concurrent.clear();
            }
            let app_ends = if display_operating {
                Vec::new()
            } else {
                self.app_view_exit_signals()
            };
            let agent_running = self.collaboration().agent_wait();
            #[cfg(feature = "workspace")]
            let workspace_event = workspace::HostWorkspace::next(&mut self.workspace);
            #[cfg(not(feature = "workspace"))]
            let workspace_event = std::future::pending::<()>();
            #[cfg(feature = "workspace")]
            let geometry_tick = async {
                geometry_tick.tick().await;
            };
            #[cfg(not(feature = "workspace"))]
            let geometry_tick = std::future::pending::<()>();
            let capture_frames = !desktop_paused
                && !video_paused
                && migration.as_ref().is_none_or(|status| {
                    let status = status.borrow();
                    status.generation == video_generation && status.connected
                });
            let restoration = self
                .matched_display
                .as_ref()
                .and_then(OwnedMatchWindow::restoration);
            tokio::select! {
                _ = screen_lock::changed(&mut lock_changes), if report_lock => {
                    next_lock_poll = Instant::now();
                }
                current = input_method.changed() => {
                    sender.send(message(Payload::InputSourceStatus(wire::InputSourceStatus { current }))).await?;
                }
                event = windows_sessions::next(&mut self.windows_sessions) => {
                    let epoch = self.windows_input_epoch();
                    self.windows_event(event, &grants, &mut capture, &mut outputs).await?;
                    if !self.windows_ready() || epoch != self.windows_input_epoch() {
                        concurrent.clear();
                        self.display_codecs.retain(|id, _| *id >= 1 << 40);
                        shape_id = None;
                        cursor_visible = false;
                        if let Some(feedback) = &mut cursor_feedback { *feedback = CursorFeedback::default(); }
                    }
                }
                _event = workspace_event, if !desktop_paused && !matching => {
                    #[cfg(feature = "workspace")]
                    self.workspace_event(_event, &mut capture, &mut outputs, &congestion).await?;
                }
                _ = geometry_tick, if !desktop_paused => {
                    #[cfg(feature = "workspace")]
                    if let Some(workspace) = &mut self.workspace {
                        workspace.poll_geometry();
                    }
                }
                _ = async {
                    if self.idle_timeout_minutes == 0 { std::future::pending::<()>().await; }
                    else { tokio::time::sleep_until(self.session.last_activity() + Duration::from_secs(u64::from(self.idle_timeout_minutes) * 60)).await; }
                } => {
                    if self.session.last_activity().elapsed() >= Duration::from_secs(u64::from(self.idle_timeout_minutes) * 60) {
                        self.session.close(CloseReason::IdleTimeout).await?;
                        return Ok(());
                    }
                }
                status = super::migration::next_status(&mut migration) => {
                    if status.generation != video_generation {
                        video_generation = status.generation;
                        congestion.reset_path();
                        outputs.clear();
                        for active in capture.iter_mut().chain(&mut concurrent) {
                            active.congestion.reset_path();
                            self.video_output(active.id, &mut outputs).await?;
                            active.request_keyframe();
                        }
                    }
                }
                (request_id, cancelled, effect) = Self::next_match_window(&mut self.match_window_operation), if matching => {
                    self.finish_match_window(request_id, cancelled, effect, &grants, match_video!()).boxed_local().await?;
                }
                (request_id, cancelled, effect) = Self::next_app_view(&mut self.app_view_operation), if app_view_pending => {
                    let opening = match &effect {
                        app_view::AppViewEffect::Started(Ok(view), ..) => Some(view.id),
                        _ => None,
                    };
                    self.finish_app_view(request_id, cancelled, effect, &grants, match_video!()).boxed_local().await?;
                    if opening.is_some_and(|id| self.app_views.get(&id).is_some_and(|view| view.display.is_some())) {
                        selection_after_match = None;
                    }
                }
                _ = Self::next_app_window_update(window_updates) => {
                    self.refresh_app_windows(&grants, &mut match_video!()).await?;
                }
                _ = Self::next_app_window_update(window_catalog_updates) => {
                    self.publish_app_window_catalogs(&grants).await?;
                }
                _ = async move {
                    match window_move_deadline {
                        Some(deadline) => tokio::time::sleep_until(deadline).await,
                        None => std::future::pending().await,
                    }
                } => {
                    self.observe_window_move(true);
                }
                (target, end) = Self::next_app_view_exit(app_ends) => {
                    self.begin_app_view_end(0, target, end, &mut match_video!());
                }
                _ = app_view_slot.changed(), if app_view_negotiated => {
                    if desktop_ready && !desktop_paused && !agent_session && has_display_access(&grants)
                        && self.reported_app_view_status.get() != self.app_view_availability(&grants).await {
                        sender.send(message(Payload::DisplayList(self.display_list(&grants).await))).await?;
                    }
                }
                _ = async move {
                    if let Some(mut restoration) = restoration {
                        let _ = restoration.wait_for(|&done| done).await;
                    } else {
                        std::future::pending().await
                    }
                }, if !matching => {
                    self.restore_match_locally();
                }
                configuration = SecondScreenHost::next(&mut second_screen) => {
                    let configuration = configuration?;
                    let selected = capture.take().map(|active| active.id);
                    self.resources.capturer.stop()?;
                    self.release_input()?;
                    queued_input = None;
                    if let Some(screen) = second_screen.as_mut() {
                        screen.configure(configuration).await?;
                        if congestion.second_screen_fps != Some(screen.refresh_hz()) {
                            congestion.set_second_screen_refresh(screen.refresh_hz());
                        }
                    }
                    if self.refresh_display_inventory().await? {
                        sender.send(message(Payload::DisplayList(self.display_list(&grants).await))).await?;
                    }
                    if let Some(id) = selected.filter(|id| self.displays.get(*id).is_some())
                        && grants.contains(&Permission::View) {
                        match self.select_display(id, &mut outputs, &congestion).await {
                            Ok(next) => capture = Some(next),
                            Err(Error::Capture(error)) => {
                                tracing::debug!(%error, display_id = id, "waiting for resized display capture");
                                retry_display = Some(id);
                            }
                            Err(error) => return Err(error),
                        }
                    }
                }
                _ = match_slot.changed(), if match_negotiated => {
                    if desktop_ready && !desktop_paused && !agent_session && has_display_access(&grants)
                        && self.reported_match_window_status.get() != self.match_window_availability(&grants).await {
                        sender.send(message(Payload::DisplayList(self.display_list(&grants).await))).await?;
                    }
                }
                by = TakeoverNotice::next(&mut match_takeover_notice), if !matching && match_takeover_notice.is_some() => {
                    if let Some(by) = by { self.notify_match_taken_over(by).await?; }
                }
                control = async {
                    if !display_operating && !desktop_locked && let Some(payload) = selection_after_match.take() {
                        Ok(message(payload))
                    } else {
                        self.session.recv_control().await
                    }
                } => {
                    let control = match control { Ok(control) => control, Err(_) if self.session.end() != SessionEnd::Open => return Ok(()), Err(error) => return Err(error) };
                    match control.payload {
                        None => {},
                        Some(Payload::Close(_)) => return Ok(()),
                        Some(Payload::Pong(_)) => {},
                        Some(Payload::SelectDisplay(select)) if self.cast_video.is_some() => {
                            if self.displays.get(select.display_id).is_none() || !grants.contains(&Permission::View) {
                                return Err(Error::PermissionDenied);
                            }
                            if !cast_selected {
                                cast_selected = true;
                                let session = self.session.clone();
                                let video = self.cast_video.as_ref().expect("cast video").clone();
                                self.input_readers.spawn(async move {
                                    if video.serve(&session).await.is_err() && session.end() == SessionEnd::Open {
                                        let _ = session.close(CloseReason::InternalError).await;
                                    }
                                });
                            }
                        }
                        Some(Payload::SelectDisplay(select)) => {
                            if !grants.contains(&Permission::View) || agent_session { return Err(Error::PermissionDenied); }
                            if applying_match || (!multi_match && (matching || self.matched_display.is_some())) { continue; }
                            if display_operating || desktop_locked {
                                selection_after_match = Some(Payload::SelectDisplay(select));
                                continue;
                            }
                            if !desktop_ready || self.windows_sessions.is_some() && self.displays.get(select.display_id).is_none() { continue; }
                            if self.elevation_preparing() && self.displays.get(select.display_id).is_some() {
                                retry_display = Some(select.display_id);
                                continue;
                            }
                            retry_display = None;
                            self.record_match_selection(&[select.display_id]);
                            if multi_display && !portable {
                                if self.keep_app_video_on_match_selection(&[select.display_id], &grants, &match_video!()).await? {
                                    continue;
                                }
                                #[cfg(feature = "workspace")]
                                if self.workspace.is_some() {
                                    self.leave_workspace(&mut capture, None).await?;
                                }
                                if capture.take().is_some() { self.resources.capturer.stop()?; }
                                self.subscribe_displays(&[select.display_id], &mut concurrent, &mut outputs, &congestion).await?;
                                continue;
                            }
                            // The display may have disappeared since the viewer saw the inventory.
                            let Some(display) = self.displays.get(select.display_id) else { continue; };
                            let is_virtual = display.is_virtual;
                            concurrent.clear();
                            #[cfg(feature = "workspace")]
                            if self.displays.is_app_view(select.display_id) {
                                self.leave_workspace(&mut capture, None).await?;
                            } else if let Some(workspace) = &self.workspace {
                                if workspace.active() || workspace.selecting() {
                                    self.leave_workspace(&mut capture, Some(select.display_id)).await?;
                                } else {
                                    self.start_workspace_display(select.display_id, capture.as_ref());
                                }
                                continue;
                            }
                            match self.select_display(select.display_id, &mut outputs, &congestion).await {
                                Ok(next) => capture = Some(next),
                                Err(Error::Capture(error)) if portable || is_virtual => {
                                    tracing::info!(%error, "display capture unavailable; retrying");
                                    capture = None;
                                    retry_display = Some(select.display_id);
                                }
                                Err(error) => self.desktop_error(error, &mut capture, &mut outputs).await?,
                            }
                        }
                        Some(Payload::SubscribeDisplays(wire::SubscribeDisplays {
                            display_ids, app_view_windows: Some(update),
                        })) if self.session.ready().expect("authenticated").negotiated.app_view_window_subscription => {
                            if !grants.contains(&Permission::View) || agent_session { return Err(Error::PermissionDenied); }
                            if !display_ids.is_empty() || update.window_ids.len() > 256 {
                                return Err(Error::Protocol("invalid app window subscription"));
                            }
                            if desktop_ready && !desktop_paused {
                                self.update_app_window_subscription(update, &grants, match_video!()).await?;
                            }
                        }
                        Some(Payload::SubscribeDisplays(mut request)) if multi_display => {
                            if !grants.contains(&Permission::View) || agent_session { return Err(Error::PermissionDenied); }
                            if applying_match || (!multi_match && (matching || self.matched_display.is_some())) { continue; }
                            request.display_ids.retain(|&id| !self.app_window_excluded(id));
                            if !super::media::valid_display_subscription(&request.display_ids, |id| self.displays.is_app_view_window(id))
                                || self.session.ready().expect("authenticated").recording_required && request.display_ids.len() > 1 {
                                return Err(Error::Protocol("invalid display subscription"));
                            }
                            if display_operating || desktop_locked {
                                selection_after_match = Some(Payload::SubscribeDisplays(request));
                                continue;
                            }
                            if !desktop_ready || desktop_paused {
                                for id in request.display_ids {
                                    self.display_failure(id, wire::DisplayStreamStatus::Unavailable).await?;
                                }
                                continue;
                            }
                            retry_display = None;
                            if self.keep_app_video_on_match_selection(&request.display_ids, &grants, &match_video!()).await? {
                                continue;
                            }
                            self.record_match_selection(&request.display_ids);
                            #[cfg(feature = "workspace")]
                            if self.workspace.is_some() {
                                self.leave_workspace(&mut capture, None).await?;
                            }
                            if capture.take().is_some() { self.resources.capturer.stop()?; }
                            self.subscribe_displays(&request.display_ids, &mut concurrent, &mut outputs, &congestion).await?;
                        }
                        Some(Payload::AddVirtualDisplay(request)) if self.virtual_display_negotiated() => {
                            if request.request_id == 0 { return Err(Error::Protocol("invalid virtual display request ID")); }
                            self.add_virtual_display(request, &grants).await?;
                        }
                        Some(Payload::RemoveVirtualDisplay(request)) if self.virtual_display_negotiated() => {
                            if request.request_id == 0 || request.display_id == 0 { return Err(Error::Protocol("invalid virtual display removal")); }
                            if self.collaboration().peer().shared_action().is_err() {
                                self.send_virtual_display_result(request.request_id, Err(self.control_required_status())).await?;
                                continue;
                            }
                            let removed = self.remove_virtual_display(request.display_id, &mut capture, &mut concurrent, &mut outputs).await;
                            if removed {
                                self.collaboration().peer().announce(wire::SharedAction::VirtualDisplay);
                                sender.send(message(Payload::DisplayList(self.display_list(&grants).await))).await?;
                            }
                            self.send_virtual_display_result(request.request_id, removed.then_some(request.display_id).ok_or(wire::VirtualDisplayStatus::NotFound)).await?;
                        }
                        Some(Payload::MatchWindowRequest(request)) => {
                            self.receive_match_window_request(&request)?;
                            if match_requests.len() >= 16 { return Err(Error::Protocol("too many pending window match requests")); }
                            let canceling = request.action() == wire::MatchWindowAction::End
                                && self.cancel_match_operation(wire::VirtualDisplayStatus::NotFound);
                            selection_after_match = None;
                            match_requests.push_back((request, canceling));
                        }
                        Some(payload @ (Payload::AppViewRequest(_) | Payload::AppViewMultiRequest(_)))
                            if app_view_negotiated && (matches!(payload, Payload::AppViewMultiRequest(_)) == app_view_multi) => {
                            let (Payload::AppViewRequest(request) | Payload::AppViewMultiRequest(request)) = payload else { unreachable!() };
                            if crate::core::is_app_view_input(&request) {
                                self.app_view_input_request(request, &grants).await?;
                                continue;
                            }
                            if request.request_id == 0 { return Err(Error::Protocol("invalid app view request ID")); }
                            self.app_view_input.borrow_mut().enable_notices(request.input_controls);
                            if app_view_requests.len() >= 16 { return Err(Error::Protocol("too many pending app view requests")); }
                            app_view_requests.push_back((request, Instant::now()));
                        }
                        Some(Payload::AppViewWindowVisibility(update)) => {
                            let negotiated = self.session.ready().expect("authenticated").negotiated.app_view_window_presence;
                            let presence = window_video::presence_from_report(&update, negotiated);
                            if app_view_window_visibility && grants.contains(&Permission::View) && self.update_app_window_presence(&update, presence)
                                && let Some(active) = concurrent.iter_mut().find(|active| active.id == update.stream_id)
                                && let Some(window) = &mut active.window_video
                            {
                                if window.set_presence(self.app_window_presence(update.stream_id)) {
                                    active.request_keyframe();
                                }
                                displays::apply_display_rates(&mut concurrent);
                            }
                        }
                        Some(Payload::AppViewFiles(selection)) if app_view_input_details => {
                            #[cfg(all(target_os = "macos", feature = "files", feature = "clipboard"))]
                            self.app_file_request(&mut file_drops, selection, !desktop_locked && desktop_ready && !suspended).await?;
                            #[cfg(not(all(target_os = "macos", feature = "files", feature = "clipboard")))]
                            let _ = selection;
                        }
                        Some(Payload::AppViewCaret(_)) if !app_view_caret => {}
                        Some(Payload::AppViewFiles(_)) if !app_view_input_details => {}
                        Some(Payload::SelectWindowsSession(request)) => self.select_windows_session(request, &grants).await?,
                        Some(Payload::KeyframeRequest(request)) => {
                            if let Some(video) = &self.cast_video
                                && self.displays.get(request.display_id).is_some()
                            {
                                video.request_keyframe();
                            }
                            if let Some(active) = capture.iter_mut().chain(&mut concurrent).find(|capture| capture.id == request.display_id) {
                                active.request_keyframe();
                            }
                        }
                        // Capture and encoders stay ready, so that the picture is back at once.
                        Some(Payload::PauseVideo(request)) => {
                            video_paused = request.paused;
                            if !video_paused {
                                for active in capture.iter_mut().chain(&mut concurrent) {
                                    active.request_keyframe();
                                }
                            }
                        }
                        Some(Payload::QualityRequest(request)) => {
                            if !grants.contains(&Permission::View) || agent_session { return Err(Error::PermissionDenied); }
                            congestion.quality(&request, game_mode_negotiated)?;
                            if let Some(rate) = &cast_rate {
                                rate.store(congestion.sample().fps, std::sync::atomic::Ordering::Relaxed);
                            }
                            for active in capture.iter_mut().chain(&mut concurrent) {
                                active.congestion.copy_quality(&congestion);
                            }
                            if let Some(active) = &mut capture {
                                active.set_rate(&active.rate(DisplayRateAllocation::default()));
                            }
                            displays::apply_display_rates(&mut concurrent);
                            for active in capture.iter_mut().chain(&mut concurrent) {
                                self.update_direct_capture_rate(active);
                            }
                        }
                        Some(Payload::VideoFeedback(feedback)) => {
                            if grants.contains(&Permission::View) && !agent_session {
                                if let Some(rate) = &cast_rate
                                    && decode_feedback
                                    && self.displays.get(feedback.display_id).is_some()
                                    && congestion.observe_decode_feedback(feedback.decode_delay_us)
                                {
                                    rate.store(congestion.sample().fps, std::sync::atomic::Ordering::Relaxed);
                                }
                                if let Some(preferred) = feedback.preferred_codec && supports_video_codec_switch {
                                    if let Ok(preferred) = wire::Codec::try_from(preferred) {
                                        if preferred == wire::Codec::Unspecified {
                                            automatic_codec = true;
                                            // Auto can need a second request to restore the default
                                            // after a manual choice in the authenticated Hello.
                                            automatic_followup = automatic_default.filter(|&codec| Some(codec) != initial_codec);
                                        } else {
                                            automatic_codec = automatic_followup.take() == Some(preferred);
                                        }
                                        self.prefer_video_codec(preferred, &mut capture, &mut concurrent).await;
                                    }
                                    continue;
                                }
                                let allocation = DisplayRateAllocation::new(&concurrent);
                                if let Some(active) = capture.iter_mut().chain(&mut concurrent).find(|capture| {
                                    capture.id == feedback.display_id || !multi_display && !supports_video_codec_switch
                                }) {
                                    let target = active.rate(allocation);
                                    if let Some(rejected) = feedback.rejected_codec.and_then(|codec| wire::Codec::try_from(codec).ok()) {
                                        self.fallback_video_codec(rejected, active, &target).await;
                                    } else if active.id == feedback.display_id {
                                        active.bitrate_hint = feedback.suggested_bitrate_bps;
                                        if decode_feedback && active.congestion.observe_decode_feedback(feedback.decode_delay_us) {
                                            active.set_rate(&active.rate(allocation));
                                            self.update_direct_capture_rate(active);
                                        }
                                    }
                                }
                            }
                        }
                        _ => return Err(Error::Protocol("unexpected host control message")),
                    }
                }
                accepted = self.session.accept_channel() => {
                    let (kind, _sender, mut receiver) = match accepted { Ok(channel) => channel, Err(_) if self.session.end() != SessionEnd::Open => return Ok(()), Err(error) => return Err(error) };
                    if kind == ChannelKind::Presence {
                        while presence_tasks.try_join_next().is_some() {}
                        if presence && presence_tasks.is_empty() {
                            let peer = self.collaboration().peer();
                            let commands = presence_tx.clone();
                            presence_tasks.spawn(async move {
                                if let Err(error) = collaboration::serve(peer, _sender, receiver, commands).await {
                                    tracing::debug!(%error, "host presence channel stopped");
                                }
                            });
                        }
                        continue;
                    }
                    if kind != ChannelKind::Input && let Some(features) = &self.features {
                        let _ = features.accept((kind, _sender, receiver));
                        continue;
                    }
                    if kind != ChannelKind::Input
                        && self.session.ready().expect("authenticated constructor").negotiated.channels.iter().any(|channel| *channel as u32 == kind as u32)
                        && let Some(channels) = &self.feature_channels {
                        let _ = channels.try_send((kind, _sender, receiver));
                        continue;
                    }
                    if kind != ChannelKind::Input
                        || !self.session.ready().expect("authenticated constructor").negotiated.channels.contains(&wire::ChannelKind::Input) {
                        return Err(Error::Protocol("unexpected host feature channel"));
                    }
                    while self.input_readers.try_join_next().is_some() {}
                    if self.input_readers.len() >= 16 { continue; }
                    next_input += 1;
                    let channel = next_input;
                    let incoming = input_tx.clone();
                    self.input_readers.spawn(async move {
                        let _keepalive = _sender;
                        loop {
                            let message = receiver.recv().await;
                            let received_at = Instant::now();
                            if matches!(message,Err(Error::EmptyChannel)) { let _ = _keepalive.finish().await; return; }
                            let failed = message.is_err();
                            if incoming.send((channel, received_at, message)).await.is_err() || failed { return; }
                        }
                    });
                }
                Some((command, reply)) = presence_rx.recv(), if presence => {
                    let _ = reply.send(self.collaboration().command(command));
                }
                Some((channel,received_at,input)) = async {
                    if queued_input.is_some() {
                        if let Some(mut running) = agent_running { let _ = running.changed().await; }
                        queued_input.take()
                    } else {
                        input_rx.recv().await
                    }
                } => {
                    if input.is_ok() {
                        match active_input {Some(active) if active != channel => return Err(Error::Protocol("multiple input streams")),None => active_input=Some(channel),_=>{}}
                    }
                    match input {
                        Ok(input) if input.payload.is_none() && self.session.migration_status().is_some() => {
                            sender.send_wait(message(Payload::Pong(wire::Pong { timestamp_us: super::INPUT_BARRIER }))).await?;
                        }
                        Ok(wire::SessionMessage { payload: Some(Payload::WindowsSessionEpoch(value)) }) if self.windows_input_epoch().is_some() => {
                            input_epoch = value.epoch;
                        }
                        Ok(wire::SessionMessage { payload: Some(Payload::SetInputMethodMode(mode)) }) => {
                            if input_granted { input_method.set_mode(mode); }
                        }
                        Ok(wire::SessionMessage { payload: Some(Payload::SwitchInputSource(_)) }) => {
                            if input_granted && !suspended && !(desktop_locked && scoped_input) && self.collaboration().peer().can_inject() { input_method.switch().await; }
                        }
                        Ok(wire::SessionMessage { payload: Some(Payload::AppViewRequest(request)) }) if app_view_negotiated => {
                            self.app_view_input_request(request, &grants).await?;
                        }
                        Ok(_) if matching || !desktop_ready || self.windows_input_epoch().is_some_and(|epoch| epoch != input_epoch) => {}
                        Ok(_) if self.features.as_ref().is_some_and(|features| features.input_suspended()) => {}
                        Ok(_) if desktop_locked && scoped_input => {}
                        Ok(input) if input_granted => {
                            if matches!(input.payload, Some(Payload::PenEvent(_))) && self.pen.borrow().is_none() {
                                continue;
                            }
                            if matches!(input.payload, Some(Payload::RelativeMouseMove(_) | Payload::PositionlessInput(_)))
                                && (!relative_mouse_negotiated || !game_mode_negotiated || scoped_input) {
                                continue;
                            }
                            if is_takeover_press(&input) {
                                if scoped_input && self.read_macos_screen_lock().await == Some(true) {
                                    next_lock_poll = Instant::now();
                                    continue;
                                }
                                if self.collaboration().agent_wait().is_some() {
                                    queued_input = Some((channel, received_at, Ok(input)));
                                    continue;
                                }
                            }
                            let text = matches!(&input.payload, Some(Payload::TextInput(_)));
                            let Some(result) = self.collaborative_input(input, cursor_feedback.as_mut(), grants.contains(&Permission::View), received_at) else { continue; };
                            if app_view_caret && text && result.is_ok() {
                                caret.text_injected();
                            }
                            self.send_app_view_notices().await?;
                            input_monitor.injected(result.is_ok());
                            match result {
                                Err(error @ Error::Protocol(_)) => return Err(error),
                                Err(error) => tracing::warn!(%error, "input event dropped"),
                                Ok(()) => {},
                            }
                            self.report_input(&mut input_monitor, &mut reported_input, true, report_lock).await?;
                        },
                        Ok(_) => {
                            let _ = self.session.events.send(SessionEvent::InputRejected);
                        },
                        Err(_) if self.session.end() != SessionEnd::Open => return Ok(()),
                        Err(error) => return Err(error),
                    }
                }
                command = self.commands.recv(), if commands_open => {
                    match command {
                        Some(HostCommand::IdleTimeout(minutes)) => self.idle_timeout_minutes = minutes,
                        Some(HostCommand::RemoveVirtualDisplay(id)) => {
                            if self.remove_virtual_display(id, &mut capture, &mut concurrent, &mut outputs).await {
                                sender.send(message(Payload::DisplayList(self.display_list(&grants).await))).await?;
                            }
                        }
                        Some(HostCommand::EndMatchWindow) => {
                            end_match_requested = !self.cancel_match_operation(wire::VirtualDisplayStatus::Success);
                        }
                        Some(HostCommand::EndAppView) => {
                            self.end_app_view(AppViewEnd::new(wire::AppViewEndReason::HostEnded), match_video!());
                        }
                        #[cfg(feature = "workspace")]
                        Some(HostCommand::Workspace(call)) => {
                            if matches!(call.action, wire::workspace_request::Action::SelectWindow(_))
                                && (matching || self.matched_display.is_some()) {
                                if workspace_after_match.is_some() {
                                    let _ = call.reply.send(wire::WorkspaceStatus::Busy.into());
                                } else {
                                    workspace_after_match = Some(call);
                                }
                                continue;
                            }
                            self.workspace_call(call, &grants, &mut capture).await?;
                            if self.workspace.as_ref().is_some_and(|workspace| workspace.active() || workspace.selecting()) {
                                concurrent.clear();
                            }
                        }
                        #[cfg(feature = "recording")]
                        Some(HostCommand::Recording(file)) => {
                            self.recording.finish()?;
                            if let Some(file) = file {
                                self.recording.set_initial(*file);
                                if let Some(active) = capture.as_mut().or(concurrent.first_mut()) { active.request_keyframe(); }
                            }
                        }
                        Some(HostCommand::Close(reason)) => { self.session.close(reason).await?; return Ok(()); }
                        Some(HostCommand::DisconnectBy(name)) => { self.session.disconnect_by(name).await?; return Ok(()); }
                        Some(HostCommand::Permissions(updated)) => {
                            if updated.iter().any(|value| !ceiling.contains(value)) { return Err(Error::PermissionDenied); }
                            if !updated.contains(&Permission::View) {
                                self.stop_app_view_activity();
                            }
                            if updated.iter().any(|p| matches!(p, Permission::View | Permission::Input | Permission::Annotation))
                                && let Some(factory) = self.deferred_resources.take() {
                                let resources = factory()?;
                                self.resources.capturer = resources.capturer;
                                self.resources.cursor = resources.cursor;
                                *self.resources.input.borrow_mut() = resources.input;
                                self.resources.encoders = resources.encoders.into();
                                self.resources.rebuild_input = resources.rebuild_input;
                                self.displays = DisplayMap::from_capturer_async(self.resources.capturer.as_ref()).await?;
                                self.refresh_collaboration_displays();
                                if let Some(features) = &self.features { features.annotation_displays(&self.displays); }
                            }
                            if let Some(features) = &self.features { features.annotation_permission(&updated); }
                            if desktop_ready && updated.contains(&Permission::Input) && !grants.contains(&Permission::Input) {
                                *self.resources.input.borrow_mut() = (self.resources.rebuild_input)(self.displays.input_geometries())?;
                            }
                            if desktop_ready && grants.contains(&Permission::Input) && !updated.contains(&Permission::Input) {
                                self.release_input()?;
                                if let Some(feedback) = &mut cursor_feedback { feedback.refresh(); }
                            }
                            if grants.contains(&Permission::View) != updated.contains(&Permission::View)
                                && let Some(feedback) = &mut cursor_feedback {
                                *feedback = CursorFeedback::default();
                                shape_id = None;
                            }
                            #[cfg(feature = "workspace")]
                            self.workspace_grants_changed(&grants, &updated, &mut capture).await?;
                            let next_status = self.virtual_display_status(&updated);
                            let next_match_status = self.match_window_availability(&updated).await;
                            let next_app_view = self.app_view_availability(&updated).await;
                            if matches!(next_app_view.status, wire::AppViewStatus::ViewDenied | wire::AppViewStatus::InputDenied) {
                                self.end_app_view(AppViewEnd::failed(next_app_view.status), match_video!());
                            }
                            if !matches!(next_match_status.status, wire::VirtualDisplayStatus::Success | wire::VirtualDisplayStatus::Occupied) {
                                self.end_match_window(next_match_status.status);
                            }
                            let removed = if let Some(id) = self.remote_display.as_ref().map(|display| display.id)
                                && next_status != wire::VirtualDisplayStatus::Success {
                                self.remove_virtual_display(id, &mut capture, &mut concurrent, &mut outputs).await
                            } else { false };
                            if desktop_ready && !agent_session && (removed || has_display_access(&updated) && (!has_display_access(&grants) || next_status != virtual_status || next_match_status != self.reported_match_window_status.get() || next_app_view != self.reported_app_view_status.get())) {
                                sender.send(message(Payload::DisplayList(self.display_list(&updated).await))).await?;
                            }
                            virtual_status = next_status;
                            if desktop_ready && !updated.contains(&Permission::View) {
                                #[cfg(feature = "workspace")]
                                let owner_capture = self.workspace.as_ref().is_none_or(workspace::HostWorkspace::uses_session_capture);
                                #[cfg(not(feature = "workspace"))]
                                let owner_capture = true;
                                if owner_capture { self.resources.capturer.stop()?; }
                                capture = None;
                                concurrent.clear();
                            }
                            self.collaboration().permissions(updated.contains(&Permission::View), updated.contains(&Permission::Input));
                            self.collaboration().chat_permission(updated.contains(&Permission::Chat));
                            grants = updated;
                            self.session.update_permissions(grants.clone());
                            sender.send_wait(message(Payload::Permissions(wire::Permissions { granted_permissions: grants.iter().map(|value| *value as i32).collect() }))).await?;
                            let _ = self.session.events.send(SessionEvent::Permissions(self.session.permissions()));
                        }
                        None => commands_open = false,
                    }
                }
                (display_id, event) = displays::next_video(&mut capture, &mut concurrent, &outputs, next_frame, &self.session.timings().encode, capture_frames) => {
                    let index = concurrent.iter().position(|active| active.id == display_id);
                    let is_match = self.matched_display.as_ref().is_some_and(|active| active.display.display_id == display_id);
                    let owned_app = self.app_views.values().find(|view| view.display.as_ref().is_some_and(|display| display.id == display_id)).map(|view| (view.id, view.lease.restoring()));
                    if matches!(event, VideoEvent::AppViewCaptureDelayed) {
                        let active = concurrent.iter_mut().find(|active| active.id == display_id).expect("window capture");
                        active.app_window_state = Some(AppWindowCaptureState::Delayed);
                        self.display_failure(display_id, wire::DisplayStreamStatus::CaptureFailed).await?;
                        continue;
                    }
                    if matches!(event, VideoEvent::Captured(None)) {
                        let active = capture.iter_mut().chain(&mut concurrent).find(|active| active.id == display_id).expect("active capture");
                        if active.recovering_from_lock || desktop_locked || self.read_macos_screen_lock().await == Some(true) {
                            tracing::debug!(display_id, "capture waiting for macOS screen unlock or restart");
                            active.interrupt_for_lock();
                            next_lock_poll = Instant::now();
                            continue;
                        }
                        if matching {
                            active.ended = true;
                            continue;
                        }
                        if is_match {
                            self.end_match_window(wire::VirtualDisplayStatus::CreationFailed);
                            continue;
                        }
                        let is_virtual = self.displays.get(display_id).is_some_and(|display| display.is_virtual);
                        if self.displays.is_app_view(display_id) {
                            active.ended = true;
                            if let Some((target, restoring)) = owned_app && !app_view_pending {
                                let end = if restoring {
                                    AppViewEnd::new(wire::AppViewEndReason::HostEnded)
                                } else {
                                    let status = active._app_view.as_ref().and_then(|stream| stream.error())
                                        .map_or(wire::AppViewStatus::CaptureFailed, |error| app_view::capture_failure_status(&error));
                                    AppViewEnd::failed(status)
                                };
                                self.begin_app_view_end(0, target, end, &mut match_video!());
                            } else if !matches!(active.app_window_state, Some(AppWindowCaptureState::Delayed))
                                && (!self.displays.is_app_view_window(display_id) || self.window_for_stream(display_id).is_some())
                            {
                                self.display_failure(display_id, wire::DisplayStreamStatus::CaptureFailed).await?;
                            }
                            continue;
                        }
                        if let Some(index) = index {
                            if is_virtual || concurrent[index].shared.as_ref().is_some_and(|stream| stream.retired()) {
                                // A resize or removal can end capture before the layout is refreshed.
                                concurrent[index].ended = true;
                            } else {
                                concurrent.remove(index);
                                self.display_failure(display_id, wire::DisplayStreamStatus::CaptureFailed).await?;
                            }
                            continue;
                        }
                        #[cfg(feature = "workspace")]
                        if self.workspace.as_ref().is_some_and(|workspace| workspace.active()) {
                            self.workspace_capture_ended(&mut capture, grants.contains(&Permission::Input)).await?;
                            continue;
                        }
                        if self.windows_sessions.is_some() {
                            self.windows_capture_failed(&mut capture, &mut outputs).await?;
                            continue;
                        }
                        if portable || is_virtual || capture.as_ref().is_some_and(|active| active.shared.is_some()) {
                            retry_display = capture.take().map(|active| active.id);
                            if is_virtual && let Err(error) = self.resources.capturer.stop() {
                                tracing::debug!(%error, display_id, "could not stop ended virtual display capture");
                            }
                            tracing::info!(display_id, "display capture ended; retrying");
                            continue;
                        }
                        return Err(Error::Protocol("capture stream ended"));
                    }
                    #[cfg(windows)]
                    if !self.native_video_failed
                        && matches!(event, VideoEvent::Encoded(_))
                        && capture.iter().chain(&concurrent).any(|active| active.id == display_id && active.encoder.native_rejected)
                    {
                        self.native_video_failed = true;
                        for active in capture.iter_mut().chain(&mut concurrent) {
                            active.encoder.disable_native();
                            active.update_frame_demand();
                        }
                    }
                    let encoded = match event {
                        VideoEvent::AppViewCaptureDelayed => unreachable!("handled capture delay"),
                        VideoEvent::Captured(None) => unreachable!("handled capture end"),
                        VideoEvent::Captured(Some((frame, refresh))) => {
                            let timestamp = frame.timestamp();
                            let dimensions = frame.dimensions();
                            if restoring_match && self.displays.get(display_id).is_some_and(|display| !display.is_virtual) {
                                continue;
                            }
                            if restored_video_after.is_some_and(|(id, after)| id == display_id && timestamp < after) {
                                continue;
                            }
                            #[cfg(feature = "workspace")]
                            if index.is_none() && let Some(frame) = frame.local() {
                                self.workspace_frame(frame).await?;
                            }
                            let allocation = DisplayRateAllocation::new(&concurrent);
                            let active = match index {
                                Some(index) => {
                                    next_frame = index + 1;
                                    &mut concurrent[index]
                                }
                                None => capture.as_mut().expect("active capture branch"),
                            };
                            active.app_window_state.take();
                            if std::mem::take(&mut active.recovering_from_lock) {
                                tracing::info!(display_id, "capture resumed after macOS screen unlock");
                            }
                            if matching && dimensions != active.dimensions {
                                // Wait for the new layout before changing the advertised video geometry.
                                continue;
                            }
                            if retain_capture || active.shared.is_some() || owned_app.is_some() {
                                active.last_frame = Some(frame.clone());
                            }
                            let output = outputs.get_mut(&display_id).expect("active video output");
                            let pts = timestamp.saturating_duration_since(started).as_micros().min(i64::MAX as u128) as i64;
                            let target = active.rate(allocation);
                            let paced = active.window_video.is_none()
                                && !output.desktop_pacer.admit(
                                    pts,
                                    target.fps,
                                    active.need_keyframe || dimensions != active.dimensions,
                                );
                            let measurement = output.measurement.as_mut().and_then(|measurement| {
                                measurement.capture(active.frames.take_timing(&frame), timestamp, paced)
                            });
                            if paced { continue; }
                            if output.sender.queue_depth() >= 3 || (active.need_keyframe && output.sender.queue_depth() > 1) {
                                active.record_drop(&mut congestion); active.need_keyframe = true; continue;
                            }
                            let pts = pts.max(active.last_pts + 1).max(output.last_pts + 1);
                            active.need_keyframe |= refresh;
                            self.encode_display_frame(active, frame, &target, pts, video_generation, measurement)
                                .await.map(|()| None)
                        }
                        VideoEvent::Encoded(_) if index.is_some_and(|index| concurrent[index].app_window_state.is_some()) => continue,
                        VideoEvent::Encoded(result) => result.map(Some),
                        VideoEvent::Rate(result) => result.map(|()| None).map_err(Error::from),
                        VideoEvent::EncoderRebuilt(result) => result.map(|encoder| {
                            let allocation = DisplayRateAllocation::new(&concurrent);
                            let active = capture.iter_mut().chain(&mut concurrent)
                                .find(|active| active.id == display_id).expect("active capture");
                            active.encoder = encoder;
                            #[cfg(windows)]
                            if self.native_video_failed { active.encoder.disable_native(); }
                            active.set_rate(&active.rate(allocation));
                            active.request_keyframe();
                            None
                        }),
                    };
                    let encoded = match encoded {
                        Ok(Some(frame)) => frame,
                        Ok(None) => continue,
                        Err(error) if desktop_locked || self.read_macos_screen_lock().await == Some(true) => {
                            tracing::debug!(%error, display_id, "capture interrupted by macOS screen lock");
                            capture.iter_mut().chain(&mut concurrent).find(|active| active.id == display_id).expect("active capture").interrupt_for_lock();
                            next_lock_poll = Instant::now();
                            continue;
                        }
                        Err(error) => {
                            let allocation = DisplayRateAllocation::new(&concurrent);
                            let active = capture.iter_mut().chain(&mut concurrent)
                                .find(|active| active.id == display_id).expect("active capture");
                            let codec_error = matches!(error, Error::Codec(_));
                            let target = active.rate(allocation);
                            if codec_error && self.retry_display_encoder(active, &target, &error)
                            {
                                continue;
                            }
                            if matching && !codec_error {
                                tracing::debug!(%error, display_id, "capture changed during window matching");
                                active.ended = true;
                                continue;
                            }
                            let status = if matches!(error, Error::Capture(_)) {
                                wire::DisplayStreamStatus::CaptureFailed
                            } else {
                                wire::DisplayStreamStatus::EncodeFailed
                            };
                            let app_failure = owned_app.or_else(|| {
                                if codec_error { self.app_view_for_encode_failure(display_id) } else { None }
                            });
                            if let Some((target, restoring)) = app_failure {
                                tracing::warn!(%error, display_id, "could not encode app view");
                                active.ended = true;
                                if multi_display { self.display_failure(display_id, status).await?; }
                                let end = if restoring {
                                    AppViewEnd::new(wire::AppViewEndReason::HostEnded)
                                } else {
                                    AppViewEnd::failed(wire::AppViewStatus::CaptureFailed)
                                };
                                pending_app_video_ends.push_back((target, end));
                            } else if is_match {
                                tracing::warn!(%error, display_id, "could not encode matched display");
                                active.ended = true;
                                self.end_match_window(wire::VirtualDisplayStatus::CreationFailed);
                            } else if let Some(index) = index {
                                tracing::warn!(%error, display_id, "could not encode display frame");
                                concurrent.remove(index);
                                self.display_failure(display_id, status).await?;
                            } else {
                                self.desktop_error(error, &mut capture, &mut outputs).await?;
                            }
                            continue;
                        }
                    };
                    let active = match index {
                        Some(index) => &mut concurrent[index],
                        None => capture.as_mut().expect("active capture branch"),
                    };
                    active.last_pts = encoded.pts;
                    if encoded.layout_generation != active.window_video.as_ref().map_or(0, WindowVideo::generation) {
                        active.need_keyframe = true;
                        continue;
                    }
                    if restoring_match && self.displays.get(display_id).is_some_and(|display| !display.is_virtual)
                        || restored_video_after.is_some_and(|(id, after)| id == display_id && encoded.timestamp < after) {
                        active.need_keyframe = true;
                        continue;
                    }
                    if desktop_paused || migration.as_ref().is_some_and(|status| {
                        let status = status.borrow();
                        status.generation != encoded.generation || !status.connected
                    }) {
                        active.request_keyframe();
                        continue;
                    }
                    let output = outputs.get_mut(&display_id).expect("active video output");
                    if let (Some(measurement), Some(timing)) = (&mut output.measurement, encoded.timing) {
                        measurement.record_input(encoded.pts, timing);
                    }
                    let (width, height) = active.dimensions;
                    #[cfg(feature = "recording")]
                    let record = index.is_none_or(|index| index == 0);
                    for packet in encoded.packets {
                        if encoded.layout_generation != 0 && packet.pts != encoded.pts {
                            active.need_keyframe = true;
                            continue;
                        }
                        if active.need_keyframe && !packet.keyframe { active.record_drop(&mut congestion); continue; }
                        let keyframe = packet.keyframe;
                        let pts = packet.pts;
                        #[cfg(target_os = "macos")]
                        let packet_bytes = packet.data.len();
                        let timing = output.measurement.as_mut()
                            .and_then(|measurement| measurement.finish_packet(pts, encoded.completed));
                        let video = wire::VideoFrame { display_id: active.id,
                            codec: active.codec as i32,
                            keyframe, pts_us: pts as u64, width, height, data: packet.data,
                            workspace_input_id: active.workspace_input_id, timing, layout_generation: encoded.layout_generation };
                        #[cfg(feature = "recording")]
                        if record { self.recording.video(&video, encoded.timestamp)?; }
                        let popup = encoded.popup.filter(|_| pts == encoded.pts);
                        match output.sender.try_send_with_popup_trace(message(Payload::VideoFrame(video)), popup) {
                            Ok(()) => {
                                #[cfg(target_os = "macos")]
                                if output.last_pts < 0 && active.window_video.is_some() && super::window_pixel_trace::enabled() {
                                    tracing::info!(display_id, codec = ?active.codec, pts_us = pts, width, height, keyframe, packet_bytes,
                                        "queued first app view video packet");
                                }
                                output.last_pts = pts;
                                if keyframe {
                                    active.need_keyframe = false;
                                    if active.encoder_retries != 0 {
                                        tracing::info!(display_id, attempts = active.encoder_retries, "display encoder recovered");
                                        active.encoder_retries = 0;
                                    }
                                }
                                if popup.is_some() && let Some(window) = &mut active.window_video {
                                    window.traced_popup = true;
                                }
                            }
                            Err(Error::QueueFull) => { active.record_drop(&mut congestion); active.need_keyframe = true; }
                            Err(Error::Closed) if migration.as_ref().is_some_and(|status| status.borrow().generation != video_generation) => {},
                            Err(error) => return Err(error),
                        }
                    }
                }
                _ = details_tick.tick(), if app_view_caret => {
                    details_tick.reset();
                    self.poll_app_caret(&mut caret, &grants, !desktop_locked && desktop_ready && !suspended).await?;
                    #[cfg(all(target_os = "macos", feature = "files", feature = "clipboard"))]
                    if app_view_input_details {
                        self.poll_app_files(&mut file_drops, !desktop_locked && desktop_ready && !suspended).await?;
                    }
                }
                _ = tick.tick() => {
                    if app_view_notifications && !desktop_locked {
                        self.poll_app_view_activity(&grants, &mut app_view_activity).await?;
                    }
                    if app_view_negotiated && !desktop_locked {
                        self.poll_app_view_notices(&grants).await?;
                    }
                    let now = Instant::now();
                    tick_gap_max = tick_gap_max.max(now.duration_since(last_tick));
                    last_tick = now;
                    #[cfg(feature = "recording")]
                    self.recording.checkpoint()?;
                    self.report_input(&mut input_monitor, &mut reported_input, desktop_ready && grants.contains(&Permission::Input) && !agent_session, report_lock).await?;
                    let path_rtt = take_rtt(rtt, video_generation);
                    if let Some(rtt) = path_rtt { congestion.sample.rtt = rtt; }
                    let bandwidth = self.session.metrics().estimated_bandwidth;
                    let quic = self.session.quic_path_stats();
                    if let Some(rate) = &cast_rate
                        && rate.load(std::sync::atomic::Ordering::Relaxed) != 0
                    {
                        let sample = congestion.observe_sample(0, path_rtt, bandwidth, quic, Duration::ZERO);
                        rate.store(sample.fps, std::sync::atomic::Ordering::Relaxed);
                    }
                    let mut timings = Vec::with_capacity(concurrent.len() + usize::from(capture.is_some()));
                    for active in capture.iter_mut().chain(&mut concurrent) {
                        let queue = outputs[&active.id].sender.queue_depth();
                        let encode_time = active.encoder.sustained_time(now);
                        let frame_interval = Duration::from_secs(1) / active.congestion.sample.fps;
                        active.congestion.observe_sample(queue, path_rtt, bandwidth, quic, encode_time);
                        timings.push((queue, encode_time > frame_interval));
                    }
                    let allocation = DisplayRateAllocation::new(&concurrent);
                    let mut sample = congestion.sample();
                    let mut first = true;
                    for (active, (queue, overloaded)) in capture.iter_mut().chain(&mut concurrent).zip(timings) {
                        let target = active.rate(allocation);
                        if automatic_codec && capture_frames && !active.tried_overload_switch && overloaded {
                            self.switch_overloaded_encoder(active, &target).await;
                        }
                        active.set_rate(&target);
                        self.update_direct_capture_rate(active);
                        if std::mem::take(&mut first) {
                            sample.fps = target.fps;
                            sample.bitrate_bps = 0;
                        }
                        sample.bitrate_bps += target.bitrate_bps;
                        sample.queue_depth = sample.queue_depth.max(queue);
                    }
                    if last_diagnostics.elapsed() >= DIAGNOSTICS_INTERVAL {
                        let pending_encode = capture.iter().chain(&concurrent)
                            .map(|active| active.encoder.pending_encode_time(now)).max().unwrap_or_default();
                        self.log_diagnostics(&sample, last_diagnostics.elapsed(), std::mem::take(&mut tick_gap_max), pending_encode);
                        last_diagnostics = Instant::now();
                    }
                    self.stats.send_replace(sample.clone());
                    let _ = self.session.events.send(SessionEvent::Congestion(sample));
                }
                _ = cursor_tick.tick(), if desktop_ready && !desktop_paused && !video_paused && !matching && grants.contains(&Permission::View) && !agent_session => {
                    if self.elevation_preparing() { continue; }
                    let caps = &self.session.ready().expect("authenticated constructor").negotiated;
                    let cursor_channel = caps.channels.contains(&wire::ChannelKind::Cursor);
                    if !cursor_channel && !collaboration::negotiated(caps) { continue; }
                    let Some(state) = self.resources.cursor.latest() else {
                        continue;
                    };
                    let position = state.display_id.as_deref().and_then(|id| {
                        let id = self.displays.id(id)?;
                        let display = self.displays.get(id)?;
                        let point = if cfg!(target_os = "macos") { display.point_to_local_pixel(state.position_points) }
                            else { kd_capture::Point { x: state.position_pixels.x.saturating_sub(display.position_pixels.x),
                                y: state.position_pixels.y.saturating_sub(display.position_pixels.y) } };
                        (display.width > point.x as u32 && display.height > point.y as u32).then_some((id, point))
                    });
                    if position.is_some() || state.display_id.is_none() {
                        self.collaboration().desktop_pointer(position.and_then(|(id, point)| {
                            Location::from_mouse(&self.displays, &wire::MouseMove { display_id: id, x: point.x, y: point.y })
                        }));
                    }
                    if !cursor_channel { continue; }
                    if cursor.is_none() { cursor = Some(self.session.open_channel(ChannelKind::Cursor).await?); }
                    let cursor_sender = &cursor.as_ref().expect("cursor channel").0;
                    if capture.as_ref().is_some_and(|active| active.workspace_input_id != 0) {
                        if cursor_visible { cursor_sender.send(message(Payload::CursorHidden(wire::CursorHidden {}))).await?; }
                        cursor_visible = false;
                        if let Some(feedback) = &mut cursor_feedback { feedback.leave_desktop(); }
                        continue;
                    }
                    if shape_id != Some(state.shape.id) {
                        let shape = &state.shape;
                        let count = u64::from(shape.width) * u64::from(shape.height);
                        if shape.width == 0 || shape.height == 0 || shape.width > 1024 || shape.height > 1024
                            || shape.rgba.len() as u64 != count * 4 || shape.hotspot.x < 0 || shape.hotspot.y < 0
                            || shape.hotspot.x as u32 >= shape.width || shape.hotspot.y as u32 >= shape.height
                            || state.shape.xor_mask.as_ref().is_some_and(|mask| mask.len() as u64 != count) {
                            return Err(Error::Protocol("invalid cursor shape"));
                        }
                        cursor_sender.send(message(Payload::CursorShape(wire::CursorShape { id: shape.id,
                            hotspot_x: shape.hotspot.x as u32, hotspot_y: shape.hotspot.y as u32, width: shape.width, height: shape.height,
                            rgba: shape.rgba.to_vec(), xor_mask: shape.xor_mask.as_ref().map_or_else(Vec::new, |mask| mask.to_vec()) }))).await?;
                        shape_id = Some(shape.id);
                    }
                    if !state.visible || position.is_none() && second_screen.is_some() {
                        if cursor_visible { cursor_sender.send(message(Payload::CursorHidden(wire::CursorHidden {}))).await?; }
                        cursor_visible = false;
                        if let Some(feedback) = &mut cursor_feedback { feedback.hide(); }
                        continue;
                    }
                    if let Some((id, point)) = position {
                            if let Some(feedback) = &mut cursor_feedback {
                                feedback.observe(id, point, tokio::time::Instant::now());
                                if let Some(position) = feedback.pending {
                                    match cursor_sender.try_send(message(Payload::CursorPosition(position))) {
                                        Ok(()) => {
                                            feedback.delivered();
                                            cursor_visible = true;
                                        }
                                        Err(Error::QueueFull) => {}
                                        Err(error) => return Err(error),
                                    }
                                }
                            } else {
                                let position = message(Payload::CursorPosition(wire::CursorPosition { display_id: id, x: point.x, y: point.y, external_move: false }));
                                let _ = tokio::time::timeout(Duration::from_millis(16), self.session.send_datagram(&position)).await;
                                cursor_visible = true;
                            }
                    }
                }
                _ = layout_tick.tick(), if desktop_ready && !desktop_paused && !display_operating && !agent_session => {
                    if self.elevation_preparing() { continue; }
                    let locked = desktop_locked || self.read_macos_screen_lock().await == Some(true);
                    let next_match_status = self.match_window_availability(&grants).await;
                    if self.matched_display.is_some() && next_match_status.status != wire::VirtualDisplayStatus::Success
                        && (!locked || matches!(next_match_status.status, wire::VirtualDisplayStatus::Disabled | wire::VirtualDisplayStatus::PermissionDenied)) {
                        self.end_match_window(next_match_status.status);
                        continue;
                    }
                    let next_status = self.virtual_display_status(&grants);
                    let next_app_view = self.app_view_availability(&grants).await;
                    if !self.app_views.is_empty() && next_app_view.status != wire::AppViewStatus::Success
                        && (!locked || matches!(next_app_view.status, wire::AppViewStatus::Disabled | wire::AppViewStatus::ViewDenied | wire::AppViewStatus::InputDenied)) {
                        self.end_app_view(AppViewEnd::failed(next_app_view.status), match_video!());
                        continue;
                    }
                    if locked { continue; }
                    if self.recover_app_view_stage(&mut match_video!()) { continue; }
                    let recovering_lock = capture.iter().chain(&concurrent).any(|active| active.recovering_from_lock);
                    let mut removed = false;
                    if let Some(id) = self.remote_display.as_ref().map(|display| display.id)
                        && next_status != wire::VirtualDisplayStatus::Success {
                        removed = self.remove_virtual_display(id, &mut capture, &mut concurrent, &mut outputs).await;
                    }
                    let changed = match self.refresh_display_inventory().await {
                        Ok(changed) => changed,
                        Err(error) if recovering_lock || self.read_macos_screen_lock().await == Some(true) => {
                            tracing::debug!(%error, "waiting for the macOS desktop layout");
                            continue;
                        }
                        Err(error) if self.matched_display.is_some() => {
                            tracing::warn!(%error, "matched display layout unavailable");
                            self.end_match_window(wire::VirtualDisplayStatus::CreationFailed);
                            continue;
                        }
                        Err(error) if portable => {
                            tracing::debug!(%error, "portable display layout unavailable");
                            continue;
                        }
                        Err(error) => {
                            self.desktop_error(error, &mut capture, &mut outputs).await?;
                            continue;
                        }
                    };
                    if let Some(id) = self.remote_display.as_ref().map(|display| display.id)
                        && self.displays.get(id).is_none() {
                        self.destroy_virtual_display().await;
                    }
                    if changed && let Some(feedback) = &mut cursor_feedback {
                        *feedback = CursorFeedback::default();
                    }
                    if (changed || removed || next_status != virtual_status || next_match_status != self.reported_match_window_status.get() || next_app_view != self.reported_app_view_status.get()) && has_display_access(&grants) {
                        sender.send(message(Payload::DisplayList(self.display_list(&grants).await))).await?;
                    }
                    virtual_status = next_status;
                    if recovering_lock && grants.contains(&Permission::View) {
                        self.resume_lock_captures(&mut match_video!()).boxed_local().await?;
                        // Recovery preserves the requested display IDs and their video channels.
                        if capture.iter().chain(&concurrent).any(|active| active.recovering_from_lock && active.ended) {
                            continue;
                        }
                    }
                    if self.matched_display.is_some()
                        && (!multi_match || (concurrent.is_empty() && capture.is_none())) {
                        continue;
                    }
                    if changed {
                        if capture.as_ref().is_some_and(|active| {
                            outputs[&active.id].is_virtual && self.displays.get(active.id).is_none()
                        }) {
                            capture = None;
                            if let Err(error) = self.resources.capturer.stop() {
                                tracing::debug!(%error, "could not stop removed virtual display capture");
                            }
                        }
                        outputs.retain(|id, output| *id >= 1 << 40
                            || (!multi_display && !output.is_virtual) || self.displays.get(*id).is_some());
                        if multi_display {
                            self.display_codecs.retain(|id, _| *id >= 1 << 40 || self.displays.get(*id).is_some());
                        }
                    }
                    if !concurrent.is_empty() {
                        let requested: Vec<_> = concurrent.iter().filter(|capture| self.displays.get(capture.id).is_some())
                            .map(|capture| capture.id).collect();
                        if changed || requested.len() != concurrent.len() || concurrent.iter().any(|active| active.ended) {
                            self.subscribe_displays(&requested, &mut concurrent, &mut outputs, &congestion).await?;
                        }
                        if retry_display.is_none() { continue; }
                    }
                    if changed {
                        #[cfg(feature = "workspace")]
                        if let Some(workspace) = &self.workspace
                            && capture.as_ref().is_none_or(|active| !self.displays.is_app_view(active.id)) {
                            if grants.contains(&Permission::View)
                                && !workspace.active() && let Some(id) = workspace.preceding_display() {
                                capture = None;
                                self.start_workspace_display(id, None);
                            }
                            continue;
                        }
                        let selected = capture.as_ref().map(|active| active.id);
                        let is_virtual = selected.is_some_and(|id| outputs[&id].is_virtual);
                        if let Err(error) = self.resources.capturer.stop() {
                            if is_virtual {
                                tracing::debug!(%error, "could not stop virtual display capture during a layout change");
                            } else {
                                self.desktop_error(error.into(), &mut capture, &mut outputs).await?;
                                continue;
                            }
                        }
                        capture = None;
                        if grants.contains(&Permission::View)
                            && let Some(id) = selected && self.displays.get(id).is_some()
                        {
                            match self.select_display(id, &mut outputs, &congestion).await {
                                Ok(next) => capture = Some(next),
                                Err(Error::Capture(error)) if is_virtual => {
                                    tracing::debug!(%error, display_id = id, "waiting for virtual display capture");
                                    retry_display = Some(id);
                                }
                                Err(error) => self.desktop_error(error, &mut capture, &mut outputs).await?,
                            }
                        }
                    }
                    if let Some(id) = retry_display.take().filter(|id| grants.contains(&Permission::View) && self.displays.get(*id).is_some()) {
                        concurrent.clear();
                        #[cfg(feature = "workspace")]
                        if let Some(workspace) = &self.workspace
                            && (workspace.active() || workspace.selecting())
                        {
                            if !self.displays.is_app_view(id) {
                                self.leave_workspace(&mut capture, Some(id)).await?;
                            }
                            continue;
                        }
                        match self.select_display(id, &mut outputs, &congestion).await {
                            Ok(next) => {
                                capture = Some(next);
                                tracing::info!(display_id = id, "display capture resumed");
                            }
                            Err(Error::Capture(error)) => {
                                tracing::debug!(%error, display_id = id, "waiting for display capture");
                                retry_display = Some(id);
                            }
                            Err(error) => return Err(error),
                        }
                    }
                }
                _ = ended.changed() => return Ok(()),
            }
        }
    }

    fn log_diagnostics(
        &self,
        sample: &CongestionSample,
        elapsed: Duration,
        tick_gap_max: Duration,
        pending_encode: Duration,
    ) {
        let diagnostics = self.session.take_diagnostics();
        let quic = diagnostics.quic;
        tracing::info!(
            peer = %self.session.info().peer.id,
            local_addr = ?diagnostics.local_addr,
            peer_addr = ?diagnostics.peer_addr,
            path_generation = diagnostics.path_generation,
            interval_ms = elapsed.as_millis(),
            tick_gap_max_ms = tick_gap_max.as_secs_f64() * 1000.0,
            rtt_ms = sample.rtt.as_secs_f64() * 1000.0,
            heartbeat_max_ms = diagnostics.heartbeat_max.as_secs_f64() * 1000.0,
            quic_rtt_ms = quic.map(|path| path.rtt.as_secs_f64() * 1000.0),
            quic_cwnd_bytes = quic.map(|path| path.cwnd),
            quic_lost_packets = quic.map(|path| path.lost_packets),
            quic_congestion_events = quic.map(|path| path.congestion_events),
            quic_mtu = quic.map(|path| path.mtu),
            video_write_max_ms = diagnostics.video_write_max.as_secs_f64() * 1000.0,
            control_write_max_ms = diagnostics.control_write_max.as_secs_f64() * 1000.0,
            encode_max_ms = diagnostics.encode_max.max(pending_encode).as_secs_f64() * 1000.0,
            queue = sample.queue_depth,
            fps = sample.fps,
            bitrate_bps = sample.bitrate_bps,
            "host session transport"
        );
    }

    fn collaborative_input(
        &self,
        mut input: wire::SessionMessage,
        mut cursor: Option<&mut CursorFeedback>,
        can_view: bool,
        received_at: Instant,
    ) -> Option<Result<()>> {
        use wire::positionless_input::Action;

        let current_pointer = if let Some(Payload::PositionlessInput(event)) = input.payload {
            input.payload = Some(match event.action? {
                Action::MouseButton(button) => Payload::MouseButton(button),
                Action::MouseWheel(wheel) => Payload::MouseWheel(wheel),
                Action::KeyEvent(key) => Payload::KeyEvent(key),
            });
            true
        } else {
            false
        };
        #[cfg(feature = "workspace")]
        let input = {
            let mut input = input;
            if let workspace::WorkspaceInput::VirtualPointer(x, y) =
                self.map_workspace_input(&mut input)?
            {
                return match self.collaboration().input(CollaborationInput::Move(None)) {
                    Ok(InputDecision::Drop) => None,
                    Ok(InputDecision::Inject(_)) => Some(
                        self.resources
                            .input
                            .borrow_mut()
                            .mouse_move_workspace(x, y)
                            .map_err(Into::into),
                    ),
                    Err(error) => Some(Err(error)),
                };
            }
            input
        };
        let action = match &input.payload {
            Some(Payload::AppViewStagePointer(stage)) => {
                if !self
                    .session
                    .ready()
                    .expect("authenticated")
                    .negotiated
                    .app_view_stage
                    || stage.window_id == 0
                {
                    return None;
                }
                if matches!(stage.pointer.as_ref().and_then(|pointer| pointer.action.as_ref()),
                    Some(wire::app_view_pointer::Action::Button(event)) if event.state() == KeyState::Down)
                {
                    CollaborationInput::Press { click: false }
                } else {
                    CollaborationInput::Other
                }
            }
            Some(Payload::AppViewPointer(pointer)) => {
                if !self
                    .session
                    .ready()
                    .expect("authenticated")
                    .negotiated
                    .app_view_windows
                {
                    return None;
                }
                if matches!(&pointer.action, Some(wire::app_view_pointer::Action::Button(event)) if event.state() == KeyState::Down)
                {
                    CollaborationInput::Press { click: false }
                } else {
                    CollaborationInput::Other
                }
            }
            Some(Payload::MouseMove(mouse)) => {
                CollaborationInput::Move(Location::from_mouse(&self.displays, mouse))
            }
            Some(Payload::MouseButton(_)) if is_takeover_press(&input) => {
                CollaborationInput::Press { click: true }
            }
            _ if is_takeover_press(&input) => CollaborationInput::Press { click: false },
            Some(Payload::InputRelease(_)) => CollaborationInput::ReleaseAll,
            _ => CollaborationInput::Other,
        };
        match self.collaboration().input(action) {
            Ok(InputDecision::Drop) => None,
            Ok(InputDecision::Inject(position)) => Some((|| {
                let mut injector = self.resources.input.borrow_mut();
                if !current_pointer
                    && let Some(mouse) =
                        position.and_then(|location| location.mouse(&self.displays))
                {
                    self.inject_input(
                        &mut **injector,
                        message(Payload::MouseMove(mouse)),
                        cursor.as_deref_mut(),
                        can_view,
                        received_at,
                    )?;
                }
                if current_pointer
                    && matches!(
                        input.payload,
                        Some(Payload::MouseButton(_) | Payload::MouseWheel(_))
                    )
                {
                    injector.sync_pointer_position()?;
                }
                self.inject_input(&mut **injector, input, cursor, can_view, received_at)
            })()),
            Err(error) => Some(Err(error)),
        }
    }

    fn inject_input(
        &self,
        injector: &mut dyn InputInjector,
        input: wire::SessionMessage,
        mut cursor: Option<&mut CursorFeedback>,
        can_view: bool,
        received_at: Instant,
    ) -> Result<()> {
        if let Some(Payload::AppViewPointer(pointer)) = input.payload {
            return self.inject_window_pointer(pointer, 0, injector, cursor, can_view, received_at);
        }
        if let Some(Payload::PenEvent(event)) = input.payload {
            if can_view && let Some(pen) = self.pen.borrow_mut().as_mut() {
                return pen.inject(injector, &self.displays, event);
            }
            return Ok(());
        }
        if matches!(input.payload, Some(Payload::InputRelease(_)))
            && let Some(pen) = self.pen.borrow_mut().as_mut()
        {
            pen.release();
        }
        if let Some(Payload::AppViewStagePointer(stage)) = input.payload {
            return if let Some(pointer) = stage.pointer {
                self.inject_window_pointer(
                    pointer,
                    stage.window_id,
                    injector,
                    cursor,
                    can_view,
                    received_at,
                )
            } else {
                Ok(())
            };
        }
        if let Some(Payload::MouseMove(mouse)) = &input.payload
            && self.app_view_motion(mouse, 0, injector, cursor.as_deref_mut(), can_view)?
        {
            return Ok(());
        }
        if let Some(Payload::InputRelease(release)) = &input.payload {
            self.app_view_input.borrow_mut().release(injector)?;
            self.observe_window_move(true);
            if release.refresh_cursor
                && let Some(cursor) = cursor
            {
                cursor.refresh();
            }
            return Ok(());
        }
        if let Some(payload) = &input.payload
            && self.filter_app_view_input(payload, injector, can_view, received_at)?
        {
            return Ok(());
        }
        inject(injector, &self.displays, input, cursor)
    }

    fn elevation_preparing(&self) -> bool {
        self.features
            .as_ref()
            .is_some_and(super::features::Features::elevation_preparing)
    }
}

impl Drop for HostSession {
    fn drop(&mut self) {
        #[cfg(feature = "workspace")]
        drop(self.workspace.take());
        if let Err(error) = self.release_input() {
            tracing::warn!(%error, "input cleanup failed");
        }
        if let Err(error) = self.resources.capturer.stop() {
            tracing::warn!(%error, "capture cleanup failed");
        }
        self.drop_app_view();
        self.drop_match_window();
        drop(self.take_virtual_display());
        self.input_readers.abort_all();
    }
}

fn is_takeover_press(input: &wire::SessionMessage) -> bool {
    use wire::positionless_input::Action;

    match &input.payload {
        Some(Payload::PenEvent(event)) => event.phase() == wire::PenPhase::Down,
        Some(
            Payload::MouseButton(event)
            | Payload::PositionlessInput(wire::PositionlessInput {
                action: Some(Action::MouseButton(event)),
            }),
        ) => {
            event.state == KeyState::Down as i32
                && event.button() != wire::MouseButtonKind::Unspecified
        }
        Some(
            Payload::KeyEvent(event)
            | Payload::PositionlessInput(wire::PositionlessInput {
                action: Some(Action::KeyEvent(event)),
            }),
        ) => event.state == KeyState::Down as i32 && event.mode() != KeyMode::Unspecified,
        Some(
            Payload::MouseWheel(event)
            | Payload::PositionlessInput(wire::PositionlessInput {
                action: Some(Action::MouseWheel(event)),
            }),
        ) => {
            event.unit() != wire::WheelUnit::Unspecified
                && event.delta_x.is_finite()
                && event.delta_y.is_finite()
                && event.delta_x.abs() <= 100_000.0
                && event.delta_y.abs() <= 100_000.0
                && (event.delta_x != 0.0 || event.delta_y != 0.0)
        }
        Some(Payload::TextInput(event)) => !event.text.is_empty() && event.text.len() <= 64 * 1024,
        _ => false,
    }
}

fn down(state: i32) -> Result<bool> {
    match KeyState::try_from(state) {
        Ok(KeyState::Down) => Ok(true),
        Ok(KeyState::Up) => Ok(false),
        _ => Err(Error::Protocol("invalid input state")),
    }
}

fn mouse_button(kind: wire::MouseButtonKind) -> Result<MouseButton> {
    Ok(match kind {
        wire::MouseButtonKind::Left => MouseButton::Left,
        wire::MouseButtonKind::Right => MouseButton::Right,
        wire::MouseButtonKind::Middle => MouseButton::Middle,
        wire::MouseButtonKind::Back => MouseButton::Back,
        wire::MouseButtonKind::Forward => MouseButton::Forward,
        wire::MouseButtonKind::Unspecified => {
            return Err(Error::Protocol("invalid pointer button"));
        }
    })
}

fn inject(
    injector: &mut dyn InputInjector,
    displays: &DisplayMap,
    message: wire::SessionMessage,
    cursor: Option<&mut CursorFeedback>,
) -> Result<()> {
    match message.payload {
        None => {}
        Some(Payload::MouseMove(event)) => {
            // The display can change under a moving pointer; such moves are stale, not hostile.
            let Some(display) = displays.get(event.display_id) else {
                tracing::debug!(
                    display_id = event.display_id,
                    "pointer move for unknown display dropped"
                );
                return Ok(());
            };
            let x = event.x.clamp(0, display.width.saturating_sub(1) as i32);
            let y = event.y.clamp(0, display.height.saturating_sub(1) as i32);
            injector.mouse_move(event.display_id, f64::from(x), f64::from(y))?;
            if let Some(cursor) = cursor {
                cursor.injected(
                    event.display_id,
                    kd_capture::Point { x, y },
                    tokio::time::Instant::now(),
                );
            }
        }
        Some(Payload::RelativeMouseMove(event)) => {
            if displays
                .get(event.display_id)
                .is_some_and(|display| !display.is_virtual)
            {
                injector.mouse_move_relative(event.display_id, event.dx, event.dy)?;
            }
        }
        Some(Payload::TextInput(event)) => {
            if event.text.len() > 64 * 1024 {
                return Err(Error::Protocol("text input exceeds limit"));
            }
            injector.text(&event.text)?;
        }
        Some(payload) => return inject_kvm_input(injector, payload),
    }
    Ok(())
}

/// Applies the same key, button and wheel validation used by remote control.
pub fn inject_kvm_input(injector: &mut dyn InputInjector, payload: Payload) -> Result<()> {
    match payload {
        Payload::MouseButton(event) => {
            injector.mouse_button(mouse_button(event.button())?, down(event.state)?)?;
        }
        Payload::MouseWheel(event) => {
            if !event.delta_x.is_finite()
                || !event.delta_y.is_finite()
                || event.delta_x.abs() > 100_000.0
                || event.delta_y.abs() > 100_000.0
            {
                return Err(Error::Protocol("invalid wheel delta"));
            }
            let unit = match wire::WheelUnit::try_from(event.unit) {
                Ok(wire::WheelUnit::Pixel) => kd_input::ScrollUnit::Pixel,
                Ok(wire::WheelUnit::Line) => kd_input::ScrollUnit::Line,
                _ => return Err(Error::Protocol("invalid wheel unit")),
            };
            let phase = match event.phase() {
                wire::ScrollPhase::Began => Some(kd_input::ScrollPhase::Began),
                wire::ScrollPhase::Changed => Some(kd_input::ScrollPhase::Changed),
                wire::ScrollPhase::Ended => Some(kd_input::ScrollPhase::Ended),
                wire::ScrollPhase::Cancelled => Some(kd_input::ScrollPhase::Cancelled),
                wire::ScrollPhase::Unspecified => None,
            };
            let momentum = match event.momentum() {
                wire::MomentumPhase::Began => Some(kd_input::MomentumPhase::Began),
                wire::MomentumPhase::Continued => Some(kd_input::MomentumPhase::Continued),
                wire::MomentumPhase::Ended => Some(kd_input::MomentumPhase::Ended),
                wire::MomentumPhase::Unspecified => None,
            };
            if unit == kd_input::ScrollUnit::Pixel && (phase.is_some() || momentum.is_some()) {
                injector.scroll(event.delta_x, -event.delta_y, phase, momentum)?;
            } else {
                injector.mouse_wheel(event.delta_x, -event.delta_y, unit)?;
            }
        }
        Payload::KeyEvent(event) => {
            if let Some((key, down)) = Key::parse(&event)? {
                key.inject(injector, down)?;
            }
        }
        Payload::InputRelease(_) => injector.release_all()?,
        _ => return Err(Error::Protocol("unexpected input payload")),
    }
    Ok(())
}

fn has_display_access(grants: &[Permission]) -> bool {
    grants.contains(&Permission::View) || grants.contains(&Permission::Annotation)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn capture_rate_tracks_game_quality_without_restarting_for_ordinary_quality() {
        let mut congestion = CongestionController::default();
        congestion.set_quality((17, 2_000_000), true, false);
        assert_eq!(congestion.capture_fps(), 60);
        congestion.set_quality((120, 30_000_000), true, true);
        assert_eq!(congestion.capture_fps(), 120);
        congestion.observe_sample(0, None, None, None, Duration::from_millis(20));
        assert_eq!(
            congestion.capture_fps(),
            if cfg!(windows) { 120 } else { 50 }
        );
        congestion.set_quality((17, 2_000_000), true, false);
        assert_eq!(congestion.capture_fps(), 60);
        assert_eq!(congestion.sample().fps, 17);
    }

    #[test]
    fn dedicated_capture_follows_the_applied_mode_and_caps_the_encoder() {
        let request = wire::QualityRequest {
            target_fps: 144,
            game_mode: true,
            ..Default::default()
        };
        let mut congestion = CongestionController::default();
        assert!(congestion.quality(&request, true).is_err());
        congestion.set_second_screen_refresh(120);
        congestion.quality(&request, true).unwrap();
        assert_eq!(congestion.capture_fps(), 120);
        assert_eq!(congestion.sample().fps, 120);

        congestion.set_second_screen_refresh(144);
        assert_eq!(congestion.capture_fps(), 144);
        assert_eq!(congestion.sample().fps, 144);
        congestion.set_quality((17, 2_000_000), true, false);
        assert_eq!(congestion.capture_fps(), 144);
        assert_eq!(congestion.sample().fps, 17);
    }

    fn assert_desktop_pacing_rate(
        pacer: &mut DesktopPacer,
        capture_fps: u32,
        target_fps: u32,
        seconds: std::ops::Range<u32>,
    ) {
        const JITTER_US: [i64; 7] = [1_000, -1_000, -500, 0, 500, -700, 800];
        let expected = (seconds.end - seconds.start) * capture_fps.min(target_fps);
        let admitted = (seconds.start * capture_fps..seconds.end * capture_fps)
            .filter(|&index| {
                let pts = i64::from(index) * 1_000_000 / i64::from(capture_fps);
                let jitter = JITTER_US[index as usize % JITTER_US.len()];
                pacer.admit(pts + jitter, target_fps, false)
            })
            .count() as u32;
        assert!(
            admitted.abs_diff(expected) <= 1,
            "{capture_fps} Hz capture, {target_fps} fps target, admitted {admitted}, expected {expected}",
        );
    }

    #[test]
    fn desktop_pacing_matches_the_lower_of_capture_and_target() {
        for (capture_fps, target_fps) in [
            (60, 60),
            (60, 50),
            (60, 45),
            (60, 30),
            (60, 24),
            (120, 120),
            (30, 60),
        ] {
            assert_desktop_pacing_rate(
                &mut DesktopPacer::default(),
                capture_fps,
                target_fps,
                0..10,
            );
        }
    }

    #[test]
    fn desktop_pacing_discards_missed_slots_after_a_pause() {
        let mut pacer = DesktopPacer::default();
        assert!(pacer.admit(0, 60, false));
        assert!(pacer.admit(16_000, 60, false));
        assert!(pacer.admit(500_000, 60, false));
        assert!(!pacer.admit(501_000, 60, false));
        assert!(!pacer.admit(512_000, 60, false));
        let admitted = (1..=60)
            .filter(|frame| pacer.admit(500_000 + frame * 1_000_000 / 60, 60, false))
            .count();
        assert_eq!(admitted, 60);
    }

    #[test]
    fn desktop_pacing_restarts_when_the_target_changes() {
        let mut pacer = DesktopPacer::default();
        assert_desktop_pacing_rate(&mut pacer, 60, 60, 0..10);
        assert_desktop_pacing_rate(&mut pacer, 60, 45, 10..20);
        assert_desktop_pacing_rate(&mut pacer, 60, 50, 20..30);
    }

    #[test]
    fn desktop_pacing_admits_a_keyframe_and_restarts_from_its_pts() {
        let mut pacer = DesktopPacer::default();
        assert!(pacer.admit(0, 60, false));
        assert!(!pacer.admit(4_000, 60, false));
        assert!(pacer.admit(4_000, 60, true));
        assert!(!pacer.admit(16_000, 60, false));
        assert!(pacer.admit(20_500, 60, false));
    }

    #[test]
    fn video_timing_matches_delayed_encoder_output_by_pts() {
        let origin = Instant::now();
        let mut timing = StreamTiming::new(origin);
        timing.record_input(
            10,
            wire::VideoFrameTiming {
                capture_ready_us: 100,
                encode_started_us: 200,
                sequence: 1,
                encode_stages: Some(wire::VideoEncodeStages {
                    color_conversion_us: 25,
                    ..Default::default()
                }),
                ..Default::default()
            },
        );
        timing.record_input(
            20,
            wire::VideoFrameTiming {
                capture_ready_us: 300,
                encode_started_us: 400,
                sequence: 2,
                ..Default::default()
            },
        );
        let first = timing
            .finish_packet(10, origin + Duration::from_micros(500))
            .unwrap();
        assert_eq!(
            (first.sequence, first.capture_ready_us, first.encoded_us),
            (1, 100, 500)
        );
        assert_eq!(first.encode_stages.unwrap().color_conversion_us, 25);
        assert!(timing.finish_packet(15, origin).is_none());
        let second = timing
            .finish_packet(20, origin + Duration::from_micros(600))
            .unwrap();
        assert_eq!(
            (second.sequence, second.encode_started_us, second.encoded_us),
            (2, 400, 600)
        );
        assert!(timing.pending.is_empty());
    }

    #[test]
    fn window_congestion_reduces_fps_while_preserving_bits_per_frame() {
        let mut controller = CongestionController::default();
        assert!(controller.use_text_profile(true));
        let sample = controller.sample();
        assert_eq!((sample.fps, sample.bitrate_bps), (60, 8_000_000));
        let rtt = Duration::from_millis(8);
        let limited = controller.observe(0, rtt, Some(312_500));
        assert_eq!((limited.fps, limited.bitrate_bps), (15, 2_000_000));
        for _ in 0..300 {
            let held = controller.observe(0, rtt, Some(312_500));
            assert_eq!((held.fps, held.bitrate_bps), (15, 2_000_000));
        }
        for _ in 0..40 {
            let recovered = controller.observe(0, rtt, None);
            assert_eq!(
                recovered.bitrate_bps,
                u64::from(recovered.fps) * 8_000_000 / 60
            );
        }
        assert_eq!(controller.sample().fps, 60);
        assert!(controller.use_text_profile(false));
        let sample = controller.sample();
        assert_eq!((sample.fps, sample.bitrate_bps), (30, 4_000_000));
    }

    #[test]
    fn game_decode_pressure_caps_fps_until_the_decoder_catches_up() {
        let mut controller = CongestionController::default();
        controller
            .quality(
                &wire::QualityRequest {
                    target_fps: 120,
                    max_bitrate_bps: 30_000_000,
                    game_mode: true,
                    ..Default::default()
                },
                true,
            )
            .unwrap();
        let observe = |controller: &mut CongestionController| {
            let sample = controller.observe(0, Duration::from_millis(1), None);
            assert_eq!(sample.bitrate_bps, 30_000_000);
            sample.fps
        };
        assert!(controller.observe_decode_feedback(28_571));
        assert_eq!(controller.sample().fps, 31);
        for _ in 0..4 {
            assert!(!controller.observe_decode_feedback(28_571));
            assert_eq!(observe(&mut controller), 31);
        }
        assert!(!controller.observe_decode_feedback(0));
        assert_eq!(observe(&mut controller), 31);
        assert!(!controller.observe_decode_feedback(2_000));
        for fps in [46, 69, 103, 120] {
            assert_eq!(observe(&mut controller), fps);
        }
    }

    #[test]
    fn ordinary_decode_pressure_respects_manual_quality_and_expires_when_idle() {
        let mut controller = CongestionController::default();
        let mut quality = wire::QualityRequest {
            target_fps: 60,
            ..Default::default()
        };
        controller.quality(&quality, false).unwrap();
        assert!(!controller.observe_decode_feedback(28_571));
        assert_eq!(controller.sample().fps, 60);
        quality.automatic = true;
        controller.quality(&quality, false).unwrap();
        assert_eq!(controller.sample().fps, 31);
        controller.decode_delay = Some((Instant::now() - DECODE_FEEDBACK_MAX_AGE, 28_571));
        assert_eq!(controller.observe(0, Duration::ZERO, None).fps, 31);
        assert_eq!(controller.observe(0, Duration::ZERO, None).fps, 38);
    }

    fn quic_path() -> QuicPathStats {
        QuicPathStats {
            rtt: Duration::from_millis(8),
            min_rtt: Duration::from_millis(5),
            ..Default::default()
        }
    }

    #[test]
    fn delayed_pong_is_not_counted_again_each_tick() {
        for quic in [None, Some(quic_path())] {
            let mut controller = CongestionController::default();
            controller.observe_sample(
                0,
                Some(Duration::from_millis(8)),
                None,
                quic,
                Duration::ZERO,
            );
            let late = Duration::from_secs(4);
            controller.observe_sample(0, Some(late), None, quic, Duration::ZERO);
            for _ in 0..20 {
                let sample = controller.observe_sample(1, None, None, quic, Duration::ZERO);
                assert_eq!(sample.rtt, late);
                assert_eq!((sample.fps, sample.bitrate_bps), (30, 4_000_000));
            }
        }
    }

    #[test]
    fn clean_quic_with_repeated_app_stalls_keeps_its_video_targets() {
        let mut controller = CongestionController::default();
        let quic = Some(quic_path());
        controller.observe_sample(
            0,
            Some(Duration::from_millis(8)),
            None,
            quic,
            Duration::ZERO,
        );
        for _ in 0..12 {
            let sample = controller.observe_sample(
                1,
                Some(Duration::from_secs(3)),
                None,
                quic,
                Duration::ZERO,
            );
            assert_eq!((sample.fps, sample.bitrate_bps), (30, 4_000_000));
        }
    }

    #[test]
    fn sustained_quic_loss_reduces_bitrate_without_waiting_for_app_rtt() {
        for (lost_packets, congestion_events) in [(3, 0), (0, 1)] {
            let mut controller = CongestionController::default();
            let step = |n: u64| {
                Some(QuicPathStats {
                    lost_packets: lost_packets * n,
                    congestion_events: congestion_events * n,
                    ..quic_path()
                })
            };
            controller.observe_sample(0, None, None, step(0), Duration::ZERO);
            let lone = controller.observe_sample(0, None, None, step(1), Duration::ZERO);
            assert_eq!((lone.fps, lone.bitrate_bps), (30, 4_000_000));
            let sample = controller.observe_sample(0, None, None, step(2), Duration::ZERO);
            assert_eq!((sample.fps, sample.bitrate_bps), (30, 3_000_000));
            let quic = step(2);
            let quiet = controller.observe_sample(0, None, None, quic, Duration::ZERO);
            assert_eq!(quiet.bitrate_bps, sample.bitrate_bps);
            let recovered = controller.observe_sample(0, None, None, quic, Duration::ZERO);
            assert_eq!(recovered.bitrate_bps, 3_750_000);
        }
    }

    #[test]
    fn sustained_encode_time_reduces_fps_and_bounds_recovery() {
        let mut controller = CongestionController::default();
        let slow = Duration::from_millis(45);
        for _ in 0..5 {
            let sample = controller.observe_sample(0, None, None, None, slow);
            assert_eq!((sample.fps, sample.bitrate_bps), (22, 4_000_000));
        }
        for fps in [22, 27, 27, 30] {
            let sample = controller.observe_sample(0, None, None, None, Duration::ZERO);
            assert_eq!(sample.fps, fps);
        }
        let very_slow = Duration::from_secs(1);
        assert_eq!(
            controller
                .observe_sample(0, None, None, None, very_slow)
                .fps,
            5
        );

        controller
            .quality(
                &wire::QualityRequest {
                    target_fps: 24,
                    ..Default::default()
                },
                false,
            )
            .unwrap();
        assert_eq!(
            controller
                .observe_sample(0, None, None, None, very_slow)
                .fps,
            24
        );
    }

    #[test]
    fn target_log_reports_the_latest_change_at_most_once_per_five_seconds() {
        let mut log = TargetChangeLog::default();
        let now = Instant::now();
        let change = |reason, fps| TargetChange {
            reason,
            sample: CongestionSample {
                fps,
                ..CongestionController::default().sample()
            },
        };
        assert!(log.update(now, None).is_none());
        let (first, merged) = log.update(now, Some(change("queue", 30))).unwrap();
        assert_eq!((first.reason, first.sample.fps, merged), ("queue", 30, 0));
        assert!(
            log.update(now + Duration::from_secs(1), Some(change("rtt", 22)))
                .is_none()
        );
        assert!(
            log.update(
                now + Duration::from_millis(4999),
                Some(change("recovered", 27)),
            )
            .is_none()
        );
        let (latest, merged) = log.update(now + Duration::from_secs(5), None).unwrap();
        assert_eq!(
            (latest.reason, latest.sample.fps, merged),
            ("recovered", 27, 2)
        );
        assert!(log.update(now + Duration::from_secs(6), None).is_none());
        let (next, merged) = log
            .update(now + Duration::from_secs(10), Some(change("recovered", 30)))
            .unwrap();
        assert_eq!((next.sample.fps, merged), (30, 0));
    }
}
