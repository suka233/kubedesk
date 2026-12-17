use std::{
    collections::BTreeMap,
    fs::{File, OpenOptions},
    io::Write,
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    time::SystemTime,
};

use kd_crypto::{
    DeviceIdentity, JsonKnownPeers, KnownPeers, PasswordParams, PasswordVerifier, PublicIdentity,
};
use serde::{Deserialize, Serialize};

use crate::{Error, Result};

#[cfg(windows)]
mod windows_private;

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(default, deny_unknown_fields)]
pub(crate) struct Settings {
    pub device_name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub device_name_custom: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub approval_mode: Option<crate::ApprovalMode>,
    pub last_server: Option<String>,
    pub registrations: BTreeMap<String, String>,
    pub server_pins: BTreeMap<String, [u8; 32]>,
    pub fixed_password: Option<PasswordRecord>,
    pub settings_pin: Option<PasswordRecord>,
    pub host_security: crate::HostSecuritySettings,
    pub wake_devices: BTreeMap<String, Vec<[u8; 6]>>,
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub workspace_zoom: BTreeMap<String, BTreeMap<String, i32>>,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub cast_trusted_direct: bool,
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub cast_trusted_devices: BTreeMap<String, [u8; 32]>,
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub second_screen: BTreeMap<String, crate::second_screen::Preference>,
}

#[derive(Clone, Deserialize, Serialize)]
pub(crate) struct PasswordRecord {
    salt: [u8; 16],
    hash: [u8; 32],
    memory_kib: u32,
    iterations: u32,
    parallelism: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub set_at: Option<SystemTime>,
}

impl PasswordRecord {
    pub fn from_verifier(verifier: &PasswordVerifier) -> Self {
        let params = verifier.params();
        Self {
            salt: *verifier.salt(),
            hash: *verifier.export_hash(),
            memory_kib: params.memory_kib(),
            iterations: params.iterations(),
            parallelism: params.parallelism(),
            set_at: None,
        }
    }

    pub fn verifier(&self) -> Result<PasswordVerifier> {
        Ok(PasswordVerifier::from_parts(
            self.salt,
            PasswordParams::new(self.memory_kib, self.iterations, self.parallelism)?,
            self.hash,
        )?)
    }
}

impl Drop for PasswordRecord {
    fn drop(&mut self) {
        use zeroize::Zeroize;
        self.hash.zeroize();
    }
}

pub(crate) struct State {
    pub dir: PathBuf,
    pub settings: Settings,
    _lock: File,
}

pub(crate) struct SharedState {
    current: std::sync::Mutex<State>,
    writer: std::sync::Mutex<()>,
}

impl SharedState {
    pub(crate) fn new(state: State) -> Self {
        Self {
            current: std::sync::Mutex::new(state),
            writer: std::sync::Mutex::new(()),
        }
    }

    pub(crate) fn lock(&self) -> std::sync::LockResult<std::sync::MutexGuard<'_, State>> {
        self.current.lock()
    }

    pub(crate) fn update(&self, edit: impl FnOnce(&mut Settings)) -> Result<()> {
        self.update_and_publish(edit, || {})
    }

    pub(crate) fn update_and_publish(
        &self,
        edit: impl FnOnce(&mut Settings),
        publish: impl FnOnce(),
    ) -> Result<()> {
        use kd_session::runtime::{RuntimeOperation, in_runtime_operation};

        in_runtime_operation(RuntimeOperation::LocalState, || {
            // Serialize writers while readers continue to see the last committed settings.
            let _writer = self.writer.lock().expect("settings writer poisoned");
            let (dir, mut settings) = {
                let state = self.lock().expect("state poisoned");
                (state.dir.clone(), state.settings.clone())
            };
            edit(&mut settings);
            State::save_settings(&dir, &settings)?;
            self.lock().expect("state poisoned").settings = settings;
            publish();
            Ok(())
        })
    }
}

