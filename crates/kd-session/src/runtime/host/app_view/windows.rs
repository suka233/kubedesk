use std::collections::{BTreeMap, HashSet};

use kd_capture::{AppWindowCapture, Point, WindowTarget};
use wire::{AppViewDragPhase as Phase, AppViewWindow as Window, AppViewWindowAction as Operation};

use super::*;

const MAX_WINDOWS: usize = 256;
const DRAG_RELEASE_SETTLE: Duration = Duration::from_millis(24);

#[derive(Default)]
struct Layout {
    windows: Vec<Window>,
    regions: BTreeMap<u64, AppWindowCapture>,
    recent: HashMap<u64, u64>,
    front: Option<u64>,
    activation: u64,
}

impl Layout {
    fn refresh(&mut self, mut windows: Vec<Window>, stage: &DisplayInfo) -> bool {
        windows.truncate(MAX_WINDOWS);
        let front = windows
            .iter()
            .find(|w| w.active && w.parent_window_id.is_none())
            .map(|w| w.window_id);
        if front != self.front {
            if let Some(id) = front {
                self.activation += 1;
                self.recent.insert(id, self.activation);
            }
            self.front = front;
        }
        self.recent
            .retain(|id, _| windows.iter().any(|w| w.window_id == *id));
        let mut ranked: Vec<_> = windows
            .iter()
            .filter(|w| w.parent_window_id.is_none())
            .collect();
        ranked.sort_by_key(|window| {
            (
                !window.active,
                std::cmp::Reverse(self.recent.get(&window.window_id).copied().unwrap_or(0)),
                window.z_order,
            )
        });
        let regions: BTreeMap<_, _> = ranked
            .into_iter()
            .filter_map(|root| {
                let children = windows
                    .iter()
                    .filter(|w| w.parent_window_id == Some(root.window_id));
                crop(root, children, stage).map(|region| (root.window_id, region))
            })
            .take(super::super::super::media::MAX_APP_VIEW_STREAMS)
            .collect();
        for window in &mut windows {
            window.stream_id = None;
            if let Some((origin, size)) =
                regions.get(&window.window_id).map(|r| (r.origin, r.pixels))
            {
                let scale = stage.scale_factor;
                window.capture_x_px = ((origin.x - window.x_points) * scale).round() as i32;
                window.capture_y_px = ((origin.y - window.y_points) * scale).round() as i32;
                (window.capture_width_px, window.capture_height_px) = size;
            }
        }
        if self.windows == windows && self.regions == regions {
            return false;
        }
        self.windows = windows;
        self.regions = regions;
        true
    }
}

fn crop<'a>(
    root: &'a Window,
    children: impl Iterator<Item = &'a Window>,
    stage: &DisplayInfo,
) -> Option<AppWindowCapture> {
    AppWindowCapture::crop(
        0,
        (stage.width, stage.height),
        stage.scale_factor,
        std::iter::once(root).chain(children).map(|window| {
            (
                WindowTarget {
                    id: window.window_id,
                    owner_pid: 0,
                },
                LogicalPoint {
                    x: window.x_points,
                    y: window.y_points,
                },
                (window.width_points, window.height_points),
            )
        }),
    )
}

struct WindowStream {
    stream: Weak<AppViewStream>,
    region: AppWindowCapture,
}

pub(super) struct SeamlessHost {
    updates: RefCell<watch::Receiver<Vec<Window>>>,
    layout: RefCell<Layout>,
    streams: RefCell<HashMap<u64, WindowStream>>,
    icon_png: RefCell<Vec<u8>>,
    hidden: RefCell<HashSet<u64>>,
    drag: RefCell<Option<Drag>>,
    drag_events: RefCell<Vec<wire::AppViewDrag>>,
    last_click: Cell<Option<(u64, Instant)>>,
}

struct Drag {
    window_id: u64,
    stream_id: u64,
    origin: LogicalPoint,
    size: (f64, f64),
    last: LogicalPoint,
    moving: bool,
    resizing: bool,
    finish: Option<tokio::time::Instant>,
}

