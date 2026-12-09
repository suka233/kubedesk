use crate::{CaptureError, Rect, Result};
use ::drm::buffer::{DrmFourcc, DrmModifier};

use super::platform;

const MAX_FRAME_BYTES: usize = 128 * 1024 * 1024;

#[derive(Clone, Copy, Debug)]
pub(super) struct Area {
    pub x: u32,
    pub y: u32,
    pub width: u32,
    pub height: u32,
}

impl Area {
    pub fn byte_len(self) -> Result<usize> {
        let bytes = u64::from(self.width) * u64::from(self.height);
        if bytes == 0 || bytes > (MAX_FRAME_BYTES / 4) as u64 {
            return Err(platform("invalid scanout dimensions"));
        }
        Ok(bytes as usize * 4)
    }

    pub fn validate(self, (width, height): (u32, u32)) -> Result<()> {
        self.byte_len()?;
        if u64::from(self.x) + u64::from(self.width) > u64::from(width)
            || u64::from(self.y) + u64::from(self.height) > u64::from(height)
        {
            return Err(platform("scanout source rectangle exceeds its framebuffer"));
        }
        Ok(())
    }
}

#[derive(Clone, Copy)]
pub(super) enum Layout {
    Linear,
    Tiled(u64),
}

pub(super) fn layout(modifier: Option<u64>) -> Result<Layout> {
    match modifier {
        None | Some(0) => Ok(Layout::Linear),
        Some(value) if value == u64::from(DrmModifier::Invalid) => {
            Err(platform("framebuffer reports an invalid layout modifier"))
        }
        Some(value) => Ok(Layout::Tiled(value)),
    }
}

pub(super) fn has_alpha(format: DrmFourcc) -> bool {
    matches!(format, DrmFourcc::Argb8888 | DrmFourcc::Abgr8888)
}

pub(super) fn check_format(format: DrmFourcc) -> Result<()> {
    if matches!(
        format,
        DrmFourcc::Xrgb8888 | DrmFourcc::Argb8888 | DrmFourcc::Xbgr8888 | DrmFourcc::Abgr8888
    ) {
        Ok(())
    } else {
        Err(platform(format_args!(
            "unsupported scanout pixel format {format:?}"
        )))
    }
}

pub(super) struct Rows {
    first: usize,
    pitch: usize,
    row_bytes: usize,
    pub end: usize,
}

impl Rows {
    pub fn new(area: Area, size: (u32, u32), offset: u32, pitch: u32) -> Result<Self> {
        area.validate(size)?;
        if u64::from(pitch) < u64::from(size.0) * 4 {
            return Err(platform("framebuffer pitch is shorter than its pixel row"));
        }
        let row_bytes = area.width as usize * 4;
        let pitch = u64::from(pitch);
        let start = u64::from(offset) + u64::from(area.x) * 4;
        // The rows are validated against the dma-buf size before mapping.
        let first_row = |y: u32| {
            u64::from(y)
                .checked_mul(pitch)
                .and_then(|bytes| bytes.checked_add(start))
        };
        let first = first_row(area.y).and_then(|value| usize::try_from(value).ok());
        let end = first_row(area.y + area.height - 1)
            .and_then(|value| value.checked_add(row_bytes as u64))
            .and_then(|value| usize::try_from(value).ok())
            .filter(|&bytes| bytes <= isize::MAX as usize);
        let (Some(first), Some(end)) = (first, end) else {
            return Err(platform("framebuffer layout overflows address space"));
        };
        Ok(Self {
            first,
            pitch: pitch as usize,
            row_bytes,
            end,
        })
    }

    pub fn copy_bgra(&self, source: &[u8], format: DrmFourcc, area: Area) -> Result<Vec<u8>> {
        check_format(format)?;
        if self.end > source.len() {
            return Err(CaptureError::InvalidInput(
                "truncated scanout framebuffer".into(),
            ));
        }
        let mut pixels = Vec::with_capacity(area.byte_len()?);
        for y in 0..area.height as usize {
            let first = self.first + y * self.pitch;
            pixels.extend_from_slice(&source[first..first + self.row_bytes]);
        }
        let swap = matches!(format, DrmFourcc::Xbgr8888 | DrmFourcc::Abgr8888);
        let opaque = !has_alpha(format);
        if swap || opaque {
            for pixel in pixels.chunks_exact_mut(4) {
                if swap {
                    pixel.swap(0, 2);
                }
                if opaque {
                    pixel[3] = 255;
                }
            }
        }
        Ok(pixels)
    }
}

