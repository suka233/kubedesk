use super::*;

const GAP: i32 = 4;

pub(super) struct Placement {
    limit: (u32, u32),
    plan: Vec<(u64, Rect)>,
}

impl Placement {
    pub(super) fn new(limit: (u32, u32)) -> Self {
        Self {
            limit,
            plan: Vec::new(),
        }
    }

    pub(super) fn limit_mode(&self, size: &mut MatchWindowSize) {
        (size.max_width, size.max_height) = self.limit;
        size.width = size.width.min(size.max_width);
        size.height = size.height.min(size.max_height);
    }

    pub(super) fn invalidate(&mut self) {
        self.plan.clear();
    }

    pub(super) fn arrange(
        &mut self,
        display: &mut VirtualDisplay,
        info: &DisplayInfo,
        owner: Process,
        windows: &[wire::AppViewWindow],
        growth: &mut StageGrowth,
    ) -> Outcome<bool> {
        // AppKit tracks a menu at its current screen coordinates. Keep the native
        // windows in place while it is open, even if a covered root needs its own stream.
        if windows
            .iter()
            .any(|window| window.kind() == wire::AppViewWindowKind::Popup)
        {
            return Ok(false);
        }
        let started = Instant::now();
        let area = PlacementArea::read(display, true)?;
        let usable = area.work_area();
        let scale = info.scale_factor;
        let px = |points: f64| (points * scale).round() as i32;
        let point = |pixels: i32| f64::from(pixels) / scale;
        let left = px(usable.x - area.bounds.x);
        let top = px(usable.y - area.bounds.y);
        let right = px(area.bounds.x + area.bounds.width - usable.x - usable.width);
        let bottom = px(area.bounds.y + area.bounds.height - usable.y - usable.height);
        let limit = display.maximum_size();
        let bounds = |(width, height): (u32, u32)| Rect {
            x: left,
            y: top,
            width: width.saturating_sub((left + right) as u32),
            height: height.saturating_sub((top + bottom) as u32),
        };
        let rect = |window: &wire::AppViewWindow| Rect {
            x: px(window.x_points),
            y: px(window.y_points),
            width: window.width_px,
            height: window.height_px,
        };
        let mut anchored = Vec::new();
        let mut sizes = Vec::new();
        for root in windows
            .iter()
            .filter(|window| window.parent_window_id.is_none())
        {
            let root_rect = rect(root);
            let group = windows
                .iter()
                .filter(|window| window.parent_window_id == Some(root.window_id))
                .map(rect)
                .reduce(union);
            if let Some(group) = group {
                // A sheet keeps its owner anchored while the other windows are tiled.
                anchored.push(union(root_rect, group));
            } else {
                sizes.push((root.window_id, root_rect.width, root_rect.height));
            }
        }
        let plan = fit_shelves(
            bounds((info.width, info.height)),
            bounds(limit),
            sizes,
            &anchored,
        );
        let area = if plan.iter().any(|(_, tile)| {
            end_x(*tile) > px(usable.x + usable.width - area.bounds.x)
                || end_y(*tile) > px(usable.y + usable.height - area.bounds.y)
        }) {
            let content =
                plan.iter()
                    .map(|(_, rect)| *rect)
                    .fold((0, 0), |(width, height), rect| {
                        (width.max(end_x(rect) - left), height.max(end_y(rect) - top))
                    });
            grow_stage_display(display, area, (point(content.0), point(content.1)), growth)?
        } else {
            area
        };
        let changed = (px(area.bounds.width) as u32, px(area.bounds.height) as u32)
            != (info.width, info.height);
        let usable = area.work_area();
        let max_x = px(usable.x + usable.width - area.bounds.x);
        let max_y = px(usable.y + usable.height - area.bounds.y);
        // A replacement is pending if the current mode could not accommodate the tiles.
        // Keep overflow windows on the stage so they can still use individual streams.
        let plan: Vec<_> = plan
            .into_iter()
            .filter(|(_, rect)| end_x(*rect) <= max_x && end_y(*rect) <= max_y)
            .collect();
        let mut moved = Vec::new();
        for &(id, tile) in &plan {
            if !changed
                && (self.plan.contains(&(id, tile))
                    || windows
                        .iter()
                        .any(|window| window.window_id == id && rect(window) == tile))
            {
                continue;
            }
            let window = Window {
                id: WindowId(id),
                owner,
            };
            let x = area.bounds.x + point(tile.x);
            let y = area.bounds.y + point(tile.y);
            if let Err(error) = native::move_window(window, x, y) {
                tracing::debug!(window_id = id, %error, "app view window could not move to its stage tile");
            } else {
                moved.push((id, x, y));
            }
        }
        self.plan = plan;
        if !moved.is_empty() {
            // AX can return while Quartz is still publishing the old positions.
            // Settle the whole batch before publishing the inventory used to start video.
            let deadline = Instant::now() + WINDOW_SETTLE;
            loop {
                let visible = kd_capture::macos_desktop_windows().map_err(display_error)?;
                if moved.iter().all(|&(id, x, y)| {
                    visible.iter().any(|window| {
                        window.id == id
                            && window.owner.pid == owner.pid
                            && (window.origin.x - x).abs() <= 1.0
                            && (window.origin.y - y).abs() <= 1.0
                    })
                }) || Instant::now() >= deadline
                {
                    break;
                }
                thread::sleep(WINDOW_POLL);
            }
        }
        if changed || !moved.is_empty() {
            let display_id = display.id();
            tracing::debug!(
                display_id,
                tiles = self.plan.len(),
                moved = moved.len(),
                changed,
                elapsed_ms = started.elapsed().as_millis(),
                "arranged application stage windows"
            );
        }
        Ok(changed || !moved.is_empty())
    }
}

