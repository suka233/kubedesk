use kd_sdk::{Permission, RemoteSession};
use serde::{Deserialize, Serialize};
use tokio::task::JoinSet;

use crate::{
    api::{BridgeError, NativeEvent},
    runtime::emit,
};

#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub(crate) struct AssistanceRequest {
    pub kind: String,
    pub host_security: Option<kd_sdk::HostSecuritySettings>,
    pub text: String,
    pub enabled: bool,
    pub volume: Option<f64>,
    pub block_input: bool,
    pub reconnect: bool,
    pub expected_other_participants: Option<u32>,
    pub path: String,
    pub session_id: String,
    pub permissions: Vec<String>,
    pub password: Option<String>,
    pub view_only: bool,
    pub cursor_follow: bool,
    pub accept_new_peer_key: bool,
    pub ttl_seconds: u64,
    pub id: String,
    pub allow: bool,
    pub device: Option<LanDevice>,
    pub url: String,
    pub hosted: bool,
    pub voice: Option<kd_agent::control_protocol::VoiceAction>,
    pub camera: Option<kd_agent::control_protocol::CameraAction>,
    pub cast: Option<crate::runtime::cast::Request>,
    pub second_screen: Option<crate::runtime::second_screen::Request>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct LanDevice {
    pub id: String,
    pub name: String,
    pub fingerprint: String,
    pub addresses: Vec<std::net::SocketAddr>,
}
impl From<LanDevice> for kd_sdk::LanDevice {
    fn from(device: LanDevice) -> Self {
        Self {
            id: device.id,
            name: device.name,
            fingerprint: device.fingerprint,
            addresses: device.addresses,
        }
    }
}
pub(crate) fn request(payload: &str) -> Result<AssistanceRequest, BridgeError> {
    if payload.len() > 131072 {
        return Err(BridgeError::new(
            "invalid_argument",
            "Assistance request too large",
        ));
    }
    serde_json::from_str(payload)
        .map_err(|error| BridgeError::new("invalid_argument", error.to_string()))
}

pub(crate) fn permission_names(grants: &[Permission]) -> Vec<String> {
    grants
        .iter()
        .filter_map(|permission| {
            Some(
                match permission {
                    Permission::View => "view",
                    Permission::Input => "input",
                    Permission::ClipboardRead => "clipboardRead",
                    Permission::ClipboardWrite => "clipboardWrite",
                    Permission::FileRead => "fileRead",
                    Permission::FileWrite => "fileWrite",
                    Permission::Audio => "audio",
                    Permission::Voice => "voice",
                    Permission::Camera => "camera",
                    Permission::Restart => "restart",
                    Permission::Privacy => "privacy",
                    Permission::Annotation => "annotation",
                    Permission::Chat => "chat",
                    Permission::Terminal => "terminal",
                    Permission::Tunnel => "tunnel",
                    _ => return None,
                }
                .into(),
            )
        })
        .collect()
}
pub(crate) fn permissions(names: &[String]) -> Result<Vec<Permission>, BridgeError> {
    names
        .iter()
        .map(|name| match name.as_str() {
            "view" => Ok(Permission::View),
            "input" => Ok(Permission::Input),
            "clipboardRead" => Ok(Permission::ClipboardRead),
            "clipboardWrite" => Ok(Permission::ClipboardWrite),
            "fileRead" => Ok(Permission::FileRead),
            "fileWrite" => Ok(Permission::FileWrite),
            "audio" => Ok(Permission::Audio),
            "voice" => Ok(Permission::Voice),
            "camera" => Ok(Permission::Camera),
            "restart" => Ok(Permission::Restart),
            "privacy" => Ok(Permission::Privacy),
            "annotation" => Ok(Permission::Annotation),
            "chat" => Ok(Permission::Chat),
            "terminal" => Ok(Permission::Terminal),
            "tunnel" => Ok(Permission::Tunnel),
            _ => Err(BridgeError::new(
                "invalid_argument",
                "Invalid session permission",
            )),
        })
        .collect()
}
pub(crate) fn guest_scopes(names: &[String]) -> Result<Vec<String>, BridgeError> {
    let grants = permissions(names)?;
    for pair in [
        [Permission::ClipboardRead, Permission::ClipboardWrite],
        [Permission::FileRead, Permission::FileWrite],
    ] {
        if grants.contains(&pair[0]) != grants.contains(&pair[1]) {
            return Err(BridgeError::unsupported("directional guest scopes"));
        }
    }
    let mut scopes = Vec::new();
    for name in names {
        let scope = match name.as_str() {
            "clipboardRead" | "clipboardWrite" => "clipboard",
            "fileRead" | "fileWrite" => "file",
            name => name,
        }
        .to_owned();
        if !scopes.contains(&scope) {
            scopes.push(scope);
        }
    }
    Ok(scopes)
}

