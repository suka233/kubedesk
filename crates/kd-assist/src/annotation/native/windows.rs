use super::Frame;
use crate::Result;
use crate::annotation::{Monitor, WindowEvent};
use std::{
    collections::BTreeMap,
    ffi::c_void,
    ptr::{null, null_mut},
    sync::Arc,
    time::{Duration, Instant},
};
use windows_sys::Win32::{
    Foundation::{HWND, LPARAM, LRESULT, POINT, SIZE, WPARAM},
    Graphics::Gdi::*,
    System::{LibraryLoader::GetModuleHandleW, SystemInformation::OSVERSIONINFOW},
    UI::{HiDpi::*, WindowsAndMessaging::*},
};

const WINDOW_STYLES: u32 =
    WS_EX_TOPMOST | WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW;
const CLASS_NAME: *const u16 = windows_sys::w!("KubeDeskAnnotationOverlay");
const RETRY_DELAY: Duration = Duration::from_millis(250);

pub(super) type WindowReporter = Arc<dyn Fn(WindowEvent) + Send + Sync>;

#[link(name = "ntdll")]
unsafe extern "system" {
    fn RtlGetVersion(version: *mut OSVERSIONINFOW) -> i32;
}

pub(in crate::annotation) fn supported() -> bool {
    let mut version = OSVERSIONINFOW {
        dwOSVersionInfoSize: std::mem::size_of::<OSVERSIONINFOW>() as u32,
        ..Default::default()
    };
    // SAFETY: The version record is writable and sized for RtlGetVersion.
    let result = unsafe { RtlGetVersion(&mut version) };
    result >= 0 && version.dwBuildNumber >= 19041
}

fn failed(operation: &str) -> crate::Error {
    let error = std::io::Error::last_os_error();
    crate::Error::Platform(format!("{operation} failed ({error})"))
}

unsafe extern "system" fn window_proc(
    window: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    if message == WM_NCHITTEST {
        return HTTRANSPARENT as LRESULT;
    }
    // SAFETY: These are the arguments supplied by the window manager.
    unsafe { DefWindowProcW(window, message, wparam, lparam) }
}

struct Window(HWND);

impl Window {
    fn new(m: &Monitor) -> Result<Self> {
        // SAFETY: The class name is static. The resulting top-level window belongs to this thread.
        let window = unsafe {
            let module = GetModuleHandleW(null());
            let class = WNDCLASSW {
                lpfnWndProc: Some(window_proc),
                hInstance: module,
                lpszClassName: CLASS_NAME,
                ..Default::default()
            };
            RegisterClassW(&class);
            CreateWindowExW(
                WINDOW_STYLES,
                CLASS_NAME,
                null(),
                WS_POPUP,
                m.x,
                m.y,
                m.width as i32,
                m.height as i32,
                null_mut(),
                null_mut(),
                module,
                null(),
            )
        };
        if window.is_null() {
            return Err(failed("CreateWindowExW"));
        }
        Ok(Self(window))
    }

    fn show(&self) {
        // SAFETY: This thread owns the window. Preserve focus on the underlying desktop.
        unsafe { ShowWindow(self.0, SW_SHOWNOACTIVATE) };
    }

    fn upload(&self, m: &Monitor, buffer: &Bitmap) -> Result<()> {
        let position = POINT { x: m.x, y: m.y };
        let size = SIZE {
            cx: m.width as i32,
            cy: m.height as i32,
        };
        let source = POINT::default();
        let blend = BLENDFUNCTION {
            BlendOp: AC_SRC_OVER as u8,
            SourceConstantAlpha: 255,
            AlphaFormat: AC_SRC_ALPHA as u8,
            ..Default::default()
        };
        // SAFETY: The DC owns the selected, initialized top-down BGRA bitmap at this size.
        let result = unsafe {
            UpdateLayeredWindow(
                self.0,
                null_mut(),
                &position,
                &size,
                buffer.dc,
                &source,
                0,
                &blend,
                ULW_ALPHA,
            )
        };
        if result == 0 {
            Err(failed("UpdateLayeredWindow"))
        } else {
            Ok(())
        }
    }

    fn destroy(&mut self) -> bool {
        // SAFETY: The current thread owns the window.
        let destroyed = !self.0.is_null() && unsafe { DestroyWindow(self.0) } != 0;
        if destroyed {
            self.0 = null_mut();
        }
        destroyed
    }
}

impl Drop for Window {
    fn drop(&mut self) {
        self.destroy();
    }
}

struct Surface {
    window: Window,
    buffer: Bitmap,
    frame: Frame,
    report: WindowReporter,
}

impl Surface {
    fn new(frame: &Frame, report: WindowReporter) -> Result<Self> {
        let monitor = &frame.monitor;
        let mut buffer = Bitmap::new(monitor.width, monitor.height)?;
        let window = Window::new(monitor)?;
        buffer.copy(frame.pixels.data());
        window.upload(monitor, &buffer)?;
        window.show();
        report(WindowEvent::Created {
            display: monitor.id.clone(),
            hwnd: window.0 as usize,
        });
        Ok(Self {
            window,
            buffer,
            frame: frame.clone(),
            report,
        })
    }