impl State {
    pub fn open(dir: PathBuf, service: bool) -> Result<(Self, DeviceIdentity, JsonKnownPeers)> {
        std::fs::create_dir_all(&dir)?;
        private_directory(&dir, service)?;
        #[cfg(windows)]
        for name in [
            "identity.key",
            "settings.toml",
            "known-peers.json",
            "state.lock",
        ] {
            let path = dir.join(name);
            if path.exists() {
                windows_private::protect_state_file(&path, service)?;
            }
        }
        let lock = private_options()
            .create(true)
            .truncate(false)
            .open(dir.join("state.lock"))?;
        lock_state(&lock).map_err(|error| {
            Error::Configuration(format!("data directory is already in use: {error}"))
        })?;
        let legacy_dir = dir.join("embedding");
        let nested_legacy = legacy_dir.join("embedding.json").exists()
            || legacy_dir.join("embedding-peers.json").exists()
            || legacy_dir.join("identity.key").exists();
        let _legacy_lock = if nested_legacy {
            let file = private_options()
                .create(true)
                .truncate(false)
                .open(legacy_dir.join("state.lock"))?;
            lock_state(&file).map_err(|error| {
                Error::Configuration(format!("legacy data directory is already in use: {error}"))
            })?;
            Some(file)
        } else {
            None
        };
        let path = dir.join("identity.key");
        let identity = if path.exists() {
            DeviceIdentity::read_file(&path)?
        } else if nested_legacy {
            let identity = DeviceIdentity::read_file(legacy_dir.join("identity.key"))?;
            identity.write_file(&path)?;
            identity
        } else {
            let identity = DeviceIdentity::generate()?;
            identity.write_file(&path)?;
            identity
        };
        if nested_legacy
            && DeviceIdentity::read_file(legacy_dir.join("identity.key"))?.public_identity()
                != identity.public_identity()
        {
            return Err(Error::Configuration(
                "conflicting legacy device identity".into(),
            ));
        }
        let settings_path = if !dir.join("settings.toml").exists() && nested_legacy {
            legacy_dir.join("settings.toml")
        } else {
            dir.join("settings.toml")
        };
        let settings = match std::fs::read_to_string(settings_path) {
            Ok(text) => {
                toml::from_str(&text).map_err(|error| Error::Configuration(error.to_string()))?
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Settings::default(),
            Err(error) => return Err(error.into()),
        };
        let mut peers = JsonKnownPeers::open(dir.join("known-peers.json"))?;
        let mut state = Self {
            dir,
            settings,
            _lock: lock,
        };
        let source = state.dir.clone();
        state.migrate_embedding(&source, &mut peers)?;
        if nested_legacy {
            state.migrate_embedding(&legacy_dir, &mut peers)?;
            state.save()?;
            // Keep the old directory lock through the last source deletion.
            for name in ["identity.key", "settings.toml"] {
                match std::fs::remove_file(legacy_dir.join(name)) {
                    Ok(()) => {}
                    Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
                    Err(error) => return Err(error.into()),
                }
            }
        }
        Ok((state, identity, peers))
    }

    fn migrate_embedding(&mut self, source: &Path, peers: &mut JsonKnownPeers) -> Result<()> {
        #[derive(Default, Deserialize)]
        #[serde(default, deny_unknown_fields)]
        struct Legacy {
            pins: BTreeMap<String, [u8; 32]>,
            registrations: BTreeMap<String, String>,
            password: Option<PasswordRecord>,
        }
        fn read<T: serde::de::DeserializeOwned>(path: &Path) -> Result<Option<T>> {
            match std::fs::read(path) {
                Ok(bytes) => serde_json::from_slice(&zeroize::Zeroizing::new(bytes))
                    .map(Some)
                    .map_err(|error| Error::Configuration(error.to_string())),
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
                Err(error) => Err(error.into()),
            }
        }
        let settings_path = source.join("embedding.json");
        let peers_path = source.join("embedding-peers.json");
        let legacy: Option<Legacy> = read(&settings_path)?;
        let legacy_peers: Option<BTreeMap<String, [u8; 32]>> = read(&peers_path)?;
        // Validate every trust record before persisting anything or deleting a source.
        let canonical_path = source.join("known-peers.json");
        let canonical_peers: Option<BTreeMap<String, [u8; 32]>> = if source != self.dir {
            read(&canonical_path)?
        } else {
            None
        };
        let mut imported: BTreeMap<String, PublicIdentity> = BTreeMap::new();
        for records in legacy_peers.iter().chain(canonical_peers.iter()) {
            for (id, bytes) in records {
                let key = PublicIdentity::from_bytes(*bytes)?;
                if peers.get(id)?.is_some_and(|cached| cached != key)
                    || imported.get(id).is_some_and(|cached| *cached != key)
                {
                    return Err(Error::Configuration(
                        "conflicting legacy peer identity".into(),
                    ));
                }
                imported.insert(id.clone(), key);
            }
        }
        if let Some(legacy) = &legacy {
            for (server, bytes) in &legacy.pins {
                PublicIdentity::from_bytes(*bytes)?;
                if self
                    .settings
                    .server_pins
                    .get(server)
                    .is_some_and(|cached| cached != bytes)
                {
                    return Err(Error::Configuration("conflicting legacy server pin".into()));
                }
            }
            if let Some(password) = &legacy.password {
                password.verifier()?;
            }
        }
        for (id, key) in imported {
            peers.put(&id, key)?;
        }
        if let Some(legacy) = legacy {
            self.settings.server_pins.extend(legacy.pins);
            let has_registrations = !legacy.registrations.is_empty();
            for (server, id) in legacy.registrations {
                self.settings.registrations.entry(server).or_insert(id);
            }
            // The old map has no recency information. A unique registration
            // identifies a default without inventing a last-used server.
            if has_registrations
                && self.settings.last_server.is_none()
                && self.settings.registrations.len() == 1
            {
                self.settings.last_server = self.settings.registrations.keys().next().cloned();
            }
            if self.settings.fixed_password.is_none() {
                self.settings.fixed_password = legacy.password;
            }
            self.save()?;
            std::fs::remove_file(settings_path)?;
        }
        if legacy_peers.is_some() {
            std::fs::remove_file(peers_path)?;
        }
        if canonical_peers.is_some() {
            std::fs::remove_file(canonical_path)?;
        }
        Ok(())
    }

    pub fn save(&self) -> Result<()> {
        Self::save_settings(&self.dir, &self.settings)
    }

    fn save_settings(dir: &Path, settings: &Settings) -> Result<()> {
        let encoded = zeroize::Zeroizing::new(
            toml::to_string_pretty(settings)
                .map_err(|error| Error::Configuration(error.to_string()))?,
        );
        let temporary = dir.join(".settings.tmp");
        let mut file = private_options()
            .create(true)
            .truncate(true)
            .open(&temporary)?;
        file.write_all(encoded.as_bytes())?;
        file.sync_all()?;
        drop(file);
        std::fs::rename(temporary, dir.join("settings.toml"))?;
        Ok(())
    }
}

#[cfg(not(target_os = "android"))]
fn lock_state(file: &std::fs::File) -> std::io::Result<()> {
    file.try_lock().map_err(std::io::Error::from)
}

#[cfg(target_os = "android")]
fn lock_state(file: &std::fs::File) -> std::io::Result<()> {
    use std::os::fd::AsRawFd;
    // SAFETY: the descriptor remains owned by State for the entire lock lifetime.
    if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0 {
        Ok(())
    } else {
        Err(std::io::Error::last_os_error())
    }
}

fn private_options() -> OpenOptions {
    let mut options = OpenOptions::new();
    options.write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    options
}

#[cfg(unix)]
pub(crate) fn private_directory(dir: &Path, _service: bool) -> Result<()> {
    use std::os::unix::fs::PermissionsExt;
    std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700))?;
    Ok(())
}

