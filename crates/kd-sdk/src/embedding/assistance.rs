use super::{
    RpcError,
    client::Client,
    error::{Result, params},
    types,
};
use serde::Deserialize;
use serde_json::{Value, json};
use std::rc::Rc;
#[cfg(feature = "assist")]
use std::time::Duration;

#[cfg(feature = "audio")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Audio {
    session_id: String,
    enabled: bool,
    volume: Option<f32>,
}
#[cfg(feature = "assist")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Privacy {
    session_id: String,
    enabled: bool,
    #[serde(default)]
    block_input: bool,
}
#[cfg(feature = "assist")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Power {
    session_id: String,
    action: String,
    #[serde(default)]
    reconnect: bool,
    #[serde(default = "reboot_timeout")]
    timeout_seconds: u64,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Grants {
    session_id: String,
    permissions: Vec<String>,
}
#[cfg(feature = "recording")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Recording {
    session_id: String,
    path: Option<std::path::PathBuf>,
}
#[cfg(feature = "assist")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Switch {
    enabled: bool,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ViewOnly {
    session_id: String,
    enabled: bool,
}
#[cfg(feature = "assist")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Discover {
    #[serde(default = "discover_seconds")]
    seconds: u64,
}
#[cfg(feature = "assist")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Wake {
    device_id: String,
    #[serde(default = "broadcast")]
    destination: std::net::SocketAddr,
    mac: Option<String>,
}
#[cfg(feature = "assist")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Guest {
    device_id: String,
    token: String,
    scopes: Vec<String>,
    ttl_seconds: u64,
}

