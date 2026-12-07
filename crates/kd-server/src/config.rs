use std::{
    fs::{File, OpenOptions},
    net::{IpAddr, SocketAddr},
    num::NonZeroU32,
    path::{Path, PathBuf},
};

use anyhow::{Context, Result, ensure};
use clap::{Args, Parser, Subcommand};
use ipnet::IpNet;
use serde::{Deserialize, Serialize};

/// A trusted JWT issuer and its expected audience.
#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct TrustedIssuer {
    pub issuer: String,
    pub jwks_url: String,
    #[serde(default = "default_audience")]
    pub audience: String,
}

fn default_audience() -> String {
    "kubedesk-api".into()
}

/// HTTP, UDP, persistence, and relay settings.
#[derive(Clone, Debug, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Config {
    pub data_dir: PathBuf,
    pub http_listen: SocketAddr,
    pub quic_listen: Option<SocketAddr>,
    pub public_url: String,
    /// Advertised UDP host:port when a proxy or container remaps the bound port.
    pub public_quic_address: Option<String>,
    pub tls_cert: Option<PathBuf>,
    pub tls_key: Option<PathBuf>,
    /// Generate and persist a self-signed certificate for the public URL host.
    pub tls_self_signed: bool,
    /// DNS name to validate with ACME TLS-ALPN-01.
    pub acme_domain: Option<String>,
    /// ACME account contact email.
    pub acme_email: Option<String>,
    /// ACME directory URL, defaulting to Let's Encrypt production.
    pub acme_directory: Option<String>,
    /// Aggregate relayed payload bytes/second; zero disables the limit.
    pub relay_bytes_per_second: u64,
    /// Contains admin/ and optionally web/ SPA build directories.
    pub web_root: Option<PathBuf>,
    /// Optional installer URL shown on guest link pages.
    pub guest_download_url: Option<String>,
    /// File containing the bearer token for the platform API.
    pub platform_token_file: Option<PathBuf>,
    /// Days to keep historical records and offline device addresses.
    pub retention_days: Option<NonZeroU32>,
    pub trusted_issuers: Vec<TrustedIssuer>,
    /// Networks allowed to use the administration API without QR sign-in.
    pub admin_allowlist: Vec<IpNet>,
    /// TCP peers allowed to supply the client address in X-Forwarded-For.
    pub trusted_proxies: Vec<IpNet>,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            data_dir: "data".into(),
            http_listen: "0.0.0.0:8080".parse().expect("literal address"),
            quic_listen: None,
            public_url: "http://127.0.0.1:8080".into(),
            public_quic_address: None,
            tls_cert: None,
            tls_key: None,
            tls_self_signed: false,
            acme_domain: None,
            acme_email: None,
            acme_directory: None,
            relay_bytes_per_second: 0,
            web_root: None,
            guest_download_url: None,
            platform_token_file: None,
            retention_days: None,
            trusted_issuers: Vec::new(),
            admin_allowlist: [
                "127.0.0.0/8",
                "::1/128",
                "10.0.0.0/8",
                "172.16.0.0/12",
                "192.168.0.0/16",
                "100.64.0.0/10",
                "fc00::/7",
                "fe80::/10",
            ]
            .map(|net| net.parse().expect("literal CIDR"))
            .into(),
            trusted_proxies: ["127.0.0.0/8", "::1/128"]
                .map(|net| net.parse().expect("literal CIDR"))
                .into(),
        }
    }
}

