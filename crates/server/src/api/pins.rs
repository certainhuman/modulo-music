//! What the signed-in person has pinned to the sidebar. See `crate::pins`.

use axum::extract::State;
use axum::http::StatusCode;
use axum::{Extension, Json};
use serde::Deserialize;

use super::Items;
use super::changed;
use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::devices::Change;
use crate::pins::{self, Pin, PinError};

/// What is pinned, in order.
pub async fn list(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
) -> Result<Json<Items<Pin>>, ApiError> {
    let items = pins::list(&state.db, session.user.id).await?;
    Ok(Json(Items { items }))
}

#[derive(Debug, Deserialize)]
pub struct Pins {
    items: Vec<Pin>,
}

/// Pins what is sent, in its order, in place of what was pinned.
pub async fn replace(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Json(request): Json<Pins>,
) -> Result<StatusCode, ApiError> {
    match pins::replace(&state.db, session.user.id, &request.items).await {
        Ok(()) => {
            changed::own(&state, &session, Change::Pins);
            Ok(StatusCode::NO_CONTENT)
        }
        Err(PinError::Missing(noun)) => Err(ApiError::NotFound(noun)),
        Err(error @ PinError::TooMany) => Err(ApiError::BadRequest(error.to_string())),
        Err(PinError::Db(error)) => Err(error.into()),
    }
}
