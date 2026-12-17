use crate::Permission;
use serde::Deserialize;
use std::path::PathBuf;

/// Locally configured limits, intersected with server policy and controller requests.
#[derive(Clone, Debug)]
pub struct HostPolicy {
    /// Maximum permissions a local authorization decision may grant.
    pub permissions: Vec<Permission>,
    /// Optional directory that contains every remotely accessible file.
    pub file_root: Option<PathBuf>,
    /// Restricts tunnel targets to resolved loopback addresses.
    pub tunnel_localhost_only: bool,
    /// Echoes chat for diagnostic clients in addition to emitting host events.
    pub echo_chat: bool,
    /// Requires local recording by a cooperating controller before media is allowed.
    pub recording_required: bool,
    /// Local inactivity ceiling; zero disables it.
    pub idle_disconnect_minutes: u32,
}
impl Default for HostPolicy {
    fn default() -> Self {
        Self {
            permissions: supported_permissions(),
            file_root: None,
            tunnel_localhost_only: true,
            echo_chat: true,
            recording_required: false,
            idle_disconnect_minutes: 0,
        }
    }
}
/// Permissions implemented by this build.
pub fn supported_permissions() -> Vec<Permission> {
    kd_session::runtime::available_permissions()
}
#[derive(Clone, Debug, PartialEq, Eq)]
/// Effective host restrictions after applying local and server policy.
pub struct EffectivePolicy {
    /// Intersection of server grants and locally configured limits.
    pub permissions: Vec<Permission>,
    /// Whether a local approval decision is mandatory.
    pub require_approval: bool,
    /// Whether password authentication can be offered.
    pub allow_password_auth: bool,
    /// Whether server policy permits the host's first-contact protections.
    pub fraud_warnings: bool,
    /// Whether a cooperating controller must keep recording active.
    pub recording_required: bool,
    /// Server inactivity ceiling intersected with the local host policy.
    pub idle_disconnect_minutes: u32,
    /// Original server value for display.
    pub server_idle_disconnect_minutes: u32,
    /// Whether the local device may send casts.
    pub cast_send: bool,
    /// Whether the local device may receive casts.
    pub cast_receive: bool,
    /// Whether either role may participate in a second-screen session.
    pub second_screen: bool,
    /// Whether this device may participate in keyboard and mouse sharing.
    pub kvm: bool,
}
impl HostPolicy {
    /// Resolves untrusted server policy without expanding local limits.
    pub fn apply_server(&self, json: &str) -> crate::Result<EffectivePolicy> {
        EffectivePolicy::server(json, self).map_err(|e| crate::Error::Configuration(e.to_string()))
    }
}
impl EffectivePolicy {
    pub(crate) fn local(local: &HostPolicy) -> Self {
        Self {
            permissions: local.permissions.clone(),
            require_approval: false,
            allow_password_auth: true,
            fraud_warnings: true,
            recording_required: local.recording_required,
            idle_disconnect_minutes: local.idle_disconnect_minutes,
            server_idle_disconnect_minutes: 0,
            cast_send: true,
            cast_receive: true,
            second_screen: true,
            kvm: true,
        }
    }
    pub(crate) fn server(json: &str, local: &HostPolicy) -> serde_json::Result<Self> {
        #[derive(Deserialize)]
        struct ServerPolicy {
            allow_password_auth: bool,
            require_approval: bool,
            allow_unattended: bool,
            permissions: ServerPermissions,
            #[serde(default = "default_true")]
            fraud_warnings: bool,
            #[serde(default)]
            recording: String,
            #[serde(default)]
            idle_disconnect_minutes: u32,
        }
        #[derive(Deserialize)]
        struct ServerPermissions {
            #[serde(default = "default_true")]
            cast_send: bool,
            #[serde(default = "default_true")]
            cast_receive: bool,
            #[serde(default = "default_true")]
            second_screen: bool,
            #[serde(default = "default_true")]
            kvm: bool,
            view: bool,
            input: bool,
            #[serde(default)]
            annotation: Option<bool>,
            clipboard: bool,
            file: bool,
            terminal: bool,
            tunnel: bool,
            #[serde(default)]
            audio: bool,
            #[serde(default)]
            voice: bool,
            #[serde(default)]
            camera: bool,
            #[serde(default)]
            restart: bool,
            #[serde(default)]
            agent: bool,
        }
        let server: ServerPolicy = serde_json::from_str(json)?;
        if server.idle_disconnect_minutes > 525600 {
            return Err(serde::de::Error::custom(
                "idle_disconnect_minutes exceeds the supported server policy limit",
            ));
        }
        let permissions = local
            .permissions
            .iter()
            .copied()
            .filter(|permission| match permission {
                Permission::View => server.permissions.view,
                Permission::Input => server.permissions.input,
                Permission::Annotation => server
                    .permissions
                    .annotation
                    .unwrap_or(server.permissions.input),
                Permission::ClipboardRead | Permission::ClipboardWrite => {
                    server.permissions.clipboard
                }
                Permission::FileRead | Permission::FileWrite => server.permissions.file,
                Permission::Terminal => server.permissions.terminal,
                Permission::Tunnel => server.permissions.tunnel,
                Permission::Chat => true,
                Permission::Audio => server.permissions.audio,
                Permission::Voice => server.permissions.voice,
                Permission::Camera => server.permissions.camera,
                Permission::Restart => server.permissions.restart,
                Permission::Privacy => server.permissions.view && server.permissions.input,
                Permission::Agent => server.permissions.agent,
                _ => false,
            })
            .collect();
        Ok(Self {
            permissions,
            require_approval: server.require_approval
                || !server.allow_unattended
                || !server.allow_password_auth,
            allow_password_auth: server.allow_password_auth,
            fraud_warnings: server.fraud_warnings,
            recording_required: local.recording_required || server.recording == "always",
            idle_disconnect_minutes: stricter_idle(
                local.idle_disconnect_minutes,
                server.idle_disconnect_minutes,
            ),
            server_idle_disconnect_minutes: server.idle_disconnect_minutes,
            cast_send: server.permissions.cast_send,
            cast_receive: server.permissions.cast_receive,
            second_screen: server.permissions.second_screen,
            kvm: server.permissions.kvm,
        })
    }
}

