//! Asking the server to fetch audio for tracks that have none, and seeing
//! how that is going.

use axum::extract::{Path, State};
use axum::{Extension, Json};
use serde::Serialize;
use uuid::Uuid;

use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::catalog::store;
use crate::collections;
use crate::fetch::jobs::{self, TrackFetch};

/// How fetching stands for one album, or one playlist.
#[derive(Debug, Serialize)]
pub struct AlbumFetch {
    /// Whether the server has anywhere to fetch audio from. When it has not,
    /// asking it to is refused.
    available: bool,
    /// The album's tracks that are waiting for audio, having it fetched, or
    /// were last tried without success, in album order. Tracks that have
    /// audio, and tracks nobody has asked for, are not listed.
    tracks: Vec<TrackFetch>,
}

async fn status(state: &AppState, album_id: Uuid) -> Result<Json<AlbumFetch>, ApiError> {
    Ok(Json(AlbumFetch {
        available: can_fill(state),
        tracks: jobs::album_status(&state.db, album_id).await?,
    }))
}

fn can_fill(state: &AppState) -> bool {
    state
        .fetcher
        .as_ref()
        .is_some_and(|fetcher| fetcher.can_fill())
}

async fn require_album(state: &AppState, album_id: Uuid) -> Result<(), ApiError> {
    if store::album_exists(&state.db, album_id).await? {
        Ok(())
    } else {
        Err(ApiError::NotFound("album"))
    }
}

pub async fn album_status(
    State(state): State<AppState>,
    Path(album_id): Path<Uuid>,
) -> Result<Json<AlbumFetch>, ApiError> {
    require_album(&state, album_id).await?;
    status(&state, album_id).await
}

/// Queues a fetch for every track of the album that has no audio. Tracks
/// already waiting are left as they are, so asking twice does no harm.
pub async fn request_album(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(album_id): Path<Uuid>,
) -> Result<Json<AlbumFetch>, ApiError> {
    let fetcher = state
        .fetcher
        .as_ref()
        .filter(|fetcher| fetcher.can_fill())
        .ok_or(ApiError::FetchDisabled)?;
    require_album(&state, album_id).await?;
    fetcher
        .request_album(album_id, Some(session.user.id))
        .await?;
    status(&state, album_id).await
}

async fn playlist_fetch(state: &AppState, playlist_id: Uuid) -> Result<Json<AlbumFetch>, ApiError> {
    Ok(Json(AlbumFetch {
        available: can_fill(state),
        tracks: jobs::playlist_status(&state.db, playlist_id).await?,
    }))
}

/// For a playlist the person may see: their own, or one shared with them.
async fn require_playlist(
    state: &AppState,
    session: &CurrentSession,
    playlist_id: Uuid,
) -> Result<(), ApiError> {
    if collections::can_see(&state.db, session.user.id, playlist_id).await? {
        Ok(())
    } else {
        Err(ApiError::NotFound("playlist"))
    }
}

pub async fn playlist_status(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(playlist_id): Path<Uuid>,
) -> Result<Json<AlbumFetch>, ApiError> {
    require_playlist(&state, &session, playlist_id).await?;
    playlist_fetch(&state, playlist_id).await
}

/// Queues a fetch for every track of the playlist that has no audio, as
/// [`request_album`] does for an album's.
pub async fn request_playlist(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(playlist_id): Path<Uuid>,
) -> Result<Json<AlbumFetch>, ApiError> {
    let fetcher = state
        .fetcher
        .as_ref()
        .filter(|fetcher| fetcher.can_fill())
        .ok_or(ApiError::FetchDisabled)?;
    require_playlist(&state, &session, playlist_id).await?;
    fetcher
        .request_playlist(playlist_id, Some(session.user.id))
        .await?;
    playlist_fetch(&state, playlist_id).await
}
