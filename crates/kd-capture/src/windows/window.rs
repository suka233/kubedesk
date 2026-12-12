use super::*;
use ::windows::{
    Foundation::TypedEventHandler,
    Graphics::{
        Capture::{Direct3D11CaptureFramePool, GraphicsCaptureItem, GraphicsCaptureSession},
        DirectX::{Direct3D11::IDirect3DDevice, DirectXPixelFormat},
        SizeInt32,
    },
    Win32::{
        Foundation::{E_ACCESSDENIED, E_FAIL, E_POINTER, HWND},
        Graphics::Direct3D::{D3D_DRIVER_TYPE, D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_WARP},
        System::Com::CoIncrementMTAUsage,
        System::WinRT::{
            Direct3D11::{CreateDirect3D11DeviceFromDXGIDevice, IDirect3DDxgiInterfaceAccess},
            Graphics::Capture::IGraphicsCaptureItemInterop,
            RO_INIT_MULTITHREADED, RoInitialize, RoUninitialize,
        },
        UI::WindowsAndMessaging::GetWindowThreadProcessId,
    },
    core::{Error as WinError, factory},
};
use std::sync::OnceLock;

const FORMAT: DirectXPixelFormat = DirectXPixelFormat::B8G8R8A8UIntNormalized;
const BUFFER_COUNT: i32 = 2;
const FIRST_FRAME_TIMEOUT: Duration = Duration::from_secs(4);

struct WinRt;
impl WinRt {
    fn start() -> ::windows::core::Result<Self> {
        keep_mta_alive();
        // SAFETY: This dedicated worker performs all WinRT calls within the apartment lifetime.
        unsafe { RoInitialize(RO_INIT_MULTITHREADED) }?;
        Ok(Self)
    }
}

/// The windows crate caches activation factories for the whole process. If the
/// last MTA thread uninitializes, COM unloads the capture DLL and a cached
/// factory dangles, so hold one MTA usage for the process lifetime.
fn keep_mta_alive() {
    static HELD: OnceLock<()> = OnceLock::new();
    HELD.get_or_init(|| {
        // SAFETY: The usage cookie is intentionally never released.
        if let Err(error) = unsafe { CoIncrementMTAUsage() } {
            tracing::warn!(%error, "could not keep the multithreaded apartment alive");
        }
    });
}
impl Drop for WinRt {
    fn drop(&mut self) {
        // SAFETY: Balances successful initialization on the same thread.
        unsafe { RoUninitialize() };
    }
}

pub(crate) fn window_capture_supported() -> bool {
    static SUPPORTED: OnceLock<bool> = OnceLock::new();
    *SUPPORTED.get_or_init(|| {
        let (tx, rx) = mpsc::sync_channel(1);
        let worker = thread::Builder::new()
            .name("capture.window.probe".into())
            .spawn(move || {
                let supported = WinRt::start().is_ok_and(|_apartment| {
                    GraphicsCaptureSession::IsSupported().unwrap_or(false)
                        && factory::<GraphicsCaptureItem, IGraphicsCaptureItemInterop>().is_ok()
                });
                let _ = tx.send(supported);
            });
        if let Err(error) = worker {
            tracing::warn!(%error, "could not start window capture probe");
            return false;
        }
        rx.recv_timeout(Duration::from_secs(3))
            .unwrap_or_else(|error| {
                tracing::warn!(%error, "window capture probe did not finish");
                false
            })
    })
}

struct Progress<F>(F);
impl<F: FnMut(WindowCaptureProgress)> Progress<F> {
    fn step<T, E>(
        &mut self,
        step: &'static str,
        run: impl FnOnce() -> std::result::Result<T, E>,
    ) -> std::result::Result<T, E> {
        let started = Instant::now();
        tracing::debug!(step, "WGC step started");
        (self.0)(WindowCaptureProgress::Started { step });
        let result = run();
        let elapsed = started.elapsed();
        let success = result.is_ok();
        tracing::debug!(
            step,
            elapsed_ms = elapsed.as_millis() as u64,
            success,
            "WGC step finished"
        );
        (self.0)(WindowCaptureProgress::Finished {
            step,
            elapsed,
            success,
        });
        result
    }
}

struct WindowStream {
    capture: CaptureWindow,
    _apartment: WinRt,
}

