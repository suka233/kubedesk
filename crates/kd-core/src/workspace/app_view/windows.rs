//! Combines AX top-level window identities and titles with Quartz's live stacking order.

use std::collections::{HashMap, HashSet};

use super::*;
use crate::workspace::match_window::overlaps;
use kd_a11y::workspace::AppWindow;
use kd_capture::DisplayInfo;
use wire::{AppViewWindow as WindowInfo, AppViewWindowKind as Kind};

mod popup;
pub(super) use popup::WindowUpdates;

const MIN_WINDOW_WIDTH: f64 = 120.0;
const MIN_WINDOW_HEIGHT: f64 = 60.0;

#[derive(Default)]
pub(super) struct WindowClassification {
    small_auxiliary: HashSet<u64>,
    ignored: HashSet<u64>,
    confirmed_roots: HashMap<u64, ConfirmedRoot>,
    offscreen: HashSet<u64>,
    pub(super) accessibility: native::AppWindowScan,
    pub(super) placement_failed: bool,
}

#[derive(Default)]
struct ConfirmedRoot {
    stage: LogicalRect,
    kind: Kind,
    title: String,
    focused: bool,
    title_bar: Option<LogicalRect>,
    window_buttons: Option<LogicalRect>,
}

impl WindowClassification {
    pub(super) fn live_windows(
        &mut self,
        updates: Option<&WindowUpdates>,
        visible: &[DesktopWindow],
        pid: u32,
        recheck_offscreen: bool,
        all_windows: impl FnOnce() -> Outcome<Vec<DesktopWindow>>,
    ) -> Outcome<HashSet<u64>> {
        let mut live = window_ids(visible, pid);
        self.offscreen.retain(|id| !live.contains(id));
        let missing =
            |id| !live.contains(&id) && (recheck_offscreen || !self.offscreen.contains(&id));
        // Release the inventory read lock before making a WindowServer call.
        let must_verify = updates.is_some_and(|updates| {
            updates
                .windows
                .borrow()
                .iter()
                .any(|window| missing(window.window_id))
        }) || self.small_auxiliary.iter().copied().any(missing);
        if must_verify {
            // A window can be minimized or on another Space when it leaves the visible list.
            self.offscreen = window_ids(&all_windows()?, pid)
                .difference(&live)
                .copied()
                .collect();
        }
        live.extend(self.offscreen.iter().copied());
        self.small_auxiliary.retain(|id| live.contains(id));
        Ok(live)
    }

    pub(super) fn publish(
        &mut self,
        updates: &WindowUpdates,
        live: &HashSet<u64>,
        pid: u32,
        (started, observed_at): (Instant, Instant),
        observe: impl FnOnce(&mut Self) -> Outcome<Vec<WindowInfo>>,
    ) -> Outcome<()> {
        self.confirmed_roots.retain(|id, _| {
            let present = live.contains(id);
            if !present {
                tracing::debug!(window_id = id, pid, "confirmed app view window left Quartz");
            }
            present
        });
        let observed = if self.placement_failed {
            Ok(None)
        } else {
            observe(self).map(Some)
        };
        if let Ok(Some(mut next)) = observed {
            updates.update(started, observed_at, None, |current| {
                // A confirmed root stays addressable while its owner and window still exist.
                for root in current.iter().filter(|w| w.parent_window_id.is_none()) {
                    if live.contains(&root.window_id)
                        && !next.iter().any(|window| window.window_id == root.window_id)
                    {
                        next.push(root.clone());
                    }
                }
                if *current == next {
                    return false;
                }
                *current = next;
                true
            });
            return Ok(());
        }
        // Keep the last confirmed geometry through placement or enumeration failures.
        updates.update(started, observed_at, None, |current| {
            let before = current.len();
            current.retain(|window| {
                live.contains(&window.window_id)
                    && window.parent_window_id.is_none_or(|id| live.contains(&id))
            });
            current.len() != before
        });
        observed.map(|_| ())
    }

    pub(super) fn top_level(
        &mut self,
        owner: Process,
        seamless: bool,
        quartz: &[DesktopWindow],
    ) -> Outcome<Vec<AppWindow>> {
        self.read_top_level(owner, seamless, quartz, false, None)
    }

