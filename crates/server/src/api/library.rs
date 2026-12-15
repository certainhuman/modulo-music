//! Scanning the music folder, and streaming audio from it and from the
//! server's own audio folder.

use std::sync::Arc;

use axum::Json;
use axum::body::Body;
use axum::extract::{Path, Query, Request, State};
use axum::http::header::{CACHE_CONTROL, CONTENT_RANGE, CONTENT_TYPE, ETAG, IF_NONE_MATCH, RANGE};
use axum::http::{HeaderMap, HeaderName, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use mime::Mime;
use serde::Deserialize;
use tower::ServiceExt;
use tower_http::services::ServeFile;
use uuid::Uuid;

use super::auth::Admin;
use super::error::ApiError;
use crate::AppState;
use crate::catalog::{Track, store};
use crate::fetch::Wanted;
use crate::local::{LocalLibrary, ScanStatus};
use crate::loudness::LoudnessStatus;
use crate::source_fetch::Answer;
use crate::source_levels::{SourceLevels, SourceLevelsState};
use crate::storage::rendition_file;
use crate::stream::{Found, PASSED_ON, StreamKey};

fn local_library(state: &AppState) -> Result<&Arc<LocalLibrary>, ApiError> {
    state.local.as_ref().ok_or(ApiError::LocalFilesDisabled)
}

/// Whether a scan is running, and how the last one went. Administrators
/// only, as it names files and folders on the server.
pub async fn scan_status(
    State(state): State<AppState>,
    _: Admin,
) -> Result<Json<ScanStatus>, ApiError> {
    Ok(Json(local_library(&state)?.status()))
}

/// Starts a scan of the music folder in the background. Asking again while
/// one is running changes nothing. Administrators only.
pub async fn start_scan(State(state): State<AppState>, _: Admin) -> Result<Response, ApiError> {
    let library = local_library(&state)?;
    library.start_scan();
    Ok((StatusCode::ACCEPTED, Json(library.status())).into_response())
}

/// How far measuring the loudness of the library's audio has got.
pub async fn loudness_status(
    State(state): State<AppState>,
) -> Result<Json<LoudnessStatus>, ApiError> {
    Ok(Json(state.loudness.status().await?))
}

/// Names the rendition a stream is of, so a client that saves it knows
/// which it has.
const RENDITION_HEADER: HeaderName = HeaderName::from_static("x-modulo-rendition");
/// The bitrate a stream was converted to, when it was.
const KBPS_HEADER: HeaderName = HeaderName::from_static("x-modulo-kbps");

#[derive(Debug, Deserialize)]
pub struct StreamQuery {
    /// A particular rendition, rather than the best.
    rendition: Option<Uuid>,
    /// Played by radio: see [`Keeping`].
    #[serde(default)]
    radio: bool,
    /// The most kbps the connection carries: see [`stream_by_id`].
    max_kbps: Option<u32>,
}

/// Whether the server keeps its own copy of a track it streams from a
/// source.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Keeping {
    /// Always: someone chose to play it.
    Always,
    /// Only if someone has it among their favorites or on an album in
    /// their library: radio plays a great many songs, most heard once.
    IfWanted,
}

impl Keeping {
    pub fn for_radio(radio: bool) -> Self {
        if radio { Self::IfWanted } else { Self::Always }
    }
}

