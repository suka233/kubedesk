use std::{
    collections::BTreeSet,
    net::IpAddr,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use serde::{Deserialize, Serialize};
use tokio::time::Instant;

use crate::{Error, Node, Result, state::PasswordRecord};

/// Persisted host preferences and read-only administrative metadata.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase", deny_unknown_fields)]
pub struct HostSecuritySettings {
    /// Zero disables local inactivity expiry; otherwise 1 through 1440 minutes.
    pub idle_disconnect_minutes: u32,
    /// Literal IP addresses or CIDR networks; empty accepts any source.
    pub ip_allowlist: Vec<String>,
    /// Locks the desktop when its last input-authorized session ends.
    pub lock_on_session_end: bool,
    /// Prevents system and display sleep while a session is active.
    pub keep_awake: bool,
    /// Records outgoing encoded video locally.
    pub auto_record: bool,
    /// Empty selects the device data directory's recordings subdirectory.
    pub recording_directory: String,
    /// Enables the experimental virtual-display workspace in new macOS sessions.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub workspace_virtual_display: bool,
    /// Allows input-authorized controllers to add an experimental virtual display.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub allow_remote_virtual_displays: bool,
    /// Allows camera opens in sessions already authenticated without a local prompt.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub allow_unattended_camera: bool,
    /// Enables first-contact warnings and confirmation for recently set fixed passwords.
    /// A host snapshot shows the effective value when server policy manages this setting.
    #[serde(skip_serializing_if = "fraud_warnings_enabled")]
    pub fraud_warnings: bool,
    /// Read-only server inactivity policy, before intersection with local settings.
    pub server_idle_disconnect_minutes: u32,
    /// Read-only field names fixed by an administrator or server policy.
    pub managed: BTreeSet<String>,
}

impl Default for HostSecuritySettings {
    fn default() -> Self {
        Self {
            idle_disconnect_minutes: 0,
            ip_allowlist: Vec::new(),
            lock_on_session_end: false,
            keep_awake: false,
            auto_record: false,
            recording_directory: String::new(),
            workspace_virtual_display: false,
            allow_remote_virtual_displays: false,
            allow_unattended_camera: false,
            fraud_warnings: true,
            server_idle_disconnect_minutes: 0,
            managed: BTreeSet::new(),
        }
    }
}

fn fraud_warnings_enabled(enabled: &bool) -> bool {
    *enabled
}

/// Explicit administrator overrides. Omitted values remain editable.
#[derive(Clone, Debug, Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct HostSecurityOverrides {
    /// Optional inactivity ceiling.
    pub idle_disconnect_minutes: Option<u32>,
    /// Optional source restriction, including an explicitly empty list.
    pub ip_allowlist: Option<Vec<String>>,
    /// Optional lock preference.
    pub lock_on_session_end: Option<bool>,
    /// Optional sleep preference.
    pub keep_awake: Option<bool>,
    /// Optional local recording preference.
    pub auto_record: Option<bool>,
    /// Optional destination directory.
    pub recording_directory: Option<String>,
    /// Optional administrator override for controller-created virtual displays.
    pub allow_remote_virtual_displays: Option<bool>,
}

pub(crate) fn failure(code: &'static str, message: impl Into<String>) -> Error {
    Error::Settings {
        code,
        message: message.into(),
    }
}

impl HostSecurityOverrides {
    pub(crate) fn apply(&self, value: &mut HostSecuritySettings) {
        macro_rules! apply {
            ($field:ident, $name:literal) => {
                if let Some(setting) = &self.$field {
                    value.$field = setting.to_owned();
                    value.managed.insert($name.into());
                }
            };
        }
        apply!(idle_disconnect_minutes, "idleDisconnectMinutes");
        apply!(ip_allowlist, "ipAllowlist");
        apply!(lock_on_session_end, "lockOnSessionEnd");
        apply!(keep_awake, "keepAwake");
        apply!(auto_record, "autoRecord");
        apply!(recording_directory, "recordingDirectory");
        apply!(allow_remote_virtual_displays, "allowRemoteVirtualDisplays");
    }
}

fn network(value: &str) -> Option<(IpAddr, u32)> {
    let (address, prefix) = match value.split_once('/') {
        Some((address, prefix)) => (
            address.parse::<IpAddr>().ok()?,
            Some(prefix.parse::<u32>().ok()?),
        ),
        None => (value.parse::<IpAddr>().ok()?, None),
    };
    let width = if address.is_ipv4() { 32 } else { 128 };
    let prefix = prefix.unwrap_or(width);
    if prefix > width {
        return None;
    }
    if let IpAddr::V6(v6) = address
        && prefix >= 96
        && let Some(v4) = v6.to_ipv4_mapped()
    {
        return Some((IpAddr::V4(v4), prefix - 96));
    }
    Some((address, prefix))
}

