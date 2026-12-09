use std::{
    path::{Path, PathBuf},
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use kd_sdk::{
    AppViewDisplay, DisplayStreamStatus, InputEvent, MatchWindowSize, MatchedDisplay,
    RemoteSession, SessionEvent, VideoFrame, WorkspaceApp,
};

#[cfg(target_os = "macos")]
mod latency;
mod layout;
mod windows;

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
    /// Open a remote app by catalog name, numeric ID, or bundle:IDENTIFIER for a running app.
    #[arg(long, value_name = "SELECTOR", requires = "app_view_size", conflicts_with_all = ["view", "add_virtual_display", "display_snapshots", "match_window"])]
    pub(crate) app_view: Option<String>,
    /// Initial app display mode, SIZE/LIMIT[+hidpi].
    #[arg(long, value_parser = match_size, requires = "app_view")]
    app_view_size: Option<MatchWindowSize>,
    /// Apply a later SIZE/LIMIT[+hidpi] and verify that it produces video. Repeatable.
    #[arg(long, value_parser = match_size, requires = "app_view")]
    app_view_resize: Vec<MatchWindowSize>,
    /// Write a PNG of the final app display mode.
    #[arg(long, value_name = "PNG", requires = "app_view")]
    app_view_snapshot: Option<PathBuf>,
    /// Request one stream per top-level application window.
    #[arg(long, requires = "app_view", conflicts_with = "app_view_resize")]
    app_view_seamless: bool,
    /// Open a second test application in the same session and verify focused input and closure.
    #[arg(long, value_name = "SELECTOR", requires_all = ["app_view_seamless", "app_view_layout_events", "app_view_second_layout_events"])]
    app_view_second: Option<String>,
    /// Read the second application's editor geometry and input receipts.
    #[arg(long, value_name = "FILE", requires = "app_view_second")]
    app_view_second_layout_events: Option<PathBuf>,
    /// Save a PNG for every streamed window into this directory.
    #[arg(long, value_name = "DIR", requires = "app_view_seamless")]
    app_view_window_snapshots: Option<PathBuf>,
    /// Measure the local timing fixture and write window video measurements to DIR.
    #[cfg(target_os = "macos")]
    #[arg(long, value_name = "DIR", requires = "app_view_seamless", conflicts_with_all = ["app_view_window_snapshots", "app_view_window_step", "app_view_hold", "app_view_second"])]
    app_view_latency: Option<PathBuf>,
    /// Run an ordered window action specified as JSON. Repeat for multiple actions.
    #[arg(long, value_name = "JSON", requires = "app_view_seamless", value_parser = windows::parse)]
    app_view_window_step: Vec<windows::Step>,
    /// Read control centers from a local JSON Lines layout event file.
    #[arg(long, value_name = "FILE", requires = "app_view")]
    app_view_layout_events: Option<PathBuf>,
    /// Click a physical pixel of the app view and send each following text segment.
    #[arg(long, value_names = ["X", "Y", "TEXT"], num_args = 3.., requires = "app_view")]
    app_view_input: Vec<String>,
    /// Click a named control from the latest layout and send each following text segment.
    #[arg(long, value_names = ["CONTROL", "TEXT"], num_args = 2.., requires = "app_view_layout_events", conflicts_with_all = ["app_view_input", "app_view_seamless"])]
    app_view_target_input: Vec<String>,
    /// Keep the app display active this many seconds after the screenshot.
    #[arg(long, requires = "app_view")]
    app_view_hold: Option<u64>,
    /// Take over an occupied app display instead of asking for an empty slot.
    #[arg(long, requires = "app_view")]
    app_view_take_over: bool,
}

