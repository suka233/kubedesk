mod cursor;
mod stream;

use std::sync::{Arc, Mutex, Weak};

use kd_portal::{Monitor, PortalSession};
use tokio::sync::watch;

use crate::{
    CaptureError, CaptureOptions, Capturer, CursorPublisher, CursorReader, CursorState,
    DisplayCaptureFactory, DisplayInfo, FrameReceiver, LogicalPoint, Point, Result, cursor_channel,
    frame_channel,
};

use self::stream::{Dimensions, Output, Worker};

/// Captures monitors granted by an existing ScreenCast or RemoteDesktop session.
pub struct PortalCapturer {
    desktop: Arc<Desktop>,
    worker: Option<Worker>,
}

impl PortalCapturer {
    /// Loads the PipeWire client library before requesting a Wayland capture session.
    pub fn check_available() -> Result<()> {
        crate::pipewire_support::ensure_loaded()
    }

    /// Negotiates the pixel dimensions of the shared streams before publishing their layout.
    pub fn new(session: PortalSession) -> Result<Self> {
        Self::check_available()?;
        let displays: Vec<_> = session
            .monitors()
            .iter()
            .cloned()
            .map(|monitor| {
                Arc::new(Display {
                    monitor,
                    pixels: Mutex::new((0, 0)),
                })
            })
            .collect();
        let probes = displays
            .iter()
            .map(|display| Worker::launch(session.clone(), display.clone(), None))
            .collect::<Result<Vec<_>>>()?;
        for (_, ready) in &probes {
            stream::wait_until_ready(ready)?;
        }
        let cursor = PortalCursor::shared(&session);
        Ok(Self {
            desktop: Arc::new(Desktop {
                session,
                displays,
                cursor,
            }),
            worker: None,
        })
    }

    /// Shares cursor updates produced by this capturer and its independent streams.
    pub fn cursor_source(&self) -> CursorReader {
        self.desktop.cursor.reader.clone()
    }
}

impl Capturer for PortalCapturer {
    fn displays(&self) -> Result<Vec<DisplayInfo>> {
        self.desktop.check_open()?;
        Ok(self.desktop.display_info())
    }

    fn independent_display_capturer(&self) -> Option<Box<dyn Capturer>> {
        Some(Box::new(Self {
            desktop: self.desktop.clone(),
            worker: None,
        }))
    }

    fn display_capture_factory(&self) -> Option<DisplayCaptureFactory> {
        let desktop = self.desktop.clone();
        Some(Box::new(move || {
            Box::new(Self {
                desktop,
                worker: None,
            })
        }))
    }

    fn display_inventory_factory(&self) -> Option<DisplayCaptureFactory> {
        self.display_capture_factory()
    }

    fn start(&mut self, display_id: &str, options: CaptureOptions) -> Result<FrameReceiver> {
        options.validate()?;
        self.desktop.check_open()?;
        let display = self
            .desktop
            .displays
            .iter()
            .find(|display| display.monitor.id == display_id)
            .ok_or_else(|| CaptureError::DisplayNotFound(display_id.to_owned()))?
            .clone();
        self.stop()?;
        let (sender, receiver) = frame_channel();
        let (worker, ready) = Worker::launch(
            self.desktop.session.clone(),
            display,
            Some(Output {
                desktop: self.desktop.clone(),
                options,
                sender,
            }),
        )?;
        stream::wait_until_ready(&ready)?;
        self.worker = Some(worker);
        Ok(receiver)
    }

    fn stop(&mut self) -> Result<()> {
        self.worker.take();
        Ok(())
    }
}

struct Display {
    monitor: Monitor,
    pixels: Mutex<Dimensions>,
}

struct Desktop {
    session: PortalSession,
    displays: Vec<Arc<Display>>,
    cursor: Arc<PortalCursor>,
}

impl Desktop {
    fn check_open(&self) -> Result<()> {
        if self.session.is_closed() {
            return Err(platform(kd_portal::PortalError::Closed));
        }
        Ok(())
    }

