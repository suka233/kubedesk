use std::collections::BTreeMap;

use crate::{PublicIdentity, Result};

/// Device ID to Ed25519 identity storage; mutations must report persistence errors.
pub trait KnownPeers {
    /// Looks up an identity by the host application's device ID.
    fn get(&self, id: &str) -> Result<Option<PublicIdentity>>;

    /// Inserts or explicitly replaces an identity.
    fn put(&mut self, id: &str, identity: PublicIdentity) -> Result<()>;
}

/// An in-memory peer identity cache.
#[derive(Default)]
pub struct MemoryKnownPeers(BTreeMap<String, PublicIdentity>);

impl MemoryKnownPeers {
    /// Creates an empty cache.
    pub fn new() -> Self {
        Self::default()
    }
}

impl KnownPeers for MemoryKnownPeers {
    fn get(&self, id: &str) -> Result<Option<PublicIdentity>> {
        Ok(self.0.get(id).copied())
    }

    fn put(&mut self, id: &str, identity: PublicIdentity) -> Result<()> {
        self.0.insert(id.to_owned(), identity);
        Ok(())
    }
}

/// The result of checking an authenticated peer against a local identity cache.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum TofuResult {
    /// No cached key existed; the presented key has been stored.
    New,
    /// The presented key matches the cache.
    Match,
    /// The key changed; the cached entry has been preserved for user approval.
    Changed {
        /// The previously trusted identity.
        cached: PublicIdentity,
    },
}

/// Stores first-use identities and reports changes without silently replacing them.
///
/// Call only with the peer identity from a successfully completed handshake.
/// Serialize access to a store when multiple sessions can check the same ID.
pub fn check_tofu(
    store: &mut impl KnownPeers,
    id: &str,
    presented: PublicIdentity,
) -> Result<TofuResult> {
    match store.get(id)? {
        None => {
            store.put(id, presented)?;
            Ok(TofuResult::New)
        }
        Some(cached) if cached == presented => Ok(TofuResult::Match),
        Some(cached) => Ok(TofuResult::Changed { cached }),
    }
}

/// A JSON peer cache with atomic replacement on each successful mutation.
///
/// Use one instance per file; concurrent writers require host synchronization.
/// JSON maps device IDs to arrays of 32 public key bytes.
#[cfg(feature = "std-fs")]
#[derive(Clone)]
pub struct JsonKnownPeers {
    path: std::path::PathBuf,
    peers: BTreeMap<String, PublicIdentity>,
}

#[cfg(feature = "std-fs")]
impl JsonKnownPeers {
    /// Loads a cache, or starts empty when the file does not exist.
    pub fn open(path: impl AsRef<std::path::Path>) -> Result<Self> {
        let path = path.as_ref().to_path_buf();
        let raw: BTreeMap<String, [u8; 32]> = match std::fs::read(&path) {
            Ok(bytes) => serde_json::from_slice(&bytes)?,
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => BTreeMap::new(),
            Err(err) => return Err(err.into()),
        };
        let mut peers = BTreeMap::new();
        for (id, bytes) in raw {
            peers.insert(id, PublicIdentity::from_bytes(bytes)?);
        }
        Ok(Self { path, peers })
    }
}

#[cfg(feature = "std-fs")]
impl KnownPeers for JsonKnownPeers {
    fn get(&self, id: &str) -> Result<Option<PublicIdentity>> {
        Ok(self.peers.get(id).copied())
    }

    fn put(&mut self, id: &str, identity: PublicIdentity) -> Result<()> {
        use std::io::Write;

        let mut next = self.peers.clone();
        next.insert(id.to_owned(), identity);
        let raw: BTreeMap<_, _> = next.iter().map(|(id, key)| (id, key.to_bytes())).collect();
        let bytes = serde_json::to_vec_pretty(&raw)?;
        let parent = self.path.parent().filter(|p| !p.as_os_str().is_empty());
        let parent = parent.unwrap_or_else(|| std::path::Path::new("."));
        let mut random = [0u8; 8];
        getrandom::getrandom(&mut random).map_err(|_| crate::Error::RandomUnavailable)?;
        let temporary = parent.join(format!(".peers-{:016x}.tmp", u64::from_le_bytes(random)));
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(&temporary)?;
        let saved = (|| -> std::io::Result<()> {
            file.write_all(&bytes)?;
            file.sync_all()?;
            drop(file);
            std::fs::rename(&temporary, &self.path)
        })();
        if saved.is_err() {
            let _ = std::fs::remove_file(&temporary);
        }
        saved?;
        self.peers = next;
        Ok(())
    }
}
