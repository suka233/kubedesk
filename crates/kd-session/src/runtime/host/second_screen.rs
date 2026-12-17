use kd_capture::{CaptureError, CaptureOptions, Capturer, DisplayInfo, FrameReceiver};
use kd_proto::v1::{
    CastScreen, SecondScreenMessage, SecondScreenSide, SecondScreenState, SecondScreenStatus,
    second_screen_message::Payload,
};
use tokio::sync::{mpsc, oneshot, watch};

use super::{HostDelegate, HostHandle, HostResources, HostSession, SecureSession};
use crate::{Error, Result};

/// Exclusive lease for the virtual monitor owned by a logical session.
#[async_trait::async_trait(?Send)]
pub trait SecondScreenLease {
    /// Refresh rate of the applied display mode.
    fn refresh_hz(&self) -> u32 {
        60
    }

    /// Applies the new mode and placement, returning the live capture and input geometry.
    async fn configure(
        &mut self,
        screen: CastScreen,
        side: SecondScreenSide,
    ) -> std::result::Result<DisplayInfo, SecondScreenStatus>;

    /// Removes the leased display.
    async fn release(self: Box<Self>);
}

/// Controls the dedicated host's layout without changing the media permissions.
#[derive(Clone)]
pub struct SecondScreenHostControl {
    pub(super) state: watch::Receiver<SecondScreenState>,
    side: mpsc::Sender<SideRequest>,
}

impl SecondScreenHostControl {
    /// Watches applied display modes and placements.
    pub fn state(&self) -> watch::Receiver<SecondScreenState> {
        self.state.clone()
    }

    /// Moves the display and reports whether the system applied the change.
    pub async fn set_side(&self, side: SecondScreenSide) -> Result<()> {
        let (reply, result) = oneshot::channel();
        self.side
            .send(SideRequest { side, reply })
            .await
            .map_err(|_| Error::Closed)?;
        result.await.map_err(|_| Error::Closed)?
    }
}

pub(super) struct SideRequest {
    pub(super) side: SecondScreenSide,
    reply: oneshot::Sender<Result<()>>,
}

pub(super) struct SecondScreenHost {
    lease: Box<dyn SecondScreenLease>,
    screen: CastScreen,
    side: SecondScreenSide,
    display: watch::Sender<DisplayInfo>,
    state: watch::Sender<SecondScreenState>,
    requests: mpsc::Receiver<SideRequest>,
    channel: super::super::SecondScreenChannel,
}

impl HostSession {
    /// Creates an isolated host runtime with access only to the newly leased display.
    pub fn new_second_screen(
        session: SecureSession,
        mut resources: HostResources,
        delegate: Box<dyn HostDelegate>,
        lease: Box<dyn SecondScreenLease>,
        screen: CastScreen,
        side: SecondScreenSide,
        display: DisplayInfo,
    ) -> Result<(Self, HostHandle, SecondScreenHostControl)> {
        let channel = session
            .second_screen_channel()
            .ok_or(Error::Protocol("missing second screen control"))?;
        let (display, inventory) = watch::channel(display);
        let (state, observed) =
            watch::channel(screen_state(&inventory.borrow(), side, lease.refresh_hz()));
        let (change_side, requests) = mpsc::channel(8);
        resources.capturer = Box::new(SecondScreenCapture {
            inventory,
            inner: resources.capturer,
        });
        resources.input = (resources.rebuild_input)(
            super::DisplayMap::from_capturer(resources.capturer.as_ref())?.input_geometries(),
        )?;
        let (mut host, handle) = Self::new(session, resources, delegate)?;
        if host
            .session
            .ready()
            .is_some_and(|ready| ready.negotiated.second_screen_pen)
        {
            *host.pen.borrow_mut() = Some(super::pen::PenInput::native());
        }
        host.second_screen = Some(SecondScreenHost {
            lease,
            screen,
            side,
            display,
            state,
            requests,
            channel,
        });
        Ok((
            host,
            handle,
            SecondScreenHostControl {
                state: observed,
                side: change_side,
            },
        ))
    }
}

pub(super) struct Configuration {
    screen: CastScreen,
    side: SecondScreenSide,
    reply: Option<oneshot::Sender<Result<()>>>,
}

impl SecondScreenHost {
    pub(super) fn refresh_hz(&self) -> u32 {
        self.state.borrow().refresh_hz
    }