#[cfg(windows)]
pub(crate) fn private_directory(dir: &Path, service: bool) -> Result<()> {
    Ok(windows_private::prepare_directory(dir, service)?)
}

#[cfg(not(any(unix, windows)))]
pub(crate) fn private_directory(_dir: &Path, _service: bool) -> Result<()> {
    Ok(())
}

#[cfg(any(windows, test))]
fn private_sddl(user_sid: Option<&str>) -> String {
    const BASE: &str = "D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)";
    match user_sid {
        Some(sid) => format!("{BASE}(A;OICI;FA;;;{sid})"),
        None => BASE.to_owned(),
    }
}

#[cfg(any(windows, test))]
fn needs_owner_repair(owner_sid: &str) -> bool {
    owner_sid == "S-1-5-32-544"
}

#[derive(Clone)]
pub(crate) struct Peers {
    pub store: Arc<PeerStore>,
    pub scope: String,
}

pub(crate) struct PeerStore {
    cache: Mutex<JsonKnownPeers>,
    writer: Mutex<()>,
}

impl PeerStore {
    pub(crate) fn new(cache: JsonKnownPeers) -> Self {
        Self {
            cache: Mutex::new(cache),
            writer: Mutex::new(()),
        }
    }

    fn update(&self, id: &str, presented: PublicIdentity, replace: bool) -> Result<()> {
        use kd_session::runtime::{RuntimeOperation, in_runtime_operation};

        in_runtime_operation(RuntimeOperation::LocalState, || {
            let _writer = self.writer.lock().expect("peer writer poisoned");
            let mut next = {
                let cache = self.cache.lock().expect("peer store poisoned");
                if !replace
                    && let Some(cached) = cache.get(id)?
                    && cached != presented
                {
                    return Err(Error::PeerKeyChanged {
                        cached: cached.fingerprint(),
                        presented: presented.fingerprint(),
                    });
                }
                cache.clone()
            };
            next.put(id, presented)?;
            *self.cache.lock().expect("peer store poisoned") = next;
            Ok(())
        })
    }
}

