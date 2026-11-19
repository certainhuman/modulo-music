//! Refreshing an album: reading it again from wherever it came from.
//!
//! An album can come from MusicBrainz, the music folder, a link's page, or
//! more than one of these. Refreshing asks each it came from again: it adds
//! songs and updates what they are, and takes nothing away that people have
//! made of them, their plays, favourites and kept audio.

use axum::Json;
use axum::extract::{Path, State};
use serde::Serialize;
use uuid::Uuid;

use super::error::ApiError;
use crate::AppState;
use crate::catalog::{AlbumDetail, import, store};
use crate::fetch::upgrade::Offer;
use crate::fetch::ytdlp;
use crate::links;
use crate::local::{self, ScanError};

/// Where an album's details came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Source {
    #[serde(rename = "musicbrainz")]
    MusicBrainz,
    MusicFolder,
    Link,
}

/// Why one place an album came from could not be read again.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Problem {
    pub source: Source,
    pub message: String,
}

/// An album refreshed: as it is now, where it was read from again, what
/// could not be, and how many songs it gained.
#[derive(Debug, Serialize)]
pub struct Refreshed {
    pub album: AlbumDetail,
    pub refreshed: Vec<Source>,
    pub problems: Vec<Problem>,
    pub added: usize,
}

/// `POST /catalog/albums/{id}/refresh`: see [`album`].
pub async fn refresh_album(
    State(state): State<AppState>,
    Path(id): Path<Uuid>,
) -> Result<Json<Refreshed>, ApiError> {
    album(&state, id).await.map(Json)
}

/// Reads the album `id` again from wherever it came from.
///
/// Fails with 404 for an album the catalog has not got, 409
/// `nothing_to_refresh` for one that came from nowhere that can be read
/// again, and 503 `refresh_failed` when nothing it came from could be.
pub async fn album(state: &AppState, id: Uuid) -> Result<Refreshed, ApiError> {
    let before = store::get_album(&state.db, id)
        .await?
        .ok_or(ApiError::NotFound("album"))?;
    let mut refreshed = Vec::new();
    let mut problems = Vec::new();
    let mut problem = |source, message: String| problems.push(Problem { source, message });

    // MusicBrainz: its edition, asked for again. A song added on its own
    // brings the rest of its album this way.
    if let Some(release_group) = before.album.musicbrainz_id {
        match import::import_album(&state.db, &state.musicbrainz, release_group).await {
            Ok(_) => refreshed.push(Source::MusicBrainz),
            Err(error) => problem(Source::MusicBrainz, error.to_string()),
        }
    }

    // The music folder: its files, read again whether or not they look
    // changed.
    if let Some(folder) = &state.local {
        let files = store::album_files(&state.db, id, local::PROVIDER).await?;
        if !files.is_empty() {
            match folder.rescan(&files).await {
                Ok(report) => {
                    refreshed.push(Source::MusicFolder);
                    if report.failed > 0 {
                        problem(
                            Source::MusicFolder,
                            format!("{} of its files could not be read.", report.failed),
                        );
                    }
                }
                Err(ScanError::AlreadyRunning) => problem(
                    Source::MusicFolder,
                    "The music folder is being scanned. Refresh again when that is done."
                        .to_owned(),
                ),
                Err(error) => problem(Source::MusicFolder, error.to_string()),
            }
        }
    }

    // A link: the album's page, read again, and its songs put on this
    // album whatever the page now calls it.
    let from_link = store::album_page(&state.db, id).await?.is_some()
        || !store::album_link_songs(&state.db, id).await?.is_empty();
    if from_link {
        match from_page(state, id).await {
            Ok(()) => refreshed.push(Source::Link),
            Err(message) => problem(Source::Link, message),
        }
    }

    // Its cover, looked for afresh wherever it came from.
    if let Err(error) = state.art.forget_album(id).await {
        tracing::debug!(%error, "could not forget an album's cover");
    }
    let art = std::sync::Arc::clone(&state.art);
    tokio::spawn(async move {
        if let Err(error) = art.album(id, crate::art::Size::Medium).await {
            tracing::debug!(%error, "could not get an album's cover");
        }
    });

    if refreshed.is_empty() {
        return Err(if problems.is_empty() {
            ApiError::Conflict {
                code: "nothing_to_refresh",
                message: "This album came from nowhere it can be read from again.",
            }
        } else {
            ApiError::RefreshFailed(
                problems
                    .iter()
                    .map(|problem| problem.message.as_str())
                    .collect::<Vec<_>>()
                    .join(" "),
            )
        });
    }
    let album = store::get_album(&state.db, id)
        .await?
        .ok_or(ApiError::NotFound("album"))?;
    let added = album.tracks.len().saturating_sub(before.tracks.len());
    Ok(Refreshed {
        album,
        refreshed,
        problems,
        added,
    })
}

/// Reads the page the album came from again, and adds what it has to the
/// album. Songs that are new to an album someone has in their library have
/// their audio fetched from the page, as adding them would.
async fn from_page(state: &AppState, id: Uuid) -> Result<(), String> {
    let page = state
        .links
        .album_page_for(&state.db, id)
        .await
        .map_err(|error| error.to_string())?
        .ok_or_else(|| "The page of its album could not be found.".to_owned())?;
    let preview = state
        .links
        .preview(&page)
        .await
        .map_err(|error| error.to_string())?;
    let (_, track_ids) = links::add_to_catalog(&state.db, &preview, Some(id))
        .await
        .map_err(|error| error.to_string())?;
    let Some(fetcher) = &state.fetcher else {
        return Ok(());
    };
    for (track_id, track) in track_ids.iter().zip(&preview.tracks) {
        let fetch = store::best_rendition(&state.db, *track_id)
            .await
            .map_err(|error| error.to_string())?
            .is_none()
            && store::wanted_by_anyone(&state.db, *track_id)
                .await
                .map_err(|error| error.to_string())?;
        if !fetch {
            continue;
        }
        let offer = Offer {
            source: ytdlp::PROVIDER.to_owned(),
            candidate: links::exact_candidate(&track.source, &track.title, track.duration_ms),
        };
        if let Err(error) = fetcher.request_track(*track_id, None, Some(&offer)).await {
            tracing::debug!(%error, "could not ask for a refreshed song's audio");
        }
    }
    Ok(())
}