    pub(super) fn selectable(
        &mut self,
        owner: Process,
        quartz: &[DesktopWindow],
        retry_until: Option<Instant>,
    ) -> Outcome<Vec<AppWindow>> {
        self.read_top_level(owner, true, quartz, true, retry_until)
    }

    pub(super) fn selectable_from_snapshot(
        &mut self,
        owner: Process,
        ax: Vec<AppWindow>,
        quartz: &[DesktopWindow],
    ) -> Vec<AppWindow> {
        self.candidates(owner, ax, quartz, true, true)
    }

    fn read_top_level(
        &mut self,
        owner: Process,
        seamless: bool,
        quartz: &[DesktopWindow],
        include_minimized: bool,
        retry_until: Option<Instant>,
    ) -> Outcome<Vec<AppWindow>> {
        let ax = if seamless {
            let sizes: HashMap<_, _> = quartz
                .iter()
                .filter(|window| window.owner.pid == owner.pid && visible(window))
                .map(|window| (window.id, window.size))
                .collect();
            retry_ax(retry_until, || {
                self.accessibility
                    .read(owner, |id| sizes.get(&id.0).copied())
            })
        } else {
            retry_ax(retry_until, || native::app_windows(owner, false))
        }
        .map_err(window_error)?;
        Ok(self.candidates(owner, ax, quartz, seamless, include_minimized))
    }

    fn candidates(
        &mut self,
        owner: Process,
        ax: Vec<AppWindow>,
        quartz: &[DesktopWindow],
        seamless: bool,
        include_minimized: bool,
    ) -> Vec<AppWindow> {
        let mut candidates = placement_candidates(owner, ax, quartz, self, include_minimized);
        if seamless {
            candidates.sort_by_key(|item| {
                (
                    item.minimized,
                    !item.focused,
                    quartz
                        .iter()
                        .position(|window| window.id == item.window.id.0),
                )
            });
        }
        if !seamless {
            log_ignored(
                &mut self.ignored,
                quartz.iter().filter(|window| {
                    window.owner.pid == owner.pid
                        && !candidates.iter().any(|item| item.window.id.0 == window.id)
                }),
            );
        }
        candidates
    }
}

fn window_ids(windows: &[DesktopWindow], pid: u32) -> HashSet<u64> {
    windows
        .iter()
        .filter(|window| window.owner.pid == pid)
        .map(|window| window.id)
        .collect()
}

pub(super) fn supported() -> bool {
    native::app_window_identity_supported()
}

pub(super) fn top_level(
    owner: Process,
    seamless: bool,
    classification: &mut WindowClassification,
    retry_until: Option<Instant>,
) -> Outcome<Vec<AppWindow>> {
    let quartz = kd_capture::macos_desktop_windows().map_err(display_error)?;
    classification.live_windows(None, &quartz, owner.pid, true, all_windows)?;
    classification.read_top_level(owner, seamless, &quartz, false, retry_until)
}

pub(super) fn all_windows() -> Outcome<Vec<DesktopWindow>> {
    kd_capture::macos_all_desktop_windows().map_err(display_error)
}

pub(super) fn selectable(
    owner: Process,
    classification: &mut WindowClassification,
) -> Outcome<Vec<AppWindow>> {
    classification.selectable(
        owner,
        &kd_capture::macos_desktop_windows().map_err(display_error)?,
        None,
    )
}

