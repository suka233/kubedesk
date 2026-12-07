use std::sync::atomic::{AtomicUsize, Ordering};

use rcgen::{Certificate, CertificateParams, KeyPair};
use ring::signature::{Ed25519KeyPair, KeyPair as _};
use rustls::{ServerConfig, pki_types::PrivatePkcs8KeyDer};
use serde_json::{Value, json};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    net::TcpListener,
    task::JoinHandle,
};
use tokio_rustls::TlsAcceptor;

use super::*;

struct HttpsServer {
    address: String,
    handshakes: Arc<AtomicUsize>,
    task: JoinHandle<()>,
}

impl HttpsServer {
    async fn start(cert: &Certificate, key: &KeyPair, document: &Value) -> Self {
        let config =
            ServerConfig::builder_with_provider(Arc::new(rustls::crypto::ring::default_provider()))
                .with_safe_default_protocol_versions()
                .unwrap()
                .with_no_client_auth()
                .with_single_cert(
                    vec![cert.der().clone()],
                    PrivatePkcs8KeyDer::from(key.serialize_der()).into(),
                )
                .unwrap();
        let acceptor = TlsAcceptor::from(Arc::new(config));
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = format!("https://{}", listener.local_addr().unwrap());
        let body = document.to_string();
        let response = format!(
            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
            body.len()
        );
        let handshakes = Arc::new(AtomicUsize::new(0));
        let count = handshakes.clone();
        let task = tokio::spawn(async move {
            loop {
                let (stream, _) = listener.accept().await.unwrap();
                count.fetch_add(1, Ordering::Relaxed);
                let Ok(stream) = acceptor.accept(stream).await else {
                    continue;
                };
                let mut stream = BufReader::new(stream);
                let mut line = String::new();
                while stream.read_line(&mut line).await.unwrap() > 0 && line != "\r\n" {
                    line.clear();
                }
                stream.write_all(response.as_bytes()).await.unwrap();
                stream.shutdown().await.unwrap();
            }
        });
        Self {
            address,
            handshakes,
            task,
        }
    }
}

impl Drop for HttpsServer {
    fn drop(&mut self) {
        self.task.abort();
    }
}

fn binding(spki: &[u8], identity: &Ed25519KeyPair) -> Value {
    let message = [b"kubedesk-tls-binding-v1\0".as_slice(), spki].concat();
    json!({
        "spki_sha256": BASE64_STANDARD.encode(spki),
        "signature": BASE64_STANDARD.encode(identity.sign(&message).as_ref()),
    })
}

fn document(identity: &Ed25519KeyPair) -> Value {
    json!({
        "version": kd_proto::PROTOCOL_VERSION,
        "server_key": BASE64_STANDARD.encode(identity.public_key().as_ref()),
        "quic": "example.com:443",
        "ws": "wss://example.com/kd/ws",
        "api": "https://example.com/api",
        "relay": {"quic": "example.com:443", "ws": "wss://example.com/relay"},
    })
}

fn spki_digest(key: &KeyPair) -> ring::digest::Digest {
    use rcgen::PublicKeyData;

    ring::digest::digest(&ring::digest::SHA256, &key.subject_public_key_info())
}

fn leaf_params(name: &str) -> CertificateParams {
    let now = time::OffsetDateTime::now_utc();
    let mut params = CertificateParams::new(vec![name.into()]).unwrap();
    params.extended_key_usages = vec![rcgen::ExtendedKeyUsagePurpose::ServerAuth];
    params.not_before = now - time::Duration::days(1);
    params.not_after = now + time::Duration::days(1);
    params
}

#[tokio::test]
async fn self_signed_discovery_requires_a_binding_for_the_presented_leaf_and_identity() {
    let key = KeyPair::generate().unwrap();
    let cert = leaf_params("example.com").self_signed(&key).unwrap();
    let identity = Ed25519KeyPair::from_seed_unchecked(&[1; 32]).unwrap();
    let other = Ed25519KeyPair::from_seed_unchecked(&[2; 32]).unwrap();
    let digest = spki_digest(&key);
    let valid = binding(digest.as_ref(), &identity);
    let mut tampered = valid.clone();
    let mut signature = BASE64_STANDARD
        .decode(valid["signature"].as_str().unwrap())
        .unwrap();
    signature[0] ^= 1;
    tampered["signature"] = json!(BASE64_STANDARD.encode(signature));

    for (name, invalid) in [
        ("missing", None),
        ("tampered", Some(tampered)),
        ("wrong SPKI", Some(binding(&[0; 32], &identity))),
        (
            "different signing key",
            Some(binding(digest.as_ref(), &other)),
        ),
        ("malformed", Some(json!(true))),
    ] {
        let mut document = document(&identity);
        if let Some(invalid) = invalid {
            document["tls_binding"] = invalid;
        }
        let server = HttpsServer::start(&cert, &key, &document).await;
        let error = discover(&server.address).await.unwrap_err();
        assert!(matches!(error, Error::Certificate(_)), "{name}: {error}");
        assert_eq!(
            server.handshakes.load(Ordering::Relaxed),
            2,
            "{name}: {error}"
        );
    }

    let mut document = document(&identity);
    document["tls_binding"] = valid;
    let server = HttpsServer::start(&cert, &key, &document).await;
    let mut info = discover(&server.address).await.unwrap();
    assert!(info.self_signed_tls());
    assert_eq!(info.bound_tls_spki(), None);
    let old_key =
        PublicIdentity::from_bytes(other.public_key().as_ref().try_into().unwrap()).unwrap();
    let mut pin = ServerPin::Tofu(Some(old_key));
    assert!(matches!(
        pin.verify(&mut info),
        Err(Error::ServerKeyMismatch)
    ));
    assert!(matches!(pin, ServerPin::Tofu(Some(key)) if key == old_key));
    assert!(ServerPin::Tofu(None).verify(&mut info).unwrap().first_use);
    assert_eq!(info.bound_tls_spki().unwrap().as_slice(), digest.as_ref());
}

