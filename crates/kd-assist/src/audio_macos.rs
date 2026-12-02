use super::{Error, Framer, Result, async_mpsc};
use block2::RcBlock;
use dispatch2::{DispatchQueue, DispatchRetained};
use objc2::{
    AnyThread, DefinedClass, define_class, msg_send, rc::Retained, runtime::ProtocolObject,
};
use objc2_core_audio_types::{
    AudioBuffer, AudioBufferList, kAudioFormatFlagIsFloat, kAudioFormatFlagIsNonInterleaved,
};
use objc2_core_media::{CMAudioFormatDescriptionGetStreamBasicDescription, CMSampleBuffer};
use objc2_foundation::{
    NSArray, NSError, NSObject, NSObjectProtocol, NSOperatingSystemVersion, NSProcessInfo,
};
use objc2_screen_capture_kit::*;
use std::{
    ptr::NonNull,
    sync::{Mutex, mpsc},
    time::Duration,
};

define_class!(
    // SAFETY: NSObject subclass with synchronized Rust state and matching framework signatures.
    #[unsafe(super = NSObject)]
    #[name = "KDAudioStreamOutput"]
    #[ivars = Mutex<Framer>]
    struct Output;
    unsafe impl NSObjectProtocol for Output {}
    unsafe impl SCStreamOutput for Output {
        #[unsafe(method(stream:didOutputSampleBuffer:ofType:))]
        fn output(&self, _: &SCStream, sample: &CMSampleBuffer, kind: SCStreamOutputType) {
            if kind != SCStreamOutputType::Audio { return; }
            // SAFETY: Sample and its description stay retained throughout this callback.
            let result = unsafe { copy_audio(sample) };
            match result {
                Ok(pcm) => self.ivars().lock().expect("audio callback poisoned").push(&pcm),
                Err(error) => tracing::warn!(%error, "audio sample rejected"),
            }
        }
    }
);

unsafe fn copy_audio(sample: &CMSampleBuffer) -> Result<Vec<f32>> {
    // SAFETY: The framework supplies a live sample; all output pointers below refer to owned buffers.
    unsafe {
        let description = sample
            .format_description()
            .ok_or(Error::Invalid("audio description"))?;
        let format = CMAudioFormatDescriptionGetStreamBasicDescription(&description)
            .as_ref()
            .ok_or(Error::Invalid("audio format"))?;
        let count = sample.num_samples();
        if format.mSampleRate != 48000.0
            || format.mChannelsPerFrame != 2
            || format.mBitsPerChannel != 32
            || format.mFormatFlags & kAudioFormatFlagIsFloat == 0
            || !(1..=48000).contains(&count)
        {
            return Err(Error::Invalid("capture audio format"));
        }
        let count = count as usize;
        let planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0;
        let mut pcm = vec![0.0f32; count * 2];
        #[repr(C)]
        struct List {
            count: u32,
            buffers: [AudioBuffer; 2],
        }
        let mut list = List {
            count: if planar { 2 } else { 1 },
            buffers: [
                AudioBuffer {
                    mNumberChannels: if planar { 1 } else { 2 },
                    mDataByteSize: (count * if planar { 4 } else { 8 }) as u32,
                    mData: pcm.as_mut_ptr().cast(),
                },
                AudioBuffer {
                    mNumberChannels: 1,
                    mDataByteSize: (count * 4) as u32,
                    mData: pcm.as_mut_ptr().add(count).cast(),
                },
            ],
        };
        let pointer =
            NonNull::new((&mut list as *mut List).cast::<AudioBufferList>()).expect("stack list");
        if sample.copy_pcm_data_into_audio_buffer_list(0, count as i32, pointer) != 0 {
            return Err(Error::Invalid("audio buffer copy"));
        }
        if planar {
            Ok((0..count).flat_map(|i| [pcm[i], pcm[i + count]]).collect())
        } else {
            Ok(pcm)
        }
    }
}

