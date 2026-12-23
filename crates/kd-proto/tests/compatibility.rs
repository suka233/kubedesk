use std::collections::BTreeSet;
use std::fs;
use std::path::PathBuf;

use kd_proto::PROTOCOL_VERSION;
use kd_proto::v1::*;
use prost::Message;

macro_rules! rendezvous {
    ($name:literal, $variant:ident, $message:expr) => {
        (
            $name,
            RendezvousMessage {
                payload: Some(rendezvous_message::Payload::$variant($message)),
            },
        )
    };
}

macro_rules! session {
    ($name:literal, $variant:ident, $message:expr) => {
        (
            $name,
            SessionMessage {
                payload: Some(session_message::Payload::$variant($message)),
            },
        )
    };
}

#[test]
fn game_fields_are_additive_and_relative_motion_preserves_signed_pixels() {
    #[derive(Clone, PartialEq, Message)]
    struct LegacyHello {
        #[prost(uint32, tag = "1")]
        protocol_version: u32,
    }
    #[derive(Clone, PartialEq, Message)]
    struct LegacyQuality {
        #[prost(enumeration = "QualityPreset", tag = "1")]
        preset: i32,
        #[prost(uint32, tag = "2")]
        target_fps: u32,
        #[prost(uint64, tag = "3")]
        max_bitrate_bps: u64,
        #[prost(bool, tag = "4")]
        automatic: bool,
    }
    #[derive(Clone, PartialEq, Message)]
    struct LegacyInput {
        #[prost(message, optional, tag = "30")]
        mouse_move: Option<MouseMove>,
    }

    let hello = Hello {
        protocol_version: PROTOCOL_VERSION,
        game_mode: true,
        relative_mouse: true,
        video_decode_feedback: true,
        ..Default::default()
    };
    let bytes = hello.encode_to_vec();
    assert_eq!(Hello::decode(bytes.as_slice()).unwrap(), hello);
    let legacy = LegacyHello::decode(bytes.as_slice()).unwrap();
    assert_eq!(legacy.protocol_version, PROTOCOL_VERSION);
    let decoded = Hello::decode(legacy.encode_to_vec().as_slice()).unwrap();
    assert!(!decoded.game_mode && !decoded.relative_mouse && !decoded.video_decode_feedback);

    let request = QualityRequest {
        preset: QualityPreset::High as i32,
        target_fps: 120,
        max_bitrate_bps: 80_000_000,
        automatic: true,
        game_mode: true,
    };
    let legacy = LegacyQuality::decode(request.encode_to_vec().as_slice()).unwrap();
    assert_eq!(
        (
            legacy.preset,
            legacy.target_fps,
            legacy.max_bitrate_bps,
            legacy.automatic
        ),
        (request.preset, 120, 80_000_000, true)
    );
    assert!(
        !QualityRequest::decode(legacy.encode_to_vec().as_slice())
            .unwrap()
            .game_mode
    );

    let motion = SessionMessage {
        payload: Some(session_message::Payload::RelativeMouseMove(
            RelativeMouseMove {
                display_id: 1_u64 << 42,
                dx: i32::MIN,
                dy: i32::MAX,
            },
        )),
    };
    let bytes = motion.encode_to_vec();
    assert_eq!(SessionMessage::decode(bytes.as_slice()).unwrap(), motion);
    assert!(
        LegacyInput::decode(bytes.as_slice())
            .unwrap()
            .mouse_move
            .is_none()
    );
    let positionless = SessionMessage {
        payload: Some(session_message::Payload::PositionlessInput(
            PositionlessInput {
                action: Some(positionless_input::Action::MouseButton(MouseButton {
                    button: MouseButtonKind::Left as i32,
                    state: KeyState::Down as i32,
                })),
            },
        )),
    };
    let bytes = positionless.encode_to_vec();
    assert_eq!(
        SessionMessage::decode(bytes.as_slice()).unwrap(),
        positionless
    );
    assert!(
        LegacyInput::decode(bytes.as_slice())
            .unwrap()
            .mouse_move
            .is_none()
    );

    let absolute = SessionMessage {
        payload: Some(session_message::Payload::MouseMove(MouseMove {
            display_id: 5,
            ..Default::default()
        })),
    };
    assert_eq!(
        LegacyInput::decode(absolute.encode_to_vec().as_slice())
            .unwrap()
            .mouse_move
            .unwrap()
            .display_id,
        5
    );
}

