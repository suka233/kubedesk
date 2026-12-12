use super::{
    CameraDevice, CameraError, CameraResolution, CameraStream, MAX_HEIGHT, MAX_WIDTH, Result,
    worker,
};
use crate::{CpuFrame as Frame, PixelFormat};
use std::{
    collections::{BTreeSet, HashMap},
    ptr::null_mut,
    sync::{Arc, Mutex, OnceLock, mpsc},
    time::{Duration, Instant},
};
use tokio::sync::oneshot;
use windows::{
    Media::Capture::MediaCapture,
    Win32::{
        Foundation::{
            E_ACCESSDENIED, ERROR_BUSY, ERROR_DEVICE_NOT_CONNECTED, ERROR_LOCK_FAILED,
            ERROR_NOT_FOUND, ERROR_SHARING_VIOLATION,
        },
        Media::MediaFoundation::*,
        System::{
            Com::{COINIT_MULTITHREADED, CoInitializeEx, CoTaskMemFree, CoUninitialize},
            WinRT::{RO_INIT_MULTITHREADED, RoInitialize, RoUninitialize},
        },
    },
    core::{GUID, HRESULT, HSTRING, Interface, Ref, implement},
};

type WinResult<T> = windows::core::Result<T>;
const VIDEO: u32 = MF_SOURCE_READER_FIRST_VIDEO_STREAM.0 as u32;
static RESOLUTIONS: OnceLock<Mutex<HashMap<u32, Vec<CameraResolution>>>> = OnceLock::new();

struct MediaFoundation;
impl MediaFoundation {
    fn start() -> WinResult<Self> {
        // SAFETY: Each camera worker initializes its own MTA and balances startup.
        unsafe {
            CoInitializeEx(None, COINIT_MULTITHREADED).ok()?;
            if let Err(error) = MFStartup(MF_VERSION, MFSTARTUP_FULL) {
                CoUninitialize();
                return Err(error);
            }
        }
        Ok(Self)
    }
}
impl Drop for MediaFoundation {
    fn drop(&mut self) {
        unsafe {
            let _ = MFShutdown();
            CoUninitialize();
        }
    }
}

struct Profiles;
impl Profiles {
    fn start() -> Option<Self> {
        unsafe { RoInitialize(RO_INIT_MULTITHREADED) }
            .ok()
            .map(|_| Self)
    }
}
impl Drop for Profiles {
    fn drop(&mut self) {
        unsafe { RoUninitialize() };
    }
}

fn camera_error(error: windows::core::Error) -> CameraError {
    const NOT_FOUND: HRESULT = HRESULT::from_win32(ERROR_NOT_FOUND.0);
    const DISCONNECTED: HRESULT = HRESULT::from_win32(ERROR_DEVICE_NOT_CONNECTED.0);
    const SHARING_VIOLATION: HRESULT = HRESULT::from_win32(ERROR_SHARING_VIOLATION.0);
    const BUSY: HRESULT = HRESULT::from_win32(ERROR_BUSY.0);
    const LOCK_FAILED: HRESULT = HRESULT::from_win32(ERROR_LOCK_FAILED.0);
    const OTHER_APP_IN_USE: HRESULT = HRESULT(0xA00F4243_u32 as i32);
    tracing::debug!(status = %error.code(), "camera Media Foundation operation failed");
    match error.code() {
        E_ACCESSDENIED => CameraError::PermissionDenied,
        MF_E_VIDEO_RECORDING_DEVICE_INVALIDATED | NOT_FOUND | DISCONNECTED => CameraError::NotFound,
        MF_E_VIDEO_RECORDING_DEVICE_PREEMPTED
        | SHARING_VIOLATION
        | BUSY
        | LOCK_FAILED
        | OTHER_APP_IN_USE => CameraError::Busy,
        _ => CameraError::Failed,
    }
}

fn attributes(capacity: u32) -> WinResult<IMFAttributes> {
    let mut value = None;
    unsafe { MFCreateAttributes(&mut value, capacity) }?;
    value.ok_or_else(windows::core::Error::empty)
}

fn string(attrs: &IMFAttributes, key: &GUID) -> WinResult<String> {
    let size = unsafe { attrs.GetStringLength(key) }?;
    let mut text = vec![0; size as usize + 1];
    unsafe { attrs.GetString(key, &mut text, None) }?;
    Ok(String::from_utf16_lossy(&text[..size as usize]))
}

struct Device {
    number: u32,
    link: String,
    activation: IMFActivate,
}

