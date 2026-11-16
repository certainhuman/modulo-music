use axum::Json;
use axum::http::header::WWW_AUTHENTICATE;
use axum::http::{HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use serde_json::json;

use crate::auth::password::HashError;
use crate::catalog::import::ImportError;
use crate::musicbrainz;

/// Everything a handler can fail with. Rendered as
/// `{"error": {"code": "...", "message": "..."}}`.
#[derive(Debug, thiserror::Error)]
pub enum ApiError {
    #[error("{0}")]
    BadRequest(String),
    /// The request carries no token, or one that is not signed in.
    #[error("sign in to use this server")]
    Unauthorized,
    #[error("the username or password is wrong")]
    InvalidCredentials,
    #[error("only an administrator can do this")]
    Forbidden,
    #[error("no such {0}")]
    NotFound(&'static str),
    #[error("no audio is available for this track")]
    NoAudio,
    #[error("no music folder is configured (set MODULO_MUSIC_DIR)")]
    LocalFilesDisabled,
    #[error("no source of audio is configured (set MODULO_YTDLP)")]
    FetchDisabled,
    /// The request is fine in itself but clashes with the server's state.
    #[error("{message}")]
    Conflict {
        code: &'static str,
        message: &'static str,
    },
    #[error(transparent)]
    Import(#[from] ImportError),
    #[error(transparent)]
    MusicBrainz(#[from] musicbrainz::Error),
    #[error("internal error")]
    Database(#[from] sqlx::Error),
    /// Something went wrong that the caller cannot do anything about.
    #[error("internal error")]
    Internal(String),
}

impl From<HashError> for ApiError {
    fn from(error: HashError) -> Self {
        Self::Internal(error.to_string())
    }
}

impl ApiError {
    fn status_and_code(&self) -> (StatusCode, &'static str) {
        match self {
            Self::BadRequest(_) => (StatusCode::BAD_REQUEST, "bad_request"),
            Self::Unauthorized => (StatusCode::UNAUTHORIZED, "unauthorized"),
            Self::InvalidCredentials => (StatusCode::UNAUTHORIZED, "invalid_credentials"),
            Self::Forbidden => (StatusCode::FORBIDDEN, "forbidden"),
            Self::NotFound(_) => (StatusCode::NOT_FOUND, "not_found"),
            Self::NoAudio => (StatusCode::NOT_FOUND, "no_audio"),
            Self::LocalFilesDisabled => (StatusCode::CONFLICT, "local_files_disabled"),
            Self::FetchDisabled => (StatusCode::CONFLICT, "fetch_disabled"),
            Self::Conflict { code, .. } => (StatusCode::CONFLICT, code),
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
            Self::Import(ImportError::Database(_)) | Self::Database(_) | Self::Internal(_) => {
                (StatusCode::INTERNAL_SERVER_ERROR, "internal")
            }
        }
    }
}

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        let (status, code) = self.status_and_code();
        let message = match &self {
            // Internal details stay in the log; everything else is safe to show.
            Self::Database(error) | Self::Import(ImportError::Database(error)) => {
                tracing::error!(%error, "database error while handling a request");
                "internal error".to_owned()
            }
            Self::Internal(detail) => {
                tracing::error!(%detail, "internal error while handling a request");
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
        let mut response = (status, Json(body)).into_response();
        if matches!(self, Self::Unauthorized) {
            // Tells clients which kind of credentials this server expects.
            response
                .headers_mut()
                .insert(WWW_AUTHENTICATE, HeaderValue::from_static("Bearer"));
        }
        response
    }
}
