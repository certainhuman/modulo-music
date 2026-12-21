//! What the signed-in person has listened to: how often a song, an album
//! or an artist, what the last weeks held, and a look back at a year. All
//! of it is theirs alone.

use axum::extract::{Path, Query, State};
use axum::http::StatusCode;
use axum::{Extension, Json};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use uuid::Uuid;

use super::Items;
use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::collections::Playlist;
use crate::listening::facts::{self, AlbumHeard, ArtistHeard, Counted};
use crate::listening::window::{self, Days, Listening, Window};
use crate::listening::year::{self, YearOf};
use crate::listening::{day_of, offset};

/// How often the asker has played a track, and when first and last.
pub async fn track_heard(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
) -> Result<Json<Counted>, ApiError> {
    match facts::track(&state.db, session.user.id, id).await? {
        Some(heard) => Ok(Json(heard)),
        None => Err(ApiError::NotFound("track")),
    }
}

/// How often the asker has played an album's tracks, together and each.
pub async fn album_heard(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
) -> Result<Json<AlbumHeard>, ApiError> {
    match facts::album(&state.db, session.user.id, id).await? {
        Some(heard) => Ok(Json(heard)),
        None => Err(ApiError::NotFound("album")),
    }
}

/// How often the asker has played an artist's songs, and which most.
pub async fn artist_heard(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
) -> Result<Json<ArtistHeard>, ApiError> {
    match facts::artist(&state.db, session.user.id, id).await? {
        Some(heard) => Ok(Json(heard)),
        None => Err(ApiError::NotFound("artist")),
    }
}

/// How far the asker's clock is from UTC, which says what day it is for
/// them, and what day a play with no offset of its own was made on.
#[derive(Debug, Deserialize)]
pub struct Clock {
    utc_offset_min: Option<i64>,
}

#[derive(Debug, Deserialize)]
pub struct WindowQuery {
    window: Option<String>,
    utc_offset_min: Option<i64>,
}

/// What the last four weeks, or six months, held.
pub async fn listening(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Query(query): Query<WindowQuery>,
) -> Result<Json<Listening>, ApiError> {
    let window = match query.window.as_deref() {
        None | Some("4w") => Window::FourWeeks,
        Some("6m") => Window::SixMonths,
        Some(_) => {
            return Err(ApiError::BadRequest(
                "the window is 4w, the last four weeks, or 6m, the last six months".to_owned(),
            ));
        }
    };
    Ok(Json(
        window::listening(
            &state.db,
            session.user.id,
            window,
            offset(query.utc_offset_min),
        )
        .await?,
    ))
}

#[derive(Debug, Deserialize)]
pub struct DaysQuery {
    days: Option<i64>,
    utc_offset_min: Option<i64>,
}

/// What one day, or one week from a day, held.
pub async fn days(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(day): Path<String>,
    Query(query): Query<DaysQuery>,
) -> Result<Json<Days>, ApiError> {
    let Some(from) = day_of(&day) else {
        return Err(ApiError::BadRequest(
            "a day is written YYYY-MM-DD".to_owned(),
        ));
    };
    let days = match query.days.unwrap_or(1) {
        days @ (1 | 7) => days,
        _ => {
            return Err(ApiError::BadRequest(
                "days is 1, for a day, or 7, for a week".to_owned(),
            ));
        }
    };
    Ok(Json(
        window::days(
            &state.db,
            session.user.id,
            from,
            days,
            offset(query.utc_offset_min),
        )
        .await?,
    ))
}

/// The years the asker can look back at, newest first.
pub async fn years(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Query(clock): Query<Clock>,
) -> Result<Json<Items<YearOf>>, ApiError> {
    let items = year::years(&state.db, session.user.id, offset(clock.utc_offset_min)).await?;
    Ok(Json(Items { items }))
}

const NO_YEAR: ApiError = ApiError::NotFound("year");

/// The summary of one of the asker's years.
pub async fn year(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(year): Path<i64>,
    Query(clock): Query<Clock>,
) -> Result<Json<Value>, ApiError> {
    match year::summary(
        &state.db,
        session.user.id,
        year,
        offset(clock.utc_offset_min),
    )
    .await?
    {
        Some(summary) => Ok(Json(summary)),
        None => Err(NO_YEAR),
    }
}

/// Notes that the asker has opened a year's summary.
pub async fn seen(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(year): Path<i64>,
    Query(clock): Query<Clock>,
) -> Result<StatusCode, ApiError> {
    if year::mark_seen(
        &state.db,
        session.user.id,
        year,
        offset(clock.utc_offset_min),
    )
    .await?
    {
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(NO_YEAR)
    }
}

#[derive(Debug, Serialize)]
pub struct Made {
    playlist: Playlist,
}

/// Makes the playlist of one of the asker's years, or answers the one
/// already made.
pub async fn playlist(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(year): Path<i64>,
    Query(clock): Query<Clock>,
) -> Result<Json<Made>, ApiError> {
    match year::playlist(
        &state.db,
        session.user.id,
        year,
        offset(clock.utc_offset_min),
    )
    .await?
    {
        Some(playlist) => {
            // Made now, or there already: told either way.
            super::changed::own(
                &state,
                &session,
                crate::devices::Change::Playlist(playlist.id),
            );
            Ok(Json(Made { playlist }))
        }
        None => Err(NO_YEAR),
    }
}
