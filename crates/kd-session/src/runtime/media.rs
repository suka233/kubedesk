use kd_capture::{
    Capturer, CpuFrame, DisplayInfo, PixelFormat as CaptureFormat, VirtualDisplayKind,
};
use std::{
    collections::HashMap,
    sync::OnceLock,
    time::{Duration, Instant},
};

use kd_codec::{
    CodecInfo, CodecKind, EncodeStageTiming, EncodedPacket, EncoderConfig, PixelFormat, Plane,
    RawFrame, VideoEncoder,
};
use kd_input::DisplayGeometry;
use kd_proto::{
    NegotiatedCapabilities,
    v1::{
        Capabilities, ChannelKind, Codec, Display, DisplayKind, DisplayList, Feature, Hello,
        Permission, Platform, VideoFeedback,
    },
};

use crate::{Error, Result};

use super::{RuntimeOperation, in_runtime_operation};

#[cfg(windows)]
use super::codec_worker::{initialize_on_worker, uses_media_foundation};

/// Codec registry injection point, exposing only encoders available to this host.
#[async_trait::async_trait(?Send)]
pub trait EncoderFactory {
    /// Actual formats the factory can encode.
    fn available(&self) -> &[CodecKind];
    /// Creates one encoder for a selected display.
    fn create(
        &self,
        kind: CodecKind,
        config: EncoderConfig,
    ) -> kd_codec::Result<Box<dyn VideoEncoder>>;

    /// Creates a display encoder, allowing native setup to run off the session thread.
    async fn create_async(
        &self,
        kind: CodecKind,
        config: EncoderConfig,
    ) -> kd_codec::Result<Box<dyn VideoEncoder>> {
        self.create(kind, config)
    }

    /// Returns the hardware size limit for composite application video.
    async fn app_stage_limit(&self, _kind: CodecKind) -> Option<(u32, u32)> {
        None
    }

    /// Provides display captures that can be encoded without transferring pixels.
    fn desktop_video(&self) -> Option<&dyn DesktopVideo> {
        None
    }
}

/// Starts display capture and creates encoders on the same interactive desktop.
#[async_trait::async_trait(?Send)]
pub trait DesktopVideo {
    /// Starts a display. Independent captures can run concurrently.
    fn start(
        &self,
        display: &str,
        fps: u32,
        independent: bool,
    ) -> kd_capture::Result<Box<dyn DesktopCapture>>;

    /// Creates an encoder that can consume a retained frame from this desktop.
    async fn create_encoder(
        &self,
        kind: CodecKind,
        config: EncoderConfig,
    ) -> kd_codec::Result<Box<dyn DesktopEncoder>>;
}

/// Receives frame descriptors without moving the underlying pixels.
#[async_trait::async_trait(?Send)]
pub trait DesktopCapture {
    /// Updates capture pacing.
    fn set_fps(&mut self, fps: u32) -> kd_capture::Result<()>;

    /// Returns the newest available frame, retaining it for the encoder.
    async fn recv(&mut self, encoder: u64, measured: bool) -> kd_capture::Result<DesktopFrame>;
}

/// Metadata for a display frame retained by the capture's owner.
#[derive(Clone)]
pub struct DesktopFrame {
    /// Capture identifier. None identifies the desktop's single main stream.
    pub capture: Option<u64>,
    /// Identifies the retained frame within the capture.
    pub token: u64,
    /// Physical frame dimensions.
    pub dimensions: (u32, u32),
    /// Capture timestamp mapped to the host's monotonic clock.
    pub timestamp: Instant,
    /// Publication time, overwrites and optional capture stages.
    pub timing: Option<(Instant, u64, Option<kd_capture::DxgiCaptureTiming>)>,
}

/// An encoder co-located with the display capture.
pub trait DesktopEncoder: VideoEncoder {
    /// Identifier used to select the capture demand for this encoder.
    fn id(&self) -> u64;

    /// Encodes the retained frame using host-assigned timestamps and keyframe policy.
    fn encode_display(
        &mut self,
        frame: &DesktopFrame,
        pts: i64,
        force: bool,
        measured: bool,
    ) -> kd_codec::Result<DesktopEncode>;
}

/// Output and timing measured where the encoding ran.
pub struct DesktopEncode {
    /// Encoded packets and their original input timestamps.
    pub packets: Vec<EncodedPacket>,
    /// Optional encoder stage measurements.
    pub stages: Option<EncodeStageTiming>,
    /// Wall time spent encoding in the capture process.
    pub elapsed: Duration,
    /// Time from capture publication to the start of encoding, if measured.
    pub capture_to_encode: Option<Duration>,
}

/// Codecs kept for the process once the hardware probe has answered.
struct ProbedCodecs {
    known: OnceLock<Vec<CodecKind>>,
    /// What sessions use while a busy computer has not answered yet.
    interim: OnceLock<Vec<CodecKind>>,
}

impl ProbedCodecs {
    const fn new() -> Self {
        Self {
            known: OnceLock::new(),
            interim: OnceLock::new(),
        }
    }

    fn get(&self, probed: impl Fn() -> bool, codecs: impl Fn() -> Vec<CodecKind>) -> &[CodecKind] {
        if let Some(known) = self.known.get() {
            return known;
        }
        let found = codecs();
        if probed() {
            // The answer may have arrived after `found` was read.
            self.known.get_or_init(codecs)
        } else {
            self.interim.get_or_init(|| found)
        }
    }
}

/// Uses the codecs compiled into kd-codec.
pub struct RegistryEncoderFactory;
#[async_trait::async_trait(?Send)]
impl EncoderFactory for RegistryEncoderFactory {
    fn available(&self) -> &[CodecKind] {
        static ENCODERS: ProbedCodecs = ProbedCodecs::new();
        ENCODERS.get(kd_codec::encoders_probed, || {
            advertised(&kd_codec::available_encoders(), true, &DESKTOP_PREFERENCE)
        })
    }
    fn create(
        &self,
        kind: CodecKind,
        config: EncoderConfig,
    ) -> kd_codec::Result<Box<dyn VideoEncoder>> {
        kd_codec::create_encoder(kind, config)
    }

    async fn app_stage_limit(&self, kind: CodecKind) -> Option<(u32, u32)> {
        tokio::task::spawn_blocking(move || kd_codec::app_stage_limit(kind))
            .await
            .ok()
            .flatten()
    }

