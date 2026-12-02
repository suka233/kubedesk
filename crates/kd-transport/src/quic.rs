//! QUIC endpoints with pinned Ed25519 identities and native streams/datagrams.

use std::{net::SocketAddr, sync::Arc, time::Duration};

use async_trait::async_trait;
use bytes::Bytes;
use quinn::crypto::rustls::{QuicClientConfig, QuicServerConfig};
use rustls::{
    DigitallySignedStruct, SignatureScheme,
    client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier},
    pki_types::{CertificateDer, PrivatePkcs8KeyDer, ServerName, UnixTime},
    server::danger::{ClientCertVerified, ClientCertVerifier},
};
use tokio::sync::watch;
use x509_parser::{oid_registry::OID_SIG_ED25519, prelude::*};
use zeroize::Zeroizing;

use crate::{
    BoxRecvStream, BoxSendStream, Connector, Error, Link, LinkMetrics, Listener, MAX_DATAGRAM_SIZE,
    QuicPathStats, Result, Target, TransportKind,
};

const ALPN: &[u8] = b"kubedesk/1";

mod recovery;

/// QUIC liveness settings. A zero keep-alive interval disables keep-alives.
#[derive(Clone, Debug)]
pub struct QuicOptions {
    pub keep_alive_interval: Duration,
    pub idle_timeout: Duration,
}

impl Default for QuicOptions {
    fn default() -> Self {
        Self {
            keep_alive_interval: Duration::from_secs(5),
            idle_timeout: Duration::from_secs(30),
        }
    }
}

struct Identity {
    certificate: CertificateDer<'static>,
    private_key: PrivatePkcs8KeyDer<'static>,
    public_key: [u8; 32],
}

impl Identity {
    fn from_seed(seed: [u8; 32]) -> Result<Self> {
        // RFC 8410 PKCS#8 version 1: the nested OCTET STRING contains the seed.
        let mut der = Zeroizing::new(vec![
            0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22,
            0x04, 0x20,
        ]);
        let seed = Zeroizing::new(seed);
        der.extend_from_slice(seed.as_ref());
        let private_key = PrivatePkcs8KeyDer::from(der.to_vec());
        let key = rcgen::KeyPair::from_pkcs8_der_and_sign_algo(&private_key, &rcgen::PKCS_ED25519)
            .map_err(tls_error)?;
        let public_key = key
            .public_key_raw()
            .try_into()
            .map_err(|_| Error::Tls("invalid Ed25519 key".into()))?;
        let certificate = rcgen::CertificateParams::new(vec!["example.com".into()])
            .map_err(tls_error)?
            .self_signed(&key)
            .map_err(tls_error)?
            .der()
            .clone();
        Ok(Self {
            certificate,
            private_key,
            public_key,
        })
    }
}

fn tls_error(error: impl std::fmt::Display) -> Error {
    Error::Tls(error.to_string())
}
fn quic_error(error: impl std::fmt::Display) -> Error {
    Error::Quic(error.to_string())
}

fn certificate_key(cert: &CertificateDer<'_>) -> std::result::Result<[u8; 32], rustls::Error> {
    let bad = || rustls::Error::InvalidCertificate(rustls::CertificateError::BadEncoding);
    let (remaining, cert) = X509Certificate::from_der(cert.as_ref()).map_err(|_| bad())?;
    let spki = cert.public_key();
    if !remaining.is_empty()
        || spki.algorithm.algorithm != OID_SIG_ED25519
        || spki.algorithm.parameters.is_some()
        || spki.subject_public_key.unused_bits != 0
    {
        return Err(bad());
    }
    spki.subject_public_key
        .data
        .as_ref()
        .try_into()
        .map_err(|_| bad())
}

#[derive(Debug)]
struct PinnedServer(Option<[u8; 32]>);

#[derive(Debug)]
struct Ed25519Client;

