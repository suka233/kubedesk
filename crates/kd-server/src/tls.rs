use std::{io, io::Write as _, path::Path, sync::Arc};

use anyhow::{Context, Result};
use base64::{Engine, prelude::BASE64_STANDARD};
use kd_crypto::DeviceIdentity;
use ring::{digest, signature};
use rustls::{
    ConfigBuilder, ServerConfig,
    pki_types::{CertificateDer, PrivateKeyDer, pem::PemObject},
    server::{NoServerSessionStorage, WantsServerCert},
};
use serde::Serialize;
use tempfile::NamedTempFile;
use x509_parser::certificate::X509Certificate;

use crate::Config;

pub(super) mod acme;
pub(super) mod self_signed;

pub(super) enum HttpTls {
    Plain,
    Rustls(Arc<ServerConfig>),
    Acme(Box<acme::CertificateState>),
}

#[derive(Clone, Debug, Serialize)]
pub(super) struct TlsBinding {
    spki_sha256: String,
    signature: String,
}

impl TlsBinding {
    fn new(leaf: &X509Certificate<'_>, identity: &DeviceIdentity) -> Self {
        let spki = digest::digest(&digest::SHA256, leaf.public_key().raw);
        let mut message = b"kubedesk-tls-binding-v1\0".to_vec();
        message.extend_from_slice(spki.as_ref());
        let key = signature::Ed25519KeyPair::from_seed_unchecked(identity.to_seed().as_ref())
            .expect("valid server identity seed");
        Self {
            spki_sha256: BASE64_STANDARD.encode(spki.as_ref()),
            signature: BASE64_STANDARD.encode(key.sign(&message).as_ref()),
        }
    }
}

/// Prepares the listener and, in self-signed mode, its renewable certificate.
pub(super) fn prepare(
    config: &Config,
    identity: &DeviceIdentity,
) -> Result<(HttpTls, Option<Arc<self_signed::SelfSigned>>)> {
    if let Some(domain) = &config.acme_domain {
        let email = config
            .acme_email
            .as_deref()
            .context("ACME requires --acme-email")?;
        let acme = acme::state(
            &config.data_dir,
            domain,
            email,
            config.acme_directory.as_deref(),
        )?;
        return Ok((HttpTls::Acme(Box::new(acme)), None));
    }
    if config.tls_self_signed {
        let uri: axum::http::Uri = config.public_url.parse()?;
        let host = uri
            .host()
            .context("public URL host")?
            .trim_matches(['[', ']']);
        rustls::pki_types::ServerName::try_from(host).context("invalid public URL host for TLS")?;
        let path = config.data_dir.join("tls-self-signed.pem");
        let certificate = Arc::new(self_signed::SelfSigned::load(
            path,
            host.to_owned(),
            identity,
        )?);
        let mut tls = server_config_builder()?.with_cert_resolver(certificate.clone());
        // Every new connection must see the current certificate even after renewal.
        tls.session_storage = Arc::new(NoServerSessionStorage {});
        tls.send_tls13_tickets = 0;
        return Ok((HttpTls::Rustls(Arc::new(tls)), Some(certificate)));
    }
    if let (Some(cert), Some(key)) = (&config.tls_cert, &config.tls_key) {
        let certs =
            CertificateDer::pem_file_iter(cert)?.collect::<std::result::Result<Vec<_>, _>>()?;
        let key = PrivateKeyDer::from_pem_file(key)?;
        let tls = server_config_builder()?.with_single_cert(certs, key)?;
        return Ok((HttpTls::Rustls(Arc::new(tls)), None));
    }
    Ok((HttpTls::Plain, None))
}

fn server_config_builder() -> Result<ConfigBuilder<ServerConfig, WantsServerCert>> {
    Ok(
        ServerConfig::builder_with_provider(Arc::new(rustls::crypto::ring::default_provider()))
            .with_safe_default_protocol_versions()?
            .with_no_client_auth(),
    )
}

fn write_private_file(path: &Path, bytes: &[u8]) -> io::Result<NamedTempFile> {
    let mut file = NamedTempFile::new_in(path.parent().expect("data file has a parent directory"))?;
    file.write_all(bytes)?;
    file.as_file().sync_all()?;
    Ok(file)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{fs, sync::Mutex};

    #[test]
    fn self_signed_tls_warns_when_the_host_changes_and_reuses_the_certificate() {
        struct Log(Arc<Mutex<Vec<u8>>>);

        impl io::Write for Log {
            fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
                self.0.lock().unwrap().write(bytes)
            }
            fn flush(&mut self) -> io::Result<()> {
                Ok(())
            }
        }

        let buffer = Arc::new(Mutex::new(Vec::new()));
        let output = buffer.clone();
        let subscriber = tracing_subscriber::fmt()
            .with_ansi(false)
            .with_max_level(tracing::Level::WARN)
            .with_writer(move || Log(output.clone()))
            .finish();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("tls-self-signed.pem");
        let identity = DeviceIdentity::generate().unwrap();
        let mut config = Config {
            data_dir: dir.path().into(),
            public_url: "https://example.com".into(),
            tls_self_signed: true,
            ..Config::default()
        };
        tracing::subscriber::with_default(subscriber, || {
            prepare(&config, &identity).unwrap();
            let initial = fs::read(&path).unwrap();
            config.public_url = "https://EXAMPLE.COM".into();
            prepare(&config, &identity).unwrap();
            assert!(buffer.lock().unwrap().is_empty());
            config.public_url = "https://other.example.com".into();
            prepare(&config, &identity).unwrap();
            assert_eq!(fs::read(&path).unwrap(), initial);
        });
        let log = String::from_utf8(buffer.lock().unwrap().clone()).unwrap();
        assert_eq!(log.lines().count(), 1, "{log}");
        assert!(
            log.contains("WARN")
                && log.contains("SAN does not match")
                && log.contains("other.example.com"),
            "{log}"
        );
    }
}