impl SeamlessHost {
    pub(super) fn new(
        updates: watch::Receiver<Vec<Window>>,
        icon: Vec<u8>,
        previous: Option<&Self>,
    ) -> Self {
        let mut layout = Layout::default();
        if let Some(previous) = previous {
            let previous = previous.layout.borrow();
            layout.recent.clone_from(&previous.recent);
            layout.front = previous.front;
            layout.activation = previous.activation;
        }
        Self {
            updates: RefCell::new(updates),
            layout: RefCell::new(layout),
            streams: RefCell::default(),
            icon_png: RefCell::new(icon),
            hidden: RefCell::new(
                previous.map_or_else(HashSet::new, |app| app.hidden.borrow().clone()),
            ),
            drag: RefCell::default(),
            drag_events: RefCell::default(),
            last_click: Cell::default(),
        }
    }

    pub(super) fn refresh(&self, stage: &DisplayInfo) -> bool {
        let windows = self.updates.borrow_mut().borrow_and_update().clone();
        let mut layout = self.layout.borrow_mut();
        if let Some((id, click)) = self.last_click.get()
            && click.elapsed() < Duration::from_secs(2)
            && let Some(popup) = windows.iter().find(|window| {
                window.parent_window_id == Some(id)
                    && !layout
                        .windows
                        .iter()
                        .any(|previous| previous.window_id == window.window_id)
            })
        {
            tracing::info!(
                window_id = id,
                popup_id = popup.window_id,
                elapsed_ms = click.elapsed().as_secs_f64() * 1000.0,
                "app view popup discovered after input"
            );
            self.last_click.set(None);
        }
        let changed = layout.refresh(windows, stage);
        if changed {
            self.hidden.borrow_mut().retain(|id| {
                layout
                    .windows
                    .iter()
                    .any(|window| window.window_id == *id && window.parent_window_id.is_none())
            });
        }
        changed
    }

    pub(super) fn pause(&self) {
        for (_, entry) in self.streams.take() {
            if let Some(stream) = entry.stream.upgrade() {
                stream.stop();
            }
        }
    }

    fn region(&self, id: u64, target: &AppViewTarget) -> Option<AppWindowCapture> {
        let mut region = self.layout.borrow().regions.get(&id)?.clone();
        region.display = target.display;
        for window in &mut region.windows {
            window.owner_pid = target.pid;
        }
        Some(region)
    }

    fn update_streams(&self, target: &AppViewTarget) {
        self.streams.borrow_mut().retain(|&id, entry| {
            let Some(stream) = entry.stream.upgrade() else { return false };
            let Some(region) = self.region(id, target) else {
                stream.stop();
                return false;
            };
            if region != entry.region
                && let Some(capturer) = stream.capturer.borrow_mut().as_mut()
            {
                match kd_capture::with_platform_context(|| capturer.update_app_window(&region)) {
                    Ok(()) => entry.region = region,
                    Err(error) => tracing::warn!(%error, window_id = id, "could not update app view window capture"),
                }
            }
            true
        });
    }
}

impl PublishedAppView {
    fn window_native_id(&self, id: u64) -> String {
        format!("app-window-{}-{}-{id}", self.owner, self.started_by_request)
    }
}

impl HostSession {
    pub(super) fn owned_window_app(&self) -> Option<Rc<PublishedAppView>> {
        self.published_app_view()
            .filter(|app| app.owner == self.collaboration().peer().id() && app.seamless.is_some())
    }

    pub(in crate::runtime::host) fn app_window_displays(&self) -> Vec<DisplayInfo> {
        let Some(app) = self.owned_window_app() else {
            return Vec::new();
        };
        let layout = app.seamless.as_ref().expect("window mode").layout.borrow();
        layout
            .windows
            .iter()
            .filter_map(|window| {
                let region = layout.regions.get(&window.window_id)?;
                Some(DisplayInfo {
                    id: app.window_native_id(window.window_id),
                    name: window.title.clone(),
                    width: region.pixels.0,
                    height: region.pixels.1,
                    scale_factor: app.snapshot.scale_factor,
                    position_pixels: Point { x: 0, y: 0 },
                    position_points: LogicalPoint { x: 0.0, y: 0.0 },
                    is_primary: false,
                    is_virtual: true,
                })
            })
            .collect()
    }

