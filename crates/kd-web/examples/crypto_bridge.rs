//! Native responder used by the Node WASM interoperability tests.

use anyhow::{Context, Result, ensure};
use kd_crypto::{
    DeviceIdentity, EstablishedSession, PakeServer, PasswordParams, PasswordVerifier,
    PendingConfirmation, ServerConnection, ServerHandshake, SessionHandshake,
};
use kd_proto::v1::{self as wire, session_message::Payload};
use kd_session::core::{Channels, MessageDecoder, MessageEncoder};
use serde_json::{Value, json};
use std::io::{BufRead, Write};

fn bytes(value: &Value) -> Result<Vec<u8>> {
    serde_json::from_value(value.clone()).context("byte vector")
}

#[derive(Default)]
struct Native {
    xx: Option<SessionHandshake>,
    session: Option<EstablishedSession>,
    encoder: Option<MessageEncoder>,
    decoder: Option<MessageDecoder>,
    server: Option<ServerConnection>,
    confirm: Option<PendingConfirmation>,
}

impl Native {
    fn step(&mut self, request: Value) -> Result<Value> {
        let identity = DeviceIdentity::from_seed([22; 32]);
        let input = bytes(&request["bytes"])?;
        Ok(match request["op"].as_str().context("operation")? {
            "xx-start" => {
                let mut xx = SessionHandshake::responder(&identity)?;
                ensure!(xx.read_message(&input)?.is_empty());
                let reply = xx.write_message(b"native responder")?;
                self.xx = Some(xx);
                json!({"bytes":reply})
            }
            "xx-finish" => {
                let mut xx = self.xx.take().context("XX state")?;
                ensure!(xx.read_message(&input)? == b"wasm controller");
                let session = xx.finish()?;
                let result = json!({"hash":session.handshake_hash(),"sas":session.sas(),"key":session.peer_identity().to_bytes()});
                self.session = Some(session);
                result
            }
            "pake-start" => {
                let vector: Value =
                    serde_json::from_str(include_str!("../tests/fixtures/native.json"))?;
                let session = self.session.as_ref().context("session")?;
                let verifier = PasswordVerifier::from_parts(
                    bytes(&vector["salt"])?
                        .try_into()
                        .map_err(|_| anyhow::anyhow!("salt"))?,
                    PasswordParams::new(64, 1, 1)?,
                    bytes(&vector["hash"])?
                        .try_into()
                        .map_err(|_| anyhow::anyhow!("hash"))?,
                )?;
                let (pake, reply) = PakeServer::start(
                    &verifier,
                    identity.public_identity(),
                    session.peer_identity(),
                    session.handshake_hash(),
                )?;
                let (confirm, proof) = pake.receive_message(&input)?;
                self.confirm = Some(confirm);
                json!({"bytes":reply,"proof":proof})
            }
            "pake-confirm" => {
                self.confirm
                    .take()
                    .context("PAKE confirmation")?
                    .finish(&input)?;
                let (channels, encoder, decoder) =
                    Channels::new(self.session.take().context("session")?)?;
                drop(channels);
                self.encoder = Some(encoder);
                self.decoder = Some(decoder);
                json!({"authenticated":true})
            }
            "record" => {
                let decoder = self.decoder.as_mut().context("decoder")?;
                for chunk in input.chunks(8192) {
                    decoder.feed(chunk)?;
                }
                let message = decoder.next_message()?.context("record message")?;
                ensure!(matches!(
                    message.payload,
                    Some(Payload::Ping(wire::Ping {
                        timestamp_us: 42,
                        ..
                    }))
                ));
                let records =
                    self.encoder
                        .as_mut()
                        .context("encoder")?
                        .encode(&wire::SessionMessage {
                            payload: Some(Payload::Pong(wire::Pong { timestamp_us: 42 })),
                        })?;
                json!({"bytes":records.concat()})
            }
            "ik" => {
                let mut ik = ServerHandshake::responder(&identity)?;
                ensure!(ik.read_message(&input)?.is_empty());
                let reply = ik.write_message(&[])?;
                self.server = Some(ik.finish()?);
                json!({"bytes":reply})
            }
            "ik-record" => {
                let connection = self.server.as_mut().context("IK connection")?;
                ensure!(connection.read_message(&input)? == b"wasm control record");
                json!({"bytes":connection.write_message(b"native control record")?})
            }
            _ => anyhow::bail!("unknown operation"),
        })
    }
}

fn main() -> Result<()> {
    let mut native = Native::default();
    let stdout = std::io::stdout();
    let mut output = stdout.lock();
    for line in std::io::stdin().lock().lines() {
        let request = serde_json::from_str(&line?)?;
        let response = native.step(request)?;
        writeln!(output, "{response}")?;
        output.flush()?;
    }
    Ok(())
}