/// Streams the best available rendition of a track, or the one asked for.
///
/// Supports `Range` requests, so players can seek and downloads can resume.
/// A download that resumes should ask for the rendition it began with: the
/// best one can change in between, and a rendition can go, which then
/// answers 404 with the message "no such rendition".
///
/// `?max_kbps=` sends a rendition well over that many kbps converted to
/// Opus: see [`stream_by_id`].
pub async fn stream_track(
    State(state): State<AppState>,
    Path(id): Path<Uuid>,
    Query(query): Query<StreamQuery>,
    request: Request,
) -> Result<Response, ApiError> {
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

/// Streams track `id`: the rendition asked for, or else the best; or, with
/// none at all, from a source that can stream it. The best, where it is
/// the copy kept of a song that streamed lately, is sent from the download
/// that streamed while that lasts.
///
/// With a `ceiling`, in kbps, a rendition of the server's own well over it
/// is sent converted to Opus at 192 or 96 kbps, the highest under the
/// ceiling, as [`crate::transcode`] says; its answer then says so in
/// `X-Modulo-Kbps`. What streams from a source is sent as it comes.
pub async fn stream_by_id(
    state: &AppState,
    id: Uuid,
    asked: Option<Uuid>,
    keeping: Keeping,
    ceiling: Option<u32>,
    request: Request,
) -> Result<Response, ApiError> {
    let chosen = match asked {
        Some(rendition) => store::rendition_of_track(&state.db, id, rendition).await?,
        None => store::best_rendition(&state.db, id).await?,
    };
    let Some((rendition, source)) = chosen else {
        // No audio of its own: streamed from a source, if one can.
        if asked.is_none()
            && state.streams.can_stream()
            && let Some(track) = store::get_track(&state.db, id).await?
        {
            return stream_from_source(state, &track, keeping, request).await;
        }
        return Err(if !store::track_exists(&state.db, id).await? {
            ApiError::NotFound("track")
        } else if asked.is_some() {
            ApiError::NotFound("rendition")
        } else {
            ApiError::NoAudio
        });
    };

    // The copy kept of a song that streamed is another file than the
    // download it was made from, and a player that began with the download
    // is still asking for it, a part at a time, when the copy is made. For
    // as long as the download lasts, whoever asks for the best audio is
    // answered from it, so that no part of one file follows a part of the
    // other; the copy takes over once nobody has read the download for a
    // while.
    if asked.is_none()
        && let Some(origin) = store::rendition_origin(&state.db, rendition.id).await?
        && let Some(download) = state
            .source_fetches
            .finished(&SourceLevels::key_of_rendition(
                &rendition.provider,
                &origin,
            ))
    {
        let range = request.headers().get(RANGE);
        if let Ok(Answer::Response(response)) = download.answer(range, range.is_some()).await {
            return Ok(response);
        }
    }

    let path = rendition_file(
        state.local.as_deref(),
        &state.audio,
        &source.provider,
        &source.provider_ref,
    )
    .ok_or(ApiError::NoAudio)?;

    let converted = match ceiling.and_then(|ceiling| crate::transcode::target(&rendition, ceiling))
    {
        Some(kbps) => state
            .transcodes
            .get(rendition.id, kbps, &path)
            .await
            .map(|file| (file, kbps)),
        None => None,
    };
    let (path, content_type) = match &converted {
        Some((file, _)) => (
            file.clone(),
            "audio/webm"
                .parse()
                .unwrap_or(mime::APPLICATION_OCTET_STREAM),
        ),
        None => (path.clone(), content_type(&path)),
    };
    let response = match ServeFile::new_with_mime(&path, &content_type)
        .oneshot(request)
        .await
    {
        Ok(response) => response,
        Err(never) => match never {},
    };
    if response.status() == StatusCode::NOT_FOUND {
        // The index says the file exists, but it has gone: from the music
        // folder since the last scan, or from the audio folder by hand.
        tracing::warn!(file = %path.display(), "file for a rendition is missing");
        return Err(ApiError::NoAudio);
    }
    let mut response = response.map(Body::new);
    if let Ok(value) = HeaderValue::from_str(&rendition.id.to_string()) {
        response.headers_mut().insert(RENDITION_HEADER, value);
    }
    if let Some((_, kbps)) = converted {
        response
            .headers_mut()
            .insert(KBPS_HEADER, HeaderValue::from(kbps));
    }
    Ok(response)
}

/// Streams a track the server has no audio for from a source that can, and
/// has the server keep its own copy of it, as `keeping` says.
///
/// The song is downloaded from the source once, whoever asks for it (see
/// [`crate::source_fetch`]): this answers from that download as it arrives,
/// the download is decoded for the song's loudness and levels, and the copy
/// kept is made from it.
pub async fn stream_from_source(
    state: &AppState,
    track: &Track,
    keeping: Keeping,
    request: Request,
) -> Result<Response, ApiError> {
    let fetcher = state.streams.fetcher().ok_or(ApiError::NoAudio)?;
    let wanted = fetcher.wanted(track.clone()).await?;
    let key = StreamKey::of_track(track);
    if let Some(source) = store::track_source(&state.db, track.id).await? {
        state.streams.pin(
            key,
            crate::links::exact_candidate(&source, &track.title, track.duration_ms),
        );
    }
    let asked_for_part = request.headers().contains_key(RANGE);
    let range = request.headers().get(RANGE).cloned();
    let started = std::time::Instant::now();

    let found = state
        .streams
        .resolve(key, &wanted)
        .await
        .map_err(ApiError::StreamFailed)?;
    let download = state.source_fetches.fetch(
        Arc::clone(&state.streams),
        key,
        wanted.clone(),
        found.clone(),
    );
    let answer = download
        .answer(range.as_ref(), asked_for_part)
        .await
        .map_err(ApiError::StreamFailed)?;
    tracing::debug!(
        title = %track.title,
        range = ?range,
        ready_after_ms = started.elapsed().as_millis() as u64,
        "streaming a track from its source"
    );

    let keep = match keeping {
        Keeping::Always => true,
        Keeping::IfWanted => store::wanted_by_anyone(&state.db, track.id).await?,
    };
    if keep {
        state.streams.keep(track.id, &found).await;
    }
    match answer {
        Answer::Response(response) => Ok(response),
        Answer::Far(bytes) => {
            let range = bytes
                .and_then(|bytes| HeaderValue::from_str(&bytes).ok())
                .or(range);
            relay(state, key, &wanted, found, range, asked_for_part).await
        }
    }
}

/// Relays `range` of a stream straight from its source, for a client that
/// asked far ahead of what the download has.
async fn relay(
    state: &AppState,
    key: StreamKey,
    wanted: &Wanted,
    mut found: Found,
    range: Option<HeaderValue>,
    asked_for_part: bool,
) -> Result<Response, ApiError> {
    // The source is always asked for a range: YouTube sends a file asked
    // for without one at a crawl. A request for all of it gets all of it.
    let range = range.unwrap_or(HeaderValue::from_static("bytes=0-"));
    let mut upstream = state
        .streams
        .open(&found, Some(&range))
        .await
        .map_err(ApiError::StreamFailed)?;
    if matches!(upstream.status().as_u16(), 403 | 410) {
        // The address has expired or been refused: find it again, once.
        state.streams.refused(key, &found);
        found = state
            .streams
            .resolve(key, wanted)
            .await
            .map_err(ApiError::StreamFailed)?;
        upstream = state
            .streams
            .open(&found, Some(&range))
            .await
            .map_err(ApiError::StreamFailed)?;
    }
    let mut status = upstream.status().as_u16();
    if !(upstream.status().is_success() || status == 416) {
        return Err(ApiError::StreamFailed(format!(
            "The source of the stream answered with HTTP {status}."
        )));
    }
    if !asked_for_part && status == 206 {
        // The part asked for in its place was the whole.
        status = 200;
    }
    let mut response = Response::builder().status(status);
    for name in PASSED_ON {
        if !asked_for_part && name == CONTENT_RANGE {
            continue;
        }
        if let Some(value) = upstream.headers().get(&name) {
            response = response.header(name.as_str(), value.as_bytes());
        }
    }
    response
        .header(STREAMED_HEADER, "true")
        .body(Body::from_stream(state.streams.body_of(upstream)))
        .map_err(|error| ApiError::Internal(error.to_string()))
}

/// Names the stream levels came from, when they are not a rendition's own.
const LEVELS_SOURCE_HEADER: HeaderName = HeaderName::from_static("x-modulo-levels-source");

/// What levels in format 2 are sent as, which says they are worth
/// compressing: see `compress_text` in `api/mod.rs`.
pub const LEVELS_CONTENT_TYPE: &str = "application/vnd.modulo.levels";

#[derive(Debug, Deserialize)]
pub struct LevelsQuery {
    /// A particular rendition, rather than the best.
    rendition: Option<Uuid>,
    /// The format the player reads: 2, or the one before it when not said,
    /// as players made before format 2 do not say.
    format: Option<u8>,
    /// Whether the player can draw from the levels of what has arrived of
    /// a song still downloading from its source, and asks again for the
    /// rest: players made before take any levels sent for all of them.
    #[serde(default)]
    partial: bool,
}

/// How the levels asked for are to be sent.
#[derive(Clone, Copy)]
struct LevelsFormat {
    /// Format 2, rather than the one before.
    rich: bool,
}

impl LevelsFormat {
    fn bytes(self, levels: &modulo_core::levels::Levels) -> Vec<u8> {
        if self.rich {
            levels.to_bytes()
        } else {
            levels.to_legacy_bytes()
        }
    }

    /// Marks `tag` as for this format, so that neither is taken for the
    /// other by a cache.
    fn tagged(self, tag: &str) -> String {
        if self.rich {
            format!("\"{tag}-2\"")
        } else {
            format!("\"{tag}\"")
        }
    }
}

/// How loud the track is from moment to moment, band by band, for drawing
/// what moves with it: the levels of the rendition asked for, or of the
/// best one, or of the source it streams from. 404 `levels_pending` while
/// they are being worked out, and `no_levels` when they cannot be. A player
/// that asks for `partial` is sent, meanwhile, those of what has arrived of
/// a song still downloading from its source, marked as such.
///
/// With `format=2` they are as [`modulo_core::levels::Levels::to_bytes`]
/// writes them; without, as players made before read them. Levels kept from
/// the analysis before are sent as they are, in the old format whatever is
/// asked for, unless the rendition can be measured again right away: then
/// one who asked for format 2 is told they are pending, and has them in a
/// moment.
pub async fn track_levels(
    State(state): State<AppState>,
    Path(id): Path<Uuid>,
    Query(query): Query<LevelsQuery>,
    headers: HeaderMap,
) -> Result<Response, ApiError> {
    let chosen = match query.rendition {
        Some(rendition) => store::rendition_of_track(&state.db, id, rendition).await?,
        None => store::best_rendition(&state.db, id).await?,
    };
    let format = LevelsFormat {
        rich: query.format.is_some_and(|format| format >= 2),
    };
    if let Some((rendition, _)) = chosen {
        if let Some(stored) = store::rendition_levels(&state.db, rendition.id).await? {
            let tag = format!("{}-{}", rendition.id.simple(), stored.measured_at);
            let named = (RENDITION_HEADER, rendition.id.to_string());
            if stored.version >= modulo_core::levels::ANALYSIS_VERSION {
                return Ok(levels_answer(
                    &headers,
                    format.rich,
                    &format.tagged(&tag),
                    (named.0, &named.1),
                    || format.bytes(&stored.levels),
                ));
            }
            // By the analysis before: measured again now for one who can
            // read better, and sent as they are otherwise.
            if format.rich && state.loudness.sooner(rendition.id) {
                return Err(ApiError::LevelsPending);
            }
            let levels = &stored.levels;
            return Ok(levels_answer(
                &headers,
                false,
                &format!("\"{tag}\""),
                (named.0, &named.1),
                || modulo_core::levels::legacy_bytes(levels.frame_ms, levels.bands, &levels.values),
            ));
        }
        // Not measured yet: the stream it was kept from may have them.
        if let Some(origin) = store::rendition_origin(&state.db, rendition.id).await? {
            let name = SourceLevels::key_of_rendition(&rendition.provider, &origin);
            if let SourceLevelsState::Ready(levels) = state.source_fetches.levels().get(&name) {
                return Ok(source_answer(&headers, format, &levels, &name));
            }
            if query.partial
                && let Some(levels) = state.source_fetches.levels_so_far(&name).await
            {
                return Ok(partial_answer(format, &levels, &name));
            }
        }
        return Err(
            if store::rendition_levels_failed(&state.db, rendition.id).await? {
                ApiError::NoLevels
            } else {
                ApiError::LevelsPending
            },
        );
    }
    let Some(track) = store::get_track(&state.db, id).await? else {
        return Err(ApiError::NotFound("track"));
    };
    if query.rendition.is_some() {
        return Err(ApiError::NotFound("rendition"));
    }

    // No audio of its own: the levels of what it streams from.
    let key = StreamKey::of_track(&track);
    let Some(found) = state.streams.found_now(key) else {
        // Not streaming yet, as when asked for at the moment it starts.
        return Err(
            if state.streams.can_stream() && !state.streams.lookup_failed(key) {
                ApiError::LevelsPending
            } else {
                ApiError::NoLevels
            },
        );
    };
    let name = SourceLevels::key_of(&found);
    match state.source_fetches.levels().get(&name) {
        SourceLevelsState::Ready(levels) => Ok(source_answer(&headers, format, &levels, &name)),
        SourceLevelsState::Working => match query.partial {
            true => match state.source_fetches.levels_so_far(&name).await {
                Some(levels) => Ok(partial_answer(format, &levels, &name)),
                None => Err(ApiError::LevelsPending),
            },
            false => Err(ApiError::LevelsPending),
        },
        // A copy the server is keeping brings levels of its own.
        SourceLevelsState::Failed if state.streams.is_kept(track.id) => {
            Err(ApiError::LevelsPending)
        }
        SourceLevelsState::Failed => Err(ApiError::NoLevels),
        // Nothing has asked for the stream yet: it is downloaded, and its
        // levels worked out, as if it had.
        SourceLevelsState::Unknown => {
            if let Some(fetcher) = state.streams.fetcher() {
                let wanted = fetcher.wanted(track.clone()).await?;
                state
                    .source_fetches
                    .fetch(Arc::clone(&state.streams), key, wanted, found);
            }
            Err(ApiError::LevelsPending)
        }
    }
}

fn source_answer(
    headers: &HeaderMap,
    format: LevelsFormat,
    levels: &modulo_core::levels::Levels,
    name: &str,
) -> Response {
    // Levels worked out from a stream do not change while they are kept.
    let tag = format.tagged(&name.replace('"', ""));
    levels_answer(
        headers,
        format.rich,
        &tag,
        (LEVELS_SOURCE_HEADER, name),
        || format.bytes(levels),
    )
}

/// Says that levels are of only what has arrived of a song so far: the
/// player draws from them and asks again for the rest.
pub const LEVELS_PARTIAL_HEADER: HeaderName = HeaderName::from_static("x-modulo-levels-partial");

/// The levels of what has arrived of the stream called `name`, which change
/// as more does: never kept by a cache, nor tagged.
fn partial_answer(
    format: LevelsFormat,
    levels: &modulo_core::levels::Levels,
    name: &str,
) -> Response {
    let mut response = (
        [(
            CONTENT_TYPE,
            HeaderValue::from_static(if format.rich {
                LEVELS_CONTENT_TYPE
            } else {
                "application/octet-stream"
            }),
        )],
        format.bytes(levels),
    )
        .into_response();
    let headers = response.headers_mut();
    headers.insert(CACHE_CONTROL, HeaderValue::from_static("no-store"));
    headers.insert(LEVELS_PARTIAL_HEADER, HeaderValue::from_static("true"));
    if let Ok(value) = HeaderValue::from_str(name) {
        headers.insert(LEVELS_SOURCE_HEADER, value);
    }
    response
}

/// The levels as `bytes` makes them, or 304 if the client has them already.
/// Those in format 2 (`rich`) are named as such, and compressed on the way.
fn levels_answer(
    headers: &HeaderMap,
    rich: bool,
    tag: &str,
    (header, value): (HeaderName, &str),
    bytes: impl FnOnce() -> Vec<u8>,
) -> Response {
    let has_them = headers
        .get(IF_NONE_MATCH)
        .and_then(|value| value.to_str().ok())
        .is_some_and(|tags| {
            tags.split(',')
                .any(|asked| asked.trim().trim_start_matches("W/") == tag)
        });
    let mut response = if has_them {
        StatusCode::NOT_MODIFIED.into_response()
    } else {
        (
            [(
                CONTENT_TYPE,
                HeaderValue::from_static(if rich {
                    LEVELS_CONTENT_TYPE
                } else {
                    "application/octet-stream"
                }),
            )],
            bytes(),
        )
            .into_response()
    };
    let response_headers = response.headers_mut();
    response_headers.insert(CACHE_CONTROL, HeaderValue::from_static("private, no-cache"));
    if let Ok(tag) = HeaderValue::from_str(tag) {
        response_headers.insert(ETAG, tag);
    }
    if let Ok(value) = HeaderValue::from_str(value) {
        response_headers.insert(header, value);
    }
    response
}

/// Says that a response is streamed from a source, not the server's own.
const STREAMED_HEADER: HeaderName = HeaderName::from_static("x-modulo-streamed");

/// The media type for an audio file, chosen by its extension.
///
/// Spelled out here so players get the registered types: guessing libraries
/// answer `audio/m4a` for `.m4a`, for example, where `audio/mp4` is standard.
fn content_type(path: &std::path::Path) -> Mime {
    let extension = path
        .extension()
        .and_then(|extension| extension.to_str())
        .unwrap_or_default()
        .to_ascii_lowercase();
    let media_type = match extension.as_str() {
        "mp3" => "audio/mpeg",
        "flac" => "audio/flac",
        "m4a" | "mp4" => "audio/mp4",
        "aac" => "audio/aac",
        "ogg" | "oga" | "opus" => "audio/ogg",
        "wav" => "audio/wav",
        "aif" | "aiff" => "audio/aiff",
        "ape" => "audio/x-ape",
        "wv" => "audio/x-wavpack",
        "mpc" => "audio/x-musepack",
        _ => "application/octet-stream",
    };
    media_type.parse().unwrap_or(mime::APPLICATION_OCTET_STREAM)
}

#[cfg(test)]
mod tests {
    use std::path::Path;

    use super::content_type;

    #[test]
    fn audio_files_get_registered_media_types() {
        assert_eq!(content_type(Path::new("a/song.MP3")), "audio/mpeg");
        assert_eq!(content_type(Path::new("song.m4a")), "audio/mp4");
        assert_eq!(content_type(Path::new("song.flac")), "audio/flac");
        assert_eq!(content_type(Path::new("song.opus")), "audio/ogg");
        assert_eq!(content_type(Path::new("song")), "application/octet-stream");
    }
}
