use std::path::PathBuf;

use async_trait::async_trait;
use kd_capture::{CaptureError, VirtualDisplay, VirtualDisplayScope};
use kd_session::runtime::{
    RemoteVirtualDisplay, VirtualDisplayBackend, VirtualDisplayLease,
    VirtualDisplayStatus as Status,
};
use tokio::sync::{broadcast, watch};

use crate::{HostEvent, HostSecuritySettings};

pub(super) struct Backend {
    session_id: String,
    events: broadcast::Sender<HostEvent>,
    security: watch::Receiver<HostSecuritySettings>,
    supported: bool,
    data_dir: PathBuf,
}

impl Backend {
    pub(super) fn new(
        session_id: String,
        events: broadcast::Sender<HostEvent>,
        security: watch::Receiver<HostSecuritySettings>,
        data_dir: PathBuf,
    ) -> Self {
        Self {
            session_id,
            events,
            security,
            supported: kd_capture::macos_virtual_display_supported(),
            data_dir,
        }
    }
}

struct Lease {
    id: String,
    _display: VirtualDisplay,
}

impl VirtualDisplayLease for Lease {
    fn native_id(&self) -> &str {
        &self.id
    }
}

#[async_trait(?Send)]
impl VirtualDisplayBackend for Backend {
    fn availability(&self) -> Status {
        if !self.supported {
            Status::Unsupported
        } else if !self.security.borrow().allow_remote_virtual_displays {
            Status::Disabled
        } else {
            Status::Success
        }
    }

    async fn create(
        &self,
        width: u32,
        height: u32,
    ) -> Result<Box<dyn VirtualDisplayLease>, Status> {
        let data_dir = self.data_dir.clone();
        let lease = tokio::task::spawn_blocking(move || {
            let display = VirtualDisplayScope::for_data_dir(&data_dir)?.remote(width, height)?;
            Ok::<_, CaptureError>(Lease {
                id: display.capture_id()?,
                _display: display,
            })
        })
        .await
        .map_err(|_| Status::CreationFailed)?;
        match lease {
            Ok(lease) => Ok(Box::new(lease)),
            Err(CaptureError::VirtualDisplayLimit) => Err(Status::HostLimit),
            Err(CaptureError::Unsupported) => Err(Status::Unsupported),
            Err(error) => {
                tracing::warn!(%error, "could not create a virtual display");
                Err(Status::CreationFailed)
            }
        }
    }

    fn changed(&self, display: Option<RemoteVirtualDisplay>) {
        let _ = self.events.send(HostEvent::VirtualDisplay {
            session_id: self.session_id.clone(),
            display,
        });
    }
}
