//! Service platform adapters for the shared host runtime.

pub mod config;
pub mod control;
pub mod control_client;
pub mod control_protocol;
#[cfg(any(windows, test))]
mod desktop_rpc;
#[cfg(any(windows, test))]
mod diagnostics;
#[cfg(any(windows, test))]
pub mod display_lease;
pub mod helper;
#[cfg(any(windows, test))]
mod kvm_capture;
#[cfg(target_os = "linux")]
pub mod linux;
pub mod protocol;
pub mod proxy;
pub mod replay;
pub mod sas;
pub mod user_resources;
pub mod user_rpc;
#[cfg(windows)]
mod user_workspace;
#[cfg(windows)]
pub mod windows;

#[cfg(any(windows, test))]
mod native_text;