fn verify_signature(
    message: &[u8],
    cert: &CertificateDer<'_>,
    dss: &DigitallySignedStruct,
    tls13: bool,
) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
    if dss.scheme != SignatureScheme::ED25519 {
        return Err(rustls::Error::General(
            "expected Ed25519 handshake signature".into(),
        ));
    }
    let algorithms = rustls::crypto::ring::default_provider().signature_verification_algorithms;
    if tls13 {
        rustls::crypto::verify_tls13_signature(message, cert, dss, &algorithms)
    } else {
        rustls::crypto::verify_tls12_signature(message, cert, dss, &algorithms)
    }
}

impl ServerCertVerifier for PinnedServer {
    fn verify_server_cert(
        &self,
        cert: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _name: &ServerName<'_>,
        _ocsp: &[u8],
        _now: UnixTime,
    ) -> std::result::Result<ServerCertVerified, rustls::Error> {
        let presented = certificate_key(cert)?;
        if self.0.is_some_and(|expected| presented != expected) {
            return Err(rustls::Error::InvalidCertificate(
                rustls::CertificateError::ApplicationVerificationFailure,
            ));
        }
        Ok(ServerCertVerified::assertion())
    }
    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
        verify_signature(message, cert, dss, false)
    }
    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
        verify_signature(message, cert, dss, true)
    }
    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        vec![SignatureScheme::ED25519]
    }
}

impl ClientCertVerifier for Ed25519Client {
    fn root_hint_subjects(&self) -> &[rustls::DistinguishedName] {
        &[]
    }
    fn verify_client_cert(
        &self,
        cert: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _now: UnixTime,
    ) -> std::result::Result<ClientCertVerified, rustls::Error> {
        // Authorization belongs to the caller of accept(); proof of key possession
        // is still mandatory and verified by verify_tls13_signature below.
        certificate_key(cert)?;
        Ok(ClientCertVerified::assertion())
    }
    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
        verify_signature(message, cert, dss, false)
    }
    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
        verify_signature(message, cert, dss, true)
    }
    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        vec![SignatureScheme::ED25519]
    }
}

/// One UDP socket that can connect and accept simultaneously.
///
/// Keep both endpoints alive while racing simultaneous opens. If both connections
/// succeed, both peers can retain the connection initiated by the smaller public
/// key and close the other. Deduplication belongs to the connection orchestrator.
#[derive(Clone)]
pub struct QuicEndpoint {
    endpoint: watch::Receiver<EndpointState>,
    local_addr: SocketAddr,
    identity: Arc<Identity>,
    transport: Arc<quinn::TransportConfig>,
}

struct EndpointState {
    endpoint: quinn::Endpoint,
    generation: u64,
}

impl QuicEndpoint {
    /// Binds a UDP socket and derives its self-signed identity from a 32-byte seed.
    /// IPv6 sockets are dual-stack; an unavailable IPv6 wildcard falls back to IPv4.
    pub fn bind(addr: SocketAddr, seed: [u8; 32], options: QuicOptions) -> Result<Self> {
        let (identity, transport, server) = Self::configuration(seed, options)?;
        let socket = crate::udp::bind_socket(addr)?;
        let local_addr = socket.local_addr()?;
        let runtime = quinn::default_runtime()
            .ok_or_else(|| std::io::Error::other("no async runtime found"))?;
        let endpoint = quinn::Endpoint::new(
            quinn::EndpointConfig::default(),
            Some(server),
            socket,
            runtime,
        )?;
        let endpoint = watch::channel(EndpointState {
            endpoint,
            generation: 0,
        })
        .1;
        Ok(Self {
            endpoint,
            local_addr,
            identity,
            transport,
        })
    }

    /// Binds on the current Tokio runtime and replaces a failed endpoint in place.
    /// All clones keep the same identity and local UDP address after a replacement.
    pub fn bind_recovering(addr: SocketAddr, seed: [u8; 32], options: QuicOptions) -> Result<Self> {
        let (identity, transport, server) = Self::configuration(seed, options)?;
        let (endpoint, local_addr) = recovery::start(addr, server)?;
        Ok(Self {
            endpoint,
            local_addr,
            identity,
            transport,
        })
    }

