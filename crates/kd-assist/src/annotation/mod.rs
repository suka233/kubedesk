//! Drawing surfaces for an interactive desktop.

use std::sync::Arc;

use serde::{Deserialize, Serialize};

#[cfg(any(windows, target_os = "macos"))]
mod native;
#[cfg(any(windows, target_os = "macos", test))]
mod render;
mod scene;
pub use scene::{Scene, VisibleStroke};

/// One native display's geometry in physical pixels and desktop points.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Monitor {
    pub id: String,
    pub width: u32,
    pub height: u32,
    pub x: i32,
    pub y: i32,
    pub logical_x: f64,
    pub logical_y: f64,
    pub scale: f64,
}

/// Fractions of a display measured from the top-left corner.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct Point {
    pub x: f32,
    pub y: f32,
}

/// Supported drawing gestures.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Tool {
    Pen,
    Highlighter,
    Arrow,
    Rectangle,
    Eraser,
}

/// Stroke appearance in physical display pixels and straight-alpha sRGB.
#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
pub struct Style {
    pub tool: Tool,
    pub rgba: u32,
    pub width_px: f32,
    pub fade_after_ms: u32,
}

/// Ordered updates for one desktop. Each owner has one in-progress gesture.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub enum Update {
    Start {
        owner: u64,
        monitor: Monitor,
        style: Style,
        point: Point,
    },
    Points {
        owner: u64,
        points: Vec<Point>,
    },
    End {
        owner: u64,
    },
    Remove {
        owner: u64,
    },
    Clear,
    Displays(Vec<Monitor>),
}

/// Applies updates to one interactive desktop, including when reached through a local helper.
pub trait Overlay: Send + Sync {
    fn apply(&self, update: Update) -> crate::Result<()>;
}

/// Whether the native window system supports the annotation overlay.
pub fn supported() -> bool {
    #[cfg(any(windows, target_os = "macos"))]
    {
        native::supported()
    }
    #[cfg(not(any(windows, target_os = "macos")))]
    false
}

/// Creates a shared renderer. It opens windows only when there is ink to show.
pub fn native_overlay() -> crate::Result<Arc<dyn Overlay>> {
    #[cfg(any(windows, target_os = "macos"))]
    {
        native::open()
    }
    #[cfg(not(any(windows, target_os = "macos")))]
    Err(crate::Error::Unsupported("desktop annotations"))
}

/// Lifecycle of a native Windows annotation window.
#[cfg(windows)]
#[derive(Debug, Serialize, Deserialize)]
pub enum WindowEvent {
    /// The window has published its first frame.
    Created { display: String, hwnd: usize },
    /// Windows could not create or present the overlay.
    Failed { display: String, error: String },
    /// A previously presented window was destroyed.
    Closed { display: String, hwnd: usize },
}

/// Creates a Windows renderer that reports window events to the caller.
/// The callback runs on the window thread and must return promptly.
#[cfg(windows)]
pub fn native_overlay_with_window_events(
    report: impl Fn(WindowEvent) + Send + Sync + 'static,
) -> crate::Result<Arc<dyn Overlay>> {
    native::open_with_window_events(Arc::new(report))
}