impl Config {
    /// Validates the selected TLS mode and user-provided URLs.
    pub fn validate(&self) -> Result<()> {
        let manual_tls = self.tls_cert.is_some() || self.tls_key.is_some();
        let acme = self.acme_domain.is_some()
            || self.acme_email.is_some()
            || self.acme_directory.is_some();
        ensure!(
            u8::from(manual_tls) + u8::from(self.tls_self_signed) + u8::from(acme) <= 1,
            "TLS modes are mutually exclusive: use --tls-cert/--tls-key, --acme-domain/--acme-email, or --tls-self-signed"
        );
        ensure!(
            self.tls_cert.is_some() == self.tls_key.is_some(),
            "provide both --tls-cert and --tls-key"
        );
        if acme {
            let domain = self
                .acme_domain
                .as_deref()
                .context("ACME requires --acme-domain")?;
            ensure!(
                domain.parse::<IpAddr>().is_err()
                    && rustls::pki_types::DnsName::try_from(domain).is_ok(),
                "--acme-domain must be a DNS name"
            );
            let email = self
                .acme_email
                .as_deref()
                .context("ACME requires --acme-email")?;
            ensure!(
                email.split_once('@').is_some_and(|(name, host)| {
                    !name.is_empty() && !host.is_empty() && !host.contains('@')
                }) && !email.chars().any(|c| c.is_whitespace() || c.is_control()),
                "--acme-email must be an email address"
            );
            if let Some(directory) = &self.acme_directory {
                validate_http_url(directory).context("invalid --acme-directory")?;
                ensure!(
                    directory.starts_with("https://"),
                    "--acme-directory must use HTTPS"
                );
            }
        }
        let uri: axum::http::Uri = self.public_url.parse().context("invalid public URL")?;
        ensure!(
            matches!(uri.scheme_str(), Some("http" | "https"))
                && uri.host().is_some()
                && !uri.authority().is_some_and(|a| a.as_str().contains('@'))
                && uri.path_and_query().is_none_or(|path| path.as_str() == "/"),
            "public URL must be an HTTP(S) origin without credentials, path, query, or fragment"
        );
        ensure!(
            !self.public_url.contains('#'),
            "public URL must not contain a fragment"
        );
        if let Some(url) = self
            .guest_download_url
            .as_deref()
            .filter(|url| !url.is_empty())
        {
            validate_http_url(url).context("invalid guest download URL")?;
        }
        if let Some(address) = &self.public_quic_address {
            let authority: axum::http::uri::Authority =
                address.parse().context("invalid public QUIC address")?;
            ensure!(
                !authority.host().is_empty()
                    && !address.contains('@')
                    && authority.port_u16().is_some_and(|port| port != 0),
                "public QUIC address requires host:port"
            );
        }
        for issuer in &self.trusted_issuers {
            validate_issuer(issuer)?;
        }
        Ok(())
    }

    /// Reads a TOML file; command-line values may override it afterwards.
    pub fn from_file(path: impl AsRef<Path>) -> Result<Self> {
        let text = std::fs::read_to_string(path).context("read configuration")?;
        toml::from_str(&text).context("parse configuration")
    }

    /// Serializes startup and initial administrator creation in one data directory.
    pub fn lock_initialization(&self) -> Result<File> {
        crate::create_data_dir(&self.data_dir)?;
        let lock = OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(false)
            .open(self.data_dir.join(".initialize.lock"))
            .context("open initialization lock")?;
        lock.lock().context("lock server initialization")?;
        Ok(lock)
    }
}

/// Server command-line interface.
#[derive(Debug, Parser)]
#[command(
    name = "kubedesk-server",
    version,
    about = "Discovery, rendezvous, and relay server"
)]
pub struct Cli {
    #[arg(long, global = true)]
    config: Option<PathBuf>,
    #[command(flatten)]
    overrides: Overrides,
    #[command(subcommand)]
    pub command: Option<Command>,
}

