//! Browsing the catalog and importing into it from MusicBrainz.

use axum::extract::{Path, Query, State};
use axum::{Extension, Json};
use serde::Deserialize;
use uuid::Uuid;

use super::Items;
use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::catalog::{Album, AlbumDetail, Artist, ArtistDetail, Page, Track, import, store};
use crate::library;
use crate::lyrics::LyricsError;

const DEFAULT_PAGE_SIZE: u32 = 100;
const MAX_PAGE_SIZE: u32 = 500;

#[derive(Debug, Deserialize)]
pub struct PageParams {
    limit: Option<u32>,
    offset: Option<u32>,
}

impl From<PageParams> for Page {
    fn from(params: PageParams) -> Self {
        Self {
            limit: params
                .limit
                .unwrap_or(DEFAULT_PAGE_SIZE)
                .clamp(1, MAX_PAGE_SIZE),
            offset: params.offset.unwrap_or(0),
        }
    }
}

#[derive(Debug, Deserialize)]
pub struct ImportRequest {
    /// A release group for albums, a recording for tracks.
    musicbrainz_id: Uuid,
}

pub async fn list_artists(
    State(state): State<AppState>,
    Query(page): Query<PageParams>,
) -> Result<Json<Items<Artist>>, ApiError> {
    let items = store::list_artists(&state.db, page.into()).await?;
    Ok(Json(Items { items }))
}

pub async fn get_artist(
    State(state): State<AppState>,
    Path(id): Path<Uuid>,
) -> Result<Json<ArtistDetail>, ApiError> {
    let artist = store::get_artist(&state.db, id).await?;
    artist.map(Json).ok_or(ApiError::NotFound("artist"))
}

pub async fn list_albums(
    State(state): State<AppState>,
    Query(page): Query<PageParams>,
) -> Result<Json<Items<Album>>, ApiError> {
    let items = store::list_albums(&state.db, page.into()).await?;
    Ok(Json(Items { items }))
}

pub async fn get_album(
    State(state): State<AppState>,
    Path(id): Path<Uuid>,
) -> Result<Json<AlbumDetail>, ApiError> {
    let album = store::get_album(&state.db, id).await?;
    album.map(Json).ok_or(ApiError::NotFound("album"))
}

/// Imports an album from MusicBrainz, or refreshes it if already imported,
/// and puts it in the signed-in person's library.
pub async fn import_album(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Json(request): Json<ImportRequest>,
) -> Result<Json<AlbumDetail>, ApiError> {
    let id = import::import_album(&state.db, &state.musicbrainz, request.musicbrainz_id).await?;
    library::add_album(&state.db, session.user.id, id).await?;
    super::changed::own(&state, &session, crate::devices::Change::Library);
    // Its cover, ready by the time the album is looked at.
    let art = std::sync::Arc::clone(&state.art);
    tokio::spawn(async move {
        if let Err(error) = art.album(id, crate::art::Size::Medium).await {
            tracing::debug!(%error, "could not get an album's cover");
        }
    });
    let album = store::get_album(&state.db, id).await?;
    album.map(Json).ok_or(ApiError::NotFound("album"))
}

/// A track's lyrics: timed lines when there are, and the words.
pub async fn lyrics(
    State(state): State<AppState>,
    Path(id): Path<Uuid>,
) -> Result<Json<crate::lyrics::Found>, ApiError> {
    match state.lyrics.for_track(id).await {
        Ok(Some(found)) => Ok(Json(found)),
        Ok(None) => Err(ApiError::NoLyrics),
        Err(LyricsError::NoTrack) => Err(ApiError::NotFound("track")),
        Err(LyricsError::Unavailable(reason)) => Err(ApiError::LyricsUnavailable(reason)),
        Err(LyricsError::Database(error)) => Err(error.into()),
    }
}

pub async fn get_track(
    State(state): State<AppState>,
    Path(id): Path<Uuid>,
) -> Result<Json<Track>, ApiError> {
    let track = store::get_track(&state.db, id).await?;
    track.map(Json).ok_or(ApiError::NotFound("track"))
}

/// Imports a single track from MusicBrainz, or refreshes it.
pub async fn import_track(
    State(state): State<AppState>,
    Json(request): Json<ImportRequest>,
) -> Result<Json<Track>, ApiError> {
    let id = import::import_track(&state.db, &state.musicbrainz, request.musicbrainz_id).await?;
    let track = store::get_track(&state.db, id).await?;
    track.map(Json).ok_or(ApiError::NotFound("track"))
}
