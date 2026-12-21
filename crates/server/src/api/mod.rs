//! The HTTP API.

mod admin;
mod art;
mod auth;
mod catalog;
mod changed;
mod collections;
mod contact;
mod devices;
mod error;
mod fetch;
mod groups;
mod imports;
mod library;
mod limits;
mod links;
mod listen;
mod listening;
mod me;
mod metadata;
mod metadata_sources;
mod pins;
mod plays;
mod radio;
mod recommend;
mod refresh;
mod share;
mod share_party;
mod sources;
mod upgrade;

use axum::http::{Extensions, HeaderMap, StatusCode, Version, header};
use axum::routing::{delete, get, patch, post, put};
use axum::{Json, Router, middleware};
use serde::Serialize;
use tower_http::compression::predicate::{Predicate, SizeAbove};
use tower_http::compression::{CompressionLayer, CompressionLevel};

use crate::AppState;
use error::ApiError;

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
        .route(
            "/users/{id}",
            patch(auth::change_user).delete(auth::delete_user),
        )
        .route("/users/{id}/password", post(auth::reset_password))
        .route("/users/{id}/username", put(auth::rename_user))
        .route("/devices", get(devices::list))
        .route("/devices/this", put(devices::rename))
        .route("/devices/connect", get(devices::connect))
        .route("/devices/{id}", delete(devices::remove))
        .route("/admin/status", get(admin::status))
        .route("/admin/tools", get(admin::tools))
        .route("/admin/storage", get(admin::storage))
        .route("/admin/failures", get(admin::failures))
        .route("/admin/contact", get(contact::show).put(contact::update))
        .route("/admin/limits", get(limits::show).put(limits::update))
        .route(
            "/admin/public-address",
            get(share::show_address).put(share::update_address),
        )
        .route("/admin/sources", get(sources::list))
        .route("/admin/sources/order", put(sources::reorder))
        .route("/admin/sources/{key}", put(sources::update))
        .route("/admin/sources/{key}/check", post(sources::check))
        .route("/admin/metadata", get(metadata_sources::list))
        .route("/admin/metadata/{key}", put(metadata_sources::update))
        .route("/admin/metadata/{key}/check", post(metadata_sources::check))
        .route("/art/release-groups/{id}", get(art::release_group))
        .route("/art/remote", get(art::remote))
        .route("/art/artists/{id}", get(art::artist))
        .route("/catalog/albums/{id}/art", get(art::album))
        .route("/metadata/artists", get(metadata::search_artists))
        .route("/metadata/albums", get(metadata::search_albums))
        .route("/metadata/albums/{id}", get(metadata::album))
        .route("/metadata/artists/{id}", get(metadata::artist))
        .route("/metadata/tracks", get(metadata::search_tracks))
        .route("/metadata/playlists", get(metadata::search_playlists))
        .route("/catalog/artists", get(catalog::list_artists))
        .route("/catalog/artists/{id}", get(catalog::get_artist))
        .route(
            "/catalog/artists/{id}/youtube-music",
            get(metadata::artist_on_youtube_music),
        )
        .route(
            "/catalog/albums",
            get(catalog::list_albums).post(catalog::import_album),
        )
        .route("/catalog/albums/{id}", get(catalog::get_album))
        .route("/catalog/albums/{id}/refresh", post(refresh::refresh_album))
        .route(
            "/catalog/albums/{id}/fetch",
            get(fetch::album_status).post(fetch::request_album),
        )
        .route(
            "/catalog/albums/{id}/upgrade",
            get(upgrade::album).post(upgrade::request_album),
        )
        .route("/catalog/tracks", post(catalog::import_track))
        .route(
            "/catalog/tracks/{id}/upgrade",
            get(upgrade::track).post(upgrade::request_track),
        )
        .route("/catalog/tracks/{id}/upgrade/choose", post(upgrade::choose))
        .route("/catalog/tracks/{id}/upgrade/stop", post(upgrade::stop))
        .route("/upgrades", get(upgrade::mine))
        .route("/catalog/tracks/{id}", get(catalog::get_track))
        .route("/catalog/tracks/{id}/lyrics", get(catalog::lyrics))
        .route("/catalog/tracks/{id}/heard", get(listening::track_heard))
        .route("/catalog/albums/{id}/heard", get(listening::album_heard))
        .route("/catalog/artists/{id}/heard", get(listening::artist_heard))
        .route("/catalog/tracks/{id}/levels", get(library::track_levels))
        .route("/catalog/tracks/{id}/stream", get(library::stream_track))
        .route(
            "/library/scan",
            get(library::scan_status).post(library::start_scan),
        )
        .route("/library/loudness", get(library::loudness_status))
        .route("/recommendations", get(recommend::recommendations))
        .route("/radio", post(radio::radio))
        .route("/links/preview", post(links::preview))
        .route("/links", post(links::add))
        .route("/links/playlist", post(links::add_playlist))
        .route("/capabilities", get(listen::capabilities))
        .route("/listen", post(listen::listen))
        .route("/listen/link", post(listen::listen_link))
        .route("/listen/link/stream", get(listen::stream_link))
        .route("/listen/{recording}/stream", get(listen::stream))
        .route("/listen/{recording}/ready", get(listen::ready))
        .route("/listen/{recording}/next", get(listen::next))
        .route("/plays", post(plays::record))
        .route("/plays/recent", get(plays::recent))
        .route("/favorites", get(collections::favorites))
        .route(
            "/favorites/{track_id}",
            put(collections::add_favorite).delete(collections::remove_favorite),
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
        .route("/me/albums", get(me::albums))
        .route(
            "/me/albums/{id}",
            put(me::add_album).delete(me::remove_album),
        )
        .route("/me/songs", get(me::songs))
        .route("/me/songs/page", get(me::song_page))
        .route("/me/artists", get(me::artists).post(me::follow_musicbrainz))
        .route("/me/artists/{id}", put(me::follow).delete(me::unfollow))
        .route("/me/pins", get(pins::list).put(pins::replace))
        .route("/me/listening", get(listening::listening))
        .route("/me/listening/days/{day}", get(listening::days))
        .route("/me/years", get(listening::years))
        .route("/me/years/{year}", get(listening::year))
        .route("/me/years/{year}/seen", put(listening::seen))
        .route("/me/years/{year}/playlist", post(listening::playlist))
        .route("/me/imports", get(imports::list).post(imports::create))
        .route("/me/imports/{id}", delete(imports::remove))
        .route("/me/imports/{id}/plays", post(imports::plays))
        .route("/me/imports/{id}/lists", post(imports::lists))
        .route("/me/imports/{id}/finish", post(imports::finish))
        .route("/me/imports/{id}/missing", get(imports::missing))
        .route("/accounts", get(collections::people))
        .route("/playlists/{id}/copy", post(collections::copy_playlist))
        .route(
            "/playlists/{id}/fetch",
            get(fetch::playlist_status).post(fetch::request_playlist),
        )
        .route("/playlists/{id}/shares", get(collections::shares))
        .route(
            "/playlists/{id}/shares/{account_id}",
            put(collections::share).delete(collections::unshare),
        )
        .route("/collections", get(groups::list).post(groups::create))
        .route(
            "/collections/{id}",
            get(groups::get)
                .patch(groups::change)
                .delete(groups::delete),
        )
        .route("/collections/{id}/items", post(groups::add))
        .route("/collections/{id}/items/{item_id}", delete(groups::remove))
        .route(
            "/collections/{id}/items/{item_id}/move",
            post(groups::move_item),
        )
        .route("/collections/{id}/shares", get(groups::shares))
        .route(
            "/collections/{id}/shares/{account_id}",
            put(groups::share).delete(groups::unshare),
        )
        .route("/share-links", get(share::list).post(share::create))
        .route(
            "/share-links/{id}",
            patch(share::change).delete(share::revoke),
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
        // Share links, for anyone who has one.
        .merge(share::public_routes())
        .fallback(not_found)
        .layer(compress_text())
        .with_state(state)
}

/// Compresses answers in JSON, for clients that accept it: a large library
/// is many megabytes of it, but a fraction of that compressed. A song's
/// levels too, which come to two thirds. Audio and pictures are compressed
/// already, and a stream must keep its byte ranges.
fn compress_text() -> CompressionLayer<impl Predicate> {
    let json = |_: StatusCode, _: Version, headers: &HeaderMap, _: &Extensions| {
        headers
            .get(header::CONTENT_TYPE)
            .and_then(|value| value.to_str().ok())
            .is_some_and(|value| {
                value.starts_with("application/json") || value == library::LEVELS_CONTENT_TYPE
            })
    };
    CompressionLayer::new()
        // Little is gained on less, and a large answer is better sent sooner
        // than smaller.
        .quality(CompressionLevel::Fastest)
        .compress_when(SizeAbove::new(1024).and(json))
}

/// The answer to an address the API does not have, in the same form as any
/// other error.
pub async fn not_found() -> impl axum::response::IntoResponse {
    ApiError::NotFound("address")
}
