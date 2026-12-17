//! Physical key mappings and desktop input injection.
//!
//! Disable default features to use only the dependency-free mapping tables,
//! including on WebAssembly. Native injection supports macOS, Windows, Linux X11
//! and an application-owned Android accessibility service.

#[cfg(all(feature = "native", any(target_os = "android", test)))]
pub mod android;
#[cfg(feature = "native")]
pub mod capture;
pub mod mapping;

pub use mapping::HidUsage;

#[cfg(feature = "native")]
mod native;
#[cfg(feature = "native")]
pub use native::*;

#[cfg(feature = "native")]
mod pen;
#[cfg(all(feature = "native", windows))]
pub use pen::WindowsPen;
#[cfg(feature = "native")]
pub use pen::{PenPhase, PenSample, native_pen_available};

#[cfg(all(feature = "native", target_os = "linux"))]
mod linux;
#[cfg(all(feature = "uinput", target_os = "linux"))]
mod uinput;
#[cfg(all(feature = "uinput", target_os = "linux"))]
pub use uinput::UinputInjector;
#[cfg(all(feature = "native", target_os = "linux"))]
mod wayland;
#[cfg(all(feature = "native", target_os = "linux"))]
pub use wayland::PortalInjector;
#[cfg(all(feature = "native", target_os = "macos"))]
mod macos;
#[cfg(all(feature = "native", target_os = "macos"))]
pub use macos::input_source as macos_input_source;
#[cfg(all(feature = "native", target_os = "windows"))]
mod windows;

#[cfg(all(feature = "native", target_os = "windows"))]
pub use windows::{InputBlock, InputDesktopGuard, block_local_input, switch_to_input_desktop};
