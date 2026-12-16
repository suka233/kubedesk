use super::{InputDesktopGuard, enumerate, platform};
use crate::{cursor::masked_shape, *};
use ::windows::Win32::{Graphics::Gdi::*, UI::WindowsAndMessaging::*};
use std::{mem::size_of, sync::OnceLock};

type DisplayLookup = Box<dyn Fn(Point) -> Option<DisplayInfo> + Send>;

#[derive(Default)]
pub(crate) struct WindowsCursorSource {
    last_handle: Option<usize>,
    last_shape: Option<CursorShape>,
    display_at: Option<DisplayLookup>,
}

pub(crate) fn shared_cursor(display_at: Option<DisplayLookup>) -> CursorReader {
    static CURSOR: OnceLock<CursorReader> = OnceLock::new();
    CURSOR
        .get_or_init(|| {
            CursorReader::polling(move || {
                let mut source = WindowsCursorSource {
                    display_at,
                    ..Default::default()
                };
                move || {
                    let _desktop = InputDesktopGuard::attach_current_thread()?;
                    source.poll().map(Some)
                }
            })
        })
        .clone()
}

struct Icon(ICONINFO);
impl Drop for Icon {
    fn drop(&mut self) {
        // SAFETY: GetIconInfo transfers ownership of both bitmaps; neither is selected in a DC.
        unsafe {
            if !self.0.hbmColor.is_invalid() {
                let _ = DeleteObject(self.0.hbmColor.into());
            }
            if !self.0.hbmMask.is_invalid() {
                let _ = DeleteObject(self.0.hbmMask.into());
            }
        }
    }
}

struct Dc(HDC);
impl Drop for Dc {
    fn drop(&mut self) {
        // SAFETY: This memory DC was created by CreateCompatibleDC and is not shared.
        unsafe {
            let _ = DeleteDC(self.0);
        }
    }
}

#[repr(C)]
struct MonoInfo {
    header: BITMAPINFOHEADER,
    colors: [RGBQUAD; 2],
}

fn cursor_shape(cursor: HCURSOR) -> Result<CursorShape> {
    let mut info = ICONINFO::default();
    // SAFETY: The system-owned cursor is borrowed; info is a valid output pointer.
    unsafe { GetIconInfo(HICON(cursor.0), &mut info) }.map_err(platform)?;
    let info = Icon(info);
    let mut bitmap = BITMAP::default();
    // SAFETY: GetIconInfo returned a live mask bitmap, and bitmap has its exact structure size.
    if unsafe {
        GetObjectW(
            info.0.hbmMask.into(),
            size_of::<BITMAP>() as i32,
            Some((&mut bitmap as *mut BITMAP).cast()),
        )
    } == 0
    {
        return Err(platform(::windows::core::Error::from_thread()));
    }
    let width = bitmap.bmWidth as u32;
    let monochrome = info.0.hbmColor.is_invalid();
    let mask_height = bitmap.bmHeight as u32;
    let height = if monochrome {
        mask_height / 2
    } else {
        mask_height
    };
    if width == 0 || height == 0 {
        return Err(CaptureError::Platform("empty cursor bitmap".into()));
    }
    // SAFETY: A null reference DC requests a compatible memory DC with no selected bitmap.
    let dc = Dc(unsafe { CreateCompatibleDC(None) });
    if dc.0.is_invalid() {
        return Err(platform(::windows::core::Error::from_thread()));
    }
    let pitch = (width as usize).div_ceil(32) * 4;
    let mut mask = vec![0; pitch * mask_height as usize];
    let mut mask_info = MonoInfo {
        header: BITMAPINFOHEADER {
            biSize: size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: width as i32,
            biHeight: -(mask_height as i32),
            biPlanes: 1,
            biBitCount: 1,
            biCompression: BI_RGB.0,
            ..Default::default()
        },
        colors: [
            RGBQUAD::default(),
            RGBQUAD {
                rgbBlue: 255,
                rgbGreen: 255,
                rgbRed: 255,
                rgbReserved: 0,
            },
        ],
    };
    // SAFETY: The allocation holds all top-down mask rows; MonoInfo has space for
    // both entries of the one-bit color table, matching BITMAPINFO's flexible tail.
    let rows = unsafe {
        GetDIBits(
            dc.0,
            info.0.hbmMask,
            0,
            mask_height,
            Some(mask.as_mut_ptr().cast()),
            (&mut mask_info as *mut MonoInfo).cast(),
            DIB_RGB_COLORS,
        )
    };
    if rows != mask_height as i32 {
        return Err(CaptureError::Platform("reading cursor mask failed".into()));
    }
    let color = if monochrome {
        None
    } else {
        let mut data = vec![0; width as usize * height as usize * 4];
        let mut bitmap_info = BITMAPINFO {
            bmiHeader: BITMAPINFOHEADER {
                biSize: size_of::<BITMAPINFOHEADER>() as u32,
                biWidth: width as i32,
                biHeight: -(height as i32),
                biPlanes: 1,
                biBitCount: 32,
                biCompression: BI_RGB.0,
                ..Default::default()
            },
            ..Default::default()
        };
        // SAFETY: The bitmap is not selected in a DC; the destination fits every BGRA row.
        let rows = unsafe {
            GetDIBits(
                dc.0,
                info.0.hbmColor,
                0,
                height,
                Some(data.as_mut_ptr().cast()),
                &mut bitmap_info,
                DIB_RGB_COLORS,
            )
        };
        if rows != height as i32 {
            return Err(CaptureError::Platform("reading cursor color failed".into()));
        }
        Some(data)
    };
    Ok(masked_shape(
        width,
        height,
        Point {
            x: info.0.xHotspot as i32,
            y: info.0.yHotspot as i32,
        },
        &mask,
        color.as_deref(),
    ))
}

