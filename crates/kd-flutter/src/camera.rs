use crate::{api::NativeEvent, runtime, texture};
use kd_sdk::{CameraError, CameraHandle, CameraPhase, CameraState};
use serde::Serialize;

#[derive(Clone, Copy, PartialEq, Eq, Serialize)]
struct Video {
    texture_id: i64,
    width: u32,
    height: u32,
}

#[derive(Serialize)]
struct Presentation {
    #[serde(flatten)]
    state: CameraState,
    #[serde(flatten)]
    video: Option<Video>,
}

pub(crate) fn emit(id: &str, hosted: bool, state: Option<CameraState>) {
    emit_state(id, hosted, state, None);
}

fn emit_state(id: &str, hosted: bool, state: Option<CameraState>, video: Option<Video>) {
    runtime::emit(NativeEvent {
        kind: if hosted {
            "host_camera_state"
        } else {
            "camera_state"
        }
        .into(),
        session_id: id.into(),
        text: serde_json::json!(state.map(|state| Presentation { state, video })).to_string(),
        ..Default::default()
    });
}

struct Texture(i64);
impl Drop for Texture {
    fn drop(&mut self) {
        texture::unregister(self.0);
    }
}

pub(crate) fn present(id: String, camera: CameraHandle) -> tokio::task::AbortHandle {
    tokio::task::spawn_local(async move {
        let mut changes = camera.changes();
        let mut frames = camera.frames();
        let mut state = *changes.borrow_and_update();
        let mut texture = None;
        let mut video = None;
        emit_state(&id, false, Some(state), video);
        loop {
            tokio::select! {
                biased;
                change = changes.changed() => {
                    if change.is_err() { break; }
                    let next = *changes.borrow_and_update();
                    if next.id != state.id || next.phase != CameraPhase::Viewing {
                        texture = None;
                        video = None;
                    }
                    state = next;
                    emit_state(&id, false, Some(state), video);
                },
                change = frames.changed() => {
                    if change.is_err() { break; }
                    let frame = frames.borrow_and_update().clone();
                    let Some(frame) = frame else {
                        if texture.take().is_some() {
                            video = None;
                            emit_state(&id, false, Some(state), video);
                        }
                        continue;
                    };
                    if state.phase != CameraPhase::Viewing || u64::from(state.device_id) != frame.display_id {
                        continue;
                    }
                    let width = frame.pixels.width;
                    let height = frame.pixels.height;
                    let pixels = tokio::task::spawn_blocking(move || kd_sdk::camera_frame_bgra(&frame)).await;
                    // A switch or revoke can arrive while conversion is running.
                    if camera.state() != state || frames.borrow().is_none() {
                        continue;
                    }
                    let submitted = if let Ok(Ok(pixels)) = pixels {
                        if texture.is_none() {
                            texture = texture::register().await.ok().map(Texture);
                        }
                        texture.as_ref().filter(|texture| texture::submit(texture.0, &pixels, width, height))
                    } else { None };
                    if let Some(texture) = submitted {
                        let next = Some(Video { texture_id: texture.0, width, height });
                        if video != next {
                            video = next;
                            emit_state(&id, false, Some(state), video);
                        }
                    } else {
                        texture = None;
                        video = None;
                        let _ = camera.close().await;
                        state = CameraState { phase: CameraPhase::Idle, error: Some(CameraError::Failed), ..state };
                        let _ = changes.borrow_and_update();
                        emit_state(&id, false, Some(state), None);
                    }
                },
            }
        }
    }).abort_handle()
}