impl DisplayOptions {
    pub(crate) fn enabled(&self) -> bool {
        self.display_snapshots.is_some()
            || self.add_virtual_display.is_some()
            || self.match_window.is_some()
            || self.app_view.is_some()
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
    if let (Some(selector), Some(size)) = (options.app_view, options.app_view_size) {
        let apps = tokio::time::timeout(timeout, session.list_app_view_apps()).await??;
        let app = find_app(&apps, &selector)?;
        let mut state = session.app_view_changes();
        let mut events = session.events();
        let mut activity = tokio::task::JoinSet::new();
        activity.spawn(print_app_view_activity(session.events()));
        #[cfg(target_os = "macos")]
        let latency_frames = options
            .app_view_latency
            .as_ref()
            .map(|_| session.decoded_video_frames());
        let mut display = if options.app_view_take_over {
            take_over_app(session, app.id, size, timeout, options.app_view_seamless).await?
        } else if options.app_view_seamless {
            session.start_app_view_windows(app.id, size).await?
        } else {
            session.start_app_view(app.id, size).await?
        };
        if let Some(selector) = options.app_view_second {
            ensure!(
                display.seamless && display.app_view_id != 0,
                "peer does not support multiple seamless apps"
            );
            let second = find_app(&apps, &selector)?;
            let second = session.start_app_view_windows(second.id, size).await?;
            let first_layout = options
                .app_view_layout_events
                .as_deref()
                .context("missing first app events")?;
            let second_layout = options
                .app_view_second_layout_events
                .as_deref()
                .context("missing second app events")?;
            return windows::verify_two_apps(
                session,
                [display, second],
                [first_layout, second_layout],
                timeout,
            )
            .await;
        }
        let result = async {
            #[cfg(target_os = "macos")]
            if let (Some(directory), Some(frames)) = (options.app_view_latency, latency_frames) {
                ensure!(
                    display.seamless,
                    "latency measurement requires window streams"
                );
                return latency::run(session, display.app_view_id, frames, &directory, timeout)
                    .await;
            }
            if display.seamless {
                windows::run(
                    session,
                    &mut events,
                    options.app_view_window_snapshots.as_deref(),
                    options.app_view_window_step,
                    options.app_view_layout_events.as_deref(),
                    options.app_view_hold,
                    timeout,
                )
                .await?;
                return Ok(());
            }
            if options.app_view_seamless {
                println!("App view fell back to a single display");
                ensure!(
                    options.app_view_window_step.is_empty(),
                    "window actions require seamless mode"
                );
            }
            let mut frame = app_frame(session, &mut events, &display, timeout).await?;
            for size in options.app_view_resize {
                display = session.resize_app_view(size).await?;
                frame = app_frame(session, &mut events, &display, timeout).await?;
            }
            let has_input =
                !options.app_view_input.is_empty() || !options.app_view_target_input.is_empty();
            if has_input {
                // Let the first layout settle before saving the frame and clicking.
                tokio::time::sleep(Duration::from_millis(300)).await;
                if let Some(latest) = session.frames_for_display(display.id).latest()
                    && (latest.width, latest.height) == (frame.width, frame.height)
                {
                    frame = latest;
                }
            }
            if let Some(path) = &options.app_view_snapshot {
                save_frame(path, &frame)?;
            } else if let Some(directory) = &options.app_view_window_snapshots {
                std::fs::create_dir_all(directory)?;
                save_frame(&directory.join("app-view.png"), &frame)?;
            }
            if has_input {
                session.focus_app_view_display(Some(display.id)).await?;
                let (tap, text) =
                    if let [control, text @ ..] = options.app_view_target_input.as_slice() {
                        let events = options
                            .app_view_layout_events
                            .as_deref()
                            .context("control input needs layout events")?;
                        let tap =
                            layout::click_point(events, control, Some((frame.width, frame.height)))
                                .await?;
                        (tap, text)
                    } else {
                        let [x, y, text @ ..] = options.app_view_input.as_slice() else {
                            unreachable!("validated click coordinates")
                        };
                        (
                            [
                                x.parse().context("invalid app view X")?,
                                y.parse().context("invalid app view Y")?,
                            ],
                            text,
                        )
                    };
                super::validation::input(session, &frame, &tap, &[], None).await?;
                for segment in text {
                    session
                        .send_input(InputEvent::Text(segment.clone()))
                        .await?;
                }
            }
            if let Some(seconds) = options.app_view_hold {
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
            session.end_app_view().await
        } else {
            Ok(())
        };
        if ended.is_ok() {
            println!("App view ended ({:?})", state.borrow().end_reason);
        }
        result?;
        ended?;
    }
    Ok(())
}

async fn print_app_view_activity(mut events: tokio::sync::broadcast::Receiver<SessionEvent>) {
    loop {
        match events.recv().await {
            Ok(SessionEvent::AppViewNotification(notification)) => println!(
                "App view notification app={:?} sequence={} timestamp_ms={} title_bytes={} body_bytes={}",
                notification.app_name,
                notification.sequence,
                notification.timestamp_ms,
                notification.title.len(),
                notification.body.len(),
            ),
            Ok(SessionEvent::AppViewBadge(badge)) => {
                println!("App view badge text={:?}", badge.text)
            }
            Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
            _ => {}
        }
    }
}

async fn take_over_app(
    session: &RemoteSession,
    app_id: u64,
    size: MatchWindowSize,
    timeout: Duration,
    seamless: bool,
) -> Result<AppViewDisplay> {
    let open = || async {
        if seamless {
            session.take_over_app_view_windows(app_id, size).await
        } else {
            session.take_over_app_view(app_id, size).await
        }
    };
    match open().await {
        Err(kd_sdk::Error::AppView(kd_sdk::AppViewStatus::ControlRequired)) => {
            let collaboration = session
                .collaboration()
                .context("shared control is unavailable")?;
            let mut changes = collaboration.changes();
            collaboration.request_control().await?;
            println!("Requested control for app view takeover");
            tokio::time::timeout(timeout, async {
                loop {
                    let state = changes.latest();
                    if state.self_id.is_some() && state.self_id == state.holder_id {
                        return Ok::<_, kd_sdk::FeatureError>(());
                    }
                    changes.changed().await?;
                }
            })
            .await
            .context("timed out waiting for shared control")??;
            Ok(open().await?)
        }
        result => Ok(result?),
    }
}

fn find_app<'a>(apps: &'a [WorkspaceApp], selector: &str) -> Result<&'a WorkspaceApp> {
    let id = selector.parse::<u64>().ok();
    let identifier = selector.strip_prefix("bundle:");
    let name = selector.to_lowercase();
    let mut matches = apps.iter().filter(|app| {
        if let Some(id) = id {
            app.id == id
        } else if let Some(identifier) = identifier {
            app.running && app.identifier.as_deref() == Some(identifier)
        } else {
            app.name.to_lowercase() == name
        }
    });
    let first = matches.next().with_context(|| {
        let names: Vec<_> = apps
            .iter()
            .map(|app| format!("{} ({})", app.name, app.id))
            .collect();
        format!(
            "no application matches {selector:?}. Catalog: {}",
            names.join(", ")
        )
    })?;
    ensure!(
        matches.next().is_none(),
        "multiple applications are named {selector:?}; select one by ID"
    );
    Ok(first)
}

