use std::{
    path::{Path, PathBuf},
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use kd_sdk::{MatchWindowSize, MatchedDisplay, RemoteSession, SessionEvent, VideoFrame};

#[derive(clap::Args, Default)]
pub(crate) struct DisplayOptions {
    /// Display IDs separated by commas, or 'all' for the current inventory.
    #[arg(long, requires = "display_snapshots", conflicts_with = "view")]
    displays: Option<String>,
    /// Directory for display-ID-named PNG screenshots. Defaults to all displays.
    #[arg(long, value_name = "DIR", conflicts_with = "view")]
    display_snapshots: Option<PathBuf>,
    /// Create a virtual display at WIDTHxHEIGHT, capture it, and remove it.
    #[arg(long, value_name = "WIDTHxHEIGHT", value_parser = resolution, requires = "virtual_display_snapshot", conflicts_with = "view")]
    add_virtual_display: Option<(u32, u32)>,
    /// PNG path for the temporary display's screenshot.
    #[arg(
        long,
        value_name = "PNG",
        requires = "add_virtual_display",
        conflicts_with = "view"
    )]
    virtual_display_snapshot: Option<PathBuf>,
    /// Set a virtual primary display and move the viewed screen's windows. SIZE/LIMIT[+hidpi].
    #[arg(long, value_parser = match_size, requires = "match_window_snapshot", conflicts_with_all = ["view", "add_virtual_display", "display_snapshots"])]
    match_window: Option<MatchWindowSize>,
    /// Apply a later SIZE/LIMIT[+hidpi] and verify that it produces video. Repeatable.
    #[arg(long, value_parser = match_size, requires = "match_window")]
    match_window_resize: Vec<MatchWindowSize>,
    /// Write a PNG of the final matched size.
    #[arg(long, value_name = "PNG", requires = "match_window")]
    match_window_snapshot: Option<PathBuf>,
    /// Keep the match active for this many seconds after the screenshot.
    #[arg(long, requires = "match_window")]
    match_window_hold: Option<u64>,
}

impl DisplayOptions {
    pub(crate) fn enabled(&self) -> bool {
        self.display_snapshots.is_some()
            || self.add_virtual_display.is_some()
            || self.match_window.is_some()
    }
}

fn resolution(value: &str) -> Result<(u32, u32)> {
    let (width, height) = value.split_once('x').context("expected WIDTHxHEIGHT")?;
    Ok((width.parse()?, height.parse()?))
}

fn match_size(value: &str) -> Result<MatchWindowSize> {
    let plain = value.strip_suffix("+hidpi");
    let (size, limit) = plain
        .unwrap_or(value)
        .split_once('/')
        .context("expected WIDTHxHEIGHT/MAX_WIDTHxMAX_HEIGHT[+hidpi]")?;
    let (width, height) = resolution(size)?;
    let (max_width, max_height) = resolution(limit)?;
    Ok(MatchWindowSize {
        width,
        height,
        max_width,
        max_height,
        hi_dpi: plain.is_some(),
    })
}

pub(crate) async fn run(
    session: &RemoteSession,
    options: DisplayOptions,
    timeout: Duration,
) -> Result<()> {
    if let Some(directory) = options.display_snapshots {
        let list = tokio::time::timeout(timeout, session.displays()).await??;
        let ids = match options.displays.as_deref() {
            None | Some("all") => list.displays.iter().map(|display| display.id).collect(),
            Some(ids) => ids
                .split(',')
                .map(str::parse)
                .collect::<Result<Vec<u64>, _>>()?,
        };
        ensure!(!ids.is_empty(), "no displays available");
        std::fs::create_dir_all(&directory)?;
        let mut events = session.events();
        session.subscribe_displays(ids.clone()).await?;
        for id in ids {
            let path = directory.join(format!("display-{id}.png"));
            screenshot(session, &mut events, id, &path, timeout).await?;
        }
    }
    if let (Some((width, height)), Some(path)) = (
        options.add_virtual_display,
        options.virtual_display_snapshot,
    ) {
        let id = session.add_virtual_display(width, height).await?;
        let mut events = session.events();
        let result = async {
            session.select_display(id).await?;
            screenshot(session, &mut events, id, &path, timeout).await
        }
        .await;
        let removed = session.remove_virtual_display(id).await;
        if removed.is_ok() {
            println!("Removed virtual display {id}");
        }
        result?;
        removed?;
    }
    if let (Some(size), Some(path)) = (options.match_window, options.match_window_snapshot) {
        let _ = tokio::time::timeout(timeout, session.displays()).await??;
        let mut events = session.events();
        let mut state = session.match_window_changes();
        let mut matched = session.start_match_window(size).await?;
        let result = async {
            let mut frame = matched_frame(session, &mut events, matched, timeout).await?;
            for size in options.match_window_resize {
                matched = session.resize_match_window(size).await?;
                frame = matched_frame(session, &mut events, matched, timeout).await?;
            }
            save_frame(&path, &frame)?;
            if let Some(seconds) = options.match_window_hold {
                let _ = tokio::time::timeout(
                    Duration::from_secs(seconds),
                    state.wait_for(|state| state.display.is_none()),
                )
                .await;
            }
            Ok::<_, anyhow::Error>(())
        }
        .await;
        let ended = if state.borrow().display.is_some() {
            session.end_match_window().await
        } else {
            Ok(())
        };
        if ended.is_ok() {
            println!("Window match ended");
        }
        result?;
        ended?;
    }
    Ok(())
}