fn placement_candidates(
    owner: Process,
    mut ax: Vec<AppWindow>,
    quartz: &[DesktopWindow],
    classification: &mut WindowClassification,
    include_minimized: bool,
) -> Vec<AppWindow> {
    let windows = quartz.iter().filter(|window| window.owner.pid == owner.pid);
    let auxiliary = &mut classification.small_auxiliary;
    let mut eligible = HashSet::new();
    for window in windows.filter(|window| window.layer == 0 && visible(window)) {
        let (width, height) = window.size;
        if classification.confirmed_roots.contains_key(&window.id)
            || (width >= MIN_WINDOW_WIDTH && height >= MIN_WINDOW_HEIGHT)
        {
            auxiliary.remove(&window.id);
        } else if !ax.iter().any(|item| {
            item.window.id.0 == window.id && item.window.owner == owner && item.has_close_button
        }) && auxiliary.insert(window.id)
        {
            tracing::debug!(
                window_id = window.id,
                pid = owner.pid,
                width,
                height,
                "classified small app view window as auxiliary"
            );
        }
        if !auxiliary.contains(&window.id) {
            eligible.insert(window.id);
        }
    }
    if tracing::enabled!(tracing::Level::DEBUG) {
        for &window_id in classification.confirmed_roots.keys() {
            let ax_reported = ax
                .iter()
                .any(|item| item.window.id.0 == window_id && item.window.owner == owner);
            let quartz_eligible = eligible.contains(&window_id);
            if !ax_reported || !quartz_eligible {
                tracing::debug!(
                    window_id,
                    pid = owner.pid,
                    ax_reported,
                    quartz_eligible,
                    "confirmed app view window missing from placement candidates"
                );
            }
        }
    }
    ax.retain(|item| {
        item.window.owner == owner
            && (eligible.contains(&item.window.id.0) || include_minimized && item.minimized)
    });
    ax
}

fn visible(window: &DesktopWindow) -> bool {
    window.visible && window.size.0 > 0.0 && window.size.1 > 0.0
}

fn log_ignored<'a>(ignored: &mut HashSet<u64>, windows: impl Iterator<Item = &'a DesktopWindow>) {
    let mut current = HashSet::new();
    for window in windows {
        if current.insert(window.id) && !ignored.contains(&window.id) {
            tracing::debug!(
                window_id = window.id,
                pid = window.owner.pid,
                layer = window.layer,
                "ignoring app view auxiliary window"
            );
        }
    }
    *ignored = current;
}

pub(super) fn frame(window: &DesktopWindow) -> LogicalRect {
    LogicalRect {
        x: window.origin.x,
        y: window.origin.y,
        width: window.size.0,
        height: window.size.1,
    }
}

pub(super) fn frame_fits(window: LogicalRect, stage: LogicalRect) -> bool {
    window.width > 0.0
        && window.height > 0.0
        && window.x >= stage.x
        && window.y >= stage.y
        && window.x + window.width <= stage.x + stage.width
        && window.y + window.height <= stage.y + stage.height
}

