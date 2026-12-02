//! Varint-length-prefixed protobuf messages with an 8 MiB payload ceiling.
//!
//! Framing validates wire lengths and protobuf syntax. Message semantics and
//! authorization are checked by consumers at their respective trust boundaries.

use bytes::{Buf, BytesMut};
use prost::Message;
use thiserror::Error;

use crate::MAX_MESSAGE_SIZE;

const MAX_PREFIX_SIZE: usize = 10;

/// A malformed, truncated or oversized frame, or an underlying I/O failure.
#[derive(Debug, Error)]
pub enum FrameError {
    /// A varint overflows 64 bits or continues beyond ten bytes.
    #[error("invalid frame length prefix")]
    InvalidLengthPrefix,
    /// The advertised or encoded payload exceeds the limit.
    #[error("message length {length} exceeds the {MAX_MESSAGE_SIZE}-byte limit")]
    MessageTooLarge {
        /// Advertised or encoded protobuf payload length.
        length: u64,
    },
    /// EOF arrived after a partial prefix or payload.
    #[error("truncated message frame")]
    Truncated,
    /// The complete payload is not valid protobuf for the requested type.
    #[error("invalid protobuf payload: {0}")]
    Decode(#[from] prost::DecodeError),
    /// Protobuf encoding failed.
    #[error("could not encode protobuf payload: {0}")]
    Encode(#[from] prost::EncodeError),
    /// The asynchronous stream failed.
    #[cfg(feature = "async-io")]
    #[error("frame I/O failed: {0}")]
    Io(#[from] std::io::Error),
}

fn check_length(length: u64) -> Result<usize, FrameError> {
    if length > MAX_MESSAGE_SIZE as u64 {
        return Err(FrameError::MessageTooLarge { length });
    }
    Ok(length as usize)
}

// Inspect without consuming or allocating. Lengths cannot wrap on 32-bit
// targets because conversion to usize follows the common payload bound.
fn parse_prefix(input: &[u8]) -> Result<Option<(usize, usize)>, FrameError> {
    let mut length = 0_u64;
    for (index, &byte) in input.iter().take(MAX_PREFIX_SIZE).enumerate() {
        if index == 9 && byte > 1 {
            return Err(FrameError::InvalidLengthPrefix);
        }
        length |= u64::from(byte & 0x7f) << (index * 7);
        let size = check_length(length)?;
        if byte & 0x80 == 0 {
            return Ok(Some((size, index + 1)));
        }
    }
    Ok(None)
}

/// Appends one protobuf message with a varint length prefix.
/// Oversized messages are rejected before modifying or reserving the buffer.
pub fn encode_message<M: Message>(message: &M, output: &mut BytesMut) -> Result<(), FrameError> {
    check_length(message.encoded_len() as u64)?;
    message.encode_length_delimited(output)?;
    Ok(())
}

/// Decodes one message, returning `None` if more bytes are needed.
/// Incomplete or invalid input is left untouched. On success only the first
/// complete frame is consumed, allowing concatenated and fragmented input.
pub fn decode_message<M: Message + Default>(input: &mut BytesMut) -> Result<Option<M>, FrameError> {
    let Some((length, prefix_size)) = parse_prefix(input)? else {
        return Ok(None);
    };
    let frame_size = prefix_size + length;
    if input.len() < frame_size {
        return Ok(None);
    }
    let message = M::decode(&input[prefix_size..frame_size])?;
    input.advance(frame_size);
    Ok(Some(message))
}

/// Decodes one message after the source has reached EOF. An empty buffer is
/// clean EOF; a nonempty incomplete buffer is a truncated frame.
pub fn decode_message_eof<M: Message + Default>(
    input: &mut BytesMut,
) -> Result<Option<M>, FrameError> {
    match decode_message(input)? {
        None if !input.is_empty() => Err(FrameError::Truncated),
        message => Ok(message),
    }
}

/// Reads a frame from a Tokio-compatible reader; `None` means clean EOF.
/// The length is bounded before allocating a payload buffer. Dropping a
/// partially completed call can consume stream bytes: finish the same future
/// or close the stream when cancelling. Errors make the stream unusable.
#[cfg(feature = "async-io")]
pub async fn read_message<M, R>(reader: &mut R) -> Result<Option<M>, FrameError>
where
    M: Message + Default,
    R: tokio::io::AsyncRead + Unpin + ?Sized,
{
    use tokio::io::AsyncReadExt;

    let mut prefix = [0; MAX_PREFIX_SIZE];
    for index in 0..MAX_PREFIX_SIZE {
        if reader.read(&mut prefix[index..=index]).await? == 0 {
            return if index == 0 {
                Ok(None)
            } else {
                Err(FrameError::Truncated)
            };
        }
        if let Some((length, _)) = parse_prefix(&prefix[..=index])? {
            let mut payload = vec![0; length];
            if let Err(error) = reader.read_exact(&mut payload).await {
                return Err(if error.kind() == std::io::ErrorKind::UnexpectedEof {
                    FrameError::Truncated
                } else {
                    error.into()
                });
            }
            return Ok(Some(M::decode(payload.as_slice())?));
        }
    }
    Err(FrameError::InvalidLengthPrefix)
}

/// Writes one complete frame without flushing the writer. Oversized messages
/// are rejected before any I/O. As with [`read_message`], keep the same future
/// alive while pending; cancellation or an I/O error requires closing the stream.
#[cfg(feature = "async-io")]
pub async fn write_message<M, W>(writer: &mut W, message: &M) -> Result<(), FrameError>
where
    M: Message,
    W: tokio::io::AsyncWrite + Unpin + ?Sized,
{
    use tokio::io::AsyncWriteExt;

    let mut frame = BytesMut::new();
    encode_message(message, &mut frame)?;
    writer.write_all(&frame).await?;
    Ok(())
}
