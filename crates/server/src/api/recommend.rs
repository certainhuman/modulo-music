//! Albums and songs for the signed-in person's Home.

use axum::extract::State;
use axum::{Extension, Json};

use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::discover::{self, Recommendations};
use crate::fetch::ytdlp;

pub async fn recommendations(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
) -> Result<Json<Recommendations>, ApiError> {
    let youtube_playback =
        state.links.can_read() && state.sources.is_enabled(ytdlp::PROVIDER).await?;
    Ok(Json(
        discover::recommend(&state.db, session.user.id, youtube_playback).await?,
    ))
}