#[derive(Debug, Default, Args)]
struct Overrides {
    #[arg(long, global = true)]
    data_dir: Option<PathBuf>,
    #[arg(long, global = true)]
    http_listen: Option<SocketAddr>,
    #[arg(long, global = true)]
    quic_listen: Option<SocketAddr>,
    #[arg(long, global = true)]
    public_url: Option<String>,
    #[arg(long, global = true)]
    public_quic_address: Option<String>,
    #[arg(long, global = true)]
    tls_cert: Option<PathBuf>,
    #[arg(long, global = true)]
    tls_key: Option<PathBuf>,
    /// Generate and reuse a self-signed certificate for the public URL host.
    #[arg(long, global = true)]
    tls_self_signed: bool,
    /// Request and renew a certificate for this domain with ACME TLS-ALPN-01.
    #[arg(long, global = true, value_name = "DOMAIN")]
    acme_domain: Option<String>,
    /// Contact email for the ACME account.
    #[arg(long, global = true, value_name = "EMAIL")]
    acme_email: Option<String>,
    /// ACME directory URL. Defaults to Let's Encrypt production.
    #[arg(long, global = true, value_name = "URL")]
    acme_directory: Option<String>,
    #[arg(long, global = true)]
    relay_bytes_per_second: Option<u64>,
    #[arg(long, global = true)]
    web_root: Option<PathBuf>,
    #[arg(long, global = true)]
    guest_download_url: Option<String>,
    /// File containing the bearer token for the platform API.
    #[arg(long, global = true)]
    platform_token_file: Option<PathBuf>,
    /// Days to keep historical records and offline device addresses. Also set by KD_RETENTION_DAYS.
    #[arg(long, global = true, value_name = "DAYS")]
    retention_days: Option<NonZeroU32>,
    /// Comma-separated CIDRs allowed to administer the server without QR sign-in.
    #[arg(long, global = true, value_delimiter = ',')]
    admin_allowlist: Vec<IpNet>,
    /// Comma-separated CIDRs of reverse proxies trusted to report client IPs.
    #[arg(long, global = true, value_delimiter = ',')]
    trusted_proxies: Vec<IpNet>,
}

/// Local server commands.
#[derive(Debug, Subcommand)]
pub enum Command {
    Key {
        #[command(subcommand)]
        command: KeyCommand,
    },
    Admin {
        #[command(subcommand)]
        command: AdminCommand,
    },
}

/// Manage administrators in the local data directory.
#[derive(Debug, Subcommand)]
pub enum AdminCommand {
    /// Create an administrator. The password can be supplied on standard input.
    Create {
        #[arg(long)]
        username: String,
        #[arg(long)]
        password: Option<String>,
        /// Generate a password and print it with a one-time sign-in link.
        #[arg(long, conflicts_with = "password")]
        generate_password: bool,
    },
    /// Allow a default-tenant administrator to start two-step verification setup for 30 minutes.
    AllowTwoStepSetup {
        #[arg(long)]
        username: String,
    },
    /// Print a one-time sign-in link for an active default-tenant administrator.
    LoginLink {
        #[arg(long)]
        username: String,
    },
}

/// Displays the existing public identity.
#[derive(Debug, Subcommand)]
pub enum KeyCommand {
    Show,
}

impl Cli {
    /// Merges optional TOML, environment, and explicit command-line settings.
    pub fn configuration(&self) -> Result<Config> {
        let mut config = self
            .config
            .as_ref()
            .map(Config::from_file)
            .transpose()?
            .unwrap_or_default();
        let values = &self.overrides;
        if let Some(value) = &values.data_dir {
            config.data_dir.clone_from(value);
        }
        if let Some(value) = values.http_listen {
            config.http_listen = value;
        }
        if let Some(value) = values.quic_listen {
            config.quic_listen = Some(value);
        }
        if let Some(value) = &values.public_url {
            config.public_url.clone_from(value);
        }
        if let Some(value) = &values.public_quic_address {
            config.public_quic_address = Some(value.clone());
        }
        if let Some(value) = &values.tls_cert {
            config.tls_cert = Some(value.clone());
        }
        if let Some(value) = &values.tls_key {
            config.tls_key = Some(value.clone());
        }
        config.tls_self_signed |= values.tls_self_signed;
        if let Some(value) = &values.acme_domain {
            config.acme_domain = Some(value.clone());
        }
        if let Some(value) = &values.acme_email {
            config.acme_email = Some(value.clone());
        }
        if let Some(value) = &values.acme_directory {
            config.acme_directory = Some(value.clone());
        }
        if let Some(value) = values.relay_bytes_per_second {
            config.relay_bytes_per_second = value;
        }
        if let Some(value) = &values.web_root {
            config.web_root = Some(value.clone());
        }
        if let Some(value) = &values.guest_download_url {
            config.guest_download_url = Some(value.clone());
        }
        if let Some(value) = &values.platform_token_file {
            config.platform_token_file = Some(value.clone());
        }
        if let Some(value) = values.retention_days {
            config.retention_days = Some(value);
        } else if let Some(value) = std::env::var_os("KD_RETENTION_DAYS") {
            config.retention_days = Some(
                value
                    .to_str()
                    .and_then(|value| value.parse().ok())
                    .context("KD_RETENTION_DAYS must be a positive integer")?,
            );
        }
        if !values.admin_allowlist.is_empty() {
            config.admin_allowlist.clone_from(&values.admin_allowlist);
        }
        if !values.trusted_proxies.is_empty() {
            config.trusted_proxies.clone_from(&values.trusted_proxies);
        }
        config.validate()?;
        Ok(config)
    }
}

