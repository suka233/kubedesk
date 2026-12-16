use std::sync::{Arc, Mutex};

use async_trait::async_trait;
use kd_codec::{CodecKind, EncodedPacket, EncoderConfig, Error, RawFrame, VideoEncoder};
use kd_session::runtime::{DisplayFrameReceiver, EncoderFactory};

#[derive(Clone, Default)]
pub struct EncodeFailures(Arc<Mutex<Faults>>);

#[derive(Default)]
struct Faults {
    target: (u32, u32),
    next_timeout: bool,
    persistent: bool,
    failures: usize,
    rebuilds: usize,
    keyframe: Option<i64>,
}

impl EncodeFailures {
    pub fn wrap(&self, inner: Box<dyn EncoderFactory>) -> Box<dyn EncoderFactory> {
        Box::new(Factory {
            faults: self.clone(),
            inner,
        })
    }

    pub fn timeout_next(&self, target: (u32, u32)) {
        *self.0.lock().unwrap() = Faults {
            target,
            next_timeout: true,
            ..Default::default()
        };
    }

    pub fn fail_every_frame(&self, target: (u32, u32)) {
        *self.0.lock().unwrap() = Faults {
            target,
            persistent: true,
            ..Default::default()
        };
    }

    pub fn counts(&self) -> (usize, usize) {
        let faults = self.0.lock().unwrap();
        (faults.failures, faults.rebuilds)
    }

    pub async fn recovered_keyframe(&self, frames: &mut DisplayFrameReceiver) -> i64 {
        loop {
            let frame = frames.recv().await.expect("display stream closed");
            if self.0.lock().unwrap().keyframe == Some(frame.pixels.pts) {
                return frame.pixels.pts;
            }
        }
    }
}

struct Factory {
    faults: EncodeFailures,
    inner: Box<dyn EncoderFactory>,
}

#[async_trait(?Send)]
impl EncoderFactory for Factory {
    fn available(&self) -> &[CodecKind] {
        self.inner.available()
    }

    async fn app_stage_limit(&self, kind: CodecKind) -> Option<(u32, u32)> {
        self.inner.app_stage_limit(kind).await
    }

    fn create(
        &self,
        kind: CodecKind,
        config: EncoderConfig,
    ) -> kd_codec::Result<Box<dyn VideoEncoder>> {
        let size = (config.width, config.height);
        let encoder = self.inner.create(kind, config)?;
        let mut faults = self.faults.0.lock().unwrap();
        let rebuilt = faults.target == size && faults.failures != 0;
        faults.rebuilds += usize::from(rebuilt);
        Ok(Box::new(FaultyEncoder {
            encoder,
            state: self.faults.clone(),
            size,
            rebuilt,
        }))
    }
}

struct FaultyEncoder {
    encoder: Box<dyn VideoEncoder>,
    state: EncodeFailures,
    size: (u32, u32),
    rebuilt: bool,
}

impl VideoEncoder for FaultyEncoder {
    fn encode(
        &mut self,
        frame: &RawFrame<'_>,
        force: bool,
    ) -> kd_codec::Result<Vec<EncodedPacket>> {
        {
            let mut faults = self.state.0.lock().unwrap();
            if faults.target == self.size {
                if std::mem::take(&mut faults.next_timeout) {
                    faults.failures += 1;
                    return Err(Error::WorkerTimedOut {
                        operation: "encode video",
                    });
                }
                if faults.persistent {
                    faults.failures += 1;
                    return Err(Error::Codec {
                        operation: "encode video",
                        message: "injected frame failure".into(),
                    });
                }
                if self.rebuilt && faults.keyframe.is_some() {
                    // Keep the first recovered frame observable through the latest-frame receiver.
                    return Ok(Vec::new());
                }
            }
        }
        let packets = self.encoder.encode(frame, force)?;
        if self.rebuilt {
            assert!(
                force,
                "first frame from a replacement encoder must be forced"
            );
            let [packet] = packets.as_slice() else {
                panic!("expected one recovery packet");
            };
            assert!(packet.keyframe);
            self.state.0.lock().unwrap().keyframe = Some(packet.pts);
        }
        Ok(packets)
    }

    fn set_bitrate(&mut self, kbps: u32) -> kd_codec::Result<()> {
        self.encoder.set_bitrate(kbps)
    }

    fn set_framerate(&mut self, fps: u32) -> kd_codec::Result<()> {
        self.encoder.set_framerate(fps)
    }

    fn request_keyframe(&mut self) {
        self.encoder.request_keyframe();
    }
}