pub(super) fn initial_tiles(
    usable: LogicalRect,
    scale: f64,
    windows: impl Iterator<Item = (u64, LogicalRect)>,
) -> HashMap<u64, (f64, f64)> {
    let pixels = |points: f64| (points * scale).round() as u32;
    let bounds = Rect {
        x: 0,
        y: 0,
        width: pixels(usable.width),
        height: pixels(usable.height),
    };
    let sizes = windows
        .map(|(id, frame)| (id, pixels(frame.width), pixels(frame.height)))
        .collect();
    shelves(bounds, sizes, &[])
        .into_iter()
        .map(|(id, tile)| {
            (
                id,
                (
                    usable.x + f64::from(tile.x) / scale,
                    usable.y + f64::from(tile.y) / scale,
                ),
            )
        })
        .collect()
}

fn end_x(rect: Rect) -> i32 {
    rect.x + rect.width as i32
}

fn end_y(rect: Rect) -> i32 {
    rect.y + rect.height as i32
}

fn union(a: Rect, b: Rect) -> Rect {
    let x = a.x.min(b.x);
    let y = a.y.min(b.y);
    Rect {
        x,
        y,
        width: (end_x(a).max(end_x(b)) - x) as u32,
        height: (end_y(a).max(end_y(b)) - y) as u32,
    }
}

fn fit_shelves(
    current: Rect,
    limit: Rect,
    sizes: Vec<(u64, u32, u32)>,
    anchored: &[Rect],
) -> Vec<(u64, Rect)> {
    let plan = shelves(current, sizes.clone(), anchored);
    // Keep the current mode when another row fits. A virtual display mode change also
    // invalidates the capture geometry and can move windows that were already placed.
    // A mode change can shift the native popup along with its stage.
    if plan.len() == sizes.len() || current == limit || !anchored.is_empty() {
        plan
    } else {
        shelves(limit, sizes, anchored)
    }
}

