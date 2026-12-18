use std::{future::Future, time::Instant};

use anyhow::{Result, bail, ensure};
use kd_core::internal::kd_input::{self as input, capture};
use tokio::time::Instant as Deadline;

use crate::protocol::{Command, KvmCapture, KvmEvent, KvmRelease, Packet, Request, Response};

trait Capture {
    fn renew(&self);
    fn event(&self) -> Option<capture::Event>;
    fn stop(self: Box<Self>, restore: Option<capture::Point>);
}

#[cfg(windows)]
impl Capture for capture::Capture {
    fn renew(&self) {
        self.renew();
    }

    fn event(&self) -> Option<capture::Event> {
        self.try_event()
    }

    fn stop(self: Box<Self>, restore: Option<capture::Point>) {
        (*self).stop(restore);
    }
}

type Start = Box<dyn Fn(capture::Hotkey) -> Result<Box<dyn Capture>, capture::Error>>;

struct Lease {
    capture: Box<dyn Capture>,
    expires: Deadline,
}

/// Input sharing resources belong to this pipe and are dropped with it.
pub(crate) struct Desktop {
    start: Start,
    lease: Option<Lease>,
    secure_failure: Option<Instant>,
    #[cfg(windows)]
    displays: Vec<input::DisplayGeometry>,
    #[cfg(windows)]
    injector: Option<input::NativeInjector>,
}

impl Desktop {
    fn new(start: Start) -> Self {
        Self {
            start,
            lease: None,
            secure_failure: None,
            #[cfg(windows)]
            displays: Vec::new(),
            #[cfg(windows)]
            injector: None,
        }
    }

    #[cfg(windows)]
    pub(crate) fn native() -> Self {
        Self::new(Box::new(|hotkey| {
            Ok(Box::new(capture::Capture::start_for_service(hotkey)?))
        }))
    }

    pub(crate) async fn read<T>(&mut self, request: impl Future<Output = T>) -> T {
        if let Some(lease) = &self.lease {
            tokio::pin!(request);
            tokio::select! {
                biased;
                _ = tokio::time::sleep_until(lease.expires) => {
                    self.lease.take();
                    request.await
                }
                result = &mut request => result,
            }
        } else {
            request.await
        }
    }

    pub(crate) fn call(&mut self, packet: Packet<Request>) -> Result<Response> {
        let command = packet.message.command;
        #[cfg(windows)]
        if matches!(command, Command::Kvm(KvmCapture::Inject)) {
            return self.inject(&packet.blob);
        }
        ensure!(packet.blob.is_empty(), "unexpected input sharing payload");
        match command {
            Command::Kvm(KvmCapture::Start { hotkey }) => {
                ensure!(
                    self.lease.is_none(),
                    "input sharing capture already started"
                );
                match (self.start)(capture::Hotkey::parse(&hotkey)?) {
                    Ok(capture) => {
                        self.secure_failure = None;
                        capture.renew();
                        self.lease = Some(Lease {
                            capture,
                            expires: Deadline::now() + capture::LEASE_TIMEOUT,
                        });
                        Ok(Response::Ok)
                    }
                    Err(error) => {
                        if matches!(error, capture::Error::SecureInput) {
                            self.secure_failure = Some(Instant::now());
                        }
                        tracing::debug!(%error, "desktop helper could not start capture");
                        Ok(Response::KvmCaptureFailed {
                            locked: matches!(error, capture::Error::Desktop),
                        })
                    }
                }
            }
            Command::Kvm(KvmCapture::Renew) => {
                let Some(lease) = &mut self.lease else {
                    return Ok(Response::KvmEvents(vec![KvmEvent::Released(
                        KvmRelease::CaptureLost,
                    )]));
                };
                lease.capture.renew();
                lease.expires = Deadline::now() + capture::LEASE_TIMEOUT;
                let events = events(&*lease.capture);
                if matches!(events.last(), Some(KvmEvent::Released(_))) {
                    self.lease.take();
                }
                Ok(Response::KvmEvents(events))
            }
            Command::Kvm(KvmCapture::Stop { restore }) => {
                if let Some(lease) = self.lease.take() {
                    lease
                        .capture
                        .stop(restore.map(|[x, y]| capture::Point { x, y }));
                }
                Ok(Response::Ok)
            }
            Command::Kvm(KvmCapture::Status) => {
                #[cfg(windows)]
                let locked = capture::service_status().locked;
                #[cfg(not(windows))]
                let locked = false;
                Ok(Response::KvmStatus {
                    locked,
                    secure_input: !locked
                        && self
                            .secure_failure
                            .is_some_and(|at| at.elapsed() < capture::LEASE_TIMEOUT),
                })
            }
            #[cfg(windows)]
            Command::Displays => self.displays(),
            #[cfg(windows)]
            Command::Cursor => {
                let sample = if capture::service_status().locked {
                    None
                } else {
                    capture::cursor()
                };
                Ok(Response::KvmCursor(sample.map(|sample| {
                    crate::protocol::KvmCursor {
                        point: [sample.point.x, sample.point.y],
                        modifiers: sample.modifiers,
                        switch_slot: sample.switch_slot,
                        dragging: sample.dragging,
                    }
                })))
            }
            #[cfg(windows)]
            Command::Input(crate::protocol::Input::Release) => {
                if let Some(injector) = &mut self.injector {
                    ensure!(
                        !capture::service_status().locked,
                        "interactive desktop is unavailable"
                    );
                    input::InputInjector::release_all(injector)?;
                }
                Ok(Response::Ok)
            }
            #[cfg(windows)]
            Command::Input(event @ crate::protocol::Input::Move { .. }) => {
                crate::helper::inject(self.injector()?, event)?;
                Ok(Response::Ok)
            }
            _ => bail!("unexpected input sharing command"),
        }
    }

