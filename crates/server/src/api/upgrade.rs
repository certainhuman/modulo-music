//! Asking for better audio for a track or an album, seeing how that is
//! going and what the sources offered, choosing one of those offers by
//! hand, and stopping an upgrade.

use axum::extract::{Path, State};
use axum::{Extension, Json};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::catalog::{Rendition, store};
use crate::collections::{self, ListedTrack};
use crate::fetch::jobs::{self, UpgradeJob};
use crate::fetch::progress::{CopyView, Step, Transfer, Tried};
use crate::fetch::upgrade::{Choice, Offer, is_better};
use crate::fetch::{Fetcher, Quality};
use crate::sources::SOURCES;
use crate::time::unix_secs;

/// How long upgrades that ended stay in someone's list.
const ENDED_LISTED_FOR: i64 = 7 * 24 * 60 * 60;
/// The most upgrades listed.
const MOST_LISTED: u32 = 100;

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

/// A copy being fetched, or given up on, as people see it.
#[derive(Debug, Serialize)]
pub struct CopyOut {
    source: String,
    source_name: String,
    title: String,
    quality: Option<Quality>,
    size_bytes: Option<u64>,
    detail: Option<String>,
}

impl From<CopyView> for CopyOut {
    fn from(copy: CopyView) -> Self {
        Self {
            source_name: source_name(&copy.source),
            source: copy.source,
            title: copy.title,
            quality: copy.quality,
            size_bytes: copy.size_bytes,
            detail: copy.detail,
        }
    }
}

/// A copy given up on, and why.
#[derive(Debug, Serialize)]
pub struct TriedOut {
    #[serde(flatten)]
    copy: CopyOut,
    reason: String,
}

/// Where an upgrade that is waiting or under way has got to.
#[derive(Debug, Serialize)]
pub struct StageView {
    /// `waiting` for the sources to be asked, `searching` them, `found`
    /// something and waiting to download it, `fetching` it, or `checking`
    /// what arrived and putting it in place of the old audio.
    step: &'static str,
    /// While `waiting` or `found`: how many requests are before it.
    ahead: Option<u32>,
    /// Unix seconds the step began, where known.
    since: Option<i64>,
    /// While fetching or checking: the copy, which try it is and of how
    /// many at most, and when its source gives up on it.
    copy: Option<CopyOut>,
    attempt: Option<u32>,
    attempts: Option<u32>,
    gives_up_at: Option<i64>,
    /// While fetching: where the source says the download stands, once it
    /// has said.
    transfer: Option<Transfer>,
}

/// How someone's latest request for better audio for a track stands.
#[derive(Debug, Serialize, Default)]
pub struct UpgradeOut {
    /// `queued`, `running`, `done`, `failed` or `stopped`, or `None` if
    /// there has been none.
    state: Option<String>,
    /// Why it failed, in words fit to show a person.
    error: Option<String>,
    /// While it waits or is under way.
    stage: Option<StageView>,
    /// The copies given up on, in order.
    tried: Vec<TriedOut>,
    /// Once done: how good the audio was that it replaced.
    replaced: Option<Quality>,
    /// Unix seconds.
    requested_at: Option<i64>,
    finished_at: Option<i64>,
    /// Whether the one asking may stop it: it waits or is under way, and
    /// they asked for it or are an administrator.
    can_stop: bool,
}

/// Where looking for better audio for a track stands.
#[derive(Debug, Serialize)]
pub struct TrackUpgrade {
    /// Whether the server has anywhere to look.
    available: bool,
    /// The track's best audio now.
    current: Option<Rendition>,
    /// What the sources offered, once asked; best first.
    offers: Vec<OfferView>,
    #[serde(flatten)]
    upgrade: UpgradeOut,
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

/// What places in line are counted from, and where each upgrade under way
/// has got to: what every view of an upgrade's stage needs.
struct Stages<'a> {
    fetcher: Option<&'a Fetcher>,
    /// Waiting for the sources to be asked, in order, without those being
    /// asked now.
    unsearched: Vec<Uuid>,
    /// Waiting to be downloaded, in order.
    searched: Vec<Uuid>,
    searching: Vec<Uuid>,
}

