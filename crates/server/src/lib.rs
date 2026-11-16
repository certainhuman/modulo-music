//! The Modulo server: catalog, metadata search and (later) providers, sync
//! and streaming.

pub mod api;
pub mod auth;
pub mod catalog;
pub mod collections;
pub mod config;
pub mod db;
pub mod fetch;
pub mod local;
pub mod musicbrainz;
pub mod storage;

use std::sync::Arc;

use sqlx::SqlitePool;

use fetch::Fetcher;
use local::LocalLibrary;
use musicbrainz::MusicBrainz;
use storage::AudioStore;

/// Shared by every request handler.
#[derive(Clone)]
pub struct AppState {
    pub db: SqlitePool,
    pub musicbrainz: Arc<MusicBrainz>,
    /// The music folder, when one is configured.
    pub local: Option<Arc<LocalLibrary>>,
    /// The server's own folder of fetched audio.
    pub audio: Arc<AudioStore>,
    /// Fetches audio for tracks without any, when a source is configured.
    pub fetcher: Option<Arc<Fetcher>>,
}
