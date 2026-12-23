use std::{fmt::Write as _, io, path::Path, sync::Mutex};

use sha2::{Digest, Sha256};
use zeroize::Zeroizing;

#[cfg(all(not(test), any(target_os = "macos", target_os = "ios")))]
mod apple;
#[cfg(any(test, not(any(target_os = "macos", target_os = "ios"))))]
mod file;
#[cfg(windows)]
mod windows;

// Keep a rejection's read/compare/delete together with any concurrent save.
static ACCESS: Mutex<()> = Mutex::new(());

/// An entry scoped to a single server and device ID.
pub(super) struct SavedPassword {
    #[cfg(all(not(test), any(target_os = "macos", target_os = "ios")))]
    account: String,
    #[cfg(any(test, not(any(target_os = "macos", target_os = "ios"))))]
    path: std::path::PathBuf,
}

impl SavedPassword {
    pub(super) fn new(_directory: &Path, server: &str, peer: &str) -> io::Result<Self> {
        let mut hash = Sha256::new();
        hash.update(server.as_bytes());
        hash.update([0]);
        hash.update(peer.to_ascii_lowercase().as_bytes());
        let mut account = String::with_capacity(64);
        for byte in hash.finalize() {
            write!(account, "{byte:02x}").expect("writing to a string");
        }
        Ok(Self {
            #[cfg(all(not(test), any(target_os = "macos", target_os = "ios")))]
            account,
            #[cfg(all(not(test), windows))]
            path: windows::directory()?.join(account),
            #[cfg(any(
                test,
                all(not(windows), not(any(target_os = "macos", target_os = "ios")))
            ))]
            path: _directory.join("saved-passwords").join(account),
        })
    }

    pub(super) fn read(&self) -> io::Result<Option<Zeroizing<String>>> {
        let _access = ACCESS.lock().expect("saved password lock poisoned");
        self.read_password()
    }

    pub(super) fn write(&self, password: &str) -> io::Result<()> {
        let _access = ACCESS.lock().expect("saved password lock poisoned");
        self.write_bytes(password.as_bytes())
    }

    pub(super) fn forget(&self) -> io::Result<()> {
        let _access = ACCESS.lock().expect("saved password lock poisoned");
        self.delete()
    }

    pub(super) fn forget_if_unchanged(&self, rejected: &str) -> io::Result<()> {
        let _access = ACCESS.lock().expect("saved password lock poisoned");
        if self
            .read_password()?
            .is_some_and(|value| value.as_str() == rejected)
        {
            self.delete()?;
        }
        Ok(())
    }

    fn read_password(&self) -> io::Result<Option<Zeroizing<String>>> {
        self.read_bytes()?
            .map(|bytes| {
                let password = std::str::from_utf8(&bytes).map_err(io::Error::other)?;
                Ok(Zeroizing::new(password.to_owned()))
            })
            .transpose()
    }
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use crate::{
        Approval, ApprovalMode, ConnectConfig, ConnectionPath, Error, HostConfig, HostEvent, Node,
        NodeConfig, Permission, ServerTransport,
    };

    use super::*;

    #[test]
    fn stores_and_forgets_one_device_on_one_server() {
        let root = tempfile::tempdir().unwrap();
        let entry = |server, peer| SavedPassword::new(root.path(), server, peer).unwrap();
        let one = entry("https://one.example.com", "Desktop-1");
        let same = entry("https://one.example.com", "desktop-1");
        let another_peer = entry("https://one.example.com", "desktop-2");
        let two = entry("https://two.example.com", "desktop-1");
        assert!(one.read().unwrap().is_none());
        one.write("original passphrase").unwrap();
        another_peer.write("different peer").unwrap();
        two.write("different server").unwrap();
        assert_eq!(
            same.read().unwrap().unwrap().as_str(),
            "original passphrase"
        );
        same.write("updated passphrase").unwrap();
        one.forget_if_unchanged("original passphrase").unwrap();
        assert_eq!(one.read().unwrap().unwrap().as_str(), "updated passphrase");

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(&one.path).unwrap().permissions().mode();
            assert_eq!(mode & 0o777, 0o600);
        }
        #[cfg(windows)]
        assert_ne!(std::fs::read(&one.path).unwrap(), b"updated passphrase");

        same.forget().unwrap();
        one.forget().unwrap();
        assert!(one.read().unwrap().is_none());
        assert_eq!(
            another_peer.read().unwrap().unwrap().as_str(),
            "different peer"
        );
        assert_eq!(two.read().unwrap().unwrap().as_str(), "different server");
    }

    #[tokio::test]
    async fn reopens_a_restarted_host_with_the_saved_fixed_password() {
        tokio::time::timeout(
            Duration::from_secs(25),
            tokio::task::LocalSet::new().run_until(async {
                let root = tempfile::tempdir().unwrap();
                let server = kd_server::start(kd_server::Config {
                    data_dir: root.path().join("server"),
                    http_listen: "127.0.0.1:0".parse().unwrap(),
                    public_url: "http://127.0.0.1:0".into(),
                    ..Default::default()
                })
                .await
                .unwrap();
                let node = |name| {
                    Node::new(NodeConfig {
                        data_dir: Some(root.path().join(name)),
                        server: Some(format!("http://{}", server.http_addr)),
                        server_transport: ServerTransport::WebSocket,
                        listen: "127.0.0.1:0".parse().unwrap(),
                        ..Default::default()
                    })
                    .unwrap()
                };
                let host_config = |approval| HostConfig {
                    id: Some("example-host".into()),
                    approval,
                    pattern: true,
                    ..Default::default()
                };
                let password = "test fixed passphrase";
                let device = node("host");
                let key = device.public_key();
                let host = device
                    .host(HostConfig {
                        password: Some(password.into()),
                        ..host_config(Approval::Auto)
                    })
                    .await
                    .unwrap();
                let viewer = node("viewer");
                let options = ConnectConfig {
                    path: ConnectionPath::RelayOnly,
                    ..Default::default()
                };
                let mut original = Box::pin(viewer.connect_with_saved_password(
                    "example-host",
                    ConnectConfig {
                        password: Some(password.into()),
                        ..options.clone()
                    },
                    true,
                ))
                .await
                .unwrap();
                assert!(original.password_saved());
                original.next_frame().await.unwrap();

                drop(host);
                device.disconnect_server().await;
                let retired = std::sync::Arc::downgrade(&device);
                drop(device);
                while retired.strong_count() != 0 {
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
                let device = node("host");
                assert_eq!(device.public_key(), key);
                let mut host = device
                    .host(host_config(Approval::Mode(
                        ApprovalMode::FixedPasswordDirect,
                    )))
                    .await
                    .unwrap();
                original.wait_closed().await;
                assert_eq!(original.close_reason(), Some("peer_session_lost"));
                let mut replacement =
                    Box::pin(viewer.connect_unattended("example-host", &original, options))
                        .await
                        .unwrap();
                assert_ne!(replacement.session_id(), original.session_id());
                assert_eq!(replacement.next_frame().await.unwrap().path_generation, 0);
                replacement.close().await.unwrap();
                host.stop().await.unwrap();
                server.shutdown().await.unwrap();
            }),
        )
        .await
        .unwrap();
    }

    #[tokio::test]
    async fn stores_only_verified_fixed_passwords_and_does_not_retry_a_rejected_one_as_otp() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let root = tempfile::tempdir().unwrap();
                let server = kd_server::start(kd_server::Config {
                    data_dir: root.path().join("server"),
                    http_listen: "127.0.0.1:0".parse().unwrap(),
                    quic_listen: Some("127.0.0.1:0".parse().unwrap()),
                    public_url: "http://127.0.0.1:0".into(),
                    ..Default::default()
                })
                .await
                .unwrap();
                let node = |directory| {
                    Node::new(NodeConfig {
                        data_dir: Some(root.path().join(directory)),
                        server: Some(format!("http://{}", server.http_addr)),
                        server_key: Some(server.public_key().to_bytes()),
                        listen: "127.0.0.1:0".parse().unwrap(),
                        ..Default::default()
                    })
                    .unwrap()
                };
                let device = node("host");
                let mut host = device
                    .host(HostConfig {
                        password: Some("first fixed password".into()),
                        approval: Approval::Mode(ApprovalMode::PasswordDirect),
                        pattern: true,
                        ..Default::default()
                    })
                    .await
                    .unwrap();
                let viewer = node("viewer");
                let peer = host.id().unwrap().to_owned();
                let config = |password: Option<&str>| ConnectConfig {
                    password: password.map(str::to_owned),
                    permissions: vec![Permission::Chat],
                    ..Default::default()
                };
                let connect = viewer.connect_with_saved_password(
                    &peer,
                    config(Some("first fixed password")),
                    false,
                );
                let approve = async {
                    loop {
                        if let HostEvent::ConnectionRequest(request) =
                            host.next_event().await.unwrap()
                        {
                            assert!(request.first_contact);
                            assert!(host.approve(request.request_id, true));
                            break;
                        }
                    }
                };
                let (unsaved, ()) = tokio::time::timeout(Duration::from_secs(10), async {
                    tokio::join!(connect, approve)
                })
                .await
                .unwrap();
                let mut unsaved = unsaved.unwrap();
                assert!(!unsaved.password_saved());
                assert!(!viewer.has_saved_password(&peer).unwrap());
                unsaved.close().await.unwrap();

                // Both verifiers accept the same text. The first connection must use fixed;
                // after rotation an accidental retry with OTP would still succeed.
                let otp = host.refresh_one_time_password().unwrap();
                host.set_password(Some(otp.clone())).unwrap();
                let mut fixed = viewer
                    .connect_with_saved_password(&peer, config(Some(&otp)), true)
                    .await
                    .unwrap();
                assert!(fixed.password_saved());
                assert!(
                    viewer
                        .has_saved_password(&peer.to_ascii_uppercase())
                        .unwrap()
                );
                fixed.close().await.unwrap();
                let mut automatic = viewer
                    .connect_with_saved_password(&peer, config(None), false)
                    .await
                    .unwrap();
                assert!(!automatic.password_saved());
                automatic.close().await.unwrap();

                host.set_password(Some("replacement fixed password".into()))
                    .unwrap();
                let rejected = viewer
                    .connect_with_saved_password(&peer, config(None), false)
                    .await;
                assert!(matches!(rejected, Err(Error::SavedPasswordRejected)));
                assert!(!viewer.has_saved_password(&peer).unwrap());

                let mut one_time = viewer
                    .connect_with_saved_password(&peer, config(Some(&otp)), true)
                    .await
                    .unwrap();
                assert!(!one_time.password_saved());
                assert!(!viewer.has_saved_password(&peer).unwrap());
                one_time.close().await.unwrap();

                let connecting = tokio::task::spawn_local({
                    let peer = peer.clone();
                    let viewer = viewer.clone();
                    async move {
                        viewer
                            .connect_with_saved_password(&peer, config(None), false)
                            .await
                    }
                });
                let request = tokio::time::timeout(Duration::from_secs(5), async {
                    loop {
                        if let HostEvent::ConnectionRequest(request) =
                            host.next_event().await.unwrap()
                        {
                            break request;
                        }
                    }
                })
                .await
                .unwrap();
                assert!(host.approve(request.request_id, true));
                let mut approved = connecting.await.unwrap().unwrap();
                assert!(!approved.password_saved());
                approved.close().await.unwrap();
                host.stop().await.unwrap();
                server.shutdown().await.unwrap();
            })
            .await;
    }
}