#[test]
fn a_legacy_auth_result_reader_ignores_the_reason_of_a_refusal() {
    #[derive(Clone, PartialEq, prost::Message)]
    struct LegacyAuthResult {
        #[prost(int32, tag = "1")]
        status: i32,
        #[prost(int32, repeated, tag = "2")]
        granted_permissions: Vec<i32>,
    }
    let denial = AuthResult {
        status: AuthStatus::Denied as i32,
        granted_permissions: Vec::new(),
        desktop_unavailable: DesktopUnavailable::WaylandSignIn as i32,
        not_permitted: true,
    };
    let old = LegacyAuthResult::decode(denial.encode_to_vec().as_slice()).unwrap();
    assert_eq!(old.status, AuthStatus::Denied as i32);
    assert!(old.granted_permissions.is_empty());
    let decoded = AuthResult::decode(old.encode_to_vec().as_slice()).unwrap();
    assert_eq!(
        decoded.desktop_unavailable,
        DesktopUnavailable::Unspecified as i32
    );
    assert!(!decoded.not_permitted);
}

#[test]
fn a_legacy_video_reader_preserves_the_access_unit_with_timing_present() {
    #[derive(Clone, PartialEq, prost::Message)]
    struct LegacyFrame {
        #[prost(uint64, tag = "4")]
        pts_us: u64,
        #[prost(bytes = "vec", tag = "7")]
        data: Vec<u8>,
    }

    #[derive(Clone, PartialEq, prost::Message)]
    struct PreviouslyMeasuredFrame {
        #[prost(message, optional, tag = "9")]
        timing: Option<LegacyTiming>,
    }

    #[derive(Clone, PartialEq, prost::Message)]
    struct LegacyTiming {
        #[prost(fixed64, tag = "1")]
        capture_ready_us: u64,
        #[prost(fixed64, tag = "2")]
        encode_started_us: u64,
        #[prost(fixed64, tag = "3")]
        encoded_us: u64,
        #[prost(fixed64, optional, tag = "4")]
        send_started_us: Option<u64>,
        #[prost(uint64, tag = "6")]
        sequence: u64,
    }

    let measured = VideoFrame {
        pts_us: 31,
        data: vec![4, 5, 6],
        timing: Some(VideoFrameTiming {
            capture_ready_us: 18,
            encode_started_us: 20,
            encoded_us: 27,
            send_started_us: Some(30),
            sequence: 1,
            encode_stages: Some(VideoEncodeStages {
                color_conversion_us: 1,
                input_sample_us: 2,
                codec_processing_us: 3,
                other_us: 1,
            }),
            dxgi_capture_stages: Some(DxgiCaptureStages {
                acquire_wait_us: 7,
                staging_copy_us: 0,
                map_us: 4,
                cpu_and_pointer_us: 5,
            }),
            ..Default::default()
        }),
        ..Default::default()
    };
    let legacy = LegacyFrame::decode(measured.encode_to_vec().as_slice()).unwrap();
    assert_eq!(legacy.pts_us, measured.pts_us);
    assert_eq!(legacy.data, measured.data);
    let restored = VideoFrame::decode(legacy.encode_to_vec().as_slice()).unwrap();
    assert_eq!(restored.pts_us, measured.pts_us);
    assert_eq!(restored.data, measured.data);
    assert!(restored.timing.is_none());

    let bytes = measured.encode_to_vec();
    assert_eq!(VideoFrame::decode(bytes.as_slice()).unwrap(), measured);
    let previous = PreviouslyMeasuredFrame::decode(bytes.as_slice()).unwrap();
    assert_eq!(previous.timing.as_ref().unwrap().encoded_us, 27);
    assert_eq!(previous.timing.as_ref().unwrap().send_started_us, Some(30));
    let restored = VideoFrame::decode(previous.encode_to_vec().as_slice()).unwrap();
    let mut timing = measured.timing.unwrap();
    timing.encode_stages = None;
    timing.dxgi_capture_stages = None;
    assert_eq!(restored.timing, Some(timing));
}

fn capabilities() -> Capabilities {
    Capabilities {
        codecs: vec![Codec::Av1 as i32, Codec::Vp9 as i32],
        channels: vec![0, 1, 2, 3, 4, 5, 6, 7, 9],
        features: vec![Feature::FilesClipboard as i32, Feature::TextInput as i32],
    }
}

fn candidate() -> AddressCandidate {
    AddressCandidate {
        address: "192.0.2.10".into(),
        port: 443,
    }
}

fn file_entry() -> FileEntry {
    FileEntry {
        name: "sample.txt".into(),
        size: 4096,
        modified_unix_ms: Some(1_700_000_000_000),
        relative_path: "sample.txt".into(),
        kind: FileKind::Regular as i32,
    }
}

fn hello() -> Hello {
    Hello {
        protocol_version: PROTOCOL_VERSION,
        product_version: "0.1.0".into(),
        platform: Platform::Linux as i32,
        capabilities: Some(capabilities()),
        requested_permissions: vec![Permission::View as i32, Permission::Input as i32],
        ..Default::default()
    }
}

