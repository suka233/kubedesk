//! Windows desktop access hook. Capture implementations remain behind the factories.

mod cursor;
mod desktop;
mod texture;
pub mod virtual_display;
mod window;

pub(crate) use cursor::{WindowsCursorSource, shared_cursor};
pub use desktop::InputDesktopGuard;
pub use texture::BgraTextureUploader;
pub(crate) use window::window_capture_supported;
pub use window::windows_first_window_frame;

use crate::{cursor::blend_cursor, rotation::Rotation, *};
use ::windows::{
    Win32::{
        Devices::Display::{
            DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME, DISPLAYCONFIG_DEVICE_INFO_HEADER,
            DISPLAYCONFIG_MODE_INFO, DISPLAYCONFIG_PATH_INFO, DISPLAYCONFIG_TARGET_DEVICE_NAME,
            DisplayConfigGetDeviceInfo, GetDisplayConfigBufferSizes, QDC_ONLY_ACTIVE_PATHS,
            QueryDisplayConfig,
        },
        Foundation::{ERROR_SUCCESS, FreeLibrary, HMODULE, RECT},
        Graphics::{
            Direct3D11::*,
            Dxgi::{Common::*, *},
            Gdi::*,
        },
        System::LibraryLoader::{GetProcAddress, LoadLibraryW},
    },
    core::{Interface, PCWSTR, s, w},
};
use std::{
    collections::HashMap,
    mem::size_of,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
        mpsc,
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

fn platform(error: ::windows::core::Error) -> CaptureError {
    CaptureError::Platform(error.to_string())
}

fn wide(value: &[u16]) -> String {
    String::from_utf16_lossy(&value[..value.iter().position(|c| *c == 0).unwrap_or(value.len())])
}

fn friendly_monitor_names() -> HashMap<String, String> {
    let mut path_count = 0;
    let mut mode_count = 0;
    // SAFETY: The counts are writable and the flags request active paths only.
    let status = unsafe {
        GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &mut path_count, &mut mode_count)
    };
    if status != ERROR_SUCCESS || path_count == 0 {
        return HashMap::new();
    }
    let mut paths = vec![DISPLAYCONFIG_PATH_INFO::default(); path_count as usize];
    let mut modes = vec![DISPLAYCONFIG_MODE_INFO::default(); mode_count as usize];
    // SAFETY: The arrays have the advertised capacities; active paths do not use a topology ID.
    let status = unsafe {
        QueryDisplayConfig(
            QDC_ONLY_ACTIVE_PATHS,
            &mut path_count,
            paths.as_mut_ptr(),
            &mut mode_count,
            modes.as_mut_ptr(),
            None,
        )
    };
    if status != ERROR_SUCCESS {
        return HashMap::new();
    }
    paths
        .into_iter()
        .take(path_count as usize)
        .filter_map(|path| {
            let mut monitor = DISPLAYCONFIG_TARGET_DEVICE_NAME {
                header: DISPLAYCONFIG_DEVICE_INFO_HEADER {
                    r#type: DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME,
                    size: size_of::<DISPLAYCONFIG_TARGET_DEVICE_NAME>() as u32,
                    adapterId: path.targetInfo.adapterId,
                    id: path.targetInfo.id,
                },
                ..Default::default()
            };
            let packet = (&raw mut monitor).cast::<DISPLAYCONFIG_DEVICE_INFO_HEADER>();
            // SAFETY: The header is first, and the pointer covers the entire writable request.
            if unsafe { DisplayConfigGetDeviceInfo(packet) } != 0 {
                return None;
            }
            let path = wide(&monitor.monitorDevicePath);
            let name = wide(&monitor.monitorFriendlyDeviceName);
            (!path.is_empty() && !name.trim().is_empty()).then(|| (path.to_ascii_lowercase(), name))
        })
        .collect()
}

struct Display {
    info: DisplayInfo,
    supports_144_hz: bool,
    adapter: IDXGIAdapter1,
    output: IDXGIOutput,
    rotation: Rotation,
}

