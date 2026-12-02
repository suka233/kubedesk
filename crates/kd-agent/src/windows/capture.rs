use kd_core::internal::{
    kd_capture::{
        self as capture, CaptureError, CaptureOptions, Capturer, DisplayInfo, Frame, FrameReceiver,
        FrameSender, LogicalPoint, PixelFormat, Point,
    },
    kd_input,
    kd_session::runtime::{DisplayMap, HostResources},
    native_resources_with_capture,
};
use std::{
    cell::RefCell,
    io,
    mem::size_of,
    ptr,
    rc::Rc,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};
use windows_sys::Win32::{
    Graphics::Gdi::*,
    UI::WindowsAndMessaging::{GetSystemMetrics, SM_CXSCREEN, SM_CYSCREEN, SetProcessDPIAware},
};

pub(crate) fn native_resources() -> kd_core::Result<HostResources> {
    let session = super::process::Token::current()?.session()?;
    let remote = super::process::active_session() != Some(session)
        && super::sessions::protocol_type(session)? == 2;
    if !remote {
        return kd_core::native_resources();
    }
    // SAFETY: configure the session helper before it creates capture and input resources.
    unsafe { SetProcessDPIAware() };
    let layout = Rc::new(RefCell::new(Vec::new()));
    let mut resources = native_resources_with_capture(Box::new(RdpCapture {
        layout: layout.clone(),
        worker: None,
    }))?;
    let map = DisplayMap::new(layout.borrow().clone())?;
    let input = |displays| -> kd_input::Result<Box<dyn kd_input::InputInjector>> {
        Ok(Box::new(kd_input::NativeInjector::with_physical_cursor(
            displays,
        )?))
    };
    resources.input =
        input(map.input_geometries()).map_err(kd_core::internal::kd_session::Error::from)?;
    resources.rebuild_input = Box::new(input);
    resources.cursor = capture::windows_cursor_source_with_layout(move |point| {
        layout
            .borrow()
            .iter()
            .find(|display| display.contains_pixel(point))
            .cloned()
    });
    Ok(resources)
}

struct RdpCapture {
    layout: Rc<RefCell<Vec<DisplayInfo>>>,
    worker: Option<(Arc<AtomicBool>, JoinHandle<()>)>,
}

impl Capturer for RdpCapture {
    fn displays(&self) -> capture::Result<Vec<DisplayInfo>> {
        let displays = desktop_displays()?;
        if *self.layout.borrow() != displays {
            tracing::info!(?displays, "RDP session display layout");
            self.layout.replace(displays.clone());
        }
        Ok(displays)
    }

    fn independent_display_capturer(&self) -> Option<Box<dyn Capturer>> {
        Some(Box::new(Self {
            layout: self.layout.clone(),
            worker: None,
        }))
    }

    fn start(&mut self, id: &str, options: CaptureOptions) -> capture::Result<FrameReceiver> {
        options.validate()?;
        self.stop()?;
        let monitor = self
            .layout
            .borrow()
            .iter()
            .find(|display| display.id == id)
            .cloned()
            .ok_or_else(|| CaptureError::DisplayNotFound(id.into()))?;
        let (send, receive) = capture::frame_channel();
        let stop = Arc::new(AtomicBool::new(false));
        let stopped = stop.clone();
        let worker = thread::Builder::new()
            .name("rdp.capture".into())
            .spawn(move || run_gdi(monitor, options.target_fps.min(15), &send, &stopped))
            .map_err(platform)?;
        self.worker = Some((stop, worker));
        Ok(receive)
    }

    fn stop(&mut self) -> capture::Result<()> {
        if let Some((stop, worker)) = self.worker.take() {
            stop.store(true, Ordering::Release);
            worker.thread().unpark();
            worker.join().map_err(|_| {
                CaptureError::Platform("RDP capture worker exited unexpectedly".into())
            })?;
        }
        Ok(())
    }
}

impl Drop for RdpCapture {
    fn drop(&mut self) {
        let _ = self.stop();
    }
}

