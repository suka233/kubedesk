use std::{fs, io, io::Write as _, net::IpAddr, path::Path, sync::Arc};

use anyhow::{Context, Result};
use base64::{Engine, prelude::BASE64_STANDARD};
use kd_crypto::DeviceIdentity;
use rcgen::{
    CertificateParams, ExtendedKeyUsagePurpose, KeyPair, KeyUsagePurpose, PKCS_ECDSA_P256_SHA256,
};
use ring::{digest, signature};
use rustls::{
    ServerConfig,
    pki_types::{CertificateDer, PrivateKeyDer, pem::PemObject},
};
use serde::Serialize;
use tempfile::NamedTempFile;
use time::OffsetDateTime;
use x509_parser::{certificate::X509Certificate, extensions::GeneralName, parse_x509_certificate};
use zeroize::Zeroizing;

use crate::Config;

pub(super) mod acme;

pub(super) enum HttpTls {
    Plain,
    Static(Arc<ServerConfig>),
    Acme(Box<acme::CertificateState>),
}

#[derive(Clone, Serialize)]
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

/// Prepares the listener and, for a persistent self-signed leaf, its discovery binding.
pub(super) fn prepare(
    config: &Config,
    identity: &DeviceIdentity,
) -> Result<(HttpTls, Option<TlsBinding>)> {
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
        let (certs, key) = self_signed(&path, host)?;
        let leaf = certs
            .first()
            .context("missing self-signed TLS certificate")?;
        let (_, leaf) = parse_x509_certificate(leaf)
            .map_err(|error| anyhow::anyhow!("invalid self-signed TLS certificate: {error}"))?;
        if !matches_san(&leaf, host)? {
            tracing::warn!(%host, path = %path.display(), "self-signed TLS certificate SAN does not match the public URL host; reusing certificate");
        }
        let binding = TlsBinding::new(&leaf, identity);
        return Ok((HttpTls::Static(server_config(certs, key)?), Some(binding)));
    }
    if let (Some(cert), Some(key)) = (&config.tls_cert, &config.tls_key) {
        let certs =
            CertificateDer::pem_file_iter(cert)?.collect::<std::result::Result<Vec<_>, _>>()?;
        let key = PrivateKeyDer::from_pem_file(key)?;
        return Ok((HttpTls::Static(server_config(certs, key)?), None));
    }
    Ok((HttpTls::Plain, None))
}

fn server_config(
    certs: Vec<CertificateDer<'static>>,
    key: PrivateKeyDer<'static>,
) -> Result<Arc<ServerConfig>> {
    Ok(Arc::new(
        ServerConfig::builder_with_provider(Arc::new(rustls::crypto::ring::default_provider()))
            .with_safe_default_protocol_versions()?
            .with_no_client_auth()
            .with_single_cert(certs, key)?,
    ))
}

fn self_signed(
    path: &Path,
    host: &str,
) -> Result<(Vec<CertificateDer<'static>>, PrivateKeyDer<'static>)> {
    let pem = match fs::read(path) {
        Ok(pem) => Zeroizing::new(pem),
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            let mut params = CertificateParams::new(vec![host.to_owned()])?;
            let now = OffsetDateTime::now_utc();
            params.not_before = now;
            params.not_after = now
                .replace_year(now.year() + 10)
                .or_else(|_| now.replace_day(28)?.replace_year(now.year() + 10))?;
            params.key_usages = vec![KeyUsagePurpose::DigitalSignature];
            params.extended_key_usages = vec![ExtendedKeyUsagePurpose::ServerAuth];
            let key = KeyPair::generate_for(&PKCS_ECDSA_P256_SHA256)?;
            let cert = params.self_signed(&key)?;
            let mut pem = Zeroizing::new(cert.pem().into_bytes());
            pem.extend_from_slice(Zeroizing::new(key.serialize_pem()).as_bytes());
            let file = write_private_file(path, &pem)?;
            match file.persist_noclobber(path) {
                Ok(_) => pem,
                Err(error) if error.error.kind() == io::ErrorKind::AlreadyExists => Zeroizing::new(
                    fs::read(path)
                        .context("read concurrently created self-signed TLS certificate")?,
                ),
                Err(error) => return Err(error).context("save self-signed TLS certificate"),
            }
        }
        Err(error) => return Err(error).context("read self-signed TLS certificate"),
    };
    let certs = CertificateDer::pem_slice_iter(&pem).collect::<std::result::Result<Vec<_>, _>>()?;
    let key = PrivateKeyDer::from_pem_slice(&pem)?;
    Ok((certs, key))
}

fn matches_san(leaf: &X509Certificate<'_>, host: &str) -> Result<bool> {
    let ip = host.parse::<IpAddr>();
    let san = leaf
        .subject_alternative_name()
        .context("parse TLS certificate SAN")?;
    Ok(san.is_some_and(|san| {
        san.value.general_names.iter().any(|name| match name {
            GeneralName::DNSName(dns) => ip.is_err() && dns.eq_ignore_ascii_case(host),
            GeneralName::IPAddress(bytes) => match ip {
                Ok(IpAddr::V4(ip)) => *bytes == ip.octets(),
                Ok(IpAddr::V6(ip)) => *bytes == ip.octets(),
                Err(_) => false,
            },
            _ => false,
        })
    }))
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
    use std::sync::Mutex;

    #[test]
    fn self_signed_certificates_cover_dns_and_ip_sans() {
        for host in ["example.com", "127.0.0.1", "::1"] {
            let dir = tempfile::tempdir().unwrap();
            let path = dir.path().join("tls-self-signed.pem");
            let (certs, _) = self_signed(&path, host).unwrap();
            let (_, leaf) = parse_x509_certificate(&certs[0]).unwrap();
            assert!(matches_san(&leaf, host).unwrap());
            assert!(!matches_san(&leaf, "other.example.com").unwrap());
            let curve = leaf
                .public_key()
                .algorithm
                .parameters
                .as_ref()
                .unwrap()
                .as_oid()
                .unwrap();
            assert_eq!(curve.to_id_string(), "1.2.840.10045.3.1.7");
            let from = leaf.validity().not_before.to_datetime();
            let to = leaf.validity().not_after.to_datetime();
            let expected = from
                .replace_year(from.year() + 10)
                .or_else(|_| from.replace_day(28)?.replace_year(from.year() + 10))
                .unwrap();
            assert_eq!(to, expected);
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt as _;
                assert_eq!(
                    fs::metadata(&path).unwrap().permissions().mode() & 0o777,
                    0o600
                );
            }
        }
    }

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
