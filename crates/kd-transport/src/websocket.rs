//! Binary WebSocket adapters independent of a server framework.

use std::{fmt::Display, sync::Arc};

use async_trait::async_trait;
use futures::{Sink, SinkExt, Stream, StreamExt};
use tokio_tungstenite::{
    Connector as TlsConnector,
    tungstenite::{Message, protocol::WebSocketConfig},
};

use crate::{
    Connector, Error, Link, LinkMetrics, Result, Target, TransportKind,
    framed::{self, Frame, Role},
    proxy::ProxyConfig,
    tls,
};

/// Wraps any tungstenite-compatible message stream and sink.
///
/// Both peers must choose opposite roles. Limit incoming WebSocket messages to
/// [`framed::MAX_FRAME_SIZE`] in the WebSocket implementation. Control messages
/// are handled by that implementation; text messages are protocol errors.
pub fn from_websocket<S, E>(
    socket: S,
    role: Role,
    local_addr: Option<std::net::SocketAddr>,
    peer_addr: Option<std::net::SocketAddr>,
) -> Box<dyn Link>
where
    S: Stream<Item = std::result::Result<Message, E>>
        + Sink<Message, Error = E>
        + Send
        + Unpin
        + 'static,
    E: Display + Send + 'static,
{
    let (sink, stream) = socket.split();
    let incoming = stream.filter_map(|message| {
        futures::future::ready(match message {
            Ok(Message::Binary(bytes)) => Some(framed::decode(&bytes)),
            Ok(Message::Close(_)) => Some(Err(Error::Closed("peer closed WebSocket".into()))),
            Ok(Message::Ping(_) | Message::Pong(_)) => None,
            Ok(_) => Some(Err(Error::Protocol(
                "expected binary WebSocket message".into(),
            ))),
            Err(error) => Some(Err(Error::WebSocket(error.to_string()))),
        })
    });
    let outgoing = sink
        .sink_map_err(|error| Error::WebSocket(error.to_string()))
        .with(|frame: Frame| futures::future::ready(framed::encode(&frame).map(Message::Binary)));
    framed::from_frame_io(
        incoming,
        outgoing,
        role,
        LinkMetrics {
            rtt: None,
            loss_rate: None,
            estimated_bandwidth: None,
            local_addr,
            peer_addr,
            kind: TransportKind::WebSocket,
        },
    )
}

/// A WebSocket client using the system certificate verifier and the ring backend.
#[derive(Clone, Copy, Debug, Default)]
pub struct WebSocketConnector;

fn connector_url(url: &str) -> Result<(String, bool)> {
    let (scheme, rest) = url.split_once("://").ok_or(Error::UnsupportedTarget)?;
    match scheme.to_ascii_lowercase().as_str() {
        "ws" | "http" => Ok((format!("ws://{rest}"), false)),
        "wss" | "https" => Ok((format!("wss://{rest}"), true)),
        _ => Err(Error::UnsupportedTarget),
    }
}

#[async_trait]
impl Connector for WebSocketConnector {
    fn kind(&self) -> TransportKind {
        TransportKind::WebSocket
    }

    async fn connect(&self, target: &Target) -> Result<Box<dyn Link>> {
        let Target::WebSocket(url) = target else {
            return Err(Error::UnsupportedTarget);
        };
        self.connect_with_server_tls(url, None, None).await
    }
}

impl WebSocketConnector {
    /// Connects through a proxy tunnel, validating TLS against the origin for wss.
    pub async fn connect_via_proxy(&self, url: &str, proxy: &ProxyConfig) -> Result<Box<dyn Link>> {
        self.connect_with_server_tls(url, Some(proxy), None).await
    }

    /// Connects to an advertised server URL using system trust or its bound SPKI.
    pub async fn connect_with_server_tls(
        &self,
        url: &str,
        proxy: Option<&ProxyConfig>,
        bound_spki: Option<[u8; 32]>,
    ) -> Result<Box<dyn Link>> {
        let (url, secure) = connector_url(url)?;
        let tls = if secure {
            Some(TlsConnector::Rustls(Arc::new(tls::client_config(
                bound_spki,
            )?)))
        } else {
            None
        };
        connect_socket(url, tls, proxy.cloned()).await
    }
}

