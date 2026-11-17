//! Scanning the music folder, and streaming audio from it and from the
//! server's own audio folder.

use std::sync::Arc;

use axum::Json;
use axum::body::Body;
use axum::extract::{Path, Query, Request, State};
use axum::http::{HeaderName, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use mime::Mime;
use serde::Deserialize;
use tower::ServiceExt;
use tower_http::services::ServeFile;
use uuid::Uuid;

use super::auth::Admin;
use super::error::ApiError;
use crate::AppState;
use crate::catalog::store;
use crate::local::{LocalLibrary, ScanStatus};
use crate::loudness::LoudnessStatus;
use crate::storage::rendition_file;

fn local_library(state: &AppState) -> Result<&Arc<LocalLibrary>, ApiError> {
    state.local.as_ref().ok_or(ApiError::LocalFilesDisabled)
}

pub async fn scan_status(State(state): State<AppState>) -> Result<Json<ScanStatus>, ApiError> {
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

#[derive(Debug, Deserialize)]
pub struct StreamQuery {
    /// A particular rendition, rather than the best.
    rendition: Option<Uuid>,
}

/// Streams the best available rendition of a track, or the one asked for.
///
/// Supports `Range` requests, so players can seek and downloads can resume.
/// A download that resumes should ask for the rendition it began with: the
/// best one can change in between, and a rendition can go, which then
/// answers 404 with the message "no such rendition".
pub async fn stream_track(
    State(state): State<AppState>,
    Path(id): Path<Uuid>,
    Query(query): Query<StreamQuery>,
    request: Request,
) -> Result<Response, ApiError> {
    let chosen = match query.rendition {
        Some(rendition) => store::rendition_of_track(&state.db, id, rendition).await?,
        None => store::best_rendition(&state.db, id).await?,
    };
    let Some((rendition, source)) = chosen else {
        return Err(if !store::track_exists(&state.db, id).await? {
            ApiError::NotFound("track")
        } else if query.rendition.is_some() {
            ApiError::NotFound("rendition")
        } else {
            ApiError::NoAudio
        });
    };

    let path = rendition_file(
        state.local.as_deref(),
        &state.audio,
        &source.provider,
        &source.provider_ref,
    )
    .ok_or(ApiError::NoAudio)?;

    let content_type = content_type(&path);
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
    Ok(response)
}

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