    async fn create_async(
        &self,
        kind: CodecKind,
        config: EncoderConfig,
    ) -> kd_codec::Result<Box<dyn VideoEncoder>> {
        #[cfg(windows)]
        if uses_media_foundation(kind) {
            const OPERATION: &str = "initialize video encoder";
            // Allow both five-second MFT attempts and time for the worker to start.
            const TIMEOUT: std::time::Duration = std::time::Duration::from_secs(12);
            let result = initialize_on_worker(OPERATION, TIMEOUT, move || {
                kd_codec::create_encoder(kind, config)
            })
            .await;
            if matches!(
                result,
                Err(kd_codec::Error::WorkerTimedOut {
                    operation: OPERATION,
                })
            ) {
                tracing::warn!(codec = ?kind, timeout_secs = TIMEOUT.as_secs(), "video encoder initialization timed out");
            }
            return result;
        }
        tokio::task::spawn_blocking(move || kd_codec::create_encoder(kind, config))
            .await
            .map_err(|error| kd_codec::Error::Codec {
                operation: "initialize video encoder",
                message: error.to_string(),
            })?
    }
}

/// Converts a negotiated protocol codec into its implementation identifier.
pub fn codec_kind(codec: Codec) -> Result<CodecKind> {
    match codec {
        Codec::Vp9 => Ok(CodecKind::Vp9),
        Codec::Vp8 => Ok(CodecKind::Vp8),
        Codec::Av1 => Ok(CodecKind::Av1),
        Codec::H264 => Ok(CodecKind::H264),
        Codec::H265 => Ok(CodecKind::H265),
        Codec::Unspecified => Err(Error::Protocol("unspecified video codec")),
    }
}

fn wire_codec(kind: CodecKind) -> Codec {
    match kind {
        CodecKind::Vp9 => Codec::Vp9,
        CodecKind::Vp8 => Codec::Vp8,
        CodecKind::Av1 => Codec::Av1,
        CodecKind::H264 => Codec::H264,
        CodecKind::H265 => Codec::H265,
    }
}

pub(super) fn video_codecs(
    controller: &Hello,
    host: &Hello,
    negotiated: &NegotiatedCapabilities,
) -> Vec<Codec> {
    let initial = negotiated
        .codec
        .filter(|_| negotiated.channels.contains(&ChannelKind::Video));
    if tracing::enabled!(tracing::Level::INFO) {
        let codecs = |hello: &Hello| {
            hello
                .capabilities
                .iter()
                .flat_map(|caps| caps.codecs.iter())
                .filter_map(|&value| Codec::try_from(value).ok())
                .collect::<Vec<_>>()
        };
        tracing::info!(
            encoders = ?codecs(host),
            decoders = ?codecs(controller),
            selected = ?initial,
            "video codecs negotiated"
        );
    }
    let Some(initial) = initial else {
        return Vec::new();
    };
    let supports = |hello: &Hello, codec| {
        hello
            .capabilities
            .as_ref()
            .is_some_and(|caps| caps.codecs.contains(&(codec as i32)))
    };
    std::iter::once(initial)
        .chain(
            codec_preference(controller.platform())
                .iter()
                .copied()
                .map(wire_codec)
                .filter(|&codec| {
                    codec != initial && supports(controller, codec) && supports(host, codec)
                }),
        )
        .collect()
}

pub(super) fn decoder_rejection(display_id: u64, codec: Codec) -> VideoFeedback {
    VideoFeedback {
        display_id,
        rejected_codec: Some(codec as i32),
        ..Default::default()
    }
}

/// Desktop viewers prefer hardware AV1, HEVC and H.264, then software VP9 and VP8.
const DESKTOP_PREFERENCE: [CodecKind; 5] = [
    CodecKind::Av1,
    CodecKind::H265,
    CodecKind::H264,
    CodecKind::Vp9,
    CodecKind::Vp8,
];

// Mobile viewers prefer H.264 and HEVC to avoid software VP8/VP9 decoding
// when the host has a hardware H.26x encoder.
const MOBILE_VIEWER_PREFERENCE: [CodecKind; 5] = [
    CodecKind::H264,
    CodecKind::H265,
    CodecKind::Av1,
    CodecKind::Vp9,
    CodecKind::Vp8,
];

/// Codecs to advertise in preference order. Encoders other than libvpx are only
/// offered when hardware backed, so a software system encoder never wins over VP9.
fn advertised(infos: &[CodecInfo], encoding: bool, preference: &[CodecKind]) -> Vec<CodecKind> {
    preference
        .iter()
        .copied()
        .filter(|kind| {
            infos.iter().any(|info| {
                info.kind == *kind
                    && (*kind != CodecKind::Av1 || cfg!(feature = "codec-av1"))
                    && (!matches!(kind, CodecKind::H264 | CodecKind::H265)
                        || cfg!(feature = "codec-platform"))
                    && (!encoding
                        || info.hardware
                        || matches!(kind, CodecKind::Vp8 | CodecKind::Vp9))
            })
        })
        .collect()
}

fn codec_preference(platform: Platform) -> &'static [CodecKind] {
    if matches!(platform, Platform::Android | Platform::Ios) {
        &MOBILE_VIEWER_PREFERENCE
    } else {
        &DESKTOP_PREFERENCE
    }
}

fn viewer_codecs(infos: &[CodecInfo], platform: Platform) -> Vec<CodecKind> {
    advertised(infos, false, codec_preference(platform))
}

pub(super) fn default_video_codec(platform: Platform, shared_codecs: &[Codec]) -> Option<Codec> {
    codec_preference(platform)
        .iter()
        .copied()
        .map(wire_codec)
        .find(|codec| shared_codecs.contains(codec))
}

pub(super) fn game_video_codec(shared_codecs: &[Codec]) -> Option<Codec> {
    // The host advertises H.264, HEVC and AV1 encoders only when hardware backed.
    // H.264 comes first: it is hardware decoded almost everywhere and keeps
    // low-latency rate control on hosts where HEVC does not.
    [Codec::H264, Codec::H265, Codec::Av1, Codec::Vp9]
        .into_iter()
        .find(|codec| shared_codecs.contains(codec))
}

pub(super) fn hardware_encoder_codec(codec: Codec) -> bool {
    matches!(codec, Codec::Av1 | Codec::H265 | Codec::H264)
}