    #[cfg(windows)]
    fn displays(&mut self) -> Result<Response> {
        ensure!(
            !capture::service_status().locked,
            "interactive desktop is unavailable"
        );
        let displays = input::display_geometries()?;
        if self.displays != displays {
            if let Some(injector) = &mut self.injector {
                input::InputInjector::release_all(injector)?;
            }
            self.injector.take();
            self.displays = displays;
        }
        Ok(Response::KvmDisplays(
            self.displays.iter().copied().map(Into::into).collect(),
        ))
    }

    #[cfg(windows)]
    fn injector(&mut self) -> Result<&mut input::NativeInjector> {
        ensure!(
            !capture::service_status().locked,
            "interactive desktop is unavailable"
        );
        if self.injector.is_none() {
            self.injector = Some(input::NativeInjector::with_physical_cursor(
                self.displays.clone(),
            )?);
        }
        Ok(self.injector.as_mut().expect("input sharing injector"))
    }

    #[cfg(windows)]
    fn inject(&mut self, bytes: &[u8]) -> Result<Response> {
        use kd_core::internal::{
            kd_proto::v1::SessionMessage, kd_session::runtime::inject_kvm_input,
        };
        use prost::Message;

        let message = SessionMessage::decode(bytes)?;
        inject_kvm_input(
            self.injector()?,
            message
                .payload
                .ok_or_else(|| anyhow::anyhow!("missing input payload"))?,
        )?;
        Ok(Response::Ok)
    }
}