fn monitor_scale(monitor: HMONITOR) -> f64 {
    // The optional Windows 8.1 export avoids DPI-awareness virtualization and
    // does not introduce a mandatory import beyond the DXGI 1.2 baseline.
    // SAFETY: The system library remains loaded until the procedure has returned.
    if let Ok(library) = unsafe { LoadLibraryW(w!("shcore.dll")) } {
        // SAFETY: The loaded module owns the export for the duration of the call.
        let function = unsafe { GetProcAddress(library, s!("GetScaleFactorForMonitor")) };
        let mut scale = 100_i32;
        let success = if let Some(function) = function {
            type GetScale =
                unsafe extern "system" fn(HMONITOR, *mut i32) -> ::windows::core::HRESULT;
            // SAFETY: The resolved function has the documented GetScaleFactorForMonitor ABI.
            let function: GetScale = unsafe { std::mem::transmute(function) };
            // SAFETY: The output points to a writable DEVICE_SCALE_FACTOR integer.
            unsafe { function(monitor, &mut scale) }.is_ok()
        } else {
            false
        };
        // SAFETY: No procedure pointer is used after this owned module is released.
        let _ = unsafe { FreeLibrary(library) };
        if success && scale > 0 {
            return f64::from(scale) / 100.0;
        }
    }
    // SAFETY: Acquire and release a borrowed screen DC on the same thread.
    let dpi = unsafe {
        let dc = GetDC(None);
        if dc.is_invalid() {
            return 1.0;
        }
        let dpi = GetDeviceCaps(Some(dc), LOGPIXELSX);
        ReleaseDC(None, dc);
        dpi
    };
    f64::from(dpi.max(96)) / 96.0
}

