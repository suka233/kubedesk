use kd_sdk::{
    FeatureHandle, HostControl, PowerAction, PresencePoint, SessionCollaboration,
    unstable_internal::collaboration as wire_json,
};
use serde::Deserialize;
use serde_json::{Value, json};
use tokio::task::AbortHandle;

use crate::{
    api::{BridgeError, NativeEvent},
    assistance::AssistanceRequest,
    features::failure,
    runtime::emit,
};

fn session_event(id: &str, kind: &str, value: Value) {
    emit(NativeEvent {
        session_id: id.into(),
        kind: kind.into(),
        text: value.to_string(),
        ..Default::default()
    });
}

pub(crate) fn host_event(kind: &str, value: Value) {
    session_event("", kind, value);
}

pub(crate) struct HostObserver {
    changes: kd_sdk::CollaborationChanges<Vec<kd_sdk::HostCollaborationState>>,
    events: tokio::sync::broadcast::Receiver<kd_sdk::HostCollaborationEvent>,
    chat: tokio::sync::broadcast::Receiver<kd_sdk::HostGroupChatMessage>,
}

impl HostObserver {
    pub(crate) fn new(handle: kd_sdk::HostCollaborationHandle) -> Self {
        let mut changes = handle.changes();
        host_event("host_collaboration", wire_json::desktops(&changes.latest()));
        Self {
            changes,
            events: handle.events(),
            chat: handle.group_chat().messages(),
        }
    }

    pub(crate) async fn next(&mut self) -> Option<(&'static str, Value)> {
        loop {
            tokio::select! {
                changes = self.changes.changed() => {
                    return Some(("host_collaboration", wire_json::desktops(&changes.ok()?)));
                }
                notice = self.events.recv() => match notice {
                    Ok(notice) => return Some(("host_collaboration_notice", wire_json::host_event(&notice))),
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {},
                    Err(tokio::sync::broadcast::error::RecvError::Closed) => return None,
                },
                chat = self.chat.recv() => match chat {
                    Ok(message) => return Some(("host_group_chat", wire_json::host_chat_message(&message))),
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {},
                    Err(tokio::sync::broadcast::error::RecvError::Closed) => return None,
                }
            }
        }
    }
}

pub(crate) fn unavailable(id: &str) {
    session_event(id, "collaboration_state", Value::Null);
}

pub(crate) fn present_chat(id: String, chat: Option<kd_sdk::GroupChat>) -> Option<AbortHandle> {
    let Some(chat) = chat else {
        session_event(&id, "group_chat_state", Value::Null);
        return None;
    };
    let (joined, mut updates) = chat.updates();
    let status = |joined: Option<kd_sdk::GroupChatJoined>| {
        json!({
            "joined": joined.as_ref().map(wire_json::chat_join),
        })
    };
    session_event(&id, "group_chat_state", status(joined));
    Some(
        tokio::task::spawn_local(async move {
            loop {
                match updates.recv().await {
                    Ok(kd_sdk::GroupChatUpdate::Joined(joined)) => {
                        session_event(&id, "group_chat_state", status(joined));
                    }
                    Ok(kd_sdk::GroupChatUpdate::Message(message)) => {
                        session_event(&id, "group_chat_message", wire_json::chat_message(&message));
                    }
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {
                        let (joined, next) = chat.updates();
                        updates = next;
                        session_event(&id, "group_chat_state", status(joined));
                    }
                    Err(tokio::sync::broadcast::error::RecvError::Closed) => return,
                }
            }
        })
        .abort_handle(),
    )
}

pub(crate) fn present_ink(
    id: String,
    reader: Option<kd_sdk::AnnotationReader>,
) -> Option<AbortHandle> {
    let Some(reader) = reader else {
        session_event(&id, "session_ink", Value::Null);
        return None;
    };
    let mut updates = reader.subscribe();
    Some(
        tokio::task::spawn_local(async move {
            while let Ok(update) = updates.recv().await {
                session_event(&id, "session_ink", json!(&*update));
            }
        })
        .abort_handle(),
    )
}

pub(crate) fn present(id: String, api: SessionCollaboration) -> AbortHandle {
    let mut state = api.changes();
    let mut follow = api.follow_operator_changes();
    let mut positions = api.holder_positions();
    let mut pointers = api.pointers();
    let mut signals = api.signals();
    let mut events = api.events();
    session_event(
        &id,
        "collaboration_state",
        viewer_state(&state.latest(), *follow.borrow_and_update()),
    );
    if let Some(position) = positions.latest().as_ref() {
        session_event(
            &id,
            "collaboration_holder_position",
            wire_json::pointer(position),
        );
    }
    tokio::task::spawn_local(async move {
        loop {
            tokio::select! {
                biased;
                update = state.changed() => match update {
                    Ok(value) => session_event(&id, "collaboration_state", viewer_state(&value, *follow.borrow_and_update())),
                    Err(_) => return,
                },
                Ok(()) = follow.changed() => {
                    session_event(&id, "collaboration_state", viewer_state(&state.latest(), *follow.borrow_and_update()));
                },
                update = positions.changed() => {
                    let Ok(update) = update else { return; };
                    if state.has_changed() {
                        session_event(&id, "collaboration_state", viewer_state(&state.latest(), *follow.borrow_and_update()));
                    }
                    if let Some(position) = update.as_ref() {
                        session_event(&id, "collaboration_holder_position", wire_json::pointer(position));
                    }
                },
                update = pointers.recv() => if let Ok(value) = update { session_event(&id, "collaboration_pointer", wire_json::pointer(&value)); },
                update = signals.recv() => if let Ok(value) = update { session_event(&id, "collaboration_signal", wire_json::pointer(&value)); },
                update = events.recv() => if let Ok(value) = update { session_event(&id, "collaboration_notice", wire_json::event(&value)); },
            }
        }
    }).abort_handle()
}

