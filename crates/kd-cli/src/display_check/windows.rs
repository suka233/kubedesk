use kd_capture::popup_trace;
use kd_sdk::{
    AppViewDragPhase, AppViewPointer, AppViewPointerAction, AppViewWindow, AppViewWindowAction,
    AppViewWindowOperation, AppViewWindows, InputEvent, KeyState, MouseButton, MouseButtonKind,
    MouseMove,
};
use serde::Deserialize;
use serde_json::json;
use tokio::sync::{broadcast, watch};

use super::*;

#[derive(Clone, Debug, Deserialize)]
#[serde(untagged)]
pub(super) enum Target {
    Id(u64),
    Title(String),
}

impl Target {
    fn matches(&self, window: &AppViewWindow) -> bool {
        window.parent_window_id.is_none()
            && match self {
                Self::Id(id) => window.window_id == *id,
                Self::Title(title) => window.title == *title,
            }
    }
}

#[derive(Clone, Debug, Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub(super) enum Step {
    Resize {
        window: Target,
        width_px: u32,
        height_px: u32,
    },
    Activate {
        window: Target,
    },
    Close {
        window: Target,
    },
    Click {
        window: Target,
        x: i32,
        y: i32,
    },
    ClickTarget {
        window: Target,
        control: String,
    },
    MeasurePopup {
        window: Target,
        control: String,
    },
    Key {
        window: Target,
        code: String,
    },
    Text {
        window: Target,
        text: String,
    },
    Drag {
        window: Target,
        x: i32,
        y: i32,
        to_x: i32,
        to_y: i32,
    },
    ProbeDrag {
        window: Target,
        x: i32,
        y: i32,
    },
    Wait {
        window: Target,
    },
    Snapshot,
}

pub(super) fn parse(value: &str) -> Result<Step> {
    Ok(serde_json::from_str(value)?)
}

pub(super) async fn run(
    session: &RemoteSession,
    events: &mut broadcast::Receiver<SessionEvent>,
    directory: Option<&Path>,
    steps: Vec<Step>,
    layouts: Option<&Path>,
    hold: Option<u64>,
    timeout: Duration,
) -> Result<()> {
    let mut changes = session.app_view_windows_changes();
    let snapshot = tokio::time::timeout(timeout, changes.wait_for(Option::is_some))
        .await??
        .clone()
        .expect("checked snapshot");
    print_windows(&snapshot);
    if let Some(directory) = directory {
        snapshots(session, events, &snapshot, directory, timeout).await?;
    }
    for step in steps {
        tokio::time::timeout(
            timeout,
            perform(
                session,
                events,
                &mut changes,
                step,
                directory,
                layouts,
                timeout,
            ),
        )
        .await??;
    }
    if let Some(hold) = hold {
        let _ = tokio::time::timeout(Duration::from_secs(hold), async {
            loop {
                let snapshot = changes.borrow_and_update().clone();
                let Some(snapshot) = snapshot else { break };
                print_windows(&snapshot);
                if changes.changed().await.is_err() {
                    break;
                }
            }
        })
        .await;
    }
    Ok(())
}

