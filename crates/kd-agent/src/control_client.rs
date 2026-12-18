//! Local desktop client. Transport peer validation happens before any secrets are read.

use crate::control_protocol::{self as wire, *};
use std::{collections::HashMap, io, path::Path, time::Duration};
use tokio::{
    io::{AsyncRead, AsyncWrite},
    sync::{broadcast, mpsc, oneshot, watch},
};

type Call = (Command, oneshot::Sender<Result<serde_json::Value, Failure>>);

/// Whether the Windows service can offer its control connection in this session.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum WindowsServiceAccess {
    /// No running or starting service.
    NotRunning,
    /// SCM is starting the service.
    Starting,
    /// The running service belongs to a different console login.
    OtherSession,
    /// The running service is exposing public status for this login.
    ReadOnly,
    /// This is the active console session. The pipe still authenticates its user.
    Console,
}

#[cfg(any(windows, test))]
impl WindowsServiceAccess {
    pub(crate) fn classify(
        running: bool,
        starting: bool,
        current: Option<u32>,
        console: Option<u32>,
    ) -> Self {
        if running {
            if current.is_some() && current == console {
                Self::Console
            } else {
                Self::OtherSession
            }
        } else if starting {
            Self::Starting
        } else {
            Self::NotRunning
        }
    }
}

/// Reads whether the macOS helper is configured to own the shared host state.
#[cfg(target_os = "macos")]
pub fn macos_helper_enabled(app_data_dir: &Path) -> bool {
    std::fs::read(app_data_dir.join("agent/agent.json"))
        .ok()
        .and_then(|json| serde_json::from_slice::<serde_json::Value>(&json).ok())
        .is_some_and(|settings| settings["enabled"].as_bool() == Some(true))
}

/// Whether the Linux package installed the system service.
#[cfg(target_os = "linux")]
pub fn linux_service_installed() -> bool {
    std::env::var_os("APPIMAGE").is_none() && Path::new(crate::linux::UNIT).is_file()
}

/// Checks the root-owned Linux listener without requiring access to its panel.
#[cfg(target_os = "linux")]
pub async fn linux_service_running() -> bool {
    tokio::time::timeout(Duration::from_millis(200), linux_stream())
        .await
        .is_ok_and(|result| result.is_ok())
}

/// A connection to the local service, created and driven on the caller's LocalSet.
#[derive(Clone)]
pub struct Client {
    sender: mpsc::Sender<Call>,
    events: broadcast::Sender<PanelEvent>,
    reconnect_supported: bool,
    claim_supported: bool,
    fraud_warnings_supported: bool,
    near_browse_supported: bool,
    near_kvm_supported: bool,
}
impl Client {
    /// Connects to the platform service. Does not start or install a service.
    pub async fn connect(app_data_dir: &Path) -> io::Result<(Self, watch::Receiver<Snapshot>)> {
        #[cfg(windows)]
        {
            let _ = app_data_dir;
            Self::from_stream(crate::windows::control::connect().await?).await
        }
        #[cfg(target_os = "macos")]
        {
            use std::os::unix::fs::{MetadataExt, PermissionsExt};
            let path = app_data_dir.join("agent/panel.sock");
            let metadata = tokio::fs::symlink_metadata(&path).await?;
            if metadata.permissions().mode() & 0o777 != 0o600 || metadata.file_type().is_symlink() {
                return Err(io::Error::new(
                    io::ErrorKind::PermissionDenied,
                    "unsafe service socket",
                ));
            }
            let stream = tokio::net::UnixStream::connect(path).await?;
            if stream.peer_cred()?.uid() != metadata.uid()
                || tokio::fs::metadata("/dev/console").await?.uid() != metadata.uid()
            {
                return Err(io::Error::new(
                    io::ErrorKind::PermissionDenied,
                    "service is not owned by the console user",
                ));
            }
            Self::from_stream(stream).await
        }
        #[cfg(target_os = "linux")]
        {
            let _ = app_data_dir;
            Self::from_stream(linux_stream().await?).await
        }
        #[cfg(not(any(windows, target_os = "macos", target_os = "linux")))]
        {
            let _ = app_data_dir;
            Err(io::Error::new(
                io::ErrorKind::NotFound,
                "no desktop service",
            ))
        }
    }

