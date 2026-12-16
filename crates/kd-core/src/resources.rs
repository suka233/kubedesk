use std::rc::Rc;

use kd_capture::{CursorSource, CursorState};
use kd_input::{HidUsage, InputInjector, MomentumPhase, MouseButton, ScrollPhase, ScrollUnit};
use kd_session::runtime::{DisplayMap, HostResources, RegistryEncoderFactory};

use crate::Result;

#[cfg(all(target_os = "linux", any(feature = "screen", feature = "input")))]
use kd_capture::{
    Capturer,
    portal::{LinuxSession, PortalError, PortalSession},
};

/// Creates platform resources on the thread that will run the host session.
pub type ResourceFactory = Rc<dyn Fn() -> Result<HostResources>>;

/// Uses the platform capture, cursor and input factories with the complete display layout.
pub fn native_resources() -> Result<HostResources> {
    if !cfg!(feature = "screen") && !cfg!(feature = "input") {
        return pattern_resources();
    }
    #[cfg(all(target_os = "linux", any(feature = "screen", feature = "input")))]
    match LinuxSession::detect() {
        LinuxSession::Wayland { .. } => {
            return native_wayland_resources(&crate::default_data_dir(false)?);
        }
        LinuxSession::NoDisplay => {
            return Err(kd_session::Error::from(kd_capture::CaptureError::Unsupported).into());
        }
        LinuxSession::X11 => {}
    }
    let capturer = kd_capture::default_capturer().map_err(kd_session::Error::from)?;
    native_resources_with_capture(capturer)
}

#[cfg(all(target_os = "linux", any(feature = "screen", feature = "input")))]
pub(crate) fn uses_portal() -> bool {
    matches!(LinuxSession::detect(), LinuxSession::Wayland { .. })
}

#[cfg(all(target_os = "linux", any(feature = "screen", feature = "input")))]
pub(crate) fn portal_error(error: PortalError) -> crate::Error {
    kd_session::Error::from(kd_capture::CaptureError::Platform(error.to_string())).into()
}

#[cfg(all(target_os = "linux", any(feature = "screen", feature = "input")))]
pub(crate) fn native_wayland_resources(data_dir: &std::path::Path) -> Result<HostResources> {
    let session = PortalSession::acquire_blocking(data_dir.to_owned()).map_err(portal_error)?;
    let capture =
        kd_capture::PortalCapturer::new(session.clone()).map_err(kd_session::Error::from)?;
    portal_resources(session, capture)
}

#[cfg(all(target_os = "linux", any(feature = "screen", feature = "input")))]
pub(crate) fn portal_resources(
    session: PortalSession,
    capturer: kd_capture::PortalCapturer,
) -> Result<HostResources> {
    let map = DisplayMap::new(capturer.displays().map_err(kd_session::Error::from)?)?;
    let bindings: Vec<_> = session
        .monitors()
        .iter()
        .filter_map(|monitor| map.id(&monitor.id).map(|id| (id, monitor.node_id)))
        .collect();
    let cursor = capturer.cursor_source();
    let rebuild_input = Box::new(
        move |displays| -> kd_input::Result<Box<dyn InputInjector>> {
            if cfg!(feature = "input") && session.has_input() {
                Ok(Box::new(kd_input::PortalInjector::new(
                    session.clone(),
                    displays,
                    &bindings,
                )?))
            } else {
                Ok(Box::new(NullInput))
            }
        },
    );
    Ok(HostResources {
        capturer: Box::new(capturer),
        cursor,
        input: rebuild_input(map.input_geometries()).map_err(kd_session::Error::from)?,
        encoders: native_encoders(),
        rebuild_input,
    })
}

/// Configures native input and encoders against an application-provided screen source.
pub fn native_resources_with_capture(
    capturer: Box<dyn kd_capture::Capturer>,
) -> Result<HostResources> {
    let map = kd_session::runtime::in_runtime_operation(
        kd_session::runtime::RuntimeOperation::Capture,
        || DisplayMap::new(capturer.displays()?),
    )?;
    resources_for_layout(capturer, map)
}

#[cfg(any(target_os = "macos", windows))]
pub(crate) async fn native_resources_for_session() -> Result<HostResources> {
    if !cfg!(feature = "screen") && !cfg!(feature = "input") {
        return pattern_resources();
    }
    let capturer = kd_capture::default_capturer().map_err(kd_session::Error::from)?;
    let map = DisplayMap::from_capturer_async(&*capturer).await?;
    resources_for_layout(capturer, map)
}

