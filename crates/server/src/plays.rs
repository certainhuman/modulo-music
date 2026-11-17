//! What each person has listened to.

use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use sqlx::SqlitePool;
use uuid::Uuid;

use crate::collections::{ListedTrack, listed};

/// Plays accepted in one request. An app that was offline a long time sends
/// what it saved in several.
pub const MOST_PER_REQUEST: usize = 500;

/// How far ahead of the server's clock a play may claim to be, to allow for
/// a device whose clock is a little fast.
const FUTURE_SLACK_MS: i64 = 24 * 60 * 60 * 1000;

/// One play, as the app reports it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
pub struct Play {
    pub track_id: Uuid,
    /// Unix milliseconds, when listening began.
    pub played_at: i64,
    /// How much of the track was heard.
    pub listened_ms: i64,
}

#[derive(Debug, thiserror::Error)]
pub enum PlayError {
    #[error("at most {MOST_PER_REQUEST} plays can be sent at once")]
    TooMany,
    #[error("a play cannot be in the future, or last less than nothing")]
    Impossible,
    #[error(transparent)]
    Database(#[from] sqlx::Error),
}

/// Records plays. Plays of tracks the catalog no longer has are left out,
/// and so is a play already recorded. Returns how many were recorded.
pub async fn record(db: &SqlitePool, account: Uuid, plays: &[Play]) -> Result<u32, PlayError> {
    if plays.len() > MOST_PER_REQUEST {
        return Err(PlayError::TooMany);
    }
    let latest = unix_now_ms() + FUTURE_SLACK_MS;
    if plays
        .iter()
        .any(|play| play.listened_ms < 0 || play.played_at < 0 || play.played_at > latest)
    {
        return Err(PlayError::Impossible);
    }

    let mut tx = db.begin().await?;
    let mut recorded = 0;
    for play in plays {
        let inserted = sqlx::query(
            "INSERT OR IGNORE INTO play (id, account_id, track_id, played_at, listened_ms)
             SELECT ?, ?, id, ?, ? FROM track WHERE id = ?",
        )
        .bind(Uuid::now_v7())
        .bind(account)
        .bind(play.played_at)
        .bind(play.listened_ms)
        .bind(play.track_id)
        .execute(&mut *tx)
        .await?;
        recorded += inserted.rows_affected() as u32;
    }
    tx.commit().await?;
    Ok(recorded)
}

/// A play, with the track as favourites and playlists show one.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct RecentPlay {
    #[serde(flatten)]
    pub track: ListedTrack,
    pub played_at: i64,
}

/// The account's most recent plays, newest first.
pub async fn recent(db: &SqlitePool, account: Uuid, limit: u32) -> sqlx::Result<Vec<RecentPlay>> {
    let rows: Vec<(Uuid, i64)> = sqlx::query_as(
        "SELECT track_id, played_at FROM play
         WHERE account_id = ?
         ORDER BY played_at DESC, id DESC
         LIMIT ?",
    )
    .bind(account)
    .bind(limit)
    .fetch_all(db)
    .await?;
    let ids: Vec<Uuid> = rows.iter().map(|(id, _)| *id).collect();
    let tracks = listed(db, &ids).await?;
    Ok(rows
        .into_iter()
        .filter_map(|(id, played_at)| {
            Some(RecentPlay {
                track: tracks.get(&id)?.clone(),
                played_at,
            })
        })
        .collect())
}

fn unix_now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_millis() as i64)
}