fn enumerate() -> Result<Vec<Display>> {
    // SAFETY: The requested COM interface is the DXGI 1.1 factory supported by the backend.
    let factory: IDXGIFactory1 = unsafe { CreateDXGIFactory1() }.map_err(platform)?;
    let mut displays = Vec::new();
    for adapter_index in 0.. {
        // SAFETY: Enumeration returns an owned adapter or the end-of-list error.
        let adapter = match unsafe { factory.EnumAdapters1(adapter_index) } {
            Ok(adapter) => adapter,
            Err(error) if error.code() == DXGI_ERROR_NOT_FOUND => break,
            Err(error) => return Err(platform(error)),
        };
        for output_index in 0.. {
            // SAFETY: The adapter owns the output enumeration.
            let output = match unsafe { adapter.EnumOutputs(output_index) } {
                Ok(output) => output,
                Err(error) if error.code() == DXGI_ERROR_NOT_FOUND => break,
                Err(error) => return Err(platform(error)),
            };
            // SAFETY: output is an owned valid DXGI output.
            let description = unsafe { output.GetDesc() }.map_err(platform)?;
            if !description.AttachedToDesktop.as_bool() {
                continue;
            }
            let mut monitor = DISPLAY_DEVICEW {
                cb: size_of::<DISPLAY_DEVICEW>() as u32,
                ..Default::default()
            };
            // EDD_GET_DEVICE_INTERFACE_NAME = 1, available since Windows 2000.
            // SAFETY: DeviceName is terminated by DXGI; monitor.cb matches its output allocation.
            let found_monitor = unsafe {
                EnumDisplayDevicesW(PCWSTR(description.DeviceName.as_ptr()), 0, &mut monitor, 1)
            }
            .as_bool();
            let mut mode = DEVMODEW {
                dmSize: size_of::<DEVMODEW>() as u16,
                ..Default::default()
            };
            // SAFETY: mode is a correctly sized output for the current display settings.
            let physical = unsafe {
                EnumDisplaySettingsExW(
                    PCWSTR(description.DeviceName.as_ptr()),
                    ENUM_CURRENT_SETTINGS,
                    &mut mode,
                    ENUM_DISPLAY_SETTINGS_FLAGS(0),
                )
            }
            .as_bool();
            let bounds = description.DesktopCoordinates;
            let (width, height, position_pixels) = if physical {
                // SAFETY: EnumDisplaySettingsExW initializes the display arm of DEVMODEW.
                let position = unsafe { mode.Anonymous1.Anonymous2.dmPosition };
                (
                    mode.dmPelsWidth,
                    mode.dmPelsHeight,
                    Point {
                        x: position.x,
                        y: position.y,
                    },
                )
            } else {
                (
                    (bounds.right - bounds.left) as u32,
                    (bounds.bottom - bounds.top) as u32,
                    Point {
                        x: bounds.left,
                        y: bounds.top,
                    },
                )
            };
            let name = if found_monitor {
                wide(&monitor.DeviceString)
            } else {
                wide(&description.DeviceName)
            };
            let device_id = if found_monitor {
                wide(&monitor.DeviceID)
            } else {
                String::new()
            };
            let id = if device_id.is_empty() {
                wide(&description.DeviceName)
            } else {
                device_id
            };
            // EDID manufacturer and product IDs of the indirect driver's four connectors.
            let supports_144_hz = id.split('#').nth(1).is_some_and(|model| {
                ["KDX0001", "KDX0002", "KDX0003", "KDX0004"]
                    .iter()
                    .any(|known| model.eq_ignore_ascii_case(known))
            });
            let scale_factor = monitor_scale(description.Monitor);
            let rotation = match description.Rotation {
                DXGI_MODE_ROTATION_ROTATE90 => Rotation::Clockwise90,
                DXGI_MODE_ROTATION_ROTATE180 => Rotation::Clockwise180,
                DXGI_MODE_ROTATION_ROTATE270 => Rotation::Clockwise270,
                _ => Rotation::Identity,
            };
            displays.push(Display {
                info: DisplayInfo {
                    id,
                    name,
                    width,
                    height,
                    scale_factor,
                    position_pixels,
                    position_points: LogicalPoint {
                        x: f64::from(position_pixels.x) / scale_factor,
                        y: f64::from(position_pixels.y) / scale_factor,
                    },
                    is_primary: position_pixels == Point::default(),
                    is_virtual: false,
                },
                supports_144_hz,
                adapter: adapter.clone(),
                output,
                rotation,
            });
        }
    }
    Ok(displays)
}

use crate::worker::Worker;

static STALLED_WINDOWS: Mutex<Vec<JoinHandle<()>>> = Mutex::new(Vec::new());
const MAX_ACQUIRE_WAIT: Duration = Duration::from_millis(100);

#[derive(Default)]
pub(crate) struct WindowsCapturer {
    worker: Option<(Worker, bool)>,
}

impl Capturer for WindowsCapturer {
    fn display_capture_factory(&self) -> Option<crate::DisplayCaptureFactory> {
        Some(Box::new(|| Box::<Self>::default()))
    }

    fn display_inventory_factory(&self) -> Option<crate::DisplayCaptureFactory> {
        self.display_capture_factory()
    }

    fn displays(&self) -> Result<Vec<DisplayInfo>> {
        virtual_display::start_console_worker();
        let displays = enumerate()?;
        let names = friendly_monitor_names();
        Ok(displays
            .into_iter()
            .map(|display| {
                let mut info = display.info;
                if let Some(name) = names.get(&info.id.to_ascii_lowercase()) {
                    info.name.clone_from(name);
                }
                info
            })
            .collect())
    }

    fn independent_display_capturer(&self) -> Option<Box<dyn Capturer>> {
        Some(Box::<Self>::default())
    }

    fn start(&mut self, display_id: &str, options: CaptureOptions) -> Result<FrameReceiver> {
        let id = display_id.to_owned();
        self.start_worker(options, false, move |stopped, sender, ready| {
            run(id, options, stopped, sender, ready);
        })
    }

    fn start_window(
        &mut self,
        window: WindowTarget,
        options: CaptureOptions,
    ) -> Result<FrameReceiver> {
        self.start_worker(options, true, move |stopped, sender, ready| {
            window::run(window, options, stopped, sender, ready);
        })
    }