fn desktop_displays() -> capture::Result<Vec<DisplayInfo>> {
    let mut displays = Vec::new();
    for index in 0.. {
        let mut device = DISPLAY_DEVICEW {
            cb: size_of::<DISPLAY_DEVICEW>() as u32,
            ..Default::default()
        };
        // SAFETY: a null device enumerates adapters in the helper's own Windows session.
        if unsafe { EnumDisplayDevicesW(ptr::null(), index, &mut device, 0) } == 0 {
            break;
        }
        if device.StateFlags & DISPLAY_DEVICE_ATTACHED_TO_DESKTOP == 0
            || device.StateFlags & DISPLAY_DEVICE_MIRRORING_DRIVER != 0
        {
            continue;
        }
        let mut mode = DEVMODEW {
            dmSize: size_of::<DEVMODEW>() as u16,
            ..Default::default()
        };
        // SAFETY: the device name is terminated and the output mode is correctly sized.
        if unsafe {
            EnumDisplaySettingsW(device.DeviceName.as_ptr(), ENUM_CURRENT_SETTINGS, &mut mode)
        } == 0
        {
            return Err(platform(io::Error::last_os_error()));
        }
        // SAFETY: querying the current settings for a display initializes its position.
        let origin = unsafe { mode.Anonymous1.Anonymous2.dmPosition };
        let text = |value: &[u16]| {
            String::from_utf16_lossy(value.split(|&unit| unit == 0).next().unwrap_or_default())
        };
        let id = text(&device.DeviceName);
        let mut name = text(&device.DeviceString);
        if name.is_empty() {
            name.clone_from(&id);
        }
        displays.push(DisplayInfo {
            id,
            name,
            width: mode.dmPelsWidth,
            height: mode.dmPelsHeight,
            position_pixels: Point {
                x: origin.x,
                y: origin.y,
            },
            position_points: LogicalPoint {
                x: f64::from(origin.x),
                y: f64::from(origin.y),
            },
            scale_factor: 1.0,
            is_primary: device.StateFlags & DISPLAY_DEVICE_PRIMARY_DEVICE != 0,
            is_virtual: false,
        });
    }
    if displays.is_empty() {
        // Some remote display drivers only expose the primary through user32.
        // The screen DC and this metric query are both local to the input desktop.
        // SAFETY: system metric queries accept scalar indices only.
        let (width, height) =
            unsafe { (GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)) };
        if width <= 0 || height <= 0 {
            return Err(CaptureError::Platform(
                "RDP desktop has no active displays".into(),
            ));
        }
        displays.push(DisplayInfo {
            id: "rdp-primary".into(),
            name: "RDP display".into(),
            width: width as u32,
            height: height as u32,
            position_pixels: Point::default(),
            position_points: LogicalPoint::default(),
            scale_factor: 1.0,
            is_primary: true,
            is_virtual: false,
        });
    }
    displays.sort_by(|left, right| {
        right
            .is_primary
            .cmp(&left.is_primary)
            .then_with(|| left.id.cmp(&right.id))
    });
    Ok(displays)
}

fn run_gdi(monitor: DisplayInfo, fps: u32, sender: &FrameSender, stop: &AtomicBool) {
    let interval = Duration::from_secs_f64(1.0 / f64::from(fps));
    let mut failures = 0;
    let mut first_frame = true;
    while !stop.load(Ordering::Acquire) && !sender.is_closed() {
        let next = Instant::now() + interval;
        let result = grab(&monitor);
        match result {
            Ok(frame) => {
                if first_frame {
                    tracing::info!(
                        display_id = %monitor.id, width = frame.width, height = frame.height,
                        x = monitor.position_pixels.x, y = monitor.position_pixels.y,
                        backend = "gdi", fps, cursor = "separate", "RDP capture first frame"
                    );
                    first_frame = false;
                }
                failures = 0;
                sender.send(frame);
            }
            Err(error) => {
                failures += 1;
                if failures >= fps {
                    tracing::warn!(%error, "RDP GDI capture has no frames");
                    return;
                }
            }
        }
        thread::park_timeout(next.saturating_duration_since(Instant::now()));
    }
}

fn platform(error: io::Error) -> CaptureError {
    CaptureError::Platform(error.to_string())
}

fn grab(display: &DisplayInfo) -> capture::Result<Frame> {
    let _desktop = kd_input::switch_to_input_desktop()
        .map_err(|error| CaptureError::Platform(error.to_string()))?;
    let size = u64::from(display.width) * u64::from(display.height) * 4;
    if size == 0 || size > 128 * 1024 * 1024 {
        return Err(CaptureError::InvalidInput(
            "invalid GDI capture geometry".into(),
        ));
    }
    let width = display.width as i32;
    let height = display.height as i32;
    let info = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: width,
            biHeight: -height,
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB,
            ..Default::default()
        },
        ..Default::default()
    };
    let mut pixels = ptr::null_mut();
    // SAFETY: all GDI objects are local to this thread and released before detaching.
    let data = unsafe {
        let screen = GetDC(ptr::null_mut());
        if screen.is_null() {
            return Err(platform(io::Error::last_os_error()));
        }
        let output = CreateCompatibleDC(screen);
        let result = if output.is_null() {
            Err(io::Error::last_os_error())
        } else {
            let bitmap = CreateDIBSection(
                screen,
                &info,
                DIB_RGB_COLORS,
                &mut pixels,
                ptr::null_mut(),
                0,
            );
            let result = if bitmap.is_null() || pixels.is_null() {
                Err(io::Error::last_os_error())
            } else {
                let previous = SelectObject(output, bitmap);
                if previous.is_null() || previous as isize == -1 {
                    Err(io::Error::last_os_error())
                } else {
                    let copied = BitBlt(
                        output,
                        0,
                        0,
                        width,
                        height,
                        screen,
                        display.position_pixels.x,
                        display.position_pixels.y,
                        // The RDP compositor can expose layered cursor pixels
                        // to CAPTUREBLT. Cursor shape and position travel separately.
                        SRCCOPY,
                    ) != 0
                        && GdiFlush() != 0;
                    let result = if copied {
                        // The top-down, 32-bit DIB has a packed row stride of width * 4 bytes.
                        Ok(std::slice::from_raw_parts(pixels.cast(), size as usize).to_vec())
                    } else {
                        Err(io::Error::last_os_error())
                    };
                    SelectObject(output, previous);
                    result
                }
            };
            if !bitmap.is_null() {
                DeleteObject(bitmap);
            }
            DeleteDC(output);
            result
        };
        ReleaseDC(ptr::null_mut(), screen);
        result.map_err(platform)?
    };
    Ok(Frame {
        width: display.width,
        height: display.height,
        stride: display.width as usize * 4,
        format: PixelFormat::Bgra,
        data: data.into(),
        timestamp: Instant::now(),
        dirty_rects: None,
    })
}
