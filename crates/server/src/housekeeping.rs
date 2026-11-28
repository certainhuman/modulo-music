//! What the server lets go of, as docs/persistence.md sets out: catalog
//! entries nothing saved or played holds, the audio of songs streamed and
//! not saved once it has not played for a while, pictures nothing saved
//! needs past their room, upgrades and fetches long ended, and sign-ins
//! long unused.
//!
//! It runs every hour, first a few minutes after the server starts, and
//! again soon after something is no longer saved. Each run logs what it
//! removed.

use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde::Serialize;
use sqlx::SqlitePool;
use tokio::sync::Notify;
use uuid::Uuid;

use crate::art::Art;
use crate::limits::{Limits, POPULAR_PLAYS, POPULAR_WITHIN};
use crate::storage::AudioStore;

/// How often it runs.
const EVERY: Duration = Duration::from_secs(60 * 60);
/// How soon after the server starts it first runs.
const FIRST_AFTER: Duration = Duration::from_secs(10 * 60);
/// How long a catalog entry is kept at least, whatever holds it: one added
/// as a song started may not have been counted as played yet.
const GRACE: Duration = Duration::from_secs(60 * 60);
/// How long ended upgrades and fetches are kept.
const ENDED_JOBS_KEPT: Duration = Duration::from_secs(30 * 24 * 60 * 60);
/// How long a sign-in may go unused before it ends.
const SESSIONS_KEPT: Duration = Duration::from_secs(180 * 24 * 60 * 60);

/// What one run removed.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize)]
pub struct Report {
    pub albums: u64,
    pub tracks: u64,
    pub artists: u64,
    pub audio_files: u64,
    pub audio_bytes: u64,
    pub pictures: u64,
    pub picture_bytes: u64,
    pub jobs: u64,
    pub sessions: u64,
    /// Share links that ended, and videos of songs no longer shared.
    pub share_links: u64,
    pub share_videos: u64,
    /// Songs converted to lower bitrates and not played lately.
    pub transcodes: u64,
    pub transcode_bytes: u64,
}

impl Report {
    pub fn is_empty(&self) -> bool {
        *self == Self::default()
    }
}

/// Clears away what the server need not keep.
pub struct Housekeeping {
    db: SqlitePool,
    audio: Arc<AudioStore>,
    art: Arc<Art>,
    limits: Arc<Limits>,
    wake: Notify,
    /// Shared songs' videos, kept while their links last.
    share_videos: Option<Arc<crate::share::video::Videos>>,
    /// Songs converted to lower bitrates.
    transcodes: Option<Arc<crate::transcode::Transcodes>>,
}

impl Housekeeping {
    pub fn new(db: SqlitePool, audio: Arc<AudioStore>, art: Arc<Art>, limits: Arc<Limits>) -> Self {
        Self {
            db,
            audio,
            art,
            limits,
            wake: Notify::new(),
            share_videos: None,
            transcodes: None,
        }
    }

    /// Also clears away shared songs' videos whose links have gone.
    pub fn with_share_videos(mut self, videos: Arc<crate::share::video::Videos>) -> Self {
        self.share_videos = Some(videos);
        self
    }

    /// Also clears away songs converted to lower bitrates that have not
    /// played lately, or are of audio gone.
    pub fn with_transcodes(mut self, transcodes: Arc<crate::transcode::Transcodes>) -> Self {
        self.transcodes = Some(transcodes);
        self
    }

    /// Runs every [`EVERY`], and when [`Housekeeping::soon`] asks.
    pub fn start(self: &Arc<Self>) {
        let this = Arc::clone(self);
        tokio::spawn(async move {
            tokio::time::sleep(FIRST_AFTER).await;
            loop {
                match this.run(SystemTime::now()).await {
                    Ok(report) if report.is_empty() => {}
                    Ok(report) => tracing::info!(?report, "housekeeping removed"),
                    Err(error) => tracing::warn!(%error, "housekeeping failed"),
                }
                tokio::select! {
                    () = tokio::time::sleep(EVERY) => {}
                    () = this.wake.notified() => {}
                }
            }
        });
    }

    /// Something was taken out of a library, favorites or a playlist:
    /// what it leaves that nothing holds goes soon, not in up to an hour.
    pub fn soon(&self) {
        self.wake.notify_one();
    }

