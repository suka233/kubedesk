use std::{
    cell::RefCell,
    ffi::{CStr, c_char},
    io::Cursor,
    sync::{
        Arc, OnceLock,
        atomic::{AtomicBool, Ordering},
        mpsc,
    },
    thread::{self, JoinHandle},
    time::Duration,
};

use libspa_sys as spa_sys;
use pipewire::{
    self as pw,
    prelude::ListenerBuilderT,
    spa::{
        Direction,
        data::ChunkFlags,
        pod::{Object, Property, PropertyFlags, Value, ValueArray, serialize::PodSerializer},
        utils::Id,
    },
    stream::{Stream, StreamFlags, StreamState},
};

use crate::{CaptureError, Result};

const START_TIMEOUT: Duration = Duration::from_secs(2);
const LOOP_INTERVAL: Duration = Duration::from_millis(50);
const STEREO_FRAME_BYTES: usize = 2 * size_of::<f32>();

unsafe extern "C" {
    fn kd_pipewire_load() -> *const c_char;
}

pub(crate) fn ensure_loaded() -> Result<()> {
    static LOADED: OnceLock<std::result::Result<(), String>> = OnceLock::new();
    LOADED
        .get_or_init(|| {
            // SAFETY: OnceLock serializes the initialization. On error the
            // shim returns a static string or the current thread's dlerror.
            let error = unsafe { kd_pipewire_load() };
            if error.is_null() {
                return Ok(());
            }
            let error = unsafe { CStr::from_ptr(error) }.to_string_lossy();
            Err(format!("PipeWire unavailable: {error}"))
        })
        .as_ref()
        .copied()
        .map_err(|error| CaptureError::Platform(error.clone()))
}

/// PipeWire capture of the default output's monitor.
pub struct OutputMonitor {
    stop: Arc<AtomicBool>,
    worker: Option<JoinHandle<()>>,
}

impl OutputMonitor {
    /// Opens native 48 kHz, stereo float capture. Blocks until the monitor is streaming.
    pub fn start(samples: impl FnMut(&[f32]) + Send + 'static) -> Result<Self> {
        ensure_loaded()?;
        let stop = Arc::new(AtomicBool::new(false));
        let stopped = stop.clone();
        let (ready, started) = mpsc::sync_channel(1);
        let worker = thread::Builder::new()
            .name("pipewire-audio".into())
            .spawn(move || {
                let mut ready = Some(ready);
                let result = capture(samples, &stopped, &mut ready);
                if let Some(ready) = ready {
                    let _ = ready.send(result);
                } else if let Err(error) = result {
                    tracing::debug!(%error, "PipeWire output monitor ended");
                }
            })
            .map_err(platform)?;
        let monitor = Self {
            stop,
            worker: Some(worker),
        };
        started
            .recv_timeout(START_TIMEOUT)
            .map_err(|error| match error {
                mpsc::RecvTimeoutError::Timeout => {
                    CaptureError::Timeout("opening the PipeWire output monitor")
                }
                mpsc::RecvTimeoutError::Disconnected => platform(error),
            })??;
        Ok(monitor)
    }
}