fn rendezvous_samples() -> Vec<(&'static str, RendezvousMessage)> {
    vec![
        rendezvous!(
            "register",
            Register,
            Register {
                id: "Device_01".into(),
                ed25519_public_key: vec![1; 32],
                device_name: "Example device".into(),
                platform: Platform::Linux as i32,
                local_candidates: vec![candidate()],
                capabilities: Some(capabilities()),
                nat_hint: NatHint::Cone as i32,
                ..Default::default()
            }
        ),
        rendezvous!(
            "register_result",
            RegisterResult,
            RegisterResult {
                status: RegisterStatus::Success as i32,
                observed_candidate: Some(candidate()),
                id: String::new(),
            }
        ),
        rendezvous!(
            "register_id_taken",
            RegisterResult,
            RegisterResult {
                status: RegisterStatus::IdTaken as i32,
                observed_candidate: None,
                id: String::new(),
            }
        ),
        rendezvous!("heartbeat", Heartbeat, Heartbeat {}),
        rendezvous!(
            "connect_request",
            ConnectRequest,
            ConnectRequest {
                target_id: "Device_01".into(),
                candidates: vec![candidate()],
                ..Default::default()
            }
        ),
        rendezvous!(
            "connect_plan",
            ConnectPlan,
            ConnectPlan {
                token: vec![42; 16],
                device_public_key: vec![1; 32],
                device_candidates: vec![candidate()],
                relay_endpoints: vec![
                    RelayEndpoint {
                        transport: TransportKind::Quic as i32,
                        address: "192.0.2.20:443".into(),
                    },
                    RelayEndpoint {
                        transport: TransportKind::WebSocket as i32,
                        address: "wss://example.com/relay".into(),
                    },
                ],
                ..Default::default()
            }
        ),
        rendezvous!(
            "incoming_connection",
            IncomingConnection,
            IncomingConnection {
                token: vec![42; 16],
                controller_public_key: vec![2; 32],
                controller_candidates: vec![candidate()],
                controller_id: "Controller_01".into(),
                controller_name: "Example controller".into(),
                ..Default::default()
            }
        ),
        rendezvous!(
            "connect_error",
            ConnectError,
            ConnectError {
                code: ConnectErrorCode::Offline as i32,
            }
        ),
        rendezvous!(
            "relay_bind",
            RelayBind,
            RelayBind {
                token: vec![42; 16],
                role: PeerRole::Controller as i32,
            }
        ),
        rendezvous!("relay_bound", RelayBound, RelayBound {}),
    ]
}

fn control_samples() -> Vec<(&'static str, RendezvousMessage)> {
    vec![
        rendezvous!(
            "session_report",
            SessionReport,
            SessionReport {
                session_id: "example-session".into(),
                ended: true,
                path: "direct".into(),
                bytes: 4096,
                ..Default::default()
            }
        ),
        rendezvous!(
            "terminate_session",
            TerminateSession,
            TerminateSession {
                session_id: "example-session".into(),
                reason: "administrator".into()
            }
        ),
        rendezvous!(
            "policy_update",
            PolicyUpdate,
            PolicyUpdate {
                policy_json: "{\"require_approval\":true}".into()
            }
        ),
        rendezvous!(
            "device_claim",
            DeviceClaim,
            DeviceClaim {
                code: "12345678".into()
            }
        ),
        rendezvous!(
            "authorized_request",
            ConnectRequest,
            ConnectRequest {
                target_id: "Device_01".into(),
                connect_code: "example-code".into(),
                ..Default::default()
            }
        ),
        rendezvous!(
            "identified_plan",
            ConnectPlan,
            ConnectPlan {
                token: vec![42; 16],
                session_id: "example-session".into(),
                ..Default::default()
            }
        ),
        rendezvous!(
            "authorized_incoming",
            IncomingConnection,
            IncomingConnection {
                token: vec![42; 16],
                controller_public_key: vec![2; 32],
                server_authorized: true,
                scopes: vec!["view".into(), "input".into()],
                session_id: "example-session".into(),
                ..Default::default()
            }
        ),
        rendezvous!(
            "register_metadata",
            Register,
            Register {
                id: "Device_01".into(),
                os_version: "1.0".into(),
                app_version: "0.1.0".into(),
                ..Default::default()
            }
        ),
        rendezvous!(
            "register_rejected",
            RegisterResult,
            RegisterResult {
                status: RegisterStatus::Rejected as i32,
                ..Default::default()
            }
        ),
    ]
}

