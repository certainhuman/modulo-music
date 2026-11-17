//! SQL for the queue of requests to fetch audio.

use std::time::{SystemTime, UNIX_EPOCH};

use serde::Serialize;
use sqlx::SqlitePool;
use uuid::Uuid;

use super::Lane;

/// A request the worker has taken on.
#[derive(Debug, Clone, Copy, PartialEq, Eq, sqlx::FromRow)]
pub struct Job {
    pub id: Uuid,
    pub track_id: Uuid,
}

/// Where the latest request for a track's audio has got to, for the tracks
/// that are still without audio.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, sqlx::FromRow)]
pub struct TrackFetch {
    pub track_id: Uuid,
    /// `queued`, `running` or `failed`.
    pub state: String,
    /// Why it failed, in words fit to show a person.
    pub error: Option<String>,
}

fn unix_now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|since| i64::try_from(since.as_secs()).unwrap_or(i64::MAX))
        .unwrap_or(0)
}

/// Queues a request for every track of the album that has no audio and is
/// not already waiting for some, in album order. Returns how many were
/// queued.
pub async fn enqueue_album(
    db: &SqlitePool,
    album_id: Uuid,
    requested_by: Option<Uuid>,
) -> sqlx::Result<u32> {
    let mut tx = db.begin().await?;
    let tracks: Vec<Uuid> = sqlx::query_scalar(
        "SELECT at.track_id
         FROM album_track at
         WHERE at.album_id = ?
           AND NOT EXISTS (SELECT 1 FROM rendition r WHERE r.track_id = at.track_id)
           AND NOT EXISTS (
               SELECT 1 FROM fetch_job j
               WHERE j.track_id = at.track_id AND j.kind = 'fill'
                 AND j.state IN ('queued', 'running')
           )
         ORDER BY at.disc, at.position",
    )
    .bind(album_id)
    .fetch_all(&mut *tx)
    .await?;

    let now = unix_now();
    let mut queued = 0;
    for track_id in tracks {
        // The same track can be on an album twice; the index on waiting
        // requests turns the second one away.
        let inserted = sqlx::query(
            "INSERT OR IGNORE INTO fetch_job (id, track_id, state, requested_by, created_at)
             VALUES (?, ?, 'queued', ?, ?)",
        )
        .bind(Uuid::now_v7())
        .bind(track_id)
        .bind(requested_by)
        .bind(now)
        .execute(&mut *tx)
        .await?;
        queued += inserted.rows_affected() as u32;
    }
    tx.commit().await?;
    Ok(queued)
}

/// Queues a request for audio for one track that has none, unless one is
/// waiting or under way. `chosen` is a match to fetch first, as JSON.
/// Returns whether one was queued.
pub async fn enqueue_track(
    db: &SqlitePool,
    track_id: Uuid,
    requested_by: Option<Uuid>,
    chosen: Option<&str>,
) -> sqlx::Result<bool> {
    let inserted = sqlx::query(
        "INSERT OR IGNORE INTO fetch_job (id, track_id, state, requested_by, created_at, chosen)
         SELECT ?, ?, 'queued', ?, ?, ?
         WHERE NOT EXISTS (SELECT 1 FROM rendition WHERE track_id = ?)",
    )
    .bind(Uuid::now_v7())
    .bind(track_id)
    .bind(requested_by)
    .bind(unix_now())
    .bind(chosen)
    .bind(track_id)
    .execute(db)
    .await?;
    Ok(inserted.rows_affected() > 0)
}

/// Takes the request in `lane` that has waited longest, marking it as being
/// worked on.
pub async fn claim_next(db: &SqlitePool, lane: Lane) -> sqlx::Result<Option<Job>> {
    sqlx::query_as(
        "UPDATE fetch_job SET state = 'running'
         WHERE rowid = (
             SELECT rowid FROM fetch_job WHERE state = 'queued' AND kind = ?
             ORDER BY rowid LIMIT 1
         )
         RETURNING id, track_id",
    )
    .bind(lane.as_str())
    .fetch_optional(db)
    .await
}

/// Records how a request ended: with `error` it failed, without it is done.
pub async fn finish(db: &SqlitePool, job: Uuid, error: Option<&str>) -> sqlx::Result<()> {
    sqlx::query("UPDATE fetch_job SET state = ?, error = ?, finished_at = ? WHERE id = ?")
        .bind(if error.is_some() { "failed" } else { "done" })
        .bind(error)
        .bind(unix_now())
        .bind(job)
        .execute(db)
        .await?;
    Ok(())
}

/// Puts back in the queue whatever was being worked on when the server last
/// stopped. Returns how many requests that was.
pub async fn requeue_interrupted(db: &SqlitePool) -> sqlx::Result<u64> {
    let requeued = sqlx::query("UPDATE fetch_job SET state = 'queued' WHERE state = 'running'")
        .execute(db)
        .await?;
    Ok(requeued.rows_affected())
}