impl Drop for OutputMonitor {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

fn capture(
    samples: impl FnMut(&[f32]) + 'static,
    stopped: &AtomicBool,
    ready: &mut Option<mpsc::SyncSender<Result<()>>>,
) -> Result<()> {
    let main = pw::MainLoop::new().map_err(platform)?;
    let context = pw::Context::new(&main).map_err(platform)?;
    let core = context.connect(None).map_err(platform)?;
    let mut stream = Stream::new(
        &core,
        "Desktop audio",
        pw::Properties::from_dict(&pw::spa::static_dict! {
            "media.type" => "Audio",
            "media.category" => "Capture",
            "stream.capture.sink" => "true",
        }),
    )
    .map_err(platform)?;
    let samples = RefCell::new(samples);
    let _listener = stream
        .add_local_listener_with_user_data(Vec::new())
        .process(move |stream, pcm| {
            let Some(mut buffer) = stream.dequeue_buffer() else {
                return;
            };
            let [data] = buffer.datas_mut() else {
                return;
            };
            let chunk = data.chunk();
            if chunk.flags().contains(ChunkFlags::CORRUPTED) {
                return;
            }
            let (offset, size) = (chunk.offset() as usize, chunk.size() as usize);
            if let Some(data) = data.data() {
                read_samples(data, offset, size, pcm);
                if !pcm.is_empty() {
                    (samples.borrow_mut())(pcm);
                }
            }
        })
        .register()
        .map_err(platform)?;
    let format = serialize(audio_format())?;
    stream
        .connect(
            Direction::Input,
            None,
            StreamFlags::AUTOCONNECT | StreamFlags::MAP_BUFFERS,
            &mut [format.as_ptr().cast()],
        )
        .map_err(platform)?;
    while !stopped.load(Ordering::Acquire) {
        if main.iterate(LOOP_INTERVAL) < 0 {
            return Err(platform("the PipeWire event loop failed"));
        }
        match stream.state() {
            StreamState::Streaming => {
                if let Some(ready) = ready.take() {
                    let _ = ready.send(Ok(()));
                }
            }
            StreamState::Error(error) => return Err(platform(error)),
            StreamState::Unconnected => return Err(platform("the PipeWire monitor disconnected")),
            _ => {}
        }
    }
    Ok(())
}

fn read_samples(data: &[u8], offset: usize, size: usize, pcm: &mut Vec<f32>) {
    pcm.clear();
    if data.is_empty() {
        return;
    }
    let start = offset % data.len();
    let size = size.min(data.len());
    let first = size.min(data.len() - start);
    let mut bytes = data[start..start + first]
        .iter()
        .chain(&data[..size - first]);
    for _ in 0..size / STEREO_FRAME_BYTES {
        for _ in 0..2 {
            let sample = f32::from_le_bytes(std::array::from_fn(|_| {
                *bytes.next().expect("complete sample")
            }));
            pcm.push(if sample.is_finite() { sample } else { 0.0 });
        }
    }
}

fn audio_format() -> Object {
    Object {
        type_: spa_sys::SPA_TYPE_OBJECT_Format,
        id: spa_sys::SPA_PARAM_EnumFormat,
        properties: vec![
            property(
                spa_sys::SPA_FORMAT_mediaType,
                Value::Id(Id(spa_sys::SPA_MEDIA_TYPE_audio)),
            ),
            property(
                spa_sys::SPA_FORMAT_mediaSubtype,
                Value::Id(Id(spa_sys::SPA_MEDIA_SUBTYPE_raw)),
            ),
            property(
                spa_sys::SPA_FORMAT_AUDIO_format,
                Value::Id(Id(spa_sys::SPA_AUDIO_FORMAT_F32_LE)),
            ),
            property(spa_sys::SPA_FORMAT_AUDIO_rate, Value::Int(48_000)),
            property(spa_sys::SPA_FORMAT_AUDIO_channels, Value::Int(2)),
            property(
                spa_sys::SPA_FORMAT_AUDIO_position,
                Value::ValueArray(ValueArray::Id(vec![
                    Id(spa_sys::SPA_AUDIO_CHANNEL_FL),
                    Id(spa_sys::SPA_AUDIO_CHANNEL_FR),
                ])),
            ),
        ],
    }
}

fn platform(error: impl std::fmt::Display) -> CaptureError {
    CaptureError::Platform(error.to_string())
}

pub(crate) fn serialize(object: Object) -> Result<Vec<u64>> {
    let (bytes, _) = PodSerializer::serialize(Cursor::new(Vec::new()), &Value::Object(object))
        .map_err(platform)?;
    // Keep SPA's eight-byte alignment when passing the serialized bytes to C.
    Ok(bytes
        .into_inner()
        .chunks(8)
        .map(|chunk| {
            let mut word = [0; 8];
            word[..chunk.len()].copy_from_slice(chunk);
            u64::from_ne_bytes(word)
        })
        .collect())
}

pub(crate) fn property(key: u32, value: Value) -> Property {
    Property {
        key,
        flags: PropertyFlags::empty(),
        value,
    }
}

#[cfg(test)]
mod tests {
    use super::read_samples;

    #[test]
    fn decodes_stereo_with_a_wrapping_chunk_and_replaces_non_finite_samples() {
        let mut data: Vec<_> = [0.5f32, f32::NAN, -0.25, 1.0]
            .into_iter()
            .flat_map(f32::to_le_bytes)
            .collect();
        data.rotate_right(6);
        let mut pcm = Vec::new();
        read_samples(&data, 22, 100, &mut pcm);
        assert_eq!(pcm, [0.5, 0.0, -0.25, 1.0]);
        read_samples(&data, 6, 7, &mut pcm);
        assert!(pcm.is_empty());
    }
}
