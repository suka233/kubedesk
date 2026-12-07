use std::{
    io,
    sync::{Arc, Mutex},
    time::Duration,
};

use base64::{Engine, prelude::BASE64_STANDARD};
use kd_crypto::PublicIdentity;
use kd_transport::{
    Error as TransportError,
    proxy::{Error as ProxyError, PeerSpki, ProxyConfig},
    tls,
};
use rustls::{
    DigitallySignedStruct, SignatureScheme,
    client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier},
    crypto::{WebPkiSupportedAlgorithms, verify_tls12_signature, verify_tls13_signature},
    pki_types::{CertificateDer, ServerName, UnixTime},
};
use serde::{Deserialize, Serialize};
use tokio::sync::OnceCell;

use crate::{Error, Result};

struct CachedDiscovery {
    urls: Vec<reqwest::Url>,
    proxy: Option<ProxyConfig>,
    document: Arc<OnceCell<ServerInfo>>,
}

static DISCOVERY: Mutex<Vec<CachedDiscovery>> = Mutex::new(Vec::new());

/// Relay addresses advertised by a server.
#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct RelayInfo {
    pub quic: String,
    pub ws: String,
}

/// The discovery document. Connections require a successful [`ServerPin::verify`].
#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct ServerInfo {
    pub version: u32,
    pub server_key: String,
    pub quic: String,
    pub ws: String,
    pub api: String,
    pub relay: RelayInfo,
    /// The server can register an outgoing-only identity without publishing it.
    #[serde(default)]
    pub controller_only: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    tls_binding: Option<serde_json::Value>,
    #[serde(skip)]
    self_signed_spki: Option<[u8; 32]>,
    #[serde(skip)]
    pinned_key: Option<PublicIdentity>,
    #[serde(skip)]
    discovery_urls: Vec<reqwest::Url>,
}

#[derive(Deserialize)]
struct TlsBinding {
    spki_sha256: String,
    signature: String,
}

impl ServerInfo {
    /// Validates and returns the advertised Ed25519 identity.
    pub fn public_key(&self) -> Result<PublicIdentity> {
        let bytes = BASE64_STANDARD
            .decode(&self.server_key)
            .map_err(|_| Error::Discovery("invalid server key encoding".into()))?;
        let bytes = bytes
            .try_into()
            .map_err(|_| Error::Discovery("invalid server key length".into()))?;
        Ok(PublicIdentity::from_bytes(bytes)?)
    }

    pub(crate) fn pinned_key(&self) -> Result<PublicIdentity> {
        let pin = self.pinned_key.ok_or(Error::UnpinnedServer)?;
        if pin != self.public_key()? {
            return Err(Error::ServerKeyMismatch);
        }
        Ok(pin)
    }

    /// Whether discovery used an identity-signed binding instead of system trust.
    pub fn self_signed_tls(&self) -> bool {
        self.self_signed_spki.is_some()
    }

    /// Leaf SPKI to accept at the advertised endpoints after verifying the server pin.
    pub fn bound_tls_spki(&self) -> Option<[u8; 32]> {
        self.pinned_key().ok()?;
        self.self_signed_spki
    }

    fn verify_tls_binding(&mut self, observed_spki: [u8; 32]) -> Option<()> {
        let binding: TlsBinding = serde_json::from_value(self.tls_binding.take()?).ok()?;
        let spki = BASE64_STANDARD.decode(binding.spki_sha256).ok()?;
        if spki.as_slice() != observed_spki {
            return None;
        }
        let signature = BASE64_STANDARD.decode(binding.signature).ok()?;
        if !self
            .public_key()
            .ok()?
            .verify_tls_binding(&observed_spki, &signature.try_into().ok()?)
        {
            return None;
        }
        self.self_signed_spki = Some(observed_spki);
        Some(())
    }

    fn validate(&self) -> Result<()> {
        if self.version != kd_proto::PROTOCOL_VERSION {
            return Err(Error::ProtocolVersion(self.version));
        }
        self.public_key()?;
        for address in [&self.quic, &self.relay.quic] {
            // URL parsing checks bracketed IPv6, a host, and an explicit port.
            let url = reqwest::Url::parse(&format!("https://{address}"))
                .map_err(|_| Error::Discovery("invalid QUIC address".into()))?;
            if url.host_str().is_none()
                || !address
                    .rsplit_once(':')
                    .is_some_and(|(_, port)| port.parse::<u16>().is_ok_and(|port| port != 0))
                || url.path() != "/"
                || !url.username().is_empty()
                || url.password().is_some()
                || url.query().is_some()
                || url.fragment().is_some()
            {
                return Err(Error::Discovery("invalid QUIC address".into()));
            }
        }
        for (address, schemes) in [
            (&self.ws, &["ws", "wss"][..]),
            (&self.relay.ws, &["ws", "wss"][..]),
            (&self.api, &["http", "https"][..]),
        ] {
            let url = reqwest::Url::parse(address)
                .map_err(|_| Error::Discovery("invalid endpoint URL".into()))?;
            if !schemes.contains(&url.scheme())
                || url.host_str().is_none()
                || !url.username().is_empty()
                || url.password().is_some()
                || url.fragment().is_some()
            {
                return Err(Error::Discovery("invalid endpoint URL".into()));
            }
        }
        Ok(())
    }

