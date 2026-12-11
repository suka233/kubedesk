//! Authenticated update channels. Only verified metadata can authorize a download.

use std::{
    cmp::Ordering,
    collections::BTreeMap,
    fs::OpenOptions,
    io::Write,
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};

use base64::{Engine, prelude::BASE64_STANDARD};
use ed25519_dalek::{Signature, VerifyingKey};
use reqwest::{Client, Url};
use semver::Version;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tempfile::TempDir;
use time::{OffsetDateTime, format_description::well_known::Rfc3339};

#[cfg(any(windows, test))]
mod installer_offer;
#[cfg(windows)]
pub use installer_offer::InstallerOffer;

/// Startup is checked immediately; subsequent checks use this interval.
pub const CHECK_INTERVAL: Duration = Duration::from_secs(6 * 60 * 60);
const MANIFEST_LIMIT: usize = 256 * 1024;
const ARTIFACT_LIMIT: u64 = 4 * 1024 * 1024 * 1024;
const ARTIFACT_REDIRECT_LIMIT: usize = 5;
const CONNECT_TIMEOUT: Duration = Duration::from_secs(15);
const CHANNEL_TIMEOUT: Duration = Duration::from_secs(30);
const DOWNLOAD_STALL: Duration = Duration::from_secs(30);

/// An update-channel or artifact validation failure.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// No complete update trust configuration was embedded.
    #[error("updates are disabled: configure a channel URL and signing public key")]
    Disabled,
    /// Invalid or untrusted channel data.
    #[error("invalid update: {0}")]
    Invalid(String),
    /// A file could not be read as an installer for this product.
    #[error("unable to recognize this installer")]
    UnrecognizedInstaller,
    /// The application still has active sessions.
    #[error("end active sessions before updating")]
    Busy,
    /// Detached signature verification failed.
    #[error("update channel signature is invalid")]
    Signature,
    /// Artifact size or SHA-256 differs from the signed metadata.
    #[error("update artifact size or SHA-256 does not match the signed channel")]
    Integrity,
    /// The download did not deliver any bytes within the inactivity limit.
    #[error("update download stalled")]
    Stalled,
    /// The caller stopped the download.
    #[error("update download cancelled")]
    Cancelled,
    /// HTTP transport failure.
    #[error(transparent)]
    Http(#[from] reqwest::Error),
    /// The configured proxy could not carry the update request.
    #[error(transparent)]
    Proxy(#[from] crate::ProxyError),
    /// Local artifact I/O failure.
    #[error(transparent)]
    Io(#[from] std::io::Error),
}

impl Error {
    /// Stable update failure code for the desktop and installer service.
    pub fn code(&self) -> &'static str {
        match self {
            Self::Invalid(_) | Self::Signature | Self::Integrity => "update_verification",
            Self::Http(error)
                if error
                    .status()
                    .is_some_and(|status| status.is_server_error()) =>
            {
                "update_service_unavailable"
            }
            Self::Http(_) | Self::Proxy(_) | Self::Stalled => "update_network",
            Self::Cancelled => "update_denied",
            Self::Io(error) => file_error_code(error),
            Self::UnrecognizedInstaller => "unrecognized_installer",
            Self::Busy => "busy",
            Self::Disabled => "update_other",
        }
    }
}

/// Maps a local updater file error without relying on the OS diagnostic text.
pub fn file_error_code(error: &std::io::Error) -> &'static str {
    #[cfg(windows)]
    if error.raw_os_error() == Some(1223) {
        // ERROR_CANCELLED
        return "update_denied";
    }
    match error.kind() {
        std::io::ErrorKind::PermissionDenied | std::io::ErrorKind::ReadOnlyFilesystem => {
            "update_denied"
        }
        _ => "update_disk",
    }
}

/// Result of checking or downloading an update.
pub type Result<T> = std::result::Result<T, Error>;

/// One platform's installer in a signed channel.
#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Artifact {
    /// Absolute HTTPS download URL (HTTP is accepted only on numeric loopback).
    pub url: String,
    /// Exact installer length in bytes.
    pub size: u64,
    /// Hexadecimal SHA-256 of the installer bytes.
    pub sha256: String,
}

