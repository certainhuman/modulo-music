//! Sending songs, albums and playlists to others on the server, and what
//! was sent to whoever is signed in.

use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::{Extension, Json};
use serde::Deserialize;
use serde_json::json;
use uuid::Uuid;

use super::Items;
use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::sends::{self, Kind, SendError, Sent};

impl From<SendError> for ApiError {
    fn from(error: SendError) -> Self {
        match error {
            SendError::NobodyToSendTo | SendError::TooMany | SendError::ToYourself => {
                Self::BadRequest(error.to_string())
            }
            SendError::NoSuchAccount => Self::NotFound("account"),
            SendError::NotFound(what) => Self::NotFound(what),
            SendError::NotAllowed(why) => Self::NotAllowed(why),
            SendError::Database(error) => error.into(),
        }
    }
}

#[derive(Debug, Deserialize)]
pub struct SendRequest {
    /// The accounts to send it to.
    to: Vec<Uuid>,
    kind: Kind,
    id: Uuid,
}

/// Sends a track, an album or a playlist of one's own to others, telling
/// each of their devices.
pub async fn send(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Json(request): Json<SendRequest>,
) -> Result<StatusCode, ApiError> {
    let sent = sends::send(
        &state.db,
        session.user.id,
        &request.to,
        request.kind,
        request.id,
    )
    .await?;
    for (id, to) in sent {
        if let Some(shown) = sends::received(&state.db, to, Some(id)).await?.pop() {
            let frame = json!({ "type": "sent", "send": shown }).to_string();
            state.devices.tell(to, &frame);
        }
    }
    Ok(StatusCode::NO_CONTENT)
}

/// What was sent to whoever is signed in, the newest first.
pub async fn received(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
) -> Result<Json<Items<Sent>>, ApiError> {
    let items = sends::received(&state.db, session.user.id, None).await?;
    Ok(Json(Items { items }))
}

/// Notes that something sent has been opened.
pub async fn seen(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    if sends::seen(&state.db, session.user.id, id).await? {
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(ApiError::NotFound("send"))
    }
}

/// Puts away something sent. What it was of goes from the server soon,
/// unless something else keeps it.
pub async fn dismiss(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    if sends::dismiss(&state.db, session.user.id, id).await? {
        state.housekeeping.soon();
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(ApiError::NotFound("send"))
    }
}
