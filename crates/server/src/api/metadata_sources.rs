//! Setting up where metadata, pictures and lyrics come from. Administrators
//! only.

use axum::Json;
use axum::extract::{Path, State};
use serde::Deserialize;
use serde_json::{Map, Value};

use super::Items;
use super::auth::Admin;
use super::error::ApiError;
use crate::AppState;
use crate::metadata_sources::ServiceView;
use crate::sources::CheckResult;

pub async fn list(
    State(state): State<AppState>,
    _: Admin,
) -> Result<Json<Items<ServiceView>>, ApiError> {
    Ok(Json(Items {
        items: state.metadata.list().await?,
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
) -> Result<Json<ServiceView>, ApiError> {
    let view = state
        .metadata
        .update(
            session.user.id,
            &key,
            change.enabled,
            change.settings.as_ref(),
        )
        .await?;
    Ok(Json(view))
}

/// Tries a service where it is set to answer, and says how that went.
pub async fn check(
    State(state): State<AppState>,
    _: Admin,
    Path(key): Path<String>,
) -> Result<Json<CheckResult>, ApiError> {
    Ok(Json(state.metadata.check(&key).await?))
}