    fn configuration(
        seed: [u8; 32],
        options: QuicOptions,
    ) -> Result<(
        Arc<Identity>,
        Arc<quinn::TransportConfig>,
        quinn::ServerConfig,
    )> {
        let identity = Arc::new(Identity::from_seed(seed)?);
        if options.idle_timeout.is_zero() {
            return Err(Error::Tls("idle timeout must be positive".into()));
        }
        let mut transport = quinn::TransportConfig::default();
        let mut discovery = quinn::MtuDiscoveryConfig::default();
        discovery.upper_bound(1452);
        transport
            .initial_mtu(1200)
            .min_mtu(1200)
            .mtu_discovery_config(Some(discovery));
        transport.keep_alive_interval(
            (!options.keep_alive_interval.is_zero()).then_some(options.keep_alive_interval),
        );
        transport.max_idle_timeout(Some(options.idle_timeout.try_into().map_err(quic_error)?));
        transport.stream_receive_window((crate::framed::STREAM_WINDOW as u32).into());
        transport.receive_window((4 * 1024 * 1024u32).into());
        transport.send_window(1024 * 1024);
        transport
            .max_concurrent_bidi_streams(128u32.into())
            .max_concurrent_uni_streams(0u32.into());
        let transport = Arc::new(transport);
        let mut tls = rustls::ServerConfig::builder_with_provider(Arc::new(
            rustls::crypto::ring::default_provider(),
        ))
        .with_protocol_versions(&[&rustls::version::TLS13])
        .map_err(tls_error)?
        .with_client_cert_verifier(Arc::new(Ed25519Client))
        .with_single_cert(
            vec![identity.certificate.clone()],
            identity.private_key.clone_key().into(),
        )
        .map_err(tls_error)?;
        tls.alpn_protocols = vec![ALPN.to_vec()];
        let mut server = quinn::ServerConfig::with_crypto(Arc::new(
            QuicServerConfig::try_from(tls).map_err(tls_error)?,
        ));
        server.transport_config(transport.clone());
        Ok((identity, transport, server))
    }

    /// Returns the bound UDP address.
    pub fn local_addr(&self) -> Result<SocketAddr> {
        Ok(self.local_addr)
    }
    /// Returns this endpoint's Ed25519 public identity.
    pub fn public_key(&self) -> [u8; 32] {
        self.identity.public_key
    }

    /// A value that changes whenever a replacement endpoint becomes available.
    pub fn recovery_generation(&self) -> u64 {
        self.endpoint.borrow().generation
    }

    /// Waits until a replacement is ready, or returns `None` if recovery has stopped.
    pub async fn wait_for_recovery(&self, generation: u64) -> Option<u64> {
        let mut endpoint = self.endpoint.clone();
        endpoint
            .wait_for(|state| state.generation != generation)
            .await
            .ok()
            .map(|state| state.generation)
    }