impl Artifact {
    /// Checks a streamed artifact against the byte length and SHA-256 in the signed channel.
    pub fn verify_digest(&self, size: u64, digest: &[u8]) -> Result<()> {
        let hex: String = digest.iter().map(|byte| format!("{byte:02x}")).collect();
        if size != self.size || !hex.eq_ignore_ascii_case(&self.sha256) {
            return Err(Error::Integrity);
        }
        Ok(())
    }
}

/// Channel bytes are verified before this structure is deserialized.
#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Channel {
    /// Semantic version of the release.
    pub version: String,
    /// RFC 3339 publication timestamp.
    pub released_at: String,
    /// Plain-text release notes.
    pub notes: String,
    /// Installers and optional alternate entries indexed by platform and format.
    pub platforms: BTreeMap<String, Artifact>,
}

/// Verified metadata for a newer release and this platform.
#[derive(Clone, Debug, Serialize)]
pub struct AvailableUpdate {
    channel: Channel,
    platform: String,
    #[serde(skip)]
    signed: (Arc<[u8]>, Arc<[u8]>),
}

/// Information from a successfully authenticated and validated channel check.
pub struct UpdateCheck {
    /// A newer release when it has an installer for this platform.
    pub available: Option<AvailableUpdate>,
    /// Signed notes when the channel describes the installed version exactly.
    pub current_notes: Option<String>,
}

impl AvailableUpdate {
    /// Authenticated release description.
    pub fn channel(&self) -> &Channel {
        &self.channel
    }
    /// Authenticated installer for the selected platform.
    pub fn artifact(&self) -> &Artifact {
        &self.channel.platforms[self.artifact_key()]
    }

    /// Exact verified channel bytes and detached signature for an independent verifier.
    pub fn signed_channel(&self) -> (&[u8], &[u8]) {
        (&self.signed.0, &self.signed.1)
    }

    fn artifact_key(&self) -> &str {
        if self.platform.starts_with("macos-") {
            let zip = format!("{}-zip", self.platform);
            if let Some((key, _)) = self.channel.platforms.get_key_value(&zip) {
                return key;
            }
        }
        &self.platform
    }
}

/// Private temporary installer, automatically removed when dropped.
pub struct DownloadedUpdate {
    staged: StagedArtifact,
    update: AvailableUpdate,
}

impl DownloadedUpdate {
    /// Path to the authenticated installer.
    pub fn path(&self) -> &Path {
        &self.staged.path
    }
    /// Verified metadata associated with these bytes.
    pub fn update(&self) -> &AvailableUpdate {
        &self.update
    }
    /// Checks the installer again immediately before installation.
    pub fn verify(&self) -> Result<()> {
        use std::io::Read;
        let mut file = std::fs::File::open(self.path())?;
        let mut digest = Sha256::new();
        let mut size = 0;
        let mut buffer = [0u8; 64 * 1024];
        loop {
            let count = file.read(&mut buffer)?;
            if count == 0 {
                break;
            }
            size += count as u64;
            if size > self.update.artifact().size {
                return Err(Error::Integrity);
            }
            digest.update(&buffer[..count]);
        }
        self.update
            .artifact()
            .verify_digest(size, &digest.finalize())
    }
    /// Keeps the verified file alive for the detached installer process.
    pub fn persist(self) -> Result<PathBuf> {
        Ok(self.staged.persist())
    }
}

struct StagedArtifact {
    directory: TempDir,
    path: PathBuf,
}

impl StagedArtifact {
    fn new(directory: &Path, suffix: &str) -> Result<Self> {
        let mut temporary = tempfile::Builder::new();
        temporary.prefix("update-");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            temporary.permissions(std::fs::Permissions::from_mode(0o700));
        }
        let directory = temporary.tempdir_in(directory)?;
        #[cfg(windows)]
        crate::state::private_directory(directory.path(), false).map_err(std::io::Error::other)?;
        let path = directory
            .path()
            .join(format!("{}{suffix}", crate::build_config().product_name));
        Ok(Self { directory, path })
    }

    fn persist(mut self) -> PathBuf {
        self.directory.disable_cleanup(true);
        self.path
    }
}

