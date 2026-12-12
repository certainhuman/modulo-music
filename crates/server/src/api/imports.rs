//! What the signed-in person brings in from another service's export.

use axum::extract::{Path, Query, State};
use axum::http::StatusCode;
use axum::{Extension, Json};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::Items;
use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::imports::{self, ImportOut, ListPiece, Missing, PlayIn, TakeError};

impl From<TakeError> for ApiError {
    fn from(error: TakeError) -> Self {
        match error {
            TakeError::NotFound => Self::NotFound("import"),
            TakeError::Finished => Self::Conflict {
                code: "import_finished",
                message: "this import has been finished; start another to bring in more",
            },
            TakeError::TooMany | TakeError::UnknownKind => Self::BadRequest(error.to_string()),
            TakeError::Database(error) => error.into(),
        }
    }
}

#[derive(Debug, Deserialize)]
pub struct NewImport {
    service: String,
}

#[derive(Debug, Serialize)]
pub struct Created {
    id: Uuid,
}

/// Starts an import of one export: what follows is sent to it in pieces.
pub async fn create(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Json(request): Json<NewImport>,
) -> Result<Json<Created>, ApiError> {
    match imports::create(&state.db, session.user.id, &request.service).await? {
        Some(id) => Ok(Json(Created { id })),
        None => Err(ApiError::BadRequest(
            "exports are read from spotify, apple_music and youtube_music".to_owned(),
        )),
    }
}

#[derive(Debug, Deserialize)]
pub struct Plays {
    #[serde(default)]
    plays: Vec<PlayIn>,
}

#[derive(Debug, Serialize)]
pub struct Taken {
    /// How many were newly kept: not counting what was kept already, or
    /// names nothing.
    taken: u32,
}

/// Keeps plays made somewhere else. The same play sent again is kept once.
pub async fn plays(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
    Json(request): Json<Plays>,
) -> Result<Json<Taken>, ApiError> {
    let taken = imports::take_plays(&state.db, session.user.id, id, &request.plays).await?;
    state.imports.wake();
    Ok(Json(Taken { taken }))
}

#[derive(Debug, Deserialize)]
pub struct Lists {
    #[serde(default)]
    lists: Vec<ListPiece>,
}

/// Keeps pieces of playlists, liked songs, saved albums and followed
/// artists. A piece sent again changes nothing.
pub async fn lists(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
    Json(request): Json<Lists>,
) -> Result<Json<Taken>, ApiError> {
    let taken = imports::take_lists(&state.db, session.user.id, id, &request.lists).await?;
    state.imports.wake();
    Ok(Json(Taken { taken }))
}

/// Says the import is all here: its lists are made once their songs are
/// found.
pub async fn finish(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    if !imports::finish(&state.db, session.user.id, id).await? {
        return Err(ApiError::NotFound("import"));
    }
    state.imports.wake();
    Ok(StatusCode::NO_CONTENT)
}

/// The person's imports, newest first, each with how far it has got.
pub async fn list(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
) -> Result<Json<Items<ImportOut>>, ApiError> {
    let items = imports::list(&state.db, session.user.id).await?;
    Ok(Json(Items { items }))
}

#[derive(Debug, Deserialize)]
pub struct MissingQuery {
    list: Option<Uuid>,
    limit: Option<u32>,
}

/// What was not found: of one list, or of all the songs the import names.
pub async fn missing(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
    Query(query): Query<MissingQuery>,
) -> Result<Json<Items<Missing>>, ApiError> {
    let limit = query.limit.unwrap_or(200).clamp(1, imports::MOST_MISSING);
    match imports::missing(&state.db, session.user.id, id, query.list, limit).await? {
        Some(items) => Ok(Json(Items { items })),
        None => Err(ApiError::NotFound("import")),
    }
}

/// Removes an import's plays and its record. What it made stays.
pub async fn remove(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    if !imports::delete(&state.db, session.user.id, id).await? {
        return Err(ApiError::NotFound("import"));
    }
    Ok(StatusCode::NO_CONTENT)
}
