use std::{
    future::Future,
    io,
    path::{Path, PathBuf},
    pin::Pin,
    sync::Arc,
    time::Duration,
};

use anyhow::{Context, Result};
use async_trait::async_trait;
use axum_server::accept::Accept;
use futures::StreamExt as _;
use rustls::{ClientConfig, ServerConfig, server::Acceptor};
use rustls_acme::{
    AccountCache, AcmeConfig, AcmeState, CertCache, UseChallenge,
    acme::LETS_ENCRYPT_PRODUCTION_DIRECTORY, is_tls_alpn_challenge,
};
use rustls_platform_verifier::BuilderVerifierExt as _;
use tokio::{net::TcpStream, sync::watch};
use tokio_rustls::{LazyConfigAcceptor, server::TlsStream};
use zeroize::Zeroizing;

pub(crate) type CertificateState = AcmeState<io::Error>;

pub(crate) fn state(
    data_dir: &Path,
    domain: &str,
    email: &str,
    directory: Option<&str>,
) -> Result<CertificateState> {
    let path = data_dir.join("acme");
    crate::create_data_dir(&path).context("create ACME cache directory")?;
    let directory = directory.unwrap_or(LETS_ENCRYPT_PRODUCTION_DIRECTORY);
    let cache = FileCache {
        account: path.join(format!(
            "account-{}",
            crate::api::hash(&format!("{directory}\0{email}"))
        )),
        cert: path.join(format!(
            "cert-{}",
            crate::api::hash(&format!("{directory}\0{domain}"))
        )),
    };
    let client =
        ClientConfig::builder_with_provider(Arc::new(rustls::crypto::ring::default_provider()))
            .with_safe_default_protocol_versions()?
            .with_platform_verifier()?
            .with_no_client_auth();
    Ok(
        AcmeConfig::new_with_client_config([domain], Arc::new(client))
            .directory(directory)
            .contact([format!("mailto:{email}")])
            .challenge_type(UseChallenge::TlsAlpn01)
            .cache(cache)
            .state(),
    )
}

pub(crate) async fn renew(
    mut state: CertificateState,
    mut stopped: watch::Receiver<bool>,
) -> Result<()> {
    loop {
        tokio::select! {
            _ = stopped.changed() => return Ok(()),
            event = state.next() => match event {
                Some(Ok(event)) => tracing::info!(?event, "ACME certificate manager"),
                Some(Err(error)) => tracing::warn!(%error, "ACME certificate manager"),
                None => return Ok(()),
            }
        }
    }
}

#[derive(Clone)]
pub(crate) struct AcmeAcceptor {
    http: Arc<ServerConfig>,
    challenge: Arc<ServerConfig>,
}

impl AcmeAcceptor {
    pub(crate) fn new(state: &CertificateState) -> Self {
        let mut http = state.default_rustls_config();
        Arc::get_mut(&mut http)
            .expect("new TLS configuration")
            .alpn_protocols = vec![b"h2".to_vec(), b"http/1.1".to_vec()];
        Self {
            http,
            challenge: state.challenge_rustls_config(),
        }
    }
}

impl<S: Send + 'static> Accept<TcpStream, S> for AcmeAcceptor {
    type Stream = TlsStream<TcpStream>;
    type Service = S;
    type Future = Pin<Box<dyn Future<Output = io::Result<(Self::Stream, S)>> + Send>>;

    fn accept(&self, stream: TcpStream, service: S) -> Self::Future {
        let Self { http, challenge } = self.clone();
        Box::pin(async move {
            tokio::time::timeout(Duration::from_secs(10), async move {
                let handshake = LazyConfigAcceptor::new(Acceptor::default(), stream).await?;
                if is_tls_alpn_challenge(&handshake.client_hello()) {
                    let mut stream = handshake.into_stream(challenge).await?;
                    use tokio::io::AsyncWriteExt as _;
                    stream.shutdown().await?;
                    return Err(io::Error::other("ACME challenge handled by TLS"));
                }
                Ok((handshake.into_stream(http).await?, service))
            })
            .await?
        })
    }
}

// Store the account and certificate atomically so a restart can still use the previous files
// if a write is interrupted. A certificate cache entry also holds the leaf's private key.
struct FileCache {
    account: PathBuf,
    cert: PathBuf,
}

async fn read_cache(path: &Path) -> io::Result<Option<Vec<u8>>> {
    match tokio::fs::read(path).await {
        Ok(bytes) => Ok(Some(bytes)),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error),
    }
}

async fn write_cache(path: PathBuf, bytes: &[u8]) -> io::Result<()> {
    let bytes = Zeroizing::new(bytes.to_vec());
    tokio::task::spawn_blocking(move || {
        super::write_private_file(&path, &bytes)?.persist(path)?;
        Ok(())
    })
    .await?
}

#[async_trait]
impl AccountCache for FileCache {
    type EA = io::Error;

    async fn load_account(&self, _: &[String], _: &str) -> io::Result<Option<Vec<u8>>> {
        read_cache(&self.account).await
    }

    async fn store_account(&self, _: &[String], _: &str, bytes: &[u8]) -> io::Result<()> {
        write_cache(self.account.clone(), bytes).await
    }
}

#[async_trait]
impl CertCache for FileCache {
    type EC = io::Error;

    async fn load_cert(&self, _: &[String], _: &str) -> io::Result<Option<Vec<u8>>> {
        read_cache(&self.cert).await
    }

    async fn store_cert(&self, _: &[String], _: &str, bytes: &[u8]) -> io::Result<()> {
        write_cache(self.cert.clone(), bytes).await
    }
}