fn open_window(
    window: WindowTarget,
    show_cursor: bool,
    force_warp: bool,
    progress: &mut Progress<impl FnMut(WindowCaptureProgress)>,
) -> Result<WindowStream> {
    // WGC captures windows on the caller's own desktop. Attaching to a newly
    // opened input desktop handle makes CreateForWindow return access denied.
    let apartment = progress
        .step("RoInitialize", WinRt::start)
        .map_err(platform)?;
    let hwnd = HWND(window.id as usize as *mut _);
    progress.step("Verify HWND owner", || {
        let mut owner = 0;
        // SAFETY: The owner pointer is valid and Windows checks the supplied handle.
        if unsafe { GetWindowThreadProcessId(hwnd, Some(&mut owner)) } != 0
            && owner == window.owner_pid
        {
            Ok(())
        } else {
            Err(CaptureError::WindowNotFound)
        }
    })?;
    progress.step(
        "IsSupported",
        || match GraphicsCaptureSession::IsSupported() {
            Ok(true) => Ok(()),
            Ok(false) => Err(CaptureError::Unsupported),
            Err(error) => Err(window_error(error)),
        },
    )?;
    let interop = progress
        .step(
            "Resolve GraphicsCaptureItem",
            factory::<GraphicsCaptureItem, IGraphicsCaptureItemInterop>,
        )
        .map_err(window_error)?;
    // SAFETY: HWND was resolved locally. WGC revalidates the target and enforces capture policy.
    let item: GraphicsCaptureItem = progress
        .step("CreateForWindow", || unsafe {
            interop.CreateForWindow(hwnd)
        })
        .map_err(window_error)?;
    let capture =
        CaptureWindow::start(item, show_cursor, force_warp, progress).map_err(window_error)?;
    Ok(WindowStream {
        capture,
        _apartment: apartment,
    })
}

/// Runs the same Windows Graphics Capture startup as the streaming backend and
/// reads a first frame. The caller can supervise each progress event from a
/// separate thread when diagnosing a blocked system call.
pub fn windows_first_window_frame(
    window: WindowTarget,
    force_warp: bool,
    progress: impl FnMut(WindowCaptureProgress),
) -> Result<Frame> {
    let mut progress = Progress(progress);
    let mut stream = open_window(window, true, force_warp, &mut progress)?;
    let frame = stream.capture.first_frame(|| false, &mut progress);
    progress.step("Close capture", || {
        drop(stream);
        Ok(())
    })?;
    frame
}

pub(super) fn run(
    window: WindowTarget,
    options: CaptureOptions,
    stop: Arc<AtomicBool>,
    sender: FrameSender,
    ready: mpsc::SyncSender<Result<()>>,
) {
    let mut progress = Progress(|_| {});
    let mut stream = match open_window(window, options.show_cursor, false, &mut progress) {
        Ok(stream) => stream,
        Err(error) => {
            tracing::debug!(%error, "could not start WGC");
            let _ = ready.send(Err(error));
            return;
        }
    };
    let stopped = || stop.load(Ordering::Acquire) || sender.is_closed();
    match stream.capture.first_frame(stopped, &mut progress) {
        Ok(frame) => {
            sender.send(frame);
        }
        Err(error) => {
            tracing::debug!(%error, "could not read the first WGC frame");
            let _ = ready.send(Err(error));
            return;
        }
    }
    if ready.send(Ok(())).is_err() {
        return;
    }
    let interval = Duration::from_secs_f64(1.0 / f64::from(options.target_fps));
    let capture = &mut stream.capture;
    while !stopped() && !capture.closed.load(Ordering::Acquire) {
        let now = Instant::now();
        match capture.next(now) {
            Ok(Some(frame)) => {
                sender.send(frame);
            }
            Ok(None) => (),
            Err(error) => {
                tracing::debug!(%error, "window capture stopped");
                break;
            }
        }
        thread::park_timeout(interval.saturating_sub(now.elapsed()));
    }
}

fn window_error(error: WinError) -> CaptureError {
    if error.code() == E_ACCESSDENIED {
        CaptureError::PermissionDenied
    } else {
        platform(error)
    }
}

fn create_device(
    driver: D3D_DRIVER_TYPE,
) -> ::windows::core::Result<(ID3D11Device, ID3D11DeviceContext)> {
    let mut device = None;
    let mut context = None;
    // SAFETY: All output pointers have the ABI's expected types. Both drivers use the default adapter.
    unsafe {
        D3D11CreateDevice(
            None,
            driver,
            HMODULE::default(),
            D3D11_CREATE_DEVICE_BGRA_SUPPORT,
            None,
            D3D11_SDK_VERSION,
            Some(&mut device),
            None,
            Some(&mut context),
        )?;
    }
    device
        .zip(context)
        .ok_or_else(|| WinError::new(E_FAIL, "D3D11 device or context missing"))
}

struct CaptureWindow {
    item: GraphicsCaptureItem,
    pool: Direct3D11CaptureFramePool,
    session: GraphicsCaptureSession,
    closed_token: Option<i64>,
    frame_token: Option<i64>,
    arrived: mpsc::Receiver<()>,
    closed: Arc<AtomicBool>,
    winrt_device: IDirect3DDevice,
    device: ID3D11Device,
    context: ID3D11DeviceContext,
    size: SizeInt32,
    staging: Option<ID3D11Texture2D>,
}