/// Verifies the exact channel file bytes, without JSON canonicalization.
pub fn verify_channel(bytes: &[u8], signature: &[u8], key: &[u8; 32]) -> Result<Channel> {
    if bytes.len() > MANIFEST_LIMIT {
        return Err(Error::Invalid("channel is too large".into()));
    }
    let key = VerifyingKey::from_bytes(key).map_err(|_| Error::Signature)?;
    let signature = Signature::from_slice(signature).map_err(|_| Error::Signature)?;
    key.verify_strict(bytes, &signature)
        .map_err(|_| Error::Signature)?;
    let channel: Channel =
        serde_json::from_slice(bytes).map_err(|e| Error::Invalid(e.to_string()))?;
    Version::parse(&channel.version).map_err(|e| Error::Invalid(e.to_string()))?;
    OffsetDateTime::parse(&channel.released_at, &Rfc3339)
        .map_err(|e| Error::Invalid(e.to_string()))?;
    for artifact in channel.platforms.values() {
        validate_url(&artifact.url)?;
        if artifact.size == 0
            || artifact.size > ARTIFACT_LIMIT
            || artifact.sha256.len() != 64
            || !artifact.sha256.bytes().all(|c| c.is_ascii_hexdigit())
        {
            return Err(Error::Invalid("invalid artifact size or SHA-256".into()));
        }
    }
    // Older readers accept arbitrary platform keys, but reject unknown artifact fields.
    for (name, mirror) in &channel.platforms {
        if let Some((base, order)) = name.rsplit_once("-mirror-") {
            let order_ok = order
                .parse::<u32>()
                .is_ok_and(|number| number > 0 && number.to_string() == order);
            let primary = channel.platforms.get(base);
            if !order_ok
                || base.contains("-mirror-")
                || !primary.is_some_and(|primary| {
                    primary.size == mirror.size
                        && primary.sha256.eq_ignore_ascii_case(&mirror.sha256)
                })
            {
                return Err(Error::Invalid(
                    "mirror must describe the primary artifact".into(),
                ));
            }
        }
        if let Some(base) = name.strip_suffix("-zip")
            && (!base.starts_with("macos-") || !channel.platforms.contains_key(base))
        {
            return Err(Error::Invalid(
                "macOS zip requires a compatible DMG entry".into(),
            ));
        }
    }
    Ok(channel)
}

/// Gets the verification key from the build configuration.
pub fn embedded_public_key() -> Result<[u8; 32]> {
    let encoded = crate::build_config().update_public_key;
    if encoded.is_empty() {
        return Err(Error::Disabled);
    }
    BASE64_STANDARD
        .decode(encoded)
        .map_err(|_| Error::Invalid("invalid channel public key".into()))?
        .try_into()
        .map_err(|_| Error::Invalid("invalid channel public key length".into()))
}

/// Authorizes only a newer Windows installer from an independently verified channel.
pub fn verify_windows_installer_channel(
    bytes: &[u8],
    signature: &[u8],
    key: &[u8; 32],
    current: &str,
) -> Result<(String, Artifact)> {
    let mut channel = verify_channel(bytes, signature, key)?;
    if !is_newer(&channel.version, current)? {
        return Err(Error::Invalid(
            "installer is not newer than the installed service".into(),
        ));
    }
    let artifact = channel
        .platforms
        .remove("windows-x86_64")
        .ok_or_else(|| Error::Invalid("channel has no Windows installer".into()))?;
    Ok((channel.version, artifact))
}

/// Compares semantic version precedence, ignoring build metadata.
pub fn is_newer(candidate: &str, current: &str) -> Result<bool> {
    Ok(compare_versions(candidate, current)?.is_gt())
}