pub(crate) async fn client_call(
    desk: Option<kd_sdk::KubeDesk>,
    id: Option<String>,
    account: Option<kd_sdk::account::AccountClient>,
    request: AssistanceRequest,
) -> Result<String, BridgeError> {
    if request.kind == "guest_create" && account.is_none() {
        return Err(BridgeError::new(
            "not_signed_in",
            "Sign in before creating a guest share",
        ));
    }
    let desk = desk.ok_or_else(|| BridgeError::new("offline", "Start the client first"))?;
    let value = match request.kind.as_str() {
        "discover_lan" => {
            let devices = desk.discover_lan(std::time::Duration::from_secs(2)).await?;
            serde_json::Value::Array(devices.into_iter().map(|device| serde_json::json!({"id":device.id,"name":device.name,"fingerprint":device.fingerprint,"addresses":device.addresses})).collect())
        }
        "wake" => {
            desk.wake(
                &request.id,
                "255.255.255.255:9".parse().expect("static WOL endpoint"),
            )
            .await?;
            serde_json::Value::Null
        }
        "guest_create" => {
            if request.permissions.is_empty() || !(1..=3600).contains(&request.ttl_seconds) {
                return Err(BridgeError::new(
                    "invalid_argument",
                    "Guest shares need permissions and a TTL of 1 to 3600 seconds",
                ));
            }
            let scopes = guest_scopes(&request.permissions)?;
            let id = id.ok_or_else(|| {
                BridgeError::new("offline", "Register this device before sharing")
            })?;
            let share = account
                .as_ref()
                .ok_or(kd_sdk::Error::NotSignedIn)?
                .create_guest_link(&id, scopes, request.ttl_seconds)
                .await?;
            let mut grants = Vec::new();
            for scope in share.scopes {
                for name in match scope.as_str() {
                    "clipboard" => vec!["clipboardRead", "clipboardWrite"],
                    "file" => vec!["fileRead", "fileWrite"],
                    _ => vec![scope.as_str()],
                } {
                    if permissions(&[name.to_owned()]).is_ok() {
                        grants.push(name.to_owned());
                    }
                }
            }
            serde_json::json!({"url":share.guest_link,"expires_at":share.expires_at,"permissions":grants})
        }
        _ => {
            return Err(BridgeError::new(
                "invalid_argument",
                "Unknown client assistance operation",
            ));
        }
    };
    Ok(value.to_string())
}

