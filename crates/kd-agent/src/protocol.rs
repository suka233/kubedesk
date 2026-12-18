//! Bounded, versioned messages used only on authenticated local pipes.

use std::io;

use kd_core::internal::{kd_capture as capture, kd_codec as codec, kd_input as input};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};

const MAGIC: [u8; 4] = *b"KDA1";
const MAX_METADATA: usize = 65_536;
pub const MAX_BLOB: usize = 134_217_728;
pub(crate) const MAX_HELPER_DIAGNOSTICS: usize = 16;

#[derive(Debug)]
pub struct Packet<T> {
    pub message: T,
    pub blob: Vec<u8>,
}

impl<T> Packet<T> {
    pub fn new(message: T) -> Self {
        Self {
            message,
            blob: Vec::new(),
        }
    }
}

fn invalid(error: impl Into<Box<dyn std::error::Error + Send + Sync>>) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, error)
}

pub async fn write<T: Serialize>(
    writer: &mut (impl AsyncWrite + Unpin),
    packet: &Packet<T>,
) -> io::Result<()> {
    let metadata = serde_json::to_vec(&packet.message).map_err(invalid)?;
    if metadata.len() > MAX_METADATA || packet.blob.len() > MAX_BLOB {
        return Err(invalid("local message exceeds size limit"));
    }
    writer.write_all(&MAGIC).await?;
    writer.write_u32_le(metadata.len() as u32).await?;
    writer.write_u32_le(packet.blob.len() as u32).await?;
    writer.write_all(&metadata).await?;
    writer.write_all(&packet.blob).await?;
    writer.flush().await
}