fn compare_versions(candidate: &str, current: &str) -> Result<Ordering> {
    let parse = |value| Version::parse(value).map_err(|e| Error::Invalid(e.to_string()));
    Ok(parse(candidate)?.cmp_precedence(&parse(current)?))
}

/// HTTPS client with an embedded, independently trusted channel public key.
pub struct Updater {
    client: Client,
    channel_url: Url,
    key: [u8; 32],
    current: String,
    platform: String,
    stall: Duration,
}

impl Updater {
    /// Uses the brand configuration and the current binary's version/platform.
    pub fn from_build() -> Result<Self> {
        let config = crate::build_config();
        if config.update_channel_url.is_empty() {
            return Err(Error::Disabled);
        }
        Self::new(
            config.update_channel_url,
            embedded_public_key()?,
            env!("CARGO_PKG_VERSION"),
            platform()?,
        )
    }

    /// Configures an explicit channel, trust key, installed version and platform.
    pub fn new(url: &str, key: [u8; 32], current: &str, platform: &str) -> Result<Self> {
        let channel_url = validate_url(url)?;
        Version::parse(current).map_err(|e| Error::Invalid(e.to_string()))?;
        VerifyingKey::from_bytes(&key).map_err(|_| Error::Signature)?;
        let _ = rustls::crypto::ring::default_provider().install_default();
        let client = Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .connect_timeout(CONNECT_TIMEOUT)
            .build()?;
        Ok(Self {
            client,
            channel_url,
            key,
            current: current.into(),
            platform: platform.into(),
            stall: DOWNLOAD_STALL,
        })
    }

    /// Fetches and verifies the detached signature before trusting any JSON field.
    pub async fn check(&self) -> Result<Option<AvailableUpdate>> {
        self.check_with_proxy(None).await
    }

    /// Checks the signed channel through the supplied proxy.
    pub async fn check_with_proxy(
        &self,
        proxy: Option<&crate::ProxyConfig>,
    ) -> Result<Option<AvailableUpdate>> {
        Ok(self.check_with_details(proxy).await?.available)
    }

    /// Checks the channel, also returning notes for an exact installed-version match.
    pub async fn check_with_details(
        &self,
        proxy: Option<&crate::ProxyConfig>,
    ) -> Result<UpdateCheck> {
        let bytes = self
            .small_file(self.channel_url.clone(), MANIFEST_LIMIT, proxy)
            .await?;
        let mut signature_url = self.channel_url.clone();
        signature_url.set_path(&format!("{}.sig", signature_url.path()));
        let signature = self.small_file(signature_url, 64, proxy).await?;
        let channel = verify_channel(&bytes, &signature, &self.key)?;
        let current_notes = (channel.version == self.current).then(|| channel.notes.clone());
        let available = (is_newer(&channel.version, &self.current)?
            && channel.platforms.contains_key(&self.platform))
        .then(|| AvailableUpdate {
            channel,
            platform: self.platform.clone(),
            signed: (bytes.into(), signature.into()),
        });
        Ok(UpdateCheck {
            available,
            current_notes,
        })
    }

    async fn send(
        &self,
        request: reqwest::RequestBuilder,
        proxy: Option<&crate::ProxyConfig>,
    ) -> Result<reqwest::Response> {
        let proxy = proxy.cloned();
        let mut task = tokio::task::JoinSet::new();
        task.spawn(async move {
            if let Some(proxy) = proxy {
                Ok(proxy
                    .send_http(request.build()?, CHANNEL_TIMEOUT, CONNECT_TIMEOUT, &[])
                    .await?)
            } else {
                Ok(request.send().await?)
            }
        });
        task.join_next()
            .await
            .expect("one update request task")
            .map_err(std::io::Error::other)?
    }

