//! Camera inventory and video-only capture, independent of screen capture.

use std::time::{Duration, Instant};

use async_trait::async_trait;
use serde::{Deserialize, Serialize};

use crate::{CpuFrame as Frame, PixelFormat};

#[cfg(target_os = "macos")]
mod apple;
#[cfg(windows)]
mod windows;

/// Default capture limits.
pub const MAX_WIDTH: u32 = 1280;
/// Default capture limits.
pub const MAX_HEIGHT: u32 = 720;
/// Default capture limits.
pub const MAX_FPS: u32 = 30;

/// A name and stable, host-local device number.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct CameraDevice {
    pub id: u32,
    pub name: String,
    pub resolutions: Vec<CameraResolution>,
}

/// A supported device size, before applying the streaming limits.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
pub struct CameraResolution {
    pub width: u32,
    pub height: u32,
}

/// Stable failures at the camera, authorization, and transport boundaries.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, thiserror::Error)]
#[serde(rename_all = "snake_case")]
pub enum CameraError {
    #[error("camera access is disabled by policy")]
    PolicyDisabled,
    #[error("the host declined this camera request")]
    Denied,
    #[error("the operating system denied camera access")]
    PermissionDenied,
    #[error("the camera is in use")]
    Busy,
    #[error("the camera no longer exists")]
    NotFound,
    #[error("camera access is unavailable in this session")]
    Unavailable,
    #[error("the camera operation timed out")]
    Timeout,
    #[error("the camera stream failed")]
    Failed,
    #[error("the host revoked this camera request")]
    Revoked,
}

impl CameraError {
    /// A machine-readable application error independent of platform diagnostics.
    pub fn code(self) -> &'static str {
        match self {
            Self::PolicyDisabled => "camera_policy_disabled",
            Self::Denied => "camera_denied",
            Self::PermissionDenied => "camera_permission_denied",
            Self::Busy => "camera_busy",
            Self::NotFound => "camera_not_found",
            Self::Unavailable => "camera_unavailable",
            Self::Timeout => "camera_timeout",
            Self::Failed => "camera_failed",
            Self::Revoked => "camera_revoked",
        }
    }
}

/// Camera operations, which may fail independently of the desktop connection.
pub type Result<T> = std::result::Result<T, CameraError>;

/// One authorized camera. Dropping it stops or cancels capture.
#[async_trait]
pub trait CameraStream: Send {
    /// Waits for the latest frame or a terminal camera error.
    async fn frame(&mut self) -> Result<Frame>;
    /// Stops capture and waits for device release when the backend is responsive.
    async fn stop(&mut self) {}
}

/// Host-side camera inventory and capture in the current user context.
#[async_trait]
pub trait CameraBackend: Send + Sync {
    /// Enumerates camera metadata without starting a video stream.
    async fn list(&self) -> Result<Vec<CameraDevice>>;
    /// Opens one device after the embedding application has obtained consent.
    async fn open(&self, id: u32) -> Result<Box<dyn CameraStream>>;
}

/// AVFoundation on macOS and Media Foundation on Windows.
pub struct NativeCamera;

impl NativeCamera {
    /// Whether this build can host a native camera.
    pub const fn supported() -> bool {
        cfg!(any(windows, target_os = "macos"))
    }
}

#[async_trait]
impl CameraBackend for NativeCamera {
    async fn list(&self) -> Result<Vec<CameraDevice>> {
        #[cfg(target_os = "macos")]
        return apple::list().await;
        #[cfg(windows)]
        return windows::list().await;
        #[cfg(not(any(windows, target_os = "macos")))]
        Err(CameraError::Unavailable)
    }

    async fn open(&self, id: u32) -> Result<Box<dyn CameraStream>> {
        #[cfg(target_os = "macos")]
        return apple::open(id).await;
        #[cfg(windows)]
        return windows::open(id);
        #[cfg(not(any(windows, target_os = "macos")))]
        {
            let _ = id;
            Err(CameraError::Unavailable)
        }
    }
}

/// Two deterministic cameras for explicitly selected diagnostics and tests.
pub struct SyntheticCamera;