fn default_true() -> bool {
    true
}

/// Maps server-issued guest scopes to exact wire grants. Unknown scopes grant nothing.
pub(crate) fn scope_permissions(scopes: &[String]) -> Vec<Permission> {
    supported_permissions()
        .into_iter()
        .filter(|permission| {
            let name = match permission {
                Permission::View => "view",
                Permission::Input => "input",
                Permission::Annotation => {
                    return scopes
                        .iter()
                        .any(|scope| scope == "input" || scope == "annotation");
                }
                Permission::ClipboardRead | Permission::ClipboardWrite => "clipboard",
                Permission::FileRead | Permission::FileWrite => "file",
                Permission::Audio => "audio",
                Permission::Voice => "voice",
                Permission::Camera => "camera",
                Permission::Restart => "restart",
                Permission::Privacy => "privacy",
                Permission::Terminal => "terminal",
                Permission::Tunnel => "tunnel",
                Permission::Chat => "chat",
                Permission::Agent => "agent",
                _ => return false,
            };
            scopes.iter().any(|scope| scope == name)
        })
        .collect()
}

/// Selects the smaller nonzero inactivity ceiling.
pub(crate) fn stricter_idle(local: u32, server: u32) -> u32 {
    match (local, server) {
        (0, other) | (other, 0) => other,
        _ => local.min(server),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn oversized_server_idle_values_are_rejected_at_the_policy_boundary() {
        let value = serde_json::json!({"allow_password_auth":true,"require_approval":false,"allow_unattended":true,"permissions":{"view":true,"input":true,"clipboard":true,"file":true,"terminal":true,"tunnel":true},"idle_disconnect_minutes":u32::MAX});
        assert!(
            HostPolicy::default()
                .apply_server(&value.to_string())
                .is_err()
        );
    }
    #[test]
    fn voice_requires_both_local_and_server_permission() {
        for (local, server, expected) in [
            (true, None, false),
            (true, Some(false), false),
            (true, Some(true), true),
            (false, Some(true), false),
        ] {
            let policy = HostPolicy {
                permissions: if local {
                    vec![Permission::Voice]
                } else {
                    vec![]
                },
                ..Default::default()
            };
            let mut value = serde_json::json!({"allow_password_auth":true,"require_approval":false,"allow_unattended":true,"permissions":{"view":true,"input":true,"clipboard":true,"file":true,"audio":true,"terminal":true,"tunnel":true}});
            if let Some(server) = server {
                value["permissions"]["voice"] = serde_json::json!(server);
            }
            let effective = policy.apply_server(&value.to_string()).unwrap();
            assert_eq!(effective.permissions.contains(&Permission::Voice), expected);
            assert!(effective.fraud_warnings);
        }
    }
    #[test]
    fn inactivity_parses_server_policy_and_chooses_the_strictest_nonzero_limit() {
        for (local, server, expected) in [(0, 0, 0), (1, 0, 1), (0, 2, 2), (3, 2, 2), (1, 2, 1)] {
            let policy = HostPolicy {
                idle_disconnect_minutes: local,
                ..Default::default()
            };
            let value = serde_json::json!({"allow_password_auth":true,"require_approval":false,"allow_unattended":true,"permissions":{"view":true,"input":true,"clipboard":true,"file":true,"terminal":true,"tunnel":true},"idle_disconnect_minutes":server});
            let effective = policy.apply_server(&value.to_string()).unwrap();
            assert_eq!(effective.idle_disconnect_minutes, expected);
            assert_eq!(effective.server_idle_disconnect_minutes, server);
        }
    }
}
