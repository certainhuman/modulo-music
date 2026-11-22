//! Setting up where audio is fetched from. Administrators only.

use axum::Json;
use axum::extract::{Path, State};
use serde::Deserialize;
use serde_json::{Map, Value};

use super::Items;
use super::auth::{Admin, refusal};
use super::error::ApiError;
use crate::AppState;
use crate::sources::{CheckResult, SettingsError, SourceView};

impl From<SettingsError> for ApiError {
    fn from(error: SettingsError) -> Self {
        match error {
            SettingsError::UnknownSource => Self::NotFound("source"),
            SettingsError::Invalid(why) => Self::BadRequest(why),
            SettingsError::Refused(outcome) => refusal(outcome),
            SettingsError::Database(error) => error.into(),
        }
    }
}

pub async fn list(
    State(state): State<AppState>,
    _: Admin,
) -> Result<Json<Items<SourceView>>, ApiError> {
    Ok(Json(Items {
        items: state.sources.list().await?,
    }))
}

#[derive(Debug, Deserialize)]
pub struct Change {
    enabled: Option<bool>,
    /// Settings to change: a string sets one, `null` clears it.
    settings: Option<Map<String, Value>>,
}

pub async fn update(
    State(state): State<AppState>,
    Admin(session): Admin,
    Path(key): Path<String>,
    Json(change): Json<Change>,
) -> Result<Json<SourceView>, ApiError> {
    let view = state
        .sources
        .update(
            session.user.id,
            &key,
            change.enabled,
            change.settings.as_ref(),
        )
        .await?;
    Ok(Json(view))
}

#[derive(Debug, Deserialize)]
pub struct Order {
    keys: Vec<String>,
}

pub async fn reorder(
    State(state): State<AppState>,
    Admin(session): Admin,
    Json(order): Json<Order>,
) -> Result<Json<Items<SourceView>>, ApiError> {
    state.sources.reorder(session.user.id, &order.keys).await?;
    Ok(Json(Items {
        items: state.sources.list().await?,
    }))
}

/// Tries a source as it is set up, and says how that went.
pub async fn check(
    State(state): State<AppState>,
    _: Admin,
    Path(key): Path<String>,
) -> Result<Json<CheckResult>, ApiError> {
    Ok(Json(state.sources.check(&key).await?))
}