#[tokio::test]
async fn expired_certificate_can_use_a_valid_binding() {
    let now = time::OffsetDateTime::now_utc();
    let key = KeyPair::generate().unwrap();
    let mut params = leaf_params("127.0.0.1");
    params.not_before = now - time::Duration::days(2);
    params.not_after = now - time::Duration::days(1);
    let cert = params.self_signed(&key).unwrap();
    let identity = Ed25519KeyPair::from_seed_unchecked(&[1; 32]).unwrap();
    let mut document = document(&identity);
    document["tls_binding"] = binding(spki_digest(&key).as_ref(), &identity);
    let server = HttpsServer::start(&cert, &key, &document).await;
    assert!(discover(&server.address).await.unwrap().self_signed_tls());
    assert_eq!(server.handshakes.load(Ordering::Relaxed), 2);
}

#[tokio::test]
async fn original_certificate_error_survives_a_failed_http_fallback() {
    let key = KeyPair::generate().unwrap();
    let cert = leaf_params("127.0.0.1").self_signed(&key).unwrap();
    let identity = Ed25519KeyPair::from_seed_unchecked(&[1; 32]).unwrap();
    let server = HttpsServer::start(&cert, &key, &document(&identity)).await;
    let original = discover(&server.address).await.unwrap_err();
    let bare_address = server.address.strip_prefix("https://").unwrap();
    let error = discover(bare_address).await.unwrap_err();
    assert!(matches!(error, Error::Certificate(_)));
    assert_eq!(error.to_string(), original.to_string());
    assert_eq!(server.handshakes.load(Ordering::Relaxed), 5);
}

#[tokio::test]
async fn tls_protocol_failure_does_not_trigger_a_discovery_retry() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = format!("https://{}", listener.local_addr().unwrap());
    let connections = Arc::new(AtomicUsize::new(0));
    let count = connections.clone();
    let task = tokio::spawn(async move {
        loop {
            let (mut stream, _) = listener.accept().await.unwrap();
            count.fetch_add(1, Ordering::Relaxed);
            stream.read_u8().await.unwrap();
            stream
                .write_all(b"HTTP/1.1 400 Bad Request\r\n\r\n")
                .await
                .unwrap();
            stream.shutdown().await.unwrap();
        }
    });
    let result = discover(&address).await;
    task.abort();
    assert!(matches!(result, Err(Error::Http(_))), "{result:?}");
    assert_eq!(connections.load(Ordering::Relaxed), 1);
}

#[cfg(not(target_os = "android"))]
#[tokio::test]
async fn system_trust_ignores_bindings() {
    let mut ca = CertificateParams::default();
    ca.is_ca = rcgen::IsCa::Ca(rcgen::BasicConstraints::Unconstrained);
    ca.distinguished_name
        .push(rcgen::DnType::CommonName, "Example Test CA");
    let ca = rcgen::CertifiedIssuer::self_signed(ca, KeyPair::generate().unwrap()).unwrap();
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let verifier = rustls_platform_verifier::Verifier::new_with_extra_roots(
        [ca.der().clone()],
        provider.clone(),
    )
    .unwrap();
    let config = rustls::ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .unwrap()
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(verifier))
        .with_no_client_auth();
    let client = discovery_client(config.clone()).unwrap();
    let identity = Ed25519KeyPair::from_seed_unchecked(&[1; 32]).unwrap();
    let key = KeyPair::generate().unwrap();

    let cert = leaf_params("127.0.0.1").signed_by(&key, &ca).unwrap();
    let mut document = document(&identity);
    document["tls_binding"] = json!(true);
    let server = HttpsServer::start(&cert, &key, &document).await;
    let url = discovery_urls(&server.address).unwrap().remove(0);
    let info = fetch_with_certificate_fallback(&client, &config, &url, None)
        .await
        .unwrap();
    assert!(!info.self_signed_tls());
    assert_eq!(server.handshakes.load(Ordering::Relaxed), 1);
}