    fn stop(&mut self) -> Result<()> {
        if let Some((worker, window)) = self.worker.take()
            && let Some(detached) = worker.stop()?
            && window
        {
            STALLED_WINDOWS
                .lock()
                .expect("stalled capture workers")
                .push(detached);
        }
        Ok(())
    }
}

impl WindowsCapturer {
    fn start_worker(
        &mut self,
        options: CaptureOptions,
        window: bool,
        run: impl FnOnce(Arc<AtomicBool>, FrameSender, mpsc::SyncSender<Result<()>>) + Send + 'static,
    ) -> Result<FrameReceiver> {
        options.validate()?;
        self.stop()?;
        if window {
            let mut stalled = STALLED_WINDOWS.lock().expect("stalled capture workers");
            stalled.retain(|worker| !worker.is_finished());
            if stalled.len() >= 2 {
                return Err(CaptureError::Timeout(
                    "waiting for stalled window capture workers",
                ));
            }
        }
        let (worker, receiver, started) = Worker::spawn(run)?;
        self.worker = Some((worker, window));
        match started.recv_timeout(Duration::from_secs(10)) {
            Ok(Ok(())) => Ok(receiver),
            Ok(Err(error)) => {
                self.stop()?;
                Err(error)
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {
                self.stop()?;
                Err(CaptureError::Timeout("starting Windows capture"))
            }
            Err(mpsc::RecvTimeoutError::Disconnected) => {
                self.stop()?;
                Err(CaptureError::Platform(
                    "capture worker exited during startup".into(),
                ))
            }
        }
    }
}

impl Drop for WindowsCapturer {
    fn drop(&mut self) {
        let _ = self.stop();
    }
}

fn create(id: &str) -> Result<Duplication> {
    let display = enumerate()?
        .into_iter()
        .find(|display| display.info.id == id)
        .ok_or_else(|| CaptureError::DisplayNotFound(id.into()))?;
    Duplication::new(display).map_err(platform)
}

fn run(
    id: String,
    options: CaptureOptions,
    stop: Arc<AtomicBool>,
    sender: FrameSender,
    ready: mpsc::SyncSender<Result<()>>,
) {
    // The guard predates all DXGI objects, so they are destroyed before detaching.
    let mut desktop = InputDesktopGuard::attach_current_thread().ok();
    let initial = match create(&id) {
        Ok(duplication) => duplication,
        Err(error) => {
            let _ = ready.send(Err(error));
            return;
        }
    };
    // The virtual display driver can advertise a 144 Hz mode. Keep the
    // ordinary capture limit when the selected output is below that rate.
    let fps_limit = if initial.display.supports_144_hz {
        144
    } else {
        120
    };
    let mut duplication = Some(initial);
    let _ = ready.send(Ok(()));
    let mut fps = options.target_fps.min(fps_limit);
    let mut interval = Duration::from_secs(1) / fps;
    let mut deadline = Instant::now();
    let mut native_failed = false;
    while !stop.load(Ordering::Acquire) && !sender.is_closed() {
        if duplication.is_none() {
            if let Some(desktop) = &mut desktop {
                if let Err(error) = desktop.refresh() {
                    tracing::debug!(%error, "input desktop is unavailable");
                }
            } else {
                desktop = InputDesktopGuard::attach_current_thread().ok();
            }
            match create(&id) {
                Ok(current) => duplication = Some(current),
                Err(error) => {
                    tracing::debug!(%error, "waiting to recreate desktop duplication");
                    thread::park_timeout(Duration::from_millis(250));
                    continue;
                }
            }
        }
        let demand = sender.demand();
        let target = match demand.target_fps {
            0 => options.target_fps.min(fps_limit),
            fps => fps.min(fps_limit),
        };
        let now = Instant::now();
        if target != fps {
            fps = target;
            interval = Duration::from_secs(1) / fps;
            deadline = now;
        }
        deadline = next_deadline(deadline, now, interval);
        match duplication
            .as_mut()
            .expect("duplication was created above")
            .next(
                deadline,
                options.show_cursor,
                demand.accepts_native,
                &mut native_failed,
                sender.timing_enabled(),
            ) {
            Ok(Some((frame, timing))) => {
                sender.send_with_timing(frame, timing);
            }
            Ok(None) => {}
            Err(error)
                if matches!(
                    error.code(),
                    DXGI_ERROR_ACCESS_LOST
                        | DXGI_ERROR_DEVICE_REMOVED
                        | DXGI_ERROR_DEVICE_RESET
                        | DXGI_ERROR_ACCESS_DENIED
                ) =>
            {
                tracing::debug!(%error, "recreating desktop duplication");
                duplication.take();
            }
            Err(error) => {
                tracing::error!(%error, "desktop duplication failed");
                break;
            }
        }
        while !stop.load(Ordering::Acquire) {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                break;
            }
            thread::sleep(remaining.min(MAX_ACQUIRE_WAIT));
        }
    }
}

