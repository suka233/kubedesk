use bytes::BytesMut;
use kd_crypto::{
    ChannelType, DatagramOpener, DatagramSealer, EstablishedSession, MAX_PLAINTEXT_LEN,
    StreamOpener, StreamPreamble, StreamSealer,
};
use kd_proto::{
    framing::{decode_message, encode_message},
    v1::{SessionMessage, session_message::Payload},
};

use crate::{Error, Result, Role};

/// Owns the unique stream-ID and datagram derivation contexts for one handshake.
pub struct Channels {
    session: EstablishedSession,
    next: Option<u64>,
}

impl Channels {
    #[cfg(feature = "runtime")]
    pub(crate) fn recovery_material(&mut self) -> Result<Vec<u8>> {
        let preamble = StreamPreamble::new(u64::MAX - 1, ChannelType::Agent);
        let (mut sealer, _) = if self.session.role() == Role::Controller {
            self.session.open_stream(preamble)?
        } else {
            self.session.accept_stream(preamble)?
        };
        // This dedicated key is never used for traffic. Its output remains secret
        // and is carried inside a separate encrypted Control record.
        Ok(sealer.seal(b"kd-session-recovery-material-v1")?)
    }
    /// Reserves Control stream zero; it continues on the physical handshake stream.
    pub fn new(mut session: EstablishedSession) -> Result<(Self, MessageEncoder, MessageDecoder)> {
        let role = session.role();
        let preamble = StreamPreamble::new(0, ChannelType::Control);
        let (sealer, opener) = match role {
            Role::Controller => session.open_stream(preamble)?,
            Role::Device => session.accept_stream(preamble)?,
        };
        Ok((
            Self {
                session,
                next: Some(if role == Role::Controller { 2 } else { 1 }),
            },
            MessageEncoder {
                sealer,
                kind: ChannelType::Control,
            },
            MessageDecoder::new(opener, ChannelType::Control),
        ))
    }

    /// Allocates a fresh local ID, independent of transport stream arrival order.
    pub fn open(
        &mut self,
        kind: ChannelType,
    ) -> Result<(StreamPreamble, MessageEncoder, MessageDecoder)> {
        if kind == ChannelType::Control {
            return Err(Error::Protocol("duplicate control channel"));
        }
        let id = self.next.ok_or(Error::Protocol("stream IDs exhausted"))?;
        self.next = id.checked_add(2);
        let preamble = StreamPreamble::new(id, kind);
        let (sealer, opener) = self.session.open_stream(preamble)?;
        Ok((
            preamble,
            MessageEncoder { sealer, kind },
            MessageDecoder::new(opener, kind),
        ))
    }

    /// Checks ID parity and reuse even for unknown types. `None` requests stream RESET.
    pub fn accept(
        &mut self,
        bytes: [u8; 12],
    ) -> Result<Option<(ChannelType, MessageEncoder, MessageDecoder)>> {
        let id = u64::from_be_bytes(bytes[..8].try_into().expect("fixed preamble"));
        let raw_kind = u32::from_be_bytes(bytes[8..].try_into().expect("fixed preamble"));
        let Ok(kind) = ChannelType::try_from(raw_kind) else {
            self.session.reject_stream(id)?;
            return Ok(None);
        };
        if kind == ChannelType::Control {
            return Err(Error::Protocol("duplicate control channel"));
        }
        let preamble = StreamPreamble::from_bytes(bytes)?;
        let (sealer, opener) = self.session.accept_stream(preamble)?;
        Ok(Some((
            kind,
            MessageEncoder { sealer, kind },
            MessageDecoder::new(opener, kind),
        )))
    }

    /// Creates the sole pair of datagram contexts for this session.
    pub fn datagrams(&mut self) -> Result<(DatagramSealer, DatagramOpener)> {
        let outgoing = self.session.outgoing_direction();
        let incoming = self.session.incoming_direction();
        Ok((
            DatagramSealer::new(&mut self.session, outgoing)?,
            DatagramOpener::new(&mut self.session, incoming)?,
        ))
    }
}

/// Encodes complete protobuf messages as one or more authenticated records.
pub struct MessageEncoder {
    sealer: StreamSealer,
    kind: ChannelType,
}