fn devices() -> WinResult<Vec<Device>> {
    let attrs = attributes(1)?;
    let mut raw = null_mut();
    let mut count = 0;
    // SAFETY: MF allocates an array of count owned interface references.
    let activations = unsafe {
        attrs.SetGUID(
            &MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE,
            &MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_GUID,
        )?;
        MFEnumDeviceSources(&attrs, &mut raw, &mut count)?;
        if raw.is_null() {
            return Ok(Vec::new());
        }
        let activations: Vec<_> = std::slice::from_raw_parts_mut(raw, count as usize)
            .iter_mut()
            .filter_map(Option::take)
            .collect();
        CoTaskMemFree(Some(raw.cast()));
        activations
    };
    Ok(activations
        .into_iter()
        .filter_map(|activation| {
            let link = string(
                &activation,
                &MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_SYMBOLIC_LINK,
            )
            .ok()?;
            Some(Device {
                number: worker::device_number(&link),
                link,
                activation,
            })
        })
        .collect())
}

fn profile_resolutions(_profiles: &Profiles, link: &str) -> WinResult<BTreeSet<CameraResolution>> {
    let mut out = BTreeSet::new();
    let link = HSTRING::from(link);
    if MediaCapture::IsVideoProfileSupported(&link)? {
        for profile in MediaCapture::FindAllVideoProfiles(&link)? {
            for descriptions in [
                profile.SupportedPreviewMediaDescription(),
                profile.SupportedRecordMediaDescription(),
            ]
            .into_iter()
            .flatten()
            {
                for format in descriptions {
                    let size = CameraResolution {
                        width: format.Width()?,
                        height: format.Height()?,
                    };
                    if size.width > 0 && size.height > 0 {
                        out.insert(size);
                    }
                }
            }
        }
    }
    Ok(out)
}

pub(super) async fn list() -> Result<Vec<CameraDevice>> {
    tokio::task::spawn_blocking(|| {
        let _mf = MediaFoundation::start().map_err(camera_error)?;
        let profiles = Profiles::start();
        devices()
            .map_err(camera_error)?
            .into_iter()
            .map(|device| {
                let name = string(&device.activation, &MF_DEVSOURCE_ATTRIBUTE_FRIENDLY_NAME)
                    .unwrap_or_else(|_| "Camera".into());
                // Driver-supplied profiles and formats already read during an
                // authorized open are safe to report without activating a source.
                let mut sizes = profiles
                    .as_ref()
                    .and_then(|profiles| profile_resolutions(profiles, &device.link).ok())
                    .unwrap_or_default();
                if let Some(cached) = RESOLUTIONS
                    .get()
                    .and_then(|cache| cache.lock().ok()?.get(&device.number).cloned())
                {
                    sizes.extend(cached);
                }
                Ok(CameraDevice {
                    id: device.number,
                    name,
                    resolutions: sizes.into_iter().collect(),
                })
            })
            .collect()
    })
    .await
    .map_err(|_| CameraError::Failed)?
}

struct MediaSource(IMFMediaSource);
impl Drop for MediaSource {
    fn drop(&mut self) {
        unsafe {
            let _ = self.0.Shutdown();
        }
    }
}

pub(super) fn open(id: u32) -> Result<Box<dyn CameraStream>> {
    worker::start(move |frames, mut stop| {
        let _mf = MediaFoundation::start().map_err(camera_error)?;
        let device = worker::unique(
            devices()
                .map_err(camera_error)?
                .into_iter()
                .filter(|device| device.number == id),
        )?;
        if stopped(&mut stop) {
            return Ok(());
        }
        let source =
            MediaSource(unsafe { device.activation.ActivateObject() }.map_err(camera_error)?);
        let layout = Arc::new(Mutex::new(None));
        let (send, receive) = mpsc::sync_channel(1);
        let callback: IMFSourceReaderCallback = ReaderCallback {
            layout: layout.clone(),
            send,
        }
        .into();
        let reader = reader(&source.0, &callback).map_err(camera_error)?;
        *layout.lock().expect("camera format poisoned") = Some(configure(&reader, id)?);
        while !stopped(&mut stop) && !frames.is_closed() {
            unsafe { reader.ReadSample(VIDEO, 0, None, None, None, None) }.map_err(camera_error)?;
            loop {
                if stopped(&mut stop) {
                    return Ok(());
                }
                match receive.recv_timeout(Duration::from_millis(25)) {
                    Ok(sample) => {
                        if let Some(frame) = sample? {
                            frames.send(frame);
                        }
                        break;
                    }
                    Err(mpsc::RecvTimeoutError::Timeout) => {}
                    Err(mpsc::RecvTimeoutError::Disconnected) => return Err(CameraError::Failed),
                }
            }
        }
        Ok(())
    })
}

