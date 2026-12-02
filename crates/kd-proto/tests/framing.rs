use bytes::BytesMut;
use kd_proto::MAX_MESSAGE_SIZE;
use kd_proto::framing::{FrameError, decode_message, decode_message_eof, encode_message};
use kd_proto::v1::{SessionMessage, TermData, TextInput, session_message::Payload};
use prost::Message;

fn sample() -> SessionMessage {
    SessionMessage {
        payload: Some(Payload::TextInput(TextInput {
            text: "输入文本🙂".repeat(20),
        })),
    }
}

fn prefix(length: usize) -> BytesMut {
    let mut output = BytesMut::new();
    prost::encode_length_delimiter(length, &mut output).unwrap();
    output
}

#[test]
fn handles_every_split_point_without_consuming_incomplete_input() {
    let message = sample();
    let wire = message.encode_length_delimited_to_vec();
    for split in 0..wire.len() {
        let mut input = BytesMut::from(&wire[..split]);
        let before = input.clone();
        assert!(
            decode_message::<SessionMessage>(&mut input)
                .unwrap()
                .is_none()
        );
        assert_eq!(input, before);
        input.extend_from_slice(&wire[split..]);
        assert_eq!(decode_message(&mut input).unwrap(), Some(message.clone()));
        assert!(input.is_empty());
    }
}

#[test]
fn consumes_only_one_of_multiple_coalesced_frames() {
    let message = sample();
    let mut input = BytesMut::new();
    encode_message(&message, &mut input).unwrap();
    let frame = input.clone();
    input.extend_from_slice(&frame);
    input.extend_from_slice(&[0x80]);
    assert_eq!(decode_message(&mut input).unwrap(), Some(message.clone()));
    assert_eq!(input.len(), frame.len() + 1);
    assert_eq!(decode_message(&mut input).unwrap(), Some(message));
    assert_eq!(&input[..], &[0x80]);
    assert!(matches!(
        decode_message_eof::<SessionMessage>(&mut input),
        Err(FrameError::Truncated)
    ));
}

#[test]
fn clean_eof_differs_from_truncated_prefix_and_payload() {
    assert!(
        decode_message_eof::<SessionMessage>(&mut BytesMut::new())
            .unwrap()
            .is_none()
    );
    let wire = sample().encode_length_delimited_to_vec();
    for end in 1..wire.len() {
        let mut input = BytesMut::from(&wire[..end]);
        let original = input.clone();
        assert!(matches!(
            decode_message_eof::<SessionMessage>(&mut input),
            Err(FrameError::Truncated)
        ));
        assert_eq!(input, original);
    }
}

#[test]
fn accepts_empty_messages_and_legal_nonminimal_varints() {
    for wire in [vec![0], [vec![0x80; 9], vec![0]].concat()] {
        let mut input = BytesMut::from(wire.as_slice());
        assert_eq!(
            decode_message::<SessionMessage>(&mut input).unwrap(),
            Some(SessionMessage::default())
        );
        assert!(input.is_empty());
    }
}

#[test]
fn rejects_overflowing_and_unterminated_varints_without_consuming_them() {
    for wire in [
        [vec![0x80; 9], vec![2]].concat(),
        vec![0x80; 10],
        vec![0x80; 11],
    ] {
        let mut input = BytesMut::from(wire.as_slice());
        assert!(matches!(
            decode_message::<SessionMessage>(&mut input),
            Err(FrameError::InvalidLengthPrefix)
        ));
        assert_eq!(&input[..], wire);
    }
}

#[test]
fn rejects_oversized_lengths_before_receiving_a_body() {
    for size in [MAX_MESSAGE_SIZE + 1, u32::MAX as usize] {
        let mut input = prefix(size);
        assert!(matches!(
            decode_message::<SessionMessage>(&mut input),
            Err(FrameError::MessageTooLarge { .. })
        ));
    }
    let mut input = BytesMut::from(&[0x80, 0x80, 0x80, 0x85][..]);
    assert!(matches!(
        decode_message::<SessionMessage>(&mut input),
        Err(FrameError::MessageTooLarge { .. })
    ));
}

#[test]
fn accepts_exact_payload_limit_and_rejects_the_next_byte_on_encode() {
    // Bytes field key + four-byte bytes length + data fills the payload limit.
    let mut message = TermData {
        data: vec![7; MAX_MESSAGE_SIZE - 5],
    };
    assert_eq!(message.encoded_len(), MAX_MESSAGE_SIZE);
    let mut output = BytesMut::new();
    encode_message(&message, &mut output).unwrap();
    assert_eq!(decode_message(&mut output).unwrap(), Some(message.clone()));
    assert!(output.is_empty());

    message.data.push(7);
    output.extend_from_slice(b"existing");
    assert!(matches!(
        encode_message(&message, &mut output),
        Err(FrameError::MessageTooLarge { .. })
    ));
    assert_eq!(&output[..], b"existing");
}

