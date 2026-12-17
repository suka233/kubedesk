use std::{
    sync::{OnceLock, mpsc},
    time::Duration,
};

use windows_sys::Win32::{
    Foundation::POINT,
    System::LibraryLoader::{GetModuleHandleW, GetProcAddress},
    UI::{
        Controls::{
            HSYNTHETICPOINTERDEVICE, POINTER_FEEDBACK_MODE, POINTER_FEEDBACK_NONE,
            POINTER_TYPE_INFO, POINTER_TYPE_INFO_0,
        },
        HiDpi::{DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2, SetThreadDpiAwarenessContext},
        Input::Pointer::{
            POINTER_FLAG_CANCELED, POINTER_FLAG_DOWN, POINTER_FLAG_FIRSTBUTTON,
            POINTER_FLAG_INCONTACT, POINTER_FLAG_INRANGE, POINTER_FLAG_NEW, POINTER_FLAG_UP,
            POINTER_FLAG_UPDATE, POINTER_INFO, POINTER_PEN_INFO,
        },
        WindowsAndMessaging::{
            GetSystemMetrics, PEN_MASK_PRESSURE, PEN_MASK_TILT_X, PEN_MASK_TILT_Y,
            POINTER_INPUT_TYPE, PT_PEN, SM_XVIRTUALSCREEN, SM_YVIRTUALSCREEN,
        },
    },
};
use windows_sys::core::BOOL;

use super::{PenPhase, PenSample};
use crate::{InputError, Result, switch_to_input_desktop};

type Export = unsafe extern "system" fn() -> isize;
type Create = unsafe extern "system" fn(
    POINTER_INPUT_TYPE,
    u32,
    POINTER_FEEDBACK_MODE,
) -> HSYNTHETICPOINTERDEVICE;
type Inject =
    unsafe extern "system" fn(HSYNTHETICPOINTERDEVICE, *const POINTER_TYPE_INFO, u32) -> BOOL;
type Destroy = unsafe extern "system" fn(HSYNTHETICPOINTERDEVICE);

struct Api {
    create: Create,
    inject: Inject,
    destroy: Destroy,
}

fn api() -> Option<&'static Api> {
    static API: OnceLock<Option<Api>> = OnceLock::new();
    API.get_or_init(|| {
        // SAFETY: user32 is already loaded by this binary. Each export has the
        // signature from winuser.h. Older Windows versions omit these exports.
        unsafe {
            let module = GetModuleHandleW(windows_sys::core::w!("user32.dll"));
            if module.is_null() {
                return None;
            }
            Some(Api {
                create: std::mem::transmute::<Export, Create>(GetProcAddress(
                    module,
                    c"CreateSyntheticPointerDevice".as_ptr().cast(),
                )?),
                inject: std::mem::transmute::<Export, Inject>(GetProcAddress(
                    module,
                    c"InjectSyntheticPointerInput".as_ptr().cast(),
                )?),
                destroy: std::mem::transmute::<Export, Destroy>(GetProcAddress(
                    module,
                    c"DestroySyntheticPointerDevice".as_ptr().cast(),
                )?),
            })
        }
    })
    .as_ref()
}

pub(super) fn available() -> bool {
    api().is_some()
}

type Job = (PenSample, mpsc::SyncSender<Result<()>>);

/// A single native pen, owned and injected on a window-less input thread.
pub struct WindowsPen(mpsc::Sender<Job>);

impl WindowsPen {
    /// Starts the injection thread. The device is created on the first sample.
    pub fn new() -> Result<Self> {
        let api = api().ok_or(InputError::UnsupportedPlatform)?;
        let (send, receive) = mpsc::channel::<Job>();
        std::thread::Builder::new()
            .name("pen-inject".into())
            .spawn(move || {
                // SAFETY: the context applies to this window-less worker only.
                unsafe { SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2) };
                let mut device = Device {
                    api,
                    handle: std::ptr::null_mut(),
                    in_range: false,
                };
                for (sample, done) in receive {
                    let _ = done.send(device.inject(sample));
                }
            })
            .map_err(|source| InputError::Os {
                operation: "start pen input thread",
                source,
            })?;
        Ok(Self(send))
    }

    /// Posts one sample, with ordering and errors preserved across calls.
    pub fn inject(&self, sample: PenSample) -> Result<()> {
        let (done, result) = mpsc::sync_channel(1);
        self.0
            .send((sample, done))
            .map_err(|error| failed(error.to_string()))?;
        result
            .recv_timeout(Duration::from_secs(2))
            .map_err(|error| failed(error.to_string()))?
    }
}

fn failed(message: String) -> InputError {
    InputError::Os {
        operation: "synthetic pen worker",
        source: std::io::Error::other(message),
    }
}

struct Device {
    api: &'static Api,
    handle: HSYNTHETICPOINTERDEVICE,
    in_range: bool,
}