impl MessageEncoder {
    #[cfg(feature = "runtime")]
    pub(crate) fn seal_setup(&mut self, bytes: &[u8]) -> Result<Vec<u8>> {
        Ok(self.sealer.seal(bytes)?)
    }
    /// Encrypts tunnel bytes without protobuf framing after TunnelResult success.
    pub fn encode_raw(&mut self, bytes: &[u8]) -> Result<Vec<Vec<u8>>> {
        if self.kind != ChannelType::Tunnel {
            return Err(Error::Protocol("raw bytes require a tunnel"));
        }
        bytes
            .chunks(MAX_PLAINTEXT_LEN)
            .map(|chunk| self.sealer.seal(chunk).map_err(Into::into))
            .collect()
    }
    /// Validates message/channel association before advancing any nonce.
    pub fn encode(&mut self, message: &SessionMessage) -> Result<Vec<Vec<u8>>> {
        validate_channel(self.kind, message)?;
        let mut plaintext = BytesMut::new();
        encode_message(message, &mut plaintext)?;
        plaintext
            .chunks(MAX_PLAINTEXT_LEN)
            .map(|chunk| self.sealer.seal(chunk).map_err(Into::into))
            .collect()
    }
}

/// Incremental, bounded decryption and cross-record protobuf reassembly.
pub struct MessageDecoder {
    opener: StreamOpener,
    kind: ChannelType,
    records: Vec<u8>,
    plaintext: BytesMut,
    failed: bool,
}

impl MessageDecoder {
    #[cfg(feature = "runtime")]
    pub(crate) fn open_setup(&mut self, bytes: &[u8]) -> Result<Vec<u8>> {
        Ok(self.opener.open(bytes)?)
    }
    /// Drains authenticated tunnel bytes, including bytes buffered after its result.
    pub fn next_raw(&mut self) -> Result<Option<Vec<u8>>> {
        if self.kind != ChannelType::Tunnel || self.failed {
            return Err(Error::Protocol("raw bytes require an active tunnel"));
        }
        Ok((!self.plaintext.is_empty()).then(|| self.plaintext.split().to_vec()))
    }
    fn new(opener: StreamOpener, kind: ChannelType) -> Self {
        Self {
            opener,
            kind,
            records: Vec::new(),
            plaintext: BytesMut::new(),
            failed: false,
        }
    }

    /// Supplies a small transport chunk; drain `next_message` between chunks.
    pub fn feed(&mut self, bytes: &[u8]) -> Result<()> {
        if self.failed {
            return Err(Error::Closed);
        }
        let result = self.feed_inner(bytes);
        if result.is_err() {
            self.failed = true;
        }
        result
    }

    fn feed_inner(&mut self, bytes: &[u8]) -> Result<()> {
        if self.records.len() + bytes.len() > 2 * (MAX_PLAINTEXT_LEN + 20) {
            return Err(Error::Protocol("record buffer limit exceeded"));
        }
        self.records.extend_from_slice(bytes);
        while let Some(record) = kd_crypto::take_record(&mut self.records)? {
            let plaintext = self.opener.open(&record)?;
            if self.plaintext.len() + plaintext.len()
                > kd_proto::MAX_MESSAGE_SIZE + MAX_PLAINTEXT_LEN + 10
            {
                return Err(Error::Protocol("message buffer limit exceeded"));
            }
            self.plaintext.extend_from_slice(&plaintext);
        }
        Ok(())
    }

    /// Removes one message. Wrong-channel payloads poison the decoder.
    pub fn next_message(&mut self) -> Result<Option<SessionMessage>> {
        if self.failed {
            return Err(Error::Closed);
        }
        let result = (|| {
            let message = decode_message(&mut self.plaintext)?;
            if let Some(message) = &message {
                validate_channel(self.kind, message)?;
            }
            Ok(message)
        })();
        if result.is_err() {
            self.failed = true;
        }
        result
    }

    /// Checks partial records/messages at EOF; session Close is checked by the runtime.
    pub fn finish(&self) -> Result<()> {
        kd_crypto::finish_records(&self.records)?;
        if self.failed || !self.plaintext.is_empty() {
            return Err(Error::Protocol("truncated message"));
        }
        Ok(())
    }
}

