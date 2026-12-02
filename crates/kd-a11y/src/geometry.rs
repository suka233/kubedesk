/// A half-open rectangle in physical pixels, with a top-left origin.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct Rect {
    /// Left edge; may be negative on a multi-display desktop.
    pub x: i32,
    /// Top edge; may be negative on a multi-display desktop.
    pub y: i32,
    /// Width in pixels.
    pub width: u32,
    /// Height in pixels.
    pub height: u32,
}

/// A rectangle in desktop logical points.
#[derive(Clone, Copy, Debug, Default, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct LogicalRect {
    /// Left edge in points.
    pub x: f64,
    /// Top edge in points.
    pub y: f64,
    /// Width in points.
    pub width: f64,
    /// Height in points.
    pub height: f64,
}

/// Pixel coordinates associated with a capture display.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct PixelBounds {
    /// Bounds in physical pixels.
    pub rect: Rect,
    /// Core Graphics display ID on macOS; otherwise desktop pixels are global.
    /// A rectangle spanning mixed-scale displays uses the display with the
    /// largest logical overlap. Use that display's capture to interpret it.
    pub display_id: Option<u64>,
}

/// One display's point-to-pixel transform, matching the capture coordinate system.
#[derive(Clone, Copy, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct DisplayGeometry {
    /// Native display identifier.
    pub id: u64,
    /// Bounds in desktop logical points.
    pub points: LogicalRect,
    /// Capture display's desktop pixel origin.
    pub pixel_origin: (i32, i32),
    /// Physical pixels per logical point.
    pub scale: f64,
}

impl DisplayGeometry {
    /// Converts bounds using this display, rounding outward to cover every pixel.
    pub fn to_pixels(&self, rect: LogicalRect) -> PixelBounds {
        let left = f64::from(self.pixel_origin.0) + (rect.x - self.points.x) * self.scale;
        let top = f64::from(self.pixel_origin.1) + (rect.y - self.points.y) * self.scale;
        let right = left + rect.width * self.scale;
        let bottom = top + rect.height * self.scale;
        PixelBounds {
            rect: Rect {
                x: left.floor() as i32,
                y: top.floor() as i32,
                width: (right.ceil() - left.floor()).max(0.0) as u32,
                height: (bottom.ceil() - top.floor()).max(0.0) as u32,
            },
            display_id: Some(self.id),
        }
    }
}

#[cfg(any(target_os = "macos", test))]
pub(crate) fn to_pixels(rect: LogicalRect, displays: &[DisplayGeometry]) -> Option<PixelBounds> {
    let overlap = |display: &DisplayGeometry| {
        let bounds = display.points;
        let width =
            ((rect.x + rect.width).min(bounds.x + bounds.width) - rect.x.max(bounds.x)).max(0.0);
        let height =
            ((rect.y + rect.height).min(bounds.y + bounds.height) - rect.y.max(bounds.y)).max(0.0);
        width * height
    };
    let distance = |display: &DisplayGeometry| {
        let bounds = display.points;
        let dx = (bounds.x - rect.x)
            .max(0.0)
            .max(rect.x - (bounds.x + bounds.width));
        let dy = (bounds.y - rect.y)
            .max(0.0)
            .max(rect.y - (bounds.y + bounds.height));
        dx * dx + dy * dy
    };
    displays
        .iter()
        .max_by(|a, b| {
            overlap(a)
                .total_cmp(&overlap(b))
                .then_with(|| distance(b).total_cmp(&distance(a)))
        })
        .map(|display| display.to_pixels(rect))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn displays() -> [DisplayGeometry; 2] {
        [
            DisplayGeometry {
                id: 1,
                points: LogicalRect {
                    x: 0.0,
                    y: 0.0,
                    width: 1440.0,
                    height: 900.0,
                },
                pixel_origin: (0, 0),
                scale: 2.0,
            },
            DisplayGeometry {
                id: 2,
                points: LogicalRect {
                    x: -1920.0,
                    y: -100.0,
                    width: 1920.0,
                    height: 1080.0,
                },
                pixel_origin: (-1920, -100),
                scale: 1.0,
            },
        ]
    }

    #[test]
    fn mixed_scale_negative_origin_uses_the_owning_display() {
        let bounds = to_pixels(
            LogicalRect {
                x: -500.0,
                y: 20.0,
                width: 200.0,
                height: 100.0,
            },
            &displays(),
        )
        .unwrap();
        assert_eq!(bounds.display_id, Some(2));
        assert_eq!(
            bounds.rect,
            Rect {
                x: -500,
                y: 20,
                width: 200,
                height: 100
            }
        );
        let bounds = to_pixels(
            LogicalRect {
                x: 100.0,
                y: 30.0,
                width: 200.0,
                height: 100.0,
            },
            &displays(),
        )
        .unwrap();
        assert_eq!(
            bounds.rect,
            Rect {
                x: 200,
                y: 60,
                width: 400,
                height: 200
            }
        );
    }

    #[test]
    fn fractional_edges_round_outward_and_spanning_rect_uses_largest_overlap() {
        let bounds = to_pixels(
            LogicalRect {
                x: -10.25,
                y: 0.25,
                width: 200.0,
                height: 20.0,
            },
            &displays(),
        )
        .unwrap();
        assert_eq!(bounds.display_id, Some(1));
        assert_eq!(
            bounds.rect,
            Rect {
                x: -21,
                y: 0,
                width: 401,
                height: 41
            }
        );
        assert_eq!(to_pixels(LogicalRect::default(), &[]), None);
    }
}
