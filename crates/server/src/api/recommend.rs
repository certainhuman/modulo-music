//! Albums the signed-in person may like.

use axum::extract::State;
use axum::{Extension, Json};

use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::discover::{self, Recommendations};

pub async fn recommendations(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
) -> Result<Json<Recommendations>, ApiError> {
    Ok(Json(discover::recommend(&state.db, session.user.id).await?))
}
