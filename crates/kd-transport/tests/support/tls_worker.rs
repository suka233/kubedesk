use std::{future::Future, net::SocketAddr, sync::Arc, time::Duration};

use rustls::{
    DigitallySignedStruct, SignatureScheme,
    client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier},
    pki_types::{CertificateDer, ServerName, UnixTime},
};

#[derive(Debug)]
struct Probe {
    observed: std::sync::mpsc::Sender<std::thread::ThreadId>,
    verifier: rustls_platform_verifier::Verifier,
}

impl ServerCertVerifier for Probe {
    fn verify_server_cert(
        &self,
        certificate: &CertificateDer<'_>,
        intermediates: &[CertificateDer<'_>],
        name: &ServerName<'_>,
        ocsp: &[u8],
        now: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        self.observed.send(std::thread::current().id()).unwrap();
        self.verifier
            .verify_server_cert(certificate, intermediates, name, ocsp, now)
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        certificate: &CertificateDer<'_>,
        signature: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        self.verifier
            .verify_tls12_signature(message, certificate, signature)
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        certificate: &CertificateDer<'_>,
        signature: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        self.verifier
            .verify_tls13_signature(message, certificate, signature)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.verifier.supported_verify_schemes()
    }
}

// Exercise a real TLS handshake from a LocalSet ticked exactly like a native
// platform executor: block_on itself does not move the future to a worker.
pub fn assert_verification_on_worker<F, Fut>(request: F)
where
    F: FnOnce(SocketAddr, rustls::ClientConfig) -> Fut,
    Fut: Future<Output = ()> + 'static,
{
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(1)
        .enable_all()
        .build()
        .unwrap();
    let local = tokio::task::LocalSet::new();
    let poll_thread = std::thread::current().id();
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let identity = rcgen::generate_simple_self_signed(vec!["127.0.0.1".into()]).unwrap();
    let server = rustls::ServerConfig::builder_with_provider(provider.clone())
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_no_client_auth()
        .with_single_cert(
            vec![identity.cert.der().clone()],
            rustls::pki_types::PrivatePkcs8KeyDer::from(identity.signing_key.serialize_der())
                .into(),
        )
        .unwrap();
    let listener = runtime
        .block_on(tokio::net::TcpListener::bind("127.0.0.1:0"))
        .unwrap();
    let address = listener.local_addr().unwrap();
    let server = runtime.spawn(async move {
        let (stream, _) = listener.accept().await.unwrap();
        assert!(
            tokio_rustls::TlsAcceptor::from(Arc::new(server))
                .accept(stream)
                .await
                .is_err()
        );
    });
    let (observed, threads) = std::sync::mpsc::channel();
    let client = rustls::ClientConfig::builder_with_provider(provider.clone())
        .with_safe_default_protocol_versions()
        .unwrap()
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(Probe {
            observed,
            verifier: rustls_platform_verifier::Verifier::new(provider).unwrap(),
        }))
        .with_no_client_auth();
    let request = local.spawn_local(request(address, client));
    let deadline = std::time::Instant::now() + Duration::from_secs(10);
    while !request.is_finished() {
        assert!(
            std::time::Instant::now() < deadline,
            "TLS request timed out"
        );
        local.block_on(&runtime, async { tokio::task::yield_now().await });
        std::thread::sleep(Duration::from_millis(1));
    }
    runtime.block_on(request).unwrap();
    runtime.block_on(server).unwrap();
    let verification_thread = threads.try_recv().expect("certificate verifier was called");
    assert_ne!(
        verification_thread, poll_thread,
        "TLS verification ran on the polling thread"
    );
}
