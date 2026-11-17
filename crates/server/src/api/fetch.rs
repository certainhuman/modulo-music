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
use crate::fetch::jobs::{self, TrackFetch};

/// How fetching stands for one album.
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
        available: state
            .fetcher
            .as_ref()
            .is_some_and(|fetcher| fetcher.can_fill()),
        tracks: jobs::album_status(&state.db, album_id).await?,
    }))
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