const CHANNELS: &[(ChannelKind, bool)] = &[
    (ChannelKind::Control, true),
    (ChannelKind::Agent, cfg!(feature = "agent")),
    (ChannelKind::Video, cfg!(feature = "screen")),
    (ChannelKind::Input, cfg!(feature = "input")),
    (ChannelKind::Cursor, cfg!(feature = "screen")),
    (ChannelKind::Clipboard, cfg!(feature = "clipboard")),
    (ChannelKind::File, cfg!(feature = "files")),
    (ChannelKind::Chat, true),
    (ChannelKind::Terminal, cfg!(feature = "terminal")),
    (ChannelKind::Tunnel, cfg!(feature = "tunnel")),
    (ChannelKind::Audio, cfg!(feature = "audio")),
    (ChannelKind::System, cfg!(feature = "assist")),
    (ChannelKind::Workspace, cfg!(feature = "workspace")),
    (ChannelKind::Voice, cfg!(feature = "audio")),
    (ChannelKind::Camera, cfg!(feature = "screen")),
    (ChannelKind::Annotation, cfg!(feature = "screen")),
    (ChannelKind::Presence, true),
];
const DESKTOP_ANNOTATION: bool = cfg!(all(
    feature = "screen",
    any(target_os = "macos", windows, target_os = "linux")
));
const PERMISSIONS: &[(Permission, bool)] = &[
    (Permission::View, cfg!(feature = "screen")),
    (Permission::Input, cfg!(feature = "input")),
    (Permission::ClipboardRead, cfg!(feature = "clipboard")),
    (Permission::ClipboardWrite, cfg!(feature = "clipboard")),
    (Permission::FileRead, cfg!(feature = "files")),
    (Permission::FileWrite, cfg!(feature = "files")),
    (Permission::Chat, true),
    (Permission::Agent, cfg!(feature = "agent")),
    (Permission::Terminal, cfg!(feature = "terminal")),
    (Permission::Tunnel, cfg!(feature = "tunnel")),
    (Permission::Audio, cfg!(feature = "audio")),
    (Permission::Restart, cfg!(feature = "assist")),
    (Permission::Privacy, cfg!(feature = "assist")),
    (Permission::Voice, cfg!(feature = "audio")),
    (Permission::Camera, cfg!(feature = "screen")),
    (Permission::Annotation, DESKTOP_ANNOTATION),
];

pub(super) fn channel_enabled(kind: crate::core::ChannelKind) -> bool {
    CHANNELS
        .iter()
        .any(|(channel, enabled)| *enabled && *channel as u32 == kind as u32)
}

/// Permissions available in this build, including the always-enabled Chat grant.
pub fn available_permissions() -> Vec<Permission> {
    PERMISSIONS
        .iter()
        .filter_map(|(permission, enabled)| enabled.then_some(*permission))
        .collect()
}

pub(super) fn local_platform() -> Platform {
    if cfg!(target_os = "macos") {
        Platform::Macos
    } else if cfg!(target_os = "windows") {
        Platform::Windows
    } else if cfg!(target_os = "android") {
        Platform::Android
    } else if cfg!(target_os = "ios") {
        Platform::Ios
    } else {
        Platform::Linux
    }
}

fn hello(platform: Platform, codecs: &[CodecKind], requested: &[Permission]) -> Hello {
    let codecs: Vec<_> = if cfg!(feature = "screen") {
        codecs.iter().map(|&kind| wire_codec(kind) as i32).collect()
    } else {
        Vec::new()
    };
    let video = !codecs.is_empty();
    Hello {
        session_health: true,
        video_decode_feedback: video,
        video_pause: video,
        protocol_version: kd_proto::PROTOCOL_VERSION,
        product_version: env!("CARGO_PKG_VERSION").into(),
        platform: platform as i32,
        capabilities: Some(Capabilities {
            codecs,
            channels: CHANNELS
                .iter()
                .filter_map(|(kind, enabled)| {
                    (*enabled
                        && !matches!(
                            kind,
                            ChannelKind::Workspace
                                | ChannelKind::Voice
                                | ChannelKind::Annotation
                                | ChannelKind::Camera
                        ))
                    .then_some(*kind as i32)
                })
                .collect(),
            features: [
                (Feature::Collaboration, true),
                (Feature::GroupChat, true),
                (Feature::VideoCodecSwitch, video),
                (Feature::TextInput, cfg!(feature = "input")),
                (Feature::HtmlClipboard, cfg!(feature = "clipboard")),
                (Feature::PngClipboard, cfg!(feature = "clipboard")),
                (
                    Feature::FilesClipboard,
                    cfg!(feature = "clipboard") && cfg!(feature = "files"),
                ),
            ]
            .into_iter()
            .filter_map(|(feature, enabled)| enabled.then_some(feature as i32))
            .collect(),
        }),
        requested_permissions: requested
            .iter()
            .filter(|permission| {
                PERMISSIONS.iter().any(|(kind, enabled)| {
                    *enabled
                        && kind == *permission
                        && !matches!(
                            kind,
                            Permission::Voice | Permission::Annotation | Permission::Camera
                        )
                })
            })
            .map(|value| *value as i32)
            .collect(),
        ..Default::default()
    }
}

/// Advertises voice only when the application has audio resources for this role.
#[cfg(feature = "audio")]
pub fn advertise_voice(hello: &mut Hello, request: bool) {
    let caps = hello.capabilities.as_mut().expect("local capabilities");
    caps.channels.push(ChannelKind::Voice as i32);
    caps.features.push(Feature::Voice as i32);
    hello.request_voice = request;
}

/// Offers group mixing independently of a local device's microphone backend.
#[cfg(feature = "audio")]
pub fn advertise_group_voice(hello: &mut Hello) {
    let caps = hello.capabilities.as_mut().expect("local capabilities");
    if caps.features.contains(&(Feature::Collaboration as i32)) {
        if !caps.channels.contains(&(ChannelKind::Voice as i32)) {
            caps.channels.push(ChannelKind::Voice as i32);
        }
        caps.features.push(Feature::GroupVoice as i32);
    }
}

/// Advertises the independent camera stream when this role can use it.
#[cfg(feature = "screen")]
pub fn advertise_camera(hello: &mut Hello) {
    let caps = hello.capabilities.as_mut().expect("local capabilities");
    caps.channels.push(ChannelKind::Camera as i32);
    caps.features.push(Feature::Camera as i32);
}

/// Advertises actual encoder support. The viewer orders the shared codecs.
pub fn host_hello(factory: &dyn EncoderFactory) -> Hello {
    let codecs = if cfg!(feature = "screen") {
        factory.available()
    } else {
        &[]
    };
    host_hello_for(local_platform(), codecs)
}

/// Builds a host greeting from the formats probed by the desktop helper.
pub fn host_hello_with_codecs(codecs: &[CodecKind]) -> Hello {
    host_hello_for(
        local_platform(),
        if cfg!(feature = "screen") {
            codecs
        } else {
            &[]
        },
    )
}

fn host_hello_for(platform: Platform, codecs: &[CodecKind]) -> Hello {
    let mut hello = hello(platform, codecs, &[]);
    hello.video_timing = cfg!(feature = "screen") && !codecs.is_empty();
    hello.game_mode = hello.video_timing
        && matches!(
            platform,
            Platform::Windows | Platform::Macos | Platform::Linux
        );
    hello.mobile_display_latency = hello.video_timing && platform != Platform::Ios;
    hello.second_screen_pen = platform == Platform::Windows
        && cfg!(feature = "input")
        && kd_input::native_pen_available();
    if matches!(platform, Platform::Macos | Platform::Windows) {
        advertise_cursor_follow(&mut hello);
    }
    if platform == Platform::Macos && cfg!(feature = "input") {
        advertise_input_method(&mut hello);
    }
    hello
}

fn advertise_input_method(hello: &mut Hello) {
    hello
        .capabilities
        .as_mut()
        .expect("local capabilities")
        .features
        .push(Feature::InputMethod as i32);
}