    pub(super) async fn publish(&self) -> Result<()> {
        let state = *self.state.borrow();
        self.channel
            .send(SecondScreenMessage {
                payload: Some(Payload::State(state)),
            })
            .await
    }

    pub(super) async fn next(host: &mut Option<&mut Self>) -> Result<Configuration> {
        let Some(host) = host else {
            return std::future::pending().await;
        };
        loop {
            let (screen, side, reply) = tokio::select! {
                request = host.requests.recv(), if !host.requests.is_closed() => {
                    let Some(request) = request else { continue; };
                    (host.screen, request.side, Some(request.reply))
                }
                message = host.channel.recv() => {
                    let Some(Payload::Screen(screen)) = message?.payload else {
                        return Err(Error::Protocol("invalid second screen update"));
                    };
                    super::super::validate_cast_screen(&screen)?;
                    if screen.platform != host.screen.platform {
                        return Err(Error::Protocol("second screen platform changed"));
                    }
                    (screen, host.side, None)
                }
            };
            if screen != host.screen || side != host.side {
                return Ok(Configuration {
                    screen,
                    side,
                    reply,
                });
            }
            if let Some(reply) = reply {
                let _ = reply.send(Ok(()));
            }
        }
    }

    pub(super) async fn configure(&mut self, request: Configuration) -> Result<()> {
        let Configuration {
            screen,
            side,
            reply,
        } = request;
        match self.lease.configure(screen, side).await {
            Ok(display) => {
                self.screen = screen;
                self.side = side;
                self.state
                    .send_replace(screen_state(&display, side, self.lease.refresh_hz()));
                self.display.send_replace(display);
                self.publish().await?;
                if let Some(reply) = reply {
                    let _ = reply.send(Ok(()));
                }
            }
            Err(status) => {
                if let Some(reply) = reply {
                    let _ = reply.send(Err(Error::SecondScreen(status)));
                } else {
                    self.channel
                        .send(SecondScreenMessage {
                            payload: Some(Payload::State(SecondScreenState {
                                status: status as i32,
                                ..Default::default()
                            })),
                        })
                        .await?;
                }
            }
        }
        Ok(())
    }

    pub(super) async fn release(self) {
        self.lease.release().await;
    }
}

fn screen_state(
    display: &DisplayInfo,
    side: SecondScreenSide,
    refresh_hz: u32,
) -> SecondScreenState {
    SecondScreenState {
        status: SecondScreenStatus::Success as i32,
        side: side as i32,
        pixel_width: display.width,
        pixel_height: display.height,
        scale: display.scale_factor,
        refresh_hz,
    }
}

struct SecondScreenCapture {
    inventory: watch::Receiver<DisplayInfo>,
    inner: Box<dyn Capturer>,
}

impl Capturer for SecondScreenCapture {
    fn displays(&self) -> kd_capture::Result<Vec<DisplayInfo>> {
        let display = self.inventory.borrow().clone();
        let live = self
            .inner
            .displays()
            .ok()
            .and_then(|displays| displays.into_iter().find(|info| info.id == display.id));
        Ok(vec![match live {
            Some(live) if live.width == display.width && live.height == display.height => {
                DisplayInfo {
                    name: display.name,
                    is_virtual: true,
                    is_primary: false,
                    ..live
                }
            }
            _ => display,
        }])
    }

    fn start(&mut self, id: &str, options: CaptureOptions) -> kd_capture::Result<FrameReceiver> {
        if self.inventory.borrow().id != id {
            return Err(CaptureError::DisplayNotFound(id.into()));
        }
        self.inner.start(id, options)
    }

    fn display_capture_factory(&self) -> Option<kd_capture::DisplayCaptureFactory> {
        let factory = self.inner.display_capture_factory()?;
        let inventory = self.inventory.clone();
        Some(Box::new(move || {
            Box::new(Self {
                inventory,
                inner: factory(),
            })
        }))
    }

    fn display_inventory_factory(&self) -> Option<kd_capture::DisplayCaptureFactory> {
        let factory = self.inner.display_inventory_factory()?;
        let inventory = self.inventory.clone();
        Some(Box::new(move || {
            Box::new(Self {
                inventory,
                inner: factory(),
            })
        }))
    }

    fn stop(&mut self) -> kd_capture::Result<()> {
        self.inner.stop()
    }
}
