//! Each person's own favourites and playlists.
//!
//! Every handler acts for whoever is signed in. There is no way to name
//! another account here, and a playlist that belongs to someone else
//! answers exactly as one that does not exist.

use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::{Extension, Json};
use serde::Deserialize;
use uuid::Uuid;

use super::Items;
use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::collections::{self, Added, ListedTrack, NameError, Playlist, PlaylistDetail};

impl From<NameError> for ApiError {
    fn from(error: NameError) -> Self {
        match error {
            NameError::Empty | NameError::TooLong => Self::BadRequest(error.to_string()),
            NameError::Taken => Self::Conflict {
                code: "playlist_exists",
                message: "you already have a playlist with that name",
            },
            NameError::Database(error) => error.into(),
        }
    }
}

const NO_PLAYLIST: ApiError = ApiError::NotFound("playlist");

pub async fn favourites(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
) -> Result<Json<Items<ListedTrack>>, ApiError> {
    let items = collections::favourites(&state.db, session.user.id).await?;
    Ok(Json(Items { items }))
}

/// Makes a track a favourite. Doing so twice is the same as doing so once.
pub async fn add_favourite(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(track_id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    if collections::add_favourite(&state.db, session.user.id, track_id).await? {
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(ApiError::NotFound("track"))
    }
}

/// Makes a track no longer a favourite, whether or not it was one.
pub async fn remove_favourite(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(track_id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    collections::remove_favourite(&state.db, session.user.id, track_id).await?;
    Ok(StatusCode::NO_CONTENT)
}

pub async fn playlists(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
) -> Result<Json<Items<Playlist>>, ApiError> {
    let items = collections::playlists(&state.db, session.user.id).await?;
    Ok(Json(Items { items }))
}

#[derive(Debug, Deserialize)]
pub struct Named {
    name: String,
}

pub async fn create_playlist(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Json(request): Json<Named>,
) -> Result<Json<Playlist>, ApiError> {
    let playlist = collections::create_playlist(&state.db, session.user.id, &request.name).await?;
    Ok(Json(playlist))
}

pub async fn playlist(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
) -> Result<Json<PlaylistDetail>, ApiError> {
    let playlist = collections::playlist(&state.db, session.user.id, id).await?;
    playlist.map(Json).ok_or(NO_PLAYLIST)
}

pub async fn rename_playlist(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
    Json(request): Json<Named>,
) -> Result<Json<Playlist>, ApiError> {
    let playlist =
        collections::rename_playlist(&state.db, session.user.id, id, &request.name).await?;
    playlist.map(Json).ok_or(NO_PLAYLIST)
}

pub async fn delete_playlist(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    if collections::delete_playlist(&state.db, session.user.id, id).await? {
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(NO_PLAYLIST)
    }
}

#[derive(Debug, Deserialize)]
pub struct TrackToAdd {
    track_id: Uuid,
}

/// Puts a track at the end of a playlist, and answers with the playlist as
/// it then stands.
pub async fn add_to_playlist(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
    Json(request): Json<TrackToAdd>,
) -> Result<Json<Playlist>, ApiError> {
    match collections::add_to_playlist(&state.db, session.user.id, id, request.track_id).await? {
        Added::Yes(playlist) => Ok(Json(playlist)),
        Added::NoSuchPlaylist => Err(NO_PLAYLIST),
        Added::NoSuchTrack => Err(ApiError::NotFound("track")),
    }
}

pub async fn remove_from_playlist(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path((id, entry_id)): Path<(Uuid, Uuid)>,
) -> Result<StatusCode, ApiError> {
    if collections::remove_from_playlist(&state.db, session.user.id, id, entry_id).await? {
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(ApiError::NotFound("playlist entry"))
    }
}

#[derive(Debug, Deserialize)]
pub struct MoveTo {
    /// Where in the playlist the entry should end up, counted from zero.
    position: usize,
}

pub async fn move_in_playlist(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path((id, entry_id)): Path<(Uuid, Uuid)>,
    Json(request): Json<MoveTo>,
) -> Result<StatusCode, ApiError> {
    let moved =
        collections::move_in_playlist(&state.db, session.user.id, id, entry_id, request.position)
            .await?;
    if moved {
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(ApiError::NotFound("playlist entry"))
    }
}