    pub(crate) async fn rediscover(&self, proxy: Option<&ProxyConfig>) -> Result<Option<Self>> {
        if self.discovery_urls.is_empty() {
            return Ok(None);
        }
        let (mut info, _) = fetch_discovery(&self.discovery_urls, proxy).await?;
        ServerPin::Manual(self.pinned_key()?).verify(&mut info)?;
        Ok(Some(info))
    }
}

/// Trust supplied by a build, a user, or a persisted first-use decision.
#[derive(Clone, Debug)]
pub enum ServerPin {
    BuiltIn(PublicIdentity),
    Manual(PublicIdentity),
    Tofu(Option<PublicIdentity>),
}

/// First-use status for the caller's risk prompt and persistence.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PinStatus {
    pub first_use: bool,
    pub fingerprint: String,
}

impl ServerPin {
    /// Checks a discovery key, retaining the previous pin on mismatch.
    /// Persist a new TOFU key and show its fingerprint/risk before normal use.
    pub fn verify(&mut self, info: &mut ServerInfo) -> Result<PinStatus> {
        info.validate()?;
        let presented = info.public_key()?;
        let (expected, first_use) = match self {
            Self::BuiltIn(key) | Self::Manual(key) => (Some(*key), false),
            Self::Tofu(key) => (*key, key.is_none()),
        };
        if expected.is_some_and(|key| key != presented) {
            return Err(Error::ServerKeyMismatch);
        }
        if let Self::Tofu(key) = self {
            *key = Some(presented);
        }
        info.pinned_key = Some(presented);
        Ok(PinStatus {
            first_use,
            fingerprint: presented.fingerprint(),
        })
    }
}

/// Fetches `/.well-known/kubedesk`; bare addresses try HTTPS followed by HTTP.
/// Explicit HTTPS never falls back to HTTP. The response is limited to 64 KiB.
pub async fn discover(server_address: &str) -> Result<ServerInfo> {
    Ok(discover_with_proxy(server_address, None).await?.0)
}

/// Fetches discovery through the configured proxy and reports the URL that answered.
pub async fn discover_with_proxy(
    server_address: &str,
    proxy: Option<&ProxyConfig>,
) -> Result<(ServerInfo, reqwest::Url)> {
    let urls = discovery_urls(server_address)?;
    let result = fetch_discovery(&urls, proxy).await?;
    // Explicit discovery is always fresh and can update a cached server after
    // its advertised address or key changes.
    let mut cache = DISCOVERY.lock().expect("discovery cache poisoned");
    if let Some(entry) = cache
        .iter_mut()
        .find(|entry| entry.urls == urls && entry.proxy.as_ref() == proxy)
    {
        entry.document = Arc::new(OnceCell::new_with(Some(result.0.clone())));
    }
    Ok(result)
}

/// Shares one successful discovery per address and proxy route within this process.
/// Each caller must verify its own pin before connecting. Failures can be retried.
pub async fn discover_for_control(
    server_address: &str,
    proxy: Option<&ProxyConfig>,
) -> Result<ServerInfo> {
    let urls = discovery_urls(server_address)?;
    let document = {
        let mut cache = DISCOVERY.lock().expect("discovery cache poisoned");
        if let Some(entry) = cache
            .iter()
            .find(|entry| entry.urls == urls && entry.proxy.as_ref() == proxy)
        {
            entry.document.clone()
        } else {
            let document = Arc::new(OnceCell::new());
            cache.push(CachedDiscovery {
                urls: urls.clone(),
                proxy: proxy.cloned(),
                document: document.clone(),
            });
            document
        }
    };
    Ok(document
        .get_or_try_init(|| async { fetch_discovery(&urls, proxy).await.map(|(info, _)| info) })
        .await?
        .clone())
}

