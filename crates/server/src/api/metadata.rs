//! Searching MusicBrainz for things that could be added to the catalog.

use axum::Json;
use axum::extract::{Query, State};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::Items;
use super::error::ApiError;
use crate::AppState;
use crate::musicbrainz::model::{self, display_credit};

const DEFAULT_LIMIT: u32 = 20;
/// The most results MusicBrainz returns for one search.
const MAX_LIMIT: u32 = 100;

#[derive(Debug, Deserialize)]
pub struct SearchParams {
    q: String,
    limit: Option<u32>,
}

impl SearchParams {
    fn text(&self) -> Result<&str, ApiError> {
        let text = self.q.trim();
        if text.is_empty() {
            return Err(ApiError::BadRequest("q must not be empty".to_owned()));
        }
        Ok(text)
    }

    fn limit(&self) -> u32 {
        self.limit.unwrap_or(DEFAULT_LIMIT).clamp(1, MAX_LIMIT)
    }
}

#[derive(Debug, Serialize)]
pub struct ArtistResult {
    musicbrainz_id: Uuid,
    name: String,
    sort_name: String,
    disambiguation: Option<String>,
    /// Person, Group, Orchestra, ...
    kind: Option<String>,
    country: Option<String>,
    /// MusicBrainz's relevance, 0 to 100.
    score: Option<u8>,
}

#[derive(Debug, Serialize)]
pub struct AlbumResult {
    /// MusicBrainz release group; pass it to `POST /catalog/albums`.
    musicbrainz_id: Uuid,
    title: String,
    artist: String,
    /// Album, Single, EP, ...
    kind: Option<String>,
    first_release_date: Option<String>,
    score: Option<u8>,
}

#[derive(Debug, Serialize)]
pub struct TrackResult {
    /// MusicBrainz recording; pass it to `POST /catalog/tracks`.
    musicbrainz_id: Uuid,
    title: String,
    artist: String,
    duration_ms: Option<u64>,
    first_release_date: Option<String>,
    /// One album the track appears on, when MusicBrainz lists any.
    album: Option<TrackResultAlbum>,
    score: Option<u8>,
}

#[derive(Debug, Serialize)]
pub struct TrackResultAlbum {
    musicbrainz_id: Uuid,
    title: String,
}

pub async fn search_artists(
    State(state): State<AppState>,
    Query(params): Query<SearchParams>,
) -> Result<Json<Items<ArtistResult>>, ApiError> {
    let artists = state
        .musicbrainz
        .search_artists(params.text()?, params.limit())
        .await?;
    let items = artists
        .into_iter()
        .map(|artist| ArtistResult {
            musicbrainz_id: artist.id,
            name: artist.name,
            sort_name: artist.sort_name,
            disambiguation: artist.disambiguation,
            kind: artist.kind,
            country: artist.country,
            score: artist.score,
        })
        .collect();
    Ok(Json(Items { items }))
}

pub async fn search_albums(
    State(state): State<AppState>,
    Query(params): Query<SearchParams>,
) -> Result<Json<Items<AlbumResult>>, ApiError> {
    let groups = state
        .musicbrainz
        .search_albums(params.text()?, params.limit())
        .await?;
    let items = groups
        .into_iter()
        .map(|group| AlbumResult {
            musicbrainz_id: group.id,
            artist: display_credit(&group.artist_credit),
            title: group.title,
            kind: group.primary_type,
            first_release_date: group.first_release_date,
            score: group.score,
        })
        .collect();
    Ok(Json(Items { items }))
}

pub async fn search_tracks(
    State(state): State<AppState>,
    Query(params): Query<SearchParams>,
) -> Result<Json<Items<TrackResult>>, ApiError> {
    let recordings = state
        .musicbrainz
        .search_tracks(params.text()?, params.limit())
        .await?;
    let items = recordings.into_iter().map(track_result).collect();
    Ok(Json(Items { items }))
}

fn track_result(recording: model::Recording) -> TrackResult {
    let album = recording.releases.into_iter().find_map(|release| {
        Some(TrackResultAlbum {
            musicbrainz_id: release.release_group?.id,
            title: release.title,
        })
    });
    TrackResult {
        musicbrainz_id: recording.id,
        artist: display_credit(&recording.artist_credit),
        title: recording.title,
        duration_ms: recording.length,
        first_release_date: recording.first_release_date,
        album,
        score: recording.score,
    }
}