/// Maximum number of displays in a subscription.
pub const MAX_SUBSCRIBED_DISPLAYS: usize = 4;

pub(super) const MAX_APP_VIEW_STREAMS: usize = 8;

pub(super) fn valid_display_subscription(ids: &[u64], is_window: impl Fn(u64) -> bool) -> bool {
    let windows = ids.iter().copied().filter(|&id| is_window(id)).count();
    windows <= MAX_APP_VIEW_STREAMS
        && ids.len() - windows <= MAX_SUBSCRIBED_DISPLAYS
        && ids
            .iter()
            .enumerate()
            .all(|(index, id)| *id != 0 && !ids[..index].contains(id))
}

/// Advertises independent screen capture or decoding on this endpoint.
pub fn advertise_multi_display(hello: &mut Hello) {
    advertise_display_feature(hello, Feature::MultiDisplay);
}

/// Advertises support for the remote virtual display control messages.
pub fn advertise_virtual_display(hello: &mut Hello) {
    advertise_display_feature(hello, Feature::VirtualDisplay);
}

/// Advertises support for the window matching control messages.
pub fn advertise_match_window(hello: &mut Hello) {
    advertise_display_feature(hello, Feature::MatchWindow);
    advertise_display_feature(hello, Feature::MatchWindowMultiDisplay);
    hello.match_window_takeover = hello
        .capabilities
        .as_ref()
        .is_some_and(|caps| caps.features.contains(&(Feature::MatchWindow as i32)));
}

/// Advertises the remote application protocol alongside display subscriptions.
pub fn advertise_app_view(hello: &mut Hello) {
    hello.app_view = hello
        .capabilities
        .as_ref()
        .is_some_and(|caps| caps.channels.contains(&(ChannelKind::Video as i32)));
}

/// Advertises multiple application views on a connection with ordered input.
pub fn advertise_app_view_multi(hello: &mut Hello) {
    hello.app_view_multi = hello.app_view
        && hello.capabilities.as_ref().is_some_and(|caps| {
            caps.features.contains(&(Feature::MultiDisplay as i32))
                && caps.channels.contains(&(ChannelKind::Input as i32))
        });
}

/// Advertises seamless windows when the app view and multi-display channels are available.
pub fn advertise_app_view_windows(hello: &mut Hello) {
    hello.app_view_windows = hello.app_view
        && hello.capabilities.as_ref().is_some_and(|caps| {
            caps.features.contains(&(Feature::MultiDisplay as i32))
                && caps.channels.contains(&(ChannelKind::Input as i32))
        });
}

/// Advertises remote application notifications and badge updates.
pub fn advertise_app_view_notifications(hello: &mut Hello) {
    hello.app_view_notifications = hello.app_view;
}

/// Advertises application caret placement and file drag and drop.
pub fn advertise_app_view_input_details(hello: &mut Hello) {
    hello.app_view_input_details = hello.app_view;
}

/// Advertises native app window visibility and the seamless window controls.
pub fn advertise_app_view_window_visibility(hello: &mut Hello) {
    hello.app_view_window_visibility = hello.app_view_windows;
    hello.app_view_window_presence = hello.app_view_windows;
    hello.app_view_quit = hello.app_view_windows;
    hello.app_view_window_subscription = hello.app_view_windows;
    hello.app_view_window_choice = hello.app_view_windows;
    hello.app_view_stage = hello.app_view_windows;
}

/// Advertises an application view that takes the place of the only visible display.
pub fn advertise_app_view_single_display(hello: &mut Hello) {
    hello.app_view_single_display = hello.capabilities.as_ref().is_some_and(|caps| {
        caps.channels.contains(&(ChannelKind::Video as i32))
            && caps.channels.contains(&(ChannelKind::Input as i32))
    });
}

fn advertise_display_feature(hello: &mut Hello, feature: Feature) {
    if let Some(caps) = &mut hello.capabilities
        && caps.channels.contains(&(ChannelKind::Video as i32))
    {
        caps.features.push(feature as i32);
    }
}

/// Advertises cursor echo suppression when both cursor and input channels are available.
pub fn advertise_cursor_follow(hello: &mut Hello) {
    if let Some(caps) = &mut hello.capabilities
        && caps.channels.contains(&(ChannelKind::Cursor as i32))
        && caps.channels.contains(&(ChannelKind::Input as i32))
        && !caps.features.contains(&(Feature::CursorFollow as i32))
    {
        caps.features.push(Feature::CursorFollow as i32);
    }
}
fn viewer_decoders() -> &'static [CodecKind] {
    static DECODERS: ProbedCodecs = ProbedCodecs::new();
    DECODERS.get(kd_codec::decoders_probed, || {
        viewer_codecs(&kd_codec::available_decoders(), local_platform())
    })
}

/// Advertises actual decoder support and explicit viewer permission requests.
pub fn viewer_hello(requested: &[Permission]) -> Hello {
    viewer_hello_for(
        local_platform(),
        requested,
        DESKTOP_ANNOTATION,
        viewer_decoders,
    )
}

fn viewer_hello_for(
    platform: Platform,
    requested: &[Permission],
    desktop_annotation: bool,
    decoders: impl Fn() -> &'static [CodecKind],
) -> Hello {
    let video = cfg!(feature = "screen") && requested.contains(&Permission::View);
    let mut hello = hello(platform, if video { decoders() } else { &[] }, requested);
    let desktop = matches!(
        platform,
        Platform::Windows | Platform::Macos | Platform::Linux
    );
    hello.game_mode = video && desktop && !decoders().is_empty();
    hello.mobile_display_latency = !desktop && hello.video_decode_feedback;
    hello.second_screen_pen = !desktop && cfg!(feature = "input");
    hello.relative_mouse = cfg!(feature = "input")
        && matches!(platform, Platform::Windows | Platform::Macos)
        && requested.contains(&Permission::Input);
    if video {
        super::advertise_annotation_view(&mut hello);
    }
    if cfg!(feature = "input") && requested.contains(&Permission::Input) {
        advertise_input_method(&mut hello);
    }
    #[cfg(feature = "screen")]
    if requested.contains(&Permission::Camera) && decoders().contains(&CodecKind::Vp8) {
        advertise_camera(&mut hello);
    }
    if desktop_annotation
        && (requested.contains(&Permission::Input) || requested.contains(&Permission::Annotation))
    {
        super::advertise_annotation(&mut hello);
        hello.annotation_requested = requested.contains(&Permission::Annotation);
    }
    #[cfg(feature = "assist")]
    super::features::elevation::advertise(&mut hello);
    super::windows_sessions::advertise(&mut hello);
    if !video {
        hello
            .capabilities
            .as_mut()
            .expect("local capabilities")
            .channels
            .retain(|kind| {
                *kind != ChannelKind::Video as i32
                    && *kind != ChannelKind::Cursor as i32
                    && *kind != ChannelKind::Workspace as i32
            });
        return hello;
    }
    if matches!(platform, Platform::Android | Platform::Ios) {
        advertise_app_view_single_display(&mut hello);
    } else {
        advertise_multi_display(&mut hello);
        advertise_virtual_display(&mut hello);
        advertise_match_window(&mut hello);
        advertise_app_view(&mut hello);
        advertise_app_view_windows(&mut hello);
        advertise_app_view_multi(&mut hello);
        advertise_app_view_notifications(&mut hello);
        if matches!(platform, Platform::Macos | Platform::Windows) {
            advertise_app_view_input_details(&mut hello);
            advertise_app_view_window_visibility(&mut hello);
        }
    }
    #[cfg(feature = "workspace")]
    super::features::workspace::advertise_workspace(
        &mut hello,
        super::features::workspace::OPERATIONS,
    );
    hello
}