fn stopped(stop: &mut oneshot::Receiver<()>) -> bool {
    !matches!(stop.try_recv(), Err(oneshot::error::TryRecvError::Empty))
}

fn reader(
    source: &IMFMediaSource,
    callback: &IMFSourceReaderCallback,
) -> WinResult<IMFSourceReader> {
    let attrs = attributes(3)?;
    // SAFETY: Attributes, source and callback are live COM objects in an MTA.
    unsafe {
        attrs.SetUnknown(&MF_SOURCE_READER_ASYNC_CALLBACK, callback)?;
        attrs.SetUINT32(&MF_SOURCE_READER_ENABLE_VIDEO_PROCESSING, 1)?;
        attrs.SetUINT32(&MF_SOURCE_READER_DISCONNECT_MEDIASOURCE_ON_SHUTDOWN, 1)?;
        let reader = MFCreateSourceReaderFromMediaSource(source, &attrs)?;
        reader.SetStreamSelection(MF_SOURCE_READER_ALL_STREAMS.0 as u32, false)?;
        reader.SetStreamSelection(VIDEO, true)?;
        Ok(reader)
    }
}

fn dimensions(format: &IMFMediaType) -> WinResult<CameraResolution> {
    let size = unsafe { format.GetUINT64(&MF_MT_FRAME_SIZE) }?;
    Ok(CameraResolution {
        width: (size >> 32) as u32,
        height: size as u32,
    })
}

fn configure(reader: &IMFSourceReader, id: u32) -> Result<Layout> {
    let mut sizes = BTreeSet::new();
    let mut candidates = Vec::new();
    for index in 0..512 {
        let native = match unsafe { reader.GetNativeMediaType(VIDEO, index) } {
            Ok(format) => format,
            Err(error) if error.code() == MF_E_NO_MORE_TYPES => break,
            Err(error) => return Err(camera_error(error)),
        };
        let size = dimensions(&native).map_err(camera_error)?;
        if size.width == 0 || size.height == 0 {
            continue;
        }
        sizes.insert(size);
        let rate = unsafe { native.GetUINT64(&MF_MT_FRAME_RATE) }.unwrap_or_default();
        let (numerator, denominator) = (rate >> 32, rate & 0xffff_ffff);
        if size.width <= MAX_WIDTH
            && size.height <= MAX_HEIGHT
            && denominator > 0
            && numerator * 1001 >= denominator * 15000
            && numerator <= denominator * 30
        {
            candidates.push((
                size.width * size.height,
                numerator * 1000 / denominator,
                native,
            ));
        }
    }
    {
        let mut cache = RESOLUTIONS
            .get_or_init(Mutex::default)
            .lock()
            .expect("camera inventory poisoned");
        if cache.len() >= 64 {
            cache.clear();
        }
        cache.insert(id, sizes.into_iter().collect());
    }
    candidates.sort_by_key(|(area, rate, _)| std::cmp::Reverse((*area, *rate)));
    let mut failure = CameraError::Failed;
    for (_, _, native) in candidates {
        // A camera can offer multiple subtypes at the same resolution. Media
        // Foundation selects its converters for each attempted native format.
        match configure_rgb(reader, &native) {
            Ok(layout) => return Ok(layout),
            Err(error) => {
                failure = camera_error(error);
                if failure != CameraError::Failed {
                    break;
                }
            }
        }
    }
    Err(failure)
}

fn configure_rgb(reader: &IMFSourceReader, native: &IMFMediaType) -> WinResult<Layout> {
    unsafe {
        reader.SetCurrentMediaType(VIDEO, None, native)?;
        let rgb = MFCreateMediaType()?;
        rgb.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)?;
        rgb.SetGUID(&MF_MT_SUBTYPE, &MFVideoFormat_RGB32)?;
        rgb.SetUINT64(&MF_MT_FRAME_SIZE, native.GetUINT64(&MF_MT_FRAME_SIZE)?)?;
        rgb.SetUINT64(&MF_MT_FRAME_RATE, native.GetUINT64(&MF_MT_FRAME_RATE)?)?;
        reader.SetCurrentMediaType(VIDEO, None, &rgb)?;
        let current = reader.GetCurrentMediaType(VIDEO)?;
        let size = dimensions(&current)?;
        if size != dimensions(native)? || current.GetGUID(&MF_MT_SUBTYPE)? != MFVideoFormat_RGB32 {
            return Err(MF_E_INVALIDMEDIATYPE.into());
        }
        let stride = current
            .GetUINT32(&MF_MT_DEFAULT_STRIDE)
            .map_or(-(size.width as i32 * 4), |value| value as i32);
        Ok(Layout { size, stride })
    }
}

