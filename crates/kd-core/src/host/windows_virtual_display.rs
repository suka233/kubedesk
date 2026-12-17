use async_trait::async_trait;
use kd_capture::{
    CaptureError, DisplayInfo,
    windows::virtual_display::{Desktop, Mode, Options, Placement, VirtualDisplay},
};
use kd_session::runtime::{
    MatchWindowBackend, MatchWindowLease, MatchWindowReservation, MatchWindowSize, MatchedDisplay,
    RemoteVirtualDisplay, VirtualDisplayBackend, VirtualDisplayLease,
    VirtualDisplayStatus as Status,
};
use tokio::sync::{broadcast, watch};

use crate::{HostEvent, HostSecuritySettings};

type Outcome<T> = Result<T, Status>;

#[derive(Clone)]
pub(super) struct Backend {
    session_id: String,
    events: broadcast::Sender<HostEvent>,
    security: watch::Receiver<HostSecuritySettings>,
    console: Option<watch::Receiver<Option<u32>>>,
    supported: bool,
}

impl Backend {
    pub(super) fn new(
        session_id: String,
        events: broadcast::Sender<HostEvent>,
        security: watch::Receiver<HostSecuritySettings>,
        console: Option<watch::Receiver<Option<u32>>>,
        supported: bool,
    ) -> Self {
        Self {
            session_id,
            events,
            security,
            console,
            supported,
        }
    }

    fn desktop(&self) -> Outcome<Desktop> {
        if !self.supported {
            return Err(Status::Unsupported);
        }
        let desktop = match &self.console {
            None if kd_capture::windows::virtual_display::current_console() => Desktop::Current,
            None => return Err(Status::Unsupported),
            Some(console) => Desktop::Console(console.borrow().ok_or(Status::Unsupported)?),
        };
        if !self.security.borrow().allow_remote_virtual_displays {
            return Err(Status::Disabled);
        }
        Ok(desktop)
    }
}

fn status(error: CaptureError) -> Status {
    match error {
        CaptureError::VirtualDisplayLimit => Status::HostLimit,
        CaptureError::Unsupported => Status::Unsupported,
        CaptureError::PermissionDenied => Status::PermissionDenied,
        CaptureError::InvalidInput(_) => Status::InvalidSize,
        CaptureError::DisplayNotFound(_) => Status::NotFound,
        error => {
            tracing::warn!(%error, "Windows virtual display operation failed");
            Status::CreationFailed
        }
    }
}

fn options(width: u32, height: u32, primary: bool) -> Options {
    Options {
        mode: Mode {
            width,
            height,
            hz: 60,
        },
        slot: None,
        placement: Placement::Right,
        primary,
    }
}

struct Lease {
    id: String,
    display: Option<VirtualDisplay>,
}

impl Drop for Lease {
    fn drop(&mut self) {
        if let Some(display) = self.display.take() {
            if let Ok(runtime) = tokio::runtime::Handle::try_current() {
                runtime.spawn_blocking(move || drop(display));
            } else {
                drop(display);
            }
        }
    }
}

#[async_trait(?Send)]
impl VirtualDisplayLease for Lease {
    fn native_id(&self) -> &str {
        &self.id
    }

    async fn release(mut self: Box<Self>) {
        if let Some(mut display) = self.display.take() {
            match tokio::task::spawn_blocking(move || display.release()).await {
                Ok(Ok(())) => {}
                Ok(Err(error)) => {
                    tracing::warn!(%error, "could not remove the Windows virtual display")
                }
                Err(error) => {
                    tracing::warn!(%error, "Windows virtual display release worker failed")
                }
            }
        }
    }
}

#[async_trait(?Send)]
impl VirtualDisplayBackend for Backend {
    fn availability(&self) -> Status {
        self.desktop()
            .map_or_else(|status| status, |_| Status::Success)
    }

    async fn create(&self, width: u32, height: u32) -> Outcome<Box<dyn VirtualDisplayLease>> {
        let desktop = self.desktop()?;
        let lease = tokio::task::spawn_blocking(move || {
            let display =
                VirtualDisplay::create(desktop, options(width, height, false)).map_err(status)?;
            let id = display.display().map_err(status)?.id;
            Ok::<_, Status>(Lease {
                id,
                display: Some(display),
            })
        })
        .await
        .map_err(|_| Status::CreationFailed)??;
        Ok(Box::new(lease))
    }

    fn changed(&self, display: Option<RemoteVirtualDisplay>) {
        let _ = self.events.send(HostEvent::VirtualDisplay {
            session_id: self.session_id.clone(),
            display,
        });
    }
}

struct MatchLease {
    display: VirtualDisplay,
    reservation: Option<MatchWindowReservation>,
}

impl MatchWindowLease for MatchLease {
    fn display(&self) -> Outcome<DisplayInfo> {
        let info = self.display.display().map_err(status)?;
        if !info.is_primary {
            return Err(Status::CreationFailed);
        }
        Ok(info)
    }

    fn resize(&mut self, size: MatchWindowSize) -> Outcome<()> {
        self.display
            .resize(options(size.width, size.height, true).mode)
            .map_err(status)
    }

    fn restore(&mut self) -> Outcome<()> {
        let outcome = self.display.release().map_err(status);
        if let Some(reservation) = self.reservation.take() {
            reservation.mark_restored(outcome.as_ref().err().copied().unwrap_or(Status::Success));
        }
        outcome
    }
}

impl Drop for MatchLease {
    fn drop(&mut self) {
        let _ = self.restore();
    }
}

#[async_trait(?Send)]
impl MatchWindowBackend for Backend {
    fn availability(&self) -> Status {
        VirtualDisplayBackend::availability(self)
    }

    async fn start(
        &self,
        _source: &DisplayInfo,
        size: MatchWindowSize,
        reservation: MatchWindowReservation,
    ) -> Outcome<Box<dyn MatchWindowLease>> {
        let desktop = self.desktop()?;
        let security = self.security.clone();
        let mut console = self.console.clone();
        if let Some(console) = &mut console {
            console.mark_unchanged();
        }
        let cancelled = reservation.cancellation();
        tokio::task::spawn_blocking(move || {
            if let Some(reason) = *cancelled.borrow() {
                return Err(reason);
            }
            if !security.borrow().allow_remote_virtual_displays {
                return Err(Status::Disabled);
            }
            let display = VirtualDisplay::create(desktop, options(size.width, size.height, true))
                .map_err(status)?;
            let mut lease = MatchLease {
                display,
                reservation: Some(reservation),
            };
            let outcome = (*cancelled.borrow()).or_else(|| {
                console
                    .as_ref()
                    .filter(|console| console.has_changed().unwrap_or(true))
                    .map(|_| Status::Unsupported)
            });
            if let Some(reason) = outcome {
                lease.restore()?;
                return Err(reason);
            }
            Ok(Box::new(lease) as Box<dyn MatchWindowLease>)
        })
        .await
        .map_err(|_| Status::CreationFailed)?
    }

    fn changed(&self, display: Option<MatchedDisplay>) {
        let _ = self.events.send(HostEvent::MatchWindow {
            session_id: self.session_id.clone(),
            display,
        });
    }
}