impl<'a> Stages<'a> {
    async fn new(state: &'a AppState) -> sqlx::Result<Self> {
        let fetcher = fetcher(state);
        let searching = fetcher.map(Fetcher::being_searched).unwrap_or_default();
        let line = jobs::upgrade_line(&state.db).await?;
        let (searched, unsearched): (Vec<_>, Vec<_>) =
            line.into_iter().partition(|(_, searched)| *searched);
        Ok(Self {
            fetcher,
            unsearched: unsearched
                .into_iter()
                .map(|(id, _)| id)
                .filter(|id| !searching.contains(id))
                .collect(),
            searched: searched.into_iter().map(|(id, _)| id).collect(),
            searching,
        })
    }

    fn ahead(line: &[Uuid], id: Uuid) -> Option<u32> {
        line.iter()
            .position(|other| *other == id)
            .map(|place| u32::try_from(place).unwrap_or(u32::MAX))
    }

    fn stage(&self, job: &UpgradeJob) -> Option<StageView> {
        let plain = |step: &'static str, ahead: Option<u32>| StageView {
            step,
            ahead,
            since: None,
            copy: None,
            attempt: None,
            attempts: None,
            gives_up_at: None,
            transfer: None,
        };
        let live = self.fetcher.and_then(|fetcher| fetcher.live(job.id));
        match job.state.as_str() {
            "queued" if job.candidates.is_some() => {
                Some(plain("found", Self::ahead(&self.searched, job.id)))
            }
            "queued" if !self.searching.contains(&job.id) => Some(StageView {
                since: Some(job.created_at),
                ..plain("waiting", Self::ahead(&self.unsearched, job.id))
            }),
            "queued" | "running" => Some(match live {
                Some(live) => StageView {
                    step: match live.step {
                        Step::Searching => "searching",
                        Step::Fetching => "fetching",
                        Step::Checking => "checking",
                    },
                    ahead: None,
                    since: Some(live.since),
                    copy: live.copy.map(CopyOut::from),
                    attempt: (live.try_number > 0).then_some(live.try_number),
                    attempts: (live.tries_planned > 0).then_some(live.tries_planned),
                    gives_up_at: live.gives_up_at,
                    transfer: live.transfer,
                },
                None if job.candidates.is_none() => plain("searching", None),
                None => plain("fetching", None),
            }),
            _ => None,
        }
    }

    fn tried(&self, job: &UpgradeJob) -> Vec<TriedOut> {
        let tried: Vec<Tried> = match self.fetcher.and_then(|fetcher| fetcher.live(job.id)) {
            Some(live) if job.is_active() => live.tried,
            _ => job
                .tries
                .as_deref()
                .and_then(|tries| serde_json::from_str(tries).ok())
                .unwrap_or_default(),
        };
        tried
            .into_iter()
            .map(|tried| TriedOut {
                copy: tried.copy.into(),
                reason: tried.reason,
            })
            .collect()
    }

    fn view(&self, job: &UpgradeJob, session: &CurrentSession) -> UpgradeOut {
        UpgradeOut {
            state: Some(job.shown_state().to_owned()),
            error: job.error.clone(),
            stage: self.stage(job),
            tried: self.tried(job),
            replaced: job
                .replaced
                .as_deref()
                .and_then(|replaced| serde_json::from_str(replaced).ok()),
            requested_at: Some(job.created_at),
            finished_at: job.finished_at,
            can_stop: job.is_active()
                && (session.user.is_admin || job.requested_by == Some(session.user.id)),
        }
    }
}

async fn track_status(
    state: &AppState,
    session: &CurrentSession,
    track_id: Uuid,
) -> Result<Json<TrackUpgrade>, ApiError> {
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
    let upgrade = match &latest {
        Some(job) => Stages::new(state).await?.view(job, session),
        None => UpgradeOut::default(),
    };
    Ok(Json(TrackUpgrade {
        available: fetcher(state).is_some_and(Fetcher::can_upgrade),
        current,
        offers,
        upgrade,
    }))
}