impl Device {
    fn inject(&mut self, sample: PenSample) -> Result<()> {
        if !self.in_range && matches!(sample.phase, PenPhase::Cancel | PenPhase::Leave) {
            return Ok(());
        }
        let desktop = switch_to_input_desktop()?;
        // SAFETY: the worker owns the device. Pointer data is initialized and lives
        // through the call. The API takes coordinates relative to the virtual screen.
        unsafe {
            if self.handle.is_null() {
                self.handle = (self.api.create)(PT_PEN, 1, POINTER_FEEDBACK_NONE);
                if self.handle.is_null() {
                    return Err(crate::windows::os_error("create synthetic pen"));
                }
            }
            let origin = (
                GetSystemMetrics(SM_XVIRTUALSCREEN),
                GetSystemMetrics(SM_YVIRTUALSCREEN),
            );
            let pointer = parameters(sample, origin, self.in_range);
            if (self.api.inject)(self.handle, &pointer, 1) == 0 {
                return Err(crate::windows::os_error("inject synthetic pen"));
            }
        }
        self.in_range = !matches!(sample.phase, PenPhase::Leave | PenPhase::Cancel);
        desktop.restore()
    }
}

impl Drop for Device {
    fn drop(&mut self) {
        if !self.handle.is_null() {
            // SAFETY: this is the sole owner of the injection device.
            unsafe { (self.api.destroy)(self.handle) };
        }
    }
}

fn parameters(sample: PenSample, origin: (i32, i32), in_range: bool) -> POINTER_TYPE_INFO {
    let flags = match sample.phase {
        PenPhase::Hover => POINTER_FLAG_UPDATE | POINTER_FLAG_INRANGE,
        PenPhase::Down => {
            POINTER_FLAG_DOWN
                | POINTER_FLAG_INRANGE
                | POINTER_FLAG_INCONTACT
                | POINTER_FLAG_FIRSTBUTTON
        }
        PenPhase::Move => {
            POINTER_FLAG_UPDATE
                | POINTER_FLAG_INRANGE
                | POINTER_FLAG_INCONTACT
                | POINTER_FLAG_FIRSTBUTTON
        }
        PenPhase::Up => POINTER_FLAG_UP | POINTER_FLAG_INRANGE,
        PenPhase::Cancel => POINTER_FLAG_UP | POINTER_FLAG_CANCELED,
        PenPhase::Leave => POINTER_FLAG_UPDATE,
    } | if in_range { 0 } else { POINTER_FLAG_NEW };
    let (x, y) = sample.windows_position(origin);
    let mut pen = POINTER_PEN_INFO {
        pointerInfo: POINTER_INFO {
            pointerType: PT_PEN,
            pointerId: 1,
            pointerFlags: flags,
            ptPixelLocation: POINT { x, y },
            ..Default::default()
        },
        ..Default::default()
    };
    if let Some(pressure) = sample.windows_pressure() {
        pen.penMask |= PEN_MASK_PRESSURE;
        pen.pressure = pressure;
    }
    if let Some(tilt) = sample.tilt.0 {
        pen.penMask |= PEN_MASK_TILT_X;
        pen.tiltX = tilt.clamp(-90, 90);
    }
    if let Some(tilt) = sample.tilt.1 {
        pen.penMask |= PEN_MASK_TILT_Y;
        pen.tiltY = tilt.clamp(-90, 90);
    }
    POINTER_TYPE_INFO {
        r#type: PT_PEN,
        Anonymous: POINTER_TYPE_INFO_0 { penInfo: pen },
    }
}

#[cfg(test)]
#[test]
fn pen_parameters_use_virtual_origin_and_optional_masks() {
    let mut sample = PenSample {
        x: -500,
        y: 600,
        phase: PenPhase::Down,
        pressure: Some(0.5),
        tilt: (Some(-35), None),
    };
    let pointer = parameters(sample, (-1920, -200), false);
    // SAFETY: parameters initializes the pen member.
    let pen = unsafe { pointer.Anonymous.penInfo };
    assert_eq!(pointer.r#type, PT_PEN);
    assert_eq!(
        (
            pen.pointerInfo.ptPixelLocation.x,
            pen.pointerInfo.ptPixelLocation.y
        ),
        (1420, 800)
    );
    assert_eq!(
        pen.pointerInfo.pointerFlags,
        POINTER_FLAG_NEW
            | POINTER_FLAG_DOWN
            | POINTER_FLAG_INRANGE
            | POINTER_FLAG_INCONTACT
            | POINTER_FLAG_FIRSTBUTTON
    );
    assert_eq!(
        (pen.penMask, pen.pressure, pen.tiltX),
        (PEN_MASK_PRESSURE | PEN_MASK_TILT_X, 512, -35)
    );
    sample.phase = PenPhase::Cancel;
    sample.pressure = None;
    sample.tilt = (None, None);
    let cancelled = unsafe { parameters(sample, (0, 0), true).Anonymous.penInfo };
    assert_eq!(
        cancelled.pointerInfo.pointerFlags,
        POINTER_FLAG_UP | POINTER_FLAG_CANCELED
    );
    assert_eq!(cancelled.penMask, 0);
}
