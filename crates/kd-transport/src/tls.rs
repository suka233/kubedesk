//! TLS verification for HTTPS and secure WebSocket origins.

use std::{error::Error as StdError, io, sync::Arc};

use rustls::{
    CertificateError, ClientConfig, DigitallySignedStruct, OtherError, SignatureScheme,
    client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier},
    pki_types::{CertificateDer, ServerName, UnixTime},
};
use rustls_platform_verifier::Verifier;
use sha2::{Digest, Sha256};
use x509_parser::certificate::X509Certificate;

#[cfg(target_os = "android")]
static ANDROID_CHAIN_VERIFIER: std::sync::OnceLock<AndroidChainVerifier> =
    std::sync::OnceLock::new();

/// Verifies the server certificate chain with the Android application's trust manager.
#[cfg(target_os = "android")]
pub type AndroidChainVerifier =
    fn(&CertificateDer<'_>, &[CertificateDer<'_>], &str, UnixTime) -> Result<(), rustls::Error>;

/// Installs Android chain verification before the application opens TLS connections.
/// Rustls still verifies the server name and handshake signatures.
#[cfg(target_os = "android")]
pub fn set_android_chain_verifier(verify: AndroidChainVerifier) {
    ANDROID_CHAIN_VERIFIER.get_or_init(|| verify);
}

/// Uses system trust, also accepting the supplied identity-bound SPKI if present.
/// Use a bound configuration only for the authenticated server's advertised endpoints.
pub fn client_config(bound_spki: Option<[u8; 32]>) -> crate::Result<ClientConfig> {
    build_config(bound_spki.map_or(Verification::Platform, Verification::Bound))
}

/// Uses system trust for discovery and marks errors from certificate verification.
pub fn discovery_config() -> crate::Result<ClientConfig> {
    build_config(Verification::Discovery)
}

#[derive(Debug)]
enum Verification {
    Platform,
    Discovery,
    Bound([u8; 32]),
}

fn build_config(verification: Verification) -> crate::Result<ClientConfig> {
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let map_error = |error: rustls::Error| crate::Error::Tls(error.to_string());
    let platform = Verifier::new(provider.clone()).map_err(map_error)?;
    let verifier: Arc<dyn ServerCertVerifier> = match verification {
        #[cfg(not(target_os = "android"))]
        Verification::Platform => Arc::new(platform),
        verification => Arc::new(ServerVerifier {
            platform,
            verification,
        }),
    };
    Ok(ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .map_err(map_error)?
        .dangerous()
        .with_custom_certificate_verifier(verifier)
        .with_no_client_auth())
}

/// SHA-256 of the leaf certificate's DER SubjectPublicKeyInfo.
pub fn spki_sha256(certificate: &[u8]) -> Option<[u8; 32]> {
    let leaf = parse_leaf(certificate).ok()?;
    Some(Sha256::digest(leaf.public_key().raw).into())
}

/// Finds the original certificate verification error from [`discovery_config`].
pub fn certificate_error<'a>(mut error: &'a (dyn StdError + 'static)) -> Option<&'a rustls::Error> {
    loop {
        if let Some(rustls::Error::InvalidCertificate(CertificateError::Other(other))) =
            error.downcast_ref::<rustls::Error>()
            && let Some(DiscoveryCertificateError(original)) =
                other.0.downcast_ref::<DiscoveryCertificateError>()
        {
            return Some(original);
        }
        error = error
            .downcast_ref::<io::Error>()
            .and_then(io::Error::get_ref)
            .map(|error| error as &dyn StdError)
            .or_else(|| error.source())?;
    }
}

#[derive(Debug, thiserror::Error)]
#[error(transparent)]
struct DiscoveryCertificateError(rustls::Error);

#[derive(Debug)]
struct ServerVerifier {
    platform: Verifier,
    verification: Verification,
}

impl ServerVerifier {
    fn verify_platform_certificate(
        &self,
        certificate: &CertificateDer<'_>,
        intermediates: &[CertificateDer<'_>],
        name: &ServerName<'_>,
        ocsp: &[u8],
        now: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        #[cfg(target_os = "android")]
        if let Some(verify) = ANDROID_CHAIN_VERIFIER.get() {
            let started = std::time::Instant::now();
            let hostname = name.to_str();
            let result = verify(
                certificate,
                intermediates,
                hostname.strip_suffix('.').unwrap_or(&hostname),
                now,
            );
            tracing::debug!(
                elapsed_ms = started.elapsed().as_millis() as u64,
                success = result.is_ok(),
                "Android trust manager checked the server chain"
            );
            result?;
            rustls::client::verify_server_name(
                &rustls::server::ParsedCertificate::try_from(certificate)?,
                name,
            )?;
            return Ok(ServerCertVerified::assertion());
        }
        self.platform
            .verify_server_cert(certificate, intermediates, name, ocsp, now)
    }
}

impl ServerCertVerifier for ServerVerifier {
    fn verify_server_cert(
        &self,
        certificate: &CertificateDer<'_>,
        intermediates: &[CertificateDer<'_>],
        name: &ServerName<'_>,
        ocsp: &[u8],
        now: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        self.verify_platform_certificate(certificate, intermediates, name, ocsp, now)
            .or_else(|error| match self.verification {
                Verification::Bound(spki) if spki_sha256(certificate.as_ref()) == Some(spki) => {
                    Ok(ServerCertVerified::assertion())
                }
                Verification::Discovery
                    if !matches!(error, rustls::Error::FailedToGetCurrentTime) =>
                {
                    // Only this hook verifies the certificate itself. Rustls may also use
                    // InvalidCertificate for failures while verifying the handshake signature.
                    let original = DiscoveryCertificateError(error);
                    Err(CertificateError::Other(OtherError(Arc::new(original))).into())
                }
                _ => Err(error),
            })
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        certificate: &CertificateDer<'_>,
        signature: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        self.platform
            .verify_tls12_signature(message, certificate, signature)
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        certificate: &CertificateDer<'_>,
        signature: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        self.platform
            .verify_tls13_signature(message, certificate, signature)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.platform.supported_verify_schemes()
    }
}

fn parse_leaf(certificate: &[u8]) -> Result<X509Certificate<'_>, CertificateError> {
    match x509_parser::parse_x509_certificate(certificate) {
        Ok(([], leaf)) => Ok(leaf),
        _ => Err(CertificateError::BadEncoding),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extracts_the_original_platform_certificate_error() {
        let original = rustls::Error::Other(OtherError(Arc::new(io::Error::other(
            "platform certificate validation failed",
        ))));
        let marked = rustls::Error::InvalidCertificate(CertificateError::Other(OtherError(
            Arc::new(DiscoveryCertificateError(original.clone())),
        )));
        let request = io::Error::new(io::ErrorKind::InvalidData, marked);
        assert_eq!(
            certificate_error(&request).unwrap().to_string(),
            original.to_string()
        );
        assert!(certificate_error(&original).is_none());
        // The handshake-signature verifier can produce this error outside the certificate hook.
        let handshake = rustls::Error::InvalidCertificate(CertificateError::BadSignature);
        assert!(certificate_error(&handshake).is_none());
    }
}