    pub(in crate::runtime::host) fn app_window_visible(&self, stream: u64) -> bool {
        self.window_for_stream(stream).is_none_or(|(app, id)| {
            !app.seamless
                .as_ref()
                .expect("window mode")
                .hidden
                .borrow()
                .contains(&id)
        })
    }

    pub(in crate::runtime::host) fn update_app_window_visibility(
        &self,
        update: &wire::AppViewWindowVisibility,
    ) -> bool {
        let Some(app) = self.owned_window_app() else {
            return false;
        };
        if self.displays.id(&app.window_native_id(update.window_id)) != Some(update.stream_id) {
            return false;
        }
        let seamless = app.seamless.as_ref().expect("window mode");
        let mut hidden = seamless.hidden.borrow_mut();
        if update.visible {
            hidden.remove(&update.window_id)
        } else {
            hidden.insert(update.window_id)
        }
    }

    pub(super) fn window_stream_ids(&self) -> Vec<u64> {
        self.displays
            .entries()
            .iter()
            .filter_map(|(id, _)| self.displays.is_app_view_window(*id).then_some(*id))
            .collect()
    }

    pub(in crate::runtime::host) fn window_for_stream(
        &self,
        stream_id: u64,
    ) -> Option<(Rc<PublishedAppView>, u64)> {
        let app = self.owned_window_app().filter(|app| !app.paused.get())?;
        let native_id = self.displays.get(stream_id)?;
        let id = app
            .seamless
            .as_ref()?
            .layout
            .borrow()
            .regions
            .keys()
            .copied()
            .find(|&id| native_id.id == app.window_native_id(id))?;
        Some((app, id))
    }

    pub(in crate::runtime::host) fn app_window_capture_is_current(
        &self,
        stream_id: u64,
        capture: Option<&Rc<AppViewStream>>,
    ) -> bool {
        let Some((app, id)) = self.window_for_stream(stream_id) else {
            return false;
        };
        app.seamless
            .as_ref()
            .expect("window mode")
            .streams
            .borrow()
            .get(&id)
            .and_then(|entry| entry.stream.upgrade())
            .is_some_and(|stream| capture.is_some_and(|capture| Rc::ptr_eq(&stream, capture)))
    }

    pub(super) fn window_stream(&self, stream_id: u64) -> kd_capture::Result<Rc<AppViewStream>> {
        let (app, id) = self
            .window_for_stream(stream_id)
            .ok_or_else(|| CaptureError::DisplayNotFound(stream_id.to_string()))?;
        let seamless = app.seamless.as_ref().expect("window mode");
        if let Some(entry) = seamless.streams.borrow().get(&id)
            && let Some(stream) = entry.stream.upgrade()
            && !stream.frames.is_closed()
        {
            return Ok(stream);
        }
        let region = seamless
            .region(id, &app.target)
            .ok_or(CaptureError::WindowNotFound)?;
        let mut capturer = self
            .resources
            .capturer
            .independent_display_capturer()
            .ok_or(CaptureError::Unsupported)?;
        let frames = kd_capture::with_platform_context(|| {
            capturer.start_app_window(
                &region,
                CaptureOptions {
                    target_fps: 60,
                    ..Default::default()
                },
            )
        })?;
        let stream = Rc::new(AppViewStream {
            frames,
            capturer: RefCell::new(Some(capturer)),
        });
        seamless.streams.borrow_mut().insert(
            id,
            WindowStream {
                stream: Rc::downgrade(&stream),
                region,
            },
        );
        tracing::debug!(
            window_id = id,
            stream_id,
            "starting app view window capture"
        );
        Ok(stream)
    }

    fn window_metadata(&self, app: &PublishedAppView, window: &Window) -> Window {
        let mut window = window.clone();
        let root = window.parent_window_id.unwrap_or(window.window_id);
        window.stream_id = self.displays.id(&app.window_native_id(root));
        window
    }

    pub(super) fn app_window_metadata(&self, id: u64) -> Option<Window> {
        let app = self.owned_window_app()?;
        let layout = app.seamless.as_ref()?.layout.borrow();
        Some(
            self.window_metadata(
                &app,
                layout
                    .windows
                    .iter()
                    .find(|window| window.window_id == id)?,
            ),
        )
    }

