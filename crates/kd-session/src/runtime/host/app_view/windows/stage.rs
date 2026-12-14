use std::collections::{BTreeMap, BTreeSet};

use kd_capture::{AppStageCapture, DisplayInfo, LogicalPoint, Rect};

use super::{HashSet, Window};

/// Observed geometry of the surfaces admitted to the single stage stream.
#[derive(PartialEq, Eq)]
pub(super) struct StageLayout {
    pub(super) pixels: (u32, u32),
    pub(super) crops: BTreeMap<u64, Rect>,
    pub(super) roots: BTreeSet<u64>,
    pub(super) area: u64,
}

impl StageLayout {
    pub(super) fn from_windows(
        windows: &[Window],
        stage: &DisplayInfo,
        limit: (u32, u32),
        excluded: &HashSet<u64>,
    ) -> Option<Self> {
        let pixels = (stage.width, stage.height);
        if pixels.0 > limit.0 || pixels.1 > limit.1 {
            return None;
        }
        let mut groups: Vec<_> = windows
            .iter()
            .filter(|window| {
                window.parent_window_id.is_none() && !excluded.contains(&window.window_id)
            })
            .filter_map(|root| {
                let crops = std::iter::once(root)
                    .chain(
                        windows
                            .iter()
                            .filter(|window| window.parent_window_id == Some(root.window_id)),
                    )
                    .map(|window| {
                        let rect = AppStageCapture::rect(
                            LogicalPoint {
                                x: window.x_points,
                                y: window.y_points,
                            },
                            (window.width_points, window.height_points),
                            stage.scale_factor,
                        );
                        (rect.x >= 0
                            && rect.y >= 0
                            && rect.width > 0
                            && rect.height > 0
                            && right(rect) <= i64::from(pixels.0)
                            && bottom(rect) <= i64::from(pixels.1))
                        .then_some((window.window_id, rect))
                    })
                    .collect::<Option<Vec<_>>>()?;
                Some((root, crops))
            })
            .collect();
        // Attached surfaces keep their native position. Prefer their group if a
        // menu has just opened and Quartz has yet to move the surrounding roots.
        groups.sort_unstable_by_key(|(root, crops)| {
            (
                crops.len() == 1,
                std::cmp::Reverse(root.height_px),
                std::cmp::Reverse(root.width_px),
                root.window_id,
            )
        });
        let mut crops = BTreeMap::new();
        let mut roots = BTreeSet::new();
        let mut area = 0;
        for (root, group) in groups {
            if group
                .iter()
                .any(|&(_, rect)| crops.values().any(|&other| overlaps(rect, other)))
            {
                continue;
            }
            roots.insert(root.window_id);
            area += visible_area(group.iter().map(|&(_, rect)| rect).collect());
            crops.extend(group);
        }
        (!roots.is_empty()).then_some(Self {
            pixels,
            crops,
            roots,
            area,
        })
    }
}

fn right(rect: Rect) -> i64 {
    i64::from(rect.x) + i64::from(rect.width)
}

fn bottom(rect: Rect) -> i64 {
    i64::from(rect.y) + i64::from(rect.height)
}

fn overlaps(a: Rect, b: Rect) -> bool {
    i64::from(a.x) < right(b)
        && i64::from(b.x) < right(a)
        && i64::from(a.y) < bottom(b)
        && i64::from(b.y) < bottom(a)
}

fn visible_area(rects: Vec<Rect>) -> u64 {
    let mut edges: Vec<_> = rects
        .iter()
        .flat_map(|&rect| [i64::from(rect.x), right(rect)])
        .collect();
    edges.sort_unstable();
    edges.dedup();
    edges
        .windows(2)
        .map(|span| {
            let mut ranges: Vec<_> = rects
                .iter()
                .copied()
                .filter(|&rect| i64::from(rect.x) < span[1] && span[0] < right(rect))
                .map(|rect| (i64::from(rect.y), bottom(rect)))
                .collect();
            ranges.sort_unstable();
            let mut end = 0;
            let covered: i64 = ranges
                .into_iter()
                .map(|(top, bottom)| {
                    let length = (bottom - top.max(end)).max(0);
                    end = end.max(bottom);
                    length
                })
                .sum();
            ((span[1] - span[0]) * covered) as u64
        })
        .sum()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn visible_area_does_not_count_parent_and_popup_overlap_twice() {
        let root = Rect {
            x: 0,
            y: 0,
            width: 100,
            height: 100,
        };
        let popup = Rect {
            x: 50,
            y: 50,
            width: 100,
            height: 100,
        };
        let inset = Rect {
            x: 25,
            y: 25,
            width: 10,
            height: 10,
        };
        assert_eq!(visible_area(vec![root, popup, inset]), 17_500);
    }
}
