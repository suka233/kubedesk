use std::collections::{BTreeMap, HashSet};

use kd_capture::{AppWindowCapture, Point, WindowTarget, popup_trace};
use wire::{
    AppViewDragPhase as Phase, AppViewWindow as Window, AppViewWindowAction as Operation,
    AppViewWindowKind as Kind,
};

use super::*;
use crate::runtime::media::MAX_APP_VIEW_STREAMS;

const MAX_WINDOWS: usize = 256;
const DRAG_RELEASE_SETTLE: Duration = Duration::from_millis(24);

#[derive(Default)]
struct Layout {
    windows: Vec<Window>,
    regions: BTreeMap<u64, AppWindowCapture>,
    ranked: Vec<u64>,
    recent: HashMap<u64, u64>,
    front: Option<u64>,
    activation: u64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(super) enum LayoutChange {
    Unchanged,
    PopupMetadata,
    Capture,
}

impl Layout {
    fn refresh(&mut self, mut windows: Vec<Window>, stage: &DisplayInfo) -> LayoutChange {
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
        let regions: Vec<_> = ranked
            .into_iter()
            .filter_map(|root| {
                let children = windows
                    .iter()
                    .filter(|w| w.parent_window_id == Some(root.window_id));
                // Geometry can lag the window inventory during native display changes.
                crop(root, children, stage)
                    .or_else(|| self.regions.get(&root.window_id).cloned())
                    .map(|region| (root.window_id, region))
            })
            // The extra candidate records when there are more windows than the session can stream.
            .take(MAX_APP_VIEW_STREAMS + 1)
            .collect();
        let ranked: Vec<_> = regions.iter().map(|(id, _)| *id).collect();
        let regions: BTreeMap<_, _> = regions.into_iter().take(MAX_APP_VIEW_STREAMS).collect();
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
        if self.windows == windows && self.regions == regions && self.ranked == ranked {
            return LayoutChange::Unchanged;
        }
        let change = if self.regions == regions
            && self.ranked == ranked
            && windows_without_popups(&self.windows).eq(windows_without_popups(&windows))
        {
            LayoutChange::PopupMetadata
        } else {
            LayoutChange::Capture
        };
        self.windows = windows;
        self.regions = regions;
        self.ranked = ranked;
        change
    }
}

fn windows_without_popups(windows: &[Window]) -> impl Iterator<Item = Window> {
    windows
        .iter()
        .filter(|window| window.kind() != Kind::Popup)
        .map(|window| {
            let mut window = window.clone();
            // Inserting a popup shifts Quartz's numeric ranks without reordering the roots.
            window.z_order = 0;
            window
        })
}

fn crop<'a>(
    root: &'a Window,
    children: impl Iterator<Item = &'a Window>,
    stage: &DisplayInfo,
) -> Option<AppWindowCapture> {
    let children = children.filter(|window| {
        // In-crop popups are already in the process-filtered pixels. Keep their
        // geometry out of the capture update and the per-sample Quartz check.
        window.kind() != Kind::Popup
            || window.x_points < root.x_points
            || window.y_points < root.y_points
            || window.x_points + window.width_points > root.x_points + root.width_points
            || window.y_points + window.height_points > root.y_points + root.height_points
    });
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
    budget: Cell<usize>,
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
            budget: Cell::new(MAX_APP_VIEW_STREAMS),
            icon_png: RefCell::new(icon),
            hidden: RefCell::new(
                previous.map_or_else(HashSet::new, |app| app.hidden.borrow().clone()),
            ),
            drag: RefCell::default(),
            drag_events: RefCell::default(),
            last_click: Cell::default(),
        }
    }

    pub(super) fn refresh(&self, stage: &DisplayInfo) -> LayoutChange {
        let windows = self.updates.borrow_mut().borrow_and_update().clone();
        let mut layout = self.layout.borrow_mut();
        let popup = self.last_click.get().and_then(|(id, click)| {
            if click.elapsed() >= Duration::from_secs(2) {
                return None;
            }
            let popup = windows.iter().find(|window| {
                window.parent_window_id == Some(id)
                    && window.kind() == Kind::Popup
                    && !layout
                        .windows
                        .iter()
                        .any(|w| w.window_id == window.window_id)
            })?;
            let previous = layout
                .regions
                .get(&id)
                .map(|r| (r.origin, r.size, r.pixels));
            Some((id, click, popup.window_id, previous))
        });
        let change = layout.refresh(windows, stage);
        if let Some((window_id, injected_at, popup_id, previous)) = popup {
            let current = layout
                .regions
                .get(&window_id)
                .map(|r| (r.origin, r.size, r.pixels));
            tracing::info!(
                window_id,
                popup_id,
                injected_us = popup_trace::uptime_us(injected_at),
                layout_us = popup_trace::uptime_us(Instant::now()),
                crop_changed = previous != current,
                "app view popup layout refreshed"
            );
            self.last_click.set(None);
        }
        if change == LayoutChange::Capture {
            self.hidden.borrow_mut().retain(|id| {
                layout
                    .windows
                    .iter()
                    .any(|window| window.window_id == *id && window.parent_window_id.is_none())
            });
        }
        change
    }

    pub(super) fn pause(&self) {
        for (_, entry) in self.streams.take() {
            if let Some(stream) = entry.stream.upgrade() {
                stream.stop();
            }
        }
    }

    fn region(&self, id: u64, target: &AppViewTarget) -> Option<AppWindowCapture> {
        let layout = self.layout.borrow();
        if !layout
            .ranked
            .iter()
            .take(self.budget.get())
            .any(|&window| window == id)
        {
            return None;
        }
        let mut region = layout.regions.get(&id)?.clone();
        region.display = target.display;
        for window in &mut region.windows {
            window.owner_pid = target.pid;
        }
        region.excluded_windows = layout
            .windows
            .iter()
            .filter(|window| window.parent_window_id.is_none() && window.window_id != id)
            .map(|window| window.window_id)
            .collect();
        region.excluded_windows.sort_unstable();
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
        format!("app-window-{}-{}-{id}", self.owner, self.id)
    }
}