impl HostSecuritySettings {
    pub(crate) fn with_policy(&self, policy: &crate::policy::EffectivePolicy) -> Self {
        let mut settings = self.clone();
        settings.server_idle_disconnect_minutes = policy.server_idle_disconnect_minutes;
        if policy.require_approval {
            settings.managed.insert("approvalMode".into());
        }
        if !policy.fraud_warnings {
            settings.fraud_warnings = false;
            settings.managed.insert("fraudWarnings".into());
        }
        settings
    }

    /// Validates editable fields at the local configuration boundary.
    pub fn validate(&self) -> Result<()> {
        if self.idle_disconnect_minutes > 1440 {
            return Err(failure(
                "invalid_argument",
                "idleDisconnectMinutes must be 0 through 1440",
            ));
        }
        if self.ip_allowlist.len() > 256
            || self
                .ip_allowlist
                .iter()
                .any(|entry| network(entry).is_none())
        {
            return Err(failure(
                "invalid_argument",
                "ipAllowlist must contain IP addresses or CIDR networks",
            ));
        }
        if self.recording_directory.contains('\0') {
            return Err(failure(
                "invalid_argument",
                "recordingDirectory contains a null character",
            ));
        }
        Ok(())
    }

    /// Fails closed when a restricted connection lacks a trusted source address.
    pub fn allows(&self, source: Option<IpAddr>) -> bool {
        if self.ip_allowlist.is_empty() {
            return true;
        }
        let Some(source) = source.map(|ip| match ip {
            IpAddr::V6(ip) => ip
                .to_ipv4_mapped()
                .map(IpAddr::V4)
                .unwrap_or(IpAddr::V6(ip)),
            ip => ip,
        }) else {
            return false;
        };
        self.ip_allowlist
            .iter()
            .any(|entry| match (network(entry), source) {
                (Some((IpAddr::V4(address), prefix)), IpAddr::V4(source)) => {
                    let mask = u32::MAX.checked_shl(32 - prefix).unwrap_or(0);
                    u32::from(address) & mask == u32::from(source) & mask
                }
                (Some((IpAddr::V6(address), prefix)), IpAddr::V6(source)) => {
                    let mask = u128::MAX.checked_shl(128 - prefix).unwrap_or(0);
                    u128::from(address) & mask == u128::from(source) & mask
                }
                _ => false,
            })
    }

    pub(crate) fn check_managed(&self, next: &Self) -> Result<()> {
        for (name, changed) in [
            (
                "idleDisconnectMinutes",
                self.idle_disconnect_minutes != next.idle_disconnect_minutes,
            ),
            ("ipAllowlist", self.ip_allowlist != next.ip_allowlist),
            (
                "lockOnSessionEnd",
                self.lock_on_session_end != next.lock_on_session_end,
            ),
            ("keepAwake", self.keep_awake != next.keep_awake),
            ("autoRecord", self.auto_record != next.auto_record),
            (
                "recordingDirectory",
                self.recording_directory != next.recording_directory,
            ),
            (
                "workspaceVirtualDisplay",
                self.workspace_virtual_display != next.workspace_virtual_display,
            ),
            (
                "allowRemoteVirtualDisplays",
                self.allow_remote_virtual_displays != next.allow_remote_virtual_displays,
            ),
            (
                "allowUnattendedCamera",
                self.allow_unattended_camera != next.allow_unattended_camera,
            ),
            ("fraudWarnings", self.fraud_warnings != next.fraud_warnings),
        ] {
            if changed && self.managed.contains(name) {
                return Err(failure("managed", name));
            }
        }
        Ok(())
    }
}

#[derive(Default)]
pub(crate) struct SettingsLock {
    unlock: Option<SettingsUnlock>,
    failures: u8,
    blocked_until: Option<Instant>,
    pin_revision: u64,
}

#[derive(Clone, Copy)]
struct SettingsUnlock {
    until: Instant,
    until_ms: u64,
}

impl SettingsLock {
    fn active_unlock(&self) -> Option<SettingsUnlock> {
        self.unlock.filter(|unlock| unlock.until > Instant::now())
    }
}

/// Current local PIN authorization as observed by the host panel.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct SettingsLockState {
    /// Whether a PIN has been set.
    pub has_pin: bool,
    /// Whether changes to protected settings require verification.
    pub locked: bool,
    /// Temporary unlock deadline in milliseconds since the Unix epoch.
    pub unlocked_until_ms: Option<u64>,
    /// Increments on every successful PIN write within this process.
    pub pin_revision: u64,
}

