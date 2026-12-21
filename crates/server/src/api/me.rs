//! The signed-in person's own library: the albums they have saved, their
//! songs, and the artists in it or that they follow.

use axum::extract::{Path, Query, State};
use axum::http::StatusCode;
use axum::{Extension, Json};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::Items;
use super::changed;
use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::devices::Change;
use crate::library::{
    self, FollowError, LibraryArtist, SavedAlbum, SavedSong, SongOrder, SongPage, SongQuery,
};

pub async fn albums(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
) -> Result<Json<Items<SavedAlbum>>, ApiError> {
    let items = library::albums(&state.db, session.user.id).await?;
    Ok(Json(Items { items }))
}

/// Adds a catalog album to the library. Doing so twice is the same as once.
pub async fn add_album(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(album): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    if library::add_album(&state.db, session.user.id, album).await? {
        changed::own(&state, &session, Change::Library);
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(ApiError::NotFound("album"))
    }
}

/// Takes an album out of the library, whether or not it was there. The
/// catalog keeps it while anything else holds it: another library, a song
/// of it played, made a favorite or in a playlist (see
/// docs/persistence.md).
pub async fn remove_album(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(album): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    library::remove_album(&state.db, session.user.id, album).await?;
    changed::own(&state, &session, Change::Library);
    state.housekeeping.soon();
    Ok(StatusCode::NO_CONTENT)
}

/// Every song in the library, as a whole: what the app keeps to list them
/// without the server.
#[derive(Debug, Serialize)]
pub struct Songs {
    items: Vec<SavedSong>,
    /// As a [`SongPage`] of the same library has it, so the app knows when
    /// what it keeps is out of date.
    version: String,
}

pub async fn songs(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
) -> Result<Json<Songs>, ApiError> {
    let items = library::songs(&state.db, session.user.id).await?;
    let version = library::songs_version(&items);
    Ok(Json(Songs { items, version }))
}

/// The most songs one page has.
const LONGEST_PAGE: usize = 500;

#[derive(Debug, Deserialize)]
pub struct SongPageQuery {
    /// Words to find in the songs' titles, artists and albums.
    #[serde(default)]
    q: String,
    #[serde(default)]
    order: SongOrder,
    #[serde(default)]
    offset: usize,
    limit: Option<usize>,
}

/// A page of the library's songs, found and ordered on the server, so that
/// a large library can be looked through without sending all of it.
pub async fn song_page(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Query(query): Query<SongPageQuery>,
) -> Result<Json<SongPage>, ApiError> {
    let query = SongQuery {
        words: query.q,
        order: query.order,
        offset: query.offset,
        limit: query.limit.unwrap_or(100).clamp(1, LONGEST_PAGE),
    };
    Ok(Json(
        library::song_page(&state.db, session.user.id, &query).await?,
    ))
}

pub async fn artists(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
) -> Result<Json<Items<LibraryArtist>>, ApiError> {
    let items = library::artists(&state.db, session.user.id).await?;
    Ok(Json(Items { items }))
}

/// Follows a catalog artist.
pub async fn follow(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(artist): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    if library::follow(&state.db, session.user.id, artist).await? {
        changed::own(&state, &session, Change::Library);
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(ApiError::NotFound("artist"))
    }
}

#[derive(Debug, Deserialize)]
pub struct FollowRequest {
    musicbrainz_id: Uuid,
}

#[derive(Debug, Serialize)]
pub struct Followed {
    /// The artist's ID in the catalog, which has them now if it did not.
    id: Uuid,
}

/// Follows an artist by their MusicBrainz ID, whether or not the catalog
/// has them yet.
pub async fn follow_musicbrainz(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Json(request): Json<FollowRequest>,
) -> Result<Json<Followed>, ApiError> {
    let id = library::follow_musicbrainz(
        &state.db,
        &state.musicbrainz,
        session.user.id,
        request.musicbrainz_id,
    )
    .await
    .map_err(|error| match error {
        FollowError::MusicBrainz(error) => ApiError::MusicBrainz(error),
        FollowError::Database(error) => ApiError::Database(error),
    })?;
    changed::own(&state, &session, Change::Library);
    Ok(Json(Followed { id }))
}

/// Stops following an artist, whether or not they were followed.
pub async fn unfollow(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(artist): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    library::unfollow(&state.db, session.user.id, artist).await?;
    changed::own(&state, &session, Change::Library);
    Ok(StatusCode::NO_CONTENT)
}