fn resources_for_layout(
    capturer: Box<dyn kd_capture::Capturer>,
    map: DisplayMap,
) -> Result<HostResources> {
    Ok(HostResources {
        // Without input permission (for example macOS Accessibility) the host still
        // shares its screen; remote input is dropped until permission is granted.
        input: if cfg!(feature = "input") {
            Box::new(RecoveringInput::new(map.input_geometries()))
        } else {
            Box::new(NullInput)
        },
        capturer,
        cursor: if cfg!(feature = "screen") {
            kd_capture::default_cursor_source().map_err(kd_session::Error::from)?
        } else {
            Box::new(HiddenCursor)
        },
        encoders: native_encoders(),
        rebuild_input: Box::new(|displays| {
            if cfg!(feature = "input") {
                Ok(Box::new(RecoveringInput::new(displays)))
            } else {
                Ok(Box::new(NullInput))
            }
        }),
    })
}

#[cfg(not(target_os = "android"))]
fn native_encoders() -> Box<dyn kd_session::runtime::EncoderFactory> {
    Box::new(RegistryEncoderFactory)
}

#[cfg(target_os = "android")]
fn native_encoders() -> Box<dyn kd_session::runtime::EncoderFactory> {
    // The system encoder may be software in an emulator. Advertise this explicit
    // Android backend without claiming hardware acceleration or bundling a codec.
    struct AndroidEncoderFactory(Vec<kd_codec::CodecKind>);
    impl kd_session::runtime::EncoderFactory for AndroidEncoderFactory {
        fn available(&self) -> &[kd_codec::CodecKind] {
            &self.0
        }
        fn create(
            &self,
            kind: kd_codec::CodecKind,
            config: kd_codec::EncoderConfig,
        ) -> kd_codec::Result<Box<dyn kd_codec::VideoEncoder>> {
            kd_codec::create_encoder(kind, config)
        }
    }
    Box::new(AndroidEncoderFactory(
        kd_codec::available_encoders()
            .into_iter()
            .map(|info| info.kind)
            .collect(),
    ))
}

/// Uses a synthetic moving display, hidden cursor and a no-op input injector.
pub fn pattern_resources() -> Result<HostResources> {
    Ok(pattern_host_resources(
        kd_testkit::pattern::PatternCapturer::default(),
    ))
}

/// Uses a synthetic display of the given size in the desktop helper.
#[cfg(windows)]
pub fn sized_pattern_resources(width: u32, height: u32) -> Result<HostResources> {
    let capture = kd_testkit::pattern::PatternCapturer::new(width, height)
        .map_err(kd_session::Error::from)?;
    Ok(pattern_host_resources(capture))
}

fn pattern_host_resources(capture: kd_testkit::pattern::PatternCapturer) -> HostResources {
    HostResources {
        capturer: Box::new(capture),
        cursor: Box::new(HiddenCursor),
        input: Box::new(NullInput),
        encoders: Box::new(RegistryEncoderFactory),
        rebuild_input: Box::new(|_| Ok(Box::new(NullInput))),
    }
}

/// Adds a second screen to the synthetic desktop.
pub fn two_display_pattern_resources() -> Result<HostResources> {
    let mut resources = pattern_resources()?;
    resources.capturer =
        Box::new(kd_testkit::pattern::PatternCapturer::default().with_second_display());
    Ok(resources)
}

struct HiddenCursor;
impl CursorSource for HiddenCursor {
    fn poll(&mut self) -> kd_capture::Result<CursorState> {
        Ok(CursorState {
            shape: kd_capture::CursorShape::new(1, 1, Default::default(), vec![0; 4].into()),
            position_pixels: Default::default(),
            position_points: Default::default(),
            display_id: None,
            visible: false,
        })
    }
}

struct NullInput;
impl InputInjector for NullInput {
    fn mouse_move(&mut self, _: u64, _: f64, _: f64) -> kd_input::Result<()> {
        Ok(())
    }
    fn mouse_button(&mut self, _: MouseButton, _: bool) -> kd_input::Result<()> {
        Ok(())
    }
    fn mouse_wheel(&mut self, _: f64, _: f64, _: ScrollUnit) -> kd_input::Result<()> {
        Ok(())
    }
    fn key(&mut self, _: HidUsage, _: bool) -> kd_input::Result<()> {
        Ok(())
    }
    fn key_char(&mut self, _: char, _: bool) -> kd_input::Result<()> {
        Ok(())
    }
    fn text(&mut self, _: &str) -> kd_input::Result<()> {
        Ok(())
    }
    fn release_all(&mut self) -> kd_input::Result<()> {
        Ok(())
    }
}

