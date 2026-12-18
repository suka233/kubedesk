use super::{Backend, Lease, Screen, Side, Status};
use crate::Node;
use kd_capture::DisplayInfo;

#[cfg(all(
    any(windows, target_os = "macos"),
    feature = "screen",
    feature = "input"
))]
use kd_capture::{CaptureError, DisplaySide};

pub(crate) struct Native {
    #[cfg(all(target_os = "macos", feature = "screen", feature = "input"))]
    data_dir: std::path::PathBuf,
    #[cfg(all(windows, feature = "screen", feature = "input"))]
    desktop: kd_capture::windows::virtual_display::Desktop,
}

impl Native {
    pub(crate) fn local(_node: &Node) -> Self {
        Self {
            #[cfg(all(target_os = "macos", feature = "screen", feature = "input"))]
            data_dir: _node.data_dir(),
            #[cfg(all(windows, feature = "screen", feature = "input"))]
            desktop: kd_capture::windows::virtual_display::Desktop::Current,
        }
    }

    #[cfg(all(windows, feature = "screen", feature = "input"))]
    pub(crate) fn console(session: u32) -> Self {
        Self {
            desktop: kd_capture::windows::virtual_display::Desktop::Console(session),
        }
    }
}

#[cfg(all(
    any(windows, target_os = "macos"),
    feature = "screen",
    feature = "input"
))]
fn side(side: Side) -> DisplaySide {
    match side {
        Side::Right => DisplaySide::Right,
        Side::Left => DisplaySide::Left,
        Side::Top => DisplaySide::Top,
        Side::Bottom => DisplaySide::Bottom,
    }
}

#[cfg(all(
    any(windows, target_os = "macos"),
    feature = "screen",
    feature = "input"
))]
fn status(error: CaptureError) -> Status {
    match error {
        CaptureError::VirtualDisplayLimit => Status::Busy,
        CaptureError::Unsupported => Status::Unsupported,
        error => {
            tracing::warn!(%error, "second-screen virtual display operation failed");
            Status::DisplayFailed
        }
    }
}

#[cfg(all(
    any(windows, target_os = "macos"),
    feature = "screen",
    feature = "input"
))]
fn worker_failed(error: tokio::task::JoinError) -> Status {
    tracing::warn!(%error, "second-screen virtual display worker failed");
    Status::DisplayFailed
}

#[cfg(any(
    test,
    all(
        any(windows, target_os = "macos"),
        feature = "screen",
        feature = "input"
    )
))]
fn bounded(screen: Screen, limit: (u32, u32), minimum: u32) -> kd_capture::Result<(u32, u32)> {
    let width = f64::from(screen.pixel_width);
    let height = f64::from(screen.pixel_height);
    let upper = (f64::from(limit.0) / width).min(f64::from(limit.1) / height);
    let lower = (f64::from(minimum) / width).max(f64::from(minimum) / height);
    if lower > upper {
        return Err(kd_capture::CaptureError::InvalidInput(
            "display aspect ratio outside the virtual monitor limits".into(),
        ));
    }
    let factor = 1.0_f64.clamp(lower, upper);
    let even = |length: f64| (((length * factor) / 2.0).floor() as u32 * 2).max(minimum);
    Ok((even(width), even(height)))
}

