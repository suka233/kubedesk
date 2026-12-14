//! Loopback controller for remote application startup and window selection.

#[cfg(not(all(target_os = "macos", feature = "workspace", feature = "input")))]
fn main() {
    eprintln!("The app view startup scenario needs a macOS desktop build.");
}

#[cfg(all(target_os = "macos", feature = "workspace", feature = "input"))]
#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    // Sessions spawn local tasks, as they do in the apps.
    tokio::task::LocalSet::new().run_until(macos::run()).await
}

#[cfg(all(target_os = "macos", feature = "workspace", feature = "input"))]
mod macos {
    use std::{
        collections::BTreeMap,
        net::SocketAddr,
        path::PathBuf,
        sync::Arc,
        time::{Duration, Instant},
    };

    use kd_core::internal::kd_proto::v1::{
        AppViewStageRect, AppViewWindowSelection, AppViewWindowSubscription, AppViewWindows,
        KeyState, MouseButton, MouseButtonKind, MouseMove, app_view_pointer,
    };
    use kd_core::{
        AppViewEndReason, AppViewWindowAction, AppViewWindowOperation, ConnectConfig,
        MatchWindowSize, Node, NodeConfig, Permission, RemoteSession, VideoCodec, VideoFrame,
        frame_bgra,
    };
    use tokio::sync::broadcast::{Receiver, error::RecvError};

    type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
    const CHROMIUM: &str = "com.google.chrome.for.testing";
    const MATCH: MatchWindowSize = MatchWindowSize {
        width: 1920,
        height: 940,
        max_width: 1920,
        max_height: 940,
        hi_dpi: false,
    };
    const STAGE: MatchWindowSize = MatchWindowSize {
        width: 1280,
        height: 800,
        max_width: 1536,
        max_height: 1000,
        hi_dpi: false,
    };

    fn progress(step: std::fmt::Arguments<'_>) {
        eprintln!("App view step {step}");
    }

    pub(super) async fn run() -> Result<()> {
        let [address, password_file, data_dir, scenario, target, count]: [std::ffi::OsString; 6] =
            std::env::args_os()
                .skip(1)
                .collect::<Vec<_>>()
                .try_into()
                .map_err(
                    |_| "expected ADDRESS PASSWORD_FILE CONTROLLER_DATA SCENARIO TARGET COUNT",
                )?;
        let address: SocketAddr = address.to_string_lossy().parse()?;
        let count: u32 = count.to_string_lossy().parse()?;
        if !address.ip().is_loopback() || count == 0 {
            return Err("the test controller needs loopback and a positive sample count".into());
        }
        let password = std::fs::read_to_string(password_file)?
            .trim_end()
            .to_owned();
        let node = Node::new(NodeConfig {
            data_dir: Some(PathBuf::from(data_dir)),
            server: Some(String::new()),
            listen: "127.0.0.1:0".parse()?,
            ..Default::default()
        })?;
        progress(format_args!("connecting to the loopback host"));
        let mut session = node
            .connect_direct(
                address,
                None,
                ConnectConfig {
                    command_line: true,
                    password: Some(password),
                    permissions: vec![Permission::View, Permission::Input],
                    defer_display_selection: true,
                    preferred_video_codec: (scenario == "shared-stage").then_some(VideoCodec::H265),
                    ..Default::default()
                },
            )
            .await?;
        progress(format_args!(
            "connected, starting {}",
            scenario.to_string_lossy()
        ));
        let result = async {
            match scenario.to_str() {
                Some("matched-startup") => {
                    measure(&session, target.to_string_lossy().parse()?, count).await
                }
                Some("idle-isolation") => {
                    let idle = Duration::from_secs(u64::from(count));
                    tokio::time::timeout(
                        // Allow another full interval after a late repaint on the local desktop.
                        idle * 2 + Duration::from_secs(145),
                        isolate(&session, &target.to_string_lossy(), idle),
                    )
                    .await
                    .map_err(|_| "idle isolation timed out; see the last App view step")?
                }
                Some("shared-stage") => tokio::time::timeout(
                    Duration::from_secs(110),
                    check_shared_stage(&session, &target.to_string_lossy()),
                )
                .await
                .map_err(|_| "shared stage timed out; see the last App view step")?,
                Some("window-choice") => tokio::time::timeout(
                    Duration::from_secs(110),
                    check_window_choice(&session, &target.to_string_lossy()),
                )
                .await
                .map_err(|_| "window choice timed out; see the last App view step")?,
                _ => Err("unknown app view scenario".into()),
            }
        }
        .await;
        if let Err(error) = &result {
            progress(format_args!("scenario failed: {error}"));
        }
        progress(format_args!("closing the session"));
        let closed = session.close().await;
        result?;
        closed?;
        Ok(())
    }

    const MARKERS: [[u8; 3]; 6] = [
        [48, 51, 212],
        [61, 184, 46],
        [212, 71, 54],
        [43, 189, 212],
        [191, 51, 171],
        [201, 184, 51],
    ];