impl HostSession {
    fn owned_window_apps(&self) -> impl Iterator<Item = Rc<PublishedAppView>> {
        self.published_app_views()
            .into_iter()
            .filter(|app| app.owner == self.collaboration().peer().id() && app.seamless.is_some())
    }

    pub(super) fn has_owned_window_app(&self) -> bool {
        self.owned_window_apps().next().is_some()
    }

    pub(super) fn apply_window_budgets(&self) {
        let apps: Vec<_> = self.owned_window_apps().collect();
        let merged = self.app_views.len().saturating_sub(apps.len());
        let mut remaining = MAX_APP_VIEW_STREAMS - merged;
        let demand: Vec<_> = apps
            .iter()
            .map(|app| {
                app.seamless
                    .as_ref()
                    .expect("window mode")
                    .layout
                    .borrow()
                    .ranked
                    .len()
                    .max(1)
            })
            .collect();
        let mut budgets = vec![0; apps.len()];
        // Give each application a stream before granting additional streams to any of them.
        while remaining > 0 {
            let before = remaining;
            for (budget, &windows) in budgets.iter_mut().zip(&demand) {
                if *budget < windows {
                    *budget += 1;
                    remaining -= 1;
                    if remaining == 0 {
                        break;
                    }
                }
            }
            if before == remaining {
                break;
            }
        }
        for (app, budget) in apps.into_iter().zip(budgets) {
            let seamless = app.seamless.as_ref().expect("window mode");
            seamless.budget.set(budget);
            if !app.paused.get() {
                seamless.update_streams(&app.target);
            }
        }
    }