    fn display_info(&self) -> Vec<DisplayInfo> {
        let primary = self
            .displays
            .iter()
            .position(|display| display.monitor.position == Some((0, 0)))
            .unwrap_or(0);
        // Compositors may omit origins. Place those monitors after the rightmost known edge.
        let mut unplaced_x = self
            .displays
            .iter()
            .filter_map(|display| {
                let (x, _) = display.monitor.position?;
                let width = display
                    .monitor
                    .logical_size
                    .map_or_else(|| display.pixels.lock().unwrap().0, |size| size.0);
                Some(x.saturating_add(width as i32))
            })
            .max()
            .unwrap_or(0);
        self.displays
            .iter()
            .enumerate()
            .map(|(index, display)| {
                let pixels = *display.pixels.lock().unwrap();
                let position = display.monitor.position.unwrap_or_else(|| {
                    let x = unplaced_x;
                    unplaced_x =
                        x.saturating_add(display.monitor.logical_size.unwrap_or(pixels).0 as i32);
                    (x, 0)
                });
                display_info(&display.monitor, pixels, position, index, index == primary)
            })
            .collect()
    }

    fn hide_cursor(&self, display: &str) {
        self.cursor.updates.update(|state| {
            let mut state = state
                .filter(|state| state.visible && state.display_id.as_deref() == Some(display))?
                .clone();
            state.visible = false;
            Some(state)
        });
    }
}

fn display_info(
    monitor: &Monitor,
    pixels: Dimensions,
    position: (i32, i32),
    index: usize,
    is_primary: bool,
) -> DisplayInfo {
    let (width, height) = pixels;
    let scale_factor = f64::from(width) / f64::from(monitor.logical_size.unwrap_or(pixels).0);
    let (x, y) = (f64::from(position.0), f64::from(position.1));
    DisplayInfo {
        id: monitor.id.clone(),
        name: format!("Display {}", index + 1),
        width,
        height,
        scale_factor,
        position_pixels: Point {
            x: (x * scale_factor).round() as i32,
            y: (y * scale_factor).round() as i32,
        },
        position_points: LogicalPoint { x, y },
        is_primary,
        is_virtual: false,
    }
}

struct PortalCursor {
    closed: watch::Receiver<bool>,
    updates: CursorPublisher,
    reader: CursorReader,
}

impl PortalCursor {
    fn shared(session: &PortalSession) -> Arc<Self> {
        static CURSORS: Mutex<Vec<Weak<PortalCursor>>> = Mutex::new(Vec::new());
        let closed = session.closed();
        let mut cursors = CURSORS.lock().unwrap();
        cursors.retain(|cursor| cursor.strong_count() != 0);
        // The revocation channel is shared only by leases on the same authorized session.
        if let Some(cursor) = cursors
            .iter()
            .filter_map(Weak::upgrade)
            .find(|cursor| cursor.closed.same_channel(&closed))
        {
            return cursor;
        }
        let (updates, reader) = cursor_channel();
        updates.publish(CursorState::hidden());
        let cursor = Arc::new(Self {
            closed,
            updates,
            reader,
        });
        cursors.push(Arc::downgrade(&cursor));
        cursor
    }
}

fn platform(error: impl std::fmt::Display) -> CaptureError {
    CaptureError::Platform(format!("Wayland: {error}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn display_uses_pipewire_pixels_and_portal_logical_geometry() {
        let monitor = Monitor {
            id: "portal:external".into(),
            node_id: 18,
            position: Some((-1280, 120)),
            logical_size: Some((1280, 720)),
        };
        let display = display_info(&monitor, (1920, 1080), (-1280, 120), 1, false);
        assert_eq!(display.id, monitor.id);
        assert_eq!(display.name, "Display 2");
        assert_eq!((display.width, display.height), (1920, 1080));
        assert_eq!(display.scale_factor, 1.5);
        assert_eq!(
            display.position_points,
            LogicalPoint {
                x: -1280.0,
                y: 120.0
            }
        );
        assert_eq!(display.position_pixels, Point { x: -1920, y: 180 });
        assert!(!display.is_primary);
    }
}
