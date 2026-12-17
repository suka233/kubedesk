/// A position in physical pixels.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub struct Point {
    /// Horizontal coordinate, increasing rightward.
    pub x: i32,
    /// Vertical coordinate, increasing downward.
    pub y: i32,
}

/// A desktop position in logical points.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct LogicalPoint {
    /// Horizontal coordinate, increasing rightward.
    pub x: f64,
    /// Vertical coordinate, increasing downward.
    pub y: f64,
}

/// A half-open rectangle in physical pixels.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Rect {
    /// Left edge.
    pub x: i32,
    /// Top edge.
    pub y: i32,
    /// Width in pixels.
    pub width: u32,
    /// Height in pixels.
    pub height: u32,
}

impl Rect {
    pub(crate) fn clipped(self, width: u32, height: u32) -> Option<Self> {
        let left = i64::from(self.x).max(0);
        let top = i64::from(self.y).max(0);
        let right = (i64::from(self.x) + i64::from(self.width)).min(i64::from(width));
        let bottom = (i64::from(self.y) + i64::from(self.height)).min(i64::from(height));
        (right > left && bottom > top).then_some(Self {
            x: left as i32,
            y: top as i32,
            width: (right - left).max(0) as u32,
            height: (bottom - top).max(0) as u32,
        })
    }
}

/// A copied region: its old top-left position and new destination rectangle.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct MoveRect {
    /// Source top-left position.
    pub source: Point,
    /// Destination bounds.
    pub destination: Rect,
}

/// Clips and merges overlapping or touching dirty rectangles conservatively.
pub fn merge_dirty_rects(
    rects: impl IntoIterator<Item = Rect>,
    width: u32,
    height: u32,
) -> Vec<Rect> {
    let mut merged: Vec<Rect> = Vec::new();
    for mut rect in rects
        .into_iter()
        .filter_map(|rect| rect.clipped(width, height))
    {
        let mut index = 0;
        while index < merged.len() {
            let other = merged[index];
            let right = i64::from(rect.x) + i64::from(rect.width);
            let bottom = i64::from(rect.y) + i64::from(rect.height);
            let other_right = i64::from(other.x) + i64::from(other.width);
            let other_bottom = i64::from(other.y) + i64::from(other.height);
            if i64::from(rect.x) <= other_right
                && i64::from(other.x) <= right
                && i64::from(rect.y) <= other_bottom
                && i64::from(other.y) <= bottom
            {
                rect = Rect {
                    x: rect.x.min(other.x),
                    y: rect.y.min(other.y),
                    width: (right.max(other_right) - i64::from(rect.x.min(other.x))) as u32,
                    height: (bottom.max(other_bottom) - i64::from(rect.y.min(other.y))) as u32,
                };
                merged.swap_remove(index);
                index = 0;
            } else {
                index += 1;
            }
        }
        merged.push(rect);
    }
    merged.sort_by_key(|rect| (rect.y, rect.x));
    merged
}

/// Marks both source and destination of moves dirty, ready to send as full pixels.
pub fn move_rects_to_dirty(moves: &[MoveRect], width: u32, height: u32) -> Vec<Rect> {
    merge_dirty_rects(
        moves.iter().flat_map(|region| {
            [
                region.destination,
                Rect {
                    x: region.source.x,
                    y: region.source.y,
                    ..region.destination
                },
            ]
        }),
        width,
        height,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clips_and_merges_transitive_regions_without_missing_pixels() {
        let rects = [
            Rect {
                x: -3,
                y: -2,
                width: 5,
                height: 4,
            },
            Rect {
                x: 5,
                y: 0,
                width: 2,
                height: 2,
            },
            Rect {
                x: 2,
                y: 0,
                width: 3,
                height: 2,
            },
            Rect {
                x: 30,
                y: 30,
                width: 4,
                height: 4,
            },
            Rect {
                x: i32::MAX,
                y: 0,
                width: u32::MAX,
                height: 2,
            },
        ];
        assert_eq!(
            merge_dirty_rects(rects, 10, 10),
            [Rect {
                x: 0,
                y: 0,
                width: 7,
                height: 2
            }]
        );
    }

    #[test]
    fn moves_include_exposed_source_and_destination() {
        let moves = [MoveRect {
            source: Point { x: -2, y: 1 },
            destination: Rect {
                x: 7,
                y: 5,
                width: 4,
                height: 3,
            },
        }];
        assert_eq!(
            move_rects_to_dirty(&moves, 10, 10),
            [
                Rect {
                    x: 0,
                    y: 1,
                    width: 2,
                    height: 3
                },
                Rect {
                    x: 7,
                    y: 5,
                    width: 3,
                    height: 3
                },
            ]
        );
    }
}

/// Side of the primary display used by an additional desktop display.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum DisplaySide {
    /// To the right of the primary display.
    #[default]
    Right,
    /// To the left of the primary display.
    Left,
    /// Above the primary display.
    Top,
    /// Below the primary display.
    Bottom,
}

#[cfg(any(
    all(feature = "native", any(target_os = "macos", target_os = "windows")),
    test
))]
impl DisplaySide {
    /// Places a display along the primary's edge, clearing other displays in its path.
    pub(crate) fn origin(
        self,
        primary: Rect,
        others: impl Iterator<Item = Rect>,
        size: (u32, u32),
    ) -> Point {
        let horizontal = matches!(self, Self::Left | Self::Right);
        let (cross, span) = if horizontal {
            (primary.y, size.1)
        } else {
            (primary.x, size.0)
        };
        let extent = |rect: Rect| {
            if horizontal {
                (
                    rect.x,
                    rect.x.saturating_add_unsigned(rect.width),
                    rect.y,
                    rect.y.saturating_add_unsigned(rect.height),
                )
            } else {
                (
                    rect.y,
                    rect.y.saturating_add_unsigned(rect.height),
                    rect.x,
                    rect.x.saturating_add_unsigned(rect.width),
                )
            }
        };
        let (near, far, _, _) = extent(primary);
        let negative = matches!(self, Self::Left | Self::Top);
        let edge = others
            .map(extent)
            .filter(|&(_, _, start, end)| {
                start < cross.saturating_add_unsigned(span) && cross < end
            })
            .fold(
                if negative { near } else { far },
                |edge, (start, end, _, _)| {
                    if negative {
                        edge.min(start)
                    } else {
                        edge.max(end)
                    }
                },
            );
        let axis = if negative {
            edge.saturating_sub_unsigned(if horizontal { size.0 } else { size.1 })
        } else {
            edge
        };
        if horizontal {
            Point { x: axis, y: cross }
        } else {
            Point { x: cross, y: axis }
        }
    }
}

#[cfg(test)]
#[test]
fn extension_stays_beside_the_primary_and_clears_displays_in_its_path() {
    let primary = Rect {
        x: 0,
        y: 0,
        width: 1920,
        height: 1080,
    };
    let beside = Rect {
        x: 1920,
        y: 0,
        width: 1280,
        height: 720,
    };
    for (side, expected) in [
        (DisplaySide::Right, Point { x: 3200, y: 0 }),
        (DisplaySide::Left, Point { x: -1440, y: 0 }),
        (DisplaySide::Top, Point { x: 0, y: -900 }),
        (DisplaySide::Bottom, Point { x: 0, y: 1080 }),
    ] {
        assert_eq!(
            side.origin(primary, [beside].into_iter(), (1440, 900)),
            expected
        );
    }
}
