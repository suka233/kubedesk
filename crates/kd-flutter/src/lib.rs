//! Flutter bindings and the native texture callback ABI.
#![allow(unexpected_cfgs)]

mod account;
#[cfg(target_os = "android")]
mod android;
mod annotation;
pub mod api;
mod app_view_input;
mod assistance;
mod camera;
mod collaboration;
mod control_switch;
mod display_controls;
mod features;
mod frb_generated;
mod game_input;
mod host_platform;
mod host_security;
mod kvm;
mod logging;
mod runtime;
mod service_host;
mod texture;
mod voice;
mod windows_sessions;
mod workspace;
