use std::{
    fs, io,
    net::IpAddr,
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};

use anyhow::{Context, Result};
use kd_crypto::DeviceIdentity;
use rcgen::{
    CertificateParams, ExtendedKeyUsagePurpose, KeyPair, KeyUsagePurpose, PKCS_ECDSA_P256_SHA256,
};
use rustls::{
    pki_types::{CertificateDer, PrivateKeyDer, pem::PemObject},
    server::{ClientHello, ResolvesServerCert},
    sign::CertifiedKey,
};
use time::OffsetDateTime;
use tokio::{sync::watch, time::Instant};
use x509_parser::{certificate::X509Certificate, extensions::GeneralName, parse_x509_certificate};
use zeroize::Zeroizing;

use super::{TlsBinding, write_private_file};

const LIFETIME: time::Duration = time::Duration::days(800);
const RENEW_WINDOW: time::Duration = time::Duration::days(60);
const CHECK_INTERVAL: Duration = Duration::from_secs(24 * 60 * 60);

#[derive(Debug)]
pub(crate) struct SelfSigned {
    path: PathBuf,
    host: String,
    active: watch::Sender<Certificate>,
}

impl SelfSigned {
    pub(crate) fn load(path: PathBuf, host: String, identity: &DeviceIdentity) -> Result<Self> {
        let now = OffsetDateTime::now_utc();
        let active = loop {
            match fs::read(&path) {
                Ok(pem) => {
                    let cert = Certificate::from_pem(&Zeroizing::new(pem), &host, identity)?;
                    break if cert.needs_renewal(now) {
                        replace_certificate(&path, &host, identity, now)?
                    } else {
                        cert
                    };
                }
                Err(error) if error.kind() == io::ErrorKind::NotFound => {
                    let pem = generate_pem(&host, now, now + LIFETIME)?;
                    let cert = Certificate::from_pem(&pem, &host, identity)?;
                    match write_private_file(&path, &pem)?.persist_noclobber(&path) {
                        Ok(_) => break cert,
                        Err(error) if error.error.kind() == io::ErrorKind::AlreadyExists => {}
                        Err(error) => {
                            return Err(error).context("save self-signed TLS certificate");
                        }
                    }
                }
                Err(error) => return Err(error).context("read self-signed TLS certificate"),
            }
        };
        Ok(Self {
            path,
            host,
            active: watch::Sender::new(active),
        })
    }

    pub(crate) fn binding(&self) -> TlsBinding {
        self.active.borrow().binding.clone()
    }

    pub(crate) async fn renew(self: Arc<Self>, state: Arc<crate::State>) -> Result<()> {
        let mut stopped = state.shutdown.subscribe();
        if *stopped.borrow() {
            return Ok(());
        }
        let mut checks = renewal_checks();
        loop {
            tokio::select! {
                biased;
                _ = stopped.changed() => return Ok(()),
                _ = checks.tick() => {
                    if let Err(error) = self.renew_if_due(&state).await {
                        tracing::warn!(?error, "self-signed TLS certificate renewal failed");
                    }
                }
            }
        }
    }

    async fn renew_if_due(self: &Arc<Self>, state: &Arc<crate::State>) -> Result<()> {
        let now = OffsetDateTime::now_utc();
        if !self.active.borrow().needs_renewal(now) {
            return Ok(());
        }
        let tls = self.clone();
        let state = state.clone();
        let cert = tokio::task::spawn_blocking(move || {
            replace_certificate(&tls.path, &tls.host, &state.identity, now)
        })
        .await??;
        self.active.send_replace(cert);
        tracing::info!("renewed self-signed TLS certificate");
        Ok(())
    }
}

fn renewal_checks() -> tokio::time::Interval {
    let mut checks = tokio::time::interval_at(Instant::now() + CHECK_INTERVAL, CHECK_INTERVAL);
    checks.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    checks
}

impl ResolvesServerCert for SelfSigned {
    fn resolve(&self, _: ClientHello<'_>) -> Option<Arc<CertifiedKey>> {
        Some(self.active.borrow().key.clone())
    }
}

