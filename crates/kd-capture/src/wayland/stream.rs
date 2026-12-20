use std::{
    cell::RefCell,
    os::fd::IntoRawFd,
    rc::Rc,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc,
    },
    thread,
    time::{Duration, Instant},
};

use kd_portal::PortalSession;
use libspa_sys as sys;
use pipewire::{
    self as pw,
    prelude::ListenerBuilderT,
    spa::{
        Direction,
        pod::{ChoiceValue, Object, Value},
        utils::{Choice, ChoiceEnum, ChoiceFlags, Fraction, Id, Rectangle},
    },
    stream::{Stream, StreamFlags, StreamState},
};

use crate::pipewire_support::{property, serialize};
use crate::{CaptureError, CaptureOptions, CpuFrame, Frame, FrameSender, PixelFormat, Result};

use super::{
    Desktop, Display,
    cursor::{self, CursorUpdate},
    platform,
};

pub(super) type Dimensions = (u32, u32);
const START_TIMEOUT: Duration = Duration::from_secs(10);
const FIRST_FRAME_TIMEOUT: Duration = Duration::from_secs(4);
const LOOP_INTERVAL: Duration = Duration::from_millis(50);

pub(super) struct Output {
    pub desktop: Arc<Desktop>,
    pub options: CaptureOptions,
    pub sender: FrameSender,
}

pub(super) struct Worker {
    stop: Arc<AtomicBool>,
    thread: Option<thread::JoinHandle<()>>,
}

impl Worker {
    pub(super) fn launch(
        session: PortalSession,
        display: Arc<Display>,
        output: Option<Output>,
    ) -> Result<(Self, mpsc::Receiver<Result<()>>)> {
        let stop = Arc::new(AtomicBool::new(false));
        let stopped = stop.clone();
        let (ready, startup) = mpsc::sync_channel(1);
        let thread = thread::Builder::new()
            .name("capture-pipewire".into())
            .spawn(move || {
                let node_id = display.monitor.node_id;
                let output = output.map(Arc::new);
                let mut ready = Some(ready);
                let mut result = capture(&session, &display, output.as_ref(), &stopped, &mut ready);
                if output.is_some()
                    && ready.is_some()
                    && matches!(result, Err(CaptureError::Timeout(_)))
                    && !session.is_closed()
                    && !stopped.load(Ordering::Acquire)
                {
                    tracing::debug!(node_id, "retrying PipeWire video startup");
                    result = capture(&session, &display, output.as_ref(), &stopped, &mut ready);
                }
                if let Some(ready) = ready {
                    let _ = ready.send(result);
                } else if let Err(error) = result {
                    tracing::warn!(%error, node_id, "PipeWire capture ended");
                }
                if let Some(output) = output {
                    output.desktop.hide_cursor(&display.monitor.id);
                }
            })
            .map_err(platform)?;
        Ok((
            Self {
                stop,
                thread: Some(thread),
            },
            startup,
        ))
    }
}

