//! Windows service, token, pipe and interactive-user adapters.

mod agent;
pub mod broker;
pub(crate) mod capture;
mod consent;
pub mod control;
pub mod elevation;
pub(crate) mod exec;
pub mod install;
mod install_state;
mod kvm;
pub mod pipe;
pub mod process;
pub mod registry;
pub mod service;
mod sessions;
pub mod test_host;
pub mod tray;
pub(crate) mod updates;
pub mod upgrade;
pub mod user;

pub fn wide(value: &str) -> Vec<u16> {
    value.encode_utf16().chain(Some(0)).collect()
}
