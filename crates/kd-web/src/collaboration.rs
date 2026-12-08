use kd_proto::{
    NegotiatedCapabilities,
    v1::{self as wire, presence::Update},
};
use serde_json::{Value, json};

pub(crate) fn negotiated(caps: &NegotiatedCapabilities) -> bool {
    caps.channels.contains(&wire::ChannelKind::Presence)
        && caps.features.contains(&wire::Feature::Collaboration)
}

pub(crate) fn content(
    caps: &NegotiatedCapabilities,
    channel: wire::ChannelKind,
    feature: wire::Feature,
) -> bool {
    negotiated(caps) && caps.channels.contains(&channel) && caps.features.contains(&feature)
}

pub(crate) fn label(value: &str) -> String {
    value
        .trim()
        .chars()
        .filter(|ch| !ch.is_control())
        .scan(0, |bytes, ch| {
            *bytes += ch.len_utf8();
            (*bytes <= 128).then_some(ch)
        })
        .collect()
}

fn platform(platform: wire::Platform) -> &'static str {
    match platform {
        wire::Platform::Windows => "windows",
        wire::Platform::Macos => "macos",
        wire::Platform::Linux => "linux",
        wire::Platform::Android => "android",
        wire::Platform::Ios => "ios",
        wire::Platform::Web => "web",
        wire::Platform::Cli => "cli",
        wire::Platform::Unspecified => "unknown",
    }
}

fn participant(person: &wire::Participant) -> Value {
    let kind = match person.kind() {
        wire::ParticipantKind::Remote => "remote",
        wire::ParticipantKind::Local => "local",
        wire::ParticipantKind::Agent => "agent",
    };
    json!({
        "id": person.id.to_string(), "displayName": person.display_name, "platform": platform(person.platform()),
        "colorIndex": person.color, "kind": kind, "canInput": person.can_input, "speaking": person.speaking,
        "inVoice": person.in_voice, "voiceMuted": person.voice_muted, "voiceMutedByHost": person.voice_muted_by_host,
    })
}

fn pointer(pointer: wire::PresencePointer) -> Value {
    json!({
        "participantId": pointer.participant_id.to_string(),
        "point": pointer.point.map(point),
    })
}

fn point(value: wire::PresencePoint) -> Value {
    json!({"displayId": value.display_id.to_string(), "x": value.x, "y": value.y})
}

fn valid_participant(person: &wire::Participant) -> bool {
    person.display_name.len() <= 128
        && !person.display_name.chars().any(char::is_control)
        && person.color < 8
        && wire::ParticipantKind::try_from(person.kind).is_ok()
}

fn valid_point(point: &wire::PresencePoint) -> bool {
    point.display_id != 0 && (0.0..=1.0).contains(&point.x) && (0.0..=1.0).contains(&point.y)
}

pub(crate) fn event(update: Update) -> Option<Value> {
    use wire::{ControlMode, PresenceEventKind as Kind, SharedAction as Action};
    Some(match update {
        Update::State(state)
            if state.participants.len() <= 17
                && state.requesting_ids.len() <= 16
                && state.participants.iter().all(valid_participant) =>
        {
            let mode = match state.mode() {
                ControlMode::Idle => "idle",
                ControlMode::Automatic => "automatic",
                ControlMode::Locked => "locked",
                ControlMode::Local => "local",
            };
            json!({"type":"collaborationState","state":{
                "supported":true, "participants":state.participants.iter().map(participant).collect::<Vec<_>>(),
                "selfId":state.self_id.map(|id|id.to_string()), "mode":mode,
                "holderId":state.holder_id.map(|id|id.to_string()), "sinceMs": (state.since_ms != 0).then_some(state.since_ms),
                "holderDisplayId":state.holder_display_id.map(|id|id.to_string()), "voiceActive":state.voice_active,
                "holderPosition":state.holder_position.filter(|position| state.holder_id.is_some() && valid_point(position)).map(point),
                "requestingIds":state.requesting_ids.iter().map(u64::to_string).collect::<Vec<_>>(),
            }})
        }
        Update::Pointer(point) if point.point.as_ref().is_none_or(valid_point) => {
            json!({"type":"collaborationPointer","pointer":pointer(point)})
        }
        Update::HolderPosition(position) if position.point.as_ref().is_some_and(valid_point) => {
            json!({"type":"collaborationHolderPosition","position":pointer(position)})
        }
        Update::Signal(point) if point.point.as_ref().is_some_and(valid_point) => {
            json!({"type":"collaborationSignal","pointer":pointer(point)})
        }
        Update::Reply(reply) => {
            let error = match reply.result() {
                wire::PresenceResult::Ok => None,
                wire::PresenceResult::Denied => Some("permission_denied"),
                wire::PresenceResult::Stale => Some("unavailable"),
                wire::PresenceResult::Invalid => Some("invalid_argument"),
            };
            json!({"type":"collaborationResult","requestId":reply.request_id,"error":error})
        }
        Update::Event(event) => {
            let person = event
                .participant
                .as_ref()
                .filter(|p| valid_participant(p))?;
            let kind = match event.kind() {
                Kind::Joined => "joined",
                Kind::Left => "left",
                Kind::Blocked => "blocked",
                Kind::ControlRequested => "controlRequested",
                Kind::RequestRejected => "requestRejected",
                Kind::SharedAction => "sharedAction",
                Kind::Unspecified => return None,
            };
            let action = match event.shared_action() {
                Action::MatchWindow => Some("matchWindow"),
                Action::AppView => Some("appView"),
                Action::VirtualDisplay => Some("virtualDisplay"),
                Action::SwitchDirection => Some("switchDirection"),
                Action::LockScreen => Some("lockScreen"),
                Action::Logout => Some("logout"),
                Action::Restart => Some("restart"),
                Action::Unspecified => None,
            };
            json!({"type":"collaborationNotice","notice":{"kind":kind,"participant":participant(person),"action":action}})
        }
        _ => return None,
    })
}