#[derive(Debug)]
struct Certificate {
    key: Arc<CertifiedKey>,
    binding: TlsBinding,
    not_before: OffsetDateTime,
    not_after: OffsetDateTime,
}

impl Certificate {
    fn from_pem(pem: &[u8], host: &str, identity: &DeviceIdentity) -> Result<Self> {
        let chain =
            CertificateDer::pem_slice_iter(pem).collect::<std::result::Result<Vec<_>, _>>()?;
        let key = PrivateKeyDer::from_pem_slice(pem)?;
        let leaf = chain
            .first()
            .context("missing self-signed TLS certificate")?;
        let (_, leaf) = parse_x509_certificate(leaf)
            .map_err(|error| anyhow::anyhow!("invalid self-signed TLS certificate: {error}"))?;
        if !matches_san(&leaf, host)? {
            tracing::warn!(%host, "self-signed TLS certificate SAN does not match the public URL host");
        }
        let binding = TlsBinding::new(&leaf, identity);
        let not_before = leaf.validity().not_before.to_datetime();
        let not_after = leaf.validity().not_after.to_datetime();
        let key = CertifiedKey::from_der(chain, key, &rustls::crypto::ring::default_provider())?;
        Ok(Self {
            key: Arc::new(key),
            binding,
            not_before,
            not_after,
        })
    }

    fn needs_renewal(&self, now: OffsetDateTime) -> bool {
        self.not_after - now < RENEW_WINDOW || self.not_after - self.not_before > LIFETIME
    }
}

fn replace_certificate(
    path: &Path,
    host: &str,
    identity: &DeviceIdentity,
    now: OffsetDateTime,
) -> Result<Certificate> {
    let pem = generate_pem(host, now, now + LIFETIME)?;
    let cert = Certificate::from_pem(&pem, host, identity)?;
    write_private_file(path, &pem)?
        .persist(path)
        .context("replace self-signed TLS certificate")?;
    Ok(cert)
}