#[derive(Clone, Serialize)]
pub(crate) struct State {
    pub audio_enabled: bool,
    pub volume: f64,
    pub privacy_enabled: bool,
    pub privacy_blocks_input: bool,
    pub recording_path: Option<String>,
    pub recording_required: bool,
    pub waiting_restart: bool,
    /// The user turned the sound on. That stays so while it cannot be played.
    #[serde(skip)]
    sound_wanted: bool,
}
impl Default for State {
    fn default() -> Self {
        Self {
            audio_enabled: false,
            volume: 1.0,
            privacy_enabled: false,
            privacy_blocks_input: false,
            recording_path: None,
            recording_required: false,
            waiting_restart: false,
            sound_wanted: false,
        }
    }
}
impl State {
    /// The state of `session`, which takes the place of one with this state. Only the choices
    /// about sound are kept.
    pub fn carried_over(&self, session: &RemoteSession) -> Self {
        let mut state = Self {
            audio_enabled: self.sound_wanted,
            sound_wanted: self.sound_wanted,
            volume: self.volume,
            ..Default::default()
        };
        state.revoke(&session.permissions());
        let _ = session.set_audio_volume(state.volume as f32);
        state
    }
    pub fn emit(&self, id: &str) {
        emit(NativeEvent {
            kind: "assistance".into(),
            session_id: id.into(),
            text: serde_json::to_string(self).expect("serializable assistance state"),
            ..Default::default()
        });
    }
    pub fn revoke(&mut self, grants: &[Permission]) {
        if !grants.contains(&Permission::Audio) {
            self.audio_enabled = false;
            self.sound_wanted = false;
        }
        if !grants.contains(&Permission::Privacy) {
            self.privacy_enabled = false;
            self.privacy_blocks_input = false;
        }
    }
    /// Silences the sound of a session that is not on screen. The choice made for the
    /// session stays, so its sound is back when the session is.
    ///
    /// This can take until a lost path has recovered, so it is added to `tasks`. A task that
    /// brings the sound back returns whether that worked.
    pub fn follow_background(
        &self,
        session: &RemoteSession,
        background: bool,
        tasks: &mut JoinSet<Option<bool>>,
    ) {
        if self.sound_wanted {
            let features = session.features();
            tasks.spawn_local(async move {
                let result = features.set_audio_enabled(!background).await;
                (!background).then_some(result.is_ok())
            });
        }
    }
    pub async fn apply(
        &mut self,
        session: &RemoteSession,
        request: AssistanceRequest,
    ) -> Result<(), BridgeError> {
        match request.kind.as_str() {
            "audio" => {
                if let Some(volume) = request.volume
                    && (!volume.is_finite() || !(0.0..=1.0).contains(&volume))
                {
                    return Err(BridgeError::new(
                        "invalid_argument",
                        "Audio volume must be between zero and one",
                    ));
                }
                if let Some(volume) = request.volume {
                    session.set_audio_volume(volume as f32)?;
                    self.volume = volume;
                }
                session.set_audio_enabled(request.enabled).await?;
                self.audio_enabled = request.enabled;
                self.sound_wanted = request.enabled;
            }
            "privacy" => {
                session
                    .set_privacy(request.enabled, request.block_input)
                    .await?;
                self.privacy_enabled = request.enabled;
                self.privacy_blocks_input = request.enabled && request.block_input;
            }
            "lock" | "logout" | "restart" => {
                if request.reconnect && request.kind != "restart" {
                    return Err(BridgeError::new(
                        "invalid_argument",
                        "Only restart supports reconnect",
                    ));
                }
                session
                    .power(match request.kind.as_str() {
                        "lock" => kd_sdk::PowerAction::Lock,
                        "logout" => kd_sdk::PowerAction::Logout,
                        _ => kd_sdk::PowerAction::Restart,
                    })
                    .await?;
            }
            "recording_start" => {
                let path = session.start_recording(&request.path).await?;
                self.recording_path = Some(path.to_string_lossy().into_owned());
            }
            "recording_stop" => {
                session.stop_recording()?;
                self.recording_path = None;
            }
            _ => {
                return Err(BridgeError::new(
                    "invalid_argument",
                    "Unknown assistance operation",
                ));
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };
    use std::time::Duration;

    #[derive(Default)]
    struct System(Arc<AtomicUsize>);
    struct Guard(Arc<AtomicUsize>);
    impl kd_sdk::PrivacyGuard for Guard {}
    impl Drop for Guard {
        fn drop(&mut self) {
            self.0.fetch_sub(1, Ordering::SeqCst);
        }
    }
    impl kd_sdk::SystemBackend for System {
        fn power(&self, _: kd_sdk::PowerAction) -> kd_assist::Result<()> {
            Ok(())
        }
        fn privacy(&self, _: bool) -> kd_assist::Result<Box<dyn kd_sdk::PrivacyGuard>> {
            self.0.fetch_add(1, Ordering::SeqCst);
            Ok(Box::new(Guard(self.0.clone())))
        }
        fn macs(&self) -> kd_assist::Result<Vec<[u8; 6]>> {
            Ok(vec![])
        }
    }
    #[test]
    fn encrypted_assistance_and_mid_session_permission_updates() {
        kd_sdk::run(async {
            tokio::time::timeout(Duration::from_secs(15), async {
                let root = tempfile::tempdir().unwrap();
                let system = Arc::new(System::default());
                let host_node = kd_sdk::KubeDesk::builder()
                    .data_dir(root.path().join("host"))
                    .server("")
                    .listen("127.0.0.1:0".parse().unwrap())
                    .build()
                    .unwrap();
                let grants = vec![
                    Permission::View,
                    Permission::Input,
                    Permission::Privacy,
                    Permission::Restart,
                    Permission::Chat,
                ];
                let mut host = host_node
                    .host(kd_sdk::HostOptions {
                        approval: kd_sdk::Approval::Auto,
                        pattern: true,
                        policy: kd_sdk::HostPolicy {
                            permissions: grants.clone(),
                            ..Default::default()
                        },
                        assistance: kd_sdk::AssistanceOptions {
                            system: system.clone(),
                            ..Default::default()
                        },
                        ..Default::default()
                    })
                    .await
                    .unwrap();
                let viewer = kd_sdk::KubeDesk::builder()
                    .data_dir(root.path().join("viewer"))
                    .server("")
                    .listen("127.0.0.1:0".parse().unwrap())
                    .build()
                    .unwrap();
                let mut session = viewer
                    .connect_direct(
                        host_node.local_addr().unwrap(),
                        None,
                        kd_sdk::ConnectOptions {
                            permissions: grants.clone(),
                            ..Default::default()
                        },
                    )
                    .await
                    .unwrap();
                let mut state = State::default();
                state
                    .apply(
                        &session,
                        request(r#"{"kind":"audio","enabled":false,"volume":0.25}"#).unwrap(),
                    )
                    .await
                    .unwrap();
                assert_eq!(state.volume, 0.25);
                let denied = state
                    .apply(
                        &session,
                        request(r#"{"kind":"audio","enabled":true}"#).unwrap(),
                    )
                    .await
                    .unwrap_err();
                assert_eq!(denied.code, "permission_denied");
                assert!(!state.audio_enabled);
                let mut before = state.clone();
                (before.audio_enabled, before.sound_wanted) = (true, true);
                let next = before.carried_over(&session);
                assert_eq!((next.audio_enabled, next.volume), (false, 0.25));
                state
                    .apply(
                        &session,
                        request(r#"{"kind":"privacy","enabled":true,"block_input":true}"#).unwrap(),
                    )
                    .await
                    .unwrap();
                assert_eq!(system.0.load(Ordering::SeqCst), 1);
                state
                    .apply(
                        &session,
                        request(r#"{"kind":"privacy","enabled":false}"#).unwrap(),
                    )
                    .await
                    .unwrap();
                assert_eq!(system.0.load(Ordering::SeqCst), 0);
                state
                    .apply(
                        &session,
                        request(r#"{"kind":"privacy","enabled":true}"#).unwrap(),
                    )
                    .await
                    .unwrap();
                let mut events = session.events();
                host.set_session_permissions(
                    session.session_id(),
                    vec![Permission::View, Permission::Chat],
                )
                .unwrap();
                let next = loop {
                    if let kd_sdk::SessionEvent::Permissions(grants) = events.recv().await.unwrap()
                    {
                        break grants;
                    }
                };
                state.revoke(&next);
                assert_eq!(permission_names(&next), ["view", "chat"]);
                assert!(!state.privacy_enabled);
                while system.0.load(Ordering::SeqCst) != 0 {
                    tokio::task::yield_now().await;
                }
                assert_eq!(
                    state
                        .apply(
                            &session,
                            request(r#"{"kind":"privacy","enabled":true}"#).unwrap()
                        )
                        .await
                        .unwrap_err()
                        .code,
                    "permission_denied"
                );
                host.set_session_permissions(session.session_id(), grants)
                    .unwrap();
                while !session.permissions().contains(&Permission::Input) {
                    tokio::task::yield_now().await;
                }
                session.set_view_only(true).await.unwrap();
                assert!(
                    session
                        .send_input(kd_sdk::InputEvent::Text("blocked".into()))
                        .await
                        .is_err()
                );
                session.set_view_only(false).await.unwrap();
                session
                    .send_input(kd_sdk::InputEvent::Text("allowed".into()))
                    .await
                    .unwrap();
                let path = root.path().join("session.capture");
                state
                    .apply(
                        &session,
                        AssistanceRequest {
                            kind: "recording_start".into(),
                            path: path.to_string_lossy().into_owned(),
                            ..Default::default()
                        },
                    )
                    .await
                    .unwrap();
                let container = std::path::PathBuf::from(state.recording_path.as_ref().unwrap());
                assert_ne!(container, path);
                assert!(
                    container
                        .extension()
                        .is_some_and(|ext| ext == "webm" || ext == "mp4")
                );
                for _ in 0..3 {
                    session.next_frame().await.unwrap();
                }
                state
                    .apply(&session, request(r#"{"kind":"recording_stop"}"#).unwrap())
                    .await
                    .unwrap();
                assert!(std::fs::metadata(container).unwrap().len() > 100);
                assert!(!path.exists());
                assert!(state.recording_path.is_none());
                session.close().await.unwrap();
                host.stop().await.unwrap();
            })
            .await
            .unwrap();
        })
        .unwrap();
    }

    #[test]
    fn approval_expands_product_grants_and_never_allows_later_escalation() {
        kd_sdk::run(async {
            tokio::time::timeout(Duration::from_secs(15), async {
                let root = tempfile::tempdir().unwrap();
                let mut approved = crate::runtime::wire_permissions(&["view".into(), "input".into()]).unwrap();
                assert_eq!(approved.contains(&Permission::Privacy), !cfg!(target_os = "linux"));
                assert!(approved.contains(&Permission::Chat));
                assert!(crate::runtime::wire_permissions(&[]).unwrap().is_empty());
                let node = kd_sdk::KubeDesk::builder().data_dir(root.path().join("host")).server("").listen("127.0.0.1:0".parse().unwrap()).build().unwrap();
                assert_eq!(approved.contains(&Permission::Annotation), cfg!(any(target_os = "macos", windows, target_os = "linux")));
                let mut policy = approved.clone();
                policy.push(Permission::Audio);
                // Pattern hosting has no native overlay or negotiated annotation channel.
                approved.retain(|permission| *permission != Permission::Annotation);
                let mut host = node.host(kd_sdk::HostOptions { approval: kd_sdk::Approval::Prompt, pattern: true, policy: kd_sdk::HostPolicy { permissions: policy.clone(), ..Default::default() }, ..Default::default() }).await.unwrap();
                let viewer = kd_sdk::KubeDesk::builder().data_dir(root.path().join("viewer")).server("").listen("127.0.0.1:0".parse().unwrap()).build().unwrap();
                let connecting = viewer.connect_direct(node.local_addr().unwrap(), None, kd_sdk::ConnectOptions { permissions: policy.clone(), ..Default::default() });
                tokio::pin!(connecting);
                let mut session = loop {
                    tokio::select! {
                        session = &mut connecting => break session.unwrap(),
                        event = host.next_event() => if let kd_sdk::HostEvent::ConnectionRequest(request) = event.unwrap() { assert!(host.approve_permissions(request.request_id, Some(approved.clone()))); }
                    }
                };
                assert_eq!(session.permissions().len(), approved.len());
                assert!(approved.iter().all(|grant| session.permissions().contains(grant)));
                assert!(matches!(host.set_session_permissions(session.session_id(), policy), Err(kd_sdk::Error::PermissionDenied)));
                let mut events = session.events();
                host.set_session_permissions(session.session_id(), vec![Permission::View]).unwrap();
                loop { if let kd_sdk::SessionEvent::Permissions(grants) = events.recv().await.unwrap() { assert_eq!(grants, [Permission::View]); break; } }
                host.set_session_permissions(session.session_id(), approved.clone()).unwrap();
                loop { if let kd_sdk::SessionEvent::Permissions(grants) = events.recv().await.unwrap() { assert_eq!(grants, approved); break; } }
                session.close().await.unwrap();
                host.stop().await.unwrap();
            }).await.unwrap();
        }).unwrap();
    }

    #[test]
    fn boundary_errors_and_directional_guest_grants_are_preserved() {
        assert!(request(r#"{"kind":"audio","unknown":true}"#).is_err());
        assert!(request(&"x".repeat(131073)).is_err());
        assert_eq!(
            guest_scopes(&["clipboardRead".into()]).unwrap_err().code,
            "unsupported"
        );
        assert_eq!(
            guest_scopes(&[
                "view".into(),
                "clipboardRead".into(),
                "clipboardWrite".into()
            ])
            .unwrap(),
            ["view", "clipboard"]
        );
        kd_sdk::run(async {
            let error = client_call(
                None,
                None,
                None,
                AssistanceRequest {
                    kind: "guest_create".into(),
                    ..Default::default()
                },
            )
            .await
            .unwrap_err();
            assert_eq!(error.code, "not_signed_in");
            let root = tempfile::tempdir().unwrap();
            let desk = kd_sdk::KubeDesk::builder()
                .data_dir(root.path())
                .server("")
                .listen("127.0.0.1:0".parse().unwrap())
                .build()
                .unwrap();
            let error = client_call(
                Some(desk),
                None,
                None,
                AssistanceRequest {
                    kind: "wake".into(),
                    id: "device-one".into(),
                    ..Default::default()
                },
            )
            .await
            .unwrap_err();
            assert_eq!(error.code, "not_found");
        })
        .unwrap();
    }
}
