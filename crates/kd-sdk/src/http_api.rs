use std::{net::IpAddr, time::Duration};

use kd_core::internal::{kd_rendezvous::discover_bound_api, kd_transport::tls};
use reqwest::{Client, Method, Url};
use serde_json::Value;

use crate::{Error, ProxyConfig, Result};

const TRANSPORT_FAILED: &str = "API transport failed";

/// Shared credential transport. HTTP DNS answers are checked and pinned per request.
pub(crate) struct Api {
    pub endpoint: Url,
    server: Url,
    server_key: Option<[u8; 32]>,
    tls: rustls::ClientConfig,
    proxy: Option<ProxyConfig>,
}
impl Api {
    pub fn new(server: &str, proxy: Option<&ProxyConfig>) -> Result<Self> {
        let mut endpoint = Url::parse(server).map_err(|_| invalid())?;
        if !matches!(endpoint.scheme(), "http" | "https")
            || endpoint.host().is_none()
            || !endpoint.username().is_empty()
            || endpoint.password().is_some()
            || endpoint.query().is_some()
            || endpoint.fragment().is_some()
            || endpoint.port_or_known_default() == Some(0)
        {
            return Err(invalid());
        }
        if endpoint.scheme() == "http"
            && let Some(ip) = literal_ip(&endpoint)
            && !local(ip)
        {
            return Err(Error::InsecureTransport);
        }
        let server = endpoint.clone();
        endpoint.set_path(&format!(
            "{}/api/v1/",
            endpoint.path().trim_end_matches('/')
        ));
        let tls = tls::client_config(None).map_err(|_| network())?;
        Ok(Self {
            endpoint,
            server,
            server_key: None,
            tls,
            proxy: proxy.cloned(),
        })
    }

    pub fn for_desk(server: &str, desk: &crate::KubeDesk) -> Result<Self> {
        let mut api = Self::new(server, desk.proxy())?;
        if api.server.scheme() == "https"
            && desk
                .node
                .server_address()
                .and_then(|address| Url::parse(address).ok())
                .is_some_and(|address| {
                    address.as_str().trim_end_matches('/')
                        == api.server.as_str().trim_end_matches('/')
                })
        {
            api.server_key = desk.server_public_key()?;
        }
        Ok(api)
    }

