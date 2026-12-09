use std::path::{Path, PathBuf};

use anyhow::{Context, Result, ensure};
use serde::{Deserialize, Serialize};

/// Stable operating-system identifiers derived from the embedded brand.
#[derive(Debug, Serialize)]
pub struct Names {
    /// SCM identifier, independent of the executable filename.
    pub service: String,
    /// Service display label.
    pub display: String,
    /// Product-owned native-view registry subtree.
    pub install_key: String,
    /// Identifier of the UDP-only inbound firewall rule.
    pub firewall: String,
}

impl Default for Names {
    fn default() -> Self {
        let brand = kd_core::build_config();
        Self {
            service: format!("{}.agent", brand.application_id),
            display: format!("{} Agent", brand.product_name),
            install_key: format!("SOFTWARE\\{}\\Agent", brand.application_id),
            firewall: format!("{}.agent.udp", brand.application_id),
        }
    }
}

/// Administrator-managed service settings, stored beside the device identity.
#[derive(Debug, Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Settings {
    /// Local opt-in, confirmation and output-retention limits for AI agents.
    pub agent: kd_core::AgentPolicy,
    /// Optional restricted file root; absent uses the console user's home.
    pub file_root: Option<PathBuf>,
    /// Local voice permission ceiling for the Windows service; absent permits a per-call prompt.
    pub allow_voice: Option<bool>,
    /// Local camera permission ceiling for the Windows service.
    pub allow_camera: Option<bool>,
    /// Optional administrator-owned host preferences.
    pub host_security: kd_core::HostSecurityOverrides,
    /// Optional discovery address override.
    pub server: Option<String>,
    /// Optional SOCKS5 or HTTP CONNECT proxy for outgoing server traffic.
    #[serde(deserialize_with = "deserialize_proxy")]
    pub proxy: Option<kd_core::ProxyConfig>,
    /// Optional registration identifier.
    pub id: Option<String>,
    /// Administrator-owned incoming connection mode, including older boolean configurations.
    #[serde(default, deserialize_with = "deserialize_unattended")]
    pub unattended: Option<kd_core::ApprovalMode>,
    /// Enables the experimental DRM and uinput helper on Linux.
    pub drm_capture: bool,
}

fn deserialize_unattended<'de, D: serde::Deserializer<'de>>(
    source: D,
) -> Result<Option<kd_core::ApprovalMode>, D::Error> {
    #[derive(Deserialize)]
    #[serde(untagged)]
    enum Unattended {
        Mode(kd_core::ApprovalMode),
        Legacy(bool),
    }
    use kd_core::ApprovalMode;
    Ok(Some(match Unattended::deserialize(source)? {
        Unattended::Mode(mode) => mode,
        Unattended::Legacy(true) => ApprovalMode::FixedPasswordDirect,
        Unattended::Legacy(false) => ApprovalMode::AlwaysConfirm,
    }))
}

fn deserialize_proxy<'de, D: serde::Deserializer<'de>>(
    source: D,
) -> Result<Option<kd_core::ProxyConfig>, D::Error> {
    Option::<String>::deserialize(source)?
        .map(|url| url.parse())
        .transpose()
        .map_err(serde::de::Error::custom)
}

impl Settings {
    /// Reads administrator-managed settings, using safe defaults when absent.
    pub fn load(directory: &Path) -> Result<Self> {
        match std::fs::read_to_string(directory.join("agent.toml")) {
            Ok(text) => toml::from_str(&text)
                .map_err(|error| anyhow::anyhow!("parse agent.toml: {}", error.message())),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(Self::default()),
            Err(error) => Err(error).context("read agent.toml"),
        }
    }

    #[cfg(target_os = "linux")]
    pub(crate) fn set_drm_capture(directory: &Path, enabled: bool) -> Result<()> {
        use std::io::{ErrorKind, Write};
        let path = directory.join("agent.toml");
        let mut settings = match std::fs::read_to_string(&path) {
            Ok(text) => text
                .parse::<toml_edit::DocumentMut>()
                .context("parse agent.toml")?,
            Err(error) if error.kind() == ErrorKind::NotFound => toml_edit::DocumentMut::new(),
            Err(error) => return Err(error).context("read agent.toml"),
        };
        settings["drm_capture"] = toml_edit::value(enabled);
        let mut pending =
            tempfile::NamedTempFile::new_in(directory).context("create service settings file")?;
        pending
            .write_all(settings.to_string().as_bytes())
            .context("write service settings")?;
        pending
            .as_file()
            .sync_all()
            .context("sync service settings")?;
        pending.persist(path).context("replace service settings")?;
        if let Err(error) =
            std::fs::File::open(directory).and_then(|directory| directory.sync_all())
        {
            tracing::warn!(%error, "could not sync service settings directory");
        }
        Ok(())
    }
}

/// Quotes one argument according to the Windows command-line parsing rules.
pub fn quote_argument(value: &str) -> String {
    let mut out = String::from("\"");
    let mut slashes = 0;
    for ch in value.chars() {
        if ch == '\\' {
            slashes += 1;
            continue;
        }
        if ch == '"' {
            out.extend(std::iter::repeat_n('\\', slashes * 2 + 1));
        } else {
            out.extend(std::iter::repeat_n('\\', slashes));
        }
        out.push(ch);
        slashes = 0;
    }
    out.extend(std::iter::repeat_n('\\', slashes * 2));
    out.push('"');
    out
}