fn generate_pem(
    host: &str,
    not_before: OffsetDateTime,
    not_after: OffsetDateTime,
) -> Result<Zeroizing<Vec<u8>>> {
    let mut params = CertificateParams::new(vec![host.to_owned()])?;
    params.not_before = not_before;
    params.not_after = not_after;
    params.key_usages = vec![KeyUsagePurpose::DigitalSignature];
    params.extended_key_usages = vec![ExtendedKeyUsagePurpose::ServerAuth];
    let key = KeyPair::generate_for(&PKCS_ECDSA_P256_SHA256)?;
    let cert = params.self_signed(&key)?;
    let mut pem = Zeroizing::new(cert.pem().into_bytes());
    pem.extend_from_slice(Zeroizing::new(key.serialize_pem()).as_bytes());
    Ok(pem)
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

#[cfg(test)]
mod tests {
    use super::*;
    use futures::FutureExt as _;

    #[test]
    fn generated_certificates_have_an_800_day_lifetime_and_dns_or_ip_san() {
        let identity = DeviceIdentity::generate().unwrap();
        for host in ["example.com", "127.0.0.1", "::1"] {
            let dir = tempfile::tempdir().unwrap();
            let path = dir.path().join("tls-self-signed.pem");
            let tls = SelfSigned::load(path.clone(), host.to_owned(), &identity).unwrap();
            let active = tls.active.borrow();
            let (_, leaf) = parse_x509_certificate(&active.key.cert[0]).unwrap();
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
            assert_eq!(
                leaf.validity().not_after.to_datetime() - leaf.validity().not_before.to_datetime(),
                time::Duration::days(800)
            );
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
    fn startup_renews_certificates_in_the_renewal_window_and_legacy_certificates() {
        let now = OffsetDateTime::now_utc();
        let identity = DeviceIdentity::generate().unwrap();
        let host = "127.0.0.1";
        for (days_valid, days_remaining, renew) in [
            (800, 61, false),
            (800, 59, true),
            (800, -1, true),
            (3650, 3600, true),
        ] {
            let dir = tempfile::tempdir().unwrap();
            let path = dir.path().join("tls-self-signed.pem");
            let expiry = now + time::Duration::days(days_remaining);
            let pem =
                generate_pem(host, expiry - time::Duration::days(days_valid), expiry).unwrap();
            write_private_file(&path, &pem)
                .unwrap()
                .persist(&path)
                .unwrap();
            let original = Certificate::from_pem(&pem, host, &identity).unwrap();
            if days_valid == 800 {
                let cutoff = original.not_after - time::Duration::days(60);
                assert!(!original.needs_renewal(cutoff));
                assert!(original.needs_renewal(cutoff + time::Duration::seconds(1)));
            }

            let tls = SelfSigned::load(path.clone(), host.to_owned(), &identity).unwrap();
            let active = tls.active.borrow();
            assert_eq!(active.key.cert[0] != original.key.cert[0], renew);
            assert_eq!(
                active.not_after - active.not_before,
                time::Duration::days(800)
            );
            assert_eq!(
                CertificateDer::from_pem_file(path).unwrap(),
                active.key.cert[0]
            );
        }
    }

    #[tokio::test(start_paused = true)]
    async fn the_first_periodic_check_and_subsequent_checks_are_a_day_apart() {
        let started = Instant::now();
        let mut checks = renewal_checks();
        tokio::time::advance(Duration::from_secs(86_399)).await;
        assert!(checks.tick().now_or_never().is_none());
        assert_eq!(checks.tick().await - started, Duration::from_secs(86_400));
        assert_eq!(checks.tick().await - started, Duration::from_secs(172_800));
    }

    #[tokio::test]
    async fn renewal_updates_discovery_and_keeps_an_existing_tls_connection() {
        let dir = tempfile::tempdir().unwrap();
        let server = crate::start(crate::Config {
            data_dir: dir.path().into(),
            public_url: "https://127.0.0.1:0".into(),
            http_listen: "127.0.0.1:0".parse().unwrap(),
            tls_self_signed: true,
            ..crate::Config::default()
        })
        .await
        .unwrap();
        let address = format!("https://{}", server.http_addr);
        let url = format!("{address}/.well-known/kubedesk");
        let initial_binding = server.discovery_document()["tls_binding"].clone();
        let tls = server.state.self_signed_tls.as_ref().unwrap();
        let old_leaf = tls.active.borrow().key.cert[0].clone();
        let mut roots = rustls::RootCertStore::empty();
        roots.add(old_leaf.clone()).unwrap();
        let mut config = rustls::ClientConfig::builder_with_provider(Arc::new(
            rustls::crypto::ring::default_provider(),
        ))
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_root_certificates(roots)
        .with_no_client_auth();
        config.resumption = rustls::client::Resumption::disabled();
        let client = reqwest::Client::builder()
            .no_proxy()
            .pool_idle_timeout(None)
            .timeout(Duration::from_secs(5))
            .use_preconfigured_tls(config)
            .build()
            .unwrap();
        let response = client
            .get(&url)
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap();
        let document: serde_json::Value =
            serde_json::from_slice(&response.bytes().await.unwrap()).unwrap();
        assert_eq!(document["tls_binding"], initial_binding);

        // Simulate reaching the renewal window while the listener is running.
        tls.active.send_modify(|cert| {
            cert.not_after = OffsetDateTime::now_utc() + time::Duration::days(59)
        });
        tls.renew_if_due(&server.state).await.unwrap();

        let new_binding = server.discovery_document()["tls_binding"].clone();
        assert_ne!(new_binding, initial_binding);
        let leaf = CertificateDer::from_pem_file(dir.path().join("tls-self-signed.pem")).unwrap();
        assert_ne!(leaf, old_leaf);
        let mut pin = kd_rendezvous::ServerPin::Manual(server.public_key());
        let (info, _) = kd_rendezvous::discover_with_pin(&address, &mut pin)
            .await
            .unwrap();
        assert_eq!(
            info.bound_tls_spki().unwrap(),
            kd_transport::tls::spki_sha256(&leaf).unwrap()
        );

        // This client can only handshake with the old leaf, so it must reuse its connection.
        let response = client
            .get(&url)
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap();
        let document: serde_json::Value =
            serde_json::from_slice(&response.bytes().await.unwrap()).unwrap();
        assert_eq!(document["tls_binding"], new_binding);
        server.shutdown().await.unwrap();
    }
}