#[async_trait::async_trait(?Send)]
impl Backend for Native {
    fn availability(&self) -> Status {
        #[cfg(all(target_os = "macos", feature = "screen", feature = "input"))]
        {
            if !kd_capture::macos_virtual_display_os_supported() {
                Status::OsTooOld
            } else if kd_capture::macos_virtual_display_supported() {
                Status::Success
            } else {
                Status::Unsupported
            }
        }
        #[cfg(all(windows, feature = "screen", feature = "input"))]
        {
            use kd_capture::windows::virtual_display::{self, Desktop};
            match virtual_display::probe() {
                Err(CaptureError::PermissionDenied) => Status::PolicyDenied,
                Err(_) => Status::NoDriver,
                Ok(())
                    if matches!(self.desktop, Desktop::Current)
                        && !virtual_display::current_console() =>
                {
                    Status::Unsupported
                }
                Ok(()) => Status::Success,
            }
        }
        #[cfg(not(all(
            any(windows, target_os = "macos"),
            feature = "screen",
            feature = "input"
        )))]
        Status::Unsupported
    }

    async fn create(
        &self,
        _screen: Screen,
        _side: Side,
    ) -> Result<(Box<dyn Lease>, DisplayInfo), Status> {
        #[cfg(all(target_os = "macos", feature = "screen", feature = "input"))]
        {
            let directory = self.data_dir.clone();
            let (lease, info) = tokio::task::spawn_blocking(move || {
                let scope =
                    kd_capture::VirtualDisplayScope::for_data_dir(&directory).map_err(status)?;
                let display = NativeLease::create(scope, _screen, _side).map_err(status)?;
                let info = display.info().map_err(status)?;
                let refresh_hz = display.refresh_hz();
                Ok((
                    NativeLease {
                        display: Some(display),
                        refresh_hz,
                    },
                    info,
                ))
            })
            .await
            .map_err(worker_failed)??;
            Ok((Box::new(lease), info))
        }
        #[cfg(all(windows, feature = "screen", feature = "input"))]
        {
            let desktop = self.desktop;
            let (lease, info) = tokio::task::spawn_blocking(move || {
                let display = NativeLease::create(desktop, _screen, _side).map_err(status)?;
                let info = display.display().map_err(status)?;
                let refresh_hz = super::select_refresh_hz(_screen.refresh_hz);
                Ok((
                    NativeLease {
                        display: Some(display),
                        refresh_hz,
                    },
                    info,
                ))
            })
            .await
            .map_err(worker_failed)??;
            Ok((Box::new(lease), info))
        }
        #[cfg(not(all(
            any(windows, target_os = "macos"),
            feature = "screen",
            feature = "input"
        )))]
        Err(Status::Unsupported)
    }
}

#[cfg(all(target_os = "macos", feature = "screen", feature = "input"))]
type Display = kd_capture::ExtendedDisplay;
#[cfg(all(windows, feature = "screen", feature = "input"))]
type Display = kd_capture::windows::virtual_display::VirtualDisplay;

#[cfg(all(
    any(windows, target_os = "macos"),
    feature = "screen",
    feature = "input"
))]
struct NativeLease {
    display: Option<Display>,
    refresh_hz: u32,
}

#[cfg(all(target_os = "macos", feature = "screen", feature = "input"))]
impl NativeLease {
    const LIMIT: (u32, u32) = (4096, 4096);

    fn create(
        scope: kd_capture::VirtualDisplayScope,
        screen: Screen,
        placement: Side,
    ) -> kd_capture::Result<Display> {
        Display::create(
            scope,
            bounded(screen, Self::LIMIT, 2)?,
            Self::LIMIT,
            screen.scale >= 1.75,
            side(placement),
            super::select_refresh_hz(screen.refresh_hz),
        )
    }

    fn configure_display(
        display: &mut Display,
        screen: Screen,
        placement: Side,
    ) -> kd_capture::Result<DisplayInfo> {
        display.configure(
            bounded(screen, Self::LIMIT, 2)?,
            Self::LIMIT,
            screen.scale >= 1.75,
            side(placement),
            super::select_refresh_hz(screen.refresh_hz),
        )
    }
}

#[cfg(all(windows, feature = "screen", feature = "input"))]
impl NativeLease {
    fn mode(screen: Screen) -> kd_capture::Result<kd_capture::windows::virtual_display::Mode> {
        let limit = if screen.pixel_width >= screen.pixel_height {
            (3840, 2400)
        } else {
            (2400, 3840)
        };
        let (width, height) = bounded(screen, limit, 320)?;
        Ok(kd_capture::windows::virtual_display::Mode {
            width,
            height,
            hz: super::select_refresh_hz(screen.refresh_hz),
        })
    }