    pub(in crate::runtime::host) fn app_window_displays(&self) -> Vec<DisplayInfo> {
        let mut displays = Vec::new();
        for app in self.owned_window_apps() {
            let seamless = app.seamless.as_ref().expect("window mode");
            let layout = seamless.layout.borrow();
            for id in layout.ranked.iter().take(seamless.budget.get()) {
                let region = &layout.regions[id];
                let window = layout
                    .windows
                    .iter()
                    .find(|window| window.window_id == *id)
                    .expect("ranked window");
                displays.push(DisplayInfo {
                    id: app.window_native_id(*id),
                    name: window.title.clone(),
                    width: region.pixels.0,
                    height: region.pixels.1,
                    scale_factor: app.snapshot.scale_factor,
                    position_pixels: Point { x: 0, y: 0 },
                    position_points: LogicalPoint { x: 0.0, y: 0.0 },
                    is_primary: false,
                    is_virtual: true,
                });
            }
        }
        displays
    }

    pub(super) fn window_stream_ids_for(&self, app: &PublishedAppView) -> Vec<u64> {
        app.seamless.as_ref().map_or_else(Vec::new, |seamless| {
            seamless
                .layout
                .borrow()
                .ranked
                .iter()
                .filter_map(|&id| self.displays.id(&app.window_native_id(id)))
                .collect()
        })
    }

