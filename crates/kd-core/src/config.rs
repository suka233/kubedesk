use std::{net::SocketAddr, path::PathBuf, sync::Arc};

use serde::Serialize;

use crate::{Error, ProxyConfig, Result, ServerTrust};

/// Branding and channel configuration embedded at build time.
#[derive(Clone, Copy, Debug, Serialize)]
pub struct BuildConfig {
    /// Display name.
    pub product_name: &'static str,
    /// Platform application identifier and data-directory name.
    pub application_id: &'static str,
    /// Default discovery address; empty means unset.
    pub default_server: &'static str,
    /// Base64 Ed25519 pin for the default server; empty means TOFU.
    pub server_public_key: &'static str,
    /// Update metadata URL; empty means unset.
    pub update_channel_url: &'static str,
    /// Base64 Ed25519 channel signing key; empty disables updates.
    pub update_public_key: &'static str,
}

include!(concat!(env!("OUT_DIR"), "/brand.rs"));

/// Returns the exact configuration embedded in this build.
pub fn build_config() -> &'static BuildConfig {
    &BUILD_CONFIG
}

/// Creates a state directory with the same private permissions used by Node.
pub fn prepare_data_directory(path: &std::path::Path, service: bool) -> Result<()> {
    std::fs::create_dir_all(path)?;
    crate::state::private_directory(path, service)
}

/// Server control and relay transport preference.
#[derive(Clone, Copy, Debug, Default)]
pub enum ServerTransport {
    /// QUIC with WebSocket fallback, sharing the node's UDP endpoint.
    #[default]
    Auto,
    /// WebSocket only for server traffic; direct traffic still uses QUIC.
    WebSocket,
}

/// Node construction parameters. Build a node inside a Tokio runtime.
pub struct NodeConfig {
    /// Optional printable device name persisted with local settings.
    pub device_name: Option<String>,
    /// Overrides the platform default and KD_DATA_DIR.
    pub data_dir: Option<PathBuf>,
    /// Overrides the remembered or embedded server. An empty string forces offline hosting.
    pub server: Option<String>,
    /// Explicit server pin, taking precedence over the embedded pin.
    pub server_key: Option<[u8; 32]>,
    /// Bind address for the single reusable UDP endpoint.
    pub listen: SocketAddr,
    /// Uses the service data directory on Windows.
    pub service: bool,
    /// Control/relay transport policy.
    pub server_transport: ServerTransport,
    /// Uses WebSocket relays and tunnels HTTP(S) through this proxy. Disables UDP.
    pub proxy: Option<ProxyConfig>,
    /// Called once a server has authenticated with a newly discovered key,
    /// before that pin is persisted or used for registration.
    pub on_server_trust: Option<Arc<dyn Fn(ServerTrust) + Send + Sync>>,
}

impl Default for NodeConfig {
    fn default() -> Self {
        Self {
            device_name: None,
            data_dir: None,
            server: None,
            server_key: None,
            listen: "[::]:0".parse().expect("literal address"),
            service: false,
            server_transport: ServerTransport::Auto,
            proxy: None,
            on_server_trust: None,
        }
    }
}

/// Resolves KD_DATA_DIR, then the platform data root.
pub fn default_data_dir(service: bool) -> Result<PathBuf> {
    if let Some(path) = std::env::var_os("KD_DATA_DIR") {
        return Ok(path.into());
    }
    let required = |name| {
        std::env::var_os(name)
            .map(PathBuf::from)
            .ok_or_else(|| Error::Configuration(format!("{name} is not set")))
    };
    let root = if cfg!(target_os = "windows") {
        required(if service { "ProgramData" } else { "APPDATA" })?
    } else if cfg!(target_os = "macos") {
        required("HOME")?.join("Library/Application Support")
    } else {
        match std::env::var_os("XDG_DATA_HOME")
            .map(PathBuf::from)
            .filter(|path| path.is_absolute())
        {
            Some(path) => path,
            None => required("HOME")?.join(".local/share"),
        }
    };
    Ok(root.join(if cfg!(target_os = "windows") {
        build_config().product_name
    } else {
        build_config().application_id
    }))
}