impl WindowsCursorSource {
    pub(super) fn snapshot(&mut self) -> Result<(CursorShape, Point, bool)> {
        let mut info = CURSORINFO {
            cbSize: size_of::<CURSORINFO>() as u32,
            ..Default::default()
        };
        // SAFETY: cbSize matches the writable output structure.
        unsafe { GetCursorInfo(&mut info) }.map_err(platform)?;
        let shape = if info.hCursor.is_invalid() {
            self.last_handle = None;
            if let Some(shape) = &self.last_shape {
                shape.clone()
            } else {
                // SAFETY: IDC_ARROW is a predefined shared system resource; do not destroy it.
                let cursor = unsafe { LoadCursorW(None, IDC_ARROW) }.map_err(platform)?;
                cursor_shape(cursor)?
            }
        } else if self.last_handle == Some(info.hCursor.0 as usize) {
            self.last_shape
                .clone()
                .expect("cursor shape for cached handle")
        } else {
            let shape = cursor_shape(info.hCursor)?;
            self.last_handle = Some(info.hCursor.0 as usize);
            shape
        };
        self.last_shape = Some(shape.clone());
        let mut position = info.ptScreenPos;
        // SAFETY: The writable POINT receives physical coordinates independently of process DPI awareness.
        unsafe { GetPhysicalCursorPos(&mut position) }.map_err(platform)?;
        Ok((
            shape,
            Point {
                x: position.x,
                y: position.y,
            },
            info.flags == CURSOR_SHOWING,
        ))
    }
}

impl CursorSource for WindowsCursorSource {
    fn poll(&mut self) -> Result<CursorState> {
        let (shape, position_pixels, visible) = self.snapshot()?;
        let display = match &self.display_at {
            Some(display_at) => display_at(position_pixels),
            None => enumerate()?
                .into_iter()
                .find(|display| display.info.contains_pixel(position_pixels))
                .map(|display| display.info),
        };
        let position_points = display
            .as_ref()
            .map(|display| {
                display.local_pixel_to_point(Point {
                    x: position_pixels.x - display.position_pixels.x,
                    y: position_pixels.y - display.position_pixels.y,
                })
            })
            .unwrap_or(LogicalPoint {
                x: f64::from(position_pixels.x),
                y: f64::from(position_pixels.y),
            });
        Ok(CursorState {
            shape,
            position_pixels,
            position_points,
            display_id: display.map(|display| display.id),
            visible,
        })
    }
}
