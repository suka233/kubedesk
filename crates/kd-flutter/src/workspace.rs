use base64::{Engine, prelude::BASE64_STANDARD};
use kd_sdk::{
    FeatureHandle, Workspace, WorkspaceAction as Action, WorkspaceEmpty, WorkspaceOrientation,
    WorkspaceQuit, WorkspaceScreen, WorkspaceScreenshotDestination as Destination, WorkspaceStatus,
    WorkspaceTarget, WorkspaceWindow, WorkspaceZoomRequest, WorkspaceZoomState,
};
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    api::{BridgeError, WorkspaceScreenshotInfo},
    features::failure,
};

pub(crate) fn capabilities(session: &kd_sdk::RemoteSession) -> Vec<String> {
    session.workspace().map_or_else(Vec::new, |workspace| {
        workspace
            .operations()
            .iter()
            .map(|operation| {
                operation
                    .as_str_name()
                    .trim_start_matches("FEATURE_WORKSPACE_")
                    .to_ascii_lowercase()
            })
            .collect()
    })
}

fn status(status: WorkspaceStatus) -> String {
    status
        .as_str_name()
        .trim_start_matches("WORKSPACE_STATUS_")
        .to_ascii_lowercase()
}

fn window(window: WorkspaceWindow) -> Value {
    json!({"id": window.id, "app_id": window.app_id, "title": window.title, "minimized": window.minimized})
}

fn zoom(state: WorkspaceZoomState) -> Value {
    json!({"app_identifier": state.app_identifier, "level": state.level})
}

pub(crate) fn target(target: Option<WorkspaceTarget>) -> Value {
    target.map_or(Value::Null, |target| {
        let mode = target
            .capture_mode()
            .as_str_name()
            .trim_start_matches("WORKSPACE_CAPTURE_MODE_")
            .to_ascii_lowercase();
        json!({
            "window": target.window.map(window), "input_id": target.input_id,
            "width": target.width, "height": target.height, "adjusted": target.adjusted,
            "capture_mode": mode, "zoom": target.zoom.map(zoom),
        })
    })
}

fn supported(handle: &FeatureHandle) -> Result<Workspace, BridgeError> {
    handle
        .workspace()
        .ok_or_else(|| BridgeError::new("unsupported", "This host has no window workspace"))
}

#[derive(Deserialize)]
#[serde(tag = "kind")]
enum Request {
    #[serde(rename = "workspace_screen")]
    Screen {
        width: u32,
        height: u32,
        scale: f64,
        landscape: bool,
    },
    #[serde(rename = "workspace_refresh")]
    Refresh,
    #[serde(rename = "workspace_select")]
    Select { id: u64 },
    #[serde(rename = "workspace_leave")]
    Leave,
    #[serde(rename = "workspace_open_app")]
    OpenApp { id: u64 },
    #[serde(rename = "workspace_new_window")]
    NewWindow { id: u64 },
    #[serde(rename = "workspace_close_window")]
    CloseWindow { id: u64 },
    #[serde(rename = "workspace_quit_app")]
    QuitApp { id: u64, confirmed: bool },
    #[serde(rename = "workspace_zoom")]
    Zoom {
        input_id: u64,
        level: i32,
        relative: bool,
    },
}

pub(crate) async fn call(handle: &FeatureHandle, request: Value) -> Result<String, BridgeError> {
    let workspace = supported(handle)?;
    let request = serde_json::from_value(request)
        .map_err(|error| BridgeError::new("invalid_argument", error.to_string()))?;
    let action = match request {
        Request::Screen {
            width,
            height,
            scale,
            landscape,
        } => Action::ReportScreen(WorkspaceScreen {
            width,
            height,
            scale,
            orientation: if landscape {
                WorkspaceOrientation::Landscape
            } else {
                WorkspaceOrientation::Portrait
            } as i32,
        }),
        Request::Refresh => Action::Refresh(WorkspaceEmpty {}),
        Request::Select { id } => Action::SelectWindow(id),
        Request::Leave => Action::Leave(WorkspaceEmpty {}),
        Request::OpenApp { id } => Action::OpenApp(id),
        Request::NewWindow { id } => Action::NewWindow(id),
        Request::CloseWindow { id } => Action::CloseWindow(id),
        Request::QuitApp { id, confirmed } => Action::QuitApp(WorkspaceQuit {
            app_id: id,
            confirmed,
        }),
        Request::Zoom {
            input_id,
            level,
            relative,
        } => Action::Zoom(WorkspaceZoomRequest {
            input_id,
            level,
            relative,
        }),
    };
    let reply = workspace.request(action).await.map_err(failure)?.response;
    let response = json!({
        "status": status(reply.status()),
        "resize_status": status(reply.resize_status()),
        "focus_status": status(reply.focus_status()),
        "zoom_status": status(reply.zoom_status()),
        "zoom": reply.zoom.map(zoom),
        "catalog": reply.catalog.map(|catalog| json!({
            "apps": catalog.apps.into_iter().map(application).collect::<Vec<_>>(),
            "windows": catalog.windows.into_iter().map(window).collect::<Vec<_>>(),
        })),
    });
    Ok(response.to_string())
}

pub(crate) fn application(app: kd_sdk::WorkspaceApp) -> serde_json::Value {
    json!({
        "id": app.id, "name": app.name, "running": app.running, "launchable": app.launchable,
        "icon_png": BASE64_STANDARD.encode(app.icon_png), "identifier": app.identifier,
    })
}

pub(crate) async fn screenshot(
    handle: &FeatureHandle,
    clipboard: bool,
) -> Result<WorkspaceScreenshotInfo, BridgeError> {
    let destination = if clipboard {
        Destination::HostClipboard
    } else {
        Destination::Controller
    };
    let reply = supported(handle)?
        .request(Action::Screenshot(destination as i32))
        .await
        .map_err(failure)?;
    Ok(WorkspaceScreenshotInfo {
        status: status(reply.response.status()),
        png: reply.png,
    })
}