    fn client_config(&self, expected_key: Option<[u8; 32]>) -> Result<quinn::ClientConfig> {
        let mut tls = rustls::ClientConfig::builder_with_provider(Arc::new(
            rustls::crypto::ring::default_provider(),
        ))
        .with_protocol_versions(&[&rustls::version::TLS13])
        .map_err(tls_error)?
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(PinnedServer(expected_key)))
        .with_client_auth_cert(
            vec![self.identity.certificate.clone()],
            self.identity.private_key.clone_key().into(),
        )
        .map_err(tls_error)?;
        tls.alpn_protocols = vec![ALPN.to_vec()];
        let mut config = quinn::ClientConfig::new(Arc::new(
            QuicClientConfig::try_from(tls).map_err(tls_error)?,
        ));
        config.transport_config(self.transport.clone());
        Ok(config)
    }

    /// Connects from the same socket used by [`Self::accept`], pinning the peer key.
    pub async fn connect(&self, addr: SocketAddr, expected_key: [u8; 32]) -> Result<QuicLink> {
        self.connect_with_key(addr, Some(expected_key)).await
    }

    /// Connects to a proven key holder without a preconfigured identity.
    /// The caller must authenticate and apply TOFU to `peer_public_key()` before use.
    pub async fn connect_unpinned(&self, addr: SocketAddr) -> Result<QuicLink> {
        self.connect_with_key(addr, None).await
    }

    async fn connect_with_key(
        &self,
        addr: SocketAddr,
        expected_key: Option<[u8; 32]>,
    ) -> Result<QuicLink> {
        let shared = self.clone();
        let mut task = tokio::task::JoinSet::new();
        task.spawn(async move {
            let client = shared.client_config(expected_key)?;
            let endpoint = shared.endpoint.borrow().endpoint.clone();
            tracing::debug!(local_addr = %shared.local_addr, peer_addr = %addr, "dialing QUIC peer");
            let connection = endpoint
                .connect_with(client, addr, "example.com")
                .map_err(quic_error)?
                .await
                .map_err(quic_error)?;
            QuicLink::new(connection, endpoint)
        });
        task.join_next()
            .await
            .expect("one QUIC connection task")
            .map_err(quic_error)?
    }

    /// Accepts an authenticated key holder. The caller must authorize its public key.
    pub async fn accept(&self) -> Result<QuicLink> {
        let mut current = self.endpoint.clone();
        loop {
            let endpoint = current.borrow_and_update().endpoint.clone();
            if let Some(incoming) = endpoint.accept().await {
                return QuicLink::new(incoming.await.map_err(quic_error)?, endpoint);
            }
            current
                .changed()
                .await
                .map_err(|_| Error::Closed("endpoint closed".into()))?;
        }
    }
}

#[async_trait]
impl Connector for QuicEndpoint {
    fn kind(&self) -> TransportKind {
        TransportKind::Quic
    }
    async fn connect(&self, target: &Target) -> Result<Box<dyn Link>> {
        let Target::Quic { addr, expected_key } = target else {
            return Err(Error::UnsupportedTarget);
        };
        Ok(Box::new(self.connect(*addr, *expected_key).await?))
    }
}

#[async_trait]
impl Listener for QuicEndpoint {
    async fn accept(&self) -> Result<Box<dyn Link>> {
        Ok(Box::new(self.accept().await?))
    }
}

/// A native QUIC link with the peer's proven Ed25519 identity.
pub struct QuicLink {
    connection: quinn::Connection,
    endpoint: quinn::Endpoint,
    peer_key: [u8; 32],
}

impl QuicLink {
    fn new(connection: quinn::Connection, endpoint: quinn::Endpoint) -> Result<Self> {
        let identity = connection
            .peer_identity()
            .ok_or_else(|| Error::Tls("peer certificate missing".into()))?
            .downcast::<Vec<CertificateDer<'static>>>()
            .map_err(|_| Error::Tls("unexpected peer identity".into()))?;
        let certificate = identity
            .first()
            .ok_or_else(|| Error::Tls("peer certificate missing".into()))?;
        let peer_key = certificate_key(certificate).map_err(tls_error)?;
        Ok(Self {
            connection,
            endpoint,
            peer_key,
        })
    }

    /// The authenticated key holder. Accepted peers still need application authorization.
    pub fn peer_public_key(&self) -> [u8; 32] {
        self.peer_key
    }
}

impl Drop for QuicLink {
    fn drop(&mut self) {
        self.close("link dropped");
    }
}

