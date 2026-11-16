//! The HTTP API.

mod auth;
mod catalog;
mod collections;
mod error;
mod fetch;
mod library;
mod metadata;

use axum::routing::{delete, get, post, put};
use axum::{Json, Router, middleware};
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
    // What a client needs before it has a token: whether the server has been
    // set up, creating the first account, and signing in.
    let open = Router::new()
        .route("/setup", get(auth::setup_status).post(auth::set_up))
        .route("/auth/sign-in", post(auth::sign_in));

    // Everything else. The layer at the end applies to every route here, so
    // a route added to this list requires a signed-in user without further
    // ado.
    let signed_in = Router::new()
        .route("/auth/me", get(auth::me))
        .route("/auth/sign-out", post(auth::sign_out))
        .route("/auth/password", post(auth::change_password))
        .route("/users", get(auth::list_users).post(auth::create_user))
        .route("/users/{id}", delete(auth::delete_user))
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
        .route(
            "/catalog/albums/{id}/fetch",
            get(fetch::album_status).post(fetch::request_album),
        )
        .route("/catalog/tracks", post(catalog::import_track))
        .route("/catalog/tracks/{id}", get(catalog::get_track))
        .route("/catalog/tracks/{id}/stream", get(library::stream_track))
        .route(
            "/library/scan",
            get(library::scan_status).post(library::start_scan),
        )
        .route("/favourites", get(collections::favourites))
        .route(
            "/favourites/{track_id}",
            put(collections::add_favourite).delete(collections::remove_favourite),
        )
        .route(
            "/playlists",
            get(collections::playlists).post(collections::create_playlist),
        )
        .route(
            "/playlists/{id}",
            get(collections::playlist)
                .patch(collections::rename_playlist)
                .delete(collections::delete_playlist),
        )
        .route("/playlists/{id}/tracks", post(collections::add_to_playlist))
        .route(
            "/playlists/{id}/tracks/{entry_id}",
            delete(collections::remove_from_playlist),
        )
        .route(
            "/playlists/{id}/tracks/{entry_id}/move",
            post(collections::move_in_playlist),
        )
        .route_layer(middleware::from_fn_with_state(
            state.clone(),
            auth::require_sign_in,
        ));

    Router::new()
        .route("/health", get(health))
        .nest("/api/v1", open.merge(signed_in))
        .with_state(state)
}