    pub async fn send(
        &self,
        method: Method,
        path: &str,
        token: Option<&str>,
        body: Option<&Value>,
    ) -> Result<Value> {
        let (endpoint, tls) = if let Some(key) = self.server_key
            && let Some((mut api, spki)) =
                discover_bound_api(self.server.as_str(), self.proxy.as_ref(), key)
                    .await
                    .map_err(kd_core::Error::from)?
        {
            api.set_path(&format!("{}/v1/", api.path().trim_end_matches('/')));
            (api, tls::client_config(Some(spki)).map_err(|_| network())?)
        } else {
            (self.endpoint.clone(), self.tls.clone())
        };
        let url = endpoint.join(path).map_err(|_| invalid())?;
        // Paths are built internally, with every untrusted segment encoded separately.
        if url.origin() != endpoint.origin() || !url.path().starts_with(endpoint.path()) {
            return Err(invalid());
        }
        let timeout = Duration::from_secs(if path == "auth/login" { 60 } else { 10 });
        let proxy = self.proxy.clone();
        let token = token.map(|token| zeroize::Zeroizing::new(token.to_owned()));
        let body = body
            .map(serde_json::to_vec)
            .transpose()
            .map_err(|_| invalid())?;
        // DNS, TLS verification and response I/O must not run on a caller's
        // platform-thread LocalSet. Cancellation also aborts this worker.
        let mut task = tokio::task::JoinSet::new();
        task.spawn(async move {
            let mut builder = Client::builder()
                .use_preconfigured_tls(tls.clone())
                .no_proxy()
                .redirect(reqwest::redirect::Policy::none())
                .timeout(timeout);
            let mut validated_ips = Vec::new();
            if url.scheme() == "http" {
                let host = url.host_str().ok_or_else(invalid)?;
                let port = url.port_or_known_default().ok_or_else(invalid)?;
                if let Some(ip) = literal_ip(&url) {
                    validate_addresses(&[ip])?;
                } else {
                    let addresses: Vec<_> = tokio::time::timeout(
                        Duration::from_secs(10),
                        tokio::net::lookup_host((host, port)),
                    )
                    .await
                    .map_err(|_| network())?
                    .map_err(|_| network())?
                    .collect();
                    validated_ips = addresses.iter().map(|a| a.ip()).collect();
                    validate_addresses(&validated_ips)?;
                    if proxy.is_none() {
                        builder = builder.resolve_to_addrs(host, &addresses);
                    }
                }
            }
            let http = builder.build().map_err(|_| network())?;
            let mut request = http.request(method, url);
            if let Some(token) = token {
                request = request.bearer_auth(token.as_str());
            }
            if let Some(body) = body {
                request = request
                    .header(reqwest::header::CONTENT_TYPE, "application/json")
                    .body(body);
            }
            let mut response = if let Some(proxy) = proxy {
                proxy
                    .send_http_with_tls(
                        request.build().map_err(|_| network())?,
                        timeout,
                        Duration::from_secs(10),
                        &validated_ips,
                        Some(&tls),
                    )
                    .await?
            } else {
                request.send().await.map_err(|_| network())?
            };
            let status = response.status();
            let retry_after_header = response
                .headers()
                .get(reqwest::header::RETRY_AFTER)
                .and_then(|value| value.to_str().ok())
                .and_then(|value| value.parse::<u32>().ok());
            let mut bytes = zeroize::Zeroizing::new(Vec::new());
            while let Some(chunk) = response.chunk().await.map_err(|_| network())? {
                if bytes.len() + chunk.len() > 4 * 1024 * 1024 {
                    return Err(Error::Connection("API response exceeds limit".into()));
                }
                bytes.extend_from_slice(&chunk);
            }
            if !status.is_success() {
                let value: Value = serde_json::from_slice(&bytes).unwrap_or(Value::Null);
                let code = value["error"]["code"]
                    .as_str()
                    .filter(|s| {
                        s.len() <= 64 && s.bytes().all(|b| b.is_ascii_lowercase() || b == b'_')
                    })
                    .unwrap_or("http_error")
                    .to_owned();
                let retry_after = value["error"]["retry_after"]
                    .as_u64()
                    .and_then(|seconds| u32::try_from(seconds).ok())
                    .or(retry_after_header);
                return Err(Error::Api {
                    status: status.as_u16(),
                    code,
                    retry_after,
                });
            }
            if bytes.is_empty() {
                return Ok(Value::Null);
            }
            serde_json::from_slice(&bytes)
                .map_err(|_| Error::Connection("Invalid API response".into()))
        });
        task.join_next()
            .await
            .expect("one API request task")
            .map_err(|_| network())?
    }
}
fn literal_ip(url: &Url) -> Option<IpAddr> {
    url.host_str()?
        .trim_start_matches('[')
        .trim_end_matches(']')
        .parse()
        .ok()
}
fn validate_addresses(addresses: &[IpAddr]) -> Result<()> {
    if addresses.is_empty() || addresses.iter().any(|ip| !local(*ip)) {
        return Err(Error::InsecureTransport);
    }
    Ok(())
}
fn local(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => {
            let [a, b, _, _] = ip.octets();
            ip.is_loopback()
                || ip.is_private()
                || ip.is_link_local()
                || a == 100 && (64..=127).contains(&b)
        }
        IpAddr::V6(ip) => {
            if let Some(ip) = ip.to_ipv4_mapped() {
                return local(ip.into());
            }
            let segment = ip.segments()[0];
            ip.is_loopback() || segment & 0xfe00 == 0xfc00 || segment & 0xffc0 == 0xfe80
        }
    }
}
pub(crate) fn segment(value: &str) -> Result<String> {
    if value.is_empty() || value == "." || value == ".." {
        return Err(invalid());
    }
    let mut url = Url::parse("https://example.com/").expect("static URL");
    url.path_segments_mut().expect("HTTP path").push(value);
    Ok(url.path()[1..].into())
}
fn invalid() -> Error {
    Error::Connection("Invalid API endpoint or identifier".into())
}
fn network() -> Error {
    Error::Connection(TRANSPORT_FAILED.into())
}

pub(crate) fn is_transport_error(error: &Error) -> bool {
    matches!(error, Error::Connection(message) if message == TRANSPORT_FAILED)
        || matches!(error, Error::Proxy(_))
}

#[cfg(test)]
#[path = "../../kd-transport/tests/support/tls_worker.rs"]
mod tls_worker;

#[cfg(test)]
mod tests {
    use super::*;
    use kd_testkit::proxy::{Protocol, TestProxy};
    use std::net::Ipv4Addr;