impl Drop for Worker {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

pub(super) fn wait_until_ready(ready: &mpsc::Receiver<Result<()>>) -> Result<()> {
    ready
        .recv_timeout(START_TIMEOUT)
        .map_err(|error| match error {
            mpsc::RecvTimeoutError::Timeout => {
                CaptureError::Timeout("negotiating a PipeWire video stream")
            }
            error => platform(error),
        })?
}

#[derive(Default)]
struct State {
    video: Option<sys::spa_video_info_raw>,
    error: Option<CaptureError>,
    last_frame: Option<Instant>,
    cursor: CursorUpdate,
}

fn capture(
    session: &PortalSession,
    display: &Arc<Display>,
    output: Option<&Arc<Output>>,
    stopped: &AtomicBool,
    ready: &mut Option<mpsc::SyncSender<Result<()>>>,
) -> Result<()> {
    use libspa_sys as spa_sys;

    let node = display.monitor.node_id;
    let cursor_metadata = session.cursor_metadata();
    let fd = session.open_pipewire().map_err(platform)?;
    let main = pw::MainLoop::new().map_err(platform)?;
    let context = pw::Context::new(&main).map_err(platform)?;
    let core = context
        .connect_fd(fd.into_raw_fd(), None)
        .map_err(platform)?;
    let mut stream = Stream::new(
        &core,
        "Desktop capture",
        pw::Properties::from_dict(&pw::spa::static_dict! {
            "media.type" => "Video",
            "media.category" => "Capture",
            "media.role" => "Screen",
        }),
    )
    .map_err(platform)?;
    let state = Rc::new(RefCell::new(State::default()));
    let format_display = display.clone();
    let process_output = output.cloned();
    let process_display = display.clone();
    let period =
        output.map(|output| Duration::from_secs_f64(1.0 / f64::from(output.options.target_fps)));
    let _listener = stream
        .add_local_listener_with_user_data(state.clone())
        .state_changed({
            let state = state.clone();
            move |previous, current| {
                let error = match (previous, current) {
                    (_, StreamState::Error(message)) => Some(platform(message)),
                    (StreamState::Paused | StreamState::Streaming, StreamState::Unconnected) => {
                        Some(platform("the PipeWire stream disconnected"))
                    }
                    _ => None,
                };
                if error.is_some() {
                    state.borrow_mut().error = error;
                }
            }
        })
        .param_changed(move |id, state, param| {
            if id == sys::SPA_PARAM_Format {
                let mut state = state.borrow_mut();
                state.video = None;
                if param.is_null() {
                    return;
                }
                // SAFETY: PipeWire owns the format POD for this callback.
                match unsafe { parse_format(param) } {
                    Ok(video) => {
                        *format_display.pixels.lock().unwrap() =
                            (video.size.width, video.size.height);
                        state.video = Some(video);
                    }
                    Err(error) => state.error = Some(error),
                }
            }
        })
        .process(move |stream, state| {
            // SAFETY: buffers dequeued here belong to this stream and we return
            // them before leaving the callback. Views never outlive the dequeue.
            let buffer = unsafe { stream.dequeue_raw_buffer() };
            if !buffer.is_null() {
                if let Some(output) = &process_output
                    && let Some(period) = period
                    && let Some(buffer) = unsafe { (*buffer).buffer.as_ref() }
                {
                    output.process(
                        &process_display,
                        &mut state.borrow_mut(),
                        buffer,
                        cursor_metadata,
                        period,
                    );
                }
                // SAFETY: this is the same non-null buffer dequeued above.
                unsafe { stream.queue_raw_buffer(buffer) };
            }
        })
        .register()
        .map_err(platform)?;
    let params = stream_params(cursor_metadata)?;
    let mut pods: Vec<_> = params.iter().map(|param| param.as_ptr().cast()).collect();
    stream
        .connect(
            Direction::Input,
            Some(node),
            StreamFlags::AUTOCONNECT | StreamFlags::MAP_BUFFERS,
            &mut pods,
        )
        .map_err(platform)?;

    let started = Instant::now();
    while !stopped.load(Ordering::Acquire)
        && !session.is_closed()
        && !output.is_some_and(|output| output.sender.is_closed())
    {
        if main.iterate(LOOP_INTERVAL) < 0 {
            return Err(platform("the PipeWire event loop failed"));
        }
        let mut state = state.borrow_mut();
        if let Some(error) = state.error.take() {
            return Err(error);
        }
        if ready.is_some() {
            if state.last_frame.is_some() || (output.is_none() && state.video.is_some()) {
                if let Some(ready) = ready.take() {
                    let _ = ready.send(Ok(()));
                }
                if output.is_none() {
                    return Ok(());
                }
            } else if output.is_some() && started.elapsed() >= FIRST_FRAME_TIMEOUT {
                return Err(CaptureError::Timeout(
                    "waiting for the first PipeWire video frame",
                ));
            } else if started.elapsed() >= START_TIMEOUT {
                return Err(CaptureError::Timeout("negotiating a PipeWire video stream"));
            }
        }
    }
    if ready.is_some() {
        return Err(platform(kd_portal::PortalError::Closed));
    }
    Ok(())
}

fn format() -> Object {
    Object {
        type_: sys::SPA_TYPE_OBJECT_Format,
        id: sys::SPA_PARAM_EnumFormat,
        properties: vec![
            property(
                sys::SPA_FORMAT_mediaType,
                Value::Id(Id(sys::SPA_MEDIA_TYPE_video)),
            ),
            property(
                sys::SPA_FORMAT_mediaSubtype,
                Value::Id(Id(sys::SPA_MEDIA_SUBTYPE_raw)),
            ),
            property(
                sys::SPA_FORMAT_VIDEO_format,
                Value::Choice(ChoiceValue::Id(Choice(
                    ChoiceFlags::empty(),
                    ChoiceEnum::Enum {
                        default: Id(sys::SPA_VIDEO_FORMAT_BGRx),
                        alternatives: [
                            sys::SPA_VIDEO_FORMAT_BGRx,
                            sys::SPA_VIDEO_FORMAT_BGRA,
                            sys::SPA_VIDEO_FORMAT_RGBx,
                            sys::SPA_VIDEO_FORMAT_RGBA,
                        ]
                        .into_iter()
                        .map(Id)
                        .collect(),
                    },
                ))),
            ),
            property(
                sys::SPA_FORMAT_VIDEO_size,
                Value::Choice(ChoiceValue::Rectangle(Choice(
                    ChoiceFlags::empty(),
                    ChoiceEnum::Range {
                        default: Rectangle {
                            width: 1280,
                            height: 720,
                        },
                        min: Rectangle {
                            width: 1,
                            height: 1,
                        },
                        max: Rectangle {
                            width: 16383,
                            height: 16383,
                        },
                    },
                ))),
            ),
            // The 0.3.48 raw video parser requires a framerate. Zero allows
            // variable-rate compositor streams, and delivery is throttled below.
            property(
                sys::SPA_FORMAT_VIDEO_framerate,
                Value::Choice(ChoiceValue::Fraction(Choice(
                    ChoiceFlags::empty(),
                    ChoiceEnum::Range {
                        default: Fraction { num: 0, denom: 1 },
                        min: Fraction { num: 0, denom: 1 },
                        max: Fraction {
                            num: 1000,
                            denom: 1,
                        },
                    },
                ))),
            ),
        ],
    }
}

unsafe fn parse_format(param: *const sys::spa_pod) -> Result<sys::spa_video_info_raw> {
    // SAFETY: the result structure consists of integers and nested integer structs.
    let mut video: sys::spa_video_info_raw = unsafe { std::mem::zeroed() };
    // SAFETY: the caller owns a valid format POD for this callback. The parser
    // and its result structure are built from the installed SPA headers.
    if unsafe { sys::spa_format_video_raw_parse(param, &mut video) } < 0 {
        return Err(platform("could not parse the PipeWire video format"));
    }
    if !(1..=16383).contains(&video.size.width)
        || !(1..=16383).contains(&video.size.height)
        || u64::from(video.size.width) * u64::from(video.size.height) > 33_554_432
    {
        return Err(platform("invalid PipeWire frame dimensions"));
    }
    Ok(video)
}

fn stream_params(cursor: bool) -> Result<Vec<Vec<u64>>> {
    let types = (1 << sys::SPA_DATA_MemFd) | (1 << sys::SPA_DATA_MemPtr);
    // PipeWire can reuse the buffer pool allocated during the display probe.
    // Advertise the capture requirements before that first link is negotiated.
    let buffers = Object {
        type_: sys::SPA_TYPE_OBJECT_ParamBuffers,
        id: sys::SPA_PARAM_Buffers,
        properties: vec![
            property(
                sys::SPA_PARAM_BUFFERS_buffers,
                Value::Choice(ChoiceValue::Int(Choice(
                    ChoiceFlags::empty(),
                    ChoiceEnum::Range {
                        default: 4,
                        min: 2,
                        max: 16,
                    },
                ))),
            ),
            property(
                sys::SPA_PARAM_BUFFERS_dataType,
                Value::Choice(ChoiceValue::Int(Choice(
                    ChoiceFlags::empty(),
                    ChoiceEnum::Flags {
                        default: types,
                        flags: vec![types],
                    },
                ))),
            ),
        ],
    };
    let mut params = vec![format(), buffers];
    if cursor {
        let size = |side: i32| {
            (size_of::<sys::spa_meta_cursor>() + size_of::<sys::spa_meta_bitmap>()) as i32
                + side * side * 4
        };
        params.push(Object {
            type_: sys::SPA_TYPE_OBJECT_ParamMeta,
            id: sys::SPA_PARAM_Meta,
            properties: vec![
                property(
                    sys::SPA_PARAM_META_type,
                    Value::Id(Id(sys::SPA_META_Cursor)),
                ),
                property(
                    sys::SPA_PARAM_META_size,
                    Value::Choice(ChoiceValue::Int(Choice(
                        ChoiceFlags::empty(),
                        ChoiceEnum::Range {
                            default: size(256),
                            min: size(1),
                            max: size(512),
                        },
                    ))),
                ),
            ],
        });
    }
    params.into_iter().map(serialize).collect()
}

impl Output {
    fn process(
        &self,
        display: &Display,
        state: &mut State,
        buffer: &sys::spa_buffer,
        cursor_metadata: bool,
        period: Duration,
    ) {
        let Some(video) = state.video else { return };
        if cursor_metadata && let Some(cursor) = cursor::metadata(buffer) {
            state
                .cursor
                .update(cursor, &self.desktop, &display.monitor.id);
        }
        let timestamp = Instant::now();
        if self.sender.is_closed()
            || state
                .last_frame
                .is_some_and(|last| timestamp - last < period)
        {
            return;
        }
        if let Some((bytes, stride)) = buffer_pixels(buffer)
            && let Some(mut frame) = video_frame(video, bytes, stride, timestamp)
        {
            if self.options.show_cursor {
                state.cursor.composite(&mut frame);
            }
            self.sender.send(frame);
            state.last_frame = Some(timestamp);
        }
    }
}

fn buffer_pixels(buffer: &sys::spa_buffer) -> Option<(&[u8], i32)> {
    if buffer.n_datas != 1 {
        return None;
    }
    // SAFETY: the mapped SPA buffer and its single data plane are owned by the
    // stream until it is queued again. No slice escapes the process callback.
    let data = unsafe { buffer.datas.as_ref()? };
    if !matches!(data.type_, sys::SPA_DATA_MemFd | sys::SPA_DATA_MemPtr)
        || data.data.is_null()
        || data.maxsize == 0
    {
        return None;
    }
    // SAFETY: SPA provides the chunk alongside the valid mapped plane above.
    let chunk = unsafe { data.chunk.as_ref()? };
    if chunk.size == 0 || chunk.flags & sys::SPA_CHUNK_FLAG_CORRUPTED as i32 != 0 {
        return None;
    }
    let offset = chunk.offset % data.maxsize;
    let size = chunk.size.min(data.maxsize).min(data.maxsize - offset) as usize;
    // SAFETY: MAP_BUFFERS maps MemFd planes. Offset and size are within maxsize;
    // MemPtr already points to the beginning of the plane.
    let pixels =
        unsafe { std::slice::from_raw_parts(data.data.cast::<u8>().add(offset as usize), size) };
    Some((pixels, chunk.stride))
}

pub(super) fn copy_pixels(
    format: sys::spa_video_format,
    width: u32,
    height: u32,
    bytes: &[u8],
    stride: i32,
    rgba: bool,
) -> Option<Vec<u8>> {
    let red_first = matches!(
        format,
        sys::SPA_VIDEO_FORMAT_RGBx | sys::SPA_VIDEO_FORMAT_RGBA
    );
    let opaque = matches!(
        format,
        sys::SPA_VIDEO_FORMAT_BGRx | sys::SPA_VIDEO_FORMAT_RGBx
    );
    if !matches!(
        format,
        sys::SPA_VIDEO_FORMAT_BGRA
            | sys::SPA_VIDEO_FORMAT_BGRx
            | sys::SPA_VIDEO_FORMAT_RGBA
            | sys::SPA_VIDEO_FORMAT_RGBx
    ) {
        return None;
    }
    let row = width as usize * 4;
    let pitch = if stride == 0 {
        row
    } else {
        stride.unsigned_abs() as usize
    };
    let height = height as usize;
    if row == 0
        || height == 0
        || pitch < row
        || pitch.checked_mul(height - 1)?.checked_add(row)? > bytes.len()
    {
        return None;
    }
    let mut result = Vec::with_capacity(row * height);
    for y in 0..height {
        let offset = pitch * if stride < 0 { height - 1 - y } else { y };
        result.extend_from_slice(&bytes[offset..offset + row]);
    }
    if red_first != rgba || opaque {
        for pixel in result.chunks_exact_mut(4) {
            if red_first != rgba {
                pixel.swap(0, 2);
            }
            if opaque {
                pixel[3] = 255;
            }
        }
    }
    Some(result)
}

fn video_frame(
    video: sys::spa_video_info_raw,
    bytes: &[u8],
    stride: i32,
    timestamp: Instant,
) -> Option<Frame> {
    let sys::spa_rectangle { width, height } = video.size;
    Some(
        CpuFrame {
            width,
            height,
            stride: width as usize * 4,
            format: PixelFormat::Bgra,
            data: copy_pixels(video.format, width, height, bytes, stride, false)?.into(),
            timestamp,
            dirty_rects: None,
        }
        .into(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use pipewire::spa::pod::deserialize::PodDeserializer;

    #[test]
    fn display_probe_advertises_multiple_buffers_at_connect() {
        let params = stream_params(false).unwrap();
        let bytes: Vec<_> = params[1]
            .iter()
            .flat_map(|word| word.to_ne_bytes())
            .collect();
        let (_, Value::Object(buffers)) = PodDeserializer::deserialize_from(&bytes).unwrap() else {
            panic!("expected a buffer parameter object");
        };
        assert_eq!(buffers.id, sys::SPA_PARAM_Buffers);
        assert!(buffers.properties.iter().any(|param| {
            param.key == sys::SPA_PARAM_BUFFERS_buffers
                && matches!(
                    param.value,
                    Value::Choice(ChoiceValue::Int(Choice(
                        _,
                        ChoiceEnum::Range { min: 2, .. }
                    )))
                )
        }));
    }

    #[test]
    fn pipewire_video_is_copied_to_bgra_and_checks_the_chunk() {
        let mut negotiated = format();
        negotiated.id = sys::SPA_PARAM_Format;
        negotiated.properties[2].value = Value::Id(Id(sys::SPA_VIDEO_FORMAT_RGBx));
        negotiated.properties[3].value = Value::Rectangle(Rectangle {
            width: 1,
            height: 2,
        });
        negotiated.properties[4].value = Value::Fraction(Fraction { num: 0, denom: 1 });
        let pod = serialize(negotiated).unwrap();
        // SAFETY: pod is an aligned, fully serialized SPA format object.
        let mut format = unsafe { parse_format(pod.as_ptr().cast()) }.unwrap();
        let padded = [6, 8, 9, 0, 0, 0, 0, 0, 16, 18, 19, 50];
        let frame = video_frame(format, &padded, 8, Instant::now()).unwrap();
        assert_eq!(frame.stride, 4);
        assert_eq!(&frame.data[..], &[9, 8, 6, 255, 19, 18, 16, 255]);
        format.format = sys::SPA_VIDEO_FORMAT_BGRA;
        let frame = video_frame(format, &padded, -8, Instant::now()).unwrap();
        assert_eq!(&frame.data[..], &[16, 18, 19, 50, 6, 8, 9, 0]);
        assert!(video_frame(format, &padded[..11], 8, Instant::now()).is_none());
        assert!(video_frame(format, &padded, 3, Instant::now()).is_none());
    }
}
