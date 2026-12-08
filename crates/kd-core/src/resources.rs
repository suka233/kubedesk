use std::rc::Rc;

use kd_capture::{CursorSource, CursorState};
use kd_input::{HidUsage, InputInjector, MomentumPhase, MouseButton, ScrollPhase, ScrollUnit};
use kd_session::runtime::{DisplayMap, HostResources, RegistryEncoderFactory};

use crate::Result;

/// Creates platform resources on the thread that will run the host session.
pub type ResourceFactory = Rc<dyn Fn() -> Result<HostResources>>;

/// Uses the platform capture, cursor and input factories with the complete display layout.
pub fn native_resources() -> Result<HostResources> {
    if !cfg!(feature = "screen") && !cfg!(feature = "input") {
        return pattern_resources();
    }
    let capturer = kd_capture::default_capturer().map_err(kd_session::Error::from)?;
    native_resources_with_capture(capturer)
}

/// Configures native input and encoders against an application-provided screen source.
pub fn native_resources_with_capture(
    capturer: Box<dyn kd_capture::Capturer>,
) -> Result<HostResources> {
    let map = DisplayMap::new(capturer.displays().map_err(kd_session::Error::from)?)?;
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
    Ok(HostResources {
        capturer: Box::new(kd_testkit::pattern::PatternCapturer::default()),
        cursor: Box::new(HiddenCursor),
        input: Box::new(NullInput),
        encoders: Box::new(RegistryEncoderFactory),
        rebuild_input: Box::new(|_| Ok(Box::new(NullInput))),
    })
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
        let inner = kd_input::create_injector(displays.clone()).ok();
        Self { displays, inner }
    }
    fn apply(
        &mut self,
        operation: impl FnOnce(&mut dyn InputInjector) -> kd_input::Result<()>,
    ) -> kd_input::Result<()> {
        if self.inner.is_none() {
            self.inner = Some(kd_input::create_injector(self.displays.clone())?);
        }
        operation(&mut **self.inner.as_mut().expect("initialized input"))
    }
}
impl InputInjector for RecoveringInput {
    #[cfg(target_os = "macos")]
    fn uses_system_input_sources(&self) -> bool {
        true
    }

    fn status(&mut self) -> Option<kd_input::InputIssue> {
        if let Some(input) = &mut self.inner {
            return input.status();
        }
        if let Some(issue) = kd_input::injection_issue() {
            return Some(issue);
        }
        if self.inner.is_none() {
            self.inner = kd_input::create_injector(self.displays.clone()).ok();
        }
        self.inner
            .as_mut()
            .map_or(Some(kd_input::InputIssue::InjectionFailed), |input| {
                input.status()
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
        self.inner
            .as_mut()
            .map_or(Ok(()), |input| input.release_all())
    }
}
