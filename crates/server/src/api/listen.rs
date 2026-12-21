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
use crate::links;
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
    /// The most kbps the connection carries: see [`stream_by_id`].
    max_kbps: Option<u32>,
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
        query.max_kbps,
        request,
    )
    .await
}

/// A song of a page at a link (a YouTube Music album, a playlist): the page
/// and where the song streams from, as `POST /links/preview` gave them.
#[derive(Debug, Deserialize)]
pub struct LinkSong {
    page: String,
    source: String,
}

/// The catalog's song for a song of a page, added on its own as it starts
/// to play if the catalog has none from where it streams.
/// The catalog's song for an entry of a device's queue, as the app plays
/// it: a MusicBrainz recording's, the track it names, or a link song's,
/// each added on its own as it starts to play if the catalog lacks it.
pub(super) async fn track_of_entry(
    state: &AppState,
    entry: &serde_json::Value,
) -> Result<Uuid, ApiError> {
    if let Some(recording) = entry["recording"]
        .as_str()
        .and_then(|text| Uuid::parse_str(text).ok())
    {
        return track_for(state, recording).await;
    }
    let track = entry["track"]["id"]
        .as_str()
        .and_then(|text| Uuid::parse_str(text).ok());
    if let Some(id) = track
        && store::track_exists(&state.db, id).await?
    {
        return Ok(id);
    }
    if let (Some(page), Some(source)) = (entry["page"].as_str(), entry["song_source"].as_str()) {
        let song = LinkSong {
            page: page.to_owned(),
            source: source.to_owned(),
        };
        return track_for_link(state, &song).await;
    }
    Err(ApiError::NotFound("track"))
}

async fn track_for_link(state: &AppState, song: &LinkSong) -> Result<Uuid, ApiError> {
    let known = {
        let mut conn = state.db.acquire().await?;
        store::track_by_source(&mut conn, &song.source).await?
    };
    if let Some(id) = known {
        return Ok(id);
    }
    let preview = state.links.recent_preview(&song.page).await?;
    Ok(links::add_song(&state.db, &preview, &song.source).await?)
}

/// The catalog track for a song of a page at a link, added as a song on its
/// own if the catalog does not have it yet.
pub async fn listen_link(
    State(state): State<AppState>,
    Json(song): Json<LinkSong>,
) -> Result<Json<Track>, ApiError> {
    let id = track_for_link(&state, &song).await?;
    store::get_track(&state.db, id)
        .await?
        .map(Json)
        .ok_or(ApiError::NotFound("track"))
}

/// As [`ListenStreamQuery`], for a song of a page. Spelled out rather than
/// flattened: a query's values are all text, which flattening does not
/// read as numbers or yes and no.
#[derive(Debug, Deserialize)]
pub struct LinkStreamQuery {
    page: String,
    source: String,
    rendition: Option<Uuid>,
    #[serde(default)]
    radio: bool,
    max_kbps: Option<u32>,
}

/// Streams a song of a page at a link, adding it as a song as it starts to
/// play: what playing an album or playlist from YouTube Music, or from a
/// link, does, so that its other songs come in only if they play too.
pub async fn stream_link(
    State(state): State<AppState>,
    Query(query): Query<LinkStreamQuery>,
    request: Request,
) -> Result<Response, ApiError> {
    let song = LinkSong {
        page: query.page,
        source: query.source,
    };
    let id = track_for_link(&state, &song).await?;
    stream_by_id(
        &state,
        id,
        query.rendition,
        Keeping::for_radio(query.radio),
        query.max_kbps,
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
    /// Whether those pages can be ordered by how often the account played
    /// each song, `order=plays`.
    top_songs: bool,
    /// Whether `POST /plays` keeps more of a play than when it was and how
    /// long: how it ended, what it was played from and the rest, a play
    /// sent again to say more of it, and `skips`.
    play_details: bool,
    /// Whether what a person played and kept on another service can be
    /// brought in, under `/me/imports`.
    imports: bool,
    /// Whether the server says how often the asker has played a song, an
    /// album or an artist (`.../heard`), and what the last weeks held
    /// (`GET /me/listening`).
    listening: bool,
    /// Whether a year can be looked back at, under `/me/years`.
    years: bool,
    /// Whether the devices channel tells each device of changes made
    /// elsewhere to the favorites, library, playlists, collections and pins
    /// it can see, and what it missed while away.
    changes: bool,
}

pub async fn capabilities(State(state): State<AppState>) -> Json<Capabilities> {
    Json(Capabilities {
        streaming: state.streams.can_stream(),
        upgrades: state.fetcher.can_upgrade(),
        song_pages: true,
        top_songs: true,
        play_details: true,
        imports: true,
        listening: true,
        years: true,
        changes: true,
    })
}
