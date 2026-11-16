//! File-level library engine shared by the Modulo app and server.
//!
//! Anything that touches audio files directly (tags, formats, and later
//! integrity checks and fingerprints) lives here so the app and the server
//! behave identically.

pub mod file;
pub mod tags;

/// Version of the core crate, reported by both the app and the server.
pub fn version() -> &'static str {
    env!("CARGO_PKG_VERSION")
}