    async fn small_file(
        &self,
        url: Url,
        limit: usize,
        proxy: Option<&crate::ProxyConfig>,
    ) -> Result<Vec<u8>> {
        let mut response = self
            .send(self.client.get(url).timeout(CHANNEL_TIMEOUT), proxy)
            .await?
            .error_for_status()?;
        if !response.status().is_success() {
            return Err(Error::Invalid("channel redirects are not permitted".into()));
        }
        let mut bytes = Vec::new();
        while let Some(chunk) = response.chunk().await? {
            if chunk.len() > limit.saturating_sub(bytes.len()) {
                return Err(Error::Invalid("channel response is too large".into()));
            }
            bytes.extend_from_slice(&chunk);
        }
        Ok(bytes)
    }

    async fn installer_response(&self, client: &Client, mut url: Url) -> Result<reqwest::Response> {
        use reqwest::{StatusCode, header::LOCATION};

        let mut redirects = 0;
        loop {
            let response = tokio::time::timeout(self.stall, client.get(url.clone()).send())
                .await
                .map_err(|_| Error::Stalled)??
                .error_for_status()?;
            match response.status() {
                status if status.is_success() => return Ok(response),
                StatusCode::MOVED_PERMANENTLY
                | StatusCode::FOUND
                | StatusCode::SEE_OTHER
                | StatusCode::TEMPORARY_REDIRECT
                | StatusCode::PERMANENT_REDIRECT => {}
                _ => {
                    return Err(Error::Invalid(
                        "unexpected installer response status".into(),
                    ));
                }
            }
            if redirects == ARTIFACT_REDIRECT_LIMIT {
                return Err(Error::Invalid("too many installer redirects".into()));
            }
            let location = response
                .headers()
                .get(LOCATION)
                .and_then(|value| value.to_str().ok())
                .ok_or_else(|| Error::Invalid("invalid installer redirect Location".into()))?;
            let next = url
                .join(location)
                .map_err(|error| Error::Invalid(error.to_string()))?;
            let next = validate_url(next.as_str())?;
            if url.scheme() == "https" && next.scheme() == "http" {
                return Err(Error::Invalid("installer redirect requires HTTPS".into()));
            }
            url = next;
            redirects += 1;
        }
    }

    /// Streams an installer to a private temporary directory and checks size and hash.
    pub async fn download(
        &self,
        update: &AvailableUpdate,
        directory: &Path,
    ) -> Result<DownloadedUpdate> {
        self.download_with_proxy(update, directory, None).await
    }

    /// Downloads and verifies an installer through the supplied proxy.
    pub async fn download_with_proxy(
        &self,
        update: &AvailableUpdate,
        directory: &Path,
        proxy: Option<&str>,
    ) -> Result<DownloadedUpdate> {
        self.download_with_progress(update, directory, proxy, |_| {})
            .await
    }

    /// Tries the primary URL and then its numbered mirrors, reporting per-attempt progress.
    pub async fn download_with_progress(
        &self,
        update: &AvailableUpdate,
        directory: &Path,
        proxy: Option<&str>,
        mut progress: impl FnMut(f64),
    ) -> Result<DownloadedUpdate> {
        let client = self.download_client(proxy)?;
        let artifact = update.artifact();
        let suffix = if update.artifact_key().ends_with("-zip") {
            ".zip"
        } else if update.platform.starts_with("macos-") {
            ".dmg"
        } else {
            " Setup.exe"
        };
        let prefix = format!("{}-mirror-", update.artifact_key());
        let mirrors: BTreeMap<_, _> = update
            .channel
            .platforms
            .iter()
            .filter_map(|(name, entry)| {
                Some((name.strip_prefix(&prefix)?.parse::<u32>().ok()?, &entry.url))
            })
            .collect();
        let mut error = Error::Integrity;
        for url in std::iter::once(&artifact.url).chain(mirrors.into_values()) {
            progress(0.0);
            match self
                .download_from(&client, url, artifact, directory, suffix, &mut progress)
                .await
            {
                Ok(staged) => {
                    return Ok(DownloadedUpdate {
                        staged,
                        update: update.clone(),
                    });
                }
                Err(failure @ Error::Io(_)) => return Err(failure),
                Err(failure) => {
                    tracing::debug!(%failure, "update download address failed");
                    error = failure;
                }
            }
        }
        Err(error)
    }