    /// One run, as of `now`.
    pub async fn run(&self, now: SystemTime) -> sqlx::Result<Report> {
        let mut report = Report::default();
        // Before what links hold is let go, so an ended link holds nothing.
        report.share_links = crate::share::forget_ended(&self.db, unix_seconds(now)).await?;
        self.forget_unsaved(now, &mut report).await?;
        self.let_audio_go(now, &mut report).await?;
        match self.art.forget_gone_albums().await {
            Ok(removed) => report.pictures += removed as u64,
            Err(error) => tracing::warn!(%error, "could not remove pictures of albums gone"),
        }
        match self
            .art
            .trim(self.limits.get().picture_budget_bytes())
            .await
        {
            Ok((removed, bytes)) => {
                report.pictures += removed as u64;
                report.picture_bytes += bytes;
            }
            Err(error) => tracing::warn!(%error, "could not trim pictures"),
        }
        let now_s = unix_seconds(now);
        report.jobs = sqlx::query(
            "DELETE FROM fetch_job WHERE state IN ('done', 'failed') AND finished_at < ?",
        )
        .bind(now_s - ENDED_JOBS_KEPT.as_secs() as i64)
        .execute(&self.db)
        .await?
        .rows_affected();
        report.sessions = sqlx::query("DELETE FROM session WHERE last_used_at < ?")
            .bind(now_s - SESSIONS_KEPT.as_secs() as i64)
            .execute(&self.db)
            .await?
            .rows_affected();
        if let Some(videos) = &self.share_videos {
            // A shared song's video is of its best audio; others are stale.
            let wanted: Vec<Uuid> = sqlx::query_scalar(
                "SELECT r.id FROM share_link l JOIN rendition r ON r.track_id = l.track_id",
            )
            .fetch_all(&self.db)
            .await?;
            report.share_videos = videos.keep_only(&wanted.into_iter().collect()).await;
        }
        if let Some(transcodes) = &self.transcodes {
            // After audio was let go, so that its conversions go with it.
            let renditions: Vec<Uuid> = sqlx::query_scalar("SELECT id FROM rendition")
                .fetch_all(&self.db)
                .await?;
            (report.transcodes, report.transcode_bytes) = transcodes
                .keep_only(&renditions.into_iter().collect(), now)
                .await;
        }
        Ok(report)
    }

    /// Catalog tracks some device has queued, as each device last said.
    async fn queued(&self) -> sqlx::Result<HashSet<Uuid>> {
        let queues: Vec<String> = sqlx::query_scalar("SELECT queue FROM playback_queue")
            .fetch_all(&self.db)
            .await?;
        let mut queued = HashSet::new();
        for queue in queues {
            let Ok(serde_json::Value::Array(entries)) = serde_json::from_str(&queue) else {
                continue;
            };
            // Songs not yet added (`recording:`, `link:`) are no track's.
            queued.extend(entries.iter().filter_map(|entry| {
                entry
                    .pointer("/track/id")
                    .and_then(serde_json::Value::as_str)
                    .and_then(|id| Uuid::parse_str(id).ok())
            }));
        }
        Ok(queued)
    }

