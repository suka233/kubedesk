use super::{worker, *};
use crate::FrameSender;
use std::{
    collections::BTreeMap,
    ffi::{CStr, c_char, c_void},
    sync::mpsc::{self, SyncSender},
};
use tokio::sync::oneshot;

type Inventory = BTreeMap<String, CameraDevice>;

unsafe extern "C" {
    fn kd_camera_list(
        context: *mut c_void,
        add: extern "C" fn(*mut c_void, *const c_char, *const c_char, u32, u32),
    );
    fn kd_camera_authorize(context: *mut c_void, reply: extern "C" fn(*mut c_void, bool));
    fn kd_camera_open(
        uid: *const c_char,
        context: *mut c_void,
        frame: extern "C" fn(*mut c_void, *const u8, usize, u32, u32, usize),
        error: extern "C" fn(*mut c_void, i32),
        status: *mut i32,
    ) -> *mut c_void;
    fn kd_camera_close(capture: *mut c_void);
}

extern "C" fn add(
    context: *mut c_void,
    uid: *const c_char,
    name: *const c_char,
    width: u32,
    height: u32,
) {
    if uid.is_null() || name.is_null() {
        return;
    }
    // SAFETY: Enumeration calls back synchronously with live C strings.
    let (inventory, uid, name) = unsafe {
        (
            &mut *context.cast::<Inventory>(),
            CStr::from_ptr(uid).to_string_lossy(),
            CStr::from_ptr(name).to_string_lossy(),
        )
    };
    let device = inventory
        .entry(uid.to_string())
        .or_insert_with(|| CameraDevice {
            id: worker::device_number(&uid),
            name: name.into_owned(),
            resolutions: Vec::new(),
        });
    if width != 0 && height != 0 {
        device.resolutions.push(CameraResolution { width, height });
    }
}

fn inventory() -> Inventory {
    let mut devices = Inventory::new();
    // SAFETY: The map remains alive and exclusive for the synchronous callback.
    unsafe { kd_camera_list((&mut devices as *mut Inventory).cast(), add) };
    for device in devices.values_mut() {
        device.resolutions.sort_unstable();
        device.resolutions.dedup();
    }
    devices
}

pub(super) async fn list() -> Result<Vec<CameraDevice>> {
    tokio::task::spawn_blocking(|| inventory().into_values().collect())
        .await
        .map_err(|_| CameraError::Failed)
}

extern "C" fn authorized(context: *mut c_void, allow: bool) {
    // SAFETY: The native callback consumes the box exactly once.
    let reply = unsafe { Box::from_raw(context.cast::<oneshot::Sender<bool>>()) };
    let _ = reply.send(allow);
}

pub(super) async fn open(id: u32) -> Result<Box<dyn CameraStream>> {
    let uid = tokio::task::spawn_blocking(move || {
        worker::unique(
            inventory()
                .into_iter()
                .filter(|(_, device)| device.id == id),
        )
        .and_then(|(uid, _)| std::ffi::CString::new(uid).map_err(|_| CameraError::Failed))
    })
    .await
    .map_err(|_| CameraError::Failed)??;
    let (reply, received) = oneshot::channel();
    // SAFETY: Ownership is handed to the callback, which also handles cancellation.
    unsafe { kd_camera_authorize(Box::into_raw(Box::new(reply)).cast(), authorized) };
    if !received.await.unwrap_or(false) {
        return Err(CameraError::PermissionDenied);
    }
    worker::start(move |frames, mut stop| {
        if !matches!(stop.try_recv(), Err(oneshot::error::TryRecvError::Empty)) {
            return Ok(());
        }
        let (send, events) = mpsc::sync_channel(1);
        let callbacks = Callbacks {
            frames,
            errors: send,
        };
        let mut status = 0;
        // SAFETY: Callback contents remain alive until kd_camera_close drains the queue.
        let capture = unsafe {
            kd_camera_open(
                uid.as_ptr(),
                std::ptr::from_ref(&callbacks).cast_mut().cast(),
                frame,
                error,
                &mut status,
            )
        };
        if capture.is_null() {
            return Err(events.try_recv().unwrap_or_else(|_| native_error(status)));
        }
        let result = loop {
            if !matches!(stop.try_recv(), Err(oneshot::error::TryRecvError::Empty)) {
                break Ok(());
            }
            match events.recv_timeout(Duration::from_millis(25)) {
                Ok(error) => break Err(error),
                Err(mpsc::RecvTimeoutError::Disconnected) => break Err(CameraError::Failed),
                Err(mpsc::RecvTimeoutError::Timeout) => {}
            }
        };
        // SAFETY: This is the single owning thread of the native capture handle.
        unsafe { kd_camera_close(capture) };
        result
    })
}

struct Callbacks {
    frames: FrameSender,
    errors: SyncSender<CameraError>,
}

extern "C" fn error(context: *mut c_void, status: i32) {
    // SAFETY: The native callback queue keeps the context valid during delivery.
    let callbacks = unsafe { &*context.cast::<Callbacks>() };
    let _ = callbacks.errors.try_send(native_error(status));
}

fn native_error(status: i32) -> CameraError {
    match status {
        1 => CameraError::PermissionDenied,
        2 => CameraError::Busy,
        3 => CameraError::NotFound,
        _ => CameraError::Failed,
    }
}

extern "C" fn frame(
    context: *mut c_void,
    pixels: *const u8,
    len: usize,
    width: u32,
    height: u32,
    stride: usize,
) {
    let Some(size) = stride.checked_mul(height as usize) else {
        return;
    };
    if pixels.is_null()
        || width == 0
        || height == 0
        || width > MAX_WIDTH
        || height > MAX_HEIGHT
        || stride < width as usize * 4
        || size > len
        || size > 8 * 1024 * 1024
    {
        return;
    }
    // SAFETY: The callback holds the read lock on the pixel buffer.
    let callbacks = unsafe { &*context.cast::<Callbacks>() };
    if callbacks.frames.is_closed() {
        return;
    }
    let data = unsafe { std::slice::from_raw_parts(pixels, size) };
    callbacks.frames.send(Frame {
        width,
        height,
        stride,
        format: PixelFormat::Bgra,
        data: bytes::Bytes::copy_from_slice(data),
        timestamp: Instant::now(),
        dirty_rects: None,
    });
}