fn viewer_state(value: &kd_sdk::PresenceState, follow: bool) -> Value {
    let mut state = wire_json::state(value);
    state["follow_operator"] = json!(follow);
    state
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum Power {
    Lock,
    Logout,
    Restart,
}

impl From<Power> for PowerAction {
    fn from(value: Power) -> Self {
        match value {
            Power::Lock => Self::Lock,
            Power::Logout => Self::Logout,
            Power::Restart => Self::Restart,
        }
    }
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
enum Command {
    #[serde(rename = "collaboration_request")]
    RequestControl,
    #[serde(rename = "collaboration_cancel_request")]
    CancelRequest,
    #[serde(rename = "collaboration_follow_operator")]
    FollowOperator { enabled: bool },
    #[serde(rename = "collaboration_give_back")]
    GiveBack,
    #[serde(rename = "collaboration_lock")]
    Lock { locked: bool },
    #[serde(rename = "collaboration_answer")]
    Answer { participant_id: u64, allow: bool },
    #[serde(rename = "collaboration_disconnect")]
    Disconnect { participant_id: u64 },
    #[serde(rename = "collaboration_pointer")]
    Pointer { display_id: u64, x: f32, y: f32 },
    #[serde(rename = "collaboration_hide")]
    Hide,
    #[serde(rename = "collaboration_signal")]
    Signal { display_id: u64, x: f32, y: f32 },
    #[serde(rename = "collaboration_power_preview")]
    PowerPreview { action: Power },
    #[serde(rename = "collaboration_power_confirm")]
    PowerConfirm {
        action: Power,
        other_participants: u32,
    },
}

pub(crate) async fn call(
    api: Option<&SessionCollaboration>,
    features: &FeatureHandle,
    payload: Value,
) -> Result<String, BridgeError> {
    let request = serde_json::from_value(payload)
        .map_err(|error| BridgeError::new("invalid_argument", error.to_string()))?;
    let api = api.ok_or_else(|| BridgeError::unsupported("collaboration for this session"))?;
    match request {
        Command::RequestControl => api.request_control().await,
        Command::CancelRequest => api.cancel_request().await,
        Command::FollowOperator { enabled } => {
            api.set_follow_operator(enabled);
            Ok(())
        }
        Command::GiveBack => api.give_back().await,
        Command::Lock { locked } => api.set_locked(locked).await,
        Command::Answer {
            participant_id,
            allow,
        } => api.answer(participant_id, allow).await,
        Command::Disconnect { participant_id } => api.disconnect(participant_id).await,
        Command::Pointer { display_id, x, y } => {
            api.move_pointer(PresencePoint { display_id, x, y })
        }
        Command::Hide => api.hide_pointer().await,
        Command::Signal { display_id, x, y } => {
            api.signal(PresencePoint { display_id, x, y }).await
        }
        Command::PowerPreview { action } => {
            let count = features
                .power_impact(action.into())
                .await
                .map_err(failure)?;
            return Ok(json!(count).to_string());
        }
        Command::PowerConfirm {
            action,
            other_participants,
        } => {
            features
                .confirmed_power(action.into(), other_participants)
                .await
        }
    }
    .map_err(failure)?;
    Ok("null".into())
}

pub(crate) fn host_command(
    request: &AssistanceRequest,
) -> Option<Result<(u64, HostControl), BridgeError>> {
    let invalid = || BridgeError::new("invalid_argument", "Invalid desktop or participant ID");
    let action = match request.kind.as_str() {
        "host_collaboration_reclaim" => Ok(HostControl::Reclaim),
        "host_collaboration_unlock" => Ok(HostControl::Unlock),
        "host_collaboration_transfer" => request
            .text
            .parse()
            .map(HostControl::Transfer)
            .map_err(|_| invalid()),
        "host_collaboration_mute_voice" => request
            .text
            .parse()
            .map(HostControl::MuteVoice)
            .map_err(|_| invalid()),
        "host_collaboration_mute_local_voice" => {
            Ok(HostControl::SetLocalVoiceMuted(request.enabled))
        }
        "host_collaboration_join_local_voice" => Ok(HostControl::JoinLocalVoice),
        "host_collaboration_leave_local_voice" => Ok(HostControl::LeaveLocalVoice),
        _ => return None,
    };
    Some(action.and_then(|action| {
        request
            .id
            .parse()
            .map(|desktop| (desktop, action))
            .map_err(|_| invalid())
    }))
}
