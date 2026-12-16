use std::{
    collections::BTreeSet,
    num::NonZeroU32,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

use anyhow::{Context, Result};
use kd_sdk::{
    InputEvent, MouseButtonKind, WheelUnit,
    unstable_internal::internal::kd_session::runtime::VideoMeasurement,
};
use winit::{
    application::ApplicationHandler,
    dpi::LogicalSize,
    event::{ElementState, Ime, MouseButton, MouseScrollDelta, WindowEvent},
    event_loop::{ActiveEventLoop, ControlFlow, EventLoop},
    keyboard::{KeyCode, PhysicalKey},
    window::{Window, WindowId},
};

use crate::Connect;

struct Image {
    display: u64,
    width: u32,
    height: u32,
    bgra: Vec<u8>,
    timing: Option<(VideoMeasurement, i64, Instant)>,
}
#[derive(Default)]
struct Shared {
    image: Option<Image>,
    generation: u64,
    title: String,
}

pub(super) fn run(config: crate::ClientConfig, connect: Box<Connect>) -> Result<()> {
    run_view(config, Request::Connect(connect))
}

pub(super) fn run_measurement(
    config: crate::ClientConfig,
    args: crate::measure::Args,
) -> Result<()> {
    run_view(config, Request::Measure(Box::new(args)))
}

enum Request {
    Connect(Box<Connect>),
    Measure(Box<crate::measure::Args>),
}

pub(super) struct MeasurementView {
    shared: Arc<Mutex<Shared>>,
    closed: Arc<AtomicBool>,
}

impl MeasurementView {
    pub(super) fn is_closed(&self) -> bool {
        self.closed.load(Ordering::SeqCst)
    }

    pub(super) fn submit(
        &self,
        frame: &kd_sdk::VideoFrame,
        observer: &VideoMeasurement,
    ) -> Result<()> {
        let bgra = kd_sdk::frame_bgra(frame)?;
        let mut state = self.shared.lock().expect("view state poisoned");
        state.generation += 1;
        state.image = Some(Image {
            display: frame.display_id,
            width: frame.width,
            height: frame.height,
            bgra,
            timing: Some((observer.clone(), frame.pts_us, frame.decoded_at())),
        });
        Ok(())
    }
}

fn run_view(config: crate::ClientConfig, request: Request) -> Result<()> {
    let shared = Arc::new(Mutex::new(Shared {
        title: format!("{} — Connecting…", kd_sdk::build_config().product_name),
        ..Default::default()
    }));
    let closed = Arc::new(AtomicBool::new(false));
    let pointer = Arc::new(Mutex::new(None));
    let (commands, received) = tokio::sync::mpsc::channel(256);
    let worker_shared = shared.clone();
    let worker_closed = closed.clone();
    let worker_pointer = pointer.clone();
    let interactive = matches!(&request, Request::Connect(_));
    let worker = std::thread::Builder::new()
        .name("viewer.network".into())
        .spawn(move || {
            let result = match request {
                Request::Connect(connect) => crate::run_cli(network(
                    config,
                    *connect,
                    worker_shared,
                    worker_closed.clone(),
                    worker_pointer,
                    received,
                )),
                Request::Measure(args) => crate::run_cli(crate::measure::run(
                    config,
                    *args,
                    Some(MeasurementView {
                        shared: worker_shared,
                        closed: worker_closed.clone(),
                    }),
                )),
            }
            .and_then(|result| {
                result.map_err(|error| kd_sdk::Error::Connection(error.to_string()))
            });
            worker_closed.store(true, Ordering::SeqCst);
            result
        })?;
    let event_loop = EventLoop::new()?;
    let mut app = App {
        window: None,
        surface: None,
        shared,
        closed: closed.clone(),
        pointer,
        commands: interactive.then_some(commands),
        keys: BTreeSet::new(),
        buttons: Vec::new(),
        composing: false,
        focused: true,
        cursor: None,
        generation: 0,
        error: None,
    };
    let result = event_loop.run_app(&mut app);
    closed.store(true, Ordering::SeqCst);
    let network = worker
        .join()
        .map_err(|_| anyhow::anyhow!("viewer network thread panicked"))?;
    result?;
    network?;
    if let Some(error) = app.error {
        return Err(error);
    }
    Ok(())
}

async fn network(
    config: crate::ClientConfig,
    mut connect: Connect,
    shared: Arc<Mutex<Shared>>,
    closed: Arc<AtomicBool>,
    pointer: Arc<Mutex<Option<InputEvent>>>,
    mut commands: tokio::sync::mpsc::Receiver<InputEvent>,
) -> Result<()> {
    let desk = crate::builder(config, connect.connection.server.take()).build()?;
    let mut options = crate::options(&mut connect.connection);
    options.view_only = connect.view_only;
    options.recording = connect.record;
    let mut session = crate::connect_session(&desk, &connect.connection, options).await?;
    if connect.audio {
        session.enable_recording_audio().await?;
    }
    crate::print_start(&session, connect.headless.json)?;
    let windows = session.windows_sessions();
    let mut tick = tokio::time::interval(Duration::from_millis(16));
    let deadline = connect
        .headless
        .duration
        .map(|duration| tokio::time::Instant::now() + Duration::from_secs(duration));
    loop {
        if closed.load(Ordering::SeqCst) {
            break;
        }
        tokio::select! {
            _ = tick.tick() => {
                let movement = pointer.lock().expect("pointer poisoned").take();
                if let Some(movement) = movement { send_input(&session, movement, windows.is_some()).await?; }
                let stats = session.statistics();
                let desktop = windows.as_ref().map_or("", |windows| match windows.borrow().status.phase() {
                    kd_sdk::WindowsSessionPhase::Disconnected => " | Windows session disconnected",
                    kd_sdk::WindowsSessionPhase::Unavailable => " | Windows desktop unavailable",
                    _ => "",
                });
                shared.lock().expect("view state poisoned").title = format!("{} — {} | {:.1} fps | SAS {}{desktop}", kd_sdk::build_config().product_name, stats.path.as_str(), stats.fps, stats.sas);
            }
            event = commands.recv() => match event { Some(event) => {
                let movement = pointer.lock().expect("pointer poisoned").take();
                if let Some(movement) = movement { send_input(&session, movement, windows.is_some()).await?; }
                send_input(&session, event, windows.is_some()).await?;
            }, None => break },
            frame = session.next_frame() => match frame {
                Some(frame) => {
                    let bgra = kd_sdk::frame_bgra(&frame)?;
                    let mut state = shared.lock().expect("view state poisoned");
                    state.image = Some(Image { display: frame.display_id, width: frame.width, height: frame.height, bgra, timing: None });
                    state.generation += 1;
                }
                None if session.close_reason() == Some("windows_session_ended") => anyhow::bail!("windows_session_ended"),
                None => break,
            },
            _ = async { match deadline { Some(deadline) => tokio::time::sleep_until(deadline).await, None => std::future::pending().await } } => break,
            _ = tokio::signal::ctrl_c() => break,
        }
    }
    crate::print_stats(
        &session,
        connect.headless.json,
        true,
        session.statistics().decoded_frames,
    )?;
    crate::assistance::close_recorded(&mut session).await?;
    Ok(())
}

async fn send_input(
    session: &kd_sdk::RemoteSession,
    event: InputEvent,
    windows: bool,
) -> Result<()> {
    match session.send_input(event).await {
        Err(kd_sdk::Error::Operation(error))
            if windows
                && matches!(
                    error.downcast_ref::<kd_sdk::FeatureError>(),
                    Some(kd_sdk::FeatureError::Unavailable)
                ) =>
        {
            Ok(())
        }
        result => Ok(result?),
    }
}

struct App {
    window: Option<Arc<Window>>,
    surface: Option<softbuffer::Surface<Arc<Window>, Arc<Window>>>,
    shared: Arc<Mutex<Shared>>,
    closed: Arc<AtomicBool>,
    pointer: Arc<Mutex<Option<InputEvent>>>,
    commands: Option<tokio::sync::mpsc::Sender<InputEvent>>,
    keys: BTreeSet<String>,
    buttons: Vec<MouseButtonKind>,
    composing: bool,
    focused: bool,
    cursor: Option<(f64, f64)>,
    generation: u64,
    error: Option<anyhow::Error>,
}

impl App {
    fn send(&self, event: InputEvent) {
        if self
            .commands
            .as_ref()
            .is_some_and(|commands| commands.try_send(event).is_err())
        {
            // An overloaded ordered input queue ends the session so the host
            // releases its input ledger instead of losing a key-up event.
            self.closed.store(true, Ordering::SeqCst);
        }
    }
    fn release(&mut self) {
        for code in std::mem::take(&mut self.keys) {
            self.send(InputEvent::Key { code, down: false });
        }
        for button in std::mem::take(&mut self.buttons) {
            self.send(InputEvent::MouseButton {
                button,
                down: false,
            });
        }
    }
    fn remote_pointer(&self) -> Option<InputEvent> {
        let window = self.window.as_ref()?;
        let cursor = self.cursor?;
        let shared = self.shared.lock().expect("view state poisoned");
        let image = shared.image.as_ref()?;
        let size = window.inner_size();
        let viewport = Viewport::fit(size.width, size.height, image.width, image.height)?;
        let (x, y) = viewport.position(cursor.0, cursor.1, image.width, image.height)?;
        Some(InputEvent::MouseMove {
            display_id: image.display,
            x,
            y,
        })
    }
    fn draw(&mut self) -> Result<()> {
        let Some(window) = &self.window else {
            return Ok(());
        };
        let size = window.inner_size();
        let (Some(width), Some(height)) =
            (NonZeroU32::new(size.width), NonZeroU32::new(size.height))
        else {
            return Ok(());
        };
        let surface = self
            .surface
            .as_mut()
            .context("window surface unavailable")?;
        surface
            .resize(width, height)
            .map_err(|error| anyhow::anyhow!("resize surface: {error}"))?;
        let mut buffer = surface
            .buffer_mut()
            .map_err(|error| anyhow::anyhow!("map surface: {error}"))?;
        buffer.fill(0x101216);
        let state = self.shared.lock().expect("view state poisoned");
        let mut presentation = None;
        if let Some(image) = &state.image
            && let Some(viewport) =
                Viewport::fit(size.width, size.height, image.width, image.height)
        {
            for y in 0..viewport.height {
                let source_y = u64::from(y) * u64::from(image.height) / u64::from(viewport.height);
                for x in 0..viewport.width {
                    let source_x =
                        u64::from(x) * u64::from(image.width) / u64::from(viewport.width);
                    let offset = (source_y * u64::from(image.width) + source_x) as usize * 4;
                    let pixel = &image.bgra[offset..offset + 4];
                    buffer[((y + viewport.y) * size.width + x + viewport.x) as usize] =
                        u32::from(pixel[0]) | u32::from(pixel[1]) << 8 | u32::from(pixel[2]) << 16;
                }
            }
            if self.generation != state.generation
                && let Some((observer, pts, decoded_at)) = &image.timing
            {
                presentation = Some((observer.clone(), image.display, *pts, *decoded_at));
            }
        }
        self.generation = state.generation;
        drop(state);
        buffer
            .present()
            .map_err(|error| anyhow::anyhow!("present frame: {error}"))?;
        if let Some((observer, display, pts, decoded_at)) = presentation {
            observer.presented(display, pts, decoded_at);
        }
        Ok(())
    }
}

impl ApplicationHandler for App {
    fn resumed(&mut self, event_loop: &ActiveEventLoop) {
        if self.window.is_some() {
            return;
        }
        let result = (|| -> Result<_> {
            let window = Arc::new(
                event_loop.create_window(
                    Window::default_attributes()
                        .with_title(&self.shared.lock().expect("view state poisoned").title)
                        .with_inner_size(LogicalSize::new(960.0, 600.0))
                        .with_min_inner_size(LogicalSize::new(320.0, 180.0)),
                )?,
            );
            window.set_ime_allowed(true);
            let context = softbuffer::Context::new(window.clone())
                .map_err(|error| anyhow::anyhow!("create surface context: {error}"))?;
            let surface = softbuffer::Surface::new(&context, window.clone())
                .map_err(|error| anyhow::anyhow!("create surface: {error}"))?;
            Ok((window, surface))
        })();
        match result {
            Ok((window, surface)) => {
                self.window = Some(window);
                self.surface = Some(surface);
            }
            Err(error) => {
                self.error = Some(error);
                event_loop.exit();
            }
        }
    }
    fn window_event(&mut self, event_loop: &ActiveEventLoop, _: WindowId, event: WindowEvent) {
        match event {
            WindowEvent::CloseRequested => {
                self.release();
                self.closed.store(true, Ordering::SeqCst);
                event_loop.exit();
            }
            WindowEvent::RedrawRequested => {
                if let Err(error) = self.draw() {
                    self.error = Some(error);
                    self.closed.store(true, Ordering::SeqCst);
                    event_loop.exit();
                }
            }
            WindowEvent::Resized(_) | WindowEvent::ScaleFactorChanged { .. } => {
                if let Some(window) = &self.window {
                    window.request_redraw();
                }
            }
            WindowEvent::Focused(focused) => {
                self.focused = focused;
                if !focused {
                    self.release();
                    self.composing = false;
                }
            }
            WindowEvent::CursorMoved { position, .. } if self.focused => {
                self.cursor = Some((position.x, position.y));
                if let Some(event) = self.remote_pointer() {
                    *self.pointer.lock().expect("pointer poisoned") = Some(event);
                }
            }
            WindowEvent::MouseInput { state, button, .. } if self.focused => {
                let Some(button) = mouse_button(button) else {
                    return;
                };
                let down = state == ElementState::Pressed;
                if down {
                    let Some(movement) = self.remote_pointer() else {
                        return;
                    };
                    *self.pointer.lock().expect("pointer poisoned") = Some(movement);
                    if !self.buttons.contains(&button) {
                        self.buttons.push(button);
                    }
                } else {
                    self.buttons.retain(|pressed| *pressed != button);
                }
                self.send(InputEvent::MouseButton { button, down });
            }
            WindowEvent::MouseWheel { delta, .. }
                if self.focused && self.remote_pointer().is_some() =>
            {
                let (dx, dy, unit) = match delta {
                    MouseScrollDelta::LineDelta(x, y) => {
                        (f64::from(x), -f64::from(y), WheelUnit::Line)
                    }
                    MouseScrollDelta::PixelDelta(position) => {
                        (position.x, -position.y, WheelUnit::Pixel)
                    }
                };
                self.send(InputEvent::Wheel { dx, dy, unit });
            }
            WindowEvent::KeyboardInput {
                event,
                is_synthetic: false,
                ..
            } if self.focused => {
                let PhysicalKey::Code(code) = event.physical_key else {
                    return;
                };
                let code = physical_code(code);
                if !kd_sdk::is_physical_key_supported(&code) {
                    return;
                }
                let down = event.state == ElementState::Pressed;
                if down && self.composing {
                    return;
                }
                if down {
                    self.keys.insert(code.clone());
                } else if !self.keys.remove(&code) {
                    return;
                }
                self.send(InputEvent::Key { code, down });
            }
            WindowEvent::Ime(Ime::Preedit(text, _)) => {
                self.composing = !text.is_empty();
                if self.composing {
                    self.release();
                }
            }
            WindowEvent::Ime(Ime::Commit(text)) => {
                self.composing = false;
                self.send(InputEvent::Text(text));
            }
            WindowEvent::Ime(Ime::Disabled) => self.composing = false,
            _ => {}
        }
    }
    fn about_to_wait(&mut self, event_loop: &ActiveEventLoop) {
        if self.closed.load(Ordering::SeqCst) {
            event_loop.exit();
            return;
        }
        if let Some(window) = &self.window {
            let state = self.shared.lock().expect("view state poisoned");
            window.set_title(&state.title);
            if state.generation != self.generation {
                window.request_redraw();
            }
        }
        event_loop.set_control_flow(ControlFlow::WaitUntil(
            Instant::now() + Duration::from_millis(16),
        ));
    }
}

fn mouse_button(button: MouseButton) -> Option<MouseButtonKind> {
    Some(match button {
        MouseButton::Left => MouseButtonKind::Left,
        MouseButton::Right => MouseButtonKind::Right,
        MouseButton::Middle => MouseButtonKind::Middle,
        MouseButton::Back => MouseButtonKind::Back,
        MouseButton::Forward => MouseButtonKind::Forward,
        MouseButton::Other(_) => return None,
    })
}

fn physical_code(key: KeyCode) -> String {
    match key {
        KeyCode::SuperLeft => "MetaLeft".into(),
        KeyCode::SuperRight => "MetaRight".into(),
        _ => format!("{key:?}"),
    }
}

#[derive(Debug, PartialEq, Eq)]
struct Viewport {
    x: u32,
    y: u32,
    width: u32,
    height: u32,
}
impl Viewport {
    fn fit(
        window_width: u32,
        window_height: u32,
        remote_width: u32,
        remote_height: u32,
    ) -> Option<Self> {
        if window_width == 0 || window_height == 0 || remote_width == 0 || remote_height == 0 {
            return None;
        }
        let scale = (f64::from(window_width) / f64::from(remote_width))
            .min(f64::from(window_height) / f64::from(remote_height));
        let width = (f64::from(remote_width) * scale)
            .round()
            .max(1.0)
            .min(f64::from(window_width)) as u32;
        let height = (f64::from(remote_height) * scale)
            .round()
            .max(1.0)
            .min(f64::from(window_height)) as u32;
        Some(Self {
            x: (window_width - width) / 2,
            y: (window_height - height) / 2,
            width,
            height,
        })
    }
    fn position(
        &self,
        x: f64,
        y: f64,
        remote_width: u32,
        remote_height: u32,
    ) -> Option<(i32, i32)> {
        let x = x - f64::from(self.x);
        let y = y - f64::from(self.y);
        if x < 0.0 || y < 0.0 || x >= f64::from(self.width) || y >= f64::from(self.height) {
            return None;
        }
        Some((
            (x * f64::from(remote_width) / f64::from(self.width)) as i32,
            (y * f64::from(remote_height) / f64::from(self.height)) as i32,
        ))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn letterboxing_preserves_coordinates_and_rejects_black_bars() {
        let viewport = Viewport::fit(1000, 1000, 1920, 1080).unwrap();
        assert_eq!(
            viewport,
            Viewport {
                x: 0,
                y: 218,
                width: 1000,
                height: 563
            }
        );
        assert_eq!(
            viewport.position(500.0, 499.5, 1920, 1080),
            Some((960, 540))
        );
        assert_eq!(viewport.position(500.0, 200.0, 1920, 1080), None);
        assert_eq!(viewport.position(1000.0, 500.0, 1920, 1080), None);
        assert!(Viewport::fit(0, 1000, 1920, 1080).is_none());
        assert_eq!(physical_code(KeyCode::SuperLeft), "MetaLeft");
        assert_eq!(physical_code(KeyCode::KeyA), "KeyA");
    }
}