    async fn check_shared_stage(session: &RemoteSession, identifier: &str) -> Result<()> {
        progress(format_args!("reading the shared stage fixture catalog"));
        let apps = session.list_app_view_apps().await?;
        let app = apps
            .iter()
            .find(|app| app.running && app.identifier.as_deref() == Some(identifier))
            .ok_or("stage fixture missing from the app catalog")?;
        let choices = session.list_app_view_choices(app.id).await?;
        if choices.windows.len() != 6 {
            return Err("the stage fixture must have six windows".into());
        }
        let ids = choices
            .windows
            .iter()
            .map(|window| window.window_id)
            .collect::<Vec<_>>();
        session.subscribe_displays(vec![]).await?;
        progress(format_args!("opening the six selected windows"));
        let started = Instant::now();
        let view = session
            .start_app_view_selected(
                app.id,
                STAGE,
                true,
                Some(AppViewWindowSelection {
                    window_ids: ids.clone(),
                    new_window: false,
                }),
            )
            .await?;
        progress(format_args!("waiting for the shared stage layout"));
        let mut lists = session.app_view_window_lists();
        let snapshot = lists
            .wait_for(|lists| {
                lists
                    .get(&view.app_view_id)
                    .is_some_and(|snapshot| !snapshot.windows.is_empty())
            })
            .await?[&view.app_view_id]
            .clone();
        let stream = snapshot.windows[0]
            .stream_id
            .ok_or("missing stage stream")?;
        let generation = snapshot.windows[0]
            .stage_crop
            .as_ref()
            .ok_or("shared stage not available")?
            .layout_generation;
        if snapshot.windows.len() != 6
            || snapshot.windows.iter().any(|window| {
                window.stream_id != Some(stream)
                    || window
                        .stage_crop
                        .as_ref()
                        .is_none_or(|crop| crop.layout_generation != generation)
            })
        {
            return Err("the six windows do not share one video stream".into());
        }
        progress(format_args!(
            "waiting for shared stream {stream}, layout {generation}"
        ));
        let first = stage_frame(session, stream, generation).await?;
        let first_ms = first.decoded_at.duration_since(started).as_secs_f64() * 1000.0;
        let opening = stage_colors(&snapshot, &first)?;
        progress(format_args!(
            "all six stage crops show content at {first_ms:.3} ms"
        ));
        let codec = session.statistics().codec;
        if codec != "H265" {
            return Err("the stage did not start with HEVC".into());
        }
        let mut resources = session.video_decoder_resources();
        if *resources.borrow() != BTreeMap::from([(stream, 1)]) {
            return Err("the six windows did not use exactly one decoder".into());
        }
        println!(
            "App view video_resources {}",
            serde_json::json!({"open_decoders": resources.borrow().values().sum::<usize>()})
        );

        let first_window = snapshot
            .windows
            .iter()
            .find(|window| window.title == "Choice 1")
            .ok_or("fixture window missing")?;
        let second_window = snapshot
            .windows
            .iter()
            .find(|window| window.title == "Choice 2")
            .ok_or("fixture window missing")?;
        session.focus_app_view_display(Some(stream)).await?;
        progress(format_args!("switching the active window on the stage"));
        activate_stage_window(session, view.app_view_id, second_window.window_id).await?;
        let switched = lists
            .wait_for(|lists| {
                lists[&view.app_view_id]
                    .windows
                    .iter()
                    .any(|window| window.window_id == second_window.window_id && window.active)
            })
            .await?[&view.app_view_id]
            .clone();
        let switched_colors = stage_colors(&switched, &first)?;

        progress(format_args!(
            "resizing the second window and checking its new crop"
        ));
        let resized = session
            .operate_app_view_window_for(
                view.app_view_id,
                AppViewWindowOperation {
                    window_id: second_window.window_id,
                    action: AppViewWindowAction::Resize as i32,
                    width_px: 440,
                    height_px: 300,
                },
            )
            .await?
            .ok_or("resize lost its window")?;
        let (list, resized_frame) = stage_snapshot(session, view.app_view_id, stream, |list| {
            let resized = list.windows.iter().any(|window| {
                window.window_id == resized.window_id
                    && (window.width_px, window.height_px) == (440, 300)
            });
            six_window_generation(list, stream).filter(|&next| resized && next > generation)
        })
        .await?;
        let resized_colors = stage_colors(&list, &resized_frame)?;

        progress(format_args!(
            "opening the second window's menu and checking its crop"
        ));
        click_stage(
            session,
            stream,
            second_window.window_id,
            (80, 84),
            MouseButtonKind::Right,
        )
        .await?;
        let menu_crop = |list: &AppViewWindows| {
            list.windows.iter().find_map(|window| {
                (window.parent_window_id == Some(second_window.window_id)
                    && window.stream_id == Some(stream))
                .then_some(window.stage_crop)
                .flatten()
            })
        };
        let (menu_layout, frame) = stage_snapshot(session, view.app_view_id, stream, |list| {
            menu_crop(list).map(|crop| crop.layout_generation)
        })
        .await?;
        let menu = menu_crop(&menu_layout).ok_or("menu crop missing")?;
        for before in &list.windows {
            let during = menu_layout
                .windows
                .iter()
                .find(|window| window.window_id == before.window_id)
                .ok_or("a stage window disappeared while the menu was open")?;
            if (during.x_points, during.y_points) != (before.x_points, before.y_points) {
                return Err("opening the menu moved a stage window".into());
            }
        }
        let marker = crop_coverage(&frame, &frame_bgra(&frame)?, &menu, [255, 0, 255])?;
        if marker < 3.0 {
            return Err("the menu crop missed the fixture marker".into());
        }
        for down in [true, false] {
            session
                .send_input(kd_core::InputEvent::Key {
                    code: "Escape".into(),
                    down,
                })
                .await?;
        }
        progress(format_args!(
            "waiting for the menu to close and the stage to go idle"
        ));
        stage_snapshot(session, view.app_view_id, stream, |list| {
            six_window_generation(list, stream).filter(|&next| next > menu.layout_generation)
        })
        .await?;
        tokio::time::sleep(Duration::from_millis(500)).await;
        let idle = measure_stage_rate(session, stream).await?;
        if idle.0 != 0.0 {
            return Err("the static stage kept sending video".into());
        }

        progress(format_args!(
            "measuring video with one and then all windows animating"
        ));
        activate_stage_window(session, view.app_view_id, first_window.window_id).await?;
        click_stage(
            session,
            stream,
            first_window.window_id,
            (70, 84),
            MouseButtonKind::Left,
        )
        .await?;
        tokio::time::sleep(Duration::from_millis(500)).await;
        let one_moving = measure_stage_rate(session, stream).await?;
        click_stage(
            session,
            stream,
            first_window.window_id,
            (165, 84),
            MouseButtonKind::Left,
        )
        .await?;
        tokio::time::sleep(Duration::from_millis(500)).await;
        let all_moving = measure_stage_rate(session, stream).await?;
        click_stage(
            session,
            stream,
            first_window.window_id,
            (165, 84),
            MouseButtonKind::Left,
        )
        .await?;
        if one_moving.0 == 0.0 || all_moving.0 == 0.0 {
            return Err("stage animation produced no video".into());
        }
        let one_moving_bits = 1000.0 * one_moving.1 / one_moving.0;
        let all_moving_bits = 1000.0 * all_moving.1 / all_moving.0;

        progress(format_args!(
            "unsubscribing the stage and waiting for decoder release"
        ));
        session
            .features()
            .set_app_view_windows_subscribed(AppViewWindowSubscription {
                app_view_id: view.app_view_id,
                window_ids: ids,
                subscribed: false,
            })
            .await?;
        lists
            .wait_for(|lists| {
                lists[&view.app_view_id]
                    .windows
                    .iter()
                    .all(|window| window.stream_id != Some(stream))
            })
            .await?;
        resources.wait_for(BTreeMap::is_empty).await?;
        let frames = session.frames_for_display(stream);
        tokio::time::timeout(Duration::from_secs(5), async {
            while session.subscribed_displays().contains(&stream) || frames.latest().is_some() {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .map_err(|_| "the last stage frame survived unsubscription")?;
        println!(
            "App view video_resources {}",
            serde_json::json!({"closed_decoders": resources.borrow().len()})
        );
        session.end_app_view_for(view.app_view_id).await?;
        println!(
            "App view shared stage {}",
            serde_json::json!({
                "first_ms": first_ms, "codec": codec,
                "open_marker_percent": opening, "switch_marker_percent": switched_colors,
                "resize_marker_percent": resized_colors, "menu_marker_percent": marker,
                "idle_fps": idle.0, "idle_kbps": idle.1,
                "one_moving_fps": one_moving.0, "one_moving_kbps": one_moving.1,
                "all_moving_fps": all_moving.0, "all_moving_kbps": all_moving.1,
                "one_moving_bits_per_frame": one_moving_bits, "all_moving_bits_per_frame": all_moving_bits,
            })
        );
        Ok(())
    }

    fn six_window_generation(snapshot: &AppViewWindows, stream: u64) -> Option<u64> {
        let first = snapshot
            .windows
            .first()?
            .stage_crop
            .as_ref()?
            .layout_generation;
        (snapshot.windows.len() == 6
            && snapshot.windows.iter().all(|window| {
                window.parent_window_id.is_none()
                    && window.stream_id == Some(stream)
                    && window
                        .stage_crop
                        .as_ref()
                        .is_some_and(|crop| crop.layout_generation == first)
            }))
        .then_some(first)
    }

    async fn stage_snapshot(
        session: &RemoteSession,
        view: u64,
        stream: u64,
        generation: impl Fn(&AppViewWindows) -> Option<u64>,
    ) -> Result<(AppViewWindows, Arc<VideoFrame>)> {
        let mut lists = session.app_view_window_lists();
        let mut frames = session.frames_for_display(stream);
        let mut frame = frames.latest();
        loop {
            // Layout metadata and video can advance independently while AppKit updates
            // the menu or resized window. Only verify crops against their own generation.
            let snapshot = lists.borrow_and_update().get(&view).cloned();
            if let (Some(snapshot), Some(frame)) = (snapshot, frame.as_ref())
                && generation(&snapshot) == Some(frame.layout_generation)
            {
                return Ok((snapshot, frame.clone()));
            }
            tokio::select! {
                update = lists.changed() => update?,
                next = frames.recv() => {
                    frame = Some(next.ok_or("stage stream closed")?);
                }
            }
        }
    }

    async fn stage_frame(
        session: &RemoteSession,
        stream: u64,
        generation: u64,
    ) -> Result<Arc<VideoFrame>> {
        let mut frames = session.frames_for_display(stream);
        loop {
            let frame = frames.recv().await.ok_or("stage stream closed")?;
            if frame.layout_generation == generation {
                return Ok(frame);
            }
            if frame.layout_generation > generation {
                return Err("stage layout changed before pixel verification".into());
            }
        }
    }

    async fn activate_stage_window(
        session: &RemoteSession,
        view: u64,
        window_id: u64,
    ) -> Result<()> {
        session
            .operate_app_view_window_for(
                view,
                AppViewWindowOperation {
                    window_id,
                    action: AppViewWindowAction::Activate as i32,
                    ..Default::default()
                },
            )
            .await?;
        Ok(())
    }

    async fn click_stage(
        session: &RemoteSession,
        stream: u64,
        window: u64,
        (x, y): (i32, i32),
        kind: MouseButtonKind,
    ) -> Result<()> {
        for state in [KeyState::Down, KeyState::Up] {
            session
                .send_app_stage_pointer(
                    window,
                    kd_core::AppViewPointer {
                        position: Some(MouseMove {
                            display_id: stream,
                            x,
                            y,
                        }),
                        action: Some(app_view_pointer::Action::Button(MouseButton {
                            button: kind as i32,
                            state: state as i32,
                        })),
                    },
                )
                .await?;
        }
        Ok(())
    }

    async fn measure_stage_rate(session: &RemoteSession, stream: u64) -> Result<(f64, f64)> {
        let mut incoming = session.decoded_video_frames();
        let span = Duration::from_secs(2);
        let deadline = tokio::time::Instant::now() + span;
        let (mut count, mut bytes) = (0, 0);
        while let Ok(frame) = tokio::time::timeout_at(deadline, next_frame(&mut incoming)).await {
            let frame = frame?;
            if frame.display_id == stream {
                count += 1;
                bytes += frame.encoded_bytes;
            }
        }
        Ok((
            f64::from(count) / span.as_secs_f64(),
            bytes as f64 * 0.008 / span.as_secs_f64(),
        ))
    }

    fn stage_colors(snapshot: &AppViewWindows, frame: &VideoFrame) -> Result<Vec<f64>> {
        let bgra = frame_bgra(frame)?;
        snapshot
            .windows
            .iter()
            .filter(|window| window.parent_window_id.is_none())
            .map(|window| {
                let number: usize = window
                    .title
                    .strip_prefix("Choice ")
                    .ok_or("invalid fixture title")?
                    .parse()?;
                let crop = window
                    .stage_crop
                    .as_ref()
                    .ok_or("fixture window has no stage crop")?;
                let coverage = crop_coverage(frame, &bgra, crop, MARKERS[number - 1])?;
                if coverage < 55.0 {
                    return Err(
                        format!("fixture color coverage below threshold: {coverage}").into(),
                    );
                }
                Ok(coverage)
            })
            .collect()
    }

    fn crop_coverage(
        frame: &VideoFrame,
        bgra: &[u8],
        crop: &AppViewStageRect,
        color: [u8; 3],
    ) -> Result<f64> {
        if crop.layout_generation != frame.layout_generation
            || crop.x + crop.width > frame.pixels.width
            || crop.y + crop.height > frame.pixels.height
        {
            return Err("crop and decoded stage layout disagree".into());
        }
        let stride = frame.pixels.width as usize * 4;
        let colored: usize = (crop.y..crop.y + crop.height)
            .map(|row| {
                let start = row as usize * stride + crop.x as usize * 4;
                bgra[start..start + crop.width as usize * 4]
                    .chunks_exact(4)
                    .filter(|pixel| {
                        pixel[..3]
                            .iter()
                            .zip(color)
                            .all(|(&actual, expected)| actual.abs_diff(expected) < 55)
                    })
                    .count()
            })
            .sum();
        Ok(100.0 * colored as f64 / f64::from(crop.width * crop.height))
    }

    async fn check_window_choice(session: &RemoteSession, fixture: &str) -> Result<()> {
        progress(format_args!(
            "reading the window choice fixture catalog and geometry"
        ));
        let apps = session.list_app_view_apps().await?;
        let app = apps
            .iter()
            .find(|app| app.running && app.identifier.as_deref() == Some(fixture))
            .ok_or("window fixture missing from the app catalog")?;
        let inventory = session.list_app_view_choices(app.id).await?;
        if inventory.windows.len() != 3 || !inventory.can_open_new_window {
            return Err("the window fixture must expose three windows and Command-N".into());
        }
        let original: Vec<_> = inventory
            .windows
            .iter()
            .map(|window| window.window_id)
            .collect();
        let positions = window_positions()?;
        let desktop = session
            .displays()
            .await?
            .displays
            .into_iter()
            .find(|display| display.primary && !display.is_virtual)
            .ok_or("missing physical desktop")?
            .id;
        session.subscribe_displays(vec![desktop]).await?;
        progress(format_args!(
            "waiting for the first desktop frame on {desktop}"
        ));
        let mut desktop_frames = session.frames_for_display(desktop);
        let desktop_before = desktop_frames.recv().await.ok_or("missing desktop frame")?;

        let existing = |id| AppViewWindowSelection {
            window_ids: vec![id],
            new_window: false,
        };
        let new_window = || AppViewWindowSelection {
            new_window: true,
            ..Default::default()
        };
        progress(format_args!("opening only existing window {}", original[1]));
        let view = session
            .start_app_view_selected(app.id, STAGE, true, Some(existing(original[1])))
            .await?;
        let scope = view.app_view_id;
        let roots = window_streams(session, scope, 1).await?;
        if roots != [original[1]] {
            return Err("the host staged a window outside the initial selection".into());
        }
        unchanged_windows(&positions, &[original[0], original[2]]).await?;
        progress(format_args!("creating a window in view {scope}"));
        session.open_app_view_windows(scope, new_window()).await?;
        let roots = window_streams(session, scope, 2).await?;
        let added_new = *roots
            .iter()
            .find(|id| !original.contains(id))
            .ok_or("a window was not created in the active view")?;
        unchanged_windows(&positions, &[original[0], original[2]]).await?;
        progress(format_args!(
            "adding existing window {} to view {scope}",
            original[0]
        ));
        session
            .open_app_view_windows(scope, existing(original[0]))
            .await?;
        let roots = window_streams(session, scope, 3).await?;
        if !roots.contains(&original[0]) || roots.contains(&original[2]) {
            return Err("the wrong existing window was added".into());
        }
        unchanged_windows(&positions, &[original[2]]).await?;
        progress(format_args!(
            "ending view {scope} and checking restored geometry"
        ));
        session.end_app_view_for(scope).await?;
        unchanged_windows(&positions, &original).await?;
        on_physical_display(added_new)?;

        let before_new = window_positions()?;
        progress(format_args!(
            "starting a fresh view with the New Window choice"
        ));
        let view = session
            .start_app_view_selected(app.id, STAGE, true, Some(new_window()))
            .await?;
        let created = window_streams(session, view.app_view_id, 1).await?[0];
        if before_new.contains_key(&created) {
            return Err("starting with New Window opened an existing window".into());
        }
        let existing = [original[0], original[1], original[2], added_new];
        unchanged_windows(&before_new, &existing).await?;
        progress(format_args!(
            "ending the fresh view and checking restored geometry"
        ));
        session.end_app_view_for(view.app_view_id).await?;
        unchanged_windows(&before_new, &existing).await?;
        on_physical_display(created)?;
        progress(format_args!(
            "checking that desktop stream {desktop} still produces frames"
        ));
        if session.subscribed_displays() != [desktop]
            || desktop_frames
                .recv()
                .await
                .is_none_or(|frame| frame.pixels.pts <= desktop_before.pixels.pts)
        {
            return Err("the desktop stream did not survive the window selection scenario".into());
        }
        println!(
            "App view window choice {}",
            serde_json::json!({
                "selected": original[1], "added_existing": original[0], "untouched": original[2],
                "added_new": added_new, "started_new": created, "desktop": desktop,
            })
        );
        Ok(())
    }

    async fn window_streams(
        session: &RemoteSession,
        view_id: u64,
        count: usize,
    ) -> Result<Vec<u64>> {
        progress(format_args!(
            "waiting for {count} window streams in view {view_id}"
        ));
        let mut lists = session.app_view_window_lists();
        let windows = lists
            .wait_for(|lists| {
                lists.get(&view_id).is_some_and(|list| {
                    list.windows
                        .iter()
                        .filter(|window| window.parent_window_id.is_none())
                        .filter(|window| window.stream_id.is_some())
                        .count()
                        >= count
                })
            })
            .await?[&view_id]
            .windows
            .clone();
        let roots: Vec<_> = windows
            .iter()
            .filter(|window| window.parent_window_id.is_none())
            .collect();
        if roots.len() != count {
            return Err("unexpected number of top-level windows on the stage".into());
        }
        for window in &roots {
            let stream = window.stream_id.ok_or("missing window stream")?;
            progress(format_args!(
                "verifying window {} on stream {stream}, crop {:?}",
                window.window_id, window.stage_crop
            ));
            let frame = {
                let mut frames = session.frames_for_display(stream);
                if let Some(frame) = frames.latest() {
                    frame
                } else {
                    frames.recv().await.ok_or("missing window frame")?
                }
            };
            let coverage = if let Some(crop) = &window.stage_crop {
                let frame = stage_frame(session, frame.display_id, crop.layout_generation).await?;
                crop_coverage(&frame, &frame_bgra(&frame)?, crop, MARKERS[5])?
            } else {
                color_coverage(&frame)?
            };
            if coverage < 30.0 {
                return Err("a selected window did not show its fixture color".into());
            }
        }
        Ok(roots.into_iter().map(|window| window.window_id).collect())
    }

    fn window_positions() -> Result<BTreeMap<u64, kd_capture::DesktopWindow>> {
        Ok(
            kd_capture::with_platform_context(kd_capture::macos_desktop_windows)?
                .into_iter()
                .map(|window| (window.id, window))
                .collect(),
        )
    }

    async fn unchanged_windows(
        before: &BTreeMap<u64, kd_capture::DesktopWindow>,
        ids: &[u64],
    ) -> Result<()> {
        let expected = ids
            .iter()
            .map(|id| {
                let window = before.get(id).ok_or("missing original test window")?;
                Ok((*id, (window.origin, window.size)))
            })
            .collect::<Result<Vec<_>>>()?;
        let deadline = tokio::time::Instant::now() + Duration::from_millis(800);
        loop {
            let after = window_positions()?;
            let mismatch = expected.iter().find_map(|&(id, geometry)| {
                let observed = after.get(&id).map(|window| (window.origin, window.size));
                (observed != Some(geometry)).then_some((id, geometry, observed))
            });
            let Some((id, expected, observed)) = mismatch else {
                return Ok(());
            };
            if tokio::time::Instant::now() >= deadline {
                return Err(format!("window {id} changed physical geometry: expected {expected:?}, observed {observed:?}").into());
            }
            // Quartz can publish intermediate coordinates while a screen arrangement settles.
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    }

    fn on_physical_display(id: u64) -> Result<()> {
        let positions = window_positions()?;
        let window = positions
            .get(&id)
            .ok_or("a newly created window disappeared")?;
        let physical = kd_capture::with_platform_context(kd_capture::macos_physical_bounds)?;
        let (x, y) = (
            window.origin.x + window.size.0 / 2.0,
            window.origin.y + window.size.1 / 2.0,
        );
        if !physical.iter().any(|(_, area)| {
            let (left, top) = (f64::from(area.x), f64::from(area.y));
            x >= left
                && y >= top
                && x < left + f64::from(area.width)
                && y < top + f64::from(area.height)
        }) {
            return Err("a newly created window did not return to a physical display".into());
        }
        Ok(())
    }

    async fn isolate(session: &RemoteSession, fixture: &str, idle: Duration) -> Result<()> {
        let browser = open_window(session, CHROMIUM).await?;
        let editor = open_window(session, fixture).await?;
        let mut browser_frames = session.frames_for_display(browser.stream);
        let mut editor_frames = session.frames_for_display(editor.stream);
        progress(format_args!(
            "waiting for the first Chromium frame on {}",
            browser.stream
        ));
        let first = browser_frames
            .recv()
            .await
            .ok_or("missing Chromium frame")?;
        let coverage = color_coverage(&first)?;
        if coverage < 30.0 {
            return Err(format!(
                "the first decoded Chromium frame had only {coverage:.2}% fixture color"
            )
            .into());
        }
        progress(format_args!(
            "waiting for the first editor frame on {}",
            editor.stream
        ));
        let editor_before = editor_frames.recv().await.ok_or("missing editor frame")?;
        let mut views = session.app_view_changes();
        let mut last_frame = tokio::time::Instant::now();
        let idle_started = last_frame;
        let mut next_report = idle_started + Duration::from_secs(30);
        let mut browser_updates = 0;
        progress(format_args!(
            "waiting for {} seconds without a Chromium frame",
            idle.as_secs()
        ));
        loop {
            if [browser.view, editor.view].iter().any(|id| {
                views
                    .borrow()
                    .views
                    .get(id)
                    .is_none_or(|view| view.display.is_none())
            }) {
                return Err("an application view ended during the idle interval".into());
            }
            tokio::select! {
                frame = browser_frames.recv() => {
                    frame.ok_or("the idle Chromium stream closed")?;
                    let quiet = last_frame.elapsed().as_secs_f64();
                    if quiet >= 2.0 {
                        progress(format_args!("Chromium sent another frame after {quiet:.1}s of quiet (elapsed {:.1}s)", idle_started.elapsed().as_secs_f64()));
                    }
                    last_frame = tokio::time::Instant::now();
                    browser_updates += 1;
                }
                updated = views.changed() => updated?,
                () = tokio::time::sleep_until(next_report) => {
                    progress(format_args!("idle wait: elapsed={:.1}s quiet={:.1}s Chromium_frames={browser_updates}", idle_started.elapsed().as_secs_f64(), last_frame.elapsed().as_secs_f64()));
                    next_report += Duration::from_secs(30);
                }
                () = tokio::time::sleep_until(last_frame + idle) => break,
            }
        }

        progress(format_args!(
            "asking Chromium view {} to quit",
            browser.view
        ));
        session
            .operate_app_view_window_for(
                browser.view,
                AppViewWindowOperation {
                    action: AppViewWindowAction::QuitApplication as i32,
                    ..Default::default()
                },
            )
            .await?;
        progress(format_args!(
            "waiting for the Chromium application-exit notification"
        ));
        views
            .wait_for(|state| {
                state
                    .views
                    .get(&browser.view)
                    .is_some_and(|view| view.end_reason == AppViewEndReason::AppExited)
            })
            .await?;
        if views
            .borrow()
            .views
            .get(&editor.view)
            .is_none_or(|view| view.display.is_none())
        {
            return Err("the other application was restored with Chromium".into());
        }
        // A static editor need not produce frames on its own. A new size verifies that
        // both input and capture still work after the other application has exited.
        let ended = Instant::now();
        let expected = (
            editor_before.pixels.width + 80,
            editor_before.pixels.height + 60,
        );
        progress(format_args!(
            "resizing the surviving editor to {}x{} after Chromium exited",
            expected.0, expected.1
        ));
        let resized = session
            .operate_app_view_window_for(
                editor.view,
                AppViewWindowOperation {
                    window_id: editor.window,
                    action: AppViewWindowAction::Resize as i32,
                    width_px: expected.0,
                    height_px: expected.1,
                },
            )
            .await?
            .ok_or("the surviving editor window could not be resized")?;
        progress(format_args!(
            "waiting for the editor frame {}x{} on {} (resize reply reports {}x{})",
            expected.0,
            expected.1,
            editor.stream,
            resized.capture_width_px,
            resized.capture_height_px
        ));
        // The operation can return before the host publishes the updated crop metadata.
        // The fixture fits the requested size, so use its decoded frame as the check.
        tokio::time::timeout(Duration::from_secs(20), async {
            loop {
                let frame = editor_frames
                    .recv()
                    .await
                    .ok_or("the other application stream closed")?;
                if frame.decoded_at > ended && (frame.pixels.width, frame.pixels.height) == expected
                {
                    return Ok::<_, &str>(());
                }
            }
        })
        .await
        .map_err(|_| "no resized editor frame after Chromium exited")??;
        progress(format_args!("ending the surviving editor view"));
        session.end_app_view_for(editor.view).await?;
        println!(
            "App view isolation {}",
            serde_json::json!({
                "quiet_seconds": idle.as_secs(), "exited_apps": 1, "surviving_streams": 1,
            })
        );
        Ok(())
    }

    struct OpenedWindow {
        view: u64,
        window: u64,
        stream: u64,
    }

    async fn open_window(session: &RemoteSession, identifier: &str) -> Result<OpenedWindow> {
        progress(format_args!("looking up the application {identifier}"));
        let apps = session.list_app_view_apps().await?;
        let app = apps
            .iter()
            .find(|app| app.running && app.identifier.as_deref() == Some(identifier))
            .ok_or("a running test application is missing from the catalog")?;
        if identifier == CHROMIUM {
            progress(format_args!(
                "waiting for the Chromium fixture to paint before opening it"
            ));
            tokio::time::timeout(Duration::from_secs(15), async {
                loop {
                    let choices = session.list_app_view_choices(app.id).await?;
                    if let Some(window) = choices.windows.iter().find(|window| window.frontmost)
                        && let Ok(preview) = image::load_from_memory_with_format(
                            &window.thumbnail_png,
                            image::ImageFormat::Png,
                        )
                    {
                        let rgba = preview.into_rgba8();
                        let matching = rgba
                            .pixels()
                            .filter(|pixel| fixture_color(pixel[0], pixel[1], pixel[2]))
                            .count();
                        if 100.0 * matching as f64 / f64::from(rgba.width() * rgba.height()) >= 30.0
                        {
                            return Ok::<_, Box<dyn std::error::Error>>(());
                        }
                    }
                    tokio::time::sleep(Duration::from_millis(100)).await;
                }
            })
            .await
            .map_err(|_| "the local Chromium fixture did not paint before opening")??;
        }
        progress(format_args!("opening the application {identifier}"));
        let view = session.start_app_view_windows(app.id, STAGE).await?;
        let mut lists = session.app_view_window_lists();
        progress(format_args!("waiting for a stream ID for {identifier}"));
        let lists = lists
            .wait_for(|lists| {
                lists.get(&view.app_view_id).is_some_and(|layout| {
                    layout
                        .windows
                        .iter()
                        .any(|window| window.stream_id.is_some())
                })
            })
            .await?;
        let (window, stream) = lists[&view.app_view_id]
            .windows
            .iter()
            .find_map(|window| window.stream_id.map(|stream| (window.window_id, stream)))
            .ok_or("missing application stream ID")?;
        Ok(OpenedWindow {
            view: view.app_view_id,
            window,
            stream,
        })
    }

    async fn select_test_source(session: &RemoteSession, pid: u32) -> Result<()> {
        let windows = kd_capture::with_platform_context(kd_capture::macos_desktop_windows)?;
        let displays = session.displays().await?;
        let source = displays
            .displays
            .iter()
            .filter(|display| !display.is_virtual)
            .filter(|display| {
                let scale = f64::from(display.scale);
                let x = display.logical_x.unwrap_or(f64::from(display.x) / scale);
                let y = display.logical_y.unwrap_or(f64::from(display.y) / scale);
                let right = x + f64::from(display.width) / scale;
                let bottom = y + f64::from(display.height) / scale;
                // Window matching moves top-level windows from the selected physical screen.
                !windows
                    .iter()
                    .filter(|w| w.layer == 0 && w.owner.pid != pid)
                    .any(|w| {
                        w.origin.x < right
                            && w.origin.x + w.size.0 > x
                            && w.origin.y < bottom
                            && w.origin.y + w.size.1 > y
                    })
            })
            .max_by_key(|display| display.primary)
            .ok_or("window matching needs a source display free of non-test application windows")?;
        session.select_display(source.id).await?;
        Ok(())
    }

    async fn measure(session: &RemoteSession, pid: u32, runs: u32) -> Result<()> {
        progress(format_args!(
            "locating Chromium and selecting a safe physical source for matching"
        ));
        let apps = session.list_app_view_apps().await?;
        let app = apps
            .iter()
            .find(|app| app.running && app.identifier.as_deref() == Some(CHROMIUM))
            .ok_or("Chrome for Testing is not in the application catalog")?;
        select_test_source(session, pid).await?;
        progress(format_args!("starting window matching"));
        let matched = session.start_match_window(MATCH).await?;
        let result: Result<()> = async {
            let match_is_primary = session
                .displays()
                .await?
                .displays
                .iter()
                .any(|display| display.id == matched.id && display.primary);
            if !match_is_primary {
                return Err("the matched display did not become primary".into());
            }
            for attempt in 1..=runs {
                tokio::time::timeout(
                    Duration::from_secs(65),
                    open_and_check(session, matched.id, app.id, attempt),
                )
                .await
                .map_err(|_| {
                    format!("startup sample {attempt} timed out; see the last App view step")
                })??;
            }
            Ok(())
        }
        .await;
        progress(format_args!("ending window matching"));
        let ended = session.end_match_window().await;
        result?;
        ended?;
        Ok(())
    }

    async fn open_and_check(
        session: &RemoteSession,
        matched: u64,
        app: u64,
        attempt: u32,
    ) -> Result<()> {
        let mut incoming = session.decoded_video_frames();
        let mut lists = session.app_view_window_lists();
        progress(format_args!(
            "sample {attempt}: opening Chromium on its application stage"
        ));
        let started = Instant::now();
        let mut first = BTreeMap::new();
        let opening = session.start_app_view_windows(app, STAGE);
        tokio::pin!(opening);
        let display = loop {
            tokio::select! {
                display = &mut opening => break display?,
                frame = next_frame(&mut incoming) => {
                    let frame = frame?;
                    if frame.display_id != matched {
                        first.entry(frame.display_id).or_insert(frame);
                    }
                }
            }
        };
        let result: Result<()> = async {
            if !display.seamless || display.app_view_id == 0 {
                return Err("the test requires seamless window streams".into());
            }
            progress(format_args!("sample {attempt}: waiting for stream IDs"));
            let streams = lists
                .wait_for(|lists| {
                    lists.get(&display.app_view_id).is_some_and(|layout| {
                        layout
                            .windows
                            .iter()
                            .any(|window| window.stream_id.is_some())
                    })
                })
                .await?[&display.app_view_id]
                .windows
                .iter()
                .filter(|window| window.parent_window_id.is_none())
                .filter_map(|window| window.stream_id)
                .collect::<Vec<_>>();
            if streams.is_empty() || streams.contains(&matched) {
                return Err("the application did not publish distinct window streams".into());
            }
            first.retain(|id, _| streams.contains(id));
            progress(format_args!(
                "sample {attempt}: verifying first frames on {streams:?}"
            ));
            while first.len() < streams.len() {
                let frame = next_frame(&mut incoming).await?;
                if streams.contains(&frame.display_id) {
                    first.entry(frame.display_id).or_insert(frame);
                }
            }
            if session
                .match_window_changes()
                .borrow()
                .display
                .as_ref()
                .is_none_or(|display| display.id != matched)
            {
                return Err("window matching ended while starting the application".into());
            }
            let mut first_any_ms = f64::INFINITY;
            for frame in first.values() {
                first_any_ms = first_any_ms
                    .min(frame.decoded_at.duration_since(started).as_secs_f64() * 1000.0);
            }
            // The browser can show its window before the fixture page paints, so the
            // startup time is the first frame that shows the page.
            let mut shown = first
                .values()
                .map(|frame| Ok((frame.clone(), color_coverage(frame)?)))
                .collect::<Result<Vec<_>>>()?
                .into_iter()
                .find(|(_, coverage)| *coverage >= 30.0);
            let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
            while shown.is_none() {
                let frame = tokio::time::timeout_at(deadline, next_frame(&mut incoming))
                    .await
                    .map_err(
                        |_| "the Chromium fixture did not appear within 5 s of the first frame",
                    )??;
                if streams.contains(&frame.display_id) {
                    let coverage = color_coverage(&frame)?;
                    if coverage >= 30.0 {
                        shown = Some((frame, coverage));
                    }
                }
            }
            let (frame, marker_percent) = shown.expect("a frame with the fixture");
            let first_ms = frame.decoded_at.duration_since(started).as_secs_f64() * 1000.0;
            println!(
                "App view startup {}",
                serde_json::json!({
                    "attempt": attempt, "first_ms": first_ms, "first_any_ms": first_any_ms,
                    "windows": first.len(), "marker_percent": marker_percent,
                })
            );
            Ok(())
        }
        .await;
        progress(format_args!(
            "sample {attempt}: restoring Chromium to the matched desktop"
        ));
        let ended = session.end_app_view_for(display.app_view_id).await;
        result?;
        ended?;
        Ok(())
    }

    async fn next_frame(incoming: &mut Receiver<Arc<VideoFrame>>) -> Result<Arc<VideoFrame>> {
        match incoming.recv().await {
            Ok(frame) => Ok(frame),
            Err(RecvError::Lagged(_)) => Err("the test missed decoded frames".into()),
            Err(RecvError::Closed) => Err("the session stopped decoding frames".into()),
        }
    }

    fn color_coverage(frame: &VideoFrame) -> Result<f64> {
        let bgra = frame_bgra(frame)?;
        let colored = bgra
            .chunks_exact(4)
            .filter(|pixel| fixture_color(pixel[2], pixel[1], pixel[0]))
            .count();
        Ok(100.0 * colored as f64 / (bgra.len() / 4) as f64)
    }

    fn fixture_color(red: u8, green: u8, blue: u8) -> bool {
        red <= 65 && green >= 110 && blue >= 110
    }
}
