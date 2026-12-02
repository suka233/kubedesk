use crate::{api::BridgeError, assistance::AssistanceRequest, service_host::ServiceHost};
use kd_agent::control_protocol::Command;

pub(crate) fn state_json(
    security: &kd_sdk::HostSecuritySettings,
    lock: kd_sdk::SettingsLockState,
) -> String {
    serde_json::json!({
        "hostSecurity": security,
        "hasSettingsPin": lock.has_pin,
        "settingsLocked": lock.locked,
        "settingsUnlockedUntilMs": lock.unlocked_until_ms,
        "settingsPinRevision": lock.pin_revision,
    })
    .to_string()
}

pub(crate) fn handles(kind: &str) -> bool {
    matches!(
        kind,
        "host_security"
            | "device_id"
            | "settings_state"
            | "settings_unlock"
            | "settings_lock"
            | "settings_pin"
            | "settings_check"
    )
}

pub(crate) async fn call(
    node: Option<&kd_sdk::unstable_internal::Node>,
    host: Option<&kd_sdk::HostHandle>,
    service: Option<&ServiceHost>,
    request: AssistanceRequest,
) -> Result<String, BridgeError> {
    if let Some(service) = service {
        if !service.security_supported() {
            return Err(BridgeError::unsupported(
                "host security on this service version",
            ));
        }
        if request.kind == "settings_state" {
            return Ok(service.security_state());
        }
        let command = match request.kind.as_str() {
            "host_security" => Command::HostSecurity {
                settings: request.host_security.ok_or_else(|| {
                    BridgeError::new("invalid_argument", "hostSecurity is missing")
                })?,
            },
            "device_id" => Command::DeviceId { id: request.id },
            "settings_unlock" => Command::UnlockSettings { pin: request.text },
            "settings_lock" => Command::LockSettings,
            "settings_pin" => Command::SetSettingsPin {
                pin: request.password,
            },
            "settings_check" => Command::CheckSettingsUnlocked,
            _ => {
                return Err(BridgeError::new(
                    "invalid_argument",
                    "Unknown settings operation",
                ));
            }
        };
        return service.call(command).await.map(|value| value.to_string());
    }
    let node = node.ok_or_else(|| BridgeError::new("offline", "Client unavailable"))?;
    let host_required = || host.ok_or_else(|| BridgeError::new("offline", "Hosting unavailable"));
    match request.kind.as_str() {
        "host_security" => host_required()?.set_host_security(
            request
                .host_security
                .ok_or_else(|| BridgeError::new("invalid_argument", "hostSecurity is missing"))?,
        )?,
        "device_id" => {
            return Ok(
                serde_json::to_string(&host_required()?.set_device_id(&request.id).await?)
                    .expect("serializable identifier"),
            );
        }
        "settings_unlock" => node
            .unlock_settings(&request.text)
            .map_err(kd_sdk::Error::from)?,
        "settings_lock" => node.lock_settings(),
        "settings_pin" => node
            .set_settings_pin(request.password.as_deref())
            .map_err(kd_sdk::Error::from)?,
        "settings_check" => node
            .require_settings_unlocked()
            .map_err(kd_sdk::Error::from)?,
        "settings_state" => {}
        _ => {
            return Err(BridgeError::new(
                "invalid_argument",
                "Unknown settings operation",
            ));
        }
    }
    let security = host.map_or_else(
        || node.stored_host_security(),
        kd_sdk::HostHandle::host_security,
    );
    Ok(state_json(&security, node.settings_lock_state()))
}
