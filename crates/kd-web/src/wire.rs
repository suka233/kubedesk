use bytes::{Buf, BytesMut};
use kd_crypto::{DeviceIdentity, PublicIdentity, ServerConnection, ServerHandshake};
use kd_proto::v1::{RendezvousMessage, rendezvous_message::Payload};
use prost::Message;

use crate::{Error, Result, mux::Mux};

pub(crate) fn length_prefix(bytes: &[u8]) -> Vec<u8> {
    let mut result = Vec::with_capacity(bytes.len() + 4);
    result.extend_from_slice(&(bytes.len() as u32).to_be_bytes());
    result.extend_from_slice(bytes);
    result
}

pub(crate) fn take_frame(bytes: &mut BytesMut) -> Result<Option<Vec<u8>>> {
    if bytes.len() < 4 {
        return Ok(None);
    }
    let length = u32::from_be_bytes(bytes[..4].try_into().expect("fixed header")) as usize;
    if length == 0 || length > 65535 {
        return Err(Error::Protocol("invalid handshake/control frame length"));
    }
    if bytes.len() < length + 4 {
        return Ok(None);
    }
    bytes.advance(4);
    Ok(Some(bytes.split_to(length).to_vec()))
}

pub(crate) struct ServerWire {
    pub mux: Mux,
    handshake: Option<ServerHandshake>,
    connection: Option<ServerConnection>,
    incoming: BytesMut,
    pub ready: bool,
}

impl ServerWire {
    pub fn new(identity: &DeviceIdentity, pin: PublicIdentity) -> Result<Self> {
        let mut handshake = ServerHandshake::initiator(identity, pin)?;
        let mut mux = Mux::new();
        let id = mux.open()?;
        mux.write(id, &length_prefix(&handshake.write_message(&[])?))?;
        Ok(Self {
            mux,
            handshake: Some(handshake),
            connection: None,
            incoming: BytesMut::new(),
            ready: false,
        })
    }

    pub fn feed(&mut self, bytes: &[u8]) -> Result<(bool, Vec<RendezvousMessage>)> {
        if self.incoming.len() + bytes.len() > 2 * 65539 {
            return Err(Error::Protocol("server buffer limit exceeded"));
        }
        self.incoming.extend_from_slice(bytes);
        let mut connected = false;
        let mut messages = Vec::new();
        while let Some(bytes) = take_frame(&mut self.incoming)? {
            if let Some(mut handshake) = self.handshake.take() {
                if !handshake.read_message(&bytes)?.is_empty() {
                    return Err(Error::Protocol("unexpected server handshake payload"));
                }
                self.connection = Some(handshake.finish()?);
                connected = true;
            } else {
                let connection = self.connection.as_mut().ok_or(Error::Closed)?;
                messages.push(RendezvousMessage::decode(
                    connection.read_message(&bytes)?.as_slice(),
                )?);
            }
        }
        Ok((connected, messages))
    }

    pub fn send(&mut self, payload: Payload) -> Result<()> {
        let bytes = RendezvousMessage {
            payload: Some(payload),
        }
        .encode_to_vec();
        let bytes = self
            .connection
            .as_mut()
            .ok_or(Error::Closed)?
            .write_message(&bytes)?;
        self.mux.write(1, &length_prefix(&bytes))
    }
}
