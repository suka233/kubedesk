use crate::{api::NativeEvent, runtime};
use kd_sdk::VoiceState;

pub(crate) fn emit(id: &str, hosted: bool, state: Option<VoiceState>) {
    runtime::emit(NativeEvent {
        kind: if hosted {
            "host_voice_state"
        } else {
            "voice_state"
        }
        .into(),
        session_id: id.into(),
        text: serde_json::json!(state).to_string(),
        ..Default::default()
    });
}
