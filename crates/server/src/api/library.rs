//! Scanning the music folder, and streaming audio from it and from the
//! server's own audio folder.

use std::sync::Arc;

use axum::Json;
use axum::body::Body;
use axum::extract::{Path, Request, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use mime::Mime;
use tower::ServiceExt;
use tower_http::services::ServeFile;
use uuid::Uuid;

use super::auth::Admin;
use super::error::ApiError;
use crate::AppState;
use crate::catalog::store;
use crate::local::{self, LocalLibrary, ScanStatus};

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

/// Streams the best available rendition of a track.
///
/// Supports `Range` requests, so players can seek and resume.
pub async fn stream_track(
    State(state): State<AppState>,
    Path(id): Path<Uuid>,
    request: Request,
) -> Result<Response, ApiError> {
    let Some(source) = store::best_source(&state.db, id).await? else {
        return Err(if store::track_exists(&state.db, id).await? {
            ApiError::NoAudio
        } else {
            ApiError::NotFound("track")
        });
    };

    // Files in the music folder are the `local` provider's. Every other
    // provider's audio was fetched into the server's own folder.
    let path = if source.provider == local::PROVIDER {
        state
            .local
            .as_ref()
            .and_then(|library| library.path_of(&source.provider_ref))
    } else {
        state.audio.path_of(&source.provider_ref)
    }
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
    Ok(response.map(Body::new))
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
