//! Collaboration payloads shared by native bridges and command-line tools.

use crate::{
    GroupChatJoined, GroupChatMessage, HostCollaborationEvent, HostCollaborationState,
    HostGroupChatMessage, Participant, PresenceEvent, PresencePoint, PresencePointer,
    PresenceState,
};
use serde_json::{Value, json};

/// Serializes a participant for the native bridge.
pub fn participant(value: &Participant) -> Value {
    json!({
        "id": value.id, "display_name": value.display_name, "platform": value.platform,
        "kind": value.kind, "color": value.color, "can_input": value.can_input, "speaking": value.speaking,
        "in_voice": value.in_voice, "voice_muted": value.voice_muted,
        "voice_muted_by_host": value.voice_muted_by_host,
        "app_views": value.app_views, "window_match": value.window_match,
    })
}

/// Serializes the latest control state and roster.
pub fn state(value: &PresenceState) -> Value {
    json!({
        "participants": value.participants.iter().map(participant).collect::<Vec<_>>(),
        "mode": value.mode, "self_id": value.self_id, "holder_id": value.holder_id,
        "since_ms": value.since_ms, "requesting_ids": value.requesting_ids,
        "holder_display_id": value.holder_display_id, "voice_active": value.voice_active,
        "can_disconnect": value.can_disconnect,
    })
}

/// Serializes normalized pointer motion or an indication.
pub fn pointer(value: &PresencePointer) -> Value {
    json!({
        "participant_id": value.participant_id,
        "point": value.point.map(point),
    })
}

fn point(value: PresencePoint) -> Value {
    json!({"display_id": value.display_id, "x": value.x, "y": value.y})
}

/// Serializes a collaboration notice, including actor metadata for departures.
pub fn event(value: &PresenceEvent) -> Value {
    json!({
        "kind": value.kind, "participant": value.participant.as_ref().map(participant),
        "shared_action": value.shared_action,
    })
}

/// Serializes active desktops with host-local session IDs.
pub fn desktops(value: &[HostCollaborationState]) -> Value {
    Value::Array(
        value
            .iter()
            .map(|desktop| {
                json!({
                    "desktop_id": desktop.desktop_id.to_string(), "state": state(&desktop.state),
                    "sessions": desktop.sessions,
                })
            })
            .collect(),
    )
}

/// Serializes a notice scoped to one host desktop.
pub fn host_event(value: &HostCollaborationEvent) -> Value {
    json!({"desktop_id": value.desktop_id.to_string(), "event": event(&value.event)})
}

/// Serializes the join boundary for a controller.
pub fn chat_join(value: &GroupChatJoined) -> Value {
    json!({
        "self_id": value.self_id, "after_sequence": value.after_sequence,
        "at_ms": value.at_ms, "generation": value.generation,
    })
}

/// Serializes host-authored chat for bridges and command-line tools.
pub fn chat_message(value: &GroupChatMessage) -> Value {
    json!({
        "sequence": value.sequence,
        "sender": value.sender.as_ref().map(participant),
        "sent_at_ms": value.sent_at_ms,
        "text": value.text,
    })
}

/// Serializes a chat message scoped to one hosted desktop.
pub fn host_chat_message(value: &HostGroupChatMessage) -> Value {
    json!({
        "desktop_id": value.desktop_id.to_string(),
        "message": chat_message(&value.message),
    })
}
