//! Session state machines and feature-channel dispatch.

#![doc = include_str!("../README.md")]
#![forbid(unsafe_code)]

pub mod core;
mod error;
#[cfg(feature = "runtime")]
pub mod runtime;

pub use error::{Error, Result};
pub use kd_crypto::SessionRole as Role;
#[cfg(feature = "runtime")]
pub use runtime::{HostSession, SecureSession, ViewerSession};

#[cfg(all(test, feature = "screen", feature = "input", not(target_os = "ios")))]
extern crate self as kd_session;
#[cfg(all(test, feature = "screen", feature = "input", not(target_os = "ios")))]
#[path = "../tests/support/mod.rs"]
mod test_support;
