//! Runtime-independent encoding for bounded stream multiplexing.

use bytes::{Buf, BufMut, Bytes, BytesMut};

use crate::{Error, MAX_DATAGRAM_SIZE, Result};

/// Initial and maximum per-direction stream credit, in bytes.
pub const STREAM_WINDOW: usize = 256 * 1024;
/// Maximum DATA payload, in bytes.
pub const MAX_DATA_SIZE: usize = 16 * 1024;
/// Maximum encoded frame size, excluding an outer transport length prefix.
pub const MAX_FRAME_SIZE: usize = 9 + MAX_DATA_SIZE;

/// Selects the disjoint stream ID space used by an endpoint.
#[derive(Clone, Copy, Debug)]
pub enum Role {
    Client,
    Server,
}

/// Multiplexer message types and their wire discriminants.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[repr(u8)]
pub enum FrameKind {
    Open = 1,
    Data = 2,
    Fin = 3,
    Reset = 4,
    Datagram = 5,
    Window = 6,
    Ping = 7,
}

/// One multiplexing frame. Use [`encode`] and [`decode`] at wire boundaries.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Frame {
    pub kind: FrameKind,
    pub stream_id: u32,
    pub payload: Bytes,
}

impl Frame {
    /// Constructs a payload-free frame; encoding still validates its kind and ID.
    pub fn empty(kind: FrameKind, stream_id: u32) -> Self {
        Self {
            kind,
            stream_id,
            payload: Bytes::new(),
        }
    }

    pub(crate) fn validate(&self) -> Result<()> {
        let valid = match self.kind {
            FrameKind::Open | FrameKind::Fin | FrameKind::Reset => self.payload.is_empty(),
            FrameKind::Data => self.payload.len() <= MAX_DATA_SIZE,
            FrameKind::Datagram => self.payload.len() <= MAX_DATAGRAM_SIZE,
            FrameKind::Window => self.payload.len() == 4 && self.payload.as_ref() != [0, 0, 0, 0],
            FrameKind::Ping => self.payload.len() == 8,
        };
        let connection_frame = matches!(self.kind, FrameKind::Datagram | FrameKind::Ping);
        if !valid || (self.stream_id == 0) != connection_frame {
            return Err(Error::Protocol("invalid payload or stream ID".into()));
        }
        Ok(())
    }
}

/// Encodes one frame, rejecting invalid fields.
pub fn encode(frame: &Frame) -> Result<Bytes> {
    frame.validate()?;
    let mut out = BytesMut::with_capacity(9 + frame.payload.len());
    out.put_u8(frame.kind as u8);
    out.put_u32(frame.stream_id);
    out.put_u32(frame.payload.len() as u32);
    out.extend_from_slice(&frame.payload);
    Ok(out.freeze())
}

/// Decodes exactly one bounded frame, rejecting trailing or truncated data.
pub fn decode(mut input: &[u8]) -> Result<Frame> {
    if input.len() < 9 || input.len() > MAX_FRAME_SIZE {
        return Err(Error::Protocol("invalid frame length".into()));
    }
    let kind = match input.get_u8() {
        1 => FrameKind::Open,
        2 => FrameKind::Data,
        3 => FrameKind::Fin,
        4 => FrameKind::Reset,
        5 => FrameKind::Datagram,
        6 => FrameKind::Window,
        7 => FrameKind::Ping,
        _ => return Err(Error::Protocol("unknown frame type".into())),
    };
    let stream_id = input.get_u32();
    let len = input.get_u32() as usize;
    if len != input.len() {
        return Err(Error::Protocol("payload length mismatch".into()));
    }
    let frame = Frame {
        kind,
        stream_id,
        payload: Bytes::copy_from_slice(input),
    };
    frame.validate()?;
    Ok(frame)
}