    /// Removes albums, songs and artists nothing holds: albums in nobody's
    /// library or collection whose songs nobody has made a favorite, put in a playlist,
    /// played, queued or is fetching, and that have no music-folder file;
    /// each album whole. See docs/persistence.md.
    async fn forget_unsaved(&self, now: SystemTime, report: &mut Report) -> sqlx::Result<()> {
        let fresh_since = now.checked_sub(GRACE).unwrap_or(UNIX_EPOCH);
        let fresh = |id: &Uuid| created(id).is_none_or(|at| at > fresh_since);
        let mut held: HashSet<Uuid> = sqlx::query_scalar(
            "SELECT t.id FROM track t
             WHERE EXISTS (SELECT 1 FROM favorite_track f WHERE f.track_id = t.id)
                OR EXISTS (SELECT 1 FROM playlist_entry e WHERE e.track_id = t.id)
                OR EXISTS (SELECT 1 FROM play p WHERE p.track_id = t.id)
                OR EXISTS (SELECT 1 FROM share_link l WHERE l.track_id = t.id)
                OR EXISTS (SELECT 1 FROM fetch_job j
                           WHERE j.track_id = t.id AND j.state IN ('queued', 'running'))
                OR EXISTS (SELECT 1 FROM rendition r
                           WHERE r.track_id = t.id AND r.provider = ?)",
        )
        .bind(crate::local::PROVIDER)
        .fetch_all(&self.db)
        .await?
        .into_iter()
        .collect();
        held.extend(self.queued().await?);
        let tracks: Vec<Uuid> = sqlx::query_scalar("SELECT id FROM track")
            .fetch_all(&self.db)
            .await?;
        held.extend(tracks.iter().filter(|id| fresh(id)).copied());

        // Albums in a library or a collection, or shared.
        let saved: HashSet<Uuid> = sqlx::query_scalar(
            "SELECT album_id FROM library_album
             UNION SELECT album_id FROM collection_item WHERE album_id IS NOT NULL
             UNION SELECT album_id FROM share_link WHERE album_id IS NOT NULL",
        )
        .fetch_all(&self.db)
        .await?
        .into_iter()
        .collect();
        let places: Vec<(Uuid, Uuid)> =
            sqlx::query_as("SELECT album_id, track_id FROM album_track")
                .fetch_all(&self.db)
                .await?;
        let mut songs: HashMap<Uuid, Vec<Uuid>> = HashMap::new();
        for (album, track) in &places {
            songs.entry(*album).or_default().push(*track);
        }
        let albums: Vec<Uuid> = sqlx::query_scalar("SELECT id FROM album")
            .fetch_all(&self.db)
            .await?;
        let going_albums: Vec<Uuid> = albums
            .into_iter()
            .filter(|album| !saved.contains(album) && !fresh(album))
            .filter(|album| {
                songs
                    .get(album)
                    .is_none_or(|tracks| !tracks.iter().any(|track| held.contains(track)))
            })
            .collect();
        let going_set: HashSet<Uuid> = going_albums.iter().copied().collect();
        // A song goes when every album it is on goes, or it is on none.
        let mut on_staying: HashSet<Uuid> = HashSet::new();
        for (album, track) in &places {
            if !going_set.contains(album) {
                on_staying.insert(*track);
            }
        }
        let going_tracks: Vec<Uuid> = tracks
            .into_iter()
            .filter(|track| !held.contains(track) && !on_staying.contains(track))
            .collect();
        if going_albums.is_empty() && going_tracks.is_empty() {
            report.artists += self.forget_uncredited(now).await?;
            return Ok(());
        }

        let mut tx = self.db.begin().await?;
        let mut files = Vec::new();
        for track in &going_tracks {
            let stored: Vec<String> = sqlx::query_scalar(
                "SELECT provider_ref FROM rendition WHERE track_id = ? AND provider <> ?",
            )
            .bind(track)
            .bind(crate::local::PROVIDER)
            .fetch_all(&mut *tx)
            .await?;
            files.extend(stored);
        }
        for album in &going_albums {
            sqlx::query("DELETE FROM album_track WHERE album_id = ?")
                .bind(album)
                .execute(&mut *tx)
                .await?;
            report.albums += sqlx::query("DELETE FROM album WHERE id = ?")
                .bind(album)
                .execute(&mut *tx)
                .await?
                .rows_affected();
        }
        for track in &going_tracks {
            sqlx::query("DELETE FROM album_track WHERE track_id = ?")
                .bind(track)
                .execute(&mut *tx)
                .await?;
            report.tracks += sqlx::query("DELETE FROM track WHERE id = ?")
                .bind(track)
                .execute(&mut *tx)
                .await?
                .rows_affected();
        }
        tx.commit().await?;
        for file in files {
            self.audio.remove(&file).await;
        }
        report.artists += self.forget_uncredited(now).await?;
        Ok(())
    }

    /// Removes artists nothing credits and nobody follows.
    async fn forget_uncredited(&self, now: SystemTime) -> sqlx::Result<u64> {
        let candidates: Vec<Uuid> = sqlx::query_scalar(
            "SELECT id FROM artist a
             WHERE NOT EXISTS (SELECT 1 FROM album_artist c WHERE c.artist_id = a.id)
               AND NOT EXISTS (SELECT 1 FROM track_artist c WHERE c.artist_id = a.id)
               AND NOT EXISTS (SELECT 1 FROM library_artist l WHERE l.artist_id = a.id)",
        )
        .fetch_all(&self.db)
        .await?;
        let fresh_since = now.checked_sub(GRACE).unwrap_or(UNIX_EPOCH);
        let mut removed = 0;
        for artist in candidates
            .into_iter()
            .filter(|id| created(id).is_some_and(|at| at <= fresh_since))
        {
            removed += sqlx::query(
                "DELETE FROM artist WHERE id = ?
                   AND NOT EXISTS (SELECT 1 FROM album_artist c WHERE c.artist_id = ?1)
                   AND NOT EXISTS (SELECT 1 FROM track_artist c WHERE c.artist_id = ?1)
                   AND NOT EXISTS (SELECT 1 FROM library_artist l WHERE l.artist_id = ?1)",
            )
            .bind(artist)
            .execute(&self.db)
            .await?
            .rows_affected();
        }
        Ok(removed)
    }