#[derive(Clone, Copy)]
struct Layout {
    size: CameraResolution,
    stride: i32,
}

#[implement(IMFSourceReaderCallback)]
struct ReaderCallback {
    layout: Arc<Mutex<Option<Layout>>>,
    send: mpsc::SyncSender<Result<Option<Frame>>>,
}

impl IMFSourceReaderCallback_Impl for ReaderCallback_Impl {
    fn OnReadSample(
        &self,
        status: HRESULT,
        _: u32,
        flags: u32,
        _: i64,
        sample: Ref<IMFSample>,
    ) -> WinResult<()> {
        let frame = status.ok().map_err(camera_error).and_then(|()| {
            if flags & MF_SOURCE_READERF_ENDOFSTREAM.0 as u32 != 0 {
                return Err(CameraError::NotFound);
            }
            if flags
                & (MF_SOURCE_READERF_ERROR.0 | MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED.0) as u32
                != 0
            {
                return Err(CameraError::Failed);
            }
            let layout = *self.layout.lock().expect("camera format poisoned");
            match (sample.as_ref(), layout) {
                (Some(sample), Some(layout)) => sample_frame(sample, layout).map(Some),
                _ => Ok(None),
            }
        });
        let _ = self.send.try_send(frame);
        Ok(())
    }

    fn OnFlush(&self, _: u32) -> WinResult<()> {
        Ok(())
    }
    fn OnEvent(&self, _: u32, _: Ref<IMFMediaEvent>) -> WinResult<()> {
        Ok(())
    }
}

fn sample_frame(sample: &IMFSample, layout: Layout) -> Result<Frame> {
    let buffer = unsafe { sample.ConvertToContiguousBuffer() }.map_err(camera_error)?;
    let mut base = null_mut();
    let mut length = 0;
    let bytes = if let Ok(surface) = buffer.cast::<IMF2DBuffer2>() {
        let mut top = null_mut();
        let mut pitch = 0;
        unsafe {
            surface.Lock2DSize(
                MF2DBuffer_LockFlags_Read,
                &mut top,
                &mut pitch,
                &mut base,
                &mut length,
            )
        }
        .map_err(camera_error)?;
        let result = copy_rows(base, length, top, pitch, layout.size);
        unsafe {
            let _ = surface.Unlock2D();
        }
        result?
    } else {
        unsafe { buffer.Lock(&mut base, None, Some(&mut length)) }.map_err(camera_error)?;
        let top = if layout.stride < 0 {
            base.wrapping_add(
                layout.stride.unsigned_abs() as usize * (layout.size.height as usize - 1),
            )
        } else {
            base
        };
        let result = copy_rows(base, length, top, layout.stride, layout.size);
        unsafe {
            let _ = buffer.Unlock();
        }
        result?
    };
    Ok(Frame {
        width: layout.size.width,
        height: layout.size.height,
        stride: layout.size.width as usize * 4,
        format: PixelFormat::Bgra,
        data: bytes.into(),
        timestamp: Instant::now(),
        dirty_rects: None,
    })
}

fn copy_rows(
    base: *const u8,
    length: u32,
    top: *const u8,
    pitch: i32,
    size: CameraResolution,
) -> Result<Vec<u8>> {
    let row_bytes = size.width as usize * 4;
    let len = length as usize;
    if base.is_null() || top.is_null() || (pitch.unsigned_abs() as usize) < row_bytes {
        return Err(CameraError::Failed);
    }
    let first = (top as usize)
        .checked_sub(base as usize)
        .ok_or(CameraError::Failed)?;
    let mut output = Vec::with_capacity(row_bytes * size.height as usize);
    for row in 0..size.height as isize {
        let start = first
            .checked_add_signed(row * pitch as isize)
            .ok_or(CameraError::Failed)?;
        if start.checked_add(row_bytes).is_none_or(|end| end > len) {
            return Err(CameraError::Failed);
        }
        // SAFETY: Each row was checked against the locked buffer boundaries.
        output.extend_from_slice(unsafe { std::slice::from_raw_parts(base.add(start), row_bytes) });
    }
    Ok(output)
}