pub async fn track(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(track_id): Path<Uuid>,
) -> Result<Json<TrackUpgrade>, ApiError> {
    track_status(&state, &session, track_id).await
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
    track_status(&state, &session, track_id).await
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
    if latest.is_active() {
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
    track_status(&state, &session, track_id).await
}

/// Stops looking for better audio for a track: a request still waiting is
/// dropped, and a download under way is canceled at its source. Only
/// whoever asked for it, or an administrator, may. Stopping what is not
/// waiting or under way changes nothing.
pub async fn stop(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(track_id): Path<Uuid>,
) -> Result<Json<TrackUpgrade>, ApiError> {
    if let Some(job) = jobs::latest_upgrade(&state.db, track_id)
        .await?
        .filter(UpgradeJob::is_active)
    {
        if !session.user.is_admin && job.requested_by != Some(session.user.id) {
            return Err(ApiError::NotAllowed(
                "only whoever asked for this upgrade, or an administrator, can stop it",
            ));
        }
        match fetcher(&state) {
            Some(fetcher) => {
                fetcher.stop_upgrade(track_id).await?;
            }
            // Without the fetcher nothing is under way, but it may wait.
            None => {
                jobs::stop_waiting(&state.db, job.id).await?;
            }
        }
    }
    track_status(&state, &session, track_id).await
}

/// One of an album's tracks with an upgrade waiting, under way, failed or
/// stopped.
#[derive(Debug, Serialize)]
pub struct AlbumTrackUpgrade {
    track_id: Uuid,
    /// `queued`, `running`, `failed` or `stopped`.
    state: String,
    error: Option<String>,
    stage: Option<StageView>,
    /// Unix seconds, once it ended.
    finished_at: Option<i64>,
}

/// Where looking for better audio stands for the tracks of an album.
#[derive(Debug, Serialize)]
pub struct AlbumUpgrade {
    available: bool,
    /// Tracks whose latest upgrade is waiting, under way, failed or
    /// stopped, in album order.
    tracks: Vec<AlbumTrackUpgrade>,
}

async fn album_status(state: &AppState, album_id: Uuid) -> Result<Json<AlbumUpgrade>, ApiError> {
    if !store::album_exists(&state.db, album_id).await? {
        return Err(ApiError::NotFound("album"));
    }
    let jobs = jobs::album_upgrades(&state.db, album_id).await?;
    let stages = Stages::new(state).await?;
    Ok(Json(AlbumUpgrade {
        available: fetcher(state).is_some_and(Fetcher::can_upgrade),
        tracks: jobs
            .iter()
            .map(|job| AlbumTrackUpgrade {
                track_id: job.track_id,
                state: job.shown_state().to_owned(),
                error: job.error.clone(),
                stage: stages.stage(job),
                finished_at: job.finished_at,
            })
            .collect(),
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

/// An upgrade in someone's list: the track as favorites list one, and how
/// its upgrade stands.
#[derive(Debug, Serialize)]
pub struct UpgradeItem {
    #[serde(flatten)]
    track: ListedTrack,
    upgrade: UpgradeOut,
}

#[derive(Debug, Serialize)]
pub struct Upgrades {
    /// Whether the server has anywhere to look.
    available: bool,
    /// Newest first.
    items: Vec<UpgradeItem>,
}

/// The upgrades the one asking asked for that wait or are under way, and
/// those that ended in the last week, the latest for each track, newest
/// first.
pub async fn mine(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
) -> Result<Json<Upgrades>, ApiError> {
    let jobs = jobs::upgrades_of(
        &state.db,
        session.user.id,
        unix_secs() - ENDED_LISTED_FOR,
        MOST_LISTED,
    )
    .await?;
    let ids: Vec<Uuid> = jobs.iter().map(|job| job.track_id).collect();
    let mut tracks = collections::listed(&state.db, &ids).await?;
    let stages = Stages::new(&state).await?;
    let items = jobs
        .iter()
        .filter_map(|job| {
            Some(UpgradeItem {
                track: tracks.remove(&job.track_id)?,
                upgrade: stages.view(job, &session),
            })
        })
        .collect();
    Ok(Json(Upgrades {
        available: fetcher(&state).is_some_and(Fetcher::can_upgrade),
        items,
    }))
}
