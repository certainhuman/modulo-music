//! Playing songs straight from a search, and what the server can do.

use axum::Json;
use axum::extract::{Path, Query, Request, State};
use axum::http::StatusCode;
use axum::response::Response;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::Items;
use super::error::ApiError;
use super::library::{Keeping, stream_by_id};
use crate::AppState;
use crate::catalog::{Track, import, store};
use crate::listen::{self, Upcoming};
use crate::stream::StreamKey;

#[derive(Debug, Deserialize)]
pub struct Recording {
    musicbrainz_id: Uuid,
}

async fn track_for(state: &AppState, recording: Uuid) -> Result<Uuid, ApiError> {
    Ok(listen::track_for(&state.db, &state.musicbrainz, &state.listening, recording).await?)
}

/// The catalog track for a MusicBrainz recording, added as a song on its own
/// if the catalog does not have it yet.
pub async fn listen(
    State(state): State<AppState>,
    Json(request): Json<Recording>,
) -> Result<Json<Track>, ApiError> {
    let id = track_for(&state, request.musicbrainz_id).await?;
    store::get_track(&state.db, id)
        .await?
        .map(Json)
        .ok_or(ApiError::NotFound("track"))
}

#[derive(Debug, Deserialize)]
pub struct ListenStreamQuery {
    /// A particular rendition, rather than the best, as a player reading
    /// the rest of a file it began asks for.
    rendition: Option<Uuid>,
    /// Played by radio, so kept only if wanted: see [`Keeping`].
    #[serde(default)]
    radio: bool,
}

/// Streams a recording, adding it as a song as it starts to play.
pub async fn stream(
    State(state): State<AppState>,
    Path(recording): Path<Uuid>,
    Query(query): Query<ListenStreamQuery>,
    request: Request,
) -> Result<Response, ApiError> {
    let id = track_for(&state, recording).await?;
    stream_by_id(
        &state,
        id,
        query.rendition,
        Keeping::for_radio(query.radio),
        request,
    )
    .await
}

/// Whether a recording can be played now: 204 if the catalog has audio for
/// it, or a source can stream it, and otherwise why not. Where it streams
/// from is found and kept, so the stream asked for next starts at once.
/// Nothing is added to the catalog.
pub async fn ready(
    State(state): State<AppState>,
    Path(recording): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    if let Some(id) = store::track_id_by_recording(&state.db, recording).await?
        && store::get_track(&state.db, id)
            .await?
            .is_some_and(|track| !track.renditions.is_empty())
    {
        return Ok(StatusCode::NO_CONTENT);
    }
    if !state.streams.can_stream() {
        return Err(ApiError::NoAudio);
    }
    let found = match state.listening.recording(recording) {
        Some(found) => found,
        None => state.musicbrainz.recording(recording).await?,
    };
    // The album it is on, as it would be added: what is not on YouTube
    // Music as a song may be found by it, as a game's soundtrack is.
    let album = import::best_album(&found.releases).map(|(_, title)| title);
    state
        .streams
        .resolve(
            StreamKey::Recording(recording),
            &listen::wanted(&found, album.as_deref()),
        )
        .await
        .map_err(ApiError::StreamFailed)?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Debug, Deserialize)]
pub struct NextQuery {
    /// The MusicBrainz release group the song is on.
    album: Uuid,
}

/// The songs after this one on its album, to play next.
pub async fn next(
    State(state): State<AppState>,
    Path(recording): Path<Uuid>,
    Query(query): Query<NextQuery>,
) -> Result<Json<Items<Upcoming>>, ApiError> {
    let items = listen::after(
        &state.musicbrainz,
        &state.listening,
        &state.streams,
        recording,
        query.album,
    )
    .await?;
    Ok(Json(Items { items }))
}

/// What this server can do for its apps.
#[derive(Debug, Serialize)]
pub struct Capabilities {
    /// Whether tracks without audio can be played by streaming them from a
    /// source.
    streaming: bool,
    /// Whether better audio can be looked for.
    upgrades: bool,
    /// Whether the library's songs come a page at a time, from
    /// `GET /me/songs/page`.
    song_pages: bool,
}

pub async fn capabilities(State(state): State<AppState>) -> Json<Capabilities> {
    Json(Capabilities {
        streaming: state.streams.can_stream(),
        upgrades: state
            .fetcher
            .as_ref()
            .is_some_and(|fetcher| fetcher.can_upgrade()),
        song_pages: true,
    })
}