async fn screenshot(
    session: &RemoteSession,
    events: &mut tokio::sync::broadcast::Receiver<SessionEvent>,
    id: u64,
    path: &Path,
    timeout: Duration,
) -> Result<()> {
    let frame = wait_for_frame(session, events, id, None, timeout).await?;
    save_frame(path, &frame)
}

async fn matched_frame(
    session: &RemoteSession,
    events: &mut tokio::sync::broadcast::Receiver<SessionEvent>,
    display: MatchedDisplay,
    timeout: Duration,
) -> Result<std::sync::Arc<VideoFrame>> {
    let frame = wait_for_frame(
        session,
        events,
        display.id,
        Some((display.width, display.height)),
        timeout,
    )
    .await?;
    println!(
        "Matched display {}: {}x{} HiDPI={}",
        display.id, display.width, display.height, display.hi_dpi
    );
    Ok(frame)
}

async fn wait_for_frame(
    session: &RemoteSession,
    events: &mut tokio::sync::broadcast::Receiver<SessionEvent>,
    id: u64,
    size: Option<(u32, u32)>,
    timeout: Duration,
) -> Result<std::sync::Arc<VideoFrame>> {
    let mut frames = session.frames_for_display(id);
    tokio::time::timeout(timeout, async {
        loop {
            tokio::select! {
                frame = frames.recv() => {
                    let frame = frame.context("session ended before the display produced a frame")?;
                    if size.is_none_or(|size| (frame.width, frame.height) == size) { return Ok(frame); }
                }
                Ok(SessionEvent::DisplayStreamFailed(failure)) = events.recv() => {
                    if failure.display_id == id { bail!("display {id}: {:?}", failure.status()); }
                }
            }
        }
    }).await.with_context(|| format!("timed out waiting for display {id}"))?
}

fn save_frame(path: &Path, frame: &VideoFrame) -> Result<()> {
    super::validation::snapshot(path, frame)?;
    println!(
        "Display {} {}x{} saved to {}",
        frame.display_id,
        frame.width,
        frame.height,
        path.display()
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use clap::Parser;

    #[test]
    fn display_options_parse_with_the_existing_connect_arguments() {
        for arguments in [
            ["--displays", "1,2", "--display-snapshots", "screens"],
            [
                "--add-virtual-display",
                "640x480",
                "--virtual-display-snapshot",
                "screen.png",
            ],
        ] {
            let request = crate::Cli::try_parse_from(
                ["kubedesk", "connect", "local"]
                    .into_iter()
                    .chain(arguments),
            )
            .unwrap();
            assert!(
                matches!(request.command, Some(crate::Command::Connect(connect)) if connect.headless.display_check.enabled())
            );
        }
    }

    #[test]
    fn window_match_cli_preserves_the_requested_mode_sequence() {
        let request = crate::Cli::try_parse_from([
            "kubedesk",
            "connect",
            "local",
            "--match-window",
            "1920x1080/2560x1440",
            "--match-window-resize",
            "1456x940/2560x1440",
            "--match-window-resize",
            "3000x1500/3840x2160+hidpi",
            "--match-window-snapshot",
            "match.png",
            "--match-window-hold",
            "30",
        ])
        .unwrap();
        let Some(crate::Command::Connect(connect)) = request.command else {
            panic!("expected connect")
        };
        let options = connect.headless.display_check;
        assert_eq!(options.match_window.unwrap().max_width, 2560);
        assert_eq!(options.match_window_resize.len(), 2);
        assert!(options.match_window_resize[1].hi_dpi);
        assert_eq!(options.match_window_resize[1].width, 3000);
        assert_eq!(options.match_window_hold, Some(30));
    }
}