fn session_samples() -> Vec<(&'static str, SessionMessage)> {
    vec![
        session!("hello", Hello, hello()),
        session!(
            "auth_choice",
            AuthChoice,
            AuthChoice {
                method: AuthMethod::LocalApproval as i32
            }
        ),
        session!(
            "auth_challenge",
            AuthChallenge,
            AuthChallenge {
                methods: vec![
                    AuthMethod::PasswordPake as i32,
                    AuthMethod::LocalApproval as i32,
                ],
                argon2: Some(Argon2Parameters {
                    salt: vec![3; 16],
                    memory_kib: 19456,
                    iterations: 2,
                    parallelism: 1,
                }),
                require_all: true,
                passwords: vec![],
                lost_session_end: None,
            }
        ),
        session!(
            "auth_pake",
            AuthPake,
            AuthPake {
                data: vec![4; 33],
                password_kind: 0
            }
        ),
        session!(
            "auth_confirm",
            AuthConfirm,
            AuthConfirm { value: vec![5; 32] }
        ),
        session!(
            "auth_approval_pending",
            AuthApprovalPending,
            AuthApprovalPending {
                timeout_seconds: 30
            }
        ),
        session!(
            "auth_result",
            AuthResult,
            AuthResult {
                status: AuthStatus::Success as i32,
                granted_permissions: vec![Permission::View as i32],
                desktop_unavailable: 0,
                not_permitted: false,
            }
        ),
        session!(
            "auth_failed",
            AuthResult,
            AuthResult {
                status: AuthStatus::InvalidCredentials as i32,
                granted_permissions: vec![],
                desktop_unavailable: 0,
                not_permitted: false,
            }
        ),
        session!(
            "permissions",
            Permissions,
            Permissions {
                granted_permissions: vec![Permission::View as i32, Permission::Input as i32],
            }
        ),
        session!(
            "display_list",
            DisplayList,
            DisplayList {
                displays: vec![Display {
                    id: 7,
                    name: "Example display".into(),
                    width: 1920,
                    height: 1080,
                    scale: 1.5,
                    x: -1920,
                    y: 120,
                    primary: true,
                    ..Default::default()
                }],
                ..Default::default()
            }
        ),
        session!(
            "select_display",
            SelectDisplay,
            SelectDisplay { display_id: 7 }
        ),
        session!(
            "quality_request",
            QualityRequest,
            QualityRequest {
                preset: QualityPreset::Balanced as i32,
                target_fps: 60,
                max_bitrate_bps: 8_000_000,
                automatic: true,
                game_mode: false,
            }
        ),
        session!(
            "keyframe_request",
            KeyframeRequest,
            KeyframeRequest { display_id: 7 }
        ),
        session!(
            "ping",
            Ping,
            Ping {
                timestamp_us: 123456,
                ..Default::default()
            }
        ),
        session!(
            "pong",
            Pong,
            Pong {
                timestamp_us: 123456
            }
        ),
        session!(
            "close",
            Close,
            Close {
                reason: CloseReason::Normal as i32,
                ..Default::default()
            }
        ),
        session!(
            "video_frame",
            VideoFrame,
            VideoFrame {
                display_id: 7,
                codec: Codec::Av1 as i32,
                keyframe: true,
                pts_us: 123456,
                width: 1920,
                height: 1080,
                data: b"encoded-frame".to_vec(),
                workspace_input_id: 0,
                timing: None,
                layout_generation: 0,
            }
        ),
        session!(
            "video_feedback",
            VideoFeedback,
            VideoFeedback {
                display_id: 7,
                decode_delay_us: 1200,
                dropped_frames: 2,
                suggested_bitrate_bps: 6_000_000,
                rejected_codec: None,
                preferred_codec: None,
            }
        ),
        session!(
            "mouse_move",
            MouseMove,
            MouseMove {
                display_id: 7,
                x: 512,
                y: 384
            }
        ),
        session!(
            "mouse_button",
            MouseButton,
            MouseButton {
                button: MouseButtonKind::Left as i32,
                state: KeyState::Down as i32,
            }
        ),
        session!(
            "mouse_wheel",
            MouseWheel,
            MouseWheel {
                delta_x: -0.5,
                delta_y: 3.0,
                unit: WheelUnit::Line as i32,
                phase: None,
                momentum: None,
            }
        ),
        session!(
            "mouse_wheel_phase",
            MouseWheel,
            MouseWheel {
                delta_x: 2.25,
                delta_y: -0.75,
                unit: WheelUnit::Pixel as i32,
                phase: Some(ScrollPhase::Changed as i32),
                momentum: None,
            }
        ),
        session!(
            "mouse_wheel_momentum",
            MouseWheel,
            MouseWheel {
                delta_x: 0.0,
                delta_y: 0.0,
                unit: WheelUnit::Pixel as i32,
                phase: None,
                momentum: Some(MomentumPhase::Ended as i32),
            }
        ),
        session!(
            "key_event",
            KeyEvent,
            KeyEvent {
                usage_code: 0x04,
                state: KeyState::Down as i32,
                modifiers: KeyModifier::LeftControl as u32 | KeyModifier::LeftShift as u32,
                character: Some("A".into()),
                mode: KeyMode::Mapped as i32,
            }
        ),
        session!(
            "text_input",
            TextInput,
            TextInput {
                text: "你好🙂".into()
            }
        ),
        session!(
            "cursor_shape",
            CursorShape,
            CursorShape {
                id: 9,
                hotspot_x: 1,
                hotspot_y: 0,
                width: 2,
                height: 1,
                rgba: vec![255, 255, 255, 255, 0, 0, 0, 0],
                xor_mask: vec![],
            }
        ),
        session!(
            "cursor_position",
            CursorPosition,
            CursorPosition {
                display_id: 7,
                x: 512,
                y: 384,
                external_move: false,
            }
        ),
        session!("cursor_hidden", CursorHidden, CursorHidden {}),
        session!(
            "clipboard_offer",
            ClipboardOffer,
            ClipboardOffer {
                sequence: 11,
                formats: vec![ClipboardFormat::Text as i32, ClipboardFormat::Files as i32],
                files: vec![file_entry()],
            }
        ),
        session!(
            "clipboard_request",
            ClipboardRequest,
            ClipboardRequest {
                sequence: 11,
                format: ClipboardFormat::Text as i32
            }
        ),
        session!(
            "clipboard_data",
            ClipboardData,
            ClipboardData {
                alt_text: String::new(),
                sequence: 11,
                format: ClipboardFormat::Text as i32,
                content: Some(clipboard_data::Content::Data(b"hello".to_vec())),
            }
        ),
        session!(
            "clipboard_file_reference",
            ClipboardData,
            ClipboardData {
                alt_text: String::new(),
                sequence: 11,
                format: ClipboardFormat::Files as i32,
                content: Some(clipboard_data::Content::FileTransfer(
                    FileTransferReference {
                        request_id: 2,
                        file_index: 0,
                    }
                )),
            }
        ),
        session!(
            "list_dir",
            ListDir,
            ListDir {
                request_id: 2,
                path: "docs".into()
            }
        ),
        session!(
            "dir_listing",
            DirListing,
            DirListing {
                request_id: 2,
                entries: vec![file_entry()],
                complete: true
            }
        ),
        session!(
            "stat",
            Stat,
            Stat {
                request_id: 4,
                path: "docs/sample.txt".into()
            }
        ),
        session!(
            "stat_result",
            StatResult,
            StatResult {
                request_id: 4,
                entry: Some(file_entry())
            }
        ),
        session!(
            "open_read",
            OpenRead,
            OpenRead {
                request_id: 6,
                path: "docs/sample.txt".into(),
                offset: 1024,
                ..Default::default()
            }
        ),
        session!(
            "open_write",
            OpenWrite,
            OpenWrite {
                request_id: 8,
                path: "docs/sample.txt".into(),
                total_size: 4096,
                resume_offset: 1024,
                conflict_policy: ConflictPolicy::Rename as i32,
            }
        ),
        session!(
            "file_ack",
            FileAck,
            FileAck {
                request_id: 8,
                path: "docs/sample-2.txt".into(),
                offset: 1024,
                skipped: false,
                ..Default::default()
            }
        ),
        session!(
            "file_chunk",
            FileChunk,
            FileChunk {
                request_id: 8,
                offset: 1024,
                data: b"file".to_vec()
            }
        ),
        session!(
            "file_done",
            FileDone,
            FileDone {
                request_id: 8,
                algorithm: ChecksumAlgorithm::Blake3 as i32,
                checksum: vec![6; 32]
            }
        ),
        session!(
            "mkdir",
            Mkdir,
            Mkdir {
                request_id: 10,
                path: "docs/new".into()
            }
        ),
        session!(
            "remove",
            Remove,
            Remove {
                request_id: 12,
                path: "docs/new".into(),
                recursive: true
            }
        ),
        session!(
            "rename",
            Rename,
            Rename {
                request_id: 14,
                from_path: "docs/old".into(),
                to_path: "docs/new".into()
            }
        ),
        session!(
            "file_error",
            FileError,
            FileError {
                request_id: 14,
                code: FileErrorCode::AlreadyExists as i32
            }
        ),
        session!(
            "term_open",
            TermOpen,
            TermOpen {
                shell: "sh".into(),
                rows: 24,
                columns: 80
            }
        ),
        session!(
            "term_data",
            TermData,
            TermData {
                data: b"hello\r\n".to_vec()
            }
        ),
        session!(
            "term_resize",
            TermResize,
            TermResize {
                rows: 40,
                columns: 120
            }
        ),
        session!("term_exit", TermExit, TermExit { exit_code: -1 }),
        session!(
            "tunnel_open",
            TunnelOpen,
            TunnelOpen {
                host: "example.com".into(),
                port: 443
            }
        ),
        session!(
            "tunnel_result",
            TunnelResult,
            TunnelResult {
                status: TunnelStatus::Success as i32
            }
        ),
        session!(
            "chat_message",
            ChatMessage,
            ChatMessage {
                text: "Hello!".into()
            }
        ),
        session!("audio", Audio, Audio::default()),
        session!("agent", Agent, Agent::default()),
    ]
}

