//! The HTTP API.

mod catalog;
mod error;
mod library;
mod metadata;

use axum::routing::{get, post};
use axum::{Json, Router};
use serde::Serialize;

use crate::AppState;

/// Every list response is wrapped in an object, so paging details can be
/// added later without breaking clients.
#[derive(Debug, Serialize)]
pub struct Items<T> {
    pub items: Vec<T>,
}

#[derive(Serialize)]
struct Health {
    status: &'static str,
    server_version: &'static str,
    core_version: &'static str,
}

async fn health() -> Json<Health> {
    Json(Health {
        status: "ok",
        server_version: env!("CARGO_PKG_VERSION"),
        core_version: modulo_core::version(),
    })
}

pub fn router(state: AppState) -> Router {
    let v1 = Router::new()
        .route("/metadata/artists", get(metadata::search_artists))
        .route("/metadata/albums", get(metadata::search_albums))
        .route("/metadata/tracks", get(metadata::search_tracks))
        .route("/catalog/artists", get(catalog::list_artists))
        .route("/catalog/artists/{id}", get(catalog::get_artist))
        .route(
            "/catalog/albums",
            get(catalog::list_albums).post(catalog::import_album),
        )
        .route("/catalog/albums/{id}", get(catalog::get_album))
        .route("/catalog/tracks", post(catalog::import_track))
        .route("/catalog/tracks/{id}", get(catalog::get_track))
        .route("/catalog/tracks/{id}/stream", get(library::stream_track))
        .route(
            "/library/scan",
            get(library::scan_status).post(library::start_scan),
        );

    Router::new()
        .route("/health", get(health))
        .nest("/api/v1", v1)
        .with_state(state)
}
