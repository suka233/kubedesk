//! TCP tunnels for explicitly configured SOCKS5 and HTTP CONNECT proxies.

use std::{fmt, net::IpAddr, str::FromStr, sync::Arc, time::Duration};

use base64::{Engine, prelude::BASE64_STANDARD};
use hyper::{Uri, client::conn::http1, header};
use hyper_util::{
    client::legacy::connect::{
        HttpConnector,
        proxy::{SocksV5, Tunnel},
    },
    rt::TokioIo,
};
use percent_encoding::percent_decode_str;
use reqwest::Url;
use tokio::{net::TcpStream, time::Instant};
use tokio_tungstenite::MaybeTlsStream;
use tower::Service;

use crate::tls;

/// Invalid proxy settings or a failed operation through a configured proxy.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("invalid proxy configuration: {0}")]
    Invalid(&'static str),
    #[error("proxy connection failed: {0}")]
    Connect(String),
    #[error("proxy connection timed out")]
    ConnectTimeout,
    #[error("request through proxy failed: {0}")]
    Request(String),
    #[error("request through proxy failed: {0}")]
    TlsHandshake(#[source] std::io::Error),
    #[error("request through proxy timed out")]
    RequestTimeout,
}

/// Leaf SPKI digest attached to an HTTPS response from a proxy tunnel.
#[derive(Clone, Copy, Debug)]
pub struct PeerSpki(pub [u8; 32]);

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum Kind {
    Socks5,
    Http,
}

/// Validated proxy endpoint. Debug output omits credentials.
#[derive(Clone, Eq, PartialEq)]
pub struct ProxyConfig {
    kind: Kind,
    endpoint: Uri,
    credentials: Option<(String, String)>,
}

impl fmt::Debug for ProxyConfig {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("ProxyConfig")
            .field("kind", &self.kind)
            .field("endpoint", &self.endpoint)
            .finish_non_exhaustive()
    }
}

impl FromStr for ProxyConfig {
    type Err = Error;

    fn from_str(value: &str) -> Result<Self, Error> {
        let (scheme, authority) = value
            .split_once("://")
            .ok_or(Error::Invalid("expected a SOCKS5 or HTTP proxy URL"))?;
        let kind = match scheme.to_ascii_lowercase().as_str() {
            "socks5" => Kind::Socks5,
            "http" => Kind::Http,
            _ => return Err(Error::Invalid("expected a SOCKS5 or HTTP proxy URL")),
        };
        let authority = authority.strip_suffix('/').unwrap_or(authority);
        if authority.contains(['/', '\\', '?', '#'])
            || authority
                .chars()
                .any(|c| c.is_whitespace() || c.is_control())
        {
            return Err(Error::Invalid(
                "expected only a host, port and optional credentials",
            ));
        }
        let port = authority
            .rsplit_once(':')
            .and_then(|(_, port)| port.parse::<u16>().ok())
            .filter(|port| *port != 0)
            .ok_or(Error::Invalid("port must be 1 through 65535"))?;
        // Both proxy protocols use the same hostname and IP address syntax.
        let url = Url::parse(&format!("http://{authority}"))
            .map_err(|_| Error::Invalid("invalid proxy host or credentials"))?;
        let host = url
            .host_str()
            .ok_or(Error::Invalid("proxy host is required"))?;
        let endpoint = format!("http://{host}:{port}")
            .parse()
            .map_err(|_| Error::Invalid("invalid proxy host or port"))?;
        let credentials = if authority.contains('@') {
            let username = decode_credential(url.username())?;
            let password = decode_credential(url.password().unwrap_or_default())?;
            if username.is_empty() {
                return Err(Error::Invalid(
                    "proxy username is required with credentials",
                ));
            }
            match kind {
                Kind::Http if username.contains(':') => {
                    return Err(Error::Invalid("HTTP proxy username cannot contain a colon"));
                }
                Kind::Socks5 if username.len() > 255 || !(1..=255).contains(&password.len()) => {
                    return Err(Error::Invalid(
                        "SOCKS5 credentials must each contain 1 to 255 UTF-8 bytes",
                    ));
                }
                _ => {}
            }
            Some((username, password))
        } else {
            None
        };
        Ok(Self {
            kind,
            endpoint,
            credentials,
        })
    }
}

fn decode_credential(value: &str) -> Result<String, Error> {
    let decoded = percent_decode_str(value)
        .decode_utf8()
        .map_err(|_| Error::Invalid("proxy credentials must be UTF-8"))?;
    if decoded.chars().any(char::is_control) {
        return Err(Error::Invalid(
            "proxy credentials cannot contain control characters",
        ));
    }
    Ok(decoded.into_owned())
}

impl ProxyConfig {
    /// Builds a tunnel to a hostname or IP address. Name resolution happens at the proxy.
    pub(crate) async fn connect(&self, host: &str, port: u16) -> Result<TcpStream, Error> {
        let destination = format!("http://{host}:{port}")
            .parse::<Uri>()
            .map_err(|_| Error::Connect("invalid destination".into()))?;
        let connector = HttpConnector::new();
        let stream = match self.kind {
            Kind::Http => {
                let mut tunnel = Tunnel::new(self.endpoint.clone(), connector);
                if let Some((user, password)) = &self.credentials {
                    let value = BASE64_STANDARD.encode(format!("{user}:{password}"));
                    tunnel =
                        tunnel.with_auth(format!("Basic {value}").parse().expect("base64 header"));
                }
                tunnel.call(destination).await.map_err(connect_error)?
            }
            Kind::Socks5 => {
                let mut tunnel = SocksV5::new(self.endpoint.clone(), connector);
                if let Some((user, password)) = &self.credentials {
                    tunnel = tunnel.with_auth(user.clone(), password.clone());
                }
                tunnel.call(destination).await.map_err(connect_error)?
            }
        };
        Ok(stream.into_inner())
    }

