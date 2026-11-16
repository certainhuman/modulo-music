//! The Modulo server: catalog, metadata search and (later) providers, sync
//! and streaming.

pub mod api;
pub mod catalog;
pub mod config;
pub mod db;
pub mod local;
pub mod musicbrainz;

use std::sync::Arc;

use sqlx::SqlitePool;

use local::LocalLibrary;
use musicbrainz::MusicBrainz;

/// Shared by every request handler.
#[derive(Clone)]
pub struct AppState {
    pub db: SqlitePool,
    pub musicbrainz: Arc<MusicBrainz>,
    /// The music folder, when one is configured.
    pub local: Option<Arc<LocalLibrary>>,
}