fn next_deadline(previous: Instant, now: Instant, interval: Duration) -> Instant {
    let elapsed = now.saturating_duration_since(previous);
    let phase = (elapsed.as_nanos() % interval.as_nanos()) as u64;
    now.max(previous) + interval - Duration::from_nanos(phase)
}

struct Duplication {
    display: Display,
    device: ID3D11Device,
    context: ID3D11DeviceContext,
    duplication: IDXGIOutputDuplication,
    staging: Option<ID3D11Texture2D>,
    dimensions: (u32, u32),
    native_device: bool,
    last_native: Option<ID3D11Texture2D>,
    first: bool,
    previous_cursor: Option<Rect>,
    pointer_separate: bool,
    cursor: WindowsCursorSource,
}

struct Acquired<'a>(Option<&'a IDXGIOutputDuplication>);
impl Acquired<'_> {
    fn release(mut self) -> ::windows::core::Result<()> {
        // SAFETY: This guard owns one successful acquisition.
        unsafe { self.0.take().expect("acquired frame").ReleaseFrame() }
    }
}
impl Drop for Acquired<'_> {
    fn drop(&mut self) {
        // SAFETY: Constructed only after AcquireNextFrame succeeds, released exactly once.
        if let Some(output) = self.0.take() {
            let _ = unsafe { output.ReleaseFrame() };
        }
    }
}

struct Mapped<'a> {
    context: &'a ID3D11DeviceContext,
    texture: &'a ID3D11Texture2D,
}
impl Drop for Mapped<'_> {
    fn drop(&mut self) {
        // SAFETY: The mapped staging texture remains live and maps subresource zero only.
        unsafe {
            self.context.Unmap(self.texture, 0);
        }
    }
}

impl Duplication {
    fn new(display: Display) -> ::windows::core::Result<Self> {
        let output: IDXGIOutput1 = display.output.cast()?;
        let open = |(device, context): (ID3D11Device, ID3D11DeviceContext)| {
            // SAFETY: The device was created on this output's owning adapter.
            unsafe { output.DuplicateOutput(&device) }
                .map(|duplication| (device, context, duplication))
        };
        let (device, context, duplication, native_device) = match texture::video_device(Some(
            &display.adapter,
        ))
        .and_then(open)
        {
            Ok((device, context, duplication)) => (device, context, duplication, true),
            Err(error) => {
                tracing::debug!(%error, "D3D11 video device unavailable for desktop duplication");
                let (device, context, duplication) =
                    texture::device(Some(&display.adapter), D3D11_CREATE_DEVICE_BGRA_SUPPORT)
                        .and_then(open)?;
                (device, context, duplication, false)
            }
        };
        Ok(Self {
            display,
            device,
            context,
            duplication,
            staging: None,
            dimensions: (0, 0),
            native_device,
            last_native: None,
            first: true,
            previous_cursor: None,
            pointer_separate: false,
            cursor: WindowsCursorSource::default(),
        })
    }

