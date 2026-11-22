//! Asking for better audio for a track or an album, seeing what the sources
//! offered, and choosing one of those offers by hand.

use axum::extract::{Path, State};
use axum::{Extension, Json};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::catalog::{Rendition, store};
use crate::fetch::jobs::{self, TrackFetch};
use crate::fetch::upgrade::{Choice, Offer, is_better};
use crate::fetch::{Fetcher, Quality};
use crate::sources::SOURCES;

/// One thing a source offered, as people see it.
#[derive(Debug, Serialize)]
pub struct OfferView {
    /// The source's key, and what it is called.
    source: String,
    source_name: String,
    /// [`Offer::public_id`], never the source's own.
    id: String,
    title: String,
    duration_ms: Option<i64>,
    quality: Option<Quality>,
    size_bytes: Option<u64>,
    detail: Option<String>,
    /// Better than the track's best audio, by what the source says.
    better: bool,
    /// Being fetched, or was.
    chosen: bool,
}

/// Where looking for better audio for a track stands.
#[derive(Debug, Serialize)]
pub struct TrackUpgrade {
    /// Whether the server has anywhere to look.
    available: bool,
    /// The track's best audio now.
    current: Option<Rendition>,
    /// The latest request: `queued`, `running`, `done` or `failed`, or
    /// `None` if there has been none.
    state: Option<String>,
    /// Why it failed, in words fit to show a person.
    error: Option<String>,
    /// What the sources offered, once asked; best first.
    offers: Vec<OfferView>,
}

fn fetcher(state: &AppState) -> Option<&Fetcher> {
    state.fetcher.as_deref()
}

fn source_name(key: &str) -> String {
    SOURCES
        .iter()
        .find(|spec| spec.key == key)
        .map_or_else(|| key.to_owned(), |spec| spec.name.to_owned())
}

async fn track_status(state: &AppState, track_id: Uuid) -> Result<Json<TrackUpgrade>, ApiError> {
    let track = store::get_track(&state.db, track_id)
        .await?
        .ok_or(ApiError::NotFound("track"))?;
    let current = track.renditions.first().cloned();
    let latest = jobs::latest_upgrade(&state.db, track_id).await?;
    let (offers, chosen): (Vec<Offer>, Option<Choice>) = latest.as_ref().map_or_else(
        || (Vec::new(), None),
        |job| {
            (
                job.candidates
                    .as_deref()
                    .and_then(|offers| serde_json::from_str(offers).ok())
                    .unwrap_or_default(),
                job.chosen
                    .as_deref()
                    .and_then(|chosen| serde_json::from_str(chosen).ok()),
            )
        },
    );
    let mut offers: Vec<OfferView> = offers
        .into_iter()
        .map(|offer| OfferView {
            better: offer
                .candidate
                .quality
                .as_ref()
                .is_some_and(|quality| is_better(quality, current.as_ref())),
            chosen: chosen.as_ref().is_some_and(|chosen| offer.is(chosen)),
            id: offer.public_id(),
            source_name: source_name(&offer.source),
            source: offer.source,
            title: offer.candidate.title,
            duration_ms: offer.candidate.duration_ms,
            quality: offer.candidate.quality,
            size_bytes: offer.candidate.size_bytes,
            detail: offer.candidate.detail,
        })
        .collect();
    offers.sort_by_key(|offer| {
        std::cmp::Reverse(
            offer
                .quality
                .as_ref()
                .map(crate::fetch::upgrade::quality_rank),
        )
    });
    Ok(Json(TrackUpgrade {
        available: fetcher(state).is_some_and(Fetcher::can_upgrade),
        current,
        state: latest.as_ref().map(|job| job.state.clone()),
        error: latest.and_then(|job| job.error),
        offers,
    }))
}

pub async fn track(
    State(state): State<AppState>,
    Path(track_id): Path<Uuid>,
) -> Result<Json<TrackUpgrade>, ApiError> {
    track_status(&state, track_id).await
}

/// Starts looking for better audio for a track. Asking while it is already
/// being looked for changes nothing.
pub async fn request_track(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(track_id): Path<Uuid>,
) -> Result<Json<TrackUpgrade>, ApiError> {
    let fetcher = fetcher(&state)
        .filter(|fetcher| fetcher.can_upgrade())
        .ok_or(ApiError::UpgradesDisabled)?;
    if !store::track_exists(&state.db, track_id).await? {
        return Err(ApiError::NotFound("track"));
    }
    fetcher
        .request_upgrade(track_id, Some(session.user.id), None)
        .await?;
    track_status(&state, track_id).await
}

#[derive(Debug, Deserialize)]
pub struct Chosen {
    source: String,
    /// As the offer's [`OfferView`] gave it.
    id: String,
}

/// Fetches one of the offers made for a track, and keeps it as the track's
/// audio even if the server would not have ranked it best.
pub async fn choose(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(track_id): Path<Uuid>,
    Json(chosen): Json<Chosen>,
) -> Result<Json<TrackUpgrade>, ApiError> {
    let fetcher = fetcher(&state)
        .filter(|fetcher| fetcher.can_upgrade())
        .ok_or(ApiError::UpgradesDisabled)?;
    let latest = jobs::latest_upgrade(&state.db, track_id)
        .await?
        .ok_or(ApiError::NotFound("offer"))?;
    if matches!(latest.state.as_str(), "queued" | "running") {
        return Err(ApiError::Conflict {
            code: "upgrade_in_progress",
            message: "the server is still busy with this track; choose once it is done",
        });
    }
    let offers: Vec<Offer> = latest
        .candidates
        .as_deref()
        .and_then(|offers| serde_json::from_str(offers).ok())
        .unwrap_or_default();
    let choice = offers
        .iter()
        .find(|offer| offer.source == chosen.source && offer.public_id() == chosen.id)
        .map(|offer| Choice {
            source: offer.source.clone(),
            id: offer.candidate.id.clone(),
            by_person: true,
        })
        .ok_or(ApiError::NotFound("offer"))?;
    fetcher
        .request_upgrade(track_id, Some(session.user.id), Some((&offers, &choice)))
        .await?;
    track_status(&state, track_id).await
}

/// Where looking for better audio stands for the tracks of an album.
#[derive(Debug, Serialize)]
pub struct AlbumUpgrade {
    available: bool,
    /// Tracks whose latest upgrade is waiting, under way or failed.
    tracks: Vec<TrackFetch>,
}

async fn album_status(state: &AppState, album_id: Uuid) -> Result<Json<AlbumUpgrade>, ApiError> {
    if !store::album_exists(&state.db, album_id).await? {
        return Err(ApiError::NotFound("album"));
    }
    Ok(Json(AlbumUpgrade {
        available: fetcher(state).is_some_and(Fetcher::can_upgrade),
        tracks: jobs::album_upgrades(&state.db, album_id).await?,
    }))
}

pub async fn album(
    State(state): State<AppState>,
    Path(album_id): Path<Uuid>,
) -> Result<Json<AlbumUpgrade>, ApiError> {
    album_status(&state, album_id).await
}

pub async fn request_album(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(album_id): Path<Uuid>,
) -> Result<Json<AlbumUpgrade>, ApiError> {
    let fetcher = fetcher(&state)
        .filter(|fetcher| fetcher.can_upgrade())
        .ok_or(ApiError::UpgradesDisabled)?;
    if !store::album_exists(&state.db, album_id).await? {
        return Err(ApiError::NotFound("album"));
    }
    fetcher
        .request_album_upgrade(album_id, Some(session.user.id))
        .await?;
    album_status(&state, album_id).await
}