fn fixture_directory() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/v1")
}

fn read_fixture(name: &str) -> Vec<u8> {
    fs::read(fixture_directory().join(format!("{name}.bin"))).unwrap()
}

fn varint(mut value: u64, output: &mut Vec<u8>) {
    while value >= 0x80 {
        output.push(value as u8 | 0x80);
        value >>= 7;
    }
    output.push(value as u8);
}

fn length_delimited_field(tag: u32, payload: &[u8]) -> Vec<u8> {
    let mut output = Vec::new();
    varint(u64::from(tag) << 3 | 2, &mut output);
    varint(payload.len() as u64, &mut output);
    output.extend_from_slice(payload);
    output
}

fn evolution_samples() -> Vec<(&'static str, Vec<u8>)> {
    let mut evolved_hello = hello().encode_to_vec();
    varint(200 << 3, &mut evolved_hello);
    varint(42, &mut evolved_hello);
    let mut session = length_delimited_field(1, &evolved_hello);
    session.extend(length_delimited_field(250, b"future payload"));

    let mut rendezvous = rendezvous_samples()[0].1.encode_to_vec();
    rendezvous.extend(length_delimited_field(250, b"future payload"));
    vec![
        ("session_unknown_fields", session),
        ("rendezvous_unknown_fields", rendezvous),
        (
            "session_unknown_payload",
            length_delimited_field(250, b"future payload"),
        ),
        (
            "rendezvous_unknown_payload",
            length_delimited_field(250, b"future payload"),
        ),
    ]
}