    #[test]
    fn certificate_verification_runs_off_the_polling_thread() {
        tls_worker::assert_verification_on_worker(|address, tls| async move {
            let mut api = Api::new(&format!("https://{address}"), None).unwrap();
            api.tls = tls;
            assert!(matches!(
                api.send(Method::GET, "devices", None, None).await,
                Err(Error::Connection(_))
            ));
        });
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 1)]
    async fn cancelling_a_request_closes_the_worker_connection() {
        use tokio::io::AsyncReadExt;

        for protocol in [None, Some(Protocol::Http), Some(Protocol::Socks5)] {
            let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let address = listener.local_addr().unwrap();
            let proxy = match protocol {
                Some(protocol) => Some(TestProxy::start(protocol, address, false).await),
                None => None,
            };
            let settings = proxy.as_ref().map(|proxy| proxy.url(None).parse().unwrap());
            let api = Api::new(&format!("http://{address}"), settings.as_ref()).unwrap();
            let request =
                tokio::spawn(async move { api.send(Method::GET, "devices", None, None).await });
            let (mut stream, _) = listener.accept().await.unwrap();
            let mut bytes = [0; 4096];
            assert!(stream.read(&mut bytes).await.unwrap() > 0);
            request.abort();
            assert!(request.await.unwrap_err().is_cancelled());
            // The peer must see EOF while it is still holding the response.
            tokio::time::timeout(Duration::from_secs(2), async {
                while stream.read(&mut bytes).await.unwrap() != 0 {}
            })
            .await
            .unwrap_or_else(|_| {
                panic!("cancelled API request retained its connection: {protocol:?}")
            });
        }
    }

    #[tokio::test]
    async fn dropping_a_proxied_response_closes_the_worker_connection() {
        use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let proxy = TestProxy::start(Protocol::Http, address, false).await;
        let settings: ProxyConfig = proxy.url(None).parse().unwrap();
        let server = async {
            let (stream, _) = listener.accept().await.unwrap();
            let mut stream = BufReader::new(stream);
            let mut line = String::new();
            loop {
                assert!(stream.read_line(&mut line).await.unwrap() > 0);
                if line == "\r\n" {
                    break;
                }
                line.clear();
            }
            stream
                .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nx")
                .await
                .unwrap();
            assert_eq!(stream.read(&mut [0]).await.unwrap(), 0);
        };
        let client = async {
            let timeout = Duration::from_secs(10);
            let request =
                reqwest::Request::new(Method::GET, format!("http://{address}").parse().unwrap());
            let mut response = settings
                .send_http(request, timeout, timeout, &[])
                .await
                .unwrap();
            assert_eq!(response.chunk().await.unwrap().unwrap(), "x");
            tokio::select! {
                biased;
                _ = response.chunk() => panic!("expected an incomplete body"),
                () = tokio::task::yield_now() => {}
            }
            drop(response);
        };
        tokio::time::timeout(Duration::from_secs(2), async {
            tokio::join!(server, client)
        })
        .await
        .expect("cancelled response retained its connection");
    }

    #[test]
    fn exact_cleartext_ranges_and_mixed_dns_answers() {
        for address in [
            Ipv4Addr::new(127, 0, 0, 1).to_string(),
            Ipv4Addr::new(10, 0, 0, 1).to_string(),
            Ipv4Addr::new(172, 16, 0, 1).to_string(),
            Ipv4Addr::new(172, 31, 255, 255).to_string(),
            Ipv4Addr::new(192, 168, 0, 1).to_string(),
            Ipv4Addr::new(169, 254, 0, 1).to_string(),
            Ipv4Addr::new(100, 64, 0, 1).to_string(),
            Ipv4Addr::new(100, 127, 255, 255).to_string(),
            "::1".to_string(),
            "fc00::1".to_string(),
            "fdff::1".to_string(),
            "fe80::1".to_string(),
            "febf::1".to_string(),
            "::ffff:127.0.0.1".to_string(),
        ] {
            assert!(local(address.parse().unwrap()), "{address}");
        }
        for address in [
            "192.0.2.1",
            "172.15.255.255",
            "172.32.0.1",
            "100.63.255.255",
            "100.128.0.1",
            "0.0.0.0",
            "224.0.0.1",
            "::",
            "fec0::1",
            "2001:db8::1",
            "::ffff:192.0.2.1",
        ] {
            assert!(!local(address.parse().unwrap()), "{address}");
        }
        assert!(validate_addresses(&[]).is_err());
        assert!(
            validate_addresses(&["127.0.0.1".parse().unwrap(), "192.0.2.1".parse().unwrap()])
                .is_err()
        );
        assert!(Api::new("https://example.com", None).is_ok());
        assert!(matches!(
            Api::new("http://192.0.2.1", None),
            Err(Error::InsecureTransport)
        ));
        assert_eq!(segment("x/y?z").unwrap(), "x%2Fy%3Fz");
    }
}