pub(super) struct Session {
    stream: Retained<SCStream>,
    _output: Retained<Output>,
    _queue: DispatchRetained<DispatchQueue>,
}
impl Drop for Session {
    fn drop(&mut self) {
        // SAFETY: The stream is owned until the stop request has been submitted.
        unsafe {
            self.stream.stopCaptureWithCompletionHandler(None);
        }
    }
}
#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGPreflightScreenCaptureAccess() -> bool;
}
pub(super) fn start(send: async_mpsc::Sender<Vec<f32>>) -> Result<Session> {
    // SAFETY: Public, parameter-free permission query; it never opens a permission prompt.
    if !unsafe { CGPreflightScreenCaptureAccess() } {
        return Err(Error::Platform(
            "Screen Recording permission is not granted".into(),
        ));
    }
    let version = NSOperatingSystemVersion {
        majorVersion: 13,
        minorVersion: 0,
        patchVersion: 0,
    };
    if !NSProcessInfo::processInfo().isOperatingSystemAtLeastVersion(version) {
        return Err(Error::Unsupported(
            "system audio requires macOS 13 or later",
        ));
    }
    let (tx, rx) = mpsc::sync_channel(1);
    let callback = RcBlock::new(
        move |content: *mut SCShareableContent, error: *mut NSError| {
            // SAFETY: Retain the callback snapshot before returning to the framework.
            let value = unsafe {
                if let Some(error) = error.as_ref() {
                    Err(Error::Platform(error.to_string()))
                } else {
                    Retained::retain(content).ok_or(Error::Invalid("capture content"))
                }
            };
            let _ = tx.send(value);
        },
    );
    // SAFETY: The framework copies the block and owns its captures until completion.
    unsafe {
        SCShareableContent::getShareableContentWithCompletionHandler(&callback);
    }
    let content = rx
        .recv_timeout(Duration::from_secs(10))
        .map_err(|_| Error::Platform("audio permission or enumeration timed out".into()))??;
    let output = Output::alloc().set_ivars(Mutex::new(Framer::new(48000, 2, send)));
    // SAFETY: Initialize the allocated NSObject once, after Rust ivars are installed.
    let output: Retained<Output> = unsafe { msg_send![super(output), init] };
    let queue = DispatchQueue::new("capture.audio", None);
    // SAFETY: Typed retained objects live through stream setup; only Audio output is registered.
    let stream = unsafe {
        let display = content
            .displays()
            .into_iter()
            .next()
            .ok_or(Error::Unsupported("no display for audio capture"))?;
        let filter = SCContentFilter::initWithDisplay_excludingWindows(
            SCContentFilter::alloc(),
            &display,
            &NSArray::new(),
        );
        let config = SCStreamConfiguration::new();
        config.setWidth(2);
        config.setHeight(2);
        config.setCapturesAudio(true);
        config.setExcludesCurrentProcessAudio(true);
        config.setSampleRate(48000);
        config.setChannelCount(2);
        let stream = SCStream::initWithFilter_configuration_delegate(
            SCStream::alloc(),
            &filter,
            &config,
            None,
        );
        stream
            .addStreamOutput_type_sampleHandlerQueue_error(
                ProtocolObject::from_ref(&*output),
                SCStreamOutputType::Audio,
                Some(&queue),
            )
            .map_err(|e| Error::Platform(e.to_string()))?;
        stream
    };
    let (tx, rx) = mpsc::sync_channel(1);
    let callback = RcBlock::new(move |error: *mut NSError| {
        // SAFETY: NSError is valid during completion.
        let result = unsafe { error.as_ref() }
            .map(|e| Error::Platform(e.to_string()))
            .map_or(Ok(()), Err);
        let _ = tx.send(result);
    });
    // SAFETY: Completion block is copied by the stream.
    unsafe {
        stream.startCaptureWithCompletionHandler(Some(&callback));
    }
    rx.recv_timeout(Duration::from_secs(10))
        .map_err(|_| Error::Platform("starting audio capture timed out".into()))??;
    Ok(Session {
        stream,
        _output: output,
        _queue: queue,
    })
}