/// Arguments for a child process; no credentials or remote input enter this list.
pub fn child_arguments(tray: bool, pipe: &str, parent: u32) -> Vec<String> {
    vec![
        if tray { "--tray" } else { "--session-helper" }.into(),
        "--pipe".into(),
        pipe.into(),
        "--parent-pid".into(),
        parent.to_string(),
    ]
}

/// The persistent service data directory, with environment overrides resolved now.
pub fn data_directory(override_dir: Option<PathBuf>) -> Result<PathBuf> {
    let path = override_dir
        .map(Ok)
        .unwrap_or_else(|| kd_core::default_data_dir(true))?;
    Ok(std::path::absolute(path)?)
}

/// Rejects filesystem roots and unrelated files before changing directory ACLs.
pub fn require_dedicated_directory(directory: &Path, names: &[&str]) -> Result<()> {
    ensure!(
        directory.file_name().is_some(),
        "a dedicated application directory is required"
    );
    let entries = match std::fs::read_dir(directory) {
        Ok(entries) => entries,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(error).context("inspect application directory"),
    };
    for entry in entries {
        let entry = entry?;
        let name = entry.file_name().to_string_lossy().to_ascii_lowercase();
        ensure!(
            names.contains(&name.as_str()),
            "directory contains unrelated files: {}",
            directory.display()
        );
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn directory_validation_rejects_unrelated_data_without_changing_it() {
        let directory = tempfile::tempdir().unwrap();
        let file = directory.path().join("identity.key");
        std::fs::write(&file, b"preserved").unwrap();
        require_dedicated_directory(directory.path(), &["identity.key"]).unwrap();
        std::fs::create_dir(directory.path().join("documents")).unwrap();
        assert!(require_dedicated_directory(directory.path(), &["identity.key"]).is_err());
        assert_eq!(std::fs::read(file).unwrap(), b"preserved");
        assert!(
            require_dedicated_directory(directory.path().ancestors().last().unwrap(), &[]).is_err()
        );
    }

    #[test]
    fn helper_arguments_and_quoting_preserve_spaces_quotes_and_trailing_slashes() {
        assert_eq!(
            quote_argument("C:\\Program Files\\app.exe"),
            "\"C:\\Program Files\\app.exe\""
        );
        assert_eq!(quote_argument("a\"b\\"), "\"a\\\"b\\\\\"");
        assert_eq!(quote_argument(""), "\"\"");
        assert_eq!(
            child_arguments(false, r"\\.\pipe\example", 123),
            [
                "--session-helper",
                "--pipe",
                r"\\.\pipe\example",
                "--parent-pid",
                "123"
            ]
        );
        assert_eq!(child_arguments(true, "example", 1)[0], "--tray");
    }

    #[test]
    fn unattended_parses_modes_and_legacy_booleans() {
        use kd_core::ApprovalMode::*;
        for (value, expected) in [
            ("", None),
            ("unattended = true", Some(FixedPasswordDirect)),
            ("unattended = false", Some(AlwaysConfirm)),
            (
                "unattended = 'fixedPasswordDirect'",
                Some(FixedPasswordDirect),
            ),
            ("unattended = 'passwordDirect'", Some(PasswordDirect)),
            ("unattended = 'alwaysConfirm'", Some(AlwaysConfirm)),
        ] {
            assert_eq!(
                toml::from_str::<Settings>(value).unwrap().unattended,
                expected
            );
        }
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn drm_capture_is_opt_in_and_saves_alongside_existing_config() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        assert!(!Settings::load(dir.path()).unwrap().drm_capture);
        let path = dir.path().join("agent.toml");
        std::fs::write(&path, "# host settings\nunattended = true\n").unwrap();
        Settings::set_drm_capture(dir.path(), true).unwrap();
        let settings = Settings::load(dir.path()).unwrap();
        assert!(settings.drm_capture);
        assert_eq!(
            settings.unattended,
            Some(kd_core::ApprovalMode::FixedPasswordDirect)
        );
        assert!(
            std::fs::read_to_string(&path)
                .unwrap()
                .starts_with("# host settings")
        );
        assert_eq!(path.metadata().unwrap().permissions().mode() & 0o777, 0o600);
        Settings::set_drm_capture(dir.path(), false).unwrap();
        assert!(!Settings::load(dir.path()).unwrap().drm_capture);
    }

    #[test]
    fn service_proxy_urls_are_optional_and_validated() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("agent.toml");
        assert!(Settings::load(directory.path()).unwrap().proxy.is_none());
        std::fs::write(&path, "proxy = 'http://user:pass@127.0.0.1:3128'\n").unwrap();
        let settings = Settings::load(directory.path()).unwrap();
        assert!(settings.proxy.is_some());
        assert!(!format!("{settings:?}").contains("user:pass"));
        std::fs::write(path, "proxy = 'socks5://user:pass@127.0.0.1:0'\n").unwrap();
        let error = Settings::load(directory.path()).unwrap_err().to_string();
        assert!(error.contains("proxy configuration"));
        assert!(!error.contains("user:pass"));
    }
}