impl Drop for CaptureWindow {
    fn drop(&mut self) {
        if let Some(token) = self.frame_token {
            let _ = self.pool.RemoveFrameArrived(token);
        }
        if let Some(token) = self.closed_token {
            let _ = self.item.RemoveClosed(token);
        }
        let _ = self.session.Close();
        let _ = self.pool.Close();
    }
}

impl CaptureWindow {
    fn start(
        item: GraphicsCaptureItem,
        show_cursor: bool,
        force_warp: bool,
        progress: &mut Progress<impl FnMut(WindowCaptureProgress)>,
    ) -> ::windows::core::Result<Self> {
        let hardware = (!force_warp).then(|| {
            progress.step("D3D11CreateDevice (hardware)", || {
                create_device(D3D_DRIVER_TYPE_HARDWARE)
            })
        });
        let (device, context) = match hardware {
            Some(Ok(device)) => device,
            other => {
                if let Some(Err(error)) = other {
                    tracing::debug!(%error, "using WARP after hardware D3D11 device creation failed");
                }
                progress.step("D3D11CreateDevice (WARP)", || {
                    create_device(D3D_DRIVER_TYPE_WARP)
                })?
            }
        };
        progress.step("Enable D3D11 multithread protection", || {
            let multithread = context.cast::<ID3D11Multithread>()?;
            // SAFETY: The WGC pool uses its own worker while this thread
            // reads the captured textures through the immediate context.
            let _previous = unsafe { multithread.SetMultithreadProtected(true) };
            Ok::<_, WinError>(())
        })?;
        let winrt_device: IDirect3DDevice = progress.step("Wrap D3D11 device for WinRT", || {
            let dxgi = device.cast::<IDXGIDevice>()?;
            // SAFETY: D3D11 created this DXGI device and WGC needs its WinRT wrapper.
            unsafe { CreateDirect3D11DeviceFromDXGIDevice(&dxgi) }?.cast()
        })?;
        let size = progress.step("Read capture item size", || item.Size())?;
        let pool = progress.step("CreateFreeThreaded frame pool", || {
            Direct3D11CaptureFramePool::CreateFreeThreaded(
                &winrt_device,
                FORMAT,
                BUFFER_COUNT,
                size,
            )
        })?;
        let session = progress.step("CreateCaptureSession", || pool.CreateCaptureSession(&item))?;
        let (signal, arrived) = mpsc::sync_channel(1);
        let mut capture = Self {
            item,
            pool,
            session,
            closed_token: None,
            frame_token: None,
            arrived,
            closed: Arc::new(AtomicBool::new(false)),
            winrt_device,
            device,
            context,
            size,
            staging: None,
        };
        if !show_cursor {
            // This setter is optional on the oldest supported Windows build.
            let _ = progress.step("SetIsCursorCaptureEnabled", || {
                capture.session.SetIsCursorCaptureEnabled(false)
            });
        }
        progress.step("Register capture callbacks", || {
            let closed = capture.closed.clone();
            capture.closed_token =
                Some(capture.item.Closed(&TypedEventHandler::new(move |_, _| {
                    closed.store(true, Ordering::Release);
                    Ok(())
                }))?);
            capture.frame_token = Some(capture.pool.FrameArrived(&TypedEventHandler::new(
                move |_, _| {
                    let _ = signal.try_send(());
                    Ok(())
                },
            ))?);
            Ok::<_, WinError>(())
        })?;
        progress.step("StartCapture", || capture.session.StartCapture())?;
        Ok(capture)
    }

    fn first_frame(
        &mut self,
        stopped: impl Fn() -> bool,
        progress: &mut Progress<impl FnMut(WindowCaptureProgress)>,
    ) -> Result<Frame> {
        let start = Instant::now();
        progress.step("Wait for first FrameArrived", || {
            while !stopped() && !self.closed.load(Ordering::Acquire) {
                let remaining = FIRST_FRAME_TIMEOUT.saturating_sub(start.elapsed());
                if remaining.is_zero() {
                    return Err(CaptureError::Timeout("waiting for first WGC FrameArrived"));
                }
                match self
                    .arrived
                    .recv_timeout(remaining.min(Duration::from_millis(50)))
                {
                    Ok(()) => return Ok(()),
                    Err(mpsc::RecvTimeoutError::Timeout) => (),
                    Err(mpsc::RecvTimeoutError::Disconnected) => {
                        return Err(CaptureError::Platform(
                            "WGC frame callback disappeared".into(),
                        ));
                    }
                }
            }
            Err(CaptureError::WindowNotFound)
        })?;
        progress.step("Read first WGC frame", || {
            while !stopped() && !self.closed.load(Ordering::Acquire) {
                if let Some(frame) = self.next(Instant::now()).map_err(window_error)? {
                    return Ok(frame);
                }
                if start.elapsed() >= FIRST_FRAME_TIMEOUT {
                    return Err(CaptureError::Timeout("reading first WGC frame"));
                }
                thread::park_timeout(Duration::from_millis(10));
            }
            Err(CaptureError::WindowNotFound)
        })
    }