pub(super) fn inventory(
    ax: &[AppWindow],
    quartz: &[DesktopWindow],
    stage: &DisplayInfo,
    pid: u32,
    foreground: bool,
    placed: impl Fn(Window) -> bool,
    classification: &mut WindowClassification,
) -> Vec<WindowInfo> {
    let (x, y) = (stage.position_points.x, stage.position_points.y);
    let scale = stage.scale_factor;
    let stage_bounds = LogicalRect {
        x,
        y,
        width: f64::from(stage.width) / scale,
        height: f64::from(stage.height) / scale,
    };
    let surfaces = quartz
        .iter()
        .filter(|window| visible(window))
        .enumerate()
        .filter(|(_, window)| window.owner.pid == pid);
    let ax_has_focus = ax.iter().any(|item| item.focused);
    let mut roots = Vec::new();
    for (z, window) in surfaces.clone() {
        if window.layer != 0 {
            continue;
        }
        let bounds = frame(window);
        let window_stage = if frame_fits(bounds, stage_bounds) {
            stage_bounds
        } else if let Some(previous) = classification
            .confirmed_roots
            .get(&window.id)
            .map(|root| root.stage)
            && (previous.x, previous.y) != (stage_bounds.x, stage_bounds.y)
            && frame_fits(bounds, previous)
        {
            // The remaining display can move before Quartz updates its window frames.
            previous
        } else {
            continue;
        };
        let root = if let Some(item) = ax.iter().find(|item| item.window.id.0 == window.id) {
            if !placed(item.window) {
                continue;
            }
            let root = classification.confirmed_roots.entry(window.id).or_default();
            root.kind = if item.dialog {
                Kind::Dialog
            } else {
                Kind::Normal
            };
            let title = if item.title.is_empty() {
                &window.title
            } else {
                &item.title
            };
            root.title.clone_from(title);
            root.focused = item.focused;
            root.title_bar = item.title_bar;
            root.window_buttons = item.window_buttons;
            root
        } else if let Some(root) = classification.confirmed_roots.get_mut(&window.id)
            && !ax.iter().any(|item| item.sheets.contains(&window.id))
        {
            root.focused &= !ax_has_focus;
            root
        } else {
            continue;
        };
        root.stage = window_stage;
        let mut info = window_info(
            (z, window),
            root.kind,
            None,
            &root.title,
            foreground && root.focused,
            window_stage,
            scale,
        );
        info.title_bar = root.title_bar.map(window_rect);
        info.window_buttons = root.window_buttons.map(window_rect);
        roots.push((window, info, window_stage));
    }
    let mut popups = Vec::new();
    let mut auxiliary = Vec::new();
    for (z, window) in surfaces {
        if classification.confirmed_roots.contains_key(&window.id)
            || (window.layer == 0 && ax.iter().any(|item| item.window.id.0 == window.id))
        {
            continue;
        }
        let bounds = frame(window);
        let sheet_owner = ax.iter().find(|item| item.sheets.contains(&window.id));
        let mut in_stage = roots
            .iter()
            .filter(|(_, _, stage)| overlaps(bounds, *stage));
        let parent = if let Some(owner) = sheet_owner {
            in_stage.find(|(_, item, _)| item.window_id == owner.window.id.0)
        } else if window.layer != 0 || classification.small_auxiliary.contains(&window.id) {
            let mut overlapping = in_stage.filter(|(root, _, _)| overlaps(frame(root), bounds));
            overlapping
                .clone()
                .find(|(root, _, _)| root.contains(window.origin))
                .or_else(|| overlapping.clone().find(|(_, item, _)| item.active))
                .or_else(|| overlapping.next())
        } else {
            None
        };
        if let Some((_, parent, stage)) = parent {
            let kind = if sheet_owner.is_some() {
                Kind::Sheet
            } else {
                Kind::Popup
            };
            popups.push(window_info(
                (z, window),
                kind,
                Some(parent.window_id),
                &window.title,
                false,
                *stage,
                scale,
            ));
        } else {
            auxiliary.push(window);
        }
    }
    log_ignored(&mut classification.ignored, auxiliary.into_iter());
    roots
        .into_iter()
        .map(|(_, item, _)| item)
        .chain(popups)
        .collect()
}

fn window_info(
    (z, window): (usize, &DesktopWindow),
    kind: Kind,
    parent: Option<u64>,
    title: &str,
    active: bool,
    stage: LogicalRect,
    scale: f64,
) -> WindowInfo {
    let mut title_end = title.len().min(1024);
    while !title.is_char_boundary(title_end) {
        title_end -= 1;
    }
    WindowInfo {
        window_id: window.id,
        kind: kind as i32,
        parent_window_id: parent,
        title: title[..title_end].into(),
        width_px: (window.size.0 * scale).round() as u32,
        height_px: (window.size.1 * scale).round() as u32,
        width_points: window.size.0,
        height_points: window.size.1,
        x_points: window.origin.x - stage.x,
        y_points: window.origin.y - stage.y,
        z_order: z as u32,
        active,
        corner_radius_points: 0.0,
        ..Default::default()
    }
}

fn window_rect(rect: LogicalRect) -> wire::AppViewWindowRect {
    wire::AppViewWindowRect {
        x: rect.x,
        y: rect.y,
        width: rect.width,
        height: rect.height,
    }
}

