use anyhow::{Context, Result, ensure};
use clap::Args;
use kd_sdk::{
    RemoteSession, Workspace, WorkspaceAction as Action, WorkspaceEmpty, WorkspaceOrientation,
    WorkspaceScreen, WorkspaceScreenshotDestination, WorkspaceStatus, WorkspaceZoomRequest,
};
use std::{path::PathBuf, time::Duration};

#[derive(Args, Default)]
pub(crate) struct Options {
    /// List the remote workspace applications and windows.
    #[arg(long, conflicts_with = "view")]
    workspace_list: bool,
    /// Select the unique catalog window with this exact title.
    #[arg(long, conflicts_with = "view", value_name = "TITLE")]
    workspace_window: Option<String>,
    /// Save the selected window as an original-resolution PNG.
    #[arg(long, requires = "workspace_window", value_name = "PATH")]
    workspace_png: Option<PathBuf>,
    /// Report a controller viewport in physical pixels (default 900×1800).
    #[arg(long, num_args = 2, value_names = ["WIDTH", "HEIGHT"], requires = "workspace_window")]
    workspace_size: Vec<u32>,
    /// Set and remember an app's zoom level. Zero restores the original size.
    #[arg(long, requires = "workspace_window", allow_hyphen_values = true, value_parser = clap::value_parser!(i32).range(-8..=8))]
    workspace_zoom: Option<i32>,
    /// Leave the workspace before ending the session.
    #[arg(long, requires = "workspace_window")]
    workspace_leave: bool,
    /// Leave this many seconds after window setup. Playback continues until --duration (default 10s).
    ///
    /// The countdown starts after the first window frame and any requested zoom or screenshot.
    /// If the session deadline comes first, the session closes at its deadline.
    #[arg(long, requires = "workspace_window", conflicts_with = "workspace_leave", value_name = "SECONDS", value_parser = clap::value_parser!(u64).range(0..=86400))]
    pub(crate) workspace_leave_after: Option<u64>,
}

/// Enters workspace as requested. A catalog-only invocation has no more work.
pub(crate) async fn prepare(session: &mut RemoteSession, options: &Options) -> Result<bool> {
    if !options.workspace_list && options.workspace_window.is_none() {
        return Ok(false);
    }
    let workspace = session
        .workspace()
        .context("host has no window workspace")?;
    let list = workspace
        .request(Action::Refresh(WorkspaceEmpty {}))
        .await?;
    ensure!(
        list.response.status() == WorkspaceStatus::Success,
        "inventory: {:?}",
        list.response.status()
    );
    let catalog = list
        .response
        .catalog
        .context("host returned no application catalog")?;
    if options.workspace_list {
        for app in &catalog.apps {
            println!(
                "app {} running={} {} identifier={} ({} icon bytes)",
                app.id,
                app.running,
                app.name,
                app.identifier.as_deref().unwrap_or("-"),
                app.icon_png.len()
            );
        }
        for window in &catalog.windows {
            println!(
                "window {} app={} minimized={:?} {}",
                window.id, window.app_id, window.minimized, window.title
            );
        }
    }
    let Some(title) = &options.workspace_window else {
        return Ok(true);
    };
    let mut matches = catalog
        .windows
        .iter()
        .filter(|window| &window.title == title);
    let window = matches.next().context("window title was not found")?;
    ensure!(matches.next().is_none(), "window title is not unique");
    let (width, height) = if let [width, height] = options.workspace_size.as_slice() {
        (*width, *height)
    } else {
        (900, 1800)
    };
    let screen = workspace
        .request(Action::ReportScreen(WorkspaceScreen {
            width,
            height,
            scale: 2.0,
            orientation: if width > height {
                WorkspaceOrientation::Landscape
            } else {
                WorkspaceOrientation::Portrait
            } as i32,
        }))
        .await?;
    ensure!(
        screen.response.status() == WorkspaceStatus::Success,
        "viewport: {:?}",
        screen.response.status()
    );
    let selection = workspace.request(Action::SelectWindow(window.id)).await?;
    let response = selection.response;
    println!(
        "workspace selection={:?} resize={:?} focus={:?}",
        response.status(),
        response.resize_status(),
        response.focus_status()
    );
    ensure!(
        response.status() == WorkspaceStatus::Success,
        "window selection failed"
    );
    let displays = session.displays().await?;
    let captured = tokio::time::timeout(Duration::from_secs(10), async {
        while let Some(frame) = session.next_frame().await {
            if !displays
                .displays
                .iter()
                .any(|display| display.id == frame.display_id)
            {
                return Some(frame);
            }
        }
        None
    })
    .await?
    .context("no single-window video frame")?;
    println!("workspace frame={}x{}", captured.width, captured.height);
    let target = workspace
        .current_target()
        .context("workspace target was not announced")?;
    println!("workspace capture={:?}", target.capture_mode());
    if let Some(state) = &response.zoom {
        println!(
            "workspace app={} zoom={} automatic={:?}",
            state.app_identifier,
            state.level,
            response.zoom_status()
        );
    }
    if let Some(level) = options.workspace_zoom {
        let result = workspace
            .request(Action::Zoom(WorkspaceZoomRequest {
                input_id: target.input_id,
                level,
                relative: false,
            }))
            .await?
            .response;
        println!(
            "workspace zoom status={:?} level={:?}",
            result.status(),
            result.zoom.as_ref().map(|zoom| zoom.level)
        );
        ensure!(
            result.status() == WorkspaceStatus::Success,
            "workspace zoom failed"
        );
    }
    if let Some(path) = &options.workspace_png {
        let reply = workspace
            .request(Action::Screenshot(
                WorkspaceScreenshotDestination::Controller as i32,
            ))
            .await?;
        ensure!(
            reply.response.status() == WorkspaceStatus::Success,
            "screenshot: {:?}",
            reply.response.status()
        );
        std::fs::write(path, &reply.png)?;
        println!("workspace PNG bytes={}", reply.png.len());
    }
    Ok(false)
}

pub(crate) async fn finish(session: &RemoteSession, options: &Options) -> Result<()> {
    if options.workspace_leave {
        leave(session.workspace()).await?;
    }
    Ok(())
}

pub(crate) async fn leave(workspace: Option<Workspace>) -> Result<()> {
    let status = workspace
        .context("host has no window workspace")?
        .request(Action::Leave(WorkspaceEmpty {}))
        .await?
        .response
        .status();
    println!("workspace leave={status:?}");
    ensure!(status == WorkspaceStatus::Success, "workspace leave failed");
    Ok(())
}