/// An opaque, process-local unlock used when rebuilding the same device node.
/// It preserves the original deadline and cannot authorize a different PIN or identity.
pub struct SettingsAuthorization {
    unlock: SettingsUnlock,
    salt: [u8; 16],
    identity: [u8; 32],
}

impl Node {
    /// Retains the current unlock across an in-process node reconfiguration.
    pub fn settings_authorization(&self) -> Result<Option<SettingsAuthorization>> {
        let lock = self.settings_lock.lock().expect("settings lock poisoned");
        let Some(unlock) = lock.active_unlock() else {
            return Ok(None);
        };
        let state = self.state.lock().expect("state poisoned");
        let Some(record) = &state.settings.settings_pin else {
            return Ok(None);
        };
        Ok(Some(SettingsAuthorization {
            unlock,
            salt: *record.verifier()?.salt(),
            identity: self.identity.public_identity().to_bytes(),
        }))
    }
    /// Restores an unexpired unlock only for the original identity and salted PIN.
    pub fn resume_settings_authorization(
        &self,
        authorization: SettingsAuthorization,
    ) -> Result<()> {
        if authorization.unlock.until <= Instant::now()
            || authorization.identity != self.identity.public_identity().to_bytes()
        {
            return Ok(());
        }
        let mut lock = self.settings_lock.lock().expect("settings lock poisoned");
        let state = self.state.lock().expect("state poisoned");
        let matches = state
            .settings
            .settings_pin
            .as_ref()
            .map(|record| {
                record
                    .verifier()
                    .map(|verifier| *verifier.salt() == authorization.salt)
            })
            .transpose()?
            .unwrap_or(false);
        if matches {
            lock.unlock = Some(authorization.unlock);
        }
        Ok(())
    }
    /// Saved host security preferences, before any live server policy is applied.
    pub fn stored_host_security(&self) -> HostSecuritySettings {
        self.state
            .lock()
            .expect("state poisoned")
            .settings
            .host_security
            .clone()
    }