#[cfg(test)]
mod stream_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use kd_capture::Point;

    pub(super) const OWNER: Process = Process {
        pid: 50,
        started: 4,
    };

    pub(super) fn surface(id: u64, pid: u32, layer: i32, x: f64) -> DesktopWindow {
        DesktopWindow {
            id,
            title: format!("Window {id}"),
            owner: DesktopApplication {
                pid,
                name: "Editor".into(),
            },
            layer,
            visible: true,
            origin: LogicalPoint { x, y: 30.0 },
            size: (120.0, 90.0),
        }
    }

    pub(super) fn ax_window(id: u64, dialog: bool, focused: bool, sheets: Vec<u64>) -> AppWindow {
        AppWindow {
            window: Window {
                id: WindowId(id),
                owner: OWNER,
            },
            title: format!("Window {id}"),
            dialog,
            focused,
            minimized: false,
            has_close_button: false,
            title_bar: None,
            window_buttons: None,
            sheets,
        }
    }

    pub(super) fn stage() -> DisplayInfo {
        DisplayInfo {
            id: "stage".into(),
            name: "Remote App".into(),
            width: 1280,
            height: 800,
            scale_factor: 2.0,
            position_pixels: Point { x: 1600, y: 0 },
            position_points: LogicalPoint { x: 800.0, y: 0.0 },
            is_primary: false,
            is_virtual: true,
        }
    }

    #[test]
    fn places_only_ax_roots_and_composites_overlapping_popups_and_sheets() {
        let stage = stage();
        let ax = vec![
            ax_window(3, false, false, vec![1]),
            ax_window(4, true, true, Vec::new()),
            ax_window(5, false, false, Vec::new()),
            ax_window(7, false, false, Vec::new()),
            ax_window(8, false, false, Vec::new()),
            ax_window(9, true, false, Vec::new()),
        ];
        let mut auxiliary = surface(8, 50, 0, 805.0);
        auxiliary.size = (66.0, 20.0);
        let mut isolated = surface(12, 50, 0, 1200.0);
        isolated.size = auxiliary.size;
        let quartz = [
            surface(1, 50, 0, 996.0),
            surface(2, 50, 8, 805.0),
            surface(3, 50, 0, 960.0),
            surface(4, 50, 0, 800.0),
            surface(5, 52, 10, 800.0),
            surface(6, 50, 10, 300.0),
            surface(7, 50, 0, 1380.0),
            auxiliary,
            surface(9, 50, 8, 940.0),
            surface(10, 50, 8, 1200.0),
            surface(11, 50, -1, 970.0),
            isolated,
        ];
        let mut classification = WindowClassification::default();
        let placed = placement_candidates(OWNER, ax, &quartz, &mut classification, false);
        let placement_ids: Vec<_> = placed.iter().map(|item| item.window.id.0).collect();
        assert_eq!(placement_ids, [3, 4, 7]);
        let inventory = inventory(
            &placed,
            &quartz,
            &stage,
            50,
            true,
            |_| true,
            &mut classification,
        );
        assert_eq!(inventory.len(), 7);
        assert_eq!(classification.ignored, HashSet::from([6, 10, 12]));
        let find = |id| {
            inventory
                .iter()
                .find(|window| window.window_id == id)
                .unwrap()
        };
        assert_eq!(find(1).parent_window_id, Some(3));
        assert_eq!(find(1).kind(), Kind::Sheet);
        assert_eq!(find(2).parent_window_id, Some(4));
        assert_eq!(find(2).kind(), Kind::Popup);
        assert_eq!(find(8).parent_window_id, Some(4));
        assert_eq!(find(8).kind(), Kind::Popup);
        // The elevated AX dialog overlaps window 3 with its edge, despite starting outside it.
        assert_eq!(find(9).parent_window_id, Some(3));
        assert_eq!(find(9).kind(), Kind::Popup);
        assert_eq!(find(11).parent_window_id, Some(3));
        assert_eq!(find(3).x_points, 160.0);
        assert_eq!(find(3).width_px, 240);
        assert!(find(4).active);
        assert_eq!(find(4).kind(), Kind::Dialog);
    }

    #[test]
    fn closing_one_app_preserves_a_window_during_the_stage_move() {
        let mut stage = DisplayInfo {
            id: "stage".into(),
            name: "Remote App".into(),
            width: 640,
            height: 480,
            scale_factor: 1.0,
            position_pixels: Point { x: 1280, y: 0 },
            position_points: LogicalPoint { x: 1280.0, y: 0.0 },
            is_primary: false,
            is_virtual: true,
        };
        let ax = [ax_window(3, false, true, Vec::new())];
        let mut quartz = [
            surface(3, OWNER.pid, 0, 1290.0),
            surface(4, OWNER.pid, 8, 1300.0),
        ];
        let mut classification = WindowClassification::default();
        let updates = WindowUpdates::default();
        let observed = updates.windows.subscribe();
        let mut scan = |quartz: &[DesktopWindow], stage: &DisplayInfo| {
            classification
                .publish(
                    &updates,
                    &window_ids(quartz, OWNER.pid),
                    OWNER.pid,
                    (Instant::now(), Instant::now()),
                    |classification| {
                        Ok(inventory(
                            &ax,
                            quartz,
                            stage,
                            OWNER.pid,
                            true,
                            |_| true,
                            classification,
                        ))
                    },
                )
                .unwrap();
            observed.borrow().clone()
        };
        let before = scan(&quartz, &stage);
        assert_eq!(before.len(), 2);
        assert_eq!(before[0].x_points, 10.0);

        stage.position_points.x = 640.0;
        stage.position_pixels.x = 640;
        assert_eq!(scan(&quartz, &stage), before);
        assert_eq!(scan(&quartz, &stage), before);

        quartz[0].origin.x = 650.0;
        quartz[1].origin.x = 660.0;
        assert_eq!(scan(&quartz, &stage), before);

        stage.position_points.x = 0.0;
        stage.position_pixels.x = 0;
        assert_eq!(scan(&quartz, &stage), before);
        assert!(scan(&quartz[1..], &stage).is_empty());
        assert!(scan(&quartz, &stage).is_empty());
    }

    #[test]
    fn closing_one_app_preserves_the_other_window_through_failed_placement() {
        let mut stage = stage();
        let ax = [
            ax_window(3, false, true, Vec::new()),
            ax_window(4, false, false, Vec::new()),
        ];
        let mut quartz = [
            surface(3, OWNER.pid, 0, 810.0),
            surface(4, OWNER.pid, 0, 960.0),
        ];
        let mut classification = WindowClassification::default();
        let updates = WindowUpdates::default();
        let observed = updates.windows.subscribe();
        let mut scan =
            |quartz: &[DesktopWindow], stage: &DisplayInfo, placement: Option<Outcome<()>>| {
                if let Some(result) = placement {
                    classification.placement_failed = result.is_err();
                }
                classification
                    .publish(
                        &updates,
                        &window_ids(quartz, OWNER.pid),
                        OWNER.pid,
                        (Instant::now(), Instant::now()),
                        |classification| {
                            Ok(inventory(
                                &ax,
                                quartz,
                                stage,
                                OWNER.pid,
                                true,
                                |_| true,
                                classification,
                            ))
                        },
                    )
                    .unwrap();
                observed.borrow().clone()
            };
        let before = scan(&quartz, &stage, Some(Ok(())));
        assert_eq!(before.len(), 2);

        stage.position_points.x = 160.0;
        quartz[0].origin.x = 790.0;
        assert_eq!(scan(&quartz, &stage, Some(Err(Code::MoveFailed))), before);

        quartz[0].origin.x = 180.0;
        // Quartz-only polls keep the confirmed frame until the placement retry succeeds.
        // A second window that actually closed is still removed.
        assert_eq!(scan(&quartz[..1], &stage, None), before[..1]);
        let recovered = scan(&quartz[..1], &stage, Some(Ok(())));
        assert_eq!(recovered[0].window_id, 3);
        assert_eq!(recovered[0].x_points, 20.0);
        assert!(scan(&[], &stage, Some(Ok(()))).is_empty());
    }

    #[test]
    fn confirmed_root_keeps_its_metadata_during_an_ax_omission() {
        for size in [(440.0, 260.0), (66.0, 20.0)] {
            let mut main = surface(1, OWNER.pid, 0, 810.0);
            main.size = size;
            let quartz = [main, surface(2, OWNER.pid, 0, 930.0)];
            let main = |title: &str| {
                let mut item = ax_window(1, true, true, Vec::new());
                item.title = title.into();
                item.has_close_button = true;
                item
            };
            let other = || ax_window(2, false, false, Vec::new());
            let stage = stage();
            let mut classification = WindowClassification::default();
            let mut scan = |ax, stage: &DisplayInfo| {
                let ax = placement_candidates(OWNER, ax, &quartz, &mut classification, false);
                inventory(
                    &ax,
                    &quartz,
                    stage,
                    OWNER.pid,
                    true,
                    |_| true,
                    &mut classification,
                )
            };

            let before = scan(vec![main("Document"), other()], &stage);
            assert_eq!(before.len(), 2);
            assert_eq!(before[0].window_id, 1);
            assert_eq!(before[0].title, "Document");
            assert_eq!(before[0].kind(), Kind::Dialog);
            assert_eq!(before[0].x_points, 10.0);
            assert_eq!(scan(vec![other()], &stage), before);

            let mut moved_stage = stage.clone();
            moved_stage.position_points.x = 0.0;
            assert_eq!(scan(vec![other()], &moved_stage), before);

            let after = scan(vec![main("Renamed"), other()], &stage);
            assert_eq!(after[0].title, "Renamed");
        }
    }

    #[test]
    fn confirmed_root_stays_published_while_quartz_reports_the_same_owner() {
        let stage = stage();
        let ax = [ax_window(1, false, false, Vec::new())];
        let root = [surface(1, OWNER.pid, 0, 810.0)];
        let mut hidden = surface(1, OWNER.pid, 0, 810.0);
        hidden.visible = false;
        let mut classification = WindowClassification::default();
        let updates = WindowUpdates::default();
        let observed = updates.windows.subscribe();
        let mut scan = |ax: &[AppWindow], quartz: &[DesktopWindow]| {
            classification
                .publish(
                    &updates,
                    &window_ids(quartz, OWNER.pid),
                    OWNER.pid,
                    (Instant::now(), Instant::now()),
                    |classification| {
                        Ok(inventory(
                            ax,
                            quartz,
                            &stage,
                            OWNER.pid,
                            true,
                            |_| true,
                            classification,
                        ))
                    },
                )
                .unwrap();
            observed.borrow().clone()
        };
        let before = scan(&ax, &root);
        assert_eq!(before.len(), 1);
        for quartz in [
            &[hidden],
            &[surface(1, OWNER.pid, 8, 810.0)],
            &[surface(1, OWNER.pid, 0, 1400.0)],
        ] {
            assert_eq!(scan(&[], quartz), before);
        }
        assert!(scan(&[], &[surface(1, OWNER.pid + 1, 0, 810.0)]).is_empty());
        assert!(scan(&[], &root).is_empty());
    }

    #[test]
    fn visible_scans_verify_a_missing_window_only_on_disappearance_or_recheck() {
        let stage = stage();
        let ax = [ax_window(1, false, true, Vec::new())];
        let root = [surface(1, OWNER.pid, 0, 810.0)];
        let mut hidden = root.clone();
        hidden[0].visible = false;
        let mut classification = WindowClassification::default();
        let updates = WindowUpdates::default();
        let observed = updates.windows.subscribe();
        let mut full_reads = 0;
        let mut scan = |ax: &[AppWindow],
                        visible: &[DesktopWindow],
                        full: Outcome<Vec<DesktopWindow>>,
                        recheck| {
            let before = full_reads;
            let live =
                classification.live_windows(Some(&updates), visible, OWNER.pid, recheck, || {
                    full_reads += 1;
                    full
                });
            let result = live.and_then(|live| {
                classification.publish(
                    &updates,
                    &live,
                    OWNER.pid,
                    (Instant::now(), Instant::now()),
                    |classification| {
                        Ok(inventory(
                            ax,
                            visible,
                            &stage,
                            OWNER.pid,
                            true,
                            |_| true,
                            classification,
                        ))
                    },
                )
            });
            (full_reads - before, result, observed.borrow().clone())
        };
        let (reads, result, initial) = scan(&ax, &root, Err(Code::MoveFailed), true);
        assert_eq!(reads, 0);
        assert_eq!(result, Ok(()));
        assert_eq!(initial.len(), 1);
        for recheck in [false, true] {
            assert_eq!(
                scan(&[], &root, Err(Code::MoveFailed), recheck),
                (0, Ok(()), initial.clone())
            );
        }
        assert_eq!(
            scan(&[], &[], Err(Code::MoveFailed), false),
            (1, Err(Code::MoveFailed), initial.clone())
        );
        assert_eq!(
            scan(&[], &[], Ok(hidden.to_vec()), false),
            (1, Ok(()), initial.clone())
        );
        for _ in 0..15 {
            assert_eq!(
                scan(&[], &[], Err(Code::MoveFailed), false),
                (0, Ok(()), initial.clone())
            );
        }
        let reused = vec![surface(1, OWNER.pid + 1, 0, 810.0)];
        assert_eq!(scan(&[], &[], Ok(reused), true), (1, Ok(()), Vec::new()));
        assert_eq!(
            scan(&[], &root, Err(Code::MoveFailed), false),
            (0, Ok(()), Vec::new())
        );
    }

    #[test]
    fn unconfirmed_layer_zero_window_without_ax_is_ignored() {
        let mut classification = WindowClassification::default();
        let quartz = [surface(1, OWNER.pid, 0, 810.0)];
        assert!(
            inventory(
                &[],
                &quartz,
                &stage(),
                OWNER.pid,
                true,
                |_| true,
                &mut classification
            )
            .is_empty()
        );
        assert_eq!(classification.ignored, HashSet::from([1]));
    }

    #[test]
    fn small_auxiliary_windows_stay_auxiliary_until_they_grow_or_close() {
        let mut classification = WindowClassification::default();
        let mut quartz = [surface(1, OWNER.pid, 0, 0.0)];
        quartz[0].size = (66.0, 20.0);
        assert!(
            placement_candidates(OWNER, Vec::new(), &quartz, &mut classification, false).is_empty()
        );

        let mut scan = |quartz: &[DesktopWindow], has_close_button| {
            let visible: Vec<_> = quartz
                .iter()
                .filter(|window| window.visible)
                .cloned()
                .collect();
            classification
                .live_windows(None, &visible, OWNER.pid, true, || Ok(quartz.to_vec()))
                .unwrap();
            let mut window = ax_window(1, false, false, Vec::new());
            window.has_close_button = has_close_button;
            placement_candidates(OWNER, vec![window], &visible, &mut classification, false)
        };
        assert!(scan(&quartz, false).is_empty());
        quartz[0].visible = false;
        assert!(scan(&quartz, true).is_empty());
        quartz[0].visible = true;
        quartz[0].size = (120.0, 20.0);
        assert!(scan(&quartz, true).is_empty());
        quartz[0].size = (66.0, 60.0);
        assert!(scan(&quartz, true).is_empty());
        quartz[0].size = (120.0, 60.0);
        assert_eq!(scan(&quartz, false).len(), 1);

        quartz[0].size = (66.0, 20.0);
        assert!(scan(&quartz, false).is_empty());
        assert!(scan(&[], true).is_empty());
        assert_eq!(scan(&quartz, true).len(), 1);
    }

    #[test]
    fn placement_ignores_invisible_windows_and_preserves_large_borderless_windows() {
        let mut quartz = [
            surface(1, OWNER.pid, 0, 0.0),
            surface(2, OWNER.pid, 0, 0.0),
            surface(3, OWNER.pid, 0, 0.0),
            surface(4, OWNER.pid, 0, 0.0),
        ];
        quartz[0].size = (440.0, 260.0);
        quartz[1].size = (66.0, 20.0);
        quartz[2].visible = false;
        quartz[3].size = (0.0, 0.0);
        let mut ax: Vec<_> = (1..=4)
            .map(|id| ax_window(id, false, false, Vec::new()))
            .collect();
        ax[0].title = "Custom title bar".into();
        for item in &mut ax[1..] {
            item.has_close_button = true;
        }
        let mut classification = WindowClassification::default();
        let placed = placement_candidates(OWNER, ax, &quartz, &mut classification, false);
        let ids: Vec<_> = placed.iter().map(|item| item.window.id.0).collect();
        assert_eq!(ids, [1, 2]);
    }
}