    pub(in crate::runtime::host) fn app_window_updates(
        &self,
    ) -> Option<watch::Receiver<Vec<Window>>> {
        let app = self.owned_window_app()?;
        Some(app.seamless.as_ref()?.updates.borrow().clone())
    }

    pub(in crate::runtime::host) async fn refresh_app_windows(
        &mut self,
        grants: &[Permission],
        video: &mut MatchWindowVideo<'_>,
    ) -> Result<()> {
        if self.macos_locked() || self.read_macos_screen_lock() == Some(true) {
            return Ok(());
        }
        let Some(app) = self.owned_window_app().filter(|app| !app.paused.get()) else {
            return Ok(());
        };
        let seamless = app.seamless.as_ref().expect("window mode");
        let stage = app
            .live_info(&*self.resources.capturer)
            .unwrap_or_else(|_| app.snapshot.clone());
        let changed = seamless.refresh(&stage);
        seamless.update_streams(&app.target);
        self.observe_window_drag(false);
        self.send_window_drags().await?;
        if !changed {
            return Ok(());
        }
        let previous = self.window_stream_ids();
        let prior_selection = video.selection();
        let mut selected = prior_selection.clone();
        let subscribe = previous.is_empty() || selected.iter().any(|id| previous.contains(id));
        let inventory_changed = self.refresh_display_inventory()?;
        selected.retain(|&id| self.displays.get(id).is_some());
        if subscribe {
            selected.extend(
                self.window_stream_ids()
                    .into_iter()
                    .filter(|id| !previous.contains(id)),
            );
        }
        video
            .outputs
            .retain(|&id, _| !previous.contains(&id) || self.displays.get(id).is_some());
        self.display_codecs
            .retain(|&id, _| !previous.contains(&id) || self.displays.get(id).is_some());
        if inventory_changed {
            self.session
                .control_sender()
                .send(message(Payload::DisplayList(self.display_list(grants))))
                .await?;
            self.select_app_view_video(&selected, video).await?;
        }
        let selection = video.selection();
        self.publish_app_windows((selection != prior_selection).then_some(selection))
            .await
    }

    pub(super) async fn publish_app_windows(&self, selection: Option<Vec<u64>>) -> Result<()> {
        let Some(app) = self.owned_window_app() else {
            return Ok(());
        };
        let Some(display_id) = self.displays.id(&app.snapshot.id) else {
            return Ok(());
        };
        let seamless = app.seamless.as_ref().expect("window mode");
        let windows = seamless
            .layout
            .borrow()
            .windows
            .iter()
            .map(|window| self.window_metadata(&app, window))
            .collect();
        let mut snapshot = wire::AppViewWindows {
            display_id,
            windows,
            icon_png: seamless.icon_png.take(),
            subscription: selection.map(|display_ids| wire::SubscribeDisplays { display_ids }),
        };
        if snapshot.encoded_len() > kd_proto::MAX_MESSAGE_SIZE - 128 {
            snapshot.icon_png.clear();
        }
        self.session
            .control_sender()
            .send(message(Payload::AppViewWindows(snapshot)))
            .await
    }

    pub(super) async fn request_window_operation(
        &mut self,
        id: u64,
        operation: Option<wire::AppViewWindowOperation>,
    ) -> Result<()> {
        let Some(operation) = operation.filter(|operation| {
            operation.action() != Operation::Unspecified
                && (!matches!(operation.action(), Operation::Zoom | Operation::Resize)
                    || (1..=16383).contains(&operation.width_px)
                        && (1..=16383).contains(&operation.height_px)
                        && u64::from(operation.width_px) * u64::from(operation.height_px)
                            <= 33_554_432)
        }) else {
            return self
                .send_window_result(id, Status::InvalidRequest, None, false)
                .await;
        };
        let Some(window) = self
            .app_window_metadata(operation.window_id)
            .filter(|window| window.parent_window_id.is_none())
        else {
            let status = if self.owned_window_app().is_some() {
                Status::WindowNotFound
            } else {
                Status::NotActive
            };
            return self.send_window_result(id, status, None, false).await;
        };
        let Some(mut active) = self.app_view.take() else {
            return self
                .send_window_result(id, Status::NotActive, None, false)
                .await;
        };
        if operation.action() == Operation::Minimize {
            // The host window remains mapped so its title and popup state can still be observed.
            self.app_view = Some(active);
            return self
                .send_window_result(id, Status::Success, Some(window), false)
                .await;
        }
        self.run_app_view_job(id, async move {
            let (active, status) = tokio::task::spawn_blocking(move || {
                let status = active.lease.operate_window(operation);
                (active, status)
            })
            .await
            .expect("app view window worker");
            AppViewEffect::Window(active, operation, status)
        });
        Ok(())
    }