/// Next-fit shelves, largest windows first. A window that has no tile keeps its own stream.
fn shelves(bounds: Rect, mut sizes: Vec<(u64, u32, u32)>, anchored: &[Rect]) -> Vec<(u64, Rect)> {
    sizes.sort_unstable_by_key(|&(id, width, height)| {
        (std::cmp::Reverse(height), std::cmp::Reverse(width), id)
    });
    let mut tiles = Vec::new();
    let (mut next_x, mut y, mut shelf_height) = (bounds.x, bounds.y, 0);
    for (id, width, height) in sizes {
        if width > bounds.width || height > bounds.height {
            continue;
        }
        let (mut x, mut row, mut row_height) = (next_x, y, shelf_height);
        while row + height as i32 <= end_y(bounds) {
            let tile = Rect {
                x,
                y: row,
                width,
                height,
            };
            if end_x(tile) <= end_x(bounds) {
                let blocked = anchored
                    .iter()
                    .filter(|&&anchor| {
                        tile.x < end_x(anchor) + GAP
                            && anchor.x < end_x(tile) + GAP
                            && tile.y < end_y(anchor) + GAP
                            && anchor.y < end_y(tile) + GAP
                    })
                    .map(|anchor| end_x(*anchor) + GAP)
                    .max();
                if let Some(right) = blocked {
                    x = right;
                    continue;
                }
                tiles.push((id, tile));
                (next_x, y, shelf_height) = (end_x(tile) + GAP, row, row_height.max(height as i32));
                break;
            }
            x = bounds.x;
            if row_height > 0 {
                row += row_height + GAP;
                row_height = 0;
            } else if let Some(bottom) = anchored
                .iter()
                .map(|rect| end_y(*rect) + GAP)
                .filter(|&bottom| bottom > row)
                .min()
            {
                row = bottom;
            } else {
                break;
            }
        }
    }
    tiles
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shelves_fit_without_overlap_and_skip_overflow() {
        let bounds = Rect {
            x: 3,
            y: 26,
            width: 604,
            height: 404,
        };
        let tiles = shelves(
            bounds,
            (1..=7)
                .map(|id| (id, 300, 200))
                .chain([(8, 605, 20)])
                .collect(),
            &[],
        );
        assert_eq!(
            tiles.iter().map(|(id, _)| *id).collect::<Vec<_>>(),
            [1, 2, 3, 4]
        );
        for (i, (_, a)) in tiles.iter().enumerate() {
            assert!(
                a.x >= bounds.x
                    && a.y >= bounds.y
                    && end_x(*a) <= end_x(bounds)
                    && end_y(*a) <= end_y(bounds)
            );
            for (_, b) in &tiles[..i] {
                assert!(
                    end_x(*a) <= b.x || end_x(*b) <= a.x || end_y(*a) <= b.y || end_y(*b) <= a.y
                );
            }
        }
    }

    #[test]
    fn shelves_reserve_the_current_menu_location() {
        let bounds = Rect {
            x: 0,
            y: 20,
            width: 640,
            height: 480,
        };
        let anchor = Rect {
            x: 200,
            y: 20,
            width: 300,
            height: 180,
        };
        let tiles = shelves(bounds, vec![(1, 220, 160), (2, 220, 160)], &[anchor]);
        assert_eq!(tiles[0].1.y, 204);
        assert_eq!(tiles[1].1.x, 224);
    }

    #[test]
    fn shelves_use_another_row_before_growing_the_stage() {
        let current = Rect {
            x: 0,
            y: 30,
            width: 1280,
            height: 770,
        };
        let limit = Rect {
            width: 1536,
            ..current
        };
        let sizes: Vec<_> = (1..=6).map(|id| (id, 370, 258)).collect();
        let plan = fit_shelves(current, limit, sizes.clone(), &[]);
        assert_eq!(plan.len(), 6);
        assert_eq!(plan[3].1.y, 292);
        assert!(plan.iter().all(|(_, tile)| end_x(*tile) <= 1280));

        let short = Rect {
            height: 300,
            ..current
        };
        let plan = fit_shelves(short, limit, sizes, &[]);
        assert_eq!(plan.len(), 6);
        assert!(plan.iter().any(|(_, tile)| end_x(*tile) > 1280));
    }

    #[test]
    fn a_popup_keeps_its_stage_mode_when_other_windows_overflow() {
        let current = Rect {
            x: 0,
            y: 30,
            width: 1280,
            height: 770,
        };
        let limit = Rect {
            width: 1562,
            ..current
        };
        let anchor = Rect {
            width: 440,
            height: 300,
            ..current
        };
        let sizes = (1..=5).map(|id| (id, 370, 262)).collect();
        let plan = fit_shelves(current, limit, sizes, &[anchor]);
        assert_eq!(plan.len(), 4);
        assert!(plan.iter().all(|(_, tile)| end_x(*tile) <= 1280));
    }
}
