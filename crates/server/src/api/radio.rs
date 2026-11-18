//! Radio: songs like a song, an album, an artist or a playlist, a batch at
//! a time.

use std::collections::HashSet;

use axum::extract::State;
use axum::{Extension, Json};
use serde::Deserialize;
use uuid::Uuid;

use super::Items;
use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::radio::{self, RadioError, RadioItem, Seed};

/// Songs in a batch unless asked otherwise, and at most.
const DEFAULT_COUNT: usize = 25;
const MOST_AT_ONCE: usize = 50;
/// Songs the app may ask to leave out at most: those queued and played
/// lately.
const MOST_LEFT_OUT: usize = 500;

#[derive(Debug, Deserialize)]
pub struct RadioRequest {
    seed: Seed,
    /// Catalog tracks or MusicBrainz recordings not to play: those queued
    /// already, or played this time round.
    #[serde(default)]
    exclude: Vec<Uuid>,
    #[serde(default)]
    count: Option<usize>,
}

impl From<RadioError> for ApiError {
    fn from(error: RadioError) -> Self {
        match error {
            RadioError::NoPlaylist => Self::NotFound("playlist"),
            RadioError::Unavailable(reason) => Self::RadioUnavailable(reason),
            RadioError::Database(error) => Self::Database(error),
        }
    }
}

/// The next songs of a station. Nothing is added to anyone's library: songs
/// not in the catalog come as upcoming ones, to stream with `?radio=true`.
pub async fn radio(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Json(request): Json<RadioRequest>,
) -> Result<Json<Items<RadioItem>>, ApiError> {
    let count = request.count.unwrap_or(DEFAULT_COUNT);
    if !(1..=MOST_AT_ONCE).contains(&count) {
        return Err(ApiError::BadRequest(format!(
            "count is from 1 to {MOST_AT_ONCE}"
        )));
    }
    if request.exclude.len() > MOST_LEFT_OUT {
        return Err(ApiError::BadRequest(format!(
            "at most {MOST_LEFT_OUT} songs can be left out"
        )));
    }
    let exclude: HashSet<Uuid> = request.exclude.into_iter().collect();
    let items = radio::batch(&state, session.user.id, &request.seed, &exclude, count).await?;
    Ok(Json(Items { items }))
}