pub(super) async fn verify_two_apps(
    session: &RemoteSession,
    [first, second]: [AppViewDisplay; 2],
    [first_log, second_log]: [&Path; 2],
    timeout: Duration,
) -> Result<()> {
    ensure!(
        second.seamless && first.app_view_id != second.app_view_id,
        "expected distinct app views"
    );
    let mut inventories = session.app_view_window_lists();
    let editor = Target::Title("TestWindows".into());
    let streams = {
        let inventories = tokio::time::timeout(
            timeout,
            inventories.wait_for(|views| {
                [first.app_view_id, second.app_view_id].iter().all(|id| {
                    views
                        .get(id)
                        .and_then(|view| find_window(view, &editor).ok())
                        .is_some_and(|window| window.stream_id.is_some())
                })
            }),
        )
        .await??;
        [first.app_view_id, second.app_view_id].map(|id| {
            let window = find_window(&inventories[&id], &editor).expect("fixture window observed");
            window.stream_id.expect("fixture stream observed")
        })
    };
    ensure!(streams[0] != streams[1], "the apps share a window stream");
    println!(
        "App view pair opened {}",
        json!({"views": [first.app_view_id, second.app_view_id], "streams": streams})
    );
    let [first_text, second_text] = ["First app 中文", "Second app 中文"];
    for (stream, log, text) in [
        (streams[0], first_log, first_text),
        (streams[1], second_log, second_text),
    ] {
        tokio::time::timeout(timeout, async {
            session.focus_app_view_display(Some(stream)).await?;
            let [x, y] = layout::click_point(log, "editor", None).await?;
            click(session, stream, x, y).await?;
            session.send_input(InputEvent::Text(text.into())).await?;
            layout::wait_for_editor_text(log, text).await
        })
        .await??;
    }
    session.end_app_view_for(first.app_view_id).await?;
    ensure!(
        !inventories.borrow().contains_key(&first.app_view_id)
            && inventories
                .borrow()
                .get(&second.app_view_id)
                .is_some_and(|view| view
                    .windows
                    .iter()
                    .any(|window| window.stream_id == Some(streams[1]))),
        "closing the first application changed the other application's stream"
    );
    println!(
        "App view pair closed {}",
        json!({"closed": first.app_view_id, "remaining": second.app_view_id})
    );
    let suffix = " after close";
    tokio::time::timeout(timeout, async {
        session.focus_app_view_display(Some(streams[1])).await?;
        session.send_input(InputEvent::Text(suffix.into())).await?;
        layout::wait_for_editor_text(second_log, &format!("{second_text}{suffix}")).await
    })
    .await??;
    session.end_app_view_for(second.app_view_id).await?;
    Ok(())
}