#[async_trait]
impl Link for QuicLink {
    async fn open_stream(&self) -> Result<(BoxSendStream, BoxRecvStream)> {
        let (send, recv) = self.connection.open_bi().await.map_err(quic_error)?;
        Ok((Box::new(send), Box::new(recv)))
    }
    async fn accept_stream(&self) -> Result<(BoxSendStream, BoxRecvStream)> {
        let (send, recv) = self.connection.accept_bi().await.map_err(quic_error)?;
        Ok((Box::new(send), Box::new(recv)))
    }
    fn max_datagram_size(&self) -> Option<usize> {
        self.connection
            .max_datagram_size()
            .map(|size| size.min(MAX_DATAGRAM_SIZE))
    }
    async fn send_datagram(&self, data: Bytes) -> Result<()> {
        if let Some(reason) = self.connection.close_reason() {
            return Err(quic_error(reason));
        }
        let max = self
            .max_datagram_size()
            .ok_or(Error::DatagramsUnavailable)?;
        if data.len() > max {
            return Err(Error::DatagramTooLarge {
                size: data.len(),
                max,
            });
        }
        self.connection.send_datagram(data).map_err(quic_error)
    }
    async fn recv_datagram(&self) -> Result<Bytes> {
        self.connection.read_datagram().await.map_err(quic_error)
    }
    fn metrics(&self) -> LinkMetrics {
        let stats = self.connection.stats().path;
        LinkMetrics {
            rtt: Some(stats.rtt),
            loss_rate: Some(if stats.sent_packets == 0 {
                0.0
            } else {
                (stats.lost_packets as f64 / stats.sent_packets as f64).min(1.0)
            }),
            // cwnd / RTT is a sending allowance, not a path capacity estimate.
            // With sparse traffic the window need not grow to fill the path.
            estimated_bandwidth: None,
            local_addr: self.endpoint.local_addr().ok(),
            peer_addr: Some(self.connection.remote_address()),
            kind: TransportKind::Quic,
        }
    }
    fn quic_path_stats(&self) -> Option<QuicPathStats> {
        let path = self.connection.stats().path;
        Some(QuicPathStats {
            rtt: path.rtt,
            min_rtt: path.min_rtt,
            cwnd: path.cwnd,
            lost_packets: path.lost_packets,
            congestion_events: path.congestion_events,
            mtu: path.current_mtu,
        })
    }
    fn close(&self, reason: &str) {
        let reason = reason.as_bytes();
        self.connection
            .close(0u32.into(), &reason[..reason.len().min(1024)]);
    }
    async fn closed(&self) {
        let _ = self.connection.closed().await;
    }
}

#[cfg(test)]
mod tests {
    use std::io::Cursor;

    use rustls::sign::CertifiedKey;

    use super::*;

    #[derive(Debug)]
    struct FixedIdentity(Arc<CertifiedKey>);

    impl rustls::server::ResolvesServerCert for FixedIdentity {
        fn resolve(&self, _: rustls::server::ClientHello<'_>) -> Option<Arc<CertifiedKey>> {
            Some(self.0.clone())
        }
    }

    impl rustls::client::ResolvesClientCert for FixedIdentity {
        fn resolve(&self, _: &[&[u8]], _: &[SignatureScheme]) -> Option<Arc<CertifiedKey>> {
            Some(self.0.clone())
        }
        fn has_certs(&self) -> bool {
            true
        }
    }

    fn certified(identity: &Identity, signer: &Identity) -> Arc<CertifiedKey> {
        let signing =
            rustls::crypto::ring::sign::any_supported_type(&signer.private_key.clone_key().into())
                .unwrap();
        Arc::new(CertifiedKey::new(
            vec![identity.certificate.clone()],
            signing,
        ))
    }