pub async fn read<T: DeserializeOwned>(
    reader: &mut (impl AsyncRead + Unpin),
) -> io::Result<Packet<T>> {
    let mut magic = [0; 4];
    reader.read_exact(&mut magic).await?;
    if magic != MAGIC {
        return Err(invalid("unsupported local protocol version"));
    }
    let metadata_len = reader.read_u32_le().await? as usize;
    let blob_len = reader.read_u32_le().await? as usize;
    if metadata_len > MAX_METADATA || blob_len > MAX_BLOB {
        return Err(invalid("local message exceeds size limit"));
    }
    let mut metadata = vec![0; metadata_len];
    reader.read_exact(&mut metadata).await?;
    let message = serde_json::from_slice(&metadata).map_err(invalid)?;
    let mut blob = vec![0; blob_len];
    reader.read_exact(&mut blob).await?;
    Ok(Packet { message, blob })
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Request {
    pub slot: u64,
    pub command: Command,
}

#[cfg(any(windows, test))]
pub(crate) const KVM_SLOT: u64 = u64::MAX;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum Command {
    Power {
        action: u8,
    },
    Privacy {
        enabled: bool,
        block_input: bool,
    },
    #[cfg(windows)]
    Annotation(kd_assist::annotation::Update),
    AudioStart,
    AudioRead,
    AudioStop,
    AgentOpen,
    AgentClose,
    AgentExec {
        options: kd_core::agent::ExecOptions,
        allow_no_user: bool,
    },
    Agent {
        method: String,
        params: serde_json::Value,
    },
    ReleaseAll,
    Open,
    OpenWithCapabilities,
    EncoderCodecs,
    Close,
    Displays,
    #[cfg(windows)]
    HardwareActivity,
    Start {
        display: String,
        fps: u32,
    },
    Stop,
    Frame,
    StartDisplay {
        id: u64,
        display: String,
        fps: u32,
    },
    StopDisplay {
        id: u64,
    },
    DisplayFrame {
        id: u64,
    },
    FrameInfo {
        capture: Option<u64>,
        token: u64,
        encoder: u64,
        measured: bool,
    },
    Cursor,
    Input(Input),
    #[cfg(any(windows, test))]
    Kvm(KvmCapture),
    RebuildInput(Vec<Geometry>),
    CreateEncoder {
        id: u64,
        codec: Codec,
        config: EncoderConfig,
    },
    DropEncoder {
        id: u64,
    },
    Encode {
        id: u64,
        frame: RawFrame,
        force: bool,
    },
    EncodeDisplay {
        id: u64,
        capture: Option<u64>,
        token: u64,
        pts: i64,
        force: bool,
        measured: bool,
    },
    Bitrate {
        id: u64,
        value: u32,
    },
    Framerate {
        id: u64,
        value: u32,
    },
    Keyframe {
        id: u64,
    },
}

impl Command {
    pub(crate) fn is_desktop_input(&self) -> bool {
        matches!(self, Self::Input(_) | Self::RebuildInput(_))
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum Input {
    Move { display: u64, x: f64, y: f64 },
    RelativeMove { display: u64, dx: i32, dy: i32 },
    Button { button: u8, down: bool },
    Wheel { dx: f64, dy: f64, pixels: bool },
    Key { hid: u32, down: bool },
    Character { value: char, down: bool },
    Text(String),
    Release,
}

/// Capture commands on the installed service's authenticated input pipe.
#[cfg(any(windows, test))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum KvmCapture {
    Status,
    Start { hotkey: String },
    Renew,
    Stop { restore: Option<[f64; 2]> },
    Inject,
}

/// The input-sharing cursor sample in physical desktop coordinates.
#[cfg(any(windows, test))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct KvmCursor {
    pub point: [f64; 2],
    pub modifiers: u8,
    pub switch_slot: Option<u8>,
    pub dragging: bool,
}

/// Physical input that stays on the service's authenticated helper pipe.
#[cfg(any(windows, test))]
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub enum KvmEvent {
    Motion {
        dx: i32,
        dy: i32,
    },
    Button {
        button: u8,
        down: bool,
    },
    Wheel {
        dx: f64,
        dy: f64,
        pixels: bool,
    },
    Key {
        hid: u32,
        down: bool,
        modifiers: u8,
        scan_code: u32,
        virtual_key: u32,
        character: Option<char>,
    },
    Switch(u8),
    Released(KvmRelease),
}

#[cfg(any(windows, test))]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum KvmRelease {
    Hotkey,
    Desktop,
    CaptureLost,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
pub enum Codec {
    Vp8,
    Vp9,
    Av1,
    H264,
    H265,
}

impl From<codec::CodecKind> for Codec {
    fn from(value: codec::CodecKind) -> Self {
        match value {
            codec::CodecKind::Vp8 => Self::Vp8,
            codec::CodecKind::Vp9 => Self::Vp9,
            codec::CodecKind::Av1 => Self::Av1,
            codec::CodecKind::H264 => Self::H264,
            codec::CodecKind::H265 => Self::H265,
        }
    }
}
impl From<Codec> for codec::CodecKind {
    fn from(value: Codec) -> Self {
        match value {
            Codec::Vp8 => Self::Vp8,
            Codec::Vp9 => Self::Vp9,
            Codec::Av1 => Self::Av1,
            Codec::H264 => Self::H264,
            Codec::H265 => Self::H265,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EncoderConfig {
    pub width: u32,
    pub height: u32,
    pub framerate: u32,
    pub bitrate_kbps: u32,
    pub keyframe_interval: u32,
    pub min_quantizer: u8,
    pub cpu_used: u8,
    pub threads: u32,
}
impl From<codec::EncoderConfig> for EncoderConfig {
    fn from(v: codec::EncoderConfig) -> Self {
        Self {
            width: v.width,
            height: v.height,
            framerate: v.framerate,
            bitrate_kbps: v.bitrate_kbps,
            keyframe_interval: v.keyframe_interval,
            min_quantizer: v.min_quantizer,
            cpu_used: v.cpu_used,
            threads: v.threads,
        }
    }
}
impl From<EncoderConfig> for codec::EncoderConfig {
    fn from(v: EncoderConfig) -> Self {
        Self {
            width: v.width,
            height: v.height,
            framerate: v.framerate,
            bitrate_kbps: v.bitrate_kbps,
            keyframe_interval: v.keyframe_interval,
            min_quantizer: v.min_quantizer,
            text_content: false,
            cpu_used: v.cpu_used,
            threads: v.threads,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Display {
    pub id: String,
    pub name: String,
    pub width: u32,
    pub height: u32,
    pub scale: f64,
    pub pixels: [i32; 2],
    pub points: [f64; 2],
    pub primary: bool,
}
impl From<capture::DisplayInfo> for Display {
    fn from(d: capture::DisplayInfo) -> Self {
        Self {
            id: d.id,
            name: d.name,
            width: d.width,
            height: d.height,
            scale: d.scale_factor,
            pixels: [d.position_pixels.x, d.position_pixels.y],
            points: [d.position_points.x, d.position_points.y],
            primary: d.is_primary,
        }
    }
}
impl From<Display> for capture::DisplayInfo {
    fn from(d: Display) -> Self {
        Self {
            id: d.id,
            name: d.name,
            width: d.width,
            height: d.height,
            scale_factor: d.scale,
            position_pixels: capture::Point {
                x: d.pixels[0],
                y: d.pixels[1],
            },
            position_points: capture::LogicalPoint {
                x: d.points[0],
                y: d.points[1],
            },
            is_primary: d.primary,
            is_virtual: false,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Geometry {
    pub id: u64,
    pub width: u32,
    pub height: u32,
    pub scale: f64,
    pub origin: [f64; 2],
}
impl From<input::DisplayGeometry> for Geometry {
    fn from(d: input::DisplayGeometry) -> Self {
        Self {
            id: d.id,
            width: d.pixel_width,
            height: d.pixel_height,
            scale: d.scale_factor,
            origin: [d.origin_x, d.origin_y],
        }
    }
}
impl From<Geometry> for input::DisplayGeometry {
    fn from(d: Geometry) -> Self {
        Self {
            id: d.id,
            pixel_width: d.width,
            pixel_height: d.height,
            scale_factor: d.scale,
            origin_x: d.origin[0],
            origin_y: d.origin[1],
        }
    }
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
pub enum Format {
    Bgra,
    Nv12,
    I420,
}
impl From<capture::PixelFormat> for Format {
    fn from(v: capture::PixelFormat) -> Self {
        match v {
            capture::PixelFormat::Bgra => Self::Bgra,
            capture::PixelFormat::Nv12 => Self::Nv12,
            capture::PixelFormat::I420 => Self::I420,
        }
    }
}
impl From<Format> for capture::PixelFormat {
    fn from(v: Format) -> Self {
        match v {
            Format::Bgra => Self::Bgra,
            Format::Nv12 => Self::Nv12,
            Format::I420 => Self::I420,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Frame {
    pub width: u32,
    pub height: u32,
    pub stride: usize,
    pub format: Format,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FrameInfo {
    pub width: u32,
    pub height: u32,
    pub age_us: u64,
    pub timing: Option<CaptureTiming>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CaptureTiming {
    pub ready_after_us: u64,
    pub overwritten: u64,
    pub dxgi: Option<[u64; 4]>,
}

#[derive(Debug, Default, Clone, Serialize, Deserialize)]
pub struct EncodeTiming {
    pub elapsed_us: u64,
    pub capture_to_encode_us: Option<u64>,
    pub stages: Option<[u64; 3]>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RawFrame {
    pub width: u32,
    pub height: u32,
    pub strides: [usize; 3],
    pub lengths: [usize; 3],
    pub format: Format,
    pub pts: i64,
}

impl RawFrame {
    pub fn pack(frame: &codec::RawFrame<'_>) -> io::Result<(Self, Vec<u8>)> {
        frame.validate().map_err(invalid)?;
        let format = match frame.format {
            codec::PixelFormat::Bgra => Format::Bgra,
            codec::PixelFormat::Nv12 => Format::Nv12,
            codec::PixelFormat::I420 => Format::I420,
        };
        let lengths = frame.planes.map(|plane| plane.data.len());
        let size = lengths
            .iter()
            .try_fold(0usize, |a, b| a.checked_add(*b))
            .ok_or_else(|| invalid("frame size overflow"))?;
        if size > MAX_BLOB {
            return Err(invalid("frame exceeds size limit"));
        }
        let mut data = Vec::with_capacity(size);
        for plane in &frame.planes {
            data.extend_from_slice(plane.data);
        }
        Ok((
            Self {
                width: frame.width,
                height: frame.height,
                strides: frame.planes.map(|plane| plane.stride),
                lengths,
                format,
                pts: frame.pts,
            },
            data,
        ))
    }

    pub fn unpack<'a>(&self, data: &'a [u8]) -> io::Result<codec::RawFrame<'a>> {
        let mut planes = [codec::Plane::default(); 3];
        let mut remaining = data;
        for (i, plane) in planes.iter_mut().enumerate() {
            if self.lengths[i] > remaining.len() {
                return Err(invalid("truncated raw frame"));
            }
            let (pixels, rest) = remaining.split_at(self.lengths[i]);
            *plane = codec::Plane {
                data: pixels,
                stride: self.strides[i],
            };
            remaining = rest;
        }
        if !remaining.is_empty() {
            return Err(invalid("unexpected raw frame data"));
        }
        let frame = codec::RawFrame {
            width: self.width,
            height: self.height,
            planes,
            pts: self.pts,
            format: match self.format {
                Format::Bgra => codec::PixelFormat::Bgra,
                Format::Nv12 => codec::PixelFormat::Nv12,
                Format::I420 => codec::PixelFormat::I420,
            },
        };
        frame.validate().map_err(invalid)?;
        Ok(frame)
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Cursor {
    pub id: u64,
    pub width: u32,
    pub height: u32,
    pub hotspot: [i32; 2],
    pub pixels: [i32; 2],
    pub points: [f64; 2],
    pub display: Option<String>,
    pub visible: bool,
    pub xor: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Encoded {
    pub length: usize,
    pub keyframe: bool,
    pub pts: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum Response {
    Audio,
    Agent {
        status: i32,
        error: String,
    },
    Ok,
    Error(String),
    Codecs(Vec<Codec>),
    Opened {
        codecs: Vec<Codec>,
        independent_capture: bool,
        #[serde(default)]
        relative_mouse: bool,
    },
    #[cfg(any(windows, test))]
    InputOpened {
        relative_mouse: bool,
    },
    Displays(Vec<Display>),
    #[cfg(windows)]
    HardwareActivity(Option<(u64, u64)>),
    Frame(Option<Frame>),
    FrameInfo(Option<FrameInfo>),
    Cursor(Cursor),
    #[cfg(any(windows, test))]
    KvmStatus {
        locked: bool,
        secure_input: bool,
    },
    #[cfg(any(windows, test))]
    KvmCursor(Option<KvmCursor>),
    #[cfg(any(windows, test))]
    KvmDisplays(Vec<Geometry>),
    #[cfg(any(windows, test))]
    KvmEvents(Vec<KvmEvent>),
    #[cfg(any(windows, test))]
    KvmCaptureFailed {
        locked: bool,
    },
    Encoded(Vec<Encoded>),
    EncodedDisplay {
        packets: Vec<Encoded>,
        timing: EncodeTiming,
    },
    Diagnostic(String),
}

#[cfg(any(windows, target_os = "linux", test))]
pub(crate) async fn exchange_helper(
    stream: &mut (impl AsyncRead + AsyncWrite + Unpin),
    packet: &Packet<Request>,
    timeout: std::time::Duration,
    log: impl FnMut(&str),
) -> io::Result<Packet<Response>> {
    tokio::time::timeout(timeout, async {
        write(stream, packet).await?;
        read_helper_response(stream, log).await
    })
    .await
    .map_err(|_| io::Error::new(io::ErrorKind::TimedOut, "helper request timed out"))?
}

#[cfg(any(windows, target_os = "linux", test))]
pub(crate) async fn read_helper_response(
    reader: &mut (impl AsyncRead + Unpin),
    mut log: impl FnMut(&str),
) -> io::Result<Packet<Response>> {
    for _ in 0..=MAX_HELPER_DIAGNOSTICS {
        let response = read(reader).await?;
        if let Response::Diagnostic(message) = &response.message {
            if !response.blob.is_empty() {
                return Err(invalid("unexpected desktop helper diagnostic payload"));
            }
            log(message);
        } else {
            return Ok(response);
        }
    }
    Err(invalid("too many desktop helper diagnostics"))
}

#[derive(Debug, Serialize, Deserialize)]
pub enum UiCommand {
    AgentApprove {
        request_id: u64,
        method: String,
        params: serde_json::Value,
    },
    Approve {
        request_id: u64,
        name: String,
        #[serde(default)]
        controller_id: String,
        fingerprint: String,
        sas: String,
        permissions: Vec<String>,
        #[serde(default)]
        online_participants: Vec<(String, i32)>,
        #[serde(default)]
        first_contact: bool,
    },
    State {
        active: usize,
        agents: usize,
        paused: usize,
        #[serde(default)]
        controllers: Vec<(String, String)>,
    },
}

#[derive(Debug, Serialize, Deserialize)]
pub enum UiResponse {
    Approved { request_id: u64, allow: bool },
    State { disconnect: bool },
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ui_approval_serializes_first_contact_and_defaults_to_false() {
        let command = UiCommand::Approve {
            request_id: 42,
            name: "Controller".into(),
            controller_id: "example-id".into(),
            fingerprint: "fingerprint".into(),
            sas: "123456".into(),
            permissions: vec!["VIEW".into()],
            online_participants: Vec::new(),
            first_contact: true,
        };
        let mut json = serde_json::to_value(command).unwrap();
        assert_eq!(json["Approve"]["first_contact"], true);
        assert!(matches!(
            serde_json::from_value::<UiCommand>(json.clone()).unwrap(),
            UiCommand::Approve {
                first_contact: true,
                ..
            }
        ));
        json["Approve"]
            .as_object_mut()
            .unwrap()
            .remove("first_contact");
        assert!(matches!(
            serde_json::from_value::<UiCommand>(json).unwrap(),
            UiCommand::Approve {
                first_contact: false,
                ..
            }
        ));
    }

    #[tokio::test]
    async fn authenticated_helper_diagnostics_precede_the_original_response() {
        let (mut child, mut service) = tokio::io::duplex(64);
        let send = async {
            write(
                &mut child,
                &Packet::new(Response::Diagnostic("RDP first frame".into())),
            )
            .await
            .unwrap();
            write(&mut child, &Packet::new(Response::Ok)).await.unwrap();
        };
        let receive = async {
            let mut diagnostics = Vec::new();
            let reply =
                read_helper_response(&mut service, |line| diagnostics.push(line.to_owned()))
                    .await
                    .unwrap();
            assert!(matches!(reply.message, Response::Ok));
            assert_eq!(diagnostics, ["RDP first frame"]);
        };
        tokio::join!(send, receive);
    }

    #[tokio::test]
    async fn binary_payload_survives_fragmentation_and_next_message() {
        let (mut writer, mut reader) = tokio::io::duplex(7);
        let task = tokio::spawn(async move {
            let packet = Packet {
                message: Request {
                    slot: 4,
                    command: Command::Input(Input::Text("你好 😀".into())),
                },
                blob: (0..=255).collect(),
            };
            write(&mut writer, &packet).await.unwrap();
            write(&mut writer, &Packet::new(Response::Ok))
                .await
                .unwrap();
        });
        let packet: Packet<Request> = read(&mut reader).await.unwrap();
        assert_eq!(packet.blob, (0..=255).collect::<Vec<_>>());
        assert!(
            matches!(packet.message.command, Command::Input(Input::Text(text)) if text == "你好 😀")
        );
        assert!(matches!(
            read::<Response>(&mut reader).await.unwrap().message,
            Response::Ok
        ));
        task.await.unwrap();
    }

    #[tokio::test]
    async fn rejects_wrong_version_oversized_headers_and_truncation() {
        for bytes in [
            b"KDA2".to_vec(),
            [
                MAGIC.as_slice(),
                &u32::MAX.to_le_bytes(),
                &0u32.to_le_bytes(),
            ]
            .concat(),
            [
                MAGIC.as_slice(),
                &2u32.to_le_bytes(),
                &u32::MAX.to_le_bytes(),
            ]
            .concat(),
            [
                MAGIC.as_slice(),
                &10u32.to_le_bytes(),
                &0u32.to_le_bytes(),
                b"{",
            ]
            .concat(),
        ] {
            assert!(read::<Response>(&mut bytes.as_slice()).await.is_err());
        }
    }

    #[test]
    fn raw_frame_layout_and_plane_boundaries_are_validated() {
        let pixels = vec![9; 16];
        let frame = codec::RawFrame {
            width: 2,
            height: 2,
            format: codec::PixelFormat::Bgra,
            planes: [
                codec::Plane {
                    data: &pixels,
                    stride: 8,
                },
                codec::Plane::default(),
                codec::Plane::default(),
            ],
            pts: 7,
        };
        let (wire, data) = RawFrame::pack(&frame).unwrap();
        assert_eq!(wire.unpack(&data).unwrap().planes[0].data, pixels);
        assert!(wire.unpack(&data[..15]).is_err());
        let mut bad = wire;
        bad.strides[0] = 1;
        assert!(bad.unpack(&data).is_err());
    }
}
