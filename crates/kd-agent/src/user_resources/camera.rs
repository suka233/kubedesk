use super::*;
use kd_core::internal::kd_capture::{
    Frame, PixelFormat,
    camera::{MAX_HEIGHT, MAX_WIDTH, Result as CameraResult},
};
use kd_core::{CameraBackend, CameraDevice, CameraError, CameraStream};
use std::time::Instant;
use tokio::sync::watch;

pub(super) struct Device {
    capture: AsyncMutex<Option<Box<dyn CameraStream>>>,
    stopped: watch::Sender<bool>,
}

impl Device {
    pub(super) fn new(capture: Box<dyn CameraStream>) -> Self {
        Self {
            capture: AsyncMutex::new(Some(capture)),
            stopped: watch::channel(false).0,
        }
    }

    pub(super) async fn stop(&self) {
        self.stopped.send_replace(true);
        if let Some(mut capture) = self.capture.lock().await.take() {
            capture.stop().await;
        }
    }

    pub(super) async fn read(&self) -> io::Result<Vec<u8>> {
        let mut capture = self.capture.lock().await;
        let capture = capture.as_mut().ok_or_else(user_rpc::unavailable)?;
        let mut stopped = self.stopped.subscribe();
        let frame = tokio::select! {
            biased;
            _ = stopped.wait_for(|stopped| *stopped) => return Err(user_rpc::unavailable()),
            frame = capture.frame() => frame.map_err(local_error)?,
        };
        pack(frame).map_err(local_error)
    }
}

impl Server {
    pub(super) fn camera_device(&self, id: u64) -> io::Result<Arc<Device>> {
        match self
            .resources
            .lock()
            .expect("user resources poisoned")
            .get(&id)
        {
            Some(Resource::Camera(device)) => Ok(device.clone()),
            _ => Err(user_rpc::unavailable()),
        }
    }
}

pub(super) fn local_error(error: CameraError) -> io::Error {
    io::Error::other(error.code())
}

fn remote_error(error: io::Error) -> CameraError {
    match error.to_string().as_str() {
        "camera_permission_denied" => CameraError::PermissionDenied,
        "camera_busy" => CameraError::Busy,
        "camera_not_found" => CameraError::NotFound,
        "camera_timeout" => CameraError::Timeout,
        "unavailable" | "camera_unavailable" => CameraError::Unavailable,
        _ => CameraError::Failed,
    }
}

fn row_bytes(width: u32, height: u32) -> CameraResult<usize> {
    if !(1..=MAX_WIDTH).contains(&width) || !(1..=MAX_HEIGHT).contains(&height) {
        return Err(CameraError::Failed);
    }
    Ok(width as usize * 4)
}

fn pack(frame: Frame) -> CameraResult<Vec<u8>> {
    let stride = row_bytes(frame.width, frame.height)?;
    if frame.format != PixelFormat::Bgra {
        return Err(CameraError::Failed);
    }
    frame.validate().map_err(|_| CameraError::Failed)?;
    let mut bytes = Vec::with_capacity(8 + stride * frame.height as usize);
    bytes.extend_from_slice(&frame.width.to_le_bytes());
    bytes.extend_from_slice(&frame.height.to_le_bytes());
    for row in frame
        .data
        .chunks_exact(frame.stride)
        .take(frame.height as usize)
    {
        bytes.extend_from_slice(&row[..stride]);
    }
    Ok(bytes)
}

fn unpack(bytes: Vec<u8>) -> CameraResult<Frame> {
    let (width, bytes) = bytes.split_first_chunk::<4>().ok_or(CameraError::Failed)?;
    let (height, data) = bytes.split_first_chunk::<4>().ok_or(CameraError::Failed)?;
    let (width, height) = (u32::from_le_bytes(*width), u32::from_le_bytes(*height));
    let stride = row_bytes(width, height)?;
    if data.len() != stride * height as usize {
        return Err(CameraError::Failed);
    }
    Ok(Frame {
        width,
        height,
        stride,
        format: PixelFormat::Bgra,
        data: data.to_vec().into(),
        timestamp: Instant::now(),
        dirty_rects: None,
    })
}

struct RemoteCamera {
    peer: Arc<Endpoint>,
    id: Option<u64>,
}

impl Drop for RemoteCamera {
    fn drop(&mut self) {
        if let Some(id) = self.id.take() {
            self.peer.release_media(id);
        }
    }
}

#[async_trait::async_trait]
impl CameraStream for RemoteCamera {
    async fn frame(&mut self) -> CameraResult<Frame> {
        let id = self.id.ok_or(CameraError::Unavailable)?;
        let bytes = self
            .peer
            .call(Operation::CameraRead { id }, Vec::new())
            .await
            .map_err(remote_error)?;
        unpack(bytes)
    }

    async fn stop(&mut self) {
        if let Some(id) = self.id {
            self.peer.stop_media(id).await;
            self.id = None;
        }
    }
}

#[async_trait::async_trait]
impl CameraBackend for BoundResources {
    async fn list(&self) -> CameraResult<Vec<CameraDevice>> {
        let bytes = self
            .peer
            .call(Operation::CameraList, Vec::new())
            .await
            .map_err(remote_error)?;
        user_rpc::decode(&bytes).map_err(remote_error)
    }

    async fn open(&self, device_id: u32) -> CameraResult<Box<dyn CameraStream>> {
        let peer = self.peer.clone();
        // Own the allocation until it can be handed off or released after cancellation.
        let capture = tokio::spawn(async move {
            let bytes = peer
                .call(Operation::CameraOpen { device_id }, Vec::new())
                .await
                .map_err(remote_error)?;
            let id = user_rpc::decode(&bytes).map_err(remote_error)?;
            Ok::<_, CameraError>(RemoteCamera { peer, id: Some(id) })
        })
        .await
        .map_err(|_| CameraError::Failed)??;
        Ok(Box::new(capture))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn synthetic_camera_uses_the_user_pipe_and_releases_before_reopening() {
        let mut user = Server::new(true);
        Arc::get_mut(&mut user).unwrap().camera = Arc::new(kd_core::SyntheticCamera);
        let (service, worker) = tokio::io::duplex(32 * 1024);
        let _worker = Endpoint::start(worker, user.clone());
        let backend = BoundResources {
            peer: Endpoint::start(service, Server::new(false)),
        };
        assert_eq!(backend.list().await.unwrap().len(), 2);
        assert!(matches!(
            backend.open(999).await,
            Err(CameraError::NotFound)
        ));
        let mut first = backend.open(1).await.unwrap();
        let frame = first.frame().await.unwrap();
        assert_eq!((frame.width, frame.height), (320, 240));
        first.stop().await;
        assert!(user.resources.lock().unwrap().is_empty());
        let mut second = backend.open(2).await.unwrap();
        let frame = second.frame().await.unwrap();
        assert_eq!((frame.width, frame.height), (640, 360));
        second.stop().await;
        assert!(user.resources.lock().unwrap().is_empty());
    }
}