    fn handshake(bad_server: bool, bad_client: bool) -> std::result::Result<(), rustls::Error> {
        let server = Identity::from_seed([31; 32]).unwrap();
        let client = Identity::from_seed([32; 32]).unwrap();
        let wrong = Identity::from_seed([33; 32]).unwrap();
        let server_config = rustls::ServerConfig::builder_with_provider(Arc::new(
            rustls::crypto::ring::default_provider(),
        ))
        .with_protocol_versions(&[&rustls::version::TLS13])
        .unwrap()
        .with_client_cert_verifier(Arc::new(Ed25519Client))
        .with_cert_resolver(Arc::new(FixedIdentity(certified(
            &server,
            if bad_server { &wrong } else { &server },
        ))));
        let client_config = rustls::ClientConfig::builder_with_provider(Arc::new(
            rustls::crypto::ring::default_provider(),
        ))
        .with_protocol_versions(&[&rustls::version::TLS13])
        .unwrap()
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(PinnedServer(Some(server.public_key))))
        .with_client_cert_resolver(Arc::new(FixedIdentity(certified(
            &client,
            if bad_client { &wrong } else { &client },
        ))));
        let mut client = rustls::ClientConnection::new(
            Arc::new(client_config),
            ServerName::try_from("example.com").unwrap(),
        )?;
        let mut server = rustls::ServerConnection::new(Arc::new(server_config))?;
        for _ in 0..8 {
            let mut wire = Vec::new();
            client.write_tls(&mut wire).unwrap();
            if !wire.is_empty() {
                server.read_tls(&mut Cursor::new(wire)).unwrap();
                server.process_new_packets()?;
            }
            let mut wire = Vec::new();
            server.write_tls(&mut wire).unwrap();
            if !wire.is_empty() {
                client.read_tls(&mut Cursor::new(wire)).unwrap();
                client.process_new_packets()?;
            }
            if !client.is_handshaking() && !server.is_handshaking() {
                return Ok(());
            }
        }
        panic!("TLS handshake did not terminate");
    }

    #[test]
    fn authentic_handshake_signatures_are_required_in_both_directions() {
        handshake(false, false).unwrap();
        for (server, client) in [(true, false), (false, true)] {
            assert!(matches!(
                handshake(server, client),
                Err(rustls::Error::InvalidCertificate(
                    rustls::CertificateError::BadSignature
                ))
            ));
        }
    }

    #[test]
    fn identity_matches_a_standard_ed25519_seed_vector() {
        let seed = [
            0x9d, 0x61, 0xb1, 0x9d, 0xef, 0xfd, 0x5a, 0x60, 0xba, 0x84, 0x4a, 0xf4, 0x92, 0xec,
            0x2c, 0xc4, 0x44, 0x49, 0xc5, 0x69, 0x7b, 0x32, 0x69, 0x19, 0x70, 0x3b, 0xac, 0x03,
            0x1c, 0xae, 0x7f, 0x60,
        ];
        let identity = Identity::from_seed(seed).unwrap();
        assert_eq!(
            identity.public_key,
            [
                0xd7, 0x5a, 0x98, 0x01, 0x82, 0xb1, 0x0a, 0xb7, 0xd5, 0x4b, 0xfe, 0xd3, 0xc9, 0x64,
                0x07, 0x3a, 0x0e, 0xe1, 0x72, 0xf3, 0xda, 0xa6, 0x23, 0x25, 0xaf, 0x02, 0x1a, 0x68,
                0xf7, 0x07, 0x51, 0x1a
            ]
        );
        assert_eq!(
            certificate_key(&identity.certificate).unwrap(),
            identity.public_key
        );
    }

    #[test]
    fn malformed_and_non_ed25519_certificates_are_rejected() {
        assert!(certificate_key(&CertificateDer::from(vec![0; 32])).is_err());
        let ecdsa = rcgen::generate_simple_self_signed(vec!["example.com".into()]).unwrap();
        assert!(certificate_key(ecdsa.cert.der()).is_err());
        let identity = Identity::from_seed([34; 32]).unwrap();
        let mut trailing = identity.certificate.to_vec();
        trailing.push(0);
        assert!(certificate_key(&CertificateDer::from(trailing)).is_err());
    }
}