#[test]
fn invalid_protobuf_does_not_consume_the_frame() {
    // Tag zero is not a legal protobuf field key.
    let mut input = BytesMut::from(&[1, 0][..]);
    assert!(matches!(
        decode_message::<SessionMessage>(&mut input),
        Err(FrameError::Decode(_))
    ));
    assert_eq!(&input[..], &[1, 0]);
}

#[cfg(feature = "async-io")]
mod asynchronous {
    use std::pin::Pin;
    use std::task::{Context, Poll};

    use kd_proto::framing::{read_message, write_message};
    use tokio::io::{AsyncRead, AsyncWrite, AsyncWriteExt, ReadBuf};

    use super::*;

    #[tokio::test]
    async fn handles_fragmented_duplex_io_and_clean_eof() {
        let message = sample();
        let (mut writer, mut reader) = tokio::io::duplex(1);
        let expected = message.clone();
        let sending = tokio::spawn(async move {
            write_message(&mut writer, &message).await.unwrap();
            write_message(&mut writer, &message).await.unwrap();
            writer.shutdown().await.unwrap();
        });
        for _ in 0..2 {
            assert_eq!(
                read_message(&mut reader).await.unwrap(),
                Some(expected.clone())
            );
        }
        assert!(
            read_message::<SessionMessage, _>(&mut reader)
                .await
                .unwrap()
                .is_none()
        );
        sending.await.unwrap();
    }

    #[tokio::test]
    async fn sync_and_async_emit_identical_protobuf_framing() {
        let message = sample();
        let mut wire = Vec::new();
        write_message(&mut wire, &message).await.unwrap();
        assert_eq!(wire, message.encode_length_delimited_to_vec());
        let mut input = BytesMut::from(wire.as_slice());
        assert_eq!(decode_message(&mut input).unwrap(), Some(message));
    }

    #[tokio::test]
    async fn rejects_every_nonempty_truncation() {
        let wire = sample().encode_length_delimited_to_vec();
        for end in 1..wire.len() {
            assert!(matches!(
                read_message::<SessionMessage, _>(&mut &wire[..end]).await,
                Err(FrameError::Truncated)
            ));
        }
        assert_eq!(
            read_message::<SessionMessage, _>(&mut &[0][..])
                .await
                .unwrap(),
            Some(SessionMessage::default())
        );
    }

    #[tokio::test]
    async fn rejects_bad_prefixes_and_invalid_payloads() {
        assert!(matches!(
            read_message::<SessionMessage, _>(&mut &[0x80; 10][..]).await,
            Err(FrameError::InvalidLengthPrefix)
        ));
        assert!(matches!(
            read_message::<SessionMessage, _>(&mut &[1, 0][..]).await,
            Err(FrameError::Decode(_))
        ));
    }

    #[tokio::test]
    async fn bounds_payloads_before_allocation_or_writing() {
        // An open writer proves rejection does not wait for the body.
        let (mut writer, mut reader) = tokio::io::duplex(64);
        writer
            .write_all(&prefix(MAX_MESSAGE_SIZE + 1))
            .await
            .unwrap();
        assert!(matches!(
            read_message::<SessionMessage, _>(&mut reader).await,
            Err(FrameError::MessageTooLarge { .. })
        ));

        let mut message = TermData {
            data: vec![0; MAX_MESSAGE_SIZE - 5],
        };
        let mut wire = Vec::new();
        write_message(&mut wire, &message).await.unwrap();
        assert_eq!(
            read_message::<TermData, _>(&mut wire.as_slice())
                .await
                .unwrap(),
            Some(message.clone())
        );
        message.data.push(0);
        let mut output = Vec::new();
        assert!(matches!(
            write_message(&mut output, &message).await,
            Err(FrameError::MessageTooLarge { .. })
        ));
        assert!(output.is_empty());
    }

    struct FailingIo;

    impl AsyncRead for FailingIo {
        fn poll_read(
            self: Pin<&mut Self>,
            _cx: &mut Context<'_>,
            _buf: &mut ReadBuf<'_>,
        ) -> Poll<std::io::Result<()>> {
            Poll::Ready(Err(std::io::Error::other("read failed")))
        }
    }

    impl AsyncWrite for FailingIo {
        fn poll_write(
            self: Pin<&mut Self>,
            _cx: &mut Context<'_>,
            _buf: &[u8],
        ) -> Poll<std::io::Result<usize>> {
            Poll::Ready(Err(std::io::Error::other("write failed")))
        }

        fn poll_flush(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
            Poll::Ready(Ok(()))
        }

        fn poll_shutdown(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
            Poll::Ready(Ok(()))
        }
    }

    #[tokio::test]
    async fn preserves_io_failures() {
        assert!(matches!(
            read_message::<SessionMessage, _>(&mut FailingIo).await,
            Err(FrameError::Io(_))
        ));
        assert!(matches!(
            write_message(&mut FailingIo, &sample()).await,
            Err(FrameError::Io(_))
        ));
    }
}