struct RecoveringInput {
    displays: Vec<kd_input::DisplayGeometry>,
    inner: Option<Box<dyn InputInjector>>,
}
impl RecoveringInput {
    fn new(displays: Vec<kd_input::DisplayGeometry>) -> Self {
        use kd_session::runtime::{RuntimeOperation, in_runtime_operation};
        let inner = in_runtime_operation(RuntimeOperation::Input, || {
            kd_input::create_injector(displays.clone()).ok()
        });
        Self { displays, inner }
    }
    fn apply(
        &mut self,
        operation: impl FnOnce(&mut dyn InputInjector) -> kd_input::Result<()>,
    ) -> kd_input::Result<()> {
        use kd_session::runtime::{RuntimeOperation, in_runtime_operation};
        in_runtime_operation(RuntimeOperation::Input, || {
            if self.inner.is_none() {
                self.inner = Some(kd_input::create_injector(self.displays.clone())?);
            }
            operation(&mut **self.inner.as_mut().expect("initialized input"))
        })
    }
}
impl InputInjector for RecoveringInput {
    #[cfg(target_os = "macos")]
    fn uses_system_input_sources(&self) -> bool {
        true
    }

    fn supports_relative_mouse(&self) -> bool {
        self.inner
            .as_ref()
            .is_some_and(|input| input.supports_relative_mouse())
    }

    fn mouse_move_relative(&mut self, display: u64, dx: i32, dy: i32) -> kd_input::Result<()> {
        self.apply(|input| input.mouse_move_relative(display, dx, dy))
    }

    fn sync_pointer_position(&mut self) -> kd_input::Result<()> {
        self.apply(|input| input.sync_pointer_position())
    }

    fn status(&mut self) -> Option<kd_input::InputIssue> {
        use kd_session::runtime::{RuntimeOperation, in_runtime_operation};
        in_runtime_operation(RuntimeOperation::Input, || {
            if let Some(input) = &mut self.inner {
                return input.status();
            }
            if let Some(issue) = kd_input::injection_issue() {
                return Some(issue);
            }
            self.inner = kd_input::create_injector(self.displays.clone()).ok();
            self.inner
                .as_mut()
                .map_or(Some(kd_input::InputIssue::InjectionFailed), |input| {
                    input.status()
                })
        })
    }
    fn mouse_move(&mut self, display: u64, x: f64, y: f64) -> kd_input::Result<()> {
        self.apply(|input| input.mouse_move(display, x, y))
    }

    #[cfg(target_os = "macos")]
    fn mouse_move_workspace(&mut self, x: f64, y: f64) -> kd_input::Result<()> {
        self.apply(|input| input.mouse_move_workspace(x, y))
    }
    fn mouse_button(&mut self, button: MouseButton, down: bool) -> kd_input::Result<()> {
        self.apply(|input| input.mouse_button(button, down))
    }
    #[cfg(target_os = "macos")]
    fn cancel_app_view_button(&mut self, button: MouseButton, pid: u32) -> kd_input::Result<()> {
        self.apply(|input| input.cancel_app_view_button(button, pid))
    }
    fn mouse_wheel(&mut self, dx: f64, dy: f64, unit: ScrollUnit) -> kd_input::Result<()> {
        self.apply(|input| input.mouse_wheel(dx, dy, unit))
    }
    fn scroll(
        &mut self,
        dx: f64,
        dy: f64,
        phase: Option<ScrollPhase>,
        momentum: Option<MomentumPhase>,
    ) -> kd_input::Result<()> {
        self.apply(|input| input.scroll(dx, dy, phase, momentum))
    }
    fn key(&mut self, key: HidUsage, down: bool) -> kd_input::Result<()> {
        self.apply(|input| input.key(key, down))
    }
    fn key_char(&mut self, ch: char, down: bool) -> kd_input::Result<()> {
        self.apply(|input| input.key_char(ch, down))
    }
    fn text(&mut self, text: &str) -> kd_input::Result<()> {
        self.apply(|input| input.text(text))
    }
    fn release_all(&mut self) -> kd_input::Result<()> {
        kd_session::runtime::in_runtime_operation(
            kd_session::runtime::RuntimeOperation::Input,
            || {
                self.inner
                    .as_mut()
                    .map_or(Ok(()), |input| input.release_all())
            },
        )
    }
}