pub(crate) fn validate_issuer(issuer: &TrustedIssuer) -> Result<()> {
    ensure!(
        !issuer.issuer.is_empty() && issuer.issuer.len() <= 512,
        "invalid issuer"
    );
    ensure!(
        !issuer.audience.is_empty() && issuer.audience.len() <= 512,
        "invalid audience"
    );
    validate_http_url(&issuer.jwks_url)
}

pub(crate) fn validate_http_url(value: &str) -> Result<()> {
    let url = reqwest::Url::parse(value).context("invalid HTTP URL")?;
    ensure!(
        url.username().is_empty() && url.password().is_none() && url.fragment().is_none(),
        "URL must not contain credentials or a fragment"
    );
    let loopback = url.host_str().is_some_and(|host| {
        host.parse::<std::net::IpAddr>()
            .is_ok_and(|ip| ip.is_loopback())
    });
    ensure!(
        url.scheme() == "https" || (url.scheme() == "http" && loopback),
        "use HTTPS, or HTTP on a literal loopback address"
    );
    ensure!(url.host_str().is_some(), "missing HTTP host");
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cli_overrides_file_values_and_rejects_bad_origins() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("server.toml");
        std::fs::write(
            &file,
            "http_listen = '127.0.0.1:8081'\nrelay_bytes_per_second = 100\n",
        )
        .unwrap();
        let cli = Cli::try_parse_from([
            "kubedesk-server",
            "--config",
            file.to_str().unwrap(),
            "--relay-bytes-per-second",
            "200",
        ])
        .unwrap();
        let config = cli.configuration().unwrap();
        assert_eq!(config.http_listen.port(), 8081);
        assert_eq!(config.relay_bytes_per_second, 200);
        for url in [
            "ftp://example.com",
            "https://example.com/path",
            "https://name@example.com",
            "https://example.com/#fragment",
        ] {
            assert!(
                Config {
                    public_url: url.into(),
                    ..Config::default()
                }
                .validate()
                .is_err()
            );
        }
    }

    #[test]
    fn tls_modes_are_exclusive_after_merging_cli_and_toml() {
        let manual = "tls_cert = 'cert.pem'\ntls_key = 'key.pem'";
        let self_signed = "tls_self_signed = true";
        let acme = "acme_domain = 'example.com'\nacme_email = 'admin@example.com'";
        for settings in ["", manual, self_signed, acme] {
            toml::from_str::<Config>(settings)
                .unwrap()
                .validate()
                .unwrap();
        }
        for settings in [
            [manual, self_signed].join("\n"),
            [acme, manual].join("\n"),
            [self_signed, acme].join("\n"),
            [manual, self_signed, acme].join("\n"),
        ] {
            let error = toml::from_str::<Config>(&settings)
                .unwrap()
                .validate()
                .unwrap_err();
            assert!(error.to_string().contains("mutually exclusive"));
        }
        for settings in [
            "tls_cert = 'cert.pem'",
            "acme_domain = 'example.com'",
            "acme_email = 'admin@example.com'",
            "acme_directory = 'https://example.com/directory'",
            "acme_domain = '*.example.com'\nacme_email = 'admin@example.com'",
            "acme_domain = '192.0.2.1'\nacme_email = 'admin@example.com'",
        ] {
            assert!(
                toml::from_str::<Config>(settings)
                    .unwrap()
                    .validate()
                    .is_err()
            );
        }
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("server.toml");
        std::fs::write(
            &path,
            format!("{acme}\nacme_directory = 'https://example.com/directory'\n"),
        )
        .unwrap();
        let cli = Cli::try_parse_from([
            "kubedesk-server",
            "--config",
            path.to_str().unwrap(),
            "--acme-domain",
            "login.example.com",
            "--acme-email",
            "ops@example.com",
            "--acme-directory",
            "https://example.com/dir",
        ])
        .unwrap();
        let config = cli.configuration().unwrap();
        assert_eq!(config.acme_domain.as_deref(), Some("login.example.com"));
        assert_eq!(config.acme_email.as_deref(), Some("ops@example.com"));
        assert_eq!(
            config.acme_directory.as_deref(),
            Some("https://example.com/dir")
        );
        let cli = Cli::try_parse_from([
            "kubedesk-server",
            "--config",
            path.to_str().unwrap(),
            "--tls-self-signed",
        ])
        .unwrap();
        assert!(
            cli.configuration()
                .unwrap_err()
                .to_string()
                .contains("mutually exclusive")
        );
    }

    #[test]
    fn platform_token_path_accepts_toml_and_cli_override() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("server.toml");
        std::fs::write(&file, "platform_token_file = 'token.txt'\n").unwrap();
        assert_eq!(
            Config::from_file(&file).unwrap().platform_token_file,
            Some("token.txt".into())
        );
        let cli = Cli::try_parse_from([
            "kubedesk-server",
            "--config",
            file.to_str().unwrap(),
            "--platform-token-file",
            "platform.txt",
        ])
        .unwrap();
        assert_eq!(
            cli.configuration().unwrap().platform_token_file,
            Some("platform.txt".into())
        );
    }

    #[test]
    fn retention_accepts_positive_days_and_cli_overrides_toml() {
        assert_eq!(Config::default().retention_days, None);
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("server.toml");
        std::fs::write(&file, "retention_days = 90\n").unwrap();
        assert_eq!(
            Config::from_file(&file).unwrap().retention_days,
            NonZeroU32::new(90)
        );
        let cli = Cli::try_parse_from([
            "kubedesk-server",
            "--config",
            file.to_str().unwrap(),
            "--retention-days",
            "30",
        ])
        .unwrap();
        assert_eq!(
            cli.configuration().unwrap().retention_days,
            NonZeroU32::new(30)
        );
        assert!(Cli::try_parse_from(["kubedesk-server", "--retention-days", "0"]).is_err());
        assert!(toml::from_str::<Config>("retention_days = 0").is_err());
    }

    #[test]
    fn cidr_lists_are_validated_and_cli_replaces_file_values() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("server.toml");
        std::fs::write(
            &file,
            "admin_allowlist = []\ntrusted_proxies = ['192.0.2.20/32']\n",
        )
        .unwrap();
        let config = Config::from_file(&file).unwrap();
        assert!(config.admin_allowlist.is_empty());
        assert_eq!(config.trusted_proxies, ["192.0.2.20/32".parse().unwrap()]);

        let config = Cli::try_parse_from([
            "kubedesk-server",
            "--config",
            file.to_str().unwrap(),
            "--admin-allowlist",
            "192.0.2.0/24,::1/128",
            "--trusted-proxies",
            "127.0.0.1/32",
        ])
        .unwrap()
        .configuration()
        .unwrap();
        assert_eq!(
            config.admin_allowlist,
            ["192.0.2.0/24".parse().unwrap(), "::1/128".parse().unwrap()]
        );
        assert_eq!(config.trusted_proxies, ["127.0.0.1/32".parse().unwrap()]);
        assert!(
            Cli::try_parse_from(["kubedesk-server", "--trusted-proxies", "127.0.0.1/33"]).is_err()
        );
        assert!(toml::from_str::<Config>("admin_allowlist = ['::1/129']").is_err());
    }
}
