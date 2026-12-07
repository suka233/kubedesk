//! TLS verification for HTTPS and secure WebSocket origins.

use std::{error::Error as StdError, io, sync::Arc};

use rustls::{
    CertificateError, ClientConfig, DigitallySignedStruct, SignatureScheme,
    client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier},
    pki_types::{CertificateDer, ServerName, UnixTime},
};
use rustls_platform_verifier::Verifier;
use sha2::{Digest, Sha256};
use x509_parser::certificate::X509Certificate;

/// Uses system trust, also accepting the supplied identity-bound SPKI if present.
/// Use a bound configuration only for the authenticated server's advertised endpoints.
pub fn client_config(bound_spki: Option<[u8; 32]>) -> crate::Result<ClientConfig> {
    build_config(bound_spki.map_or(Verification::Platform, Verification::Bound))
}

/// Uses system trust for the first discovery attempt. Report an invalid leaf
/// lifetime even if the platform reports an untrusted issuer or name first.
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

/// Finds the original rustls certificate verification error in a request failure.
pub fn certificate_error<'a>(mut error: &'a (dyn StdError + 'static)) -> Option<&'a rustls::Error> {
    loop {
        if let Some(error @ rustls::Error::InvalidCertificate(_)) =
            error.downcast_ref::<rustls::Error>()
        {
            return Some(error);
        }
        error = error
            .downcast_ref::<io::Error>()
            .and_then(io::Error::get_ref)
            .map(|error| error as &dyn StdError)
            .or_else(|| error.source())?;
    }
}

/// Classifies trust errors that can be retried with an identity binding.
pub fn is_untrusted_certificate(error: &rustls::Error) -> bool {
    use rustls::Error::InvalidCertificate;

    match error {
        InvalidCertificate(
            CertificateError::UnknownIssuer
            | CertificateError::NotValidForName
            | CertificateError::NotValidForNameContext { .. },
        ) => true,
        // The platform verifier appends the OS code when it has no rustls mapping.
        #[cfg(target_vendor = "apple")]
        InvalidCertificate(CertificateError::Other(error)) => {
            error.0.to_string().ends_with(": -67843") // errSecNotTrusted
        }
        #[cfg(windows)]
        InvalidCertificate(CertificateError::Other(error)) => {
            error.0.to_string().ends_with(" (os error -2146762486)") // CERT_E_CHAINING
        }
        _ => false,
    }
}

#[derive(Debug)]
struct ServerVerifier {
    platform: Verifier,
    verification: Verification,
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
        self.platform
            .verify_server_cert(certificate, intermediates, name, ocsp, now)
            .or_else(|error| {
                match self.verification {
                    Verification::Bound(spki)
                        if spki_sha256(certificate.as_ref()) == Some(spki) =>
                    {
                        return Ok(ServerCertVerified::assertion());
                    }
                    Verification::Discovery if is_untrusted_certificate(&error) => {
                        verify_leaf_lifetime(certificate.as_ref(), now)?;
                    }
                    _ => {}
                }
                Err(error)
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

fn verify_leaf_lifetime(certificate: &[u8], now: UnixTime) -> Result<(), rustls::Error> {
    let leaf = parse_leaf(certificate)?;
    let now = i64::try_from(now.as_secs()).map_err(|_| rustls::Error::FailedToGetCurrentTime)?;
    let validity = leaf.validity();
    if now < validity.not_before.timestamp() {
        Err(CertificateError::NotValidYet.into())
    } else if now > validity.not_after.timestamp() {
        Err(CertificateError::Expired.into())
    } else {
        Ok(())
    }
}

fn parse_leaf(certificate: &[u8]) -> Result<X509Certificate<'_>, CertificateError> {
    match x509_parser::parse_x509_certificate(certificate) {
        Ok(([], leaf)) => Ok(leaf),
        _ => Err(CertificateError::BadEncoding),
    }
}