/// Compares exact pixels in tiles and bounds the changed region, including edge tiles.
pub(super) fn dirty_tiles(before: &[u8], after: &[u8], width: u32, height: u32) -> Option<Rect> {
    if before == after {
        return None;
    }
    const TILE: usize = 64;
    let (width, height) = (width as usize, height as usize);
    let mut bounds = None::<(usize, usize, usize, usize)>;
    for y in (0..height).step_by(TILE) {
        let bottom = (y + TILE).min(height);
        for x in (0..width).step_by(TILE) {
            let right = (x + TILE).min(width);
            if (y..bottom).any(|row| {
                let range = (row * width + x) * 4..(row * width + right) * 4;
                before[range.clone()] != after[range]
            }) {
                let old = bounds.unwrap_or((x, y, right, bottom));
                bounds = Some((
                    old.0.min(x),
                    old.1.min(y),
                    old.2.max(right),
                    old.3.max(bottom),
                ));
            }
        }
    }
    bounds.map(|(x, y, right, bottom)| Rect {
        x: x as i32,
        y: y as i32,
        width: (right - x) as u32,
        height: (bottom - y) as u32,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn linear_readback_crops_and_ignores_stride_padding() {
        let area = Area {
            x: 1,
            y: 0,
            width: 1,
            height: 2,
        };
        let rows = Rows::new(area, (2, 2), 4, 12).unwrap();
        let mut source = vec![77; 24];
        source[8..12].copy_from_slice(&[1, 2, 3, 4]);
        source[20..24].copy_from_slice(&[5, 6, 7, 8]);
        for (format, expected) in [
            (DrmFourcc::Xrgb8888, [1, 2, 3, 255, 5, 6, 7, 255]),
            (DrmFourcc::Argb8888, [1, 2, 3, 4, 5, 6, 7, 8]),
            (DrmFourcc::Xbgr8888, [3, 2, 1, 255, 7, 6, 5, 255]),
            (DrmFourcc::Abgr8888, [3, 2, 1, 4, 7, 6, 5, 8]),
        ] {
            assert_eq!(rows.copy_bgra(&source, format, area).unwrap(), expected);
        }
        assert!(Rows::new(area, (2, 2), 0, 7).is_err());
        assert!(
            rows.copy_bgra(&source[..23], DrmFourcc::Xrgb8888, area)
                .is_err()
        );
        assert!(
            Rows::new(
                Area {
                    x: u32::MAX,
                    ..area
                },
                (2, 2),
                4,
                12
            )
            .is_err()
        );
    }

    #[test]
    fn distinguishes_explicit_linear_legacy_and_vendor_layouts() {
        assert!(matches!(layout(None), Ok(Layout::Linear)));
        assert!(matches!(layout(Some(0)), Ok(Layout::Linear)));
        for modifier in [0x0100_0000_0000_0002, 0x0200_0000_0000_0001] {
            assert!(
                matches!(layout(Some(modifier)), Ok(Layout::Tiled(value)) if value == modifier)
            );
        }
        assert!(layout(Some(u64::from(DrmModifier::Invalid))).is_err());
    }

    #[test]
    fn detects_single_edge_pixel_and_bounds_multiple_dirty_tiles() {
        let before = vec![0; 130 * 65 * 4];
        let mut after = before.clone();
        assert_eq!(dirty_tiles(&before, &after, 130, 65), None);
        *after.last_mut().unwrap() = 1;
        assert_eq!(
            dirty_tiles(&before, &after, 130, 65),
            Some(Rect {
                x: 128,
                y: 64,
                width: 2,
                height: 1
            })
        );
        after[64 * 4] = 2;
        assert_eq!(
            dirty_tiles(&before, &after, 130, 65),
            Some(Rect {
                x: 64,
                y: 0,
                width: 66,
                height: 65
            })
        );
    }
}
