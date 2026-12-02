use super::{Monitor, Overlay, Update, scene::Scene};
use crate::Result;
use std::{
    collections::BTreeMap,
    sync::{Arc, Condvar, Mutex},
    time::{Duration, Instant},
};
use tiny_skia::Pixmap;

#[cfg(target_os = "macos")]
mod macos;
#[cfg(windows)]
mod windows;
#[cfg(target_os = "macos")]
use macos as platform;
#[cfg(windows)]
use windows as platform;

use super::render::Renderer;

pub(super) use platform::supported;

const FRAME_TIME: Duration = Duration::from_millis(16);

#[derive(Default)]
struct State {
    scene: Scene,
    dirty: bool,
    stopped: bool,
}

#[derive(Default)]
struct Shared {
    state: Mutex<State>,
    changed: Condvar,
}

struct NativeOverlay(Arc<Shared>);

impl Overlay for NativeOverlay {
    fn apply(&self, update: Update) -> Result<()> {
        let mut state = self.0.state.lock().expect("annotation scene poisoned");
        state.scene.apply(update, Instant::now());
        state.dirty = true;
        self.0.changed.notify_one();
        Ok(())
    }
}

impl Drop for NativeOverlay {
    fn drop(&mut self) {
        self.0
            .state
            .lock()
            .expect("annotation scene poisoned")
            .stopped = true;
        self.0.changed.notify_one();
    }
}

#[derive(Clone)]
struct Frame {
    monitor: Monitor,
    pixels: Arc<Pixmap>,
}

pub(super) fn open() -> Result<Arc<dyn Overlay>> {
    start(platform::Presenter::default)
}

#[cfg(windows)]
pub(super) fn open_with_window_events(report: windows::WindowReporter) -> Result<Arc<dyn Overlay>> {
    start(move || windows::Presenter::with_window_events(report))
}

fn start(
    presenter: impl FnOnce() -> platform::Presenter + Send + 'static,
) -> Result<Arc<dyn Overlay>> {
    if !supported() {
        return Err(crate::Error::Unsupported("desktop annotations"));
    }
    let shared = Arc::new(Shared::default());
    let scene = shared.clone();
    let _ = std::thread::Builder::new()
        .name("annotation-overlay".into())
        .spawn(move || run(&scene, presenter()))?;
    Ok(Arc::new(NativeOverlay(shared)))
}

fn run(shared: &Shared, mut presenter: platform::Presenter) {
    let mut renderer = Renderer::default();
    let mut frames = BTreeMap::<String, Frame>::new();
    let mut fading = false;
    let mut next_frame = Instant::now();
    loop {
        let mut state = shared.state.lock().expect("annotation scene poisoned");
        while !state.stopped && !state.dirty && !fading && frames.is_empty() {
            state = shared
                .changed
                .wait(state)
                .expect("annotation scene poisoned");
        }
        if state.stopped {
            break;
        }
        let now = Instant::now();
        if now < next_frame {
            let _ = shared
                .changed
                .wait_timeout(state, next_frame - now)
                .expect("annotation scene poisoned");
            continue;
        }
        next_frame = now + FRAME_TIME;
        let (ink, changed) = if state.dirty || fading {
            state.dirty = false;
            let (ink, more) = state.scene.snapshot(now);
            fading = more;
            (ink, true)
        } else {
            (Vec::new(), false)
        };
        drop(state);
        let mut frames_changed = false;
        if changed {
            let mut by_monitor = BTreeMap::<_, Vec<_>>::new();
            for stroke in &ink {
                by_monitor
                    .entry(stroke.monitor.id.as_str())
                    .or_default()
                    .push(stroke);
            }
            let before = frames.len();
            frames.retain(|id, _| by_monitor.contains_key(id.as_str()));
            renderer.retain(|id| by_monitor.contains_key(id));
            frames_changed = frames.len() != before;
            for (id, strokes) in by_monitor {
                let monitor = &strokes[0].monitor;
                if let Some(pixels) = renderer.draw(monitor, &strokes, now) {
                    frames.insert(
                        id.to_owned(),
                        Frame {
                            monitor: monitor.clone(),
                            pixels,
                        },
                    );
                    frames_changed = true;
                }
            }
        }
        #[cfg(windows)]
        let frames_changed = frames_changed || presenter.retry_due(now);
        if frames_changed {
            presenter.present(&frames);
        }
        presenter.poll();
    }
}