/// Moves a preferred codec to the front of the advertised decoder list when available.
pub fn prefer_video_codec(hello: &mut Hello, codec: Codec) {
    if codec != Codec::Unspecified
        && let Some(caps) = &mut hello.capabilities
        && let Some(index) = caps.codecs.iter().position(|&value| value == codec as i32)
    {
        caps.codecs[..=index].rotate_right(1);
    }
}

/// Converts capture plane layout without copying pixels, preserving padded strides.
pub fn capture_frame(frame: &CpuFrame, pts_us: i64) -> Result<RawFrame<'_>> {
    frame.validate()?;
    let mut planes = [Plane::default(); 3];
    let format = match frame.format {
        CaptureFormat::Bgra => {
            planes[0] = Plane {
                data: &frame.data,
                stride: frame.stride,
            };
            PixelFormat::Bgra
        }
        CaptureFormat::Nv12 => {
            let y = frame.stride * frame.height as usize;
            planes[0] = Plane {
                data: &frame.data[..y],
                stride: frame.stride,
            };
            planes[1] = Plane {
                data: &frame.data[y..],
                stride: frame.stride,
            };
            PixelFormat::Nv12
        }
        CaptureFormat::I420 => {
            let y = frame.stride * frame.height as usize;
            let stride = frame.stride.div_ceil(2);
            let chroma = stride * (frame.height as usize).div_ceil(2);
            planes[0] = Plane {
                data: &frame.data[..y],
                stride: frame.stride,
            };
            planes[1] = Plane {
                data: &frame.data[y..y + chroma],
                stride,
            };
            planes[2] = Plane {
                data: &frame.data[y + chroma..y + 2 * chroma],
                stride,
            };
            PixelFormat::I420
        }
    };
    let raw = RawFrame {
        width: frame.width,
        height: frame.height,
        format,
        planes,
        pts: pts_us,
    };
    raw.validate()?;
    Ok(raw)
}

/// Session-local numeric IDs mapped to every native display in the current inventory.
#[derive(Clone)]
pub struct DisplayMap {
    entries: Vec<(u64, DisplayInfo)>,
    next: u64,
    virtual_kinds: HashMap<u64, VirtualDisplayKind>,
    virtual_ordinals: HashMap<String, u32>,
}

type CaptureInventory = (Vec<DisplayInfo>, HashMap<String, VirtualDisplayKind>);

pub(super) async fn read_capture_inventory(capturer: &dyn Capturer) -> Result<CaptureInventory> {
    if let Some(factory) = capturer.display_inventory_factory() {
        tokio::task::spawn_blocking(move || {
            kd_capture::with_platform_context(|| capture_inventory(&*factory()))
        })
        .await
        .map_err(|_| Error::Closed)?
    } else {
        capture_inventory(capturer)
    }
}

fn capture_inventory(capturer: &dyn Capturer) -> Result<CaptureInventory> {
    in_runtime_operation(RuntimeOperation::Capture, || {
        let displays = capturer.displays()?;
        let kinds = displays
            .iter()
            .filter(|display| display.is_virtual)
            .filter_map(|display| {
                capturer
                    .virtual_display_kind(&display.id)
                    .map(|kind| (display.id.clone(), kind))
            })
            .collect();
        Ok((displays, kinds))
    })
}

impl DisplayMap {
    /// Builds one inventory to share with capture, cursor and input.
    pub fn new(displays: Vec<DisplayInfo>) -> Result<Self> {
        let mut map = Self {
            entries: Vec::new(),
            next: 1,
            virtual_kinds: HashMap::new(),
            virtual_ordinals: HashMap::new(),
        };
        map.update(displays)?;
        Ok(map)
    }
    pub(super) fn from_capturer(capturer: &dyn Capturer) -> Result<Self> {
        Self::from_inventory(capture_inventory(capturer)?)
    }

    /// Reads the desktop inventory off the session thread when the capturer supports it.
    pub async fn from_capturer_async(capturer: &dyn Capturer) -> Result<Self> {
        Self::from_inventory(read_capture_inventory(capturer).await?)
    }

    fn from_inventory((displays, kinds): CaptureInventory) -> Result<Self> {
        let mut map = Self::new(displays)?;
        map.classify_virtual_displays(|id| kinds.get(id).copied());
        Ok(map)
    }

    /// Uses fresh wire IDs so in-flight frames cannot refer to a different desktop.
    pub(super) fn replace(&self, displays: Vec<DisplayInfo>) -> Result<Self> {
        let mut map = Self {
            entries: Vec::new(),
            next: self.next,
            virtual_kinds: HashMap::new(),
            virtual_ordinals: self.virtual_ordinals.clone(),
        };
        map.update(displays)?;
        Ok(map)
    }
    /// Reconciles display IDs and detects geometry changes. Rebuild input after a true result.
    pub fn update(&mut self, displays: Vec<DisplayInfo>) -> Result<bool> {
        if displays.is_empty() || displays.len() > 16 + MAX_APP_VIEW_STREAMS {
            return Err(Error::Protocol("invalid display count"));
        }
        let mut entries = Vec::new();
        for display in displays {
            if display.width == 0
                || display.height == 0
                || display.width > 16383
                || display.height > 16383
                || u64::from(display.width) * u64::from(display.height) > 33_554_432
                || !display.scale_factor.is_finite()
                || display.scale_factor <= 0.0
                || !display.position_points.x.is_finite()
                || !display.position_points.y.is_finite()
                || entries
                    .iter()
                    .any(|(_, previous): &(u64, DisplayInfo)| previous.id == display.id)
            {
                return Err(Error::Protocol("invalid display geometry"));
            }
            let id =
                if let Some((id, _)) = self.entries.iter().find(|(_, old)| old.id == display.id) {
                    *id
                } else {
                    let id = self.next;
                    self.next += 1;
                    id
                };
            entries.push((id, display));
        }
        let changed = entries != self.entries;
        self.entries = entries;
        Ok(changed)
    }
    pub(super) fn entries(&self) -> &[(u64, DisplayInfo)] {
        &self.entries
    }