    fn scale(display: &mut Display, scale: f64) {
        if let Err(error) = display.set_scale((scale * 100.0).round() as u32) {
            tracing::warn!(%error, "Windows did not apply the requested second-screen scale");
        }
    }

    fn create(
        desktop: kd_capture::windows::virtual_display::Desktop,
        screen: Screen,
        placement: Side,
    ) -> kd_capture::Result<Display> {
        use kd_capture::windows::virtual_display::Options;
        let mut display = Display::create(
            desktop,
            Options {
                mode: Self::mode(screen)?,
                slot: None,
                placement: side(placement),
                primary: false,
            },
        )?;
        Self::scale(&mut display, screen.scale);
        Ok(display)
    }

    fn configure_display(
        display: &mut Display,
        screen: Screen,
        placement: Side,
    ) -> kd_capture::Result<DisplayInfo> {
        display.resize(Self::mode(screen)?)?;
        display.place(side(placement))?;
        Self::scale(display, screen.scale);
        display.display()
    }
}

#[cfg(all(
    any(windows, target_os = "macos"),
    feature = "screen",
    feature = "input"
))]
#[async_trait::async_trait(?Send)]
impl Lease for NativeLease {
    fn refresh_hz(&self) -> u32 {
        self.refresh_hz
    }

    async fn configure(&mut self, screen: Screen, side: Side) -> Result<DisplayInfo, Status> {
        let mut display = self.display.take().ok_or(Status::DisplayFailed)?;
        let (display, result, refresh_hz) = tokio::task::spawn_blocking(move || {
            let result = Self::configure_display(&mut display, screen, side);
            #[cfg(target_os = "macos")]
            let refresh_hz = display.refresh_hz();
            #[cfg(windows)]
            let refresh_hz = super::select_refresh_hz(screen.refresh_hz);
            (display, result, refresh_hz)
        })
        .await
        .map_err(worker_failed)?;
        self.display = Some(display);
        if result.is_ok() {
            self.refresh_hz = refresh_hz;
        }
        result.map_err(status)
    }

    async fn release(mut self: Box<Self>) {
        if let Err(error) = tokio::task::spawn_blocking(move || drop(self.display.take())).await {
            tracing::warn!(%error, "second screen release worker failed");
        }
    }
}

#[cfg(all(
    any(windows, target_os = "macos"),
    feature = "screen",
    feature = "input"
))]
impl Drop for NativeLease {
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

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(all(
        any(windows, target_os = "macos"),
        feature = "screen",
        feature = "input"
    ))]
    #[test]
    fn local_display_failure_has_its_own_status() {
        assert_eq!(
            status(CaptureError::Platform("virtual display pipe closed".into())),
            Status::DisplayFailed
        );
        assert_eq!(status(CaptureError::VirtualDisplayLimit), Status::Busy);
        assert_eq!(status(CaptureError::Unsupported), Status::Unsupported);
    }

    #[test]
    fn caps_large_modes_and_keeps_orientation_and_aspect() {
        let landscape = Screen {
            pixel_width: 6000,
            pixel_height: 4000,
            ..Default::default()
        };
        let portrait = Screen {
            pixel_width: 4000,
            pixel_height: 6000,
            ..Default::default()
        };
        assert_eq!(bounded(landscape, (3840, 2400), 320).unwrap(), (3600, 2400));
        assert_eq!(bounded(portrait, (2400, 3840), 320).unwrap(), (2400, 3600));
        assert_eq!(
            bounded(
                Screen {
                    pixel_width: 2388,
                    pixel_height: 1668,
                    ..Default::default()
                },
                (3840, 2400),
                320
            )
            .unwrap(),
            (2388, 1668)
        );
    }

    #[test]
    fn selects_the_highest_rate_at_or_below_the_receivers_refresh() {
        for (reported, selected) in [
            (0.0, 60),
            (48.0, 60),
            (59.94, 60),
            (60.0, 60),
            (119.88, 60),
            (120.0, 120),
            (143.99, 120),
            (144.0, 144),
            (240.0, 144),
        ] {
            assert_eq!(super::super::select_refresh_hz(reported), selected);
        }
    }
}