    /// Whether a salted settings PIN is configured.
    pub fn has_settings_pin(&self) -> bool {
        self.state
            .lock()
            .expect("state poisoned")
            .settings
            .settings_pin
            .is_some()
    }
    /// Whether protected settings currently require PIN verification.
    pub fn settings_locked(&self) -> bool {
        self.settings_lock_state().locked
    }
    /// Reports PIN presence and the authoritative temporary unlock deadline together.
    pub fn settings_lock_state(&self) -> SettingsLockState {
        let lock = self.settings_lock.lock().expect("settings lock poisoned");
        let has_pin = self.has_settings_pin();
        let unlocked_until_ms = if has_pin {
            lock.active_unlock().map(|unlock| unlock.until_ms)
        } else {
            None
        };
        SettingsLockState {
            has_pin,
            locked: has_pin && unlocked_until_ms.is_none(),
            unlocked_until_ms,
            pin_revision: lock.pin_revision,
        }
    }
    /// Checks the local settings gate without exposing its verifier.
    pub fn require_settings_unlocked(&self) -> Result<()> {
        if self.settings_locked() {
            Err(failure("settings_locked", "Unlock settings first"))
        } else {
            Ok(())
        }
    }
    /// Ends the current temporary settings unlock.
    pub fn lock_settings(&self) {
        self.settings_lock
            .lock()
            .expect("settings lock poisoned")
            .unlock = None;
    }
    /// Verifies the PIN, granting five minutes or imposing a one-minute retry delay.
    pub fn unlock_settings(&self, pin: &str) -> Result<()> {
        let mut lock = self.settings_lock.lock().expect("settings lock poisoned");
        let now = Instant::now();
        if lock.blocked_until.is_some_and(|until| now < until) {
            return Err(failure("rate_limited", "Try again in 60 seconds"));
        }
        if lock.blocked_until.take().is_some() {
            lock.failures = 0;
        }
        let state = self.state.lock().expect("state poisoned");
        let Some(record) = &state.settings.settings_pin else {
            return Ok(());
        };
        if !record.verifier()?.verify(pin.as_bytes())? {
            lock.failures += 1;
            if lock.failures >= 5 {
                lock.blocked_until = Some(Instant::now() + Duration::from_secs(60));
                return Err(failure("rate_limited", "Try again in 60 seconds"));
            }
            return Err(failure("wrong_password", "Incorrect settings PIN"));
        }
        lock.failures = 0;
        let duration = Duration::from_secs(300);
        lock.unlock = Some(SettingsUnlock {
            until: Instant::now() + duration,
            until_ms: (SystemTime::now() + duration)
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_millis() as u64,
        });
        Ok(())
    }
    /// Stores a salted Argon2id verifier, or removes it after local unlock.
    pub fn set_settings_pin(&self, pin: Option<&str>) -> Result<()> {
        let mut lock = self.settings_lock.lock().expect("settings lock poisoned");
        if self.has_settings_pin() && lock.active_unlock().is_none() {
            return Err(failure("settings_locked", "Unlock settings first"));
        }
        if pin.is_some_and(|pin| {
            !(4..=12).contains(&pin.len()) || !pin.bytes().all(|c| c.is_ascii_digit())
        }) {
            return Err(failure(
                "invalid_argument",
                "PIN must contain 4 through 12 digits",
            ));
        }
        let verifier = pin
            .map(|pin| kd_crypto::PasswordVerifier::new(pin.as_bytes()))
            .transpose()?;
        self.state.update(|settings| {
            settings.settings_pin = verifier.as_ref().map(PasswordRecord::from_verifier);
        })?;
        lock.unlock = None;
        lock.pin_revision += 1;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test(start_paused = true)]
    async fn rebuilding_the_native_node_preserves_only_the_original_unlock_deadline() {
        let directory = tempfile::tempdir().unwrap();
        let open = || {
            Node::new(crate::NodeConfig {
                data_dir: Some(directory.path().into()),
                server: Some(String::new()),
                ..Default::default()
            })
            .unwrap()
        };
        let node = open();
        node.set_settings_pin(Some("1234")).unwrap();
        node.unlock_settings("1234").unwrap();
        let deadline = node.settings_lock_state().unlocked_until_ms.unwrap();
        let authorization = node.settings_authorization().unwrap().unwrap();
        tokio::time::advance(Duration::from_secs(200)).await;
        drop(node);
        let node = open();
        assert!(node.settings_locked());
        node.resume_settings_authorization(authorization).unwrap();
        assert!(!node.settings_locked());
        assert_eq!(node.settings_lock_state().unlocked_until_ms, Some(deadline));
        let stale = node.settings_authorization().unwrap().unwrap();
        node.set_settings_pin(Some("5678")).unwrap();
        node.resume_settings_authorization(stale).unwrap();
        assert!(node.settings_locked());
        node.unlock_settings("5678").unwrap();
        let authorization = node.settings_authorization().unwrap().unwrap();
        drop(node);
        tokio::time::advance(Duration::from_secs(300)).await;
        let node = open();
        node.resume_settings_authorization(authorization).unwrap();
        assert!(node.settings_locked());
    }
    #[test]
    fn whitelist_covers_families_boundaries_and_missing_old_server_metadata() {
        let mut settings = HostSecuritySettings::default();
        assert!(settings.allows(None));
        settings.ip_allowlist = vec![
            "192.0.2.128/25".into(),
            "2001:db8:1::/48".into(),
            "127.0.0.1".into(),
        ];
        settings.validate().unwrap();
        for ip in [
            "192.0.2.128",
            "192.0.2.255",
            "2001:db8:1::1",
            "127.0.0.1",
            "::ffff:192.0.2.129",
        ] {
            assert!(settings.allows(Some(ip.parse().unwrap())));
        }
        for ip in ["192.0.2.1", "2001:db8:2::1", "::1"] {
            assert!(!settings.allows(Some(ip.parse().unwrap())));
        }
        assert!(!settings.allows(None));
        settings.ip_allowlist = vec!["192.0.2.1/33".into()];
        assert!(settings.validate().is_err());
    }
    #[tokio::test(start_paused = true)]
    async fn pin_expires_throttles_and_restarts_locked() {
        let dir = tempfile::tempdir().unwrap();
        let node = Node::new(crate::NodeConfig {
            data_dir: Some(dir.path().into()),
            server: Some(String::new()),
            ..Default::default()
        })
        .unwrap();
        node.set_settings_pin(Some("1234")).unwrap();
        assert!(node.settings_locked());
        assert_eq!(node.settings_lock_state().pin_revision, 1);
        assert!(node.set_settings_pin(None).is_err());
        for _ in 0..4 {
            assert!(matches!(
                node.unlock_settings("0000"),
                Err(Error::Settings {
                    code: "wrong_password",
                    ..
                })
            ));
        }
        assert!(matches!(
            node.unlock_settings("0000"),
            Err(Error::Settings {
                code: "rate_limited",
                ..
            })
        ));
        assert!(node.unlock_settings("1234").is_err());
        tokio::time::advance(Duration::from_secs(60)).await;
        let before = SystemTime::now().duration_since(UNIX_EPOCH).unwrap();
        node.unlock_settings("1234").unwrap();
        let after = SystemTime::now().duration_since(UNIX_EPOCH).unwrap();
        assert!(!node.settings_locked());
        let deadline = node.settings_lock_state().unlocked_until_ms.unwrap() as u128;
        assert!((before.as_millis() + 300_000..=after.as_millis() + 300_000).contains(&deadline));
        tokio::time::advance(Duration::from_secs(299)).await;
        assert!(!node.settings_locked());
        assert_eq!(
            node.settings_lock_state().unlocked_until_ms,
            Some(deadline as u64)
        );
        tokio::time::advance(Duration::from_secs(1)).await;
        assert!(node.settings_locked());
        assert_eq!(node.settings_lock_state().unlocked_until_ms, None);
        node.unlock_settings("1234").unwrap();
        node.lock_settings();
        assert!(node.settings_locked());
        let persisted: toml::Value =
            toml::from_str(&std::fs::read_to_string(dir.path().join("settings.toml")).unwrap())
                .unwrap();
        assert_eq!(
            persisted["settings_pin"]["salt"].as_array().unwrap().len(),
            16
        );
        assert_eq!(
            persisted["settings_pin"]["hash"].as_array().unwrap().len(),
            32
        );
        drop(node);
        let node = Node::new(crate::NodeConfig {
            data_dir: Some(dir.path().into()),
            server: Some(String::new()),
            ..Default::default()
        })
        .unwrap();
        assert!(node.has_settings_pin());
        assert!(node.settings_locked());
    }
}