impl KnownPeers for Peers {
    fn get(&self, id: &str) -> kd_crypto::Result<Option<PublicIdentity>> {
        self.store
            .cache
            .lock()
            .expect("peer store poisoned")
            .get(&self.key(id))
    }
    fn put(&mut self, id: &str, key: PublicIdentity) -> kd_crypto::Result<()> {
        self.store
            .update(&self.key(id), key, true)
            .map_err(|error| match error {
                Error::Crypto(error) => error,
                error => std::io::Error::other(error).into(),
            })
    }
}

impl Peers {
    pub fn commit(&self, id: &str, presented: PublicIdentity) -> Result<()> {
        self.store.update(&self.key(id), presented, false)
    }

    pub async fn commit_on_worker(self, id: &str, presented: PublicIdentity) -> Result<()> {
        let id = id.to_owned();
        tokio::task::spawn_blocking(move || self.commit(&id, presented))
            .await
            .map_err(std::io::Error::other)?
    }

    fn key(&self, id: &str) -> String {
        // An offline address is the trust lookup key. A changed peer must not
        // evade TOFU by changing its self-reported device ID at the same address.
        format!(
            "{}:{}",
            self.scope,
            if self.scope.starts_with("direct:") {
                "device"
            } else {
                id
            }
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn windows_private_acl_grants_the_user_sid() {
        let sddl = private_sddl(Some("S-1-5-21-1-2-3-1001"));
        assert_eq!(
            sddl,
            "D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FA;;;S-1-5-21-1-2-3-1001)"
        );
    }

    #[test]
    fn windows_service_acl_grants_system_and_administrators() {
        assert_eq!(private_sddl(None), "D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)");
    }

    #[test]
    fn windows_owner_repair_selects_only_builtin_administrators() {
        assert!(needs_owner_repair("S-1-5-32-544"));
        for sid in ["S-1-5-18", "S-1-5-32-545", "S-1-5-21-1-2-3-1001"] {
            assert!(!needs_owner_repair(sid));
        }
    }

    #[test]
    fn legacy_state_migrates_once_without_changing_identity_or_trust() {
        let directory = tempfile::tempdir().unwrap();
        let (state, identity, _) = State::open(directory.path().into(), false).unwrap();
        let key = identity.public_identity();
        let peer = DeviceIdentity::from_seed([41; 32]).public_identity();
        let server = DeviceIdentity::from_seed([42; 32]).public_identity();
        drop(state);
        let verifier = PasswordVerifier::with_params(
            b"example password",
            PasswordParams::new(64, 1, 1).unwrap(),
        )
        .unwrap();
        let legacy = serde_json::json!({"pins":{"http://example.com":server.to_bytes()},"registrations":{"http://example.com":"device-example"},"password":serde_json::to_value(PasswordRecord::from_verifier(&verifier)).unwrap()});
        std::fs::write(
            directory.path().join("embedding.json"),
            serde_json::to_vec(&legacy).unwrap(),
        )
        .unwrap();
        std::fs::write(
            directory.path().join("embedding-peers.json"),
            serde_json::to_vec(
                &serde_json::json!({"http://example.com:peer-example":peer.to_bytes()}),
            )
            .unwrap(),
        )
        .unwrap();
        let (state, identity, peers) = State::open(directory.path().into(), false).unwrap();
        assert_eq!(identity.public_identity(), key);
        assert_eq!(
            state.settings.server_pins["http://example.com"],
            server.to_bytes()
        );
        assert_eq!(
            state.settings.registrations["http://example.com"],
            "device-example"
        );
        let password = state.settings.fixed_password.as_ref().unwrap();
        assert_eq!(
            password.verifier().unwrap().export_hash(),
            verifier.export_hash()
        );
        assert!(password.set_at.is_none());
        assert_eq!(
            peers.get("http://example.com:peer-example").unwrap(),
            Some(peer)
        );
        assert!(!directory.path().join("embedding.json").exists());
        assert!(!directory.path().join("embedding-peers.json").exists());
        drop(state);
        assert!(State::open(directory.path().into(), false).is_ok());
    }

    #[test]
    fn nested_legacy_installation_preserves_identity_in_shared_directory() {
        for with_registration in [false, true] {
            let root = tempfile::tempdir().unwrap();
            let legacy_dir = root.path().join("embedding");
            let (legacy, identity, mut peers) = State::open(legacy_dir.clone(), false).unwrap();
            let key = identity.public_identity();
            let peer = DeviceIdentity::from_seed([61; 32]).public_identity();
            peers.put("direct:127.0.0.1:5000:device", peer).unwrap();
            drop(legacy);
            if with_registration {
                std::fs::write(
                    legacy_dir.join("embedding.json"),
                    b"{\"registrations\":{\"http://example.com\":\"device-legacy\"}}",
                )
                .unwrap();
            }
            let (state, identity, peers) = State::open(root.path().into(), false).unwrap();
            assert_eq!(identity.public_identity(), key);
            assert_eq!(
                peers.get("direct:127.0.0.1:5000:device").unwrap(),
                Some(peer)
            );
            if with_registration {
                assert_eq!(
                    state.settings.registrations["http://example.com"],
                    "device-legacy"
                );
            }
            assert!(!legacy_dir.join("embedding.json").exists());
            assert!(!legacy_dir.join("known-peers.json").exists());
            assert!(!legacy_dir.join("identity.key").exists());
            drop(state);
            let (_, identity, _) = State::open(root.path().into(), false).unwrap();
            assert_eq!(identity.public_identity(), key);
        }
    }

    #[test]
    fn multiple_legacy_registrations_do_not_invent_a_recent_server() {
        let root = tempfile::tempdir().unwrap();
        std::fs::write(root.path().join("embedding.json"),b"{\"registrations\":{\"http://example.com\":\"device-one\",\"https://example.com\":\"device-two\"}}").unwrap();
        let (state, _, _) = State::open(root.path().into(), false).unwrap();
        assert_eq!(state.settings.registrations.len(), 2);
        assert!(state.settings.last_server.is_none());
        assert!(!root.path().join("embedding.json").exists());
    }

    #[test]
    fn conflicting_legacy_trust_keeps_both_sources_for_recovery() {
        let directory = tempfile::tempdir().unwrap();
        let (state, _, mut peers) = State::open(directory.path().into(), false).unwrap();
        peers
            .put(
                "http://example.com:peer",
                DeviceIdentity::from_seed([43; 32]).public_identity(),
            )
            .unwrap();
        drop(state);
        std::fs::write(directory.path().join("embedding-peers.json"),serde_json::to_vec(&serde_json::json!({"http://example.com:peer":DeviceIdentity::from_seed([44;32]).public_identity().to_bytes()})).unwrap()).unwrap();
        assert!(State::open(directory.path().into(), false).is_err());
        assert!(directory.path().join("embedding-peers.json").exists());
        let peers = JsonKnownPeers::open(directory.path().join("known-peers.json")).unwrap();
        assert_eq!(
            peers.get("http://example.com:peer").unwrap(),
            Some(DeviceIdentity::from_seed([43; 32]).public_identity())
        );
    }

    #[test]
    fn identity_and_settings_persist_and_exclude_concurrent_writer() {
        let directory = tempfile::tempdir().unwrap();
        let (mut state, identity, _) = State::open(directory.path().into(), false).unwrap();
        let key = identity.public_identity();
        assert!(State::open(directory.path().into(), false).is_err());
        state
            .settings
            .registrations
            .insert("http://example.com".into(), "device-one".into());
        state.save().unwrap();
        drop(state);
        let (state, identity, _) = State::open(directory.path().into(), false).unwrap();
        assert_eq!(identity.public_identity(), key);
        assert_eq!(
            state.settings.registrations["http://example.com"],
            "device-one"
        );
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                std::fs::metadata(directory.path().join("identity.key"))
                    .unwrap()
                    .permissions()
                    .mode()
                    & 0o777,
                0o600
            );
        }
    }

    #[test]
    fn stale_first_use_cannot_overwrite_another_authenticated_peer_commit() {
        let directory = tempfile::tempdir().unwrap();
        let (_state, _, store) = State::open(directory.path().into(), false).unwrap();
        let peers = Peers {
            store: Arc::new(PeerStore::new(store)),
            scope: "direct:127.0.0.1:5000".into(),
        };
        let original = DeviceIdentity::generate().unwrap().public_identity();
        let changed = DeviceIdentity::generate().unwrap().public_identity();
        assert_eq!(peers.get("original-id").unwrap(), None);
        assert_eq!(peers.get("replacement-id").unwrap(), None);
        peers.commit("original-id", original).unwrap();
        assert!(matches!(
            peers.commit("replacement-id", changed),
            Err(Error::PeerKeyChanged { .. })
        ));
        assert_eq!(peers.get("replacement-id").unwrap(), Some(original));
        peers.commit("original-id", original).unwrap();
    }
}