    /// Lets go of the audio of songs nobody saved: kept for the hours the
    /// administrator says after it last played, or the days for a song
    /// played often, and within the room they allow, the longest unplayed
    /// going first. The music folder is never touched.
    async fn let_audio_go(&self, now: SystemTime, report: &mut Report) -> sqlx::Result<()> {
        let settings = self.limits.get();
        let now_ms = unix_millis(now);
        let rows: Vec<(Uuid, String, Option<i64>, Option<i64>, i64)> = sqlx::query_as(
            "SELECT r.id, r.provider_ref, r.size_bytes,
                    (SELECT MAX(played_at) FROM play p WHERE p.track_id = r.track_id),
                    (SELECT COUNT(*) FROM play p
                     WHERE p.track_id = r.track_id AND p.played_at >= ?)
             FROM rendition r
             WHERE r.provider <> ?
               AND NOT EXISTS (SELECT 1 FROM favorite_track f WHERE f.track_id = r.track_id)
               AND NOT EXISTS (SELECT 1 FROM playlist_entry e WHERE e.track_id = r.track_id)
               AND NOT EXISTS (SELECT 1 FROM album_track at
                               JOIN library_album l ON l.album_id = at.album_id
                               WHERE at.track_id = r.track_id)
               AND NOT EXISTS (SELECT 1 FROM album_track at
                               JOIN collection_item g ON g.album_id = at.album_id
                               WHERE at.track_id = r.track_id)
               AND NOT EXISTS (SELECT 1 FROM share_link s WHERE s.track_id = r.track_id)
               AND NOT EXISTS (SELECT 1 FROM album_track at
                               JOIN share_link s ON s.album_id = at.album_id
                               WHERE at.track_id = r.track_id)",
        )
        .bind(now_ms - POPULAR_WITHIN.as_millis() as i64)
        .bind(crate::local::PROVIDER)
        .fetch_all(&self.db)
        .await?;
        let keep_ms = settings.stream_keep().as_millis() as i64;
        let popular_ms = settings.popular_keep().as_millis() as i64;
        let mut going = Vec::new();
        let mut staying = Vec::new();
        for (id, reference, size, last_played, recent) in rows {
            // Kept from a stream, it may not have been counted as played.
            let stored = created(&id).map_or(0, |at| unix_millis(at));
            let used = last_played.unwrap_or(0).max(stored);
            let since = now_ms - used;
            let size = match size {
                Some(size) => u64::try_from(size).unwrap_or(0),
                None => self
                    .audio
                    .path_of(&reference)
                    .and_then(|path| std::fs::metadata(path).ok())
                    .map_or(0, |metadata| metadata.len()),
            };
            if since < keep_ms || (recent >= POPULAR_PLAYS && since < popular_ms) {
                staying.push((used, id, reference, size));
            } else {
                going.push((id, reference, size));
            }
        }
        staying.sort_by_key(|(used, ..)| std::cmp::Reverse(*used));
        let budget = settings.stream_budget_bytes();
        let mut taken = 0u64;
        for (_, id, reference, size) in staying {
            if taken + size <= budget {
                taken += size;
            } else {
                going.push((id, reference, size));
            }
        }
        for (id, reference, size) in going {
            let removed = sqlx::query("DELETE FROM rendition WHERE id = ?")
                .bind(id)
                .execute(&self.db)
                .await?
                .rows_affected();
            if removed > 0 {
                self.audio.remove(&reference).await;
                report.audio_files += 1;
                report.audio_bytes += size;
            }
        }
        Ok(())
    }
}

/// The bytes of audio kept of songs nobody saved: what the administrator's
/// room for streamed audio is measured against.
pub async fn cached_audio_bytes(db: &SqlitePool) -> sqlx::Result<u64> {
    let bytes: i64 = sqlx::query_scalar(
        "SELECT COALESCE(SUM(r.size_bytes), 0) FROM rendition r
         WHERE r.provider <> ?
           AND NOT EXISTS (SELECT 1 FROM favorite_track f WHERE f.track_id = r.track_id)
           AND NOT EXISTS (SELECT 1 FROM playlist_entry e WHERE e.track_id = r.track_id)
           AND NOT EXISTS (SELECT 1 FROM album_track at
                           JOIN library_album l ON l.album_id = at.album_id
                           WHERE at.track_id = r.track_id)
           AND NOT EXISTS (SELECT 1 FROM album_track at
                           JOIN collection_item g ON g.album_id = at.album_id
                           WHERE at.track_id = r.track_id)",
    )
    .bind(crate::local::PROVIDER)
    .fetch_one(db)
    .await?;
    Ok(u64::try_from(bytes).unwrap_or(0))
}

/// When an ID made by `Uuid::now_v7` was made, as every catalog entry's and
/// rendition's is; `None` for any other kind of ID.
fn created(id: &Uuid) -> Option<SystemTime> {
    let (seconds, nanos) = id.get_timestamp()?.to_unix();
    Some(UNIX_EPOCH + Duration::new(seconds, nanos))
}

fn unix_seconds(at: SystemTime) -> i64 {
    at.duration_since(UNIX_EPOCH)
        .map_or(0, |since| since.as_secs() as i64)
}

fn unix_millis(at: SystemTime) -> i64 {
    at.duration_since(UNIX_EPOCH)
        .map_or(0, |since| since.as_millis() as i64)
}