    fn next(
        &mut self,
        deadline: Instant,
        show_cursor: bool,
        accepts_native: bool,
        native_failed: &mut bool,
        measured: bool,
    ) -> ::windows::core::Result<Option<(Frame, Option<DxgiCaptureTiming>)>> {
        let acquiring = measured.then(Instant::now);
        // Re-emit the retained desktop if the encoder withdrew native demand on
        // a static screen. DXGI won't necessarily produce another image for us.
        if !accepts_native && let Some(texture) = self.last_native.take() {
            let timestamp = Instant::now();
            let started = measured.then(Instant::now);
            let desc = texture::description(&texture);
            self.copy_to_staging(&texture, desc)?;
            let timing = DxgiCaptureTiming {
                staging_copy_us: micros_since(started),
                ..Default::default()
            };
            return self
                .read_staging(timestamp, None, show_cursor, measured.then_some(timing))
                .map(Some);
        }

        // Keep the acquisition until metadata and the surface copy are queued.
        // A mouse-only update must not consume the desktop's whole capture slot.
        let output = self.duplication.clone();
        let (acquired, info, resource, has_image) = loop {
            let mut info = DXGI_OUTDUPL_FRAME_INFO::default();
            let mut resource = None;
            let wait = deadline
                .saturating_duration_since(Instant::now())
                .min(MAX_ACQUIRE_WAIT);
            // SAFETY: Both outputs are valid; the finite timeout keeps stop responsive.
            match unsafe {
                output.AcquireNextFrame(wait.as_millis() as u32, &mut info, &mut resource)
            } {
                Err(error) if error.code() == DXGI_ERROR_WAIT_TIMEOUT => return Ok(None),
                result => result?,
            }
            let acquired = Acquired(Some(&output));
            if info.LastMouseUpdateTime != 0 {
                self.pointer_separate = info.PointerPosition.Visible.as_bool();
            }
            let has_image = info.AccumulatedFrames > 0 || info.LastPresentTime != 0;
            if has_image || (show_cursor && self.staging.is_some()) {
                break (acquired, info, resource, has_image);
            }
            acquired.release()?;
            if Instant::now() >= deadline {
                return Ok(None);
            }
        };
        let acquire_wait_us = acquiring.map_or(0, |start| start.elapsed().as_micros() as u64);
        tracing::trace!(
            accumulated_frames = info.AccumulatedFrames,
            "DXGI capture update"
        );
        if info.AccumulatedFrames > 1 {
            tracing::debug!(
                accumulated_frames = info.AccumulatedFrames,
                "DXGI combined desktop updates"
            );
        }
        let timestamp = Instant::now();
        let mut timing = DxgiCaptureTiming {
            acquire_wait_us,
            ..Default::default()
        };
        let dirty = if has_image {
            let texture: ID3D11Texture2D = resource
                .ok_or_else(::windows::core::Error::from_thread)?
                .cast()?;
            let desc = texture::description(&texture);
            let dirty = metadata(
                &output,
                info.TotalMetadataBufferSize,
                desc.Width,
                desc.Height,
            )?;
            if accepts_native
                && !*native_failed
                && self.native_device
                && !show_cursor
                && matches!(self.display.rotation, Rotation::Identity)
            {
                match texture::copy_for_consumer(&self.device, &self.context, &texture, desc) {
                    Ok(texture) => {
                        acquired.release()?;
                        self.last_native = Some(texture.clone());
                        let dirty_rects =
                            (!std::mem::replace(&mut self.first, false)).then_some(dirty);
                        return Ok(Some((
                            Frame {
                                cpu: CpuFrame {
                                    width: desc.Width,
                                    height: desc.Height,
                                    stride: desc.Width as usize * 4,
                                    format: PixelFormat::Bgra,
                                    data: Default::default(),
                                    timestamp,
                                    dirty_rects,
                                },
                                native: Some(NativeFrame::D3d11(texture)),
                            },
                            measured.then_some(timing),
                        )));
                    }
                    Err(error) => {
                        *native_failed = true;
                        tracing::warn!(%error, "D3D11 desktop copy failed; using CPU capture frames");
                    }
                }
            }
            self.last_native = None;
            let copying = measured.then(Instant::now);
            self.copy_to_staging(&texture, desc)?;
            timing.staging_copy_us = micros_since(copying);
            Some(dirty)
        } else {
            Some(Vec::new())
        };
        acquired.release()?;
        self.read_staging(timestamp, dirty, show_cursor, measured.then_some(timing))
            .map(Some)
    }