    pub(super) fn classify_virtual_displays(
        &mut self,
        kind_for: impl Fn(&str) -> Option<VirtualDisplayKind>,
    ) -> bool {
        let mut kinds = HashMap::new();
        for (id, info) in self.entries.iter().filter(|(_, info)| info.is_virtual) {
            let Some(kind) = kind_for(&info.id).or_else(|| self.virtual_kinds.get(id).copied())
            else {
                continue;
            };
            if kind == VirtualDisplayKind::Remote {
                let next = self.virtual_ordinals.len() as u32 + 1;
                self.virtual_ordinals.entry(info.id.clone()).or_insert(next);
            }
            kinds.insert(*id, kind);
        }
        let changed = self.virtual_kinds != kinds;
        self.virtual_kinds = kinds;
        changed
    }

    /// Native metadata for a wire display ID.
    pub fn get(&self, id: u64) -> Option<&DisplayInfo> {
        self.entries
            .iter()
            .find(|(key, _)| *key == id)
            .map(|(_, info)| info)
    }
    /// Wire ID for an operating-system display ID.
    pub fn id(&self, native: &str) -> Option<u64> {
        self.entries
            .iter()
            .find(|(_, info)| info.id == native)
            .map(|(id, _)| *id)
    }

    pub(super) fn is_app_view(&self, id: u64) -> bool {
        matches!(
            self.virtual_kinds.get(&id),
            Some(VirtualDisplayKind::AppView | VirtualDisplayKind::AppViewWindow)
        )
    }
    pub(super) fn is_app_view_window(&self, id: u64) -> bool {
        self.virtual_kinds.get(&id) == Some(&VirtualDisplayKind::AppViewWindow)
    }
    pub(super) fn is_window_match(&self, id: u64) -> bool {
        self.virtual_kinds.get(&id) == Some(&VirtualDisplayKind::WindowMatch)
    }
    /// Complete display inventory for the viewer.
    pub fn display_list(&self) -> DisplayList {
        DisplayList {
            displays: self
                .entries
                .iter()
                .map(|(id, d)| {
                    let virtual_kind = self.virtual_kinds.get(id).copied();
                    let kind = match virtual_kind {
                        Some(VirtualDisplayKind::WindowMatch) => DisplayKind::WindowMatch,
                        Some(VirtualDisplayKind::Remote) => DisplayKind::RemoteVirtual,
                        Some(VirtualDisplayKind::Workspace) => DisplayKind::Workspace,
                        Some(VirtualDisplayKind::AppView) => DisplayKind::AppView,
                        Some(VirtualDisplayKind::AppViewWindow) => DisplayKind::AppViewWindow,
                        None if d.is_virtual => DisplayKind::Unspecified,
                        None => DisplayKind::Physical,
                    };
                    Display {
                        id: *id,
                        name: virtual_kind
                            .filter(|kind| {
                                !matches!(
                                    kind,
                                    VirtualDisplayKind::AppView | VirtualDisplayKind::AppViewWindow
                                )
                            })
                            .map_or_else(|| d.name.clone(), |kind| kind.default_name().into()),
                        width: d.width,
                        height: d.height,
                        scale: d.scale_factor as f32,
                        x: d.position_pixels.x,
                        y: d.position_pixels.y,
                        primary: d.is_primary,
                        is_virtual: d.is_virtual,
                        logical_x: cfg!(target_os = "macos").then_some(d.position_points.x),
                        logical_y: cfg!(target_os = "macos").then_some(d.position_points.y),
                        kind: kind as i32,
                        virtual_ordinal: (kind == DisplayKind::RemoteVirtual)
                            .then(|| self.virtual_ordinals.get(&d.id).copied())
                            .flatten(),
                    }
                })
                .collect(),
            ..Default::default()
        }
    }
    /// Complete geometry for input. macOS origins stay in Quartz points; Windows origins stay in pixels.
    pub fn input_geometries(&self) -> Vec<DisplayGeometry> {
        self.entries
            .iter()
            .filter(|(id, _)| !self.is_app_view_window(*id))
            .map(|(id, d)| {
                let (origin_x, origin_y) = if cfg!(target_os = "macos") {
                    (d.position_points.x, d.position_points.y)
                } else {
                    (
                        f64::from(d.position_pixels.x),
                        f64::from(d.position_pixels.y),
                    )
                };
                DisplayGeometry {
                    id: *id,
                    pixel_width: d.width,
                    pixel_height: d.height,
                    scale_factor: d.scale_factor,
                    origin_x,
                    origin_y,
                }
            })
            .collect()
    }
}

#[cfg(test)]
mod capability_tests {
    use super::*;

    #[test]
    fn hardware_codecs_found_late_replace_the_interim_list() {
        use std::cell::Cell;

        let codecs = ProbedCodecs::new();
        let answered = Cell::new(false);
        let list = || {
            if answered.get() {
                vec![CodecKind::H264, CodecKind::Vp9]
            } else {
                vec![CodecKind::Vp9]
            }
        };
        assert_eq!(codecs.get(|| answered.get(), list), [CodecKind::Vp9]);
        answered.set(true);
        assert_eq!(
            codecs.get(|| answered.get(), list),
            [CodecKind::H264, CodecKind::Vp9]
        );

        // The answer arrives between reading the list and asking whether it is final.
        let codecs = ProbedCodecs::new();
        answered.set(false);
        let probed = || {
            answered.set(true);
            true
        };
        assert_eq!(codecs.get(probed, list), [CodecKind::H264, CodecKind::Vp9]);
    }

    #[test]
    fn app_view_advertisement_requires_video() {
        let mut hello = viewer_hello(&[]);
        advertise_app_view(&mut hello);
        assert!(!hello.app_view);
    }