async fn perform(
    session: &RemoteSession,
    events: &mut broadcast::Receiver<SessionEvent>,
    changes: &mut watch::Receiver<Option<AppViewWindows>>,
    step: Step,
    directory: Option<&Path>,
    layouts: Option<&Path>,
    timeout: Duration,
) -> Result<()> {
    let snapshot = changes
        .borrow_and_update()
        .clone()
        .context("app view ended")?;
    let target = match &step {
        Step::Resize { window, .. }
        | Step::Activate { window }
        | Step::Close { window }
        | Step::Click { window, .. }
        | Step::ClickTarget { window, .. }
        | Step::MeasurePopup { window, .. }
        | Step::Key { window, .. }
        | Step::Text { window, .. }
        | Step::Drag { window, .. }
        | Step::ProbeDrag { window, .. } => window,
        Step::Wait { window } => {
            let snapshot = changes
                .wait_for(|snapshot| {
                    snapshot.as_ref().is_none_or(|snapshot| {
                        snapshot
                            .windows
                            .iter()
                            .any(|entry| window.matches(entry) && entry.stream_id.is_some())
                    })
                })
                .await?;
            let snapshot = snapshot.as_ref().context("app view ended")?;
            find_window(snapshot, window)?;
            print_windows(snapshot);
            return Ok(());
        }
        Step::Snapshot => {
            return snapshots(
                session,
                events,
                &snapshot,
                directory.context("snapshot step needs --app-view-window-snapshots")?,
                timeout,
            )
            .await;
        }
    };
    let window = find_window(&snapshot, target)?;
    let id = window.window_id;
    match step {
        Step::Resize {
            width_px,
            height_px,
            ..
        } => {
            let actual = operate(
                session,
                id,
                AppViewWindowAction::Resize,
                (width_px, height_px),
            )
            .await?
            .context("missing result geometry")?;
            println!(
                "App view resize {}",
                json!({"window_id": id, "width_px": actual.width_px, "height_px": actual.height_px})
            );
        }
        Step::Activate { .. } => {
            operate(session, id, AppViewWindowAction::Activate, (0, 0)).await?;
            println!("App view activated {id}");
        }
        Step::Close { .. } => {
            operate(session, id, AppViewWindowAction::Close, (0, 0)).await?;
            println!("App view close requested {id}");
        }
        step => {
            operate(session, id, AppViewWindowAction::Activate, (0, 0)).await?;
            let snapshot = changes
                .wait_for(|snapshot| {
                    snapshot.as_ref().is_none_or(|snapshot| {
                        snapshot
                            .windows
                            .iter()
                            .any(|window| window.window_id == id && window.stream_id.is_some())
                    })
                })
                .await?;
            let stream = snapshot
                .as_ref()
                .and_then(|snapshot| {
                    snapshot
                        .windows
                        .iter()
                        .find(|window| window.window_id == id)
                })
                .and_then(|window| window.stream_id)
                .context("window has no stream")?;
            drop(snapshot);
            session.focus_app_view_display(Some(stream)).await?;
            match step {
                Step::Click { x, y, .. } => click(session, stream, x, y).await?,
                Step::ClickTarget { control, .. } => {
                    let layouts = layouts.context("click_target needs --app-view-layout-events")?;
                    let [x, y] = layout::click_point(layouts, &control, None).await?;
                    click(session, stream, x, y).await?;
                }
                Step::MeasurePopup { control, .. } => {
                    let layouts =
                        layouts.context("measure_popup needs --app-view-layout-events")?;
                    let [x, y] = layout::click_point(layouts, &control, None).await?;
                    let mut frames = session.decoded_video_frames();
                    let started = std::time::Instant::now();
                    let clicked = click(session, stream, x, y).await;
                    println!(
                        "App view popup click {}",
                        json!({"window_id": id, "stream_id": stream, "click_us": popup_trace::uptime_us(started)})
                    );
                    clicked?;
                    loop {
                        let frame = frames.recv().await?;
                        let [_, u, v] = frame.i420_planes();
                        let [_, u_stride, v_stride] = frame.strides();
                        if frame.display_id == stream
                            && frame.decoded_at() >= started
                            && popup_trace::in_i420(
                                frame.width.div_ceil(2) as usize,
                                u,
                                v,
                                u_stride,
                                v_stride,
                            )
                        {
                            let elapsed_ms =
                                frame.decoded_at().duration_since(started).as_secs_f64() * 1000.0;
                            println!(
                                "App view popup decoded {}",
                                json!({"window_id": id, "stream_id": stream,
                                    "pts_us": frame.pts_us, "first_frame_ms": elapsed_ms,
                                    "decoded_us": popup_trace::uptime_us(frame.decoded_at())})
                            );
                            break;
                        }
                    }
                }
                Step::Key { code, .. } => {
                    session
                        .send_input(InputEvent::Key {
                            code: code.clone(),
                            down: true,
                        })
                        .await?;
                    session
                        .send_input(InputEvent::Key { code, down: false })
                        .await?;
                }
                Step::Text { text, .. } => session.send_input(InputEvent::Text(text)).await?,
                Step::ProbeDrag { x, y, .. } => {
                    let native_drag = session
                        .probe_app_view_drag(MouseMove {
                            display_id: stream,
                            x,
                            y,
                        })
                        .await?;
                    println!(
                        "App view drag probe {}",
                        json!({"window_id": id, "native_drag": native_drag})
                    );
                }
                Step::Drag {
                    x, y, to_x, to_y, ..
                } => {
                    let mut events = session.events();
                    pointer(session, stream, x, y, Some(true)).await?;
                    for step in 1..=8 {
                        tokio::time::sleep(Duration::from_millis(25)).await;
                        let along = |from: i32, to: i32| {
                            (i64::from(from) + (i64::from(to) - i64::from(from)) * step / 8) as i32
                        };
                        pointer(session, stream, along(x, to_x), along(y, to_y), None).await?;
                    }
                    pointer(session, stream, to_x, to_y, Some(false)).await?;
                    loop {
                        if let SessionEvent::AppViewDrag(drag) = events.recv().await?
                            && drag.window_id == id
                        {
                            let phase = drag
                                .phase()
                                .as_str_name()
                                .trim_start_matches("APP_VIEW_DRAG_PHASE_")
                                .to_ascii_lowercase();
                            println!(
                                "App view drag {}",
                                json!({"window_id": id, "stream_id": drag.stream_id,
                                "phase": phase, "dx_points": drag.dx_points, "dy_points": drag.dy_points})
                            );
                            if drag.phase() == AppViewDragPhase::End {
                                break;
                            }
                        }
                    }
                }
                _ => unreachable!("window input step"),
            }
        }
    }
    if let Some(snapshot) = changes.borrow_and_update().as_ref() {
        print_windows(snapshot);
    }
    Ok(())
}