    pub(super) async fn send_window_result(
        &self,
        request_id: u64,
        status: Status,
        window: Option<Window>,
        native_drag: bool,
    ) -> Result<()> {
        self.session
            .control_sender()
            .send(message(Payload::AppViewResult(wire::AppViewResult {
                request_id,
                status: status as i32,
                window: window.map(Box::new),
                native_drag,
                ..Default::default()
            })))
            .await
    }

    pub(super) fn app_window_point(
        &self,
        mouse: &wire::MouseMove,
    ) -> Option<(LogicalPoint, Point)> {
        let (app, id) = self.window_for_stream(mouse.display_id)?;
        let stage = app.live_info(&*self.resources.capturer).ok()?;
        let seamless = app.seamless.as_ref()?;
        let layout = seamless.layout.borrow();
        let window = layout.windows.iter().find(|w| w.window_id == id)?;
        let drag = seamless.drag.borrow();
        let dragging = drag
            .as_ref()
            .filter(|drag| drag.stream_id == mouse.display_id);
        let (window_origin, _) = self
            .app_view_backend
            .as_ref()?
            .window_frame(&app.target, id)?;
        let origin = dragging.map_or(window_origin, |drag| LogicalPoint {
            x: stage.position_points.x + drag.origin.x,
            y: stage.position_points.y + drag.origin.y,
        });
        let local = Point {
            x: mouse.x,
            y: mouse.y,
        };
        let point = LogicalPoint {
            x: origin.x + f64::from(local.x) / stage.scale_factor,
            y: origin.y + f64::from(local.y) / stage.scale_factor,
        };
        let stage_pixel = stage.point_to_local_pixel(point);
        if stage_pixel.x < 0
            || stage_pixel.y < 0
            || stage_pixel.x >= stage.width as i32
            || stage_pixel.y >= stage.height as i32
        {
            return None;
        }
        if dragging.is_none() {
            let x = f64::from(local.x) / stage.scale_factor;
            let y = f64::from(local.y) / stage.scale_factor;
            let in_window =
                x >= 0.0 && y >= 0.0 && x < window.width_points && y < window.height_points;
            let in_popup = layout
                .windows
                .iter()
                .filter(|w| w.parent_window_id == Some(id))
                .any(|popup| {
                    let x = x - (popup.x_points - window.x_points);
                    let y = y - (popup.y_points - window.y_points);
                    x >= 0.0 && y >= 0.0 && x < popup.width_points && y < popup.height_points
                });
            if !in_window && !in_popup {
                return None;
            }
        }
        Some((point, local))
    }

    pub(super) fn window_accepts_hit(
        &self,
        app: &PublishedAppView,
        id: u64,
        point: LogicalPoint,
    ) -> bool {
        let Some(seamless) = &app.seamless else {
            return false;
        };
        if seamless
            .drag
            .borrow()
            .as_ref()
            .is_some_and(|drag| drag.window_id == id)
        {
            return true;
        }
        let Some(backend) = &self.app_view_backend else {
            return false;
        };
        let layout = seamless.layout.borrow();
        backend
            .desktop_windows()
            .ok()
            .and_then(|windows| {
                windows
                    .into_iter()
                    .find(|w| w.owner.pid == app.target.pid && w.contains(point))
            })
            .is_some_and(|hit| {
                hit.id == id
                    || layout.windows.iter().any(|window| {
                        window.window_id == hit.id && window.parent_window_id == Some(id)
                    })
            })
    }