    /// Executes a single HTTP(S) request over a tunnel, retaining origin TLS and Host.
    /// `addresses` pins the target to already validated IPs when required by the caller.
    pub async fn send_http(
        &self,
        request: reqwest::Request,
        timeout: Duration,
        connect_timeout: Duration,
        addresses: &[IpAddr],
    ) -> Result<reqwest::Response, Error> {
        self.send_http_with_tls(request, timeout, connect_timeout, addresses, None)
            .await
    }

    /// Executes a tunneled request using the supplied origin TLS configuration.
    /// `None` uses system trust. A TLS response carries its [`PeerSpki`].
    pub async fn send_http_with_tls(
        &self,
        request: reqwest::Request,
        timeout: Duration,
        connect_timeout: Duration,
        addresses: &[IpAddr],
        config: Option<&rustls::ClientConfig>,
    ) -> Result<reqwest::Response, Error> {
        let deadline = Instant::now() + request.timeout().copied().unwrap_or(timeout);
        let url = request.url();
        let host = url
            .host_str()
            .ok_or_else(|| Error::Request("missing destination host".into()))?;
        let port = url
            .port_or_known_default()
            .ok_or_else(|| Error::Request("missing destination port".into()))?;
        let connect = async {
            let stream = if addresses.is_empty() {
                self.connect(host, port).await?
            } else {
                let mut result = Err(Error::Connect("no destination addresses".into()));
                for address in addresses {
                    let authority = std::net::SocketAddr::new(*address, port).to_string();
                    let (host, _) = authority
                        .rsplit_once(':')
                        .expect("socket address with port");
                    result = self.connect(host, port).await;
                    if result.is_ok() {
                        break;
                    }
                }
                result?
            };
            if url.scheme() == "https" {
                let name = rustls::pki_types::ServerName::try_from(
                    host.trim_matches(['[', ']']).to_owned(),
                )
                .map_err(|_| Error::Request("invalid TLS server name".into()))?;
                let tls = match config {
                    Some(config) => config.clone(),
                    None => tls::client_config(None).map_err(request_error)?,
                };
                let stream = tokio_rustls::TlsConnector::from(Arc::new(tls))
                    .connect(name, stream)
                    .await
                    .map_err(Error::TlsHandshake)?;
                Ok(MaybeTlsStream::Rustls(stream))
            } else {
                Ok(MaybeTlsStream::Plain(stream))
            }
        };
        let stream =
            tokio::time::timeout_at(deadline.min(Instant::now() + connect_timeout), connect)
                .await
                .map_err(|_| Error::ConnectTimeout)??;
        let peer_spki = match &stream {
            MaybeTlsStream::Rustls(stream) => stream
                .get_ref()
                .1
                .peer_certificates()
                .and_then(|chain| chain.first())
                .and_then(|certificate| tls::spki_sha256(certificate.as_ref())),
            _ => None,
        };

        let mut request =
            hyper::Request::<reqwest::Body>::try_from(request).map_err(request_error)?;
        let uri = request.uri();
        let authority = uri.authority().expect("HTTP request URL has authority");
        let host = header::HeaderValue::from_str(authority.as_str()).map_err(request_error)?;
        let path = uri
            .path_and_query()
            .expect("HTTP request URL has path")
            .as_str()
            .parse()
            .map_err(request_error)?;
        *request.uri_mut() = path;
        request.headers_mut().insert(header::HOST, host);
        request.headers_mut().insert(
            header::CONNECTION,
            header::HeaderValue::from_static("close"),
        );
        tokio::time::timeout_at(deadline, async {
            let (mut sender, connection) = http1::handshake(TokioIo::new(stream))
                .await
                .map_err(request_error)?;
            tokio::spawn(async move {
                let _ = tokio::time::timeout_at(deadline, connection).await;
            });
            let mut response = sender.send_request(request).await.map_err(request_error)?;
            if let Some(spki) = peer_spki {
                response.extensions_mut().insert(PeerSpki(spki));
            }
            Ok(response.map(reqwest::Body::wrap).into())
        })
        .await
        .map_err(|_| Error::RequestTimeout)?
    }
}

fn connect_error(error: impl fmt::Display) -> Error {
    Error::Connect(error.to_string())
}

fn request_error(error: impl fmt::Display) -> Error {
    Error::Request(error.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_proxy_urls_and_redacts_credentials() {
        let proxy: ProxyConfig = "socks5://ex%40mple:p%2Ba%3Ass@[::1]:1080".parse().unwrap();
        assert_eq!(proxy.endpoint, "http://[::1]:1080/");
        assert_eq!(proxy.credentials, Some(("ex@mple".into(), "p+a:ss".into())));
        assert!(!format!("{proxy:?}").contains("p+a:ss"));
        assert!("http://example.com:80".parse::<ProxyConfig>().is_ok());
        for invalid in [
            "https://example.com:443",
            "http://example.com",
            "http://:80",
            "http://example.com:0",
            "http://example.com:65536",
            "http://example.com:80/path",
            "http://user%3Aname:p@example.com:80",
            "socks5://user@example.com:1080",
            "socks5://user:p%0A@example.com:1080",
        ] {
            assert!(invalid.parse::<ProxyConfig>().is_err(), "{invalid}");
        }
    }
}
