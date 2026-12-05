//! In-memory transports and capture and codec doubles for development tests.

pub mod link_conformance;
mod memory;
pub mod pattern;
pub mod proxy;
pub mod terminal;

pub use memory::{MemoryOptions, memory_link_pair};
