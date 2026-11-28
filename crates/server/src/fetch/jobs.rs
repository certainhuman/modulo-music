//! SQL for the queue of requests to fetch audio.

use std::time::{SystemTime, UNIX_EPOCH};

use serde::Serialize;
use sqlx::{SqliteConnection, SqlitePool};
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
    /// Unix seconds, once it failed: whether an upgrade of the track is
    /// newer can be told by this.
    pub finished_at: Option<i64>,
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
    let queued = enqueue_fills(&mut tx, tracks, requested_by).await?;
    tx.commit().await?;
    Ok(queued)
}

/// Queues a request for every track of the playlist that has no audio and
/// is not already waiting for some, in the playlist's order. Returns how
/// many were queued.
pub async fn enqueue_playlist(
    db: &SqlitePool,
    playlist_id: Uuid,
    requested_by: Option<Uuid>,
) -> sqlx::Result<u32> {
    let mut tx = db.begin().await?;
    let tracks: Vec<Uuid> = sqlx::query_scalar(
        "SELECT e.track_id
         FROM playlist_entry e
         WHERE e.playlist_id = ?
           AND NOT EXISTS (SELECT 1 FROM rendition r WHERE r.track_id = e.track_id)
           AND NOT EXISTS (
               SELECT 1 FROM fetch_job j
               WHERE j.track_id = e.track_id AND j.kind = 'fill'
                 AND j.state IN ('queued', 'running')
           )
         ORDER BY e.position",
    )
    .bind(playlist_id)
    .fetch_all(&mut *tx)
    .await?;
    let queued = enqueue_fills(&mut tx, tracks, requested_by).await?;
    tx.commit().await?;
    Ok(queued)
}

