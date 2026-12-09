//! Combines AX top-level window identities and titles with Quartz's live stacking order.

use super::*;
use kd_a11y::workspace::AppWindow;
use kd_capture::DisplayInfo;
use wire::{AppViewWindow as WindowInfo, AppViewWindowKind as Kind};

pub(super) fn supported() -> bool {
    native::app_window_identity_supported()
}

pub(super) fn top_level(owner: Process, dialogs: bool) -> kd_a11y::Result<Vec<Window>> {
    Ok(native::app_windows(owner, dialogs)?
        .into_iter()
        .map(|item| item.window)
        .collect())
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
) -> Vec<WindowInfo> {
    let (x, y) = (stage.position_points.x, stage.position_points.y);
    let scale = stage.scale_factor;
    let stage_bounds = LogicalRect {
        x,
        y,
        width: f64::from(stage.width) / scale,
        height: f64::from(stage.height) / scale,
    };
    let surfaces: Vec<_> = quartz
        .iter()
        .enumerate()
        .filter(|(_, window)| {
            window.owner.pid == pid
                && window.origin.x < x + stage_bounds.width
                && window.origin.y < y + stage_bounds.height
                && window.origin.x + window.size.0 > x
                && window.origin.y + window.size.1 > y
        })
        .collect();
    let metadata = |z: usize, window: &DesktopWindow, kind: Kind, parent, title: &str, active| {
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
            x_points: window.origin.x - x,
            y_points: window.origin.y - y,
            z_order: z as u32,
            active,
            corner_radius_points: 0.0,
            ..Default::default()
        }
    };
    let mut roots = Vec::new();
    for &(z, window) in &surfaces {
        if frame_fits(frame(window), stage_bounds)
            && let Some(item) = ax
                .iter()
                .find(|item| item.window.id.0 == window.id && placed(item.window))
            && !ax.iter().any(|owner| owner.sheets.contains(&window.id))
        {
            let kind = if item.dialog {
                Kind::Dialog
            } else {
                Kind::Normal
            };
            let title = if item.title.is_empty() {
                &window.title
            } else {
                &item.title
            };
            roots.push((
                window,
                metadata(z, window, kind, None, title, foreground && item.focused),
            ));
        }
    }
    let focused = roots.iter().find(|(_, item)| item.active).or(roots.first());
    let mut popups = Vec::new();
    for (z, window) in surfaces {
        let sheet_owner = ax.iter().find(|item| item.sheets.contains(&window.id));
        if sheet_owner.is_none()
            && (window.layer <= 0 || ax.iter().any(|item| item.window.id.0 == window.id))
        {
            continue;
        }
        let parent = if let Some(owner) = sheet_owner {
            roots
                .iter()
                .find(|(_, item)| item.window_id == owner.window.id.0)
        } else {
            roots
                .iter()
                .find(|(root, _)| root.contains(window.origin))
                .or(focused)
        };
        if let Some((_, parent)) = parent {
            let kind = if sheet_owner.is_some() {
                Kind::Sheet
            } else {
                Kind::Popup
            };
            popups.push(metadata(
                z,
                window,
                kind,
                Some(parent.window_id),
                &window.title,
                false,
            ));
        }
    }
    roots
        .into_iter()
        .map(|(_, item)| item)
        .chain(popups)
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use kd_capture::Point;

    #[test]
    fn attaches_only_stage_popups_and_keeps_an_ax_sheet_with_its_owner() {
        let stage = DisplayInfo {
            id: "stage".into(),
            name: "Remote App".into(),
            width: 1280,
            height: 800,
            scale_factor: 2.0,
            position_pixels: Point { x: 1600, y: 0 },
            position_points: LogicalPoint { x: 800.0, y: 0.0 },
            is_primary: false,
            is_virtual: true,
        };
        let surface = |id, pid, layer, x| DesktopWindow {
            id,
            title: format!("Window {id}"),
            owner: DesktopApplication {
                pid,
                name: "Editor".into(),
            },
            layer,
            origin: LogicalPoint { x, y: 30.0 },
            size: (120.0, 90.0),
        };
        let ax_window = |id, dialog, focused, sheets| AppWindow {
            window: Window {
                id: WindowId(id),
                owner: Process {
                    pid: 50,
                    started: 4,
                },
            },
            title: format!("Window {id}"),
            dialog,
            focused,
            sheets,
        };
        let ax = [
            ax_window(3, false, false, vec![1]),
            ax_window(4, true, true, Vec::new()),
            ax_window(7, false, false, Vec::new()),
        ];
        let quartz = [
            surface(1, 50, 0, 996.0),
            surface(2, 50, 8, 805.0),
            surface(3, 50, 0, 960.0),
            surface(4, 50, 0, 800.0),
            surface(5, 52, 10, 800.0),
            surface(6, 50, 10, 300.0),
            surface(7, 50, 0, 1380.0),
        ];
        let inventory = inventory(&ax, &quartz, &stage, 50, true, |_| true);
        assert_eq!(inventory.len(), 4);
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
        assert_eq!(find(3).x_points, 160.0);
        assert_eq!(find(3).width_px, 240);
        assert!(find(4).active);
        assert_eq!(find(4).kind(), Kind::Dialog);
    }
}
