//! What the signed-in person has listened to.

use axum::extract::{Query, State};
use axum::{Extension, Json};
use serde::{Deserialize, Serialize};

use super::Items;
use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::plays::{self, Play, PlayError, RecentPlay};

impl From<PlayError> for ApiError {
    fn from(error: PlayError) -> Self {
        match error {
            PlayError::TooMany | PlayError::Impossible => Self::BadRequest(error.to_string()),
            PlayError::Database(error) => error.into(),
        }
    }
}

#[derive(Debug, Deserialize)]
pub struct Plays {
    plays: Vec<Play>,
}

#[derive(Debug, Serialize)]
pub struct Recorded {
    /// Plays newly recorded: not counting ones already known, or of tracks
    /// that are gone.
    recorded: u32,
}

/// Records plays, possibly made a while ago while the app was offline.
/// Sending the same play again changes nothing.
pub async fn record(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Json(request): Json<Plays>,
) -> Result<Json<Recorded>, ApiError> {
    let recorded = plays::record(&state.db, session.user.id, &request.plays).await?;
    Ok(Json(Recorded { recorded }))
}

#[derive(Debug, Deserialize)]
pub struct RecentQuery {
    limit: Option<u32>,
}

pub async fn recent(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Query(query): Query<RecentQuery>,
) -> Result<Json<Items<RecentPlay>>, ApiError> {
    let limit = query.limit.unwrap_or(50).clamp(1, 500);
    let items = plays::recent(&state.db, session.user.id, limit).await?;
    Ok(Json(Items { items }))
}