async fn app_frame(
    session: &RemoteSession,
    events: &mut tokio::sync::broadcast::Receiver<SessionEvent>,
    display: &AppViewDisplay,
    timeout: Duration,
) -> Result<std::sync::Arc<VideoFrame>> {
    let frame = wait_for_frame(
        session,
        events,
        display.id,
        Some((display.width, display.height)),
        timeout,
        false,
    )
    .await?;
    println!(
        "App view {} ({}) {}x{} HiDPI={}",
        display.app_name, display.id, display.width, display.height, display.hi_dpi
    );
    Ok(frame)
}

async fn screenshot(
    session: &RemoteSession,
    events: &mut tokio::sync::broadcast::Receiver<SessionEvent>,
    id: u64,
    path: &Path,
    timeout: Duration,
) -> Result<()> {
    let frame = wait_for_frame(session, events, id, None, timeout, false).await?;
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
        false,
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
    retry_capture: bool,
) -> Result<std::sync::Arc<VideoFrame>> {
    let mut frames = session.frames_for_display(id);
    tokio::time::timeout(timeout, async {
        let mut events_open = true;
        loop {
            tokio::select! {
                frame = frames.recv() => {
                    let frame = frame.context("session ended before the display produced a frame")?;
                    if size.is_none_or(|size| (frame.width, frame.height) == size) { return Ok(frame); }
                }
                event = events.recv(), if events_open => match event {
                    Ok(SessionEvent::DisplayStreamFailed(failure)) if failure.display_id == id => {
                        if retry_capture && failure.status() == DisplayStreamStatus::CaptureFailed {
                            println!("App view window stream {id} unavailable; waiting for capture retry");
                        } else {
                            bail!("display {id}: {:?}", failure.status());
                        }
                    },
                    Err(tokio::sync::broadcast::error::RecvError::Closed) => events_open = false,
                    _ => {}
                }
            }
        }
    }).await.with_context(|| format!("timed out waiting for display {id}"))?
}

fn save_frame(path: &Path, frame: &VideoFrame) -> Result<()> {
    super::validation::snapshot(path, frame)?;
    print_saved_frame(path, frame);
    Ok(())
}