    pub(super) fn begin_window_drag(&self, stream_id: u64) {
        let Some((app, window_id)) = self.window_for_stream(stream_id) else {
            return;
        };
        self.observe_window_drag(true);
        let Some((origin, size)) = self
            .app_view_backend
            .as_ref()
            .and_then(|backend| backend.window_frame(&app.target, window_id))
        else {
            return;
        };
        let Ok(stage) = app.live_info(&*self.resources.capturer) else {
            return;
        };
        let origin = LogicalPoint {
            x: origin.x - stage.position_points.x,
            y: origin.y - stage.position_points.y,
        };
        app.seamless
            .as_ref()
            .expect("window mode")
            .drag
            .replace(Some(Drag {
                window_id,
                stream_id,
                origin,
                size,
                last: LogicalPoint { x: 0.0, y: 0.0 },
                moving: false,
                resizing: false,
                finish: None,
            }));
    }

    pub(super) fn record_window_click(&self, stream_id: u64) {
        if let Some((app, id)) = self.window_for_stream(stream_id) {
            app.seamless
                .as_ref()
                .expect("window mode")
                .last_click
                .set(Some((id, Instant::now())));
        }
    }

    pub(super) fn schedule_window_drag_end(&self) {
        if let Some(app) = self.owned_window_app()
            && let Some(drag) = app
                .seamless
                .as_ref()
                .expect("window mode")
                .drag
                .borrow_mut()
                .as_mut()
        {
            drag.finish = Some(tokio::time::Instant::now() + DRAG_RELEASE_SETTLE);
        }
    }

    pub(in crate::runtime::host) fn window_drag_deadline(&self) -> Option<tokio::time::Instant> {
        let app = self.owned_window_app()?;
        app.seamless.as_ref()?.drag.borrow().as_ref()?.finish
    }

    pub(super) fn clear_window_drag(&self) {
        if let Some(app) = self.owned_window_app() {
            app.seamless.as_ref().expect("window mode").drag.take();
        }
    }

    pub(in crate::runtime::host) fn observe_window_drag(&self, end: bool) {
        let Some(app) = self.owned_window_app() else {
            return;
        };
        let seamless = app.seamless.as_ref().expect("window mode");
        let mut state = seamless.drag.borrow_mut();
        let Some(drag) = state.as_mut() else { return };
        let Some(backend) = &self.app_view_backend else {
            return;
        };
        let Ok(stage) = app.live_info(&*self.resources.capturer) else {
            if end {
                state.take();
            }
            return;
        };
        let mut events = seamless.drag_events.borrow_mut();
        let event = |phase, dx, dy| wire::AppViewDrag {
            window_id: drag.window_id,
            stream_id: drag.stream_id,
            phase: phase as i32,
            dx_points: dx,
            dy_points: dy,
        };
        if let Some((origin, size)) = backend.window_frame(&app.target, drag.window_id) {
            let dx = origin.x - stage.position_points.x - drag.origin.x;
            let dy = origin.y - stage.position_points.y - drag.origin.y;
            if (size.0 - drag.size.0).abs() > 0.25 || (size.1 - drag.size.1).abs() > 0.25 {
                drag.resizing = true;
            }
            if !drag.resizing
                && ((dx - drag.last.x).abs() > 0.25 || (dy - drag.last.y).abs() > 0.25)
            {
                if !drag.moving {
                    events.push(event(Phase::Start, 0.0, 0.0));
                    drag.moving = true;
                }
                events.push(event(Phase::Move, dx, dy));
                drag.last = LogicalPoint { x: dx, y: dy };
            }
        }
        if end {
            if drag.moving {
                events.push(event(Phase::End, drag.last.x, drag.last.y));
                if !drag.resizing {
                    backend.restore_window_origin(
                        &app.target,
                        drag.window_id,
                        LogicalPoint {
                            x: stage.position_points.x + drag.origin.x,
                            y: stage.position_points.y + drag.origin.y,
                        },
                    );
                }
            }
            state.take();
        }
    }

    pub(in crate::runtime::host) async fn send_window_drags(&self) -> Result<()> {
        let Some(app) = self.owned_window_app() else {
            return Ok(());
        };
        let events = app
            .seamless
            .as_ref()
            .expect("window mode")
            .drag_events
            .take();
        for event in events {
            self.session
                .control_sender()
                .send(message(Payload::AppViewDrag(event)))
                .await?;
        }
        Ok(())
    }
}