fn synthetic_resolution(id: u32) -> Result<CameraResolution> {
    match id {
        1 => Ok(CameraResolution {
            width: 320,
            height: 240,
        }),
        2 => Ok(CameraResolution {
            width: 640,
            height: 360,
        }),
        _ => Err(CameraError::NotFound),
    }
}

#[async_trait]
impl CameraBackend for SyntheticCamera {
    async fn list(&self) -> Result<Vec<CameraDevice>> {
        [1, 2]
            .into_iter()
            .map(|id| {
                Ok(CameraDevice {
                    id,
                    name: format!("Synthetic camera {id}"),
                    resolutions: vec![synthetic_resolution(id)?],
                })
            })
            .collect()
    }

    async fn open(&self, id: u32) -> Result<Box<dyn CameraStream>> {
        let size = synthetic_resolution(id)?;
        let color = if id == 1 {
            [20, 40, 220, 255]
        } else {
            [210, 45, 25, 255]
        };
        let mut ticks = tokio::time::interval(Duration::from_millis(50));
        ticks.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        Ok(Box::new(SyntheticStream {
            size,
            ticks,
            pixels: color.repeat((size.width * size.height) as usize).into(),
        }))
    }
}

struct SyntheticStream {
    size: CameraResolution,
    ticks: tokio::time::Interval,
    pixels: bytes::Bytes,
}

#[async_trait]
impl CameraStream for SyntheticStream {
    async fn frame(&mut self) -> Result<Frame> {
        self.ticks.tick().await;
        Ok(Frame {
            width: self.size.width,
            height: self.size.height,
            stride: self.size.width as usize * 4,
            format: PixelFormat::Bgra,
            data: self.pixels.clone(),
            timestamp: Instant::now(),
            dirty_rects: None,
        })
    }
}

#[cfg(any(windows, target_os = "macos"))]
mod worker {
    use super::*;
    use crate::{FrameReceiver, FrameSender, frame_channel};
    use tokio::sync::{oneshot, watch};

    // Open, capture and release the OS device on a single worker. The stream's
    // stop sender is dropped even when authorization is revoked during startup.
    pub(super) fn start(
        capture: impl FnOnce(FrameSender, oneshot::Receiver<()>) -> Result<()> + Send + 'static,
    ) -> Result<Box<dyn CameraStream>> {
        let (frames, receiver) = frame_channel();
        let (stop, stopped) = oneshot::channel();
        let (complete, error) = watch::channel(None);
        std::thread::Builder::new()
            .name("camera".into())
            .spawn(move || {
                if let Err(error) = capture(frames, stopped) {
                    complete.send_replace(Some(error));
                }
            })
            .map_err(|_| CameraError::Failed)?;
        Ok(Box::new(Worker {
            frames: receiver,
            error,
            stop: Some(stop),
        }))
    }

    struct Worker {
        frames: FrameReceiver,
        error: watch::Receiver<Option<CameraError>>,
        stop: Option<oneshot::Sender<()>>,
    }

    #[async_trait]
    impl CameraStream for Worker {
        async fn frame(&mut self) -> Result<Frame> {
            let frame = tokio::select! {
                biased;
                terminal = terminal_error(&mut self.error) => return Err(terminal),
                frame = self.frames.recv() => frame,
            };
            match frame {
                Some(frame) => Ok(frame.cpu),
                None => Err(terminal_error(&mut self.error).await),
            }
        }

        async fn stop(&mut self) {
            self.stop.take();
            // The worker drops this sender after releasing the native source.
            while self.error.changed().await.is_ok() {}
        }
    }

    async fn terminal_error(error: &mut watch::Receiver<Option<CameraError>>) -> CameraError {
        error
            .wait_for(Option::is_some)
            .await
            .ok()
            .and_then(|value| *value)
            .unwrap_or(CameraError::Unavailable)
    }

    pub(super) fn device_number(uid: &str) -> u32 {
        use std::hash::{DefaultHasher, Hash, Hasher};
        let mut hasher = DefaultHasher::new();
        uid.hash(&mut hasher);
        (hasher.finish() as u32).max(1)
    }

    pub(super) fn unique<T>(mut devices: impl Iterator<Item = T>) -> Result<T> {
        let device = devices.next().ok_or(CameraError::NotFound)?;
        if devices.next().is_some() {
            return Err(CameraError::NotFound);
        }
        Ok(device)
    }
}