/// The latest request for each track of the album that is waiting, being
/// worked on, or failed and left the track without audio. In album order.
pub async fn album_status(db: &SqlitePool, album_id: Uuid) -> sqlx::Result<Vec<TrackFetch>> {
    sqlx::query_as(
        "SELECT j.track_id, j.state, j.error
         FROM fetch_job j
         JOIN album_track at ON at.track_id = j.track_id AND at.album_id = ?
         WHERE j.kind = 'fill'
           AND j.rowid = (
               SELECT MAX(rowid) FROM fetch_job WHERE track_id = j.track_id AND kind = 'fill'
           )
           AND (j.state IN ('queued', 'running')
                OR (j.state = 'failed'
                    AND NOT EXISTS (SELECT 1 FROM rendition r WHERE r.track_id = j.track_id)))
         GROUP BY j.track_id
         ORDER BY MIN(at.disc), MIN(at.position)",
    )
    .bind(album_id)
    .fetch_all(db)
    .await
}

// --- Upgrades ----------------------------------------------------------------

/// A request for better audio for a track, with what the sources offered.
#[derive(Debug, Clone, PartialEq, Eq, sqlx::FromRow)]
pub struct UpgradeJob {
    pub id: Uuid,
    pub track_id: Uuid,
    /// `queued`, `running`, `done` or `failed`.
    pub state: String,
    pub error: Option<String>,
    /// JSON: what the sources offered, once they have been asked.
    pub candidates: Option<String>,
    /// JSON: which offer is being, or was, fetched.
    pub chosen: Option<String>,
    /// Unix seconds.
    pub created_at: i64,
    pub finished_at: Option<i64>,
}

/// Queues an upgrade of a track, unless one is already waiting or under
/// way. With `chosen` (and the `candidates` it is among), that offer is
/// fetched rather than the sources being asked again. Returns whether one
/// was queued.
pub async fn enqueue_upgrade(
    db: &SqlitePool,
    track_id: Uuid,
    requested_by: Option<Uuid>,
    choice: Option<(&str, &str)>,
) -> sqlx::Result<bool> {
    let (candidates, chosen) = match choice {
        Some((candidates, chosen)) => (Some(candidates), Some(chosen)),
        None => (None, None),
    };
    let inserted = sqlx::query(
        "INSERT OR IGNORE INTO fetch_job
             (id, track_id, kind, state, requested_by, created_at, candidates, chosen)
         VALUES (?, ?, 'upgrade', 'queued', ?, ?, ?, ?)",
    )
    .bind(Uuid::now_v7())
    .bind(track_id)
    .bind(requested_by)
    .bind(unix_now())
    .bind(candidates)
    .bind(chosen)
    .execute(db)
    .await?;
    Ok(inserted.rows_affected() > 0)
}

/// Queues an upgrade of every track of the album. Returns how many were
/// queued.
pub async fn enqueue_album_upgrades(
    db: &SqlitePool,
    album_id: Uuid,
    requested_by: Option<Uuid>,
) -> sqlx::Result<u32> {
    let tracks: Vec<Uuid> = sqlx::query_scalar(
        "SELECT track_id FROM album_track WHERE album_id = ? ORDER BY disc, position",
    )
    .bind(album_id)
    .fetch_all(db)
    .await?;
    let mut queued = 0;
    for track_id in tracks {
        queued += u32::from(enqueue_upgrade(db, track_id, requested_by, None).await?);
    }
    Ok(queued)
}

/// The most recent upgrade of a track, if there has been one.
pub async fn latest_upgrade(db: &SqlitePool, track_id: Uuid) -> sqlx::Result<Option<UpgradeJob>> {
    sqlx::query_as(
        "SELECT id, track_id, state, error, candidates, chosen, created_at, finished_at
         FROM fetch_job
         WHERE track_id = ? AND kind = 'upgrade'
         ORDER BY rowid DESC LIMIT 1",
    )
    .bind(track_id)
    .fetch_optional(db)
    .await
}

pub async fn upgrade_job(db: &SqlitePool, id: Uuid) -> sqlx::Result<Option<UpgradeJob>> {
    sqlx::query_as(
        "SELECT id, track_id, state, error, candidates, chosen, created_at, finished_at
         FROM fetch_job WHERE id = ?",
    )
    .bind(id)
    .fetch_optional(db)
    .await
}

pub async fn record_candidates(db: &SqlitePool, job: Uuid, candidates: &str) -> sqlx::Result<()> {
    sqlx::query("UPDATE fetch_job SET candidates = ? WHERE id = ?")
        .bind(candidates)
        .bind(job)
        .execute(db)
        .await?;
    Ok(())
}

pub async fn record_chosen(db: &SqlitePool, job: Uuid, chosen: &str) -> sqlx::Result<()> {
    sqlx::query("UPDATE fetch_job SET chosen = ? WHERE id = ?")
        .bind(chosen)
        .bind(job)
        .execute(db)
        .await?;
    Ok(())
}

/// The latest upgrade of each track of the album that is waiting, under
/// way or failed, in album order.
pub async fn album_upgrades(db: &SqlitePool, album_id: Uuid) -> sqlx::Result<Vec<TrackFetch>> {
    sqlx::query_as(
        "SELECT j.track_id, j.state, j.error
         FROM fetch_job j
         JOIN album_track at ON at.track_id = j.track_id AND at.album_id = ?
         WHERE j.kind = 'upgrade'
           AND j.state IN ('queued', 'running', 'failed')
           AND j.rowid = (
               SELECT MAX(rowid) FROM fetch_job WHERE track_id = j.track_id AND kind = 'upgrade'
           )
         GROUP BY j.track_id
         ORDER BY MIN(at.disc), MIN(at.position)",
    )
    .bind(album_id)
    .fetch_all(db)
    .await
}
