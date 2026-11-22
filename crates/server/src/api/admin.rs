//! What the Administration page shows of the server. Administrators only.

use axum::Json;
use axum::extract::{Query, State};
use serde::{Deserialize, Serialize};

use super::Items;
use super::auth::Admin;
use super::error::ApiError;
use crate::AppState;
use crate::admin::{self, Failure, LibraryCounts, Queues, Storage, Tools};
use crate::fetch::youtube_music::DirectStatus;
use crate::fetch::{Lane, ytdlp};
use crate::local::ScanStatus;
use crate::loudness::LoudnessStatus;

/// How YouTube Music is doing. It is asked directly from two places, which
/// keep count of refusals, and rest, each on its own.
#[derive(Debug, Serialize)]
pub struct YoutubeMusic {
    /// Whether it is turned on as a source of audio.
    enabled: bool,
    /// Asked directly to fetch and stream. `None` where only yt-dlp is
    /// asked, or nobody.
    streams: Option<DirectStatus>,
    /// Asked directly when people search. `None` where it is not.
    searches: Option<DirectStatus>,
}

/// The part that is cheap enough to ask for every few seconds.
#[derive(Debug, Serialize)]
pub struct Status {
    server_version: &'static str,
    core_version: &'static str,
    uptime_seconds: u64,
    library: LibraryCounts,
    /// `None` without a music folder.
    scan: Option<ScanStatus>,
    loudness: LoudnessStatus,
    queues: Queues,
    youtube_music: YoutubeMusic,
}

#[derive(Debug, Deserialize)]
pub struct Fresh {
    /// Finds out now rather than answering with what was found lately.
    #[serde(default)]
    refresh: bool,
}

pub async fn status(State(state): State<AppState>, _: Admin) -> Result<Json<Status>, ApiError> {
    let streams = state.fetcher.as_ref().and_then(|fetcher| {
        fetcher
            .sources_in(Lane::Fill)
            .iter()
            .find(|source| source.key() == ytdlp::PROVIDER)
            .and_then(|source| source.direct_status())
    });
    let youtube_music = YoutubeMusic {
        enabled: state.sources.is_enabled(ytdlp::PROVIDER).await?,
        streams,
        searches: state.links.direct_status(),
    };
    Ok(Json(Status {
        server_version: env!("CARGO_PKG_VERSION"),
        core_version: modulo_core::version(),
        uptime_seconds: state.overview.uptime().as_secs(),
        library: admin::library_counts(&state.db).await?,
        scan: state.local.as_ref().map(|library| library.status()),
        loudness: state.loudness.status().await?,
        queues: admin::queues(&state.db).await?,
        youtube_music,
    }))
}

pub async fn tools(
    State(state): State<AppState>,
    _: Admin,
    Query(query): Query<Fresh>,
) -> Json<Tools> {
    Json(state.overview.tools(query.refresh).await)
}

pub async fn storage(
    State(state): State<AppState>,
    _: Admin,
    Query(query): Query<Fresh>,
) -> Result<Json<Storage>, ApiError> {
    Ok(Json(
        state.overview.storage(&state.db, query.refresh).await?,
    ))
}

pub async fn failures(
    State(state): State<AppState>,
    _: Admin,
) -> Result<Json<Items<Failure>>, ApiError> {
    Ok(Json(Items {
        items: admin::failures(&state.db, &state.sources.secrets().await?).await?,
    }))
}
