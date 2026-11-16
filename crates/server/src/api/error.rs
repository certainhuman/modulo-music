use axum::Json;
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use serde_json::json;

use crate::catalog::import::ImportError;
use crate::musicbrainz;

/// Everything a handler can fail with. Rendered as
/// `{"error": {"code": "...", "message": "..."}}`.
#[derive(Debug, thiserror::Error)]
pub enum ApiError {
    #[error("{0}")]
    BadRequest(String),
    #[error("no such {0} in the catalog")]
    NotFound(&'static str),
    #[error("no audio is available for this track")]
    NoAudio,
    #[error("no music folder is configured (set MODULO_MUSIC_DIR)")]
    LocalFilesDisabled,
    #[error(transparent)]
    Import(#[from] ImportError),
    #[error(transparent)]
    MusicBrainz(#[from] musicbrainz::Error),
    #[error("internal error")]
    Database(#[from] sqlx::Error),
}

impl ApiError {
    fn status_and_code(&self) -> (StatusCode, &'static str) {
        match self {
            Self::BadRequest(_) => (StatusCode::BAD_REQUEST, "bad_request"),
            Self::NotFound(_) => (StatusCode::NOT_FOUND, "not_found"),
            Self::NoAudio => (StatusCode::NOT_FOUND, "no_audio"),
            Self::LocalFilesDisabled => (StatusCode::CONFLICT, "local_files_disabled"),
            Self::Import(ImportError::NoTrackList) => {
                (StatusCode::UNPROCESSABLE_ENTITY, "no_track_list")
            }
            Self::Import(ImportError::MusicBrainz(error)) | Self::MusicBrainz(error) => match error
            {
                musicbrainz::Error::NotFound => (StatusCode::NOT_FOUND, "musicbrainz_not_found"),
                musicbrainz::Error::Busy => (StatusCode::SERVICE_UNAVAILABLE, "musicbrainz_busy"),
                musicbrainz::Error::Status(_)
                | musicbrainz::Error::Transport(_)
                | musicbrainz::Error::Decode(_) => {
                    (StatusCode::BAD_GATEWAY, "musicbrainz_unavailable")
                }
            },
            Self::Import(ImportError::Database(_)) | Self::Database(_) => {
                (StatusCode::INTERNAL_SERVER_ERROR, "internal")
            }
        }
    }
}

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        let (status, code) = self.status_and_code();
        let message = match &self {
            // Database details stay in the log; everything else is safe to show.
            Self::Database(error) | Self::Import(ImportError::Database(error)) => {
                tracing::error!(%error, "database error while handling a request");
                "internal error".to_owned()
            }
            _ => {
                if status.is_server_error() {
                    tracing::warn!(error = %self, "upstream request failed");
                }
                self.to_string()
            }
        };
        let body = json!({ "error": { "code": code, "message": message } });
        (status, Json(body)).into_response()
    }
}