fn events(capture: &dyn Capture) -> Vec<KvmEvent> {
    let mut batch = Vec::new();
    // Preserve keys and buttons in order, and combine only adjacent motion.
    for _ in 0..256 {
        let Some(event) = capture.event() else { break };
        match event {
            capture::Event::Motion { dx, dy } => {
                if let Some(KvmEvent::Motion { dx: x, dy: y }) = batch.last_mut() {
                    *x = x.saturating_add(dx);
                    *y = y.saturating_add(dy);
                } else {
                    batch.push(KvmEvent::Motion { dx, dy });
                }
            }
            capture::Event::Button { button, down } => batch.push(KvmEvent::Button {
                button: match button {
                    input::MouseButton::Left => 0,
                    input::MouseButton::Middle => 1,
                    input::MouseButton::Right => 2,
                    input::MouseButton::Back => 3,
                    input::MouseButton::Forward => 4,
                },
                down,
            }),
            capture::Event::Wheel { dx, dy, unit } => batch.push(KvmEvent::Wheel {
                dx,
                dy,
                pixels: unit == input::ScrollUnit::Pixel,
            }),
            capture::Event::Key {
                usage,
                down,
                modifiers,
                scan_code,
                virtual_key,
                character,
            } => {
                batch.push(KvmEvent::Key {
                    hid: usage.0,
                    down,
                    modifiers,
                    scan_code,
                    virtual_key,
                    character,
                });
            }
            capture::Event::Switch(slot) => batch.push(KvmEvent::Switch(slot)),
            capture::Event::Released(reason) => {
                batch.clear();
                batch.push(KvmEvent::Released(match reason {
                    capture::Release::Hotkey => KvmRelease::Hotkey,
                    capture::Release::Desktop => KvmRelease::Desktop,
                    capture::Release::CaptureLost => KvmRelease::CaptureLost,
                }));
                break;
            }
        }
    }
    batch
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        helper,
        protocol::{self, KVM_SLOT},
    };
    use std::{cell::RefCell, collections::VecDeque, rc::Rc};
    use tokio::io::DuplexStream;

    #[derive(Default)]
    struct Probe {
        active: std::cell::Cell<bool>,
        renewals: std::cell::Cell<usize>,
        events: RefCell<VecDeque<capture::Event>>,
        released: tokio::sync::Notify,
    }

    struct Fake(Rc<Probe>);

    impl Capture for Fake {
        fn renew(&self) {
            self.0.renewals.set(self.0.renewals.get() + 1);
        }

        fn event(&self) -> Option<capture::Event> {
            self.0.events.borrow_mut().pop_front()
        }

        fn stop(self: Box<Self>, _: Option<capture::Point>) {}
    }

    impl Drop for Fake {
        fn drop(&mut self) {
            self.0.active.set(false);
            self.0.released.notify_one();
        }
    }

    async fn helper_pipe(probe: Rc<Probe>, drive: impl AsyncFnOnce(DuplexStream)) {
        let (service, mut helper) = tokio::io::duplex(4096);
        let desktop = Desktop::new(Box::new(move |_| {
            assert!(!probe.active.replace(true));
            Ok(Box::new(Fake(probe.clone())))
        }));
        let (result, ()) = tokio::time::timeout(capture::LEASE_TIMEOUT * 5, async {
            tokio::join!(
                helper::serve_input(
                    &mut helper,
                    || panic!("unexpected remote control slot"),
                    false,
                    Some(desktop)
                ),
                drive(service),
            )
        })
        .await
        .unwrap();
        result.unwrap();
    }

    async fn call(pipe: &mut DuplexStream, capture: KvmCapture) -> Response {
        let request = Packet::new(Request {
            slot: KVM_SLOT,
            command: Command::Kvm(capture),
        });
        protocol::write(pipe, &request).await.unwrap();
        protocol::read(pipe).await.unwrap().message
    }

    async fn start(pipe: &mut DuplexStream) {
        assert!(matches!(
            call(
                pipe,
                KvmCapture::Start {
                    hotkey: "Ctrl+Alt+Shift+Esc".into()
                }
            )
            .await,
            Response::Ok
        ));
    }

    #[tokio::test]
    async fn disconnect_drops_capture_before_the_lease_timeout() {
        let probe = Rc::new(Probe::default());
        helper_pipe(probe.clone(), async |mut pipe| {
            start(&mut pipe).await;
            assert!(probe.active.get());
            drop(pipe);
            tokio::time::timeout(capture::LEASE_TIMEOUT / 2, probe.released.notified())
                .await
                .unwrap();
            assert!(!probe.active.get());
        })
        .await;
    }

    #[tokio::test]
    async fn renew_keeps_capture_and_a_missed_renewal_cannot_reactivate_it() {
        let probe = Rc::new(Probe::default());
        helper_pipe(probe.clone(), async |mut pipe| {
            start(&mut pipe).await;
            tokio::time::sleep(capture::LEASE_TIMEOUT / 2).await;
            assert!(matches!(call(&mut pipe, KvmCapture::Renew).await, Response::KvmEvents(events) if events.is_empty()));
            assert_eq!(probe.renewals.get(), 2);
            tokio::time::sleep(capture::LEASE_TIMEOUT * 3 / 5).await;
            assert!(probe.active.get());
            tokio::time::timeout(capture::LEASE_TIMEOUT, probe.released.notified()).await.unwrap();
            assert!(!probe.active.get());
            assert!(matches!(
                call(&mut pipe, KvmCapture::Renew).await,
                Response::KvmEvents(events) if events == [KvmEvent::Released(KvmRelease::CaptureLost)]
            ));
            assert_eq!(probe.renewals.get(), 2);
        }).await;
    }

    #[tokio::test]
    async fn renew_batches_motion_without_crossing_button_events() {
        let probe = Rc::new(Probe::default());
        helper_pipe(probe.clone(), async |mut pipe| {
            start(&mut pipe).await;
            probe.events.borrow_mut().extend([
                capture::Event::Motion { dx: 3, dy: -2 },
                capture::Event::Motion { dx: 5, dy: 10 },
                capture::Event::Button {
                    button: input::MouseButton::Right,
                    down: true,
                },
                capture::Event::Motion { dx: 2, dy: 2 },
            ]);
            assert!(matches!(
                call(&mut pipe, KvmCapture::Renew).await,
                Response::KvmEvents(events) if events == [
                    KvmEvent::Motion { dx: 8, dy: 8 },
                    KvmEvent::Button { button: 2, down: true },
                    KvmEvent::Motion { dx: 2, dy: 2 },
                ]
            ));
            probe.events.borrow_mut().extend([
                capture::Event::Motion { dx: 1, dy: 1 },
                capture::Event::Released(capture::Release::Hotkey),
            ]);
            assert!(matches!(
                call(&mut pipe, KvmCapture::Renew).await,
                Response::KvmEvents(events) if events == [KvmEvent::Released(KvmRelease::Hotkey)]
            ));
            assert!(!probe.active.get());
        })
        .await;
    }
}
