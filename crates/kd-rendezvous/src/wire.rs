use std::sync::Arc;

use futures::StreamExt;
use kd_crypto::{DeviceIdentity, PublicIdentity, ServerConnection, ServerHandshake};
use kd_proto::v1::{RendezvousMessage, rendezvous_message::Payload};
use kd_transport::{BoxRecvStream, BoxSendStream, Link};
use prost::Message;
use tokio::io::AsyncWriteExt;
use tokio_util::codec::{FramedRead, LengthDelimitedCodec};

use crate::{Error, Result};

pub(crate) struct Channel {
    pub link: Arc<dyn Link>,
    pub noise: ServerConnection,
    pub writer: BoxSendStream,
    pub reader: FramedRead<BoxRecvStream, LengthDelimitedCodec>,
}

pub(crate) async fn write_frame(writer: &mut BoxSendStream, bytes: &[u8]) -> Result<()> {
    if bytes.len() > 65535 {
        return Err(Error::Protocol("control frame too large"));
    }
    writer.write_u32(bytes.len() as u32).await?;
    writer.write_all(bytes).await?;
    writer.flush().await?;
    Ok(())
}

impl Channel {
    pub async fn connect(
        link: Box<dyn Link>,
        identity: &DeviceIdentity,
        pin: PublicIdentity,
    ) -> Result<Self> {
        let link: Arc<dyn Link> = Arc::from(link);
        let (mut writer, reader) = link.open_stream().await?;
        let mut reader = LengthDelimitedCodec::builder()
            .max_frame_length(65535)
            .new_read(reader);
        let mut handshake = ServerHandshake::initiator(identity, pin)?;
        write_frame(&mut writer, &handshake.write_message(&[])?).await?;
        let reply = reader.next().await.ok_or(Error::Disconnected)??;
        handshake.read_message(&reply)?;
        Ok(Self {
            link,
            noise: handshake.finish()?,
            writer,
            reader,
        })
    }

    pub async fn send(&mut self, payload: Payload) -> Result<()> {
        let bytes = RendezvousMessage {
            payload: Some(payload),
        }
        .encode_to_vec();
        let encrypted = self.noise.write_message(&bytes)?;
        tokio::time::timeout(
            std::time::Duration::from_secs(5),
            write_frame(&mut self.writer, &encrypted),
        )
        .await
        .map_err(|_| Error::Timeout)?
    }

    pub async fn receive(&mut self) -> Result<RendezvousMessage> {
        let bytes = self.reader.next().await.ok_or(Error::Disconnected)??;
        self.decode(&bytes)
    }

    pub fn decode(&mut self, bytes: &[u8]) -> Result<RendezvousMessage> {
        Ok(RendezvousMessage::decode(
            self.noise.read_message(bytes)?.as_slice(),
        )?)
    }
}
