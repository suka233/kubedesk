mod cursor;
mod stream;

use std::sync::{Arc, Mutex};

use kd_portal::{Monitor, PortalSession};

use crate::{
    CaptureError, CaptureOptions, Capturer, CursorShape, CursorSource, CursorState,
    DisplayCaptureFactory, DisplayInfo, FrameReceiver, LogicalPoint, Point, Result, frame_channel,
};

use self::stream::{Dimensions, Output, Worker};

/// Captures monitors granted by an existing ScreenCast or RemoteDesktop session.
pub struct PortalCapturer {
    desktop: Arc<Desktop>,
    worker: Option<Worker>,
}

impl PortalCapturer {
    /// Negotiates the pixel dimensions of the shared streams before publishing their layout.
    pub fn new(session: PortalSession) -> Result<Self> {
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
        Ok(Self {
            desktop: Arc::new(Desktop {
                session,
                displays,
                cursor: Mutex::new(hidden_cursor()),
            }),
            worker: None,
        })
    }

    /// Shares cursor updates produced by this capturer and its independent streams.
    pub fn cursor_source(&self) -> Box<dyn CursorSource> {
        Box::new(PortalCursor(self.desktop.clone()))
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
    cursor: Mutex<CursorState>,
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
        let mut cursor = self.cursor.lock().unwrap();
        if cursor.display_id.as_deref() == Some(display) {
            cursor.visible = false;
        }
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

struct PortalCursor(Arc<Desktop>);

impl CursorSource for PortalCursor {
    fn poll(&mut self) -> Result<CursorState> {
        self.0.check_open()?;
        Ok(self.0.cursor.lock().unwrap().clone())
    }
}

fn hidden_cursor() -> CursorState {
    CursorState {
        shape: CursorShape::new(1, 1, Point::default(), bytes::Bytes::from_static(&[0; 4])),
        position_pixels: Point::default(),
        position_points: LogicalPoint::default(),
        display_id: None,
        visible: false,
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