    fn download_client(&self, proxy: Option<&str>) -> Result<Client> {
        Ok(match proxy {
            Some(url) => {
                // Reuse the settings parser. SOCKS resolves the download host at the proxy.
                url.parse::<crate::ProxyConfig>()?;
                let (scheme, address) = url.split_once("://").expect("validated proxy URL");
                let url = if scheme.eq_ignore_ascii_case("socks5") {
                    format!("socks5h://{address}")
                } else {
                    format!("http://{address}")
                };
                Client::builder()
                    .redirect(reqwest::redirect::Policy::none())
                    .connect_timeout(CONNECT_TIMEOUT)
                    .pool_max_idle_per_host(0)
                    .proxy(
                        reqwest::Proxy::all(url)
                            .map_err(|_| crate::ProxyError::Invalid("invalid update proxy URL"))?,
                    )
                    .build()?
            }
            None => self.client.clone(),
        })
    }

    async fn download_from(
        &self,
        client: &Client,
        url: &str,
        artifact: &Artifact,
        directory: &Path,
        suffix: &str,
        progress: &mut impl FnMut(f64),
    ) -> Result<StagedArtifact> {
        let mut response = self.installer_response(client, validate_url(url)?).await?;
        if response
            .content_length()
            .is_some_and(|size| size != artifact.size)
        {
            return Err(Error::Integrity);
        }
        let staged = StagedArtifact::new(directory, suffix)?;
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&staged.path)?;
        let mut digest = Sha256::new();
        let mut size = 0u64;
        while let Some(chunk) = tokio::time::timeout(self.stall, async {
            loop {
                let chunk = response.chunk().await?;
                if chunk.as_ref().is_none_or(|bytes| !bytes.is_empty()) {
                    break Ok::<_, reqwest::Error>(chunk);
                }
            }
        })
        .await
        .map_err(|_| Error::Stalled)??
        {
            size += chunk.len() as u64;
            if size > artifact.size {
                return Err(Error::Integrity);
            }
            digest.update(&chunk);
            file.write_all(&chunk)?;
            progress(size as f64 / artifact.size as f64);
        }
        artifact.verify_digest(size, &digest.finalize())?;
        file.sync_all()?;
        Ok(staged)
    }
}

fn validate_url(value: &str) -> Result<Url> {
    let url = Url::parse(value).map_err(|e| Error::Invalid(e.to_string()))?;
    let loopback = url
        .host_str()
        .and_then(|host| {
            host.trim_matches(['[', ']'])
                .parse::<std::net::IpAddr>()
                .ok()
        })
        .is_some_and(|ip| ip.is_loopback());
    if !(url.scheme() == "https" || url.scheme() == "http" && loopback)
        || !url.username().is_empty()
        || url.password().is_some()
        || url.fragment().is_some()
    {
        return Err(Error::Invalid(
            "update URLs require HTTPS (or numeric loopback HTTP) without credentials or fragments"
                .into(),
        ));
    }
    Ok(url)
}

/// Returns this binary's channel platform identifier.
pub fn platform() -> Result<&'static str> {
    platform_id(
        std::env::consts::OS,
        std::env::consts::ARCH,
        std::env::var_os("APPIMAGE").is_some(),
    )
}

fn platform_id(os: &str, arch: &str, appimage: bool) -> Result<&'static str> {
    match (os, arch, appimage) {
        ("macos", "aarch64", _) => Ok("macos-aarch64"),
        ("macos", "x86_64", _) => Ok("macos-x86_64"),
        ("windows", "x86_64", _) => Ok("windows-x86_64"),
        ("linux", "x86_64", true) => Ok("linux-x86_64-appimage"),
        ("linux", "x86_64", false) => Ok("linux-x86_64-deb"),
        ("linux", "aarch64", true) => Ok("linux-aarch64-appimage"),
        ("linux", "aarch64", false) => Ok("linux-aarch64-deb"),
        _ => Err(Error::Invalid(
            "updates are not supported on this platform".into(),
        )),
    }
}

#[cfg(test)]
mod tests;
