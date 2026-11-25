//! How much room what the server caches may take, and for how long.
//! Administrators only. See docs/persistence.md.

use axum::Json;
use axum::extract::State;

use super::auth::{Admin, refusal};
use super::error::ApiError;
use crate::AppState;
use crate::limits::{LimitsError, Settings};

impl From<LimitsError> for ApiError {
    fn from(error: LimitsError) -> Self {
        match error {
            LimitsError::Invalid(why) => Self::BadRequest(why),
            LimitsError::Refused(outcome) => refusal(outcome),
            LimitsError::Database(error) => error.into(),
        }
    }
}

pub async fn show(State(state): State<AppState>, _: Admin) -> Json<Settings> {
    Json(state.limits.get())
}

/// Sets all four limits; housekeeping holds to them from its next run,
/// which this brings forward.
pub async fn update(
    State(state): State<AppState>,
    Admin(session): Admin,
    Json(settings): Json<Settings>,
) -> Result<Json<Settings>, ApiError> {
    let settings = state.limits.update(session.user.id, settings).await?;
    state.housekeeping.soon();
    Ok(Json(settings))
}