fn print_saved_frame(path: &Path, frame: &VideoFrame) {
    println!(
        "Display {} {}x{} saved to {}",
        frame.display_id,
        frame.width,
        frame.height,
        path.display()
    );
}

#[cfg(test)]
mod tests {
    use clap::Parser;

    #[test]
    fn app_view_cli_parses_catalog_selector_and_mode_sequence() {
        let request = crate::Cli::try_parse_from([
            "kubedesk",
            "connect",
            "local",
            "--app-view",
            "Browser",
            "--app-view-size",
            "1280x800/1920x1080",
            "--app-view-resize",
            "1440x900/1920x1080",
            "--app-view-resize",
            "2560x1440/3840x2160+hidpi",
            "--app-view-snapshot",
            "app.png",
            "--app-view-input",
            "400",
            "300",
            "Hello ",
            "中文",
            "--app-view-hold",
            "10",
            "--app-view-take-over",
        ])
        .unwrap();
        let Some(crate::Command::Connect(connect)) = request.command else {
            panic!("expected connect")
        };
        let options = connect.headless.display_check;
        assert_eq!(options.app_view.as_deref(), Some("Browser"));
        assert_eq!(options.app_view_size.unwrap().width, 1280);
        assert_eq!(options.app_view_resize.len(), 2);
        assert!(options.app_view_resize[1].hi_dpi);
        assert_eq!(options.app_view_input, ["400", "300", "Hello ", "中文"]);
        assert!(options.app_view_take_over);
        let apps = [
            kd_sdk::WorkspaceApp {
                id: 7,
                name: "Browser".into(),
                identifier: Some("com.example.browser".into()),
                running: true,
                ..Default::default()
            },
            kd_sdk::WorkspaceApp {
                id: 8,
                name: "Browser Copy".into(),
                identifier: Some("com.example.browser".into()),
                ..Default::default()
            },
        ];
        assert_eq!(super::find_app(&apps, "7").unwrap(), &apps[0]);
        assert_eq!(super::find_app(&apps, "browser").unwrap(), &apps[0]);
        assert_eq!(
            super::find_app(&apps, "bundle:com.example.browser").unwrap(),
            &apps[0]
        );
    }

    #[test]
    fn single_app_view_cli_accepts_a_control_and_text_segments() {
        let request = crate::Cli::try_parse_from([
            "kubedesk",
            "connect",
            "local",
            "--app-view",
            "Browser",
            "--app-view-size",
            "800x600/800x600",
            "--app-view-layout-events",
            "events.jsonl",
            "--app-view-target-input",
            "editor",
            "Hello ",
            "中文",
        ])
        .unwrap();
        let Some(crate::Command::Connect(connect)) = request.command else {
            panic!("expected connect")
        };
        let options = connect.headless.display_check;
        assert_eq!(options.app_view_target_input, ["editor", "Hello ", "中文"]);
    }

    #[test]
    fn seamless_app_view_cli_accepts_ordered_window_checks() {
        use super::{DisplayOptions, windows};
        use clap::Parser;

        #[derive(Parser)]
        struct Args {
            #[command(flatten)]
            display: DisplayOptions,
            #[arg(long)]
            view: bool,
        }
        let args = Args::try_parse_from([
            "connect",
            "--app-view",
            "Browser",
            "--app-view-size",
            "1280x800/1920x1080",
            "--app-view-seamless",
            "--app-view-window-snapshots",
            "frames",
            "--app-view-layout-events",
            "events.jsonl",
            "--app-view-window-step",
            r#"{"action":"resize","window":42,"width_px":820,"height_px":640}"#,
            "--app-view-window-step",
            r#"{"action":"click_target","window":42,"control":"second"}"#,
            "--app-view-window-step",
            r#"{"action":"wait","window":"Page title"}"#,
            "--app-view-window-step",
            r#"{"action":"drag","window":"Page title","x":30,"y":10,"to_x":80,"to_y":40}"#,
        ])
        .unwrap()
        .display;
        assert!(args.app_view_seamless);
        assert!(matches!(args.app_view_window_step.as_slice(), [
            windows::Step::Resize {window: windows::Target::Id(42), width_px: 820, height_px: 640 },
            windows::Step::ClickTarget {window: windows::Target::Id(42), control},
            windows::Step::Wait { window: windows::Target::Title(wait_title) },
            windows::Step::Drag { window: windows::Target::Title(title), .. }
        ] if control == "second" && wait_title == title && title == "Page title"));
    }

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