    fn update(&mut self, frame: &Frame) -> Result<()> {
        if !Arc::ptr_eq(&frame.pixels, &self.frame.pixels) {
            self.buffer.copy(frame.pixels.data());
            self.window.upload(&frame.monitor, &self.buffer)?;
            self.frame = frame.clone();
        }
        Ok(())
    }
}

impl Drop for Surface {
    fn drop(&mut self) {
        let hwnd = self.window.0 as usize;
        if self.window.destroy() {
            (self.report)(WindowEvent::Closed {
                display: self.frame.monitor.id.clone(),
                hwnd,
            });
        }
    }
}

struct Bitmap {
    dc: HDC,
    bitmap: HBITMAP,
    previous: HGDIOBJ,
    data: *mut c_void,
    len: usize,
}

impl Bitmap {
    fn new(width: u32, height: u32) -> Result<Self> {
        let len = width as usize * height as usize * 4;
        // SAFETY: The returned bitmap is a writable, aligned 32bpp surface of exactly len bytes.
        unsafe {
            let dc = CreateCompatibleDC(null_mut());
            if dc.is_null() {
                return Err(failed("CreateCompatibleDC"));
            }
            let info = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: width as i32,
                    biHeight: -(height as i32),
                    biPlanes: 1,
                    biBitCount: 32,
                    biCompression: BI_RGB,
                    ..Default::default()
                },
                ..Default::default()
            };
            let mut data = null_mut();
            let bitmap = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &mut data, null_mut(), 0);
            if bitmap.is_null() {
                let error = failed("CreateDIBSection");
                DeleteDC(dc);
                return Err(error);
            }
            let previous = SelectObject(dc, bitmap);
            if previous.is_null() {
                let error = failed("SelectObject");
                DeleteObject(bitmap);
                DeleteDC(dc);
                return Err(error);
            }
            Ok(Self {
                dc,
                bitmap,
                previous,
                data,
                len,
            })
        }
    }

    fn copy(&mut self, pixels: &[u8]) {
        assert_eq!(self.len, pixels.len());
        // SAFETY: This bitmap has exactly len writable bytes; the input buffer is separate.
        unsafe {
            pixels
                .as_ptr()
                .copy_to_nonoverlapping(self.data.cast(), self.len);
        }
    }
}

impl Drop for Bitmap {
    fn drop(&mut self) {
        // SAFETY: All handles are owned by this thread. Deselect the bitmap before deleting it.
        unsafe {
            SelectObject(self.dc, self.previous);
            DeleteObject(self.bitmap);
            DeleteDC(self.dc);
        }
    }
}

pub(super) struct Presenter {
    surfaces: BTreeMap<String, Surface>,
    retry_at: BTreeMap<String, Instant>,
    report: WindowReporter,
}

impl Default for Presenter {
    fn default() -> Self {
        Self::with_window_events(Arc::new(|event| {
            tracing::info!(?event, "annotation overlay window");
        }))
    }
}

impl Presenter {
    pub fn with_window_events(report: WindowReporter) -> Self {
        // SAFETY: The presenter is constructed on its dedicated window thread.
        unsafe { SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2) };
        Self {
            surfaces: BTreeMap::new(),
            retry_at: BTreeMap::new(),
            report,
        }
    }

    pub fn retry_due(&self, now: Instant) -> bool {
        self.retry_at.values().any(|retry| now >= *retry)
    }

    pub fn present(&mut self, frames: &BTreeMap<String, Frame>) {
        self.surfaces.retain(|id, surface| {
            frames
                .get(id)
                .is_some_and(|f| f.monitor == surface.frame.monitor)
        });
        self.retry_at.retain(|id, _| frames.contains_key(id));
        let now = Instant::now();
        for (id, frame) in frames {
            if self.retry_at.get(id).is_some_and(|retry| now < *retry) {
                continue;
            }
            let result = if let Some(surface) = self.surfaces.get_mut(id) {
                surface.update(frame)
            } else {
                Surface::new(frame, self.report.clone()).map(|surface| {
                    self.surfaces.insert(id.clone(), surface);
                })
            };
            if let Err(error) = result {
                // Drop any stale surface and retry even if the cached pixels stay the same.
                self.surfaces.remove(id);
                if self
                    .retry_at
                    .insert(id.clone(), now + RETRY_DELAY)
                    .is_none()
                {
                    (self.report)(WindowEvent::Failed {
                        display: id.clone(),
                        error: error.to_string(),
                    });
                }
            } else {
                self.retry_at.remove(id);
            }
        }
    }

    pub fn poll(&self) {
        // SAFETY: Dispatch only messages for windows owned by this thread.
        unsafe {
            let mut message = MSG::default();
            while PeekMessageW(&mut message, null_mut(), 0, 0, PM_REMOVE) != 0 {
                DispatchMessageW(&message);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn window_is_layered_topmost_and_click_through() {
        for style in [
            WS_EX_TOPMOST,
            WS_EX_LAYERED,
            WS_EX_TRANSPARENT,
            WS_EX_NOACTIVATE,
            WS_EX_TOOLWINDOW,
        ] {
            assert_ne!(WINDOW_STYLES & style, 0);
        }
    }
}