async fn fetch_discovery(
    urls: &[reqwest::Url],
    proxy: Option<&ProxyConfig>,
) -> Result<(ServerInfo, reqwest::Url)> {
    let tls = tls::discovery_config()?;
    let client = discovery_client(tls.clone())?;
    let mut last_error = Error::Discovery("no discovery address".into());
    for url in urls {
        match fetch_with_certificate_fallback(&client, &tls, url, proxy).await {
            Ok(mut info) => {
                info.discovery_urls = urls.to_vec();
                return Ok((info, url.clone()));
            }
            Err(error) => {
                let retry = error.can_retry();
                if tls::certificate_error(&last_error).is_none() {
                    last_error = error;
                }
                if !retry {
                    break;
                }
            }
        }
    }
    Err(original_discovery_error(last_error))
}

fn discovery_client(tls: rustls::ClientConfig) -> Result<reqwest::Client> {
    Ok(reqwest::Client::builder()
        .use_preconfigured_tls(tls)
        .timeout(Duration::from_secs(3))
        .redirect(reqwest::redirect::Policy::none())
        .tls_info(true)
        .build()?)
}

async fn fetch_with_certificate_fallback(
    client: &reqwest::Client,
    config: &rustls::ClientConfig,
    url: &reqwest::Url,
    proxy: Option<&ProxyConfig>,
) -> Result<ServerInfo> {
    let error = match fetch(client, config, url.clone(), proxy).await {
        Ok((info, _)) => return Ok(info),
        Err(error) => error,
    };
    if url.scheme() == "https"
        && tls::certificate_error(&error).is_some()
        && let Some(info) = fetch_bound_discovery(url.clone(), proxy).await
    {
        return Ok(info);
    }
    Err(error)
}

fn original_discovery_error(error: Error) -> Error {
    let Some(certificate) = tls::certificate_error(&error).cloned() else {
        return error;
    };
    match error {
        Error::Transport(TransportError::Proxy(ProxyError::TlsHandshake(error))) => {
            let error = ProxyError::TlsHandshake(io::Error::new(error.kind(), certificate));
            TransportError::from(error).into()
        }
        _ => Error::Certificate(certificate),
    }
}

async fn fetch_bound_discovery(
    url: reqwest::Url,
    proxy: Option<&ProxyConfig>,
) -> Option<ServerInfo> {
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let verifier = DiscoveryVerifier(provider.signature_verification_algorithms);
    let config = rustls::ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .ok()?
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(verifier))
        .with_no_client_auth();
    let client = discovery_client(config.clone()).ok()?;
    let (mut info, spki) = fetch(&client, &config, url, proxy).await.ok()?;
    info.verify_tls_binding(spki?)?;
    Some(info)
}

// Only used to get a credential-free discovery document. TLS still proves
// possession of the leaf key, and discovery checks that key against the binding.
#[derive(Debug)]
struct DiscoveryVerifier(WebPkiSupportedAlgorithms);