pub(crate) fn windows_session_bound_channel(kind: ChannelType) -> bool {
    matches!(
        kind,
        ChannelType::File
            | ChannelType::Clipboard
            | ChannelType::Terminal
            | ChannelType::Tunnel
            | ChannelType::Audio
            | ChannelType::Voice
            | ChannelType::System
            | ChannelType::Workspace
    )
}

pub(crate) fn is_app_view_input(request: &kd_proto::v1::AppViewRequest) -> bool {
    use kd_proto::v1::AppViewAction;

    matches!(
        request.action(),
        AppViewAction::FocusDisplay | AppViewAction::SetKeyMapping | AppViewAction::ProbeDrag
    )
}

pub(crate) fn validate_channel(kind: ChannelType, message: &SessionMessage) -> Result<()> {
    use ChannelType as C;
    use Payload::*;
    if windows_session_bound_channel(kind)
        && matches!(&message.payload, Some(WindowsSessionEpoch(_)))
    {
        return Ok(());
    }
    // Reuse the existing failure envelope for a resource that has no login
    // user. Success and all other system results stay on the System channel.
    if matches!(kind, C::File | C::Clipboard | C::Terminal | C::Tunnel)
        && matches!(
            &message.payload,
            Some(SystemResult(result)) if !result.success
                && result.error == "unavailable"
                && result.mac_addresses.is_empty()
                && result.affected_participants.is_none()
                && result.error_code == kd_proto::v1::SystemErrorCode::Unspecified as i32
        )
    {
        return Ok(());
    }
    let expected = match &message.payload {
        None => return Ok(()),
        Some(AppViewRequest(request)) if kind == C::Input && is_app_view_input(request) => C::Input,
        Some(
            Hello(_)
            | AuthChallenge(_)
            | AuthChoice(_)
            | AuthPake(_)
            | AuthConfirm(_)
            | AuthApprovalPending(_)
            | AuthResult(_)
            | CastRequest(_)
            | CastResult(_)
            | SecondScreen(_)
            | ControlSwitch(_)
            | Kvm(_)
            | Permissions(_)
            | DisplayList(_)
            | SelectDisplay(_)
            | SubscribeDisplays(_)
            | DisplayStreamFailure(_)
            | AddVirtualDisplay(_)
            | VirtualDisplayResult(_)
            | RemoveVirtualDisplay(_)
            | MatchWindowRequest(_)
            | MatchWindowResult(_)
            | AppViewRequest(_)
            | AppViewResult(_)
            | AppViewMultiRequest(_)
            | AppViewMultiResult(_)
            | AppViewWindows(_)
            | AppViewWindowVisibility(_)
            | AppViewDrag(_)
            | AppViewNotification(_)
            | AppViewBadge(_)
            | AppViewCaret(_)
            | AppViewFiles(_)
            | QualityRequest(_)
            | KeyframeRequest(_)
            | PauseVideo(_)
            | Ping(_)
            | Pong(_)
            | VideoClockReply(_)
            | Close(_)
            | VideoFeedback(_)
            | HostInputStatus(_)
            | InputSourceStatus(_)
            | WorkspaceTargetUpdate(_)
            | WindowsSessionList(_)
            | SelectWindowsSession(_)
            | WindowsSessionStatus(_)
            | WindowsSessionResult(_),
        ) => C::Control,
        Some(VideoFrame(_)) => C::Video,
        Some(
            MouseMove(_)
            | RelativeMouseMove(_)
            | PenEvent(_)
            | PositionlessInput(_)
            | MouseButton(_)
            | MouseWheel(_)
            | AppViewPointer(_)
            | AppViewStagePointer(_)
            | KeyEvent(_)
            | TextInput(_)
            | InputRelease(_)
            | SetInputMethodMode(_)
            | SwitchInputSource(_)
            | WindowsSessionEpoch(_),
        ) => C::Input,
        Some(CursorShape(_) | CursorPosition(_) | CursorHidden(_)) => C::Cursor,
        Some(ClipboardOffer(_) | ClipboardRequest(_) | ClipboardData(_) | ClipboardControl(_)) => {
            C::Clipboard
        }
        Some(
            ListDir(_)
            | DirListing(_)
            | Stat(_)
            | StatResult(_)
            | OpenRead(_)
            | OpenWrite(_)
            | FileAck(_)
            | FileChunk(_)
            | FileDone(_)
            | Mkdir(_)
            | Remove(_)
            | Rename(_)
            | FileError(_)
            | FileConflict(_)
            | FileConflictResolution(_),
        ) => C::File,
        Some(TermOpen(_) | TermData(_) | TermResize(_) | TermExit(_)) => C::Terminal,
        Some(TunnelOpen(_) | TunnelResult(_)) => C::Tunnel,
        Some(ChatMessage(_) | GroupChat(_)) => C::Chat,
        Some(Audio(_)) => C::Audio,
        Some(VoiceSignal(_) | VoicePacket(_)) => C::Voice,
        Some(CameraRequest(_) | CameraReply(_) | CameraFrame(_)) => C::Camera,
        Some(Agent(_)) => C::Agent,
        Some(
            SystemRequest(_) | SystemResult(_) | ElevationRequest(_) | ElevationResult(_)
            | ElevationAck(_),
        ) => C::System,
        Some(WorkspaceRequest(_) | WorkspaceResponse(_) | WorkspaceScreenshotChunk(_)) => {
            C::Workspace
        }
        Some(
            Annotation(_)
            | AnnotationCaptureStatus(_)
            | AnnotationInk(_)
            | AnnotationClearResult(_),
        ) => C::Annotation,
        Some(Presence(_)) => C::Presence,
    };
    if expected != kind {
        return Err(Error::Protocol("message on wrong channel"));
    }
    Ok(())
}

