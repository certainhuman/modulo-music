//! Each person's own favorites and playlists, and playlists shared with
//! them.
//!
//! Every handler acts for whoever is signed in. A playlist that belongs to
//! someone else and is not shared with them answers exactly as one that
//! does not exist.

use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::{Extension, Json};
use serde::Deserialize;
use uuid::Uuid;

use super::Items;
use super::changed;
use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::catalog::store;
use crate::collections::{
    self, Added, ListedTrack, NameError, Person, Playlist, PlaylistDetail, PlaylistError, Share,
};
use crate::devices::Change;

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

impl From<PlaylistError> for ApiError {
    fn from(error: PlaylistError) -> Self {
        match error {
            PlaylistError::NotFound => NO_PLAYLIST,
            PlaylistError::NotAllowed(why) => Self::NotAllowed(why),
            PlaylistError::NoSuchAccount => Self::NotFound("account"),
            PlaylistError::Name(error) => error.into(),
        }
    }
}

pub async fn favorites(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
) -> Result<Json<Items<ListedTrack>>, ApiError> {
    let items = collections::favorites(&state.db, session.user.id).await?;
    Ok(Json(Items { items }))
}

/// Makes a track a favorite. Doing so twice is the same as doing so once.
pub async fn add_favorite(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(track_id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    if !collections::add_favorite(&state.db, session.user.id, track_id).await? {
        return Err(ApiError::NotFound("track"));
    }
    changed::own(&state, &session, Change::Favorites);
    // A song heard on radio has no copy of its own: one is wanted now.
    if state.streams.can_stream()
        && let Some(fetcher) = state.streams.fetcher()
        && store::best_rendition(&state.db, track_id).await?.is_none()
    {
        fetcher
            .request_track(track_id, Some(session.user.id), None)
            .await?;
    }
    Ok(StatusCode::NO_CONTENT)
}

/// Makes a track no longer a favorite, whether or not it was one.
pub async fn remove_favorite(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(track_id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    collections::remove_favorite(&state.db, session.user.id, track_id).await?;
    changed::own(&state, &session, Change::Favorites);
    state.housekeeping.soon();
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
    changed::own(&state, &session, Change::Playlist(playlist.id));
    Ok(Json(playlist))
}

pub async fn playlist(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
) -> Result<Json<PlaylistDetail>, ApiError> {
    let mut detail = collections::playlist(&state.db, session.user.id, id)
        .await?
        .ok_or(NO_PLAYLIST)?;
    detail.playlist = collections::with_covers(&state.db, detail.playlist).await?;
    Ok(Json(detail))
}

pub async fn rename_playlist(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
    Json(request): Json<Named>,
) -> Result<Json<Playlist>, ApiError> {
    let playlist =
        collections::rename_playlist(&state.db, session.user.id, id, &request.name).await?;
    changed::playlist(&state, &session, id, Vec::new()).await;
    Ok(Json(collections::with_covers(&state.db, playlist).await?))
}

pub async fn delete_playlist(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    // Those who could see it, asked while it is there.
    let audience = changed::playlist_audience(&state, &session, id).await;
    collections::delete_playlist(&state.db, session.user.id, id).await?;
    state
        .devices
        .changed(audience, Some(session.id), Change::Playlist(id));
    state.housekeeping.soon();
    Ok(StatusCode::NO_CONTENT)
}

/// Everyone else on the server, to share playlists with.
pub async fn people(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
) -> Result<Json<Items<Person>>, ApiError> {
    let items = collections::others(&state.db, session.user.id).await?;
    Ok(Json(Items { items }))
}

/// Whom one of your playlists is shared with.
pub async fn shares(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
) -> Result<Json<Items<Share>>, ApiError> {
    let items = collections::shares(&state.db, session.user.id, id).await?;
    Ok(Json(Items { items }))
}

#[derive(Debug, Deserialize)]
pub struct HowShared {
    #[serde(default)]
    can_edit: bool,
}

pub async fn share(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path((id, with)): Path<(Uuid, Uuid)>,
    Json(request): Json<HowShared>,
) -> Result<StatusCode, ApiError> {
    collections::share(&state.db, session.user.id, id, with, request.can_edit).await?;
    changed::playlist(&state, &session, id, vec![with]).await;
    Ok(StatusCode::NO_CONTENT)
}

/// Stops sharing a playlist with someone; for someone it is shared with,
/// stops seeing it.
pub async fn unshare(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path((id, with)): Path<(Uuid, Uuid)>,
) -> Result<StatusCode, ApiError> {
    collections::unshare(&state.db, session.user.id, id, with).await?;
    changed::playlist(&state, &session, id, vec![with]).await;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Debug, Deserialize)]
pub struct CopyAs {
    name: Option<String>,
}

/// Makes your own copy of a playlist you can see.
pub async fn copy_playlist(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
    Json(request): Json<CopyAs>,
) -> Result<Json<Playlist>, ApiError> {
    let copy =
        collections::copy_playlist(&state.db, session.user.id, id, request.name.as_deref()).await?;
    changed::own(&state, &session, Change::Playlist(copy.id));
    Ok(Json(collections::with_covers(&state.db, copy).await?))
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
        Added::Yes(playlist) => {
            changed::playlist(&state, &session, id, Vec::new()).await;
            Ok(Json(collections::with_covers(&state.db, playlist).await?))
        }
        Added::NoSuchPlaylist => Err(NO_PLAYLIST),
        Added::NoSuchTrack => Err(ApiError::NotFound("track")),
        Added::NotAllowed => Err(PlaylistError::NotAllowed(
            "this playlist is shared with you to listen to, not to change",
        )
        .into()),
    }
}

pub async fn remove_from_playlist(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path((id, entry_id)): Path<(Uuid, Uuid)>,
) -> Result<StatusCode, ApiError> {
    if collections::remove_from_playlist(&state.db, session.user.id, id, entry_id).await? {
        changed::playlist(&state, &session, id, Vec::new()).await;
        state.housekeeping.soon();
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
        changed::playlist(&state, &session, id, Vec::new()).await;
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(ApiError::NotFound("playlist entry"))
    }
}