/// Queues a request for audio for each of `tracks`. Returns how many were
/// queued.
async fn enqueue_fills(
    conn: &mut SqliteConnection,
    tracks: Vec<Uuid>,
    requested_by: Option<Uuid>,
) -> sqlx::Result<u32> {
    let now = unix_now();
    let mut queued = 0;
    for track_id in tracks {
        // The same track can be on an album or a playlist twice; the index
        // on waiting requests turns the second one away.
        let inserted = sqlx::query(
            "INSERT OR IGNORE INTO fetch_job (id, track_id, state, requested_by, created_at)
             VALUES (?, ?, 'queued', ?, ?)",
        )
        .bind(Uuid::now_v7())
        .bind(track_id)
        .bind(requested_by)
        .bind(now)
        .execute(&mut *conn)
        .await?;
        queued += inserted.rows_affected() as u32;
    }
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
        "SELECT j.track_id, j.state, j.error, j.finished_at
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

/// As [`album_status`], for the tracks of a playlist, in its order.
pub async fn playlist_status(db: &SqlitePool, playlist_id: Uuid) -> sqlx::Result<Vec<TrackFetch>> {
    sqlx::query_as(
        "SELECT j.track_id, j.state, j.error, j.finished_at
         FROM fetch_job j
         JOIN playlist_entry e ON e.track_id = j.track_id AND e.playlist_id = ?
         WHERE j.kind = 'fill'
           AND j.rowid = (
               SELECT MAX(rowid) FROM fetch_job WHERE track_id = j.track_id AND kind = 'fill'
           )
           AND (j.state IN ('queued', 'running')
                OR (j.state = 'failed'
                    AND NOT EXISTS (SELECT 1 FROM rendition r WHERE r.track_id = j.track_id)))
         GROUP BY j.track_id
         ORDER BY MIN(e.position)",
    )
    .bind(playlist_id)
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
    /// JSON: the copies given up on, and why.
    pub tries: Option<String>,
    /// JSON: how good the audio was that the upgrade replaced.
    pub replaced: Option<String>,
    /// Someone stopped it; its state is then `failed`.
    pub stopped: bool,
    pub requested_by: Option<Uuid>,
    /// Unix seconds.
    pub created_at: i64,
    pub finished_at: Option<i64>,
}

impl UpgradeJob {
    pub fn job(&self) -> Job {
        Job {
            id: self.id,
            track_id: self.track_id,
        }
    }

    /// Waiting or under way.
    pub fn is_active(&self) -> bool {
        matches!(self.state.as_str(), "queued" | "running")
    }

    /// Its state as people are told it: `stopped` rather than `failed` for
    /// one someone stopped.
    pub fn shown_state(&self) -> &str {
        if self.stopped { "stopped" } else { &self.state }
    }
}

/// The columns an [`UpgradeJob`] is read from, for `concat!`: queries must
/// be literal.
macro_rules! upgrade_columns {
    () => {
        "id, track_id, state, error, candidates, chosen, tries, replaced, \
         stopped, requested_by, created_at, finished_at"
    };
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
    sqlx::query_as(concat!(
        "SELECT ",
        upgrade_columns!(),
        " FROM fetch_job
         WHERE track_id = ? AND kind = 'upgrade'
         ORDER BY rowid DESC LIMIT 1"
    ))
    .bind(track_id)
    .fetch_optional(db)
    .await
}

pub async fn upgrade_job(db: &SqlitePool, id: Uuid) -> sqlx::Result<Option<UpgradeJob>> {
    sqlx::query_as(concat!(
        "SELECT ",
        upgrade_columns!(),
        " FROM fetch_job WHERE id = ?"
    ))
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

/// Upgrades waiting for the sources to be asked, oldest first.
pub async fn unsearched_upgrades(db: &SqlitePool, most: u32) -> sqlx::Result<Vec<Job>> {
    sqlx::query_as(
        "SELECT id, track_id FROM fetch_job
         WHERE kind = 'upgrade' AND state = 'queued' AND candidates IS NULL
         ORDER BY rowid LIMIT ?",
    )
    .bind(most)
    .fetch_all(db)
    .await
}

/// Upgrades the sources have been asked for, waiting to be downloaded,
/// oldest first.
pub async fn searched_upgrades(db: &SqlitePool, most: u32) -> sqlx::Result<Vec<UpgradeJob>> {
    sqlx::query_as(concat!(
        "SELECT ",
        upgrade_columns!(),
        " FROM fetch_job
         WHERE kind = 'upgrade' AND state = 'queued' AND candidates IS NOT NULL
         ORDER BY rowid LIMIT ?"
    ))
    .bind(most)
    .fetch_all(db)
    .await
}

/// Marks a waiting request as being worked on. Returns `false` if it was
/// no longer waiting, as when someone stopped it.
pub async fn claim(db: &SqlitePool, job: Uuid) -> sqlx::Result<bool> {
    let claimed =
        sqlx::query("UPDATE fetch_job SET state = 'running' WHERE id = ? AND state = 'queued'")
            .bind(job)
            .execute(db)
            .await?;
    Ok(claimed.rows_affected() > 0)
}

/// How an upgrade ended.
#[derive(Debug, Clone, Default)]
pub struct UpgradeEnding {
    /// Why it failed, in words fit to show a person; `None` if it worked.
    pub error: Option<String>,
    /// JSON: the copies given up on.
    pub tries: Option<String>,
    /// JSON: how good the audio was that it replaced.
    pub replaced: Option<String>,
    pub stopped: bool,
}

/// Records how an upgrade ended, unless it already has, as one someone
/// stopped while it waited. Returns whether it was recorded.
pub async fn finish_upgrade(
    db: &SqlitePool,
    job: Uuid,
    ending: &UpgradeEnding,
) -> sqlx::Result<bool> {
    let finished = sqlx::query(
        "UPDATE fetch_job
         SET state = ?, error = ?, tries = ?, replaced = ?, stopped = ?, finished_at = ?
         WHERE id = ? AND state IN ('queued', 'running')",
    )
    .bind(if ending.error.is_some() {
        "failed"
    } else {
        "done"
    })
    .bind(&ending.error)
    .bind(&ending.tries)
    .bind(&ending.replaced)
    .bind(ending.stopped)
    .bind(unix_now())
    .bind(job)
    .execute(db)
    .await?;
    Ok(finished.rows_affected() > 0)
}

/// Stops a request that is still waiting. Returns `false` if it was no
/// longer waiting.
pub async fn stop_waiting(db: &SqlitePool, job: Uuid) -> sqlx::Result<bool> {
    let stopped = sqlx::query(
        "UPDATE fetch_job SET state = 'failed', error = 'Stopped.', stopped = 1, finished_at = ?
         WHERE id = ? AND state = 'queued'",
    )
    .bind(unix_now())
    .bind(job)
    .execute(db)
    .await?;
    Ok(stopped.rows_affected() > 0)
}

/// The upgrades waiting, in the order they were asked for, each with
/// whether the sources have been asked: what places in line are counted
/// from.
pub async fn upgrade_line(db: &SqlitePool) -> sqlx::Result<Vec<(Uuid, bool)>> {
    sqlx::query_as(
        "SELECT id, candidates IS NOT NULL FROM fetch_job
         WHERE kind = 'upgrade' AND state = 'queued'
         ORDER BY rowid",
    )
    .fetch_all(db)
    .await
}

/// The latest upgrade of each track of the album that is waiting, under
/// way, failed or stopped, in album order.
pub async fn album_upgrades(db: &SqlitePool, album_id: Uuid) -> sqlx::Result<Vec<UpgradeJob>> {
    sqlx::query_as(
        "SELECT j.id, j.track_id, j.state, j.error, j.candidates, j.chosen, j.tries, j.replaced,
                j.stopped, j.requested_by, j.created_at, j.finished_at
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

/// The upgrades `account` asked for that are waiting or under way, or
/// ended at `since` or later: the latest for each track, newest first.
pub async fn upgrades_of(
    db: &SqlitePool,
    account: Uuid,
    since: i64,
    most: u32,
) -> sqlx::Result<Vec<UpgradeJob>> {
    sqlx::query_as(concat!(
        "SELECT ",
        upgrade_columns!(),
        " FROM fetch_job j
         WHERE kind = 'upgrade' AND requested_by = ?
           AND (state IN ('queued', 'running') OR finished_at >= ?)
           AND rowid = (
               SELECT MAX(rowid) FROM fetch_job
               WHERE track_id = j.track_id AND kind = 'upgrade'
                 AND requested_by = j.requested_by
           )
         ORDER BY rowid DESC LIMIT ?"
    ))
    .bind(account)
    .bind(since)
    .bind(most)
    .fetch_all(db)
    .await
}