    fn copy_to_staging(
        &mut self,
        texture: &ID3D11Texture2D,
        mut description: D3D11_TEXTURE2D_DESC,
    ) -> ::windows::core::Result<()> {
        let raw_dimensions = (description.Width, description.Height);
        if self.staging.is_none() || self.dimensions != raw_dimensions {
            description.Usage = D3D11_USAGE_STAGING;
            description.BindFlags = 0;
            description.CPUAccessFlags = D3D11_CPU_ACCESS_READ.0 as u32;
            description.MiscFlags = 0;
            let mut staging = None;
            // SAFETY: Staging retains the acquired dimensions/format and is CPU-read only.
            unsafe {
                self.device
                    .CreateTexture2D(&description, None, Some(&mut staging))?;
            }
            self.staging = staging;
            self.dimensions = raw_dimensions;
        }
        let staging = self
            .staging
            .as_ref()
            .ok_or_else(::windows::core::Error::from_thread)?;
        // SAFETY: Source and staging have matching descriptions; neither is mapped.
        unsafe {
            self.context.CopyResource(staging, texture);
        }
        Ok(())
    }

    fn read_staging(
        &mut self,
        timestamp: Instant,
        dirty: Option<Vec<Rect>>,
        show_cursor: bool,
        mut timing: Option<DxgiCaptureTiming>,
    ) -> ::windows::core::Result<(Frame, Option<DxgiCaptureTiming>)> {
        let staging = self.staging.as_ref().expect("copied staging texture");
        let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
        let mapping_started = timing.as_ref().map(|_| Instant::now());
        // SAFETY: The staging texture permits CPU reads; mapped is a valid output.
        unsafe {
            self.context
                .Map(staging, 0, D3D11_MAP_READ, 0, Some(&mut mapped))?;
        }
        let cpu_started = timing.as_ref().map(|_| Instant::now());
        let mapping = Mapped {
            context: &self.context,
            texture: staging,
        };
        let (raw_width, raw_height) = self.dimensions;
        let stride = raw_width as usize * 4;
        if mapped.pData.is_null() || (mapped.RowPitch as usize) < stride {
            return Err(::windows::core::Error::from_hresult(
                ::windows::Win32::Foundation::E_FAIL,
            ));
        }
        let mut pixels = vec![0_u8; stride * raw_height as usize];
        for row in 0..raw_height as usize {
            // SAFETY: The mapped row pitch covers the requested BGRA width and
            // pixels has exactly raw_height packed destination rows.
            unsafe {
                std::ptr::copy_nonoverlapping(
                    mapped
                        .pData
                        .cast::<u8>()
                        .add(row * mapped.RowPitch as usize),
                    pixels.as_mut_ptr().add(row * stride),
                    stride,
                );
            }
        }
        drop(mapping);
        // Desktop alpha is not defined by DXGI; the desktop itself is opaque.
        for pixel in pixels.chunks_exact_mut(4) {
            pixel[3] = 255;
        }
        let complete = dirty.is_none();
        let mut dirty = dirty.unwrap_or_default();
        let (width, height) = self.display.rotation.dimensions(raw_width, raw_height);
        pixels = self.display.rotation.pixels(pixels, raw_width, raw_height);
        for rect in &mut dirty {
            *rect = self.display.rotation.rect(*rect, raw_width, raw_height);
        }
        if show_cursor {
            // Previous cursor pixels must be refreshed even when only the pointer moved.
            if let Some(previous) = self.previous_cursor.take() {
                dirty.push(previous);
            }
            if self.pointer_separate {
                match self.cursor.snapshot() {
                    Ok((shape, position, true)) => {
                        let left =
                            position.x - self.display.info.position_pixels.x - shape.hotspot.x;
                        let top =
                            position.y - self.display.info.position_pixels.y - shape.hotspot.y;
                        blend_cursor(&mut pixels, width, height, &shape, left, top);
                        let rect = Rect {
                            x: left,
                            y: top,
                            width: shape.width,
                            height: shape.height,
                        };
                        self.previous_cursor = Some(rect);
                        dirty.push(rect);
                    }
                    Ok(_) => {}
                    Err(error) => tracing::debug!(%error, "cursor overlay unavailable"),
                }
            }
        }
        let dirty_rects = if self.first || complete {
            None
        } else {
            Some(merge_dirty_rects(dirty, width, height))
        };
        self.first = false;
        let frame = CpuFrame {
            width,
            height,
            stride: width as usize * 4,
            format: PixelFormat::Bgra,
            data: pixels.into(),
            timestamp,
            dirty_rects,
        };
        if let (Some(timing), Some((mapping, cpu))) =
            (&mut timing, mapping_started.zip(cpu_started))
        {
            timing.map_us = cpu.duration_since(mapping).as_micros() as u64;
            timing.cpu_and_pointer_us = cpu.elapsed().as_micros() as u64;
        }
        Ok((frame.into(), timing))
    }
}