#[test]
fn decodes_frozen_rendezvous_fixtures_and_checks_every_field() {
    for (name, expected) in rendezvous_samples().into_iter().chain(control_samples()) {
        let wire = read_fixture(name);
        assert_eq!(
            RendezvousMessage::decode(wire.as_slice()).unwrap(),
            expected,
            "{name}"
        );
        assert_eq!(
            expected.encode_to_vec(),
            wire,
            "wire format changed: {name}"
        );
    }
}

#[test]
fn decodes_frozen_session_fixtures_and_checks_every_field() {
    for (name, expected) in session_samples() {
        let wire = read_fixture(name);
        assert_eq!(
            SessionMessage::decode(wire.as_slice()).unwrap(),
            expected,
            "{name}"
        );
        assert_eq!(
            expected.encode_to_vec(),
            wire,
            "wire format changed: {name}"
        );
    }
}

#[test]
fn video_feedback_encodes_rejected_codec_at_tag_840() {
    let feedback = VideoFeedback {
        display_id: 7,
        rejected_codec: Some(Codec::H264 as i32),
        ..Default::default()
    };
    let mut bytes = vec![0x08, 7];
    varint(840 << 3, &mut bytes);
    varint(Codec::H264 as u64, &mut bytes);
    assert_eq!(feedback.encode_to_vec(), bytes);
    assert_eq!(VideoFeedback::decode(bytes.as_slice()).unwrap(), feedback);
}

#[test]
fn video_feedback_preserves_preferred_codec_presence_at_tag_841() {
    assert_eq!(Feature::VideoCodecSwitch as i32, 27);
    for codec in [Codec::Unspecified, Codec::H265] {
        let feedback = VideoFeedback {
            preferred_codec: Some(codec as i32),
            ..Default::default()
        };
        let mut bytes = Vec::new();
        varint(841 << 3, &mut bytes);
        varint(codec as u64, &mut bytes);
        assert_eq!(feedback.encode_to_vec(), bytes);
        assert_eq!(VideoFeedback::decode(bytes.as_slice()).unwrap(), feedback);
    }
    assert!(VideoFeedback::default().encode_to_vec().is_empty());
}

