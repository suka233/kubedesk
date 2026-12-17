use kd_input::{InputInjector, MouseButton, PenPhase, PenSample};
use kd_proto::v1;

use super::DisplayMap;
use crate::{Error, Result};

type Inject = Box<dyn Fn(PenSample) -> kd_input::Result<()>>;

#[derive(Default)]
pub(super) struct PenInput {
    native: Option<Inject>,
    position: Option<PenSample>,
    contact: bool,
}

impl PenInput {
    pub(super) fn native() -> Self {
        #[cfg(windows)]
        if let Ok(device) = kd_input::WindowsPen::new() {
            return Self {
                native: Some(Box::new(move |sample| device.inject(sample))),
                ..Self::default()
            };
        }
        Self::default()
    }

    pub(super) fn inject(
        &mut self,
        mouse: &mut dyn InputInjector,
        displays: &DisplayMap,
        event: v1::PenEvent,
    ) -> Result<()> {
        let phase = match event.phase() {
            v1::PenPhase::Hover => PenPhase::Hover,
            v1::PenPhase::Down => PenPhase::Down,
            v1::PenPhase::Move => PenPhase::Move,
            v1::PenPhase::Up => PenPhase::Up,
            v1::PenPhase::Cancel => PenPhase::Cancel,
            v1::PenPhase::Leave => PenPhase::Leave,
            v1::PenPhase::Unspecified => return Err(Error::Protocol("invalid pen phase")),
        };
        if !event.x.is_finite()
            || !event.y.is_finite()
            || event
                .pressure
                .is_some_and(|value| !(0.0..=1.0).contains(&value))
            || [event.tilt_x, event.tilt_y]
                .into_iter()
                .flatten()
                .any(|value| !(-90..=90).contains(&value))
        {
            return Err(Error::Protocol("invalid pen sample"));
        }
        let Some(display) = displays.get(event.display_id) else {
            return Ok(());
        };
        if match phase {
            PenPhase::Down | PenPhase::Hover | PenPhase::Leave => self.contact,
            PenPhase::Move | PenPhase::Up | PenPhase::Cancel => !self.contact,
        } {
            return Ok(());
        }
        let x = event
            .x
            .floor()
            .clamp(0.0, display.width.saturating_sub(1) as f32) as i32;
        let y = event
            .y
            .floor()
            .clamp(0.0, display.height.saturating_sub(1) as f32) as i32;
        let sample = PenSample {
            x: display.position_pixels.x.saturating_add(x),
            y: display.position_pixels.y.saturating_add(y),
            phase,
            pressure: event.pressure,
            tilt: (event.tilt_x, event.tilt_y),
        };
        if let Some(native) = &self.native {
            match native(sample) {
                Ok(()) => {
                    self.position =
                        (!matches!(phase, PenPhase::Leave | PenPhase::Cancel)).then_some(sample);
                    self.contact = matches!(phase, PenPhase::Down | PenPhase::Move);
                    return Ok(());
                }
                Err(error) => {
                    tracing::info!(%error, "native pen injection unavailable, using mouse input");
                    self.release();
                    self.native = None;
                    if phase == PenPhase::Move {
                        mouse.mouse_move(event.display_id, f64::from(x), f64::from(y))?;
                        mouse.mouse_button(MouseButton::Left, true)?;
                        self.contact = true;
                        return Ok(());
                    }
                }
            }
        }
        match phase {
            PenPhase::Hover | PenPhase::Leave => {}
            PenPhase::Down | PenPhase::Move | PenPhase::Up => {
                mouse.mouse_move(event.display_id, f64::from(x), f64::from(y))?;
                match phase {
                    PenPhase::Down => mouse.mouse_button(MouseButton::Left, true)?,
                    PenPhase::Up if self.contact => mouse.mouse_button(MouseButton::Left, false)?,
                    _ => {}
                }
            }
            PenPhase::Cancel if self.contact => mouse.mouse_button(MouseButton::Left, false)?,
            PenPhase::Cancel => {}
        }
        self.contact = matches!(phase, PenPhase::Down | PenPhase::Move);
        Ok(())
    }

    pub(super) fn release(&mut self) {
        if let (Some(native), Some(sample)) = (&self.native, self.position.take()) {
            let phase = if self.contact {
                PenPhase::Cancel
            } else {
                PenPhase::Leave
            };
            let _ = native(PenSample {
                phase,
                pressure: None,
                tilt: (None, None),
                ..sample
            });
        }
        self.contact = false;
    }
}

#[cfg(all(test, feature = "screen", feature = "input", not(target_os = "ios")))]
mod tests {
    use std::{
        sync::{Arc, Mutex},
        time::Duration,
    };

    use kd_capture::DisplayInfo;
    use tokio::sync::mpsc;

    use super::*;
    use crate::{
        HostSession, ViewerSession,
        runtime::{
            SECOND_SCREEN_PERMISSIONS, SecondScreenLease, host_hello, second_screen_media,
            viewer_hello,
        },
        test_support::{HostUi, ViewerUi, pair, policy, resources},
    };