pub(crate) fn chat_state(supported: bool, joined: Option<wire::GroupChatJoined>) -> Value {
    let joined = joined.map(|value| {
        json!({
            "selfId": value.self_id.to_string(), "afterSequence": value.after_sequence,
            "atMs": value.at_ms, "generation": value.generation,
        })
    });
    json!({"type":"groupChatState", "state":{"supported":supported, "joined":joined}})
}

pub(crate) fn chat(update: wire::group_chat::Update) -> Option<Value> {
    use wire::{GroupChatStatus as Status, group_chat::Update::*};
    Some(match update {
        Joined(joined) => chat_state(true, Some(joined)),
        Left(_) => chat_state(true, None),
        Message(message) if message.text.len() <= kd_proto::MAX_CHAT_TEXT_BYTES => {
            let person = message
                .sender
                .as_ref()
                .filter(|person| valid_participant(person))?;
            json!({"type":"groupChatMessage", "message":{
                "sequence":message.sequence,"sender":participant(person),"sentAtMs":message.sent_at_ms,"text":message.text,
            }})
        }
        Reply(reply) => {
            let error = match Status::try_from(reply.status) {
                Ok(Status::Ok) => None,
                Ok(Status::RateLimited) => Some("rate_limited"),
                Ok(Status::Denied) => Some("permission_denied"),
                Ok(Status::Invalid) => Some("invalid_argument"),
                _ => Some("unavailable"),
            };
            json!({"type":"groupChatResult","requestId":reply.request_id,"error":error})
        }
        _ => return None,
    })
}

pub(crate) fn annotation_state(supported: bool, ink_in_video: bool) -> Value {
    json!({"type":"annotationState","state":{"supported":supported,"inkInVideo":ink_in_video}})
}

fn ink_point(point: wire::AnnotationPoint) -> Option<Value> {
    ((0.0..=1.0).contains(&point.x) && (0.0..=1.0).contains(&point.y))
        .then(|| json!({"x":point.x,"y":point.y}))
}

fn ink_start(start: wire::AnnotationStart) -> Option<(String, Value, Value)> {
    use wire::AnnotationTool::*;
    let tool = match start.tool() {
        Pen => "pen",
        Highlighter => "highlighter",
        Arrow => "arrow",
        Rectangle => "rectangle",
        Eraser => "eraser",
        Unspecified => return None,
    };
    if start.display_id == 0
        || !(1.0..=128.0).contains(&start.width_px)
        || start.fade_after_ms > 60_000
    {
        return None;
    }
    Some((
        start.display_id.to_string(),
        json!({"tool":tool,"rgba":start.rgba,"widthPx":start.width_px,"fadeAfterMs":start.fade_after_ms}),
        ink_point(start.point?)?,
    ))
}

pub(crate) fn annotation(ink: wire::AnnotationInk) -> Option<Value> {
    use wire::annotation_ink::Update::*;
    let participant = ink.participant_id.to_string();
    let stroke = ink.stroke_id.to_string();
    let update = match ink.update? {
        Start(start) => {
            let (display, style, point) = ink_start(start)?;
            json!({"kind":"start","participantId":participant,"strokeId":stroke,"displayId":display,"style":style,"point":point})
        }
        Points(batch) if (1..=64).contains(&batch.points.len()) => {
            let points = batch
                .points
                .into_iter()
                .map(ink_point)
                .collect::<Option<Vec<_>>>()?;
            json!({"kind":"points","participantId":participant,"strokeId":stroke,"points":points})
        }
        End(_) => json!({"kind":"end","participantId":participant,"strokeId":stroke}),
        Clear(scope) => {
            json!({"kind":"clear","participantId":participant,"all":scope==wire::AnnotationClearScope::All as i32})
        }
        Removed(removed) if removed.stroke_ids.len() <= 512 => {
            let ids: Vec<_> = removed
                .stroke_ids
                .into_iter()
                .map(|id| id.to_string())
                .collect();
            json!({"kind":"removed","participantId":participant,"strokeIds":ids})
        }
        SnapshotBegin(_) => json!({"kind":"snapshotBegin"}),
        SnapshotStroke(snapshot) if snapshot.points.len() < 4096 => {
            let (display, style, point) = ink_start(snapshot.start?)?;
            let points = std::iter::once(Some(point))
                .chain(snapshot.points.into_iter().map(ink_point))
                .collect::<Option<Vec<_>>>()?;
            json!({"kind":"snapshotStroke","stroke":{
                "strokeId":stroke,"participantId":participant,"displayId":display,"style":style,
                "points":points,"endedAgoMs":snapshot.ended_ago_ms,
            }})
        }
        SnapshotEnd(_) => json!({"kind":"snapshotEnd"}),
        _ => return None,
    };
    Some(json!({"type":"annotationUpdate","update":update}))
}