impl ServerCertVerifier for DiscoveryVerifier {
    fn verify_server_cert(
        &self,
        _: &CertificateDer<'_>,
        _: &[CertificateDer<'_>],
        _: &ServerName<'_>,
        _: &[u8],
        _: UnixTime,
    ) -> std::result::Result<ServerCertVerified, rustls::Error> {
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        certificate: &CertificateDer<'_>,
        signature: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
        verify_tls12_signature(message, certificate, signature, &self.0)
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        certificate: &CertificateDer<'_>,
        signature: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
        verify_tls13_signature(message, certificate, signature, &self.0)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.0.supported_schemes()
    }
}

/// Discovers and verifies a server in one operation.
pub async fn discover_with_pin(
    address: &str,
    pin: &mut ServerPin,
) -> Result<(ServerInfo, PinStatus)> {
    let mut info = discover(address).await?;
    let status = pin.verify(&mut info)?;
    Ok((info, status))
}

/// Refreshes the advertised HTTPS API and leaf SPKI using an existing server pin.
/// A missing binding leaves callers on their system-verified API route.
pub async fn discover_bound_api(
    address: &str,
    proxy: Option<&ProxyConfig>,
    key: [u8; 32],
) -> Result<Option<(reqwest::Url, [u8; 32])>> {
    let Ok((mut info, _)) = discover_with_proxy(address, proxy).await else {
        return Ok(None);
    };
    if !info.self_signed_tls() {
        return Ok(None);
    }
    ServerPin::Manual(PublicIdentity::from_bytes(key)?).verify(&mut info)?;
    let api = reqwest::Url::parse(&info.api).expect("validated discovery API URL");
    Ok(info
        .bound_tls_spki()
        .filter(|_| api.scheme() == "https")
        .map(|spki| (api, spki)))
}

fn discovery_urls(address: &str) -> Result<Vec<reqwest::Url>> {
    let raw = if address.contains("://") {
        vec![address.to_owned()]
    } else {
        vec![format!("https://{address}"), format!("http://{address}")]
    };
    raw.into_iter()
        .map(|address| {
            let mut url = reqwest::Url::parse(&address).map_err(|_| Error::InvalidServerAddress)?;
            if !["http", "https"].contains(&url.scheme())
                || url.host_str().is_none()
                || !url.username().is_empty()
                || url.password().is_some()
                || url.port() == Some(0)
                || url.query().is_some()
                || url.fragment().is_some()
            {
                return Err(Error::InvalidServerAddress);
            }
            url.set_path("/.well-known/kubedesk");
            Ok(url)
        })
        .collect()
}

async fn fetch(
    client: &reqwest::Client,
    tls_config: &rustls::ClientConfig,
    url: reqwest::Url,
    proxy: Option<&ProxyConfig>,
) -> Result<(ServerInfo, Option<[u8; 32]>)> {
    let client = client.clone();
    let tls_config = tls_config.clone();
    let proxy = proxy.cloned();
    // TLS verification may perform blocking platform I/O. Never poll it on a
    // caller's LocalSet; dropping the request must also cancel the worker.
    let mut task = tokio::task::JoinSet::new();
    task.spawn(async move {
        let request = client.get(url);
        let response = if let Some(proxy) = proxy {
            let timeout = Duration::from_secs(3);
            proxy
                .send_http_with_tls(request.build()?, timeout, timeout, &[], Some(&tls_config))
                .await
                .map_err(kd_transport::Error::from)?
        } else {
            request.send().await?
        };
        let mut response = response.error_for_status()?;
        let extensions = response.extensions();
        let spki = extensions.get::<PeerSpki>().map(|spki| spki.0).or_else(|| {
            let certificate = extensions
                .get::<reqwest::tls::TlsInfo>()?
                .peer_certificate()?;
            tls::spki_sha256(certificate)
        });
        let mut bytes = Vec::new();
        while let Some(chunk) = response.chunk().await? {
            if chunk.len() > 65536 - bytes.len() {
                return Err(Error::Discovery("discovery document too large".into()));
            }
            bytes.extend_from_slice(&chunk);
        }
        let info: ServerInfo = serde_json::from_slice(&bytes)?;
        info.validate()?;
        Ok((info, spki))
    });
    task.join_next()
        .await
        .expect("one discovery task")
        .map_err(|_| Error::Discovery("discovery task failed".into()))?
}

#[cfg(test)]
#[path = "../../kd-transport/tests/support/tls_worker.rs"]
mod tls_worker;

#[cfg(test)]
mod tls_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use kd_crypto::DeviceIdentity;

    #[test]
    fn certificate_verification_runs_off_the_polling_thread() {
        tls_worker::assert_verification_on_worker(|address, tls| async move {
            let client = reqwest::Client::builder()
                .no_proxy()
                .use_preconfigured_tls(tls.clone())
                .build()
                .unwrap();
            let url = format!("https://{address}/.well-known/kubedesk")
                .parse()
                .unwrap();
            assert!(matches!(
                fetch(&client, &tls, url, None).await,
                Err(Error::Http(_))
            ));
        });
    }

    #[test]
    fn address_schemes_and_first_use_pin() {
        assert_eq!(discovery_urls("example.com").unwrap().len(), 2);
        assert_eq!(discovery_urls("http://example.com:8080").unwrap().len(), 1);
        assert_eq!(
            discovery_urls("https://[::1]:443").unwrap()[0].path(),
            "/.well-known/kubedesk"
        );
        for bad in [
            "ftp://example.com",
            "http://name@example.com",
            "http://example.com:0",
            "",
        ] {
            assert!(discovery_urls(bad).is_err());
        }
        let key = DeviceIdentity::from_seed([1; 32]).public_identity();
        let mut info: ServerInfo = serde_json::from_value(serde_json::json!({
            "version": 1, "server_key": BASE64_STANDARD.encode(key.as_bytes()),
            "quic": "example.com:443", "ws": "wss://example.com/kd/ws", "api": "https://example.com/api",
            "relay": { "quic": "example.com:443", "ws": "wss://example.com/kd/ws" }
        })).unwrap();
        assert!(matches!(info.pinned_key(), Err(Error::UnpinnedServer)));
        let mut pin = ServerPin::Tofu(None);
        assert!(pin.verify(&mut info).unwrap().first_use);
        assert!(!pin.verify(&mut info).unwrap().first_use);
        info.server_key = BASE64_STANDARD.encode(
            DeviceIdentity::from_seed([2; 32])
                .public_identity()
                .as_bytes(),
        );
        assert!(matches!(
            pin.verify(&mut info),
            Err(Error::ServerKeyMismatch)
        ));
        assert!(matches!(info.pinned_key(), Err(Error::ServerKeyMismatch)));
        assert!(matches!(pin, ServerPin::Tofu(Some(old)) if old == key));
    }
}
