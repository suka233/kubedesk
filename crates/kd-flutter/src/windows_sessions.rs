use kd_sdk::{
    WindowsSessionCandidate, WindowsSessionConnection, WindowsSessionControl, WindowsSessionKind,
    WindowsSessionPhase, WindowsSessionSelection, WindowsSessions,
};
use serde_json::{Value, json};
use tokio::sync::watch;

use crate::api::{BridgeError, NativeEvent};

fn candidate(candidate: &WindowsSessionCandidate) -> Value {
    let selectable = candidate.connection() == WindowsSessionConnection::Active;
    json!({
        "id": candidate.id,
        "key": candidate.key.to_string(),
        "kind": if candidate.kind() == WindowsSessionKind::Console { "console" } else { "rdp" },
        "state": if selectable { "active" } else { "disconnected" },
        "username": (!candidate.username.is_empty()).then_some(&candidate.username),
        "logon_time_ms": candidate.logon_time_ms,
    })
}

fn snapshot(state: Option<&WindowsSessions>) -> Value {
    let phase = match state.map(|state| state.status.phase()) {
        None => "unsupported",
        Some(WindowsSessionPhase::Active) => "active",
        Some(WindowsSessionPhase::Disconnected) => "disconnected",
        Some(WindowsSessionPhase::Unavailable) => "unavailable",
        Some(WindowsSessionPhase::Choosing | WindowsSessionPhase::Unspecified) => "choosing",
    };
    json!({
        "phase": phase,
        "epoch": state.map_or(0, active_epoch).to_string(),
        "candidates": state.map_or_else(Vec::new, |state| state.candidates().iter().map(candidate).collect()),
        "current": state.and_then(WindowsSessions::current).map(candidate),
    })
}

pub(crate) fn active_epoch(state: &WindowsSessions) -> u64 {
    if state.status.phase() == WindowsSessionPhase::Active {
        state.status.input_epoch
    } else {
        0
    }
}

/// Whether the session ends with the login it is attached to.
pub(crate) fn follows_login(state: &WindowsSessions) -> bool {
    active_epoch(state) != 0 && !state.status.detached
}

pub(crate) async fn next(
    receiver: &mut Option<watch::Receiver<WindowsSessions>>,
) -> WindowsSessions {
    if let Some(receiver) = receiver
        && receiver.changed().await.is_ok()
    {
        return receiver.borrow_and_update().clone();
    }
    *receiver = None;
    std::future::pending().await
}

pub(crate) fn emit(session_id: &str, state: Option<&WindowsSessions>) {
    crate::runtime::emit(NativeEvent {
        kind: "windows_sessions".into(),
        session_id: session_id.into(),
        text: snapshot(state).to_string(),
        ..Default::default()
    });
}

pub(crate) async fn call(
    control: Option<&WindowsSessionControl>,
    kind: &str,
    request: &Value,
) -> Result<String, BridgeError> {
    if kind == "windows_session_state" {
        let state = control.map(|control| control.subscribe().borrow().clone());
        return Ok(snapshot(state.as_ref()).to_string());
    }
    let control = control.ok_or_else(|| {
        BridgeError::new("unsupported", "Windows session selection is unavailable")
    })?;
    if kind != "windows_session_select" {
        return Err(BridgeError::new(
            "invalid_argument",
            "Unknown Windows session operation",
        ));
    }
    let id = request["id"].as_u64().and_then(|id| u32::try_from(id).ok());
    let key = request["key"]
        .as_str()
        .and_then(|key| key.parse::<u64>().ok());
    let (Some(id), Some(key)) = (id, key) else {
        return Err(BridgeError::new(
            "invalid_argument",
            "Expected Windows session ID and login key",
        ));
    };
    let observed = control.subscribe();
    let candidate = observed
        .borrow()
        .candidates()
        .iter()
        .find(|candidate| candidate.id == id && candidate.key == key)
        .cloned()
        .ok_or_else(|| BridgeError::new("stale", "The Windows login has changed"))?;
    match control.select(&candidate).await? {
        WindowsSessionSelection::Selected => Ok(Value::Null.to_string()),
        WindowsSessionSelection::Denied => Err(BridgeError::new(
            "rejected",
            "The selected Windows session declined the request",
        )),
        WindowsSessionSelection::Disconnected => Err(BridgeError::new(
            "disconnected",
            "The Windows session is disconnected",
        )),
        WindowsSessionSelection::Stale => {
            Err(BridgeError::new("stale", "The Windows login has changed"))
        }
        WindowsSessionSelection::Busy => Err(BridgeError::new(
            "busy",
            "A Windows session selection is already in progress",
        )),
        _ => Err(BridgeError::new(
            "unavailable",
            "The Windows desktop is unavailable",
        )),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_forwarding_session_follows_no_login() {
        let mut state = WindowsSessions::default();
        assert!(!follows_login(&state));
        state.status.phase = WindowsSessionPhase::Active as i32;
        state.status.input_epoch = 1;
        assert!(follows_login(&state));
        state.status.detached = true;
        assert!(!follows_login(&state));
    }
}
