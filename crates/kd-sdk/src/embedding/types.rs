use std::path::PathBuf;

use crate::{InputEvent, MouseButtonKind, Permission, WheelUnit};
use serde::Deserialize;

use super::{RpcError, error::Result};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Initialize {
    pub server: String,
    pub data_dir: Option<PathBuf>,
    pub device_name: Option<String>,
    pub brand: Option<Brand>,
    #[serde(default)]
    pub log: bool,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Brand {
    pub product_name: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct HostStart {
    pub password: Option<String>,
    #[serde(default)]
    pub one_time_password: bool,
    pub approval: Approval,
    #[serde(default = "host_permissions")]
    pub permissions: Vec<String>,
    pub file_root: Option<PathBuf>,
    #[serde(default = "yes")]
    pub tunnel_localhost_only: bool,
}
#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "lowercase")]
pub(super) enum Approval {
    Auto,
    Host,
    Deny,
}

#[derive(Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Connect {
    pub peer_id: String,
    pub recording: Option<PathBuf>,
    #[serde(default)]
    pub view_only: bool,
    #[serde(default)]
    pub connect_code: String,
    pub password: Option<String>,
    #[serde(default)]
    pub path: Path,
    #[serde(default = "connect_permissions")]
    pub permissions: Vec<String>,
}
#[derive(Clone, Copy, Default, Deserialize)]
#[serde(rename_all = "lowercase")]
pub(super) enum Path {
    #[default]
    Auto,
    Direct,
    Relay,
}
impl From<Path> for crate::ConnectionPath {
    fn from(path: Path) -> Self {
        match path {
            Path::Auto => Self::Auto,
            Path::Direct => Self::DirectOnly,
            Path::Relay => Self::RelayOnly,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct SessionId {
    pub session_id: String,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Chat {
    pub session_id: String,
    pub text: String,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Respond {
    pub request_id: String,
    pub approve: bool,
    pub permissions: Option<Vec<String>>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Empty {}

fn yes() -> bool {
    true
}
pub(super) fn host_permissions() -> Vec<String> {
    let permissions = crate::available_permissions()
        .into_iter()
        .filter(|permission| *permission != Permission::Agent)
        .collect::<Vec<_>>();
    permission_names(&permissions)
        .into_iter()
        .map(str::to_owned)
        .collect()
}
fn connect_permissions() -> Vec<String> {
    vec!["chat".into()]
}
pub(super) fn permission_names(permissions: &[Permission]) -> Vec<&'static str> {
    permissions
        .iter()
        .map(|permission| match permission {
            Permission::View => "view",
            Permission::Input => "input",
            Permission::Chat => "chat",
            Permission::ClipboardRead => "clipboard_read",
            Permission::ClipboardWrite => "clipboard_write",
            Permission::FileRead => "file_read",
            Permission::FileWrite => "file_write",
            Permission::Terminal => "terminal",
            Permission::Tunnel => "tunnel",
            Permission::Audio => "audio",
            Permission::Voice => "voice",
            Permission::Camera => "camera",
            Permission::Restart => "restart",
            Permission::Privacy => "privacy",
            Permission::Annotation => "annotation",
            _ => "unsupported",
        })
        .collect()
}
pub(super) fn permissions(values: Vec<String>, _controller: bool) -> Result<Vec<Permission>> {
    let mut result = Vec::new();
    for name in values {
        let permission = match name.as_str() {
            "view" => Permission::View,
            "input" => Permission::Input,
            "chat" => Permission::Chat,
            "clipboard_read" => Permission::ClipboardRead,
            "clipboard_write" => Permission::ClipboardWrite,
            "file_read" => Permission::FileRead,
            "file_write" => Permission::FileWrite,
            "terminal" => Permission::Terminal,
            "tunnel" => Permission::Tunnel,
            "audio" => Permission::Audio,
            "voice" => Permission::Voice,
            "camera" => Permission::Camera,
            "restart" => Permission::Restart,
            "privacy" => Permission::Privacy,
            "annotation" => Permission::Annotation,
            _ => {
                return Err(RpcError::protocol(
                    -32602,
                    format!("unsupported permission {name}"),
                ));
            }
        };
        if !crate::available_permissions().contains(&permission) {
            return Err(crate::Error::Unsupported(match permission {
                Permission::View | Permission::Camera => "screen",
                Permission::Input => "input",
                Permission::ClipboardRead | Permission::ClipboardWrite => "clipboard",
                Permission::FileRead | Permission::FileWrite => "files",
                Permission::Terminal => "terminal",
                Permission::Tunnel => "tunnel",
                Permission::Audio | Permission::Voice => "audio",
                Permission::Restart | Permission::Privacy => "assist",
                _ => "permission",
            })
            .into());
        }
        if !result.contains(&permission) {
            result.push(permission);
        }
    }
    Ok(result)
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub(super) enum Input {
    MouseMove { display_id: u64, x: i32, y: i32 },
    MouseButton { button: Button, down: bool },
    Wheel { dx: f64, dy: f64, unit: Unit },
    Key { code: String, down: bool },
    Text { text: String },
}
#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
pub(super) enum Button {
    Left,
    Right,
    Middle,
    Back,
    Forward,
}
#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
pub(super) enum Unit {
    Pixel,
    Line,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct SendInput {
    pub session_id: String,
    pub event: Input,
}
impl Input {
    pub fn event(self) -> Result<InputEvent> {
        Ok(match self {
            Self::MouseMove { display_id, x, y } => InputEvent::MouseMove { display_id, x, y },
            Self::MouseButton { button, down } => InputEvent::MouseButton {
                button: match button {
                    Button::Left => MouseButtonKind::Left,
                    Button::Right => MouseButtonKind::Right,
                    Button::Middle => MouseButtonKind::Middle,
                    Button::Back => MouseButtonKind::Back,
                    Button::Forward => MouseButtonKind::Forward,
                },
                down,
            },
            Self::Wheel { dx, dy, unit } => InputEvent::Wheel {
                dx,
                dy,
                unit: match unit {
                    Unit::Pixel => WheelUnit::Pixel,
                    Unit::Line => WheelUnit::Line,
                },
            },
            Self::Key { code, down } => {
                if !crate::is_physical_key_supported(&code) {
                    return Err(RpcError::protocol(-32602, "unsupported physical key code"));
                }
                InputEvent::Key { code, down }
            }
            Self::Text { text } => InputEvent::Text(text),
        })
    }
}