impl Client {
    pub(super) async fn assistance(self: &Rc<Self>, method: &str, value: Value) -> Result<Value> {
        match method {
            #[cfg(feature = "audio")]
            "session.audio.set" => {
                let args: Audio = params(value)?;
                let entry = self.entry(&args.session_id)?;
                if let Some(volume) = args.volume {
                    entry
                        .features
                        .set_audio_volume(volume)
                        .map_err(crate::Error::from)?;
                }
                entry
                    .features
                    .set_audio_enabled(args.enabled)
                    .await
                    .map_err(crate::Error::from)?;
            }
            #[cfg(feature = "assist")]
            "session.privacy.set" => {
                let args: Privacy = params(value)?;
                self.entry(&args.session_id)?
                    .features
                    .set_privacy(args.enabled, args.block_input)
                    .await
                    .map_err(crate::Error::from)?;
            }
            "host.permissions.set" => {
                let args: Grants = params(value)?;
                let entry = self.entry(&args.session_id)?;
                if !entry.hosted {
                    return Err(RpcError::protocol(-32602, "requires an incoming session"));
                }
                let host = self
                    .host
                    .borrow()
                    .clone()
                    .ok_or_else(|| RpcError::app("not_found", "host is stopped"))?;
                let grants = types::permissions(args.permissions, false)?;
                if grants
                    .iter()
                    .any(|grant| !entry.initial_permissions.contains(grant))
                {
                    return Err(RpcError::app(
                        "rejected",
                        "grant exceeds local policy or request",
                    ));
                }
                host.set_session_permissions(&entry.id, grants)?;
            }
            "session.view_only.set" => {
                let args: ViewOnly = params(value)?;
                let entry = self.entry(&args.session_id)?;
                let remote = entry
                    .remote
                    .as_ref()
                    .ok_or_else(|| RpcError::protocol(-32602, "requires an outgoing session"))?;
                remote.set_view_only(args.enabled).await?;
            }
            #[cfg(feature = "recording")]
            "session.recording.set" => {
                let args: Recording = params(value)?;
                let entry = self.entry(&args.session_id)?;
                let remote = entry
                    .remote
                    .as_ref()
                    .ok_or_else(|| RpcError::protocol(-32602, "requires an outgoing session"))?;
                if let Some(path) = args.path {
                    let path = remote.start_recording(path).await?;
                    return Ok(serde_json::json!({"path": path}));
                } else {
                    remote.stop_recording()?;
                }
            }
            #[cfg(feature = "assist")]
            "session.power" => {
                let args: Power = params(value)?;
                let entry = self.entry(&args.session_id)?;
                let action = match args.action.as_str() {
                    "lock" => crate::PowerAction::Lock,
                    "logout" => crate::PowerAction::Logout,
                    "restart" => crate::PowerAction::Restart,
                    _ => return Err(RpcError::protocol(-32602, "unknown power action")),
                };
                if args.reconnect && action != crate::PowerAction::Restart {
                    return Err(RpcError::protocol(
                        -32602,
                        "reconnect is only available for restart",
                    ));
                }
                let reconnect = if args.reconnect {
                    Some(entry.reconnect.clone().ok_or_else(|| {
                        RpcError::protocol(-32602, "requires an outgoing session")
                    })?)
                } else {
                    None
                };
                entry
                    .features
                    .power(action)
                    .await
                    .map_err(crate::Error::from)?;
                if let Some(mut options) = reconnect {
                    options.connect_code.clear();
                    if let Some(path) = options.recording.as_mut() {
                        *path = path.with_extension(format!("reconnected-{}.webm", entry.id));
                    }
                    self.output
                        .event(
                            "session.waiting_restart",
                            json!({"session_id":entry.id,"peer_id":entry.peer.id}),
                        )
                        .await;
                    return tokio::time::timeout(
                        Duration::from_secs(args.timeout_seconds.clamp(1, 600)),
                        async {
                            let mut done = entry.done.subscribe();
                            while !*done.borrow_and_update() {
                                if done.changed().await.is_err() {
                                    break;
                                }
                            }
                            loop {
                                tokio::time::sleep(Duration::from_secs(2)).await;
                                match self.connect(options.clone()).await {
                                    Ok(result) => {
                                        let next = self.entry(
                                            result["session_id"].as_str().expect("session result"),
                                        )?;
                                        if next.peer.public_key != entry.peer.public_key {
                                            self.close_session(&next).await?;
                                            return Err(RpcError::app(
                                                "peer_key_changed",
                                                "restarted device identity changed",
                                            ));
                                        }
                                        return Ok(result);
                                    }
                                    Err(error)
                                        if matches!(
                                            error.name,
                                            Some("offline" | "timeout" | "network")
                                        ) => {}
                                    Err(error) => return Err(error),
                                }
                            }
                        },
                    )
                    .await
                    .map_err(|_| {
                        RpcError::app("timeout", "device did not return after restart")
                    })?;
                }
            }
            #[cfg(feature = "assist")]
            "lan.discover" => {
                let args: Discover = params(value)?;
                return Ok(json!(
                    self.device
                        .discover_lan(Duration::from_secs(args.seconds.min(60)))
                        .await?
                ));
            }
            #[cfg(feature = "assist")]
            "host.discovery.set" => {
                let args: Switch = params(value)?;
                let host = self.host.borrow().clone();
                if let Some(host) = host {
                    host.set_lan_discovery_async(args.enabled).await?;
                } else if args.enabled {
                    return Err(RpcError::protocol(-32000, "host is not running"));
                }
            }
            #[cfg(feature = "assist")]
            "wake" => {
                let args: Wake = params(value)?;
                if let Some(mac) = args.mac {
                    self.device.remember_macs(
                        &args.device_id,
                        vec![
                            crate::parse_mac(&mac)
                                .map_err(|error| RpcError::protocol(-32602, error.to_string()))?,
                        ],
                    )?;
                }
                self.device.wake(&args.device_id, args.destination).await?;
            }
            #[cfg(feature = "assist")]
            "guest.create" => {
                let args: Guest = params(value)?;
                return Ok(json!(
                    self.device
                        .create_guest_link(
                            &args.device_id,
                            &args.token,
                            args.scopes,
                            args.ttl_seconds
                        )
                        .await?
                ));
            }
            #[cfg(not(feature = "audio"))]
            "session.audio.set" => return Err(crate::Error::Unsupported("audio").into()),
            #[cfg(not(feature = "recording"))]
            "session.recording.set" => return Err(crate::Error::Unsupported("recording").into()),
            #[cfg(not(feature = "assist"))]
            "session.privacy.set"
            | "session.power"
            | "lan.discover"
            | "host.discovery.set"
            | "wake"
            | "guest.create" => return Err(crate::Error::Unsupported("assist").into()),
            _ => return self.feature_call(method, value).await,
        }
        Ok(json!({}))
    }
}
#[cfg(feature = "assist")]
fn reboot_timeout() -> u64 {
    180
}
#[cfg(feature = "assist")]
fn discover_seconds() -> u64 {
    3
}
#[cfg(feature = "assist")]
fn broadcast() -> std::net::SocketAddr {
    "255.255.255.255:9".parse().expect("literal")
}
