//! What the signed-in person has listened to.

use axum::extract::{Query, State};
use axum::{Extension, Json};
use serde::Deserialize;

use super::Items;
use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::plays::{self, Play, PlayError, RecentPlay, Recorded, Skip};

impl From<PlayError> for ApiError {
    fn from(error: PlayError) -> Self {
        match error {
            PlayError::TooMany => Self::BadRequest(error.to_string()),
            PlayError::Database(error) => error.into(),
        }
    }
}

#[derive(Debug, Deserialize)]
pub struct Plays {
    #[serde(default)]
    plays: Vec<Play>,
    /// Songs left before they counted as played.
    #[serde(default)]
    skips: Vec<Skip>,
}

/// Records plays and skips, possibly made a while ago while the app was
/// offline. A play sent again is counted once, and adds what it says that
/// the first did not: how much more was heard, and how it ended.
pub async fn record(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Json(request): Json<Plays>,
) -> Result<Json<Recorded>, ApiError> {
    let recorded = plays::record_from(
        &state.db,
        session.user.id,
        Some(session.id),
        &request.plays,
        &request.skips,
    )
    .await?;
    Ok(Json(recorded))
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