    struct Lease(DisplayInfo);

    #[async_trait::async_trait(?Send)]
    impl SecondScreenLease for Lease {
        async fn configure(
            &mut self,
            _: v1::CastScreen,
            _: v1::SecondScreenSide,
        ) -> std::result::Result<DisplayInfo, v1::SecondScreenStatus> {
            Ok(self.0.clone())
        }

        async fn release(self: Box<Self>) {}
    }

    #[tokio::test(flavor = "current_thread")]
    async fn dedicated_viewer_delivers_pressure_tilt_and_releases_a_contact_on_loopback() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let mut pair = pair(Default::default()).await;
                let actions = Arc::new(Mutex::new(Vec::new()));
                let resources = resources(actions, 320, 180);
                let mut display = resources.capturer.displays().unwrap().remove(0);
                display.is_virtual = true;
                let screen = v1::CastScreen {
                    pixel_width: 320,
                    pixel_height: 180,
                    scale: 1.0,
                    refresh_hz: 120.0,
                    platform: v1::Platform::Android as i32,
                    touch: true,
                };
                let mut host_hello = host_hello(&*resources.encoders);
                host_hello.second_screen = true;
                host_hello.second_screen_pen = true;
                let mut viewer_hello = viewer_hello(&SECOND_SCREEN_PERMISSIONS);
                viewer_hello.platform = screen.platform;
                viewer_hello.second_screen = true;
                viewer_hello.second_screen_pen = true;
                viewer_hello.mobile_display_latency = true;
                viewer_hello.second_screen_setup = Some(Box::new(v1::SecondScreenSetup {
                    screen: Some(screen),
                    ..Default::default()
                }));
                second_screen_media(&mut viewer_hello);
                let host_ui = HostUi::default();
                let viewer_ui = ViewerUi::default();
                let (host, viewer) = tokio::join!(
                    pair.host
                        .authenticate_host(host_hello, policy(true), &host_ui),
                    pair.viewer.authenticate_viewer(
                        viewer_hello,
                        &viewer_ui,
                        &mut pair.viewer_cache
                    ),
                );
                for ready in [host.unwrap(), viewer.unwrap()] {
                    assert!(ready.negotiated.second_screen_pen);
                    assert!(ready.negotiated.game_mode);
                    assert!(ready.negotiated.video_decode_feedback);
                }
                let (host, _, _) = HostSession::new_second_screen(
                    pair.host,
                    resources,
                    Box::new(host_ui),
                    Box::new(Lease(display.clone())),
                    screen,
                    v1::SecondScreenSide::Right,
                    display,
                )
                .unwrap();
                let (samples, mut injected) = mpsc::unbounded_channel();
                *host.pen.borrow_mut() = Some(PenInput {
                    native: Some(Box::new(move |sample| {
                        samples.send(sample).unwrap();
                        Ok(())
                    })),
                    ..Default::default()
                });
                let host_task = tokio::task::spawn_local(host.run());
                pair.viewer.recv_second_screen_startup().await.unwrap();
                let (viewer, viewer_handle, _pictures) = ViewerSession::new(pair.viewer).unwrap();
                let viewer_task = tokio::task::spawn_local(viewer.run());
                let pen = viewer_handle
                    .take_diagnostics()
                    .unwrap()
                    .second_screen_pen
                    .unwrap();
                let list = viewer_handle.wait_displays().await.unwrap();
                let display_id = list.displays[0].id;
                let mut event = v1::PenEvent {
                    display_id,
                    x: 42.5,
                    y: 70.25,
                    phase: v1::PenPhase::Down as i32,
                    pressure: Some(0.625),
                    tilt_x: Some(24),
                    tilt_y: Some(-15),
                };
                pen.send(event).await.unwrap();
                event.phase = v1::PenPhase::Move as i32;
                event.x += 1.0;
                pen.send(event).await.unwrap();
                pen.release().await.unwrap();
                let expected = PenSample {
                    x: 42,
                    y: 70,
                    phase: PenPhase::Down,
                    pressure: Some(0.625),
                    tilt: (Some(24), Some(-15)),
                };
                for sample in [
                    expected,
                    PenSample {
                        x: 43,
                        phase: PenPhase::Move,
                        ..expected
                    },
                    PenSample {
                        x: 43,
                        phase: PenPhase::Cancel,
                        pressure: None,
                        tilt: (None, None),
                        ..expected
                    },
                ] {
                    let observed = tokio::time::timeout(Duration::from_secs(2), injected.recv())
                        .await
                        .unwrap();
                    assert_eq!(observed, Some(sample));
                }
                viewer_handle.close(v1::CloseReason::Normal).await.unwrap();
                assert!(host_task.await.unwrap().is_ok());
                assert!(viewer_task.await.unwrap().is_ok());
            })
            .await;
    }
}