#[cfg(feature = "assist")]
#[derive(Default)]
pub(crate) struct SessionPresence {
    sessions: std::collections::HashMap<String, bool>,
}
#[cfg(feature = "assist")]
impl SessionPresence {
    pub fn start(&mut self, id: &str, input: bool) {
        self.sessions.insert(id.into(), input);
    }
    pub fn end(&mut self, id: &str) -> bool {
        self.sessions.remove(id).unwrap_or(false) && !self.sessions.values().any(|input| *input)
    }
    pub fn keep_awake(&self, enabled: bool) -> bool {
        enabled && !self.sessions.is_empty()
    }
}

#[cfg(feature = "assist")]
pub(crate) async fn manage_keep_awake(
    mut enabled: tokio::sync::watch::Receiver<bool>,
    events: tokio::sync::broadcast::Sender<crate::HostEvent>,
) {
    let mut awake = None;
    while enabled.changed().await.is_ok() {
        let desired = *enabled.borrow_and_update();
        if desired && awake.is_none() {
            match tokio::task::spawn_blocking(kd_assist::system::KeepAwake::acquire).await {
                Ok(Ok(inhibitor)) => awake = Some(inhibitor),
                Ok(Err(error)) => {
                    tracing::warn!(%error, "could not keep the host awake");
                    let _ = events.send(crate::HostEvent::Error(error.to_string()));
                }
                Err(error) => tracing::warn!(%error, "keep-awake worker failed"),
            }
        } else if !desired && let Some(inhibitor) = awake.take() {
            let _ = tokio::task::spawn_blocking(move || drop(inhibitor)).await;
        }
    }
    if let Some(inhibitor) = awake {
        let _ = tokio::task::spawn_blocking(move || drop(inhibitor)).await;
    }
}

#[cfg(feature = "recording")]
pub(crate) async fn recording(
    node: &Node,
    settings: &HostSecuritySettings,
) -> Result<Option<kd_session::runtime::RecordingFile>> {
    if !settings.auto_record {
        return Ok(None);
    }
    let private = settings.recording_directory.is_empty();
    let directory = if private {
        node.data_dir().join("recordings")
    } else {
        std::path::PathBuf::from(&settings.recording_directory)
    };
    tokio::task::spawn_blocking(move || {
        if private {
            crate::prepare_data_directory(&directory, false)?;
        } else {
            std::fs::create_dir_all(&directory)?;
        }
        let mut nonce = [0u8; 8];
        getrandom::getrandom(&mut nonce)
            .map_err(|_| Error::Configuration("recording name unavailable".into()))?;
        let path = directory.join(format!("session-{:016x}", u64::from_le_bytes(nonce)));
        Ok(Some(kd_session::runtime::RecordingFile::create(path)?))
    })
    .await
    .map_err(std::io::Error::other)?
}
