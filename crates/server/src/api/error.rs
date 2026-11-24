use axum::Json;
use std::time::Duration;

use axum::http::header::{RETRY_AFTER, WWW_AUTHENTICATE};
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
    /// Said only to someone who knows the account's password.
    #[error("this account is disabled; ask an administrator to enable it")]
    AccountDisabled,
    /// A request signed in with the browser's cookie came without the header
    /// the web app sends, so it may come from another site's page.
    #[error("this request must come from the Modulo web app")]
    ClientHeaderRequired,
    /// Not for this account to do, for a reason given.
    #[error("{0}")]
    NotAllowed(&'static str),
    /// Too many wrong passwords from here lately. Holds how long to wait.
    #[error("too many attempts; try again in {}", in_words(*.0))]
    TooManyAttempts(Duration),
    #[error("no such {0}")]
    NotFound(&'static str),
    #[error("no audio is available for this track")]
    NoAudio,
    #[error("no picture of this was found")]
    NoArt,
    /// A picture could not be fetched; says why.
    #[error("{0}")]
    ArtUnavailable(String),
    #[error("no lyrics were found for this track")]
    NoLyrics,
    /// Its levels are being worked out: ask again in a few seconds.
    #[error("the levels of this audio are being worked out")]
    LevelsPending,
    #[error("no levels can be worked out for this audio")]
    NoLevels,
    /// Lyrics could not be looked up just now; says why.
    #[error("{0}")]
    LyricsUnavailable(String),
    #[error("no music folder is configured (set MODULO_MUSIC_DIR)")]
    LocalFilesDisabled,
    #[error(
        "no source of audio is set up on the server; an administrator can turn one on in Administration"
    )]
    FetchDisabled,
    #[error(
        "no source of better audio is set up on the server; an administrator can turn one on in Administration"
    )]
    UpgradesDisabled,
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
    /// A track could not be streamed from a source; says why. The code says
    /// what it was about.
    #[error("{0}")]
    StreamFailed(String),
    /// Radio found nothing, and could not ask ListenBrainz; says why.
    #[error("{0}")]
    RadioUnavailable(String),
    /// A link's page could not be read; says why.
    #[error("{0}")]
    LinkUnreadable(String),
    /// YouTube Music could not be searched; says why.
    #[error("{0}")]
    YoutubeMusicUnavailable(String),
    /// Nothing an album came from could be read again; says why.
    #[error("{0}")]
    RefreshFailed(String),
    /// Too much is being asked of the server at once, such as passwords
    /// to check: ask again in a moment.
    #[error("{0}")]
    Busy(String),
    #[error("internal error")]
    Database(#[from] sqlx::Error),
    /// Something went wrong that the caller cannot do anything about.
    #[error("internal error")]
    Internal(String),
}

impl From<HashError> for ApiError {
    fn from(error: HashError) -> Self {
        match error {
            HashError::Busy => Self::Busy(error.to_string()),
            HashError::Failed(_) => Self::Internal(error.to_string()),
        }
    }
}

impl ApiError {
    /// Something the server depends on failing is 503, never 502 or 504:
    /// Cloudflare, in front of many servers, puts its own page in place of
    /// a 502 or a 504, and the reason given here would be lost.
    fn status_and_code(&self) -> (StatusCode, &'static str) {
        match self {
            Self::BadRequest(_) => (StatusCode::BAD_REQUEST, "bad_request"),
            Self::Unauthorized => (StatusCode::UNAUTHORIZED, "unauthorized"),
            Self::InvalidCredentials => (StatusCode::UNAUTHORIZED, "invalid_credentials"),
            Self::Forbidden => (StatusCode::FORBIDDEN, "forbidden"),
            Self::AccountDisabled => (StatusCode::FORBIDDEN, "account_disabled"),
            Self::ClientHeaderRequired => (StatusCode::FORBIDDEN, "client_header_required"),
            Self::NotAllowed(_) => (StatusCode::FORBIDDEN, "not_allowed"),
            Self::TooManyAttempts(_) => (StatusCode::TOO_MANY_REQUESTS, "too_many_attempts"),
            Self::NotFound(_) => (StatusCode::NOT_FOUND, "not_found"),
            Self::NoAudio => (StatusCode::NOT_FOUND, "no_audio"),
            Self::NoArt => (StatusCode::NOT_FOUND, "no_art"),
            Self::ArtUnavailable(_) => (StatusCode::SERVICE_UNAVAILABLE, "art_unavailable"),
            Self::NoLyrics => (StatusCode::NOT_FOUND, "no_lyrics"),
            Self::LevelsPending => (StatusCode::NOT_FOUND, "levels_pending"),
            Self::NoLevels => (StatusCode::NOT_FOUND, "no_levels"),
            Self::LyricsUnavailable(_) => (StatusCode::SERVICE_UNAVAILABLE, "lyrics_unavailable"),
            Self::LocalFilesDisabled => (StatusCode::CONFLICT, "local_files_disabled"),
            Self::FetchDisabled => (StatusCode::CONFLICT, "fetch_disabled"),
            Self::UpgradesDisabled => (StatusCode::CONFLICT, "upgrades_disabled"),
            Self::StreamFailed(_) => (StatusCode::SERVICE_UNAVAILABLE, "stream_failed"),
            Self::RadioUnavailable(_) => (StatusCode::SERVICE_UNAVAILABLE, "radio_unavailable"),
            Self::LinkUnreadable(_) => (StatusCode::SERVICE_UNAVAILABLE, "link_unreadable"),
            Self::YoutubeMusicUnavailable(_) => {
                (StatusCode::SERVICE_UNAVAILABLE, "youtube_music_unavailable")
            }
            Self::RefreshFailed(_) => (StatusCode::SERVICE_UNAVAILABLE, "refresh_failed"),
            Self::Busy(_) => (StatusCode::SERVICE_UNAVAILABLE, "busy"),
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
                    (StatusCode::SERVICE_UNAVAILABLE, "musicbrainz_unavailable")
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
        if let Self::TooManyAttempts(wait) = self {
            response
                .headers_mut()
                .insert(RETRY_AFTER, HeaderValue::from(whole_seconds(wait)));
        }
        if matches!(self, Self::Unauthorized) {
            // Tells clients which kind of credentials this server expects.
            response
                .headers_mut()
                .insert(WWW_AUTHENTICATE, HeaderValue::from_static("Bearer"));
        }
        response
    }
}

/// A wait in whole seconds, rounded up, and at least one.
fn whole_seconds(wait: Duration) -> u64 {
    (wait.as_secs() + u64::from(wait.subsec_nanos() > 0)).max(1)
}

/// A wait as a person would say it: "1 second", "40 seconds", "4 minutes".
fn in_words(wait: Duration) -> String {
    let seconds = whole_seconds(wait);
    match seconds {
        1 => "1 second".to_owned(),
        2..120 => format!("{seconds} seconds"),
        _ => format!("{} minutes", seconds.div_ceil(60)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn waits_are_put_in_words() {
        assert_eq!(in_words(Duration::from_millis(300)), "1 second");
        assert_eq!(in_words(Duration::from_secs(64)), "64 seconds");
        assert_eq!(in_words(Duration::from_secs(900)), "15 minutes");
        assert_eq!(in_words(Duration::from_secs(181)), "4 minutes");
    }
}