fn find_window<'a>(snapshot: &'a AppViewWindows, target: &Target) -> Result<&'a AppViewWindow> {
    let mut windows = snapshot
        .windows
        .iter()
        .filter(|window| target.matches(window));
    let window = windows
        .next()
        .with_context(|| format!("no window matches {target:?}"))?;
    ensure!(
        windows.next().is_none(),
        "multiple windows match {target:?}; use a window ID"
    );
    Ok(window)
}

async fn operate(
    session: &RemoteSession,
    id: u64,
    action: AppViewWindowAction,
    size: (u32, u32),
) -> Result<Option<AppViewWindow>> {
    Ok(session
        .operate_app_view_window(AppViewWindowOperation {
            window_id: id,
            action: action as i32,
            width_px: size.0,
            height_px: size.1,
        })
        .await?)
}

async fn click(session: &RemoteSession, stream: u64, x: i32, y: i32) -> Result<()> {
    pointer(session, stream, x, y, Some(true)).await?;
    pointer(session, stream, x, y, Some(false)).await
}

async fn pointer(
    session: &RemoteSession,
    stream_id: u64,
    x: i32,
    y: i32,
    down: Option<bool>,
) -> Result<()> {
    session
        .send_app_view_pointer(AppViewPointer {
            position: Some(MouseMove {
                display_id: stream_id,
                x,
                y,
            }),
            action: down.map(|down| {
                AppViewPointerAction::Button(MouseButton {
                    button: MouseButtonKind::Left as i32,
                    state: if down { KeyState::Down } else { KeyState::Up } as i32,
                })
            }),
        })
        .await?;
    Ok(())
}

fn print_windows(snapshot: &AppViewWindows) {
    let windows: Vec<_> = snapshot.windows.iter().map(|window| json!({
        "window_id": window.window_id, "title": window.title, "stream_id": window.stream_id,
        "parent_window_id": window.parent_window_id, "active": window.active,
        "width_px": window.width_px, "height_px": window.height_px,
        "x_points": window.x_points, "y_points": window.y_points,
        "capture_width_px": window.capture_width_px, "capture_height_px": window.capture_height_px,
        "title_bar": window.title_bar.as_ref().map(|rect| [rect.x, rect.y, rect.width, rect.height]),
        "window_buttons": window.window_buttons.as_ref().map(|rect| [rect.x, rect.y, rect.width, rect.height]),
    })).collect();
    println!(
        "App view windows {}",
        json!({"display_id": snapshot.display_id, "windows": windows, "icon_bytes": snapshot.icon_png.len()})
    );
}

async fn snapshots(
    session: &RemoteSession,
    events: &mut broadcast::Receiver<SessionEvent>,
    snapshot: &AppViewWindows,
    directory: &Path,
    timeout: Duration,
) -> Result<()> {
    std::fs::create_dir_all(directory)?;
    for window in snapshot
        .windows
        .iter()
        .filter(|window| window.parent_window_id.is_none())
    {
        let Some(stream) = window.stream_id else {
            continue;
        };
        let frame = wait_for_frame(
            session,
            events,
            stream,
            Some((window.capture_width_px, window.capture_height_px)),
            timeout,
            true,
        )
        .await?;
        let path = directory.join(format!("window-{}-stream-{stream}.png", window.window_id));
        super::super::validation::overwrite_window_snapshot(&path, &frame)?;
        print_saved_frame(&path, &frame);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use kd_capture::popup_trace::in_i420;

    #[test]
    fn popup_marker_requires_both_colors_in_the_same_frame() {
        let (mut u, mut v) = ([128; 48], [128; 48]);
        u[8..24].fill(210);
        v[8..24].fill(220);
        assert!(!in_i420(40, &u, &v, 48, 48));
        u[24..40].fill(43);
        v[24..40].fill(32);
        assert!(in_i420(40, &u, &v, 48, 48));
    }
}