#[test]
fn pause_video_uses_its_own_tags_and_older_peers_skip_it() {
    let pause = SessionMessage {
        payload: Some(session_message::Payload::PauseVideo(PauseVideo {
            paused: true,
        })),
    };
    let mut body = Vec::new();
    varint(1052 << 3, &mut body);
    varint(1, &mut body);
    let mut bytes = Vec::new();
    varint(1051 << 3 | 2, &mut bytes);
    varint(body.len() as u64, &mut bytes);
    bytes.extend(body);
    assert_eq!(pause.encode_to_vec(), bytes);
    assert_eq!(SessionMessage::decode(bytes.as_slice()).unwrap(), pause);
    let legacy = LegacyWheelEnvelope::decode(bytes.as_slice()).unwrap();
    assert!(legacy.wheel.is_none());

    let hello = Hello {
        video_pause: true,
        ..Default::default()
    };
    let mut bytes = Vec::new();
    varint(1050 << 3, &mut bytes);
    varint(1, &mut bytes);
    assert_eq!(hello.encode_to_vec(), bytes);
}

// The original schema's Input envelope and wheel fields. Prost skips tags
// this schema does not know, just as an already deployed reader would.
#[derive(prost::Message)]
struct LegacyWheelEnvelope {
    #[prost(message, optional, tag = "32")]
    wheel: Option<LegacyWheel>,
}

#[derive(prost::Message)]
struct LegacyWheel {
    #[prost(double, tag = "1")]
    delta_x: f64,
    #[prost(double, tag = "2")]
    delta_y: f64,
    #[prost(enumeration = "WheelUnit", tag = "3")]
    unit: i32,
}

#[test]
fn wheel_phases_preserve_deltas_for_legacy_readers() {
    use session_message::Payload;

    let legacy = read_fixture("mouse_wheel");
    let Some(Payload::MouseWheel(decoded)) =
        SessionMessage::decode(legacy.as_slice()).unwrap().payload
    else {
        panic!("expected wheel");
    };
    assert_eq!((decoded.phase, decoded.momentum), (None, None));
    assert_eq!((decoded.delta_x, decoded.delta_y), (-0.5, 3.0));
    assert_eq!(decoded.unit(), WheelUnit::Line);

    for (phase, momentum) in [
        (Some(ScrollPhase::Began), None),
        (Some(ScrollPhase::Changed), None),
        (Some(ScrollPhase::Ended), None),
        (Some(ScrollPhase::Cancelled), None),
        (None, Some(MomentumPhase::Began)),
        (None, Some(MomentumPhase::Continued)),
        (None, Some(MomentumPhase::Ended)),
    ] {
        let wheel = MouseWheel {
            delta_x: -0.75,
            delta_y: 1.25,
            unit: WheelUnit::Pixel as i32,
            phase: phase.map(|value| value as i32),
            momentum: momentum.map(|value| value as i32),
        };
        let message = SessionMessage {
            payload: Some(Payload::MouseWheel(wheel)),
        };
        let bytes = message.encode_to_vec();
        assert_eq!(SessionMessage::decode(bytes.as_slice()).unwrap(), message);
        let old = LegacyWheelEnvelope::decode(bytes.as_slice())
            .unwrap()
            .wheel
            .unwrap();
        assert_eq!(
            (old.delta_x, old.delta_y, old.unit),
            (-0.75, 1.25, WheelUnit::Pixel as i32)
        );
    }
}

#[test]
fn unknown_fields_and_oneof_branches_do_not_break_known_payloads() {
    assert_eq!(
        SessionMessage::decode(read_fixture("session_unknown_fields").as_slice()).unwrap(),
        SessionMessage {
            payload: Some(session_message::Payload::Hello(hello()))
        }
    );
    assert_eq!(
        RendezvousMessage::decode(read_fixture("rendezvous_unknown_fields").as_slice()).unwrap(),
        rendezvous_samples()[0].1
    );
    assert_eq!(
        SessionMessage::decode(read_fixture("session_unknown_payload").as_slice())
            .unwrap()
            .payload,
        None
    );
    assert_eq!(
        RendezvousMessage::decode(read_fixture("rendezvous_unknown_payload").as_slice())
            .unwrap()
            .payload,
        None
    );
}

#[test]
fn registration_session_list_is_a_separate_backward_compatible_payload() {
    #[derive(Clone, PartialEq, Message)]
    struct LegacyRegistrationEnvelope {
        #[prost(message, optional, tag = "1")]
        register: Option<Register>,
    }

    let register = rendezvous_samples()[0].1.clone();
    for (active_session_ids, expected_bytes) in [
        (
            vec!["one".into(), "two".into()],
            &b"\x72\x0a\x0a\x03one\x0a\x03two"[..],
        ),
        (vec![], &b"\x72\x00"[..]),
    ] {
        let message = RendezvousMessage {
            payload: Some(rendezvous_message::Payload::RegistrationSessions(
                RegistrationSessions { active_session_ids },
            )),
        };
        let bytes = message.encode_to_vec();
        assert_eq!(bytes, expected_bytes);
        assert_eq!(
            RendezvousMessage::decode(bytes.as_slice()).unwrap(),
            message
        );
        assert!(
            LegacyRegistrationEnvelope::decode(bytes.as_slice())
                .unwrap()
                .register
                .is_none()
        );
    }
    assert!(
        LegacyRegistrationEnvelope::decode(register.encode_to_vec().as_slice())
            .unwrap()
            .register
            .is_some()
    );
}