    fn next(&mut self, timestamp: Instant) -> ::windows::core::Result<Option<Frame>> {
        let frame = match self.pool.TryGetNextFrame() {
            Ok(frame) => frame,
            Err(error) if error.code() == E_POINTER || error.code().is_ok() => return Ok(None),
            Err(error) => return Err(error),
        };
        let size = frame.ContentSize()?;
        if size.Width <= 0 || size.Height <= 0 {
            frame.Close()?;
            return Ok(None);
        }
        if size.Width > 16383
            || size.Height > 16383
            || i64::from(size.Width) * i64::from(size.Height) > 33_554_432
        {
            return Err(WinError::new(
                E_POINTER,
                "window capture dimensions out of range",
            ));
        }
        if self.size != size {
            // Return the frame before reallocating the pool. Pixels outside its
            // ContentSize are undefined, and it can be clipped during a resize.
            frame.Close()?;
            self.pool
                .Recreate(&self.winrt_device, FORMAT, BUFFER_COUNT, size)?;
            self.size = size;
            self.staging = None;
            return Ok(None);
        }
        let access = frame.Surface()?.cast::<IDirect3DDxgiInterfaceAccess>()?;
        // SAFETY: The surface came from this WGC pool.
        let texture: ID3D11Texture2D = unsafe { access.GetInterface() }?;
        let pixels = self.read_pixels(&texture, size.Width as u32, size.Height as u32)?;
        frame.Close()?;
        Ok(Some(
            CpuFrame {
                width: size.Width as u32,
                height: size.Height as u32,
                stride: size.Width as usize * 4,
                format: PixelFormat::Bgra,
                data: pixels.into(),
                timestamp,
                dirty_rects: None,
            }
            .into(),
        ))
    }

    fn read_pixels(
        &mut self,
        texture: &ID3D11Texture2D,
        width: u32,
        height: u32,
    ) -> ::windows::core::Result<Vec<u8>> {
        let mut desc = D3D11_TEXTURE2D_DESC::default();
        // SAFETY: Texture and context belong to this worker; pointers remain live.
        unsafe { texture.GetDesc(&mut desc) };
        if desc.Width < width || desc.Height < height {
            return Err(WinError::new(
                E_POINTER,
                "capture texture is smaller than its content",
            ));
        }
        if self.staging.is_none() {
            desc.Width = width;
            desc.Height = height;
            desc.MipLevels = 1;
            desc.ArraySize = 1;
            desc.Usage = D3D11_USAGE_STAGING;
            desc.BindFlags = 0;
            desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ.0 as u32;
            desc.MiscFlags = 0;
            // SAFETY: An empty staging texture with compatible format uses no initial data.
            unsafe {
                self.device
                    .CreateTexture2D(&desc, None, Some(&mut self.staging))
            }?;
        }
        let staging = self.staging.as_ref().ok_or_else(WinError::from_thread)?;
        let source = D3D11_BOX {
            right: width,
            bottom: height,
            back: 1,
            ..Default::default()
        };
        let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
        // SAFETY: The source box fits the WGC texture and the destination is an exact-sized
        // staging resource. Its mapped lifetime extends through row copies only.
        unsafe {
            self.context
                .CopySubresourceRegion(staging, 0, 0, 0, 0, texture, 0, Some(&source));
            self.context
                .Map(staging, 0, D3D11_MAP_READ, 0, Some(&mut mapped))?;
        }
        let _map = Mapped {
            context: &self.context,
            texture: staging,
        };
        let stride = width as usize * 4;
        if (mapped.RowPitch as usize) < stride || mapped.pData.is_null() {
            return Err(WinError::new(E_POINTER, "invalid staging texture layout"));
        }
        let mut pixels = vec![0; stride * height as usize];
        for (row, dst) in pixels.chunks_exact_mut(stride).enumerate() {
            // SAFETY: Each mapped row has at least stride initialized bytes.
            unsafe {
                std::ptr::copy_nonoverlapping(
                    mapped
                        .pData
                        .cast::<u8>()
                        .add(row * mapped.RowPitch as usize),
                    dst.as_mut_ptr(),
                    stride,
                );
            }
        }
        Ok(pixels)
    }
}