fn micros_since(start: Option<Instant>) -> u64 {
    start.map_or(0, |start| start.elapsed().as_micros() as u64)
}

fn rect(rect: RECT) -> Rect {
    Rect {
        x: rect.left,
        y: rect.top,
        width: (rect.right - rect.left).max(0) as u32,
        height: (rect.bottom - rect.top).max(0) as u32,
    }
}

fn metadata(
    duplication: &IDXGIOutputDuplication,
    size: u32,
    width: u32,
    height: u32,
) -> ::windows::core::Result<Vec<Rect>> {
    if size == 0 {
        return Ok(Vec::new());
    }
    let mut required = 0;
    let mut moves = vec![
        DXGI_OUTDUPL_MOVE_RECT::default();
        (size as usize).div_ceil(size_of::<DXGI_OUTDUPL_MOVE_RECT>())
    ];
    // SAFETY: Typed allocations ensure alignment and at least size writable bytes.
    unsafe {
        duplication.GetFrameMoveRects(size, moves.as_mut_ptr(), &mut required)?;
    }
    moves.truncate(required as usize / size_of::<DXGI_OUTDUPL_MOVE_RECT>());
    let moves: Vec<_> = moves
        .into_iter()
        .map(|region| MoveRect {
            source: Point {
                x: region.SourcePoint.x,
                y: region.SourcePoint.y,
            },
            destination: rect(region.DestinationRect),
        })
        .collect();
    let mut dirty = move_rects_to_dirty(&moves, width, height);
    let mut regions = vec![RECT::default(); (size as usize).div_ceil(size_of::<RECT>())];
    // SAFETY: The allocation has at least size bytes and correct RECT alignment.
    unsafe {
        duplication.GetFrameDirtyRects(size, regions.as_mut_ptr(), &mut required)?;
    }
    regions.truncate(required as usize / size_of::<RECT>());
    dirty.extend(regions.into_iter().map(rect));
    Ok(merge_dirty_rects(dirty, width, height))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn capture_deadline_keeps_its_phase_after_missed_ticks() {
        let start = Instant::now();
        let tick = Duration::from_secs(1) / 120;
        assert_eq!(next_deadline(start, start, tick), start + tick);
        assert_eq!(
            next_deadline(start + tick, start + tick * 4 + tick / 2, tick),
            start + tick * 5,
        );
        assert_eq!(
            next_deadline(start, start + tick * 6, tick),
            start + tick * 7
        );
    }
}