    /// Exchanges a versioned handshake over an already authenticated local stream.
    pub async fn from_stream<S>(mut stream: S) -> io::Result<(Self, watch::Receiver<Snapshot>)>
    where
        S: AsyncRead + AsyncWrite + Unpin + 'static,
    {
        let snapshot = tokio::time::timeout(Duration::from_secs(3), async {
            wire::write(
                &mut stream,
                &ClientMessage::Hello {
                    version: VERSION,
                    events: true,
                    host_rejections: true,
                    group_chat: true,
                    fraud_warnings_supported: true,
                },
            )
            .await?;
            match wire::read(&mut stream).await? {
                ServerMessage::State(snapshot) => Ok(*snapshot),
                _ => Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    "missing service snapshot",
                )),
            }
        })
        .await
        .map_err(|_| io::Error::new(io::ErrorKind::TimedOut, "service handshake timed out"))??;
        let reconnect_supported = snapshot.reconnect_supported;
        let claim_supported = snapshot.claim_supported;
        let fraud_warnings_supported = snapshot.fraud_warnings_supported;
        let near_browse_supported = snapshot.near_browse_supported;
        let near_kvm_supported = snapshot.near_kvm.is_some();
        let (states, receiver) = watch::channel(snapshot);
        let (events, _) = broadcast::channel(128);
        let event_sender = events.clone();
        let (sender, mut calls) = mpsc::channel::<Call>(32);
        let (mut read, mut write) = tokio::io::split(stream);
        let (messages, mut incoming) = mpsc::channel(32);
        let reader = tokio::task::spawn_local(async move {
            loop {
                let message = wire::read::<ServerMessage>(&mut read).await;
                let failed = message.is_err();
                if messages.send(message).await.is_err() || failed {
                    break;
                }
            }
        });
        tokio::task::spawn_local(async move {
            let mut next = 0u64;
            let mut pending = HashMap::new();
            loop {
                tokio::select! {
                    call = calls.recv() => {
                        let Some((command, reply)) = call else { break; };
                        next += 1;
                        pending.insert(next, reply);
                        if wire::write(&mut write, &ClientMessage::Call { id: next, command }).await.is_err() { break; }
                    }
                    message = incoming.recv() => match message {
                        Some(Ok(ServerMessage::Event(event))) => { let _ = event_sender.send(event); }
                        Some(Ok(ServerMessage::State(snapshot))) => { states.send_replace(*snapshot); }
                        Some(Ok(ServerMessage::Reply { id, result })) => { if let Some(reply) = pending.remove(&id) { let _ = reply.send(result); } }
                        _ => break,
                    }
                }
            }
            reader.abort();
        });
        Ok((
            Self {
                sender,
                events,
                reconnect_supported,
                claim_supported,
                fraud_warnings_supported,
                near_browse_supported,
                near_kvm_supported,
            },
            receiver,
        ))
    }

    /// Subscribes to live chat and throttled activity from this authenticated service.
    pub fn events(&self) -> broadcast::Receiver<PanelEvent> {
        self.events.subscribe()
    }

    /// Scans for unverified LAN devices through the attached service.
    pub async fn browse_lan(&self, duration: Duration) -> Result<Vec<kd_core::LanStatus>, Failure> {
        if !self.near_browse_supported {
            return Err(Failure::new(
                "unsupported",
                "The service cannot browse the LAN",
            ));
        }
        let millis = duration.as_millis().min(2000) as u64;
        let result = self.call(Command::NearBrowse { millis }).await?;
        serde_json::from_value(result).map_err(|error| Failure::new("internal", &error.to_string()))
    }

    /// Executes an ordered host operation. A disconnected service never falls through to another host.
    pub async fn call(&self, command: Command) -> Result<serde_json::Value, Failure> {
        // A v1 peer closes the pipe on commands or settings it does not recognize.
        if matches!(command, Command::ReconnectServer) && !self.reconnect_supported {
            return Err(Failure::new(
                "unsupported",
                "Service cannot request a server retry",
            ));
        }
        if matches!(command, Command::PublishClaimCode { .. }) && !self.claim_supported {
            return Err(Failure::new(
                "unsupported",
                "Service cannot publish a device claim code",
            ));
        }
        if !self.fraud_warnings_supported
            && matches!(&command, Command::HostSecurity { settings } if !settings.fraud_warnings)
        {
            return Err(Failure::new(
                "unsupported",
                "Service cannot change fraud warnings",
            ));
        }
        let kvm = matches!(
            command,
            Command::NearKvm { .. } | Command::NearKvmCandidates { .. }
        );
        if kvm && !self.near_kvm_supported {
            return Err(Failure::new(
                "kvmUnsupported",
                "Keyboard and mouse sharing is unavailable on the service",
            ));
        }
        let wait = Duration::from_secs(if kvm { 50 } else { 30 });
        let (reply, received) = oneshot::channel();
        self.sender
            .send((command, reply))
            .await
            .map_err(|_| Failure::new("offline", "Service disconnected"))?;
        tokio::time::timeout(wait, received)
            .await
            .map_err(|_| Failure::new("timeout", "Service operation timed out"))?
            .map_err(|_| Failure::new("offline", "Service disconnected"))?
    }
}

#[cfg(target_os = "linux")]
async fn linux_stream() -> io::Result<tokio::net::UnixStream> {
    use std::os::unix::fs::{FileTypeExt, MetadataExt};
    if std::env::var_os("APPIMAGE").is_some() {
        return Err(io::Error::from(io::ErrorKind::NotFound));
    }
    let path = Path::new(crate::linux::PANEL_SOCKET);
    let directory =
        tokio::fs::symlink_metadata(path.parent().expect("panel socket directory")).await?;
    let socket = tokio::fs::symlink_metadata(path).await?;
    if !directory.is_dir()
        || directory.uid() != 0
        || directory.mode() & 0o022 != 0
        || !socket.file_type().is_socket()
        || socket.uid() != 0
    {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "unsafe service socket",
        ));
    }
    let stream = tokio::net::UnixStream::connect(path).await?;
    if stream.peer_cred()?.uid() != 0 {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "service peer must be root",
        ));
    }
    Ok(stream)
}

#[cfg(test)]
mod tests {
    use super::WindowsServiceAccess::{self, *};

    #[test]
    fn service_access_follows_the_active_console() {
        assert_eq!(
            WindowsServiceAccess::classify(false, false, Some(2), Some(2)),
            NotRunning
        );
        assert_eq!(
            WindowsServiceAccess::classify(false, true, Some(2), Some(4)),
            Starting
        );
        assert_eq!(
            WindowsServiceAccess::classify(true, false, Some(2), Some(4)),
            OtherSession
        );
        assert_eq!(
            WindowsServiceAccess::classify(true, false, Some(2), None),
            OtherSession
        );
        assert_eq!(
            WindowsServiceAccess::classify(true, false, Some(2), Some(2)),
            Console
        );
    }
}