/// Frames and encrypts one message with the current link MTU, including 24-byte overhead.
pub fn encode_datagram(
    sealer: &mut DatagramSealer,
    message: &SessionMessage,
    mtu: usize,
) -> Result<Vec<u8>> {
    let mut plaintext = BytesMut::new();
    encode_message(message, &mut plaintext)?;
    if plaintext.len() > mtu.saturating_sub(24) {
        return Err(Error::Protocol("datagram exceeds link MTU"));
    }
    Ok(sealer.seal(&plaintext)?)
}

/// Authenticates exactly one framed message, rejecting trailing or partial bytes.
pub fn decode_datagram(
    opener: &mut DatagramOpener,
    bytes: &[u8],
    mtu: usize,
) -> Result<SessionMessage> {
    if bytes.len() > mtu {
        return Err(Error::Protocol("datagram exceeds link MTU"));
    }
    let mut plaintext = BytesMut::from(opener.open(bytes)?.as_slice());
    let message =
        decode_message(&mut plaintext)?.ok_or(Error::Protocol("partial datagram message"))?;
    if !plaintext.is_empty() {
        return Err(Error::Protocol("trailing datagram bytes"));
    }
    Ok(message)
}

#[cfg(test)]
mod availability_tests {
    use super::*;
    use kd_proto::v1::{SystemErrorCode, SystemResult, session_message::Payload};

    #[test]
    fn feature_failure_envelope_does_not_permit_other_system_messages() {
        for channel in [
            ChannelType::File,
            ChannelType::Clipboard,
            ChannelType::Terminal,
            ChannelType::Tunnel,
        ] {
            let mut result = SystemResult {
                success: false,
                error: "unavailable".into(),
                mac_addresses: Vec::new(),
                affected_participants: None,
                error_code: SystemErrorCode::Unspecified as i32,
            };
            let message = |value| SessionMessage {
                payload: Some(Payload::SystemResult(value)),
            };
            validate_channel(channel, &message(result.clone())).unwrap();
            result.success = true;
            assert!(validate_channel(channel, &message(result.clone())).is_err());
            result.success = false;
            result.error = "other".into();
            assert!(validate_channel(channel, &message(result.clone())).is_err());
            result.error = "unavailable".into();
            result.error_code = SystemErrorCode::ConfirmationChanged as i32;
            assert!(validate_channel(channel, &message(result.clone())).is_err());
            result.error_code = SystemErrorCode::Unspecified as i32;
            result.mac_addresses.push(vec![0; 6]);
            assert!(validate_channel(channel, &message(result)).is_err());
        }
    }
}
