use super::{device::*, *};
use std::{ffi::c_void, ptr::NonNull, sync::Mutex};

unsafe extern "C" {
    fn kd_voice_apple_permission() -> i32;
    fn kd_voice_apple_request(context: *mut c_void, done: extern "C" fn(*mut c_void, bool));
    fn kd_voice_apple_open(
        context: *mut c_void,
        capture: unsafe extern "C" fn(*mut c_void, *const f32, usize, u32),
        render: unsafe extern "C" fn(*mut c_void, *mut f32, usize),
        release: unsafe extern "C" fn(*mut c_void),
    ) -> *mut c_void;
    fn kd_voice_apple_close(device: *mut c_void);
}

pub(super) fn permission() -> MicrophonePermission {
    // SAFETY: A read-only AVFoundation authorization query.
    match unsafe { kd_voice_apple_permission() } {
        0 => MicrophonePermission::NotDetermined,
        3 => MicrophonePermission::Granted,
        _ => MicrophonePermission::Denied,
    }
}

pub(super) async fn request() -> Result<MicrophonePermission> {
    if permission() != MicrophonePermission::NotDetermined {
        return Ok(permission());
    }
    let (done, received) = tokio::sync::oneshot::channel::<bool>();
    extern "C" fn complete(context: *mut c_void, granted: bool) {
        // SAFETY: AVFoundation invokes the completion once, including on denial.
        let done = unsafe { Box::from_raw(context.cast::<tokio::sync::oneshot::Sender<bool>>()) };
        let _ = done.send(granted);
    }
    // SAFETY: The completion owns the allocation until AVFoundation replies.
    unsafe { kd_voice_apple_request(Box::into_raw(Box::new(done)).cast(), complete) };
    match received.await {
        Ok(true) => Ok(MicrophonePermission::Granted),
        Ok(false) => Ok(MicrophonePermission::Denied),
        Err(error) => Err(Error::Platform(error.to_string())),
    }
}

struct Callbacks {
    capture: Mutex<Capture>,
    speaker: Speaker,
}

unsafe extern "C" fn capture(context: *mut c_void, pcm: *const f32, len: usize, rate: u32) {
    // SAFETY: AVFoundation keeps the callback object and the PCM buffer live.
    let callbacks = unsafe { &*context.cast::<Callbacks>() };
    let pcm = unsafe { std::slice::from_raw_parts(pcm, len) };
    callbacks
        .capture
        .lock()
        .expect("voice capture poisoned")
        .push(pcm.iter().copied(), rate);
}

unsafe extern "C" fn render(context: *mut c_void, output: *mut f32, len: usize) {
    // SAFETY: The source node retains its callback object and owns the render buffer.
    let callbacks = unsafe { &*context.cast::<Callbacks>() };
    callbacks.speaker.fill(
        unsafe { std::slice::from_raw_parts_mut(output, len) },
        |value| value,
    );
}

unsafe extern "C" fn release(context: *mut c_void) {
    // SAFETY: The callback owner's dealloc releases the Box once, after its blocks.
    drop(unsafe { Box::from_raw(context.cast::<Callbacks>()) });
}

struct Device {
    engine: NonNull<c_void>,
    speaker: Speaker,
    _lease: DeviceLease,
}
// SAFETY: The engine handle is exclusively owned and is stopped before it is
// released; its realtime callbacks only access synchronized state they retain.
unsafe impl Send for Device {}
impl Drop for Device {
    fn drop(&mut self) {
        // SAFETY: The pointer is the retained owner returned by open.
        unsafe { kd_voice_apple_close(self.engine.as_ptr()) };
    }
}
impl VoicePlayback for Device {
    fn push(&mut self, samples: &[f32]) -> Result<()> {
        self.speaker.push(samples);
        Ok(())
    }
}

pub(super) fn open() -> Result<VoiceIo> {
    permission().check()?;
    let lease = DeviceLease::acquire()?;
    let speaker = Speaker::default();
    let (send, frames) = mpsc::channel(3);
    let callbacks = Box::new(Callbacks {
        capture: Mutex::new(Capture::new(send)),
        speaker: speaker.clone(),
    });
    // SAFETY: The native owner takes the callback allocation on success and failure.
    let engine =
        unsafe { kd_voice_apple_open(Box::into_raw(callbacks).cast(), capture, render, release) };
    let Some(engine) = NonNull::new(engine) else {
        permission().check()?;
        return Err(Error::Platform(
            "Could not start Apple voice processing".into(),
        ));
    };
    Ok(VoiceIo {
        capture: frames,
        playback: Box::new(Device {
            engine,
            speaker,
            _lease: lease,
        }),
    })
}