#[test]
fn unknown_enum_values_survive_decoding_without_becoming_known_capabilities() {
    let future = Hello {
        platform: 999,
        capabilities: Some(Capabilities {
            codecs: vec![999],
            channels: vec![999],
            features: vec![999],
        }),
        requested_permissions: vec![999],
        ..hello()
    };
    let decoded = Hello::decode(future.encode_to_vec().as_slice()).unwrap();
    assert_eq!(decoded, future);
    let capabilities = decoded.capabilities.unwrap();
    let negotiated = kd_proto::negotiate_capabilities(&capabilities, &capabilities);
    assert_eq!(negotiated.codec, None);
    assert!(negotiated.channels.is_empty());
    assert!(negotiated.features.is_empty());
}

#[test]
fn pending_approval_has_a_distinct_connection_error_value() {
    let wire = [0x08, 0x05];
    let error = ConnectError::decode(wire.as_slice()).unwrap();
    assert_eq!(error.code(), ConnectErrorCode::PendingApproval);
    assert_eq!(error.encode_to_vec(), wire);
    assert_eq!(ConnectErrorCode::Rejected as i32, 3);
}

#[test]
fn platform_rejections_keep_distinct_wire_values() {
    for (value, status) in [
        (7, RegisterStatus::Blocked),
        (8, RegisterStatus::RateLimited),
    ] {
        let wire = [0x08, value];
        let result = RegisterResult::decode(wire.as_slice()).unwrap();
        assert_eq!(result.status(), status);
        assert_eq!(result.encode_to_vec(), wire);
        assert!(result.status > RegisterStatus::Rejected as i32);
    }
    for (value, code) in [
        (6, ConnectErrorCode::Blocked),
        (7, ConnectErrorCode::RateLimited),
    ] {
        let wire = [0x08, value];
        let error = ConnectError::decode(wire.as_slice()).unwrap();
        assert_eq!(error.code(), code);
        assert_eq!(error.encode_to_vec(), wire);
        assert!(error.code > ConnectErrorCode::PendingApproval as i32);
    }
}

#[test]
fn fixture_inventory_matches_the_reproducible_generator() {
    let expected: BTreeSet<_> = rendezvous_samples()
        .into_iter()
        .chain(control_samples())
        .map(|(name, _)| format!("{name}.bin"))
        .chain(
            session_samples()
                .into_iter()
                .map(|(name, _)| format!("{name}.bin")),
        )
        .chain(
            evolution_samples()
                .into_iter()
                .map(|(name, _)| format!("{name}.bin")),
        )
        .collect();
    let actual: BTreeSet<_> = fs::read_dir(fixture_directory())
        .unwrap()
        .map(|entry| entry.unwrap().file_name().into_string().unwrap())
        .filter(|name| name.ends_with(".bin"))
        .collect();
    assert_eq!(actual, expected);
    for (name, expected) in evolution_samples() {
        assert_eq!(
            read_fixture(name),
            expected,
            "evolution fixture changed: {name}"
        );
    }
}

/// Regenerate intentionally when establishing a new version's wire fixtures.
#[test]
#[ignore = "rewrites the version-one wire fixtures; run explicitly"]
fn generate_v1_fixtures() {
    let directory = fixture_directory();
    fs::create_dir_all(&directory).unwrap();
    for (name, message) in rendezvous_samples() {
        fs::write(
            directory.join(format!("{name}.bin")),
            message.encode_to_vec(),
        )
        .unwrap();
    }
    for (name, message) in session_samples() {
        fs::write(
            directory.join(format!("{name}.bin")),
            message.encode_to_vec(),
        )
        .unwrap();
    }
    for (name, wire) in evolution_samples() {
        fs::write(directory.join(format!("{name}.bin")), wire).unwrap();
    }
}

/// Writes only the additive control-message samples, leaving existing bytes intact.
#[test]
#[ignore = "writes the additive control-message fixtures; run explicitly"]
fn generate_control_fixtures() {
    for (name, message) in control_samples() {
        fs::write(
            fixture_directory().join(format!("{name}.bin")),
            message.encode_to_vec(),
        )
        .unwrap();
    }
}