async fn connect_socket(
    url: String,
    tls: Option<TlsConnector>,
    proxy: Option<ProxyConfig>,
) -> Result<Box<dyn Link>> {
    // The caller may be a platform-thread LocalSet. Establish the tunnel and
    // WebSocket, including certificate verification, on a runtime worker.
    let mut task = tokio::task::JoinSet::new();
    task.spawn(async move {
        let config = WebSocketConfig::default()
            .max_message_size(Some(framed::MAX_FRAME_SIZE))
            .max_frame_size(Some(framed::MAX_FRAME_SIZE));
        let (socket, _) = if let Some(proxy) = proxy {
            let uri = url
                .parse::<hyper::Uri>()
                .map_err(|_| Error::UnsupportedTarget)?;
            let host = uri.host().ok_or(Error::UnsupportedTarget)?;
            let default_port = if uri.scheme_str() == Some("wss") {
                443
            } else {
                80
            };
            let stream = proxy
                .connect(host, uri.port_u16().unwrap_or(default_port))
                .await?;
            stream.set_nodelay(true)?;
            tokio_tungstenite::client_async_tls_with_config(url.as_str(), stream, Some(config), tls)
                .await
        } else {
            tokio_tungstenite::connect_async_tls_with_config(url.as_str(), Some(config), true, tls)
                .await
        }
        .map_err(|error| Error::WebSocket(error.to_string()))?;
        let (local_addr, peer_addr) = match socket.get_ref() {
            tokio_tungstenite::MaybeTlsStream::Plain(stream) => {
                (stream.local_addr()?, stream.peer_addr()?)
            }
            tokio_tungstenite::MaybeTlsStream::Rustls(stream) => (
                stream.get_ref().0.local_addr()?,
                stream.get_ref().0.peer_addr()?,
            ),
            _ => return Err(Error::WebSocket("unsupported socket backend".into())),
        };
        Ok(from_websocket(
            socket,
            Role::Client,
            Some(local_addr),
            Some(peer_addr),
        ))
    });
    task.join_next()
        .await
        .expect("one WebSocket connection task")
        .map_err(|_| Error::WebSocket("connection task failed".into()))?
}

/// Wraps an upgraded axum socket without binding an HTTP server.
#[cfg(feature = "axum")]
pub fn from_axum(
    socket: axum::extract::ws::WebSocket,
    role: Role,
    local_addr: Option<std::net::SocketAddr>,
    peer_addr: Option<std::net::SocketAddr>,
) -> Box<dyn Link> {
    use axum::extract::ws::Message as AxumMessage;
    let (sink, stream) = socket.split();
    let incoming = stream.filter_map(|message| {
        futures::future::ready(match message {
            Ok(AxumMessage::Binary(bytes)) => Some(framed::decode(&bytes)),
            Ok(AxumMessage::Close(_)) => Some(Err(Error::Closed("peer closed WebSocket".into()))),
            Ok(AxumMessage::Ping(_) | AxumMessage::Pong(_)) => None,
            Ok(AxumMessage::Text(_)) => Some(Err(Error::Protocol(
                "expected binary WebSocket message".into(),
            ))),
            Err(error) => Some(Err(Error::WebSocket(error.to_string()))),
        })
    });
    let outgoing = sink
        .sink_map_err(|error| Error::WebSocket(error.to_string()))
        .with(|frame: Frame| {
            futures::future::ready(framed::encode(&frame).map(AxumMessage::Binary))
        });
    framed::from_frame_io(
        incoming,
        outgoing,
        role,
        LinkMetrics {
            rtt: None,
            loss_rate: None,
            estimated_bandwidth: None,
            local_addr,
            peer_addr,
            kind: TransportKind::WebSocket,
        },
    )
}

#[cfg(test)]
#[path = "../tests/support/tls_worker.rs"]
mod tls_worker;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn certificate_verification_runs_off_the_polling_thread() {
        tls_worker::assert_verification_on_worker(|address, tls| async move {
            let result = connect_socket(
                format!("wss://{address}/link"),
                Some(TlsConnector::Rustls(Arc::new(tls))),
                None,
            )
            .await;
            assert!(
                matches!(result, Err(Error::WebSocket(error)) if error.contains("certificate"))
            );
        });
    }

    #[test]
    fn supported_schemes_preserve_security_and_request_path() {
        for scheme in ["ws", "http", "WS", "HTTP"] {
            assert_eq!(
                connector_url(&format!("{scheme}://example.com/link?key=value")).unwrap(),
                ("ws://example.com/link?key=value".into(), false)
            );
        }
        for scheme in ["wss", "https", "WSS", "HTTPS"] {
            assert_eq!(
                connector_url(&format!("{scheme}://example.com/link")).unwrap(),
                ("wss://example.com/link".into(), true)
            );
        }
        assert!(connector_url("ftp://example.com").is_err());
        assert!(connector_url("example.com").is_err());
    }

    #[tokio::test]
    async fn wss_rejects_a_self_signed_server_with_the_platform_verifier() {
        let identity = rcgen::generate_simple_self_signed(vec!["127.0.0.1".into()]).unwrap();
        let config = rustls::ServerConfig::builder_with_provider(Arc::new(
            rustls::crypto::ring::default_provider(),
        ))
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_no_client_auth()
        .with_single_cert(
            vec![identity.cert.der().clone()],
            rustls::pki_types::PrivatePkcs8KeyDer::from(identity.signing_key.serialize_der())
                .into(),
        )
        .unwrap();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let server = async {
            let (stream, _) = listener.accept().await.unwrap();
            tokio_rustls::TlsAcceptor::from(Arc::new(config))
                .accept(stream)
                .await
        };
        let target = Target::WebSocket(format!("https://{address}/link"));
        let (client, server) = tokio::time::timeout(std::time::Duration::from_secs(5), async {
            tokio::join!(WebSocketConnector.connect(&target), server)
        })
        .await
        .unwrap();
        assert!(
            matches!(client, Err(Error::WebSocket(ref error)) if error.contains("certificate"))
        );
        assert!(server.is_err());
    }
}
