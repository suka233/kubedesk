use std::{sync::Arc, time::Duration};

use anyhow::{Context, Result, ensure};
use futures::StreamExt;
use kd_crypto::{DeviceIdentity, PublicIdentity, ServerConnection, ServerHandshake};
use kd_proto::v1::{RendezvousMessage, rendezvous_message::Payload};
use kd_transport::{BoxRecvStream, BoxSendStream, Link};
use prost::Message;
use tokio::io::AsyncWriteExt;
use tokio_util::codec::{FramedRead, LengthDelimitedCodec};

pub(crate) struct Channel {
    pub link: Arc<dyn Link>,
    pub noise: ServerConnection,
    pub writer: BoxSendStream,
    pub reader: FramedRead<BoxRecvStream, LengthDelimitedCodec>,
}

async fn write_frame(writer: &mut BoxSendStream, bytes: &[u8]) -> Result<()> {
    ensure!(bytes.len() <= 65535, "control frame too large");
    writer.write_u32(bytes.len() as u32).await?;
    writer.write_all(bytes).await?;
    writer.flush().await?;
    Ok(())
}

impl Channel {
    pub async fn accept(
        link: Arc<dyn Link>,
        identity: &DeviceIdentity,
        tls_peer: Option<PublicIdentity>,
    ) -> Result<Self> {
        let (mut writer, reader) = link.accept_stream().await?;
        let mut reader = LengthDelimitedCodec::builder()
            .max_frame_length(65535)
            .new_read(reader);
        let mut handshake = ServerHandshake::responder(identity)?;
        let first = reader.next().await.context("handshake EOF")??;
        handshake.read_message(&first)?;
        let reply = handshake.write_message(&[])?;
        let noise = handshake.finish()?;
        ensure!(
            tls_peer.is_none_or(|key| key == noise.peer_identity()),
            "TLS and Noise identities differ"
        );
        write_frame(&mut writer, &reply).await?;
        Ok(Self {
            link,
            noise,
            writer,
            reader,
        })
    }

    pub async fn send(&mut self, payload: Payload) -> Result<()> {
        let bytes = RendezvousMessage {
            payload: Some(payload),
        }
        .encode_to_vec();
        let ciphertext = self.noise.write_message(&bytes)?;
        tokio::time::timeout(
            Duration::from_secs(5),
            write_frame(&mut self.writer, &ciphertext),
        )
        .await??;
        Ok(())
    }

    pub async fn receive(&mut self) -> Result<RendezvousMessage> {
        let bytes = self.reader.next().await.context("control EOF")??;
        self.decode(&bytes)
    }

    pub fn decode(&mut self, bytes: &[u8]) -> Result<RendezvousMessage> {
        Ok(RendezvousMessage::decode(
            self.noise.read_message(bytes)?.as_slice(),
        )?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use kd_testkit::{MemoryOptions, memory_link_pair};
    use tokio::io::AsyncReadExt;

    #[tokio::test]
    async fn oversized_frames_are_rejected_before_reading_their_body() {
        let (client, server) = memory_link_pair(MemoryOptions::default()).unwrap();
        let identity = DeviceIdentity::from_seed([1; 32]);
        let peer = DeviceIdentity::from_seed([2; 32]);
        let server = async {
            let mut channel = Channel::accept(Arc::from(server), &identity, None)
                .await
                .unwrap();
            assert!(channel.receive().await.is_err());
        };
        let client = async {
            let (mut send, mut recv) = client.open_stream().await.unwrap();
            let mut handshake =
                ServerHandshake::initiator(&peer, identity.public_identity()).unwrap();
            write_frame(&mut send, &handshake.write_message(&[]).unwrap())
                .await
                .unwrap();
            let length = recv.read_u32().await.unwrap() as usize;
            let mut reply = vec![0; length];
            recv.read_exact(&mut reply).await.unwrap();
            handshake.read_message(&reply).unwrap();
            send.write_u32(65536).await.unwrap();
            // No payload is sent, and the stream remains open.
            tokio::time::sleep(Duration::from_millis(30)).await;
        };
        tokio::time::timeout(Duration::from_secs(1), async {
            tokio::join!(server, client);
        })
        .await
        .unwrap();
    }
}