    #[cfg(all(
        feature = "screen",
        feature = "input",
        feature = "clipboard",
        feature = "files",
        feature = "audio",
        feature = "assist",
        feature = "workspace",
    ))]
    #[test]
    fn full_native_hellos_fit_the_legacy_feature_limit() {
        use crate::{
            Role,
            core::validate_hello,
            runtime::{
                HostElevation, advertise_annotation, advertise_workspace,
                features::workspace::OPERATIONS, windows_sessions,
            },
        };

        let permissions = available_permissions();
        let windows_operations: Vec<_> = OPERATIONS
            .iter()
            .copied()
            .filter(|feature| *feature != Feature::WorkspaceVirtualDisplay)
            .collect();
        for (platform, controller_count, device_count) in [
            (Platform::Windows, 32, 27),
            (Platform::Macos, 32, 30),
            (Platform::Linux, 32, 14),
            (Platform::Android, 27, 14),
            (Platform::Ios, 27, 14),
        ] {
            let desktop = matches!(
                platform,
                Platform::Windows | Platform::Macos | Platform::Linux
            );
            let mut controller = viewer_hello_for(platform, &permissions, desktop, || {
                codec_preference(platform)
            });
            advertise_voice(&mut controller, true);
            advertise_group_voice(&mut controller);
            advertise_cursor_follow(&mut controller);

            let mut device = host_hello_for(platform, &DESKTOP_PREFERENCE);
            advertise_voice(&mut device, false);
            advertise_group_voice(&mut device);
            advertise_camera(&mut device);
            advertise_annotation(&mut device);
            advertise_multi_display(&mut device);
            match platform {
                Platform::Windows => {
                    windows_sessions::advertise(&mut device);
                    HostElevation::Administrator(None).advertise(&mut device);
                    advertise_workspace(&mut device, &windows_operations);
                }
                Platform::Macos => {
                    advertise_workspace(&mut device, OPERATIONS);
                    advertise_virtual_display(&mut device);
                    advertise_match_window(&mut device);
                    advertise_app_view(&mut device);
                    advertise_app_view_windows(&mut device);
                    advertise_app_view_notifications(&mut device);
                }
                _ => {}
            }

            for (role, mut hello, expected) in [
                (Role::Controller, controller, controller_count),
                (Role::Device, device, device_count),
            ] {
                // The embedding enables control switching when its backend is available.
                let features = &mut hello.capabilities.as_mut().unwrap().features;
                features.push(Feature::ControlSwitch as i32);
                let count = features.len();
                assert!(
                    count <= 32,
                    "{platform:?} {role:?} advertised {count} features"
                );
                assert_eq!(count, expected, "{platform:?} {role:?}");
                assert!(!features.contains(&(Feature::AppView as i32)));
                validate_hello(&hello).unwrap();
                println!("{platform:?} {role:?} advertised {count} features");
            }
        }
    }

    #[cfg(feature = "screen")]
    #[test]
    fn phones_offer_application_views_on_a_single_display_only() {
        let offered = |platform| {
            let permissions = [Permission::View, Permission::Input];
            viewer_hello_for(platform, &permissions, false, || &[CodecKind::Vp8])
        };
        for platform in [Platform::Android, Platform::Ios] {
            let phone = offered(platform);
            assert!(phone.app_view_single_display);
            assert!(!phone.app_view && !phone.app_view_windows && !phone.app_view_multi);
        }
        let desktop = offered(Platform::Windows);
        assert!(desktop.app_view && !desktop.app_view_single_display);
    }

    #[cfg(feature = "screen")]
    #[test]
    fn game_codec_order_uses_only_mutual_formats() {
        use Codec::{Av1, H264, H265, Vp8, Vp9};
        for (shared, expected) in [
            (&[Av1, H264, Vp9, H265][..], Some(H264)),
            (&[Av1, Vp9, H265][..], Some(H265)),
            (&[Vp9, Av1][..], Some(Av1)),
            (&[Vp8, Vp9][..], Some(Vp9)),
            (&[Vp8][..], None),
        ] {
            assert_eq!(game_video_codec(shared), expected);
        }
        assert_eq!(
            default_video_codec(Platform::Windows, &[H265, Av1]),
            Some(Av1)
        );
    }

    #[cfg(feature = "screen")]
    #[test]
    fn explicit_preference_preserves_order_and_falls_back_when_the_host_lacks_it() {
        use CodecKind::{Av1, H264, H265, Vp8, Vp9};
        for platform in [Platform::Macos, Platform::Ios] {
            let mobile = platform == Platform::Ios;
            let default = codec_preference(platform);
            let mut controller = hello(platform, default, &[Permission::View]);
            prefer_video_codec(&mut controller, Codec::H265);
            let capabilities = controller.capabilities.as_ref().unwrap();
            assert_eq!(
                capabilities.codecs,
                std::iter::once(H265)
                    .chain(default.iter().copied().filter(|&codec| codec != H265))
                    .map(|codec| wire_codec(codec) as i32)
                    .collect::<Vec<_>>()
            );
            let all = hello(Platform::Macos, &[Av1, H264, Vp8, H265, Vp9], &[]);
            let negotiate = |host| {
                crate::core::negotiate_hello(crate::Role::Controller, &controller, host).unwrap()
            };
            let negotiated = negotiate(&all);
            assert_eq!(negotiated.codec, Some(Codec::H265));
            assert!(negotiated.features.contains(&Feature::VideoCodecSwitch));
            let expected = if mobile {
                [Codec::H265, Codec::H264, Codec::Av1, Codec::Vp9, Codec::Vp8]
            } else {
                [Codec::H265, Codec::Av1, Codec::H264, Codec::Vp9, Codec::Vp8]
            };
            let shared_codecs = video_codecs(&controller, &all, &negotiated);
            assert_eq!(shared_codecs, expected);
            assert_eq!(
                default_video_codec(platform, &shared_codecs),
                Some(if mobile { Codec::H264 } else { Codec::Av1 })
            );

            let host = hello(Platform::Macos, &[Vp9, Vp8, H264], &[]);
            let negotiated = negotiate(&host);
            assert_eq!(negotiated.codec, Some(Codec::H264));
        }
    }

    #[cfg(feature = "codec-platform")]
    #[test]
    fn mobile_viewer_advertises_only_available_codecs_with_h264_first() {
        use CodecKind::{H264, H265, Vp8, Vp9};

        let infos = [Vp8, Vp9, H264, H265].map(|kind| CodecInfo {
            kind,
            hardware: false,
        });
        assert_eq!(
            viewer_codecs(&infos[..3], Platform::Android),
            [H264, Vp9, Vp8]
        );
        assert_eq!(
            viewer_codecs(&infos, Platform::Android),
            [H264, H265, Vp9, Vp8]
        );
        assert_eq!(viewer_codecs(&infos[..2], Platform::Android), [Vp9, Vp8]);
    }

    #[cfg(all(feature = "codec-platform", feature = "codec-av1"))]
    #[test]
    fn desktop_codecs_prefer_hardware_encoders_and_filter_software_backends() {
        use CodecKind::{Av1, H264, H265, Vp8, Vp9};

        let infos = [Vp8, H264, H265, Vp9, Av1].map(|kind| CodecInfo {
            kind,
            hardware: matches!(kind, Av1 | H264 | H265),
        });
        let expected = [Av1, H265, H264, Vp9, Vp8];
        for platform in [Platform::Macos, Platform::Windows, Platform::Linux] {
            assert_eq!(viewer_codecs(&infos, platform), expected);
        }
        assert_eq!(advertised(&infos, true, &DESKTOP_PREFERENCE), expected);
        let software = infos.map(|info| CodecInfo {
            hardware: false,
            ..info
        });
        assert_eq!(advertised(&software, true, &DESKTOP_PREFERENCE), [Vp9, Vp8]);
        assert_eq!(viewer_codecs(&software, Platform::Windows), expected);
    }

    #[cfg(all(feature = "screen", feature = "codec-platform", feature = "codec-av1"))]
    #[test]
    fn desktop_negotiation_uses_the_first_shared_hardware_format_or_vpx() {
        use CodecKind::{Av1, H264, H265, Vp8, Vp9};

        let encoders = [Vp8, Vp9, H264, H265, Av1].map(|kind| CodecInfo {
            kind,
            hardware: matches!(kind, Av1 | H264 | H265),
        });
        let decoders = encoders.map(|info| CodecInfo {
            hardware: false,
            ..info
        });
        let viewer = |infos| {
            hello(
                Platform::Windows,
                &viewer_codecs(infos, Platform::Windows),
                &[Permission::View],
            )
        };
        for (encoders, viewer, expected) in [
            (&encoders[..], viewer(&decoders), Codec::Av1),
            (&encoders[..4], viewer(&decoders), Codec::H265),
            (&encoders[..4], viewer(&decoders[..3]), Codec::H264),
            (&encoders[..2], viewer(&decoders), Codec::Vp9),
            (&encoders[..1], viewer(&decoders), Codec::Vp8),
        ] {
            let host = hello(
                Platform::Macos,
                &advertised(encoders, true, &DESKTOP_PREFERENCE),
                &[],
            );
            let negotiated =
                crate::core::negotiate_hello(crate::Role::Controller, &viewer, &host).unwrap();
            assert_eq!(negotiated.codec, Some(expected));
        }
    }

    #[cfg(all(feature = "screen", feature = "codec-platform"))]
    #[test]
    fn windows_hevc_preference_requires_both_declarations() {
        use CodecKind::{H265, Vp9};
        let host = host_hello_for(Platform::Windows, &[H265, Vp9]);
        let av = |kinds: &[CodecKind]| {
            let infos = kinds
                .iter()
                .map(|&kind| CodecInfo {
                    kind,
                    hardware: false,
                })
                .collect::<Vec<_>>();
            viewer_codecs(&infos, Platform::Windows)
        };
        for (decoders, expected) in [(av(&[Vp9, H265]), Codec::H265), (av(&[Vp9]), Codec::Vp9)] {
            let mut controller = hello(Platform::Windows, &decoders, &[Permission::View]);
            prefer_video_codec(&mut controller, Codec::H265);
            let negotiated =
                crate::core::negotiate_hello(crate::Role::Controller, &controller, &host).unwrap();
            assert_eq!(negotiated.codec, Some(expected));
        }
    }

    #[cfg(all(feature = "screen", feature = "codec-platform"))]
    #[test]
    fn mobile_negotiation_prefers_hardware_h264_and_falls_back_to_vpx() {
        use CodecKind::{H264, Vp8, Vp9};

        use crate::{Role, core::negotiate_hello};

        let [vp8, vp9, h264] = [Vp8, Vp9, H264].map(|kind| CodecInfo {
            kind,
            hardware: false,
        });
        let hardware_h264 = CodecInfo {
            hardware: true,
            ..h264
        };
        let viewer = hello(
            Platform::Ios,
            &viewer_codecs(&[vp8, vp9, h264], Platform::Ios),
            &[Permission::View],
        );

        for (encoders, expected) in [
            (&[vp8, vp9][..], Codec::Vp9),
            (&[vp8, vp9, hardware_h264], Codec::H264),
            (&[vp8, vp9, h264], Codec::Vp9),
            (&[vp8], Codec::Vp8),
        ] {
            let host = hello(
                Platform::Macos,
                &advertised(encoders, true, &DESKTOP_PREFERENCE),
                &[],
            );
            let negotiated = negotiate_hello(Role::Controller, &viewer, &host).unwrap();
            assert_eq!(negotiated.codec, Some(expected));
            assert_eq!(
                negotiate_hello(Role::Device, &host, &viewer).unwrap(),
                negotiated
            );
        }
    }

    #[test]
    fn hello_only_advertises_compiled_capabilities() {
        let hello = viewer_hello(&[Permission::View]);
        let caps = hello.capabilities.unwrap();
        for (kind, enabled) in [
            (ChannelKind::Video, cfg!(feature = "screen")),
            (ChannelKind::Cursor, cfg!(feature = "screen")),
            (ChannelKind::Input, cfg!(feature = "input")),
            (ChannelKind::Clipboard, cfg!(feature = "clipboard")),
            (ChannelKind::File, cfg!(feature = "files")),
            (ChannelKind::Terminal, cfg!(feature = "terminal")),
            (ChannelKind::Tunnel, cfg!(feature = "tunnel")),
            (ChannelKind::Audio, cfg!(feature = "audio")),
            (ChannelKind::System, cfg!(feature = "assist")),
        ] {
            assert_eq!(caps.channels.contains(&(kind as i32)), enabled, "{kind:?}");
            let stream_kind = crate::core::ChannelKind::try_from(kind as u32).unwrap();
            assert_eq!(channel_enabled(stream_kind), enabled, "{kind:?}");
        }
        assert_eq!(
            channel_enabled(crate::core::ChannelKind::Agent),
            cfg!(feature = "agent")
        );
        assert_eq!(
            caps.channels.contains(&(ChannelKind::Agent as i32)),
            cfg!(feature = "agent")
        );
        for (permission, enabled) in [
            (Permission::Agent, cfg!(feature = "agent")),
            (Permission::Audio, cfg!(feature = "audio")),
            (Permission::Restart, cfg!(feature = "assist")),
            (Permission::Privacy, cfg!(feature = "assist")),
        ] {
            assert_eq!(
                viewer_hello(&[permission])
                    .requested_permissions
                    .contains(&(permission as i32)),
                enabled
            );
        }
        let annotation = viewer_hello(&[Permission::Annotation]);
        assert!(annotation.requested_permissions.is_empty());
        assert_eq!(annotation.annotation_requested, DESKTOP_ANNOTATION);
        assert_eq!(
            annotation
                .capabilities
                .unwrap()
                .features
                .contains(&(Feature::Annotation as i32)),
            DESKTOP_ANNOTATION,
        );
        let non_video = viewer_hello(&[Permission::Chat]).capabilities.unwrap();
        assert!(non_video.codecs.is_empty());
        assert!(!non_video.channels.contains(&(ChannelKind::Video as i32)));
        assert!(!non_video.channels.contains(&(ChannelKind::Cursor as i32)));
        assert!(caps.channels.contains(&(ChannelKind::Chat as i32)));
        assert_eq!(
            caps.features.contains(&(Feature::TextInput as i32)),
            cfg!(feature = "input")
        );
        assert_eq!(
            caps.features.contains(&(Feature::FilesClipboard as i32)),
            cfg!(feature = "clipboard") && cfg!(feature = "files")
        );
        if !cfg!(feature = "screen") {
            assert!(
                host_hello(&RegistryEncoderFactory)
                    .capabilities
                    .unwrap()
                    .codecs
                    .is_empty()
            );
        }
    }
}