    pub(super) fn app_window_selections(&self) -> HashMap<u64, Vec<u64>> {
        self.owned_window_apps()
            .map(|app| (app.id, self.window_stream_ids_for(&app)))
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
        let Some((app, window_id)) = self.window_app_for_stream(update.stream_id) else {
            return false;
        };
        if window_id != update.window_id {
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

    pub(super) fn extend_app_window_selection(
        &self,
        previous: &HashMap<u64, Vec<u64>>,
        selected: &mut Vec<u64>,
    ) {
        // Preserve the user's subscriptions, adding new streams for applications
        // that were being viewed or had no streams available yet.
        for app in self.owned_window_apps() {
            let before = previous.get(&app.id).map(Vec::as_slice).unwrap_or_default();
            if before.is_empty() || before.iter().any(|id| selected.contains(id)) {
                selected.extend(
                    self.window_stream_ids_for(&app)
                        .into_iter()
                        .filter(|id| !before.contains(id)),
                );
            }
        }
    }

    pub(super) fn window_app_for_stream(
        &self,
        stream_id: u64,
    ) -> Option<(Rc<PublishedAppView>, u64)> {
        let native_id = &self.displays.get(stream_id)?.id;
        self.owned_window_apps().find_map(|app| {
            let window = app
                .seamless
                .as_ref()?
                .layout
                .borrow()
                .ranked
                .iter()
                .take(MAX_APP_VIEW_STREAMS)
                .copied()
                .find(|&id| *native_id == app.window_native_id(id))?;
            Some((app, window))
        })
    }

    pub(in crate::runtime::host) fn window_for_stream(
        &self,
        stream_id: u64,
    ) -> Option<(Rc<PublishedAppView>, u64)> {
        self.window_app_for_stream(stream_id)
            .filter(|(app, _)| !app.paused.get())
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
                    preferred_format: if LatencyReferences::baseline_requested() {
                        kd_capture::PixelFormat::Bgra
                    } else {
                        kd_capture::PixelFormat::Nv12
                    },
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

    pub(super) fn app_window_metadata(&self, app_id: u64, id: u64) -> Option<Window> {
        let app = self.owned_app_view(app_id)?;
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

    pub(in crate::runtime::host) fn app_window_updates(&self) -> Vec<watch::Receiver<Vec<Window>>> {
        self.owned_window_apps()
            .filter_map(|app| {
                (!app.paused.get()).then(|| {
                    app.seamless
                        .as_ref()
                        .expect("window mode")
                        .updates
                        .borrow()
                        .clone()
                })
            })
            .collect()
    }

    pub(in crate::runtime::host) async fn refresh_app_windows(
        &mut self,
        grants: &[Permission],
        video: &mut MatchWindowVideo<'_>,
    ) -> Result<()> {
        if self.macos_locked() || self.read_macos_screen_lock() == Some(true) {
            return Ok(());
        }
        let previous = self.app_window_selections();
        let mut change = LayoutChange::Unchanged;
        for app in self.owned_window_apps().filter(|app| !app.paused.get()) {
            let seamless = app.seamless.as_ref().expect("window mode");
            let stage = app
                .live_info(&*self.resources.capturer)
                .unwrap_or_else(|_| app.snapshot.clone());
            change = change.max(seamless.refresh(&stage));
        }
        self.observe_window_drag(false);
        self.send_window_drags().await?;
        match change {
            LayoutChange::Unchanged => return Ok(()),
            LayoutChange::PopupMetadata => return self.publish_app_windows(None).await,
            LayoutChange::Capture => {}
        }
        self.apply_window_budgets();
        let prior_selection = video.selection();
        let mut selected = prior_selection.clone();
        let inventory_changed = self.refresh_display_inventory()?;
        self.extend_app_window_selection(&previous, &mut selected);
        selected.retain(|&id| self.displays.get(id).is_some());
        self.prune_app_window_streams(video);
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

    pub(super) fn prune_app_window_streams(&mut self, video: &mut MatchWindowVideo<'_>) {
        video
            .outputs
            .retain(|&id, _| self.displays.get(id).is_some() || id >= 1 << 40);
        self.display_codecs
            .retain(|&id, _| self.displays.get(id).is_some() || id >= 1 << 40);
    }

    pub(super) async fn publish_app_windows(&self, mut selection: Option<Vec<u64>>) -> Result<()> {
        for app in self.owned_window_apps().filter(|app| !app.paused.get()) {
            let Some(display_id) = self.displays.id(&app.snapshot.id) else {
                continue;
            };
            let seamless = app.seamless.as_ref().expect("window mode");
            let (windows, limited) = {
                let layout = seamless.layout.borrow();
                let windows = layout
                    .windows
                    .iter()
                    .map(|window| self.window_metadata(&app, window))
                    .collect();
                (windows, layout.ranked.len() > seamless.budget.get())
            };
            let mut snapshot = wire::AppViewWindows {
                display_id,
                windows,
                icon_png: seamless.icon_png.take(),
                subscription: selection
                    .take()
                    .map(|display_ids| wire::SubscribeDisplays { display_ids }),
                app_view_id: app.scoped_id,
                stream_limit_reached: app.scoped_id != 0 && limited,
            };
            if snapshot.encoded_len() > kd_proto::MAX_MESSAGE_SIZE - 128 {
                snapshot.icon_png.clear();
            }
            self.session
                .control_sender()
                .send(message(Payload::AppViewWindows(snapshot)))
                .await?;
        }
        Ok(())
    }

    pub(super) async fn request_window_operation(
        &mut self,
        id: u64,
        app_id: Option<u64>,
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
                .send_window_result(id, app_id, Status::InvalidRequest, None, false)
                .await;
        };
        let Some(target) = app_id else {
            return self
                .send_window_result(id, None, Status::NotActive, None, false)
                .await;
        };
        let Some(window) = self
            .app_window_metadata(target, operation.window_id)
            .filter(|window| window.parent_window_id.is_none())
        else {
            return self
                .send_window_result(id, app_id, Status::WindowNotFound, None, false)
                .await;
        };
        if operation.action() == Operation::Minimize {
            // Keep the host window mapped so its title and popups remain observable.
            return self
                .send_window_result(id, app_id, Status::Success, Some(window), false)
                .await;
        }
        let mut active = self.app_views.remove(&target).expect("active app view");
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
        app_id: Option<u64>,
        status: Status,
        window: Option<Window>,
        native_drag: bool,
    ) -> Result<()> {
        self.session
            .control_sender()
            .send(message(self.app_view_result_payload(wire::AppViewResult {
                request_id,
                app_view_id: self.app_view_wire_id(app_id.unwrap_or_default()),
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
    ) -> Option<(LogicalPoint, Point, DisplayInfo)> {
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
        Some((point, local, stage))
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

    pub(super) fn record_window_click(
        &self,
        stream_id: u64,
        stage: &DisplayInfo,
        injected_at: Instant,
    ) -> Option<u64> {
        let (app, id) = self.window_for_stream(stream_id)?;
        app.seamless
            .as_ref()
            .expect("window mode")
            .last_click
            .set(Some((id, injected_at)));
        if let Some(owned) = self.app_views.get(&app.id) {
            owned.lease.window_clicked(id, stage, injected_at);
        }
        Some(id)
    }

    pub(super) fn schedule_window_drag_end(&self) {
        for app in self.owned_window_apps() {
            if let Some(drag) = app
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
    }

    pub(in crate::runtime::host) fn window_drag_deadline(&self) -> Option<tokio::time::Instant> {
        self.owned_window_apps()
            .filter_map(|app| app.seamless.as_ref()?.drag.borrow().as_ref()?.finish)
            .min()
    }

    pub(super) fn clear_window_drag(&self, target: u64) {
        if let Some(app) = self.owned_app_view(target)
            && let Some(seamless) = &app.seamless
        {
            seamless.drag.take();
        }
    }

    pub(in crate::runtime::host) fn observe_window_drag(&self, end: bool) {
        for app in self.owned_window_apps() {
            self.observe_app_window_drag(&app, end);
        }
    }

    fn observe_app_window_drag(&self, app: &PublishedAppView, end: bool) {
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
            app_view_id: app.scoped_id,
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
        for app in self.owned_window_apps() {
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
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use kd_testkit::pattern::PatternCapturer;

    #[test]
    fn a_popup_inside_the_root_crop_only_changes_window_metadata() {
        let stage = PatternCapturer::default().displays().unwrap().remove(0);
        let mut layout = Layout::default();
        let mut root = Window {
            window_id: 51,
            x_points: 20.0,
            y_points: 20.0,
            width_points: 120.0,
            height_points: 90.0,
            ..Default::default()
        };
        let mut popup = Window {
            window_id: 52,
            kind: Kind::Popup as i32,
            parent_window_id: Some(root.window_id),
            x_points: 50.0,
            y_points: 40.0,
            width_points: 60.0,
            height_points: 40.0,
            ..Default::default()
        };
        layout.refresh(vec![root.clone()], &stage);
        let initial = layout.regions[&root.window_id].clone();
        root.z_order = 1;
        assert_eq!(
            layout.refresh(vec![root.clone(), popup.clone()], &stage),
            LayoutChange::PopupMetadata
        );
        assert_eq!(layout.regions[&root.window_id], initial);
        assert_eq!(layout.windows[1].parent_window_id, Some(root.window_id));

        popup.x_points = 100.0;
        assert_eq!(
            layout.refresh(vec![root, popup], &stage),
            LayoutChange::Capture
        );
        assert_eq!(layout.regions[&51].pixels, (140, 90));
        assert_eq!(
            layout.regions[&51]
                .windows
                .iter()
                .map(|w| w.id)
                .collect::<Vec<_>>(),
            [51, 52]
        );
    }

    #[test]
    fn confirmed_root_keeps_its_capture_when_the_stage_geometry_cannot_crop_it() {
        let mut stage = PatternCapturer::default().displays().unwrap().remove(0);
        let root = Window {
            window_id: 51,
            x_points: 100.0,
            width_points: 120.0,
            height_points: 90.0,
            ..Default::default()
        };
        let mut layout = Layout::default();
        assert_eq!(
            layout.refresh(vec![root.clone()], &stage),
            LayoutChange::Capture
        );
        let region = layout.regions[&root.window_id].clone();

        stage.width = 80;
        assert_eq!(layout.refresh(vec![root], &stage), LayoutChange::Unchanged);
        assert_eq!(layout.regions[&51], region);

        assert_eq!(layout.refresh(Vec::new(), &stage), LayoutChange::Capture);
        assert!(layout.regions.is_empty());
    }
}
