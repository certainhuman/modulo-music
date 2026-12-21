//! Collections of albums and playlists, and who may see and change them.
//!
//! Every handler acts for whoever is signed in. A collection they may not
//! see answers exactly as one that does not exist.

use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::{Extension, Json};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::Items;
use super::changed;
use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::devices;
use crate::groups::{self, Group, GroupDetail, GroupError, Level, NameError, Shares, What};

impl From<GroupError> for ApiError {
    fn from(error: GroupError) -> Self {
        match error {
            GroupError::NotFound => Self::NotFound("collection"),
            GroupError::NotAllowed(why) => Self::NotAllowed(why),
            GroupError::NoSuchAccount => Self::NotFound("account"),
            GroupError::NoSuchAlbum => Self::NotFound("album"),
            GroupError::NoSuchPlaylist => Self::NotFound("playlist"),
            GroupError::Name(NameError::Taken) => Self::Conflict {
                code: "collection_exists",
                message: "you already have a collection with that name",
            },
            GroupError::Name(NameError::Database(error)) => error.into(),
            GroupError::Name(error) => Self::BadRequest(error.to_string()),
        }
    }
}

pub async fn list(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
) -> Result<Json<Items<Group>>, ApiError> {
    let items = groups::groups(&state.db, session.user.id).await?;
    Ok(Json(Items { items }))
}

#[derive(Debug, Deserialize)]
pub struct NewGroup {
    name: String,
}

pub async fn create(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Json(request): Json<NewGroup>,
) -> Result<Json<Group>, ApiError> {
    let group = groups::create(&state.db, session.user.id, &request.name).await?;
    changed::own(&state, &session, devices::Change::Collection(group.id));
    Ok(Json(group))
}

pub async fn get(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
) -> Result<Json<GroupDetail>, ApiError> {
    groups::group(&state.db, session.user.id, id)
        .await?
        .map(Json)
        .ok_or(ApiError::NotFound("collection"))
}

#[derive(Debug, Deserialize)]
pub struct Change {
    name: Option<String>,
    everyone: Option<Level>,
}

/// Renames one of your collections, or changes what everyone may do with
/// it.
pub async fn change(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
    Json(request): Json<Change>,
) -> Result<Json<Group>, ApiError> {
    // Those who could see it, should everyone's level change.
    let before = match request.everyone {
        Some(_) => changed::collection_audience(&state, &session, id).await,
        None => Vec::new(),
    };
    let group = groups::change(
        &state.db,
        session.user.id,
        id,
        request.name.as_deref(),
        request.everyone,
    )
    .await?;
    changed::collection(&state, &session, id, before).await;
    Ok(Json(group))
}

pub async fn delete(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    let audience = changed::collection_audience(&state, &session, id).await;
    groups::delete(&state.db, session.user.id, id).await?;
    state
        .devices
        .changed(audience, Some(session.id), devices::Change::Collection(id));
    state.housekeeping.soon();
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Debug, Deserialize)]
pub struct NewItem {
    album_id: Option<Uuid>,
    playlist_id: Option<Uuid>,
}

#[derive(Debug, Serialize)]
pub struct Added {
    /// The item's ID in the collection.
    id: Uuid,
}

/// Puts an album or a playlist at the end of a collection; one already in
/// it stays where it is.
pub async fn add(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
    Json(request): Json<NewItem>,
) -> Result<Json<Added>, ApiError> {
    let what = match (request.album_id, request.playlist_id) {
        (Some(album), None) => What::Album(album),
        (None, Some(playlist)) => What::Playlist(playlist),
        _ => {
            return Err(ApiError::BadRequest(
                "give either an album_id or a playlist_id".to_owned(),
            ));
        }
    };
    let item = groups::add(&state.db, session.user.id, id, what).await?;
    changed::collection(&state, &session, id, Vec::new()).await;
    Ok(Json(Added { id: item }))
}

pub async fn remove(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path((id, item)): Path<(Uuid, Uuid)>,
) -> Result<StatusCode, ApiError> {
    if groups::remove(&state.db, session.user.id, id, item).await? {
        changed::collection(&state, &session, id, Vec::new()).await;
        state.housekeeping.soon();
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(ApiError::NotFound("item"))
    }
}

#[derive(Debug, Deserialize)]
pub struct MoveTo {
    index: usize,
}

pub async fn move_item(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path((id, item)): Path<(Uuid, Uuid)>,
    Json(request): Json<MoveTo>,
) -> Result<StatusCode, ApiError> {
    if groups::move_item(&state.db, session.user.id, id, item, request.index).await? {
        changed::collection(&state, &session, id, Vec::new()).await;
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(ApiError::NotFound("item"))
    }
}

/// Who may do what with one of your collections.
pub async fn shares(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
) -> Result<Json<Shares>, ApiError> {
    Ok(Json(groups::shares(&state.db, session.user.id, id).await?))
}

#[derive(Debug, Deserialize)]
pub struct HowShared {
    level: Level,
}

/// Gives someone a level of their own; or, for yourself, `none`, to stop
/// seeing a collection shared with you.
pub async fn share(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path((id, with)): Path<(Uuid, Uuid)>,
    Json(request): Json<HowShared>,
) -> Result<StatusCode, ApiError> {
    groups::share(&state.db, session.user.id, id, with, request.level).await?;
    changed::collection(&state, &session, id, vec![with]).await;
    Ok(StatusCode::NO_CONTENT)
}

/// Takes away someone's own level, leaving them everyone's.
pub async fn unshare(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path((id, with)): Path<(Uuid, Uuid)>,
) -> Result<StatusCode, ApiError> {
    groups::unshare(&state.db, session.user.id, id, with).await?;
    changed::collection(&state, &session, id, vec![with]).await;
    Ok(StatusCode::NO_CONTENT)
}
