//! Recommendations: albums someone may like, from what they play and
//! favourite, what others on the server play, and artists like theirs.
//!
//! Recommendations are worked out when asked for, from the database alone,
//! so they come at once. What they draw on from outside (artists like the
//! ones people here play, from ListenBrainz, and those artists' best-known
//! albums, from MusicBrainz) is fetched in the background beforehand, a
//! little at a time as MusicBrainz asks, and kept for a week.

use std::collections::HashSet;
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde::Serialize;
use sqlx::SqlitePool;
use uuid::Uuid;

use crate::listenbrainz::ListenBrainz;
use crate::musicbrainz::MusicBrainz;

/// How long what was fetched is trusted before it is fetched again.
const KEEP_FOR: Duration = Duration::from_secs(7 * 24 * 60 * 60);
/// How often the background work looks for something to fetch.
const LOOK_EVERY: Duration = Duration::from_secs(10 * 60);
/// How far back plays count, and how quickly they count for less: a play a
/// month ago counts half as much as one today.
const PLAYS_SINCE: Duration = Duration::from_secs(90 * 24 * 60 * 60);
const HALF_LIFE_MS: f64 = 30.0 * 24.0 * 60.0 * 60.0 * 1000.0;
/// A favourite counts as this many plays today.
const FAVOURITE_WEIGHT: f64 = 3.0;
/// What others play counts for the last month.
const OTHERS_SINCE: Duration = Duration::from_secs(30 * 24 * 60 * 60);
/// An album shows as what others play only once this many other people
/// have played it, so it never shows what one particular person plays.
const FEWEST_OTHER_LISTENERS: i64 = 2;
/// How many of someone's artists recommendations start from.
const SEED_ARTISTS: u32 = 5;
/// How many artists like each are looked at, and albums of each.
const SIMILAR_PER_ARTIST: usize = 5;
const ALBUMS_PER_ARTIST: usize = 2;
/// Albums in one section.
const SECTION_SIZE: usize = 12;
/// MusicBrainz lookups in one round of background work.
const LOOKUPS_PER_ROUND: usize = 20;

fn now() -> Duration {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
}

fn unix_seconds() -> i64 {
    now().as_secs() as i64
}

/// An album to suggest: from the catalog, or from MusicBrainz to be added.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Suggestion {
    /// Set when the catalog has it.
    pub catalog_id: Option<Uuid>,
    /// The MusicBrainz release group, which adding it takes.
    pub musicbrainz_id: Option<Uuid>,
    pub title: String,
    pub artist: String,
    /// `YYYY`, when known.
    pub year: Option<String>,
    /// Whether the server has audio for any of its tracks.
    pub playable: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Section {
    /// `your_artists`, `others_playing` or `similar_artists`.
    pub kind: &'static str,
    pub title: String,
    pub albums: Vec<Suggestion>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Recommendations {
    pub sections: Vec<Section>,
}

/// One of the artists someone listens to most.
#[derive(Debug, Clone, sqlx::FromRow)]
struct Seed {
    id: Uuid,
    mb_artist_id: Option<Uuid>,
    name: String,
}

/// The artists `account` listens to most, by recent plays and favourites.
/// With no account, everyone's.
async fn seeds(db: &SqlitePool, account: Option<Uuid>, limit: u32) -> sqlx::Result<Vec<Seed>> {
    let now_ms = now().as_millis() as i64;
    let since = now_ms - PLAYS_SINCE.as_millis() as i64;
    sqlx::query_as(
        "WITH heard AS (
             SELECT track_id, SUM(1.0 / (1.0 + (?1 - played_at) / ?2)) AS weight
             FROM play
             WHERE played_at > ?3 AND (?4 IS NULL OR account_id = ?4)
             GROUP BY track_id
             UNION ALL
             SELECT track_id, ?5 FROM favourite_track WHERE ?4 IS NULL OR account_id = ?4
         )
         SELECT a.id, a.mb_artist_id, a.name
         FROM heard h
         JOIN track_artist ta ON ta.track_id = h.track_id
         JOIN artist a ON a.id = ta.artist_id
         GROUP BY a.id
         ORDER BY SUM(h.weight) DESC, a.name
         LIMIT ?6",
    )
    .bind(now_ms)
    .bind(HALF_LIFE_MS)
    .bind(since)
    .bind(account)
    .bind(FAVOURITE_WEIGHT)
    .bind(limit)
    .fetch_all(db)
    .await
}

#[derive(sqlx::FromRow)]
struct AlbumRow {
    id: Uuid,
    mb_release_group_id: Option<Uuid>,
    title: String,
    first_release_date: Option<String>,
    artist: Option<String>,
    playable: bool,
}

/// The catalog's albums with these IDs, as suggestions, in the order given.
async fn catalog_albums(db: &SqlitePool, ids: &[Uuid]) -> sqlx::Result<Vec<Suggestion>> {
    let mut found = Vec::with_capacity(ids.len());
    for id in ids {
        let row: Option<AlbumRow> = sqlx::query_as(
            "SELECT a.id, a.mb_release_group_id, a.title, a.first_release_date,
                    (SELECT group_concat(credited_name || join_phrase, '' ORDER BY position)
                     FROM album_artist WHERE album_id = a.id) AS artist,
                    EXISTS (
                        SELECT 1 FROM album_track at JOIN rendition r ON r.track_id = at.track_id
                        WHERE at.album_id = a.id
                    ) AS playable
             FROM album a WHERE a.id = ?",
        )
        .bind(id)
        .fetch_optional(db)
        .await?;
        if let Some(row) = row {
            found.push(Suggestion {
                catalog_id: Some(row.id),
                musicbrainz_id: row.mb_release_group_id,
                title: row.title,
                artist: row.artist.unwrap_or_default(),
                year: year(row.first_release_date.as_deref()),
                playable: row.playable,
            });
        }
    }
    Ok(found)
}

fn year(date: Option<&str>) -> Option<String> {
    date.filter(|date| date.len() >= 4)
        .map(|date| date[..4].to_owned())
}

/// Albums by `artists` that `account` has not played any of.
async fn more_from(
    db: &SqlitePool,
    account: Uuid,
    artists: &[Seed],
) -> sqlx::Result<Vec<Suggestion>> {
    let mut ids: Vec<Uuid> = Vec::new();
    for artist in artists {
        let albums: Vec<Uuid> = sqlx::query_scalar(
            "SELECT DISTINCT aa.album_id
             FROM album_artist aa
             JOIN album a ON a.id = aa.album_id
             WHERE aa.artist_id = ?1
               AND NOT EXISTS (
                   SELECT 1 FROM album_track at JOIN play p ON p.track_id = at.track_id
                   WHERE at.album_id = aa.album_id AND p.account_id = ?2
               )
             ORDER BY a.first_release_date DESC",
        )
        .bind(artist.id)
        .bind(account)
        .fetch_all(db)
        .await?;
        for album in albums {
            if !ids.contains(&album) && ids.len() < SECTION_SIZE {
                ids.push(album);
            }
        }
    }
    catalog_albums(db, &ids).await
}

/// Albums other people here have played lately and `account` has not.
async fn others_playing(db: &SqlitePool, account: Uuid) -> sqlx::Result<Vec<Suggestion>> {
    let since = (now() - OTHERS_SINCE).as_millis() as i64;
    let ids: Vec<Uuid> = sqlx::query_scalar(
        "SELECT at.album_id
         FROM play p JOIN album_track at ON at.track_id = p.track_id
         WHERE p.account_id <> ?1 AND p.played_at > ?2
           AND NOT EXISTS (
               SELECT 1 FROM album_track mine JOIN play p2 ON p2.track_id = mine.track_id
               WHERE mine.album_id = at.album_id AND p2.account_id = ?1
           )
         GROUP BY at.album_id
         HAVING COUNT(DISTINCT p.account_id) >= ?3
         ORDER BY COUNT(DISTINCT p.account_id) DESC, COUNT(*) DESC
         LIMIT ?4",
    )
    .bind(account)
    .bind(since)
    .bind(FEWEST_OTHER_LISTENERS)
    .bind(SECTION_SIZE as i64)
    .fetch_all(db)
    .await?;
    catalog_albums(db, &ids).await
}

/// Albums by artists like `seed`: from the catalog where it has them, and
/// otherwise their best-known albums, to be added.
async fn like(db: &SqlitePool, seed: Uuid, skip: &HashSet<Uuid>) -> sqlx::Result<Vec<Suggestion>> {
    let similar: Vec<(Uuid, String)> = sqlx::query_as(
        "SELECT similar_mbid, name FROM similar_artist
         WHERE artist_mbid = ? ORDER BY score DESC",
    )
    .bind(seed)
    .fetch_all(db)
    .await?;
    let mut albums = Vec::new();
    for (artist_mbid, name) in similar
        .into_iter()
        .filter(|(mbid, _)| !skip.contains(mbid))
        .take(SIMILAR_PER_ARTIST)
    {
        let in_catalog: Vec<Uuid> = sqlx::query_scalar(
            "SELECT DISTINCT aa.album_id
             FROM album_artist aa JOIN artist ar ON ar.id = aa.artist_id
             JOIN album a ON a.id = aa.album_id
             WHERE ar.mb_artist_id = ?
             ORDER BY a.first_release_date
             LIMIT ?",
        )
        .bind(artist_mbid)
        .bind(ALBUMS_PER_ARTIST as i64)
        .fetch_all(db)
        .await?;
        if !in_catalog.is_empty() {
            albums.extend(catalog_albums(db, &in_catalog).await?);
            continue;
        }
        let known: Vec<(Uuid, String, Option<String>)> = sqlx::query_as(
            "SELECT release_group_mbid, title, first_release_date FROM artist_album
             WHERE artist_mbid = ? ORDER BY release_count DESC LIMIT ?",
        )
        .bind(artist_mbid)
        .bind(ALBUMS_PER_ARTIST as i64)
        .fetch_all(db)
        .await?;
        albums.extend(known.into_iter().map(|(mbid, title, date)| Suggestion {
            catalog_id: None,
            musicbrainz_id: Some(mbid),
            title,
            artist: name.clone(),
            year: year(date.as_deref()),
            playable: false,
        }));
    }
    albums.truncate(SECTION_SIZE);
    Ok(albums)
}

/// What to suggest to `account`. Sections with nothing in them are left out.
pub async fn recommend(db: &SqlitePool, account: Uuid) -> sqlx::Result<Recommendations> {
    let seeds = seeds(db, Some(account), SEED_ARTISTS).await?;
    let mut sections = vec![
        Section {
            kind: "your_artists",
            title: "More from artists you play".into(),
            albums: more_from(db, account, &seeds).await?,
        },
        Section {
            kind: "others_playing",
            title: "Others here are playing".into(),
            albums: others_playing(db, account).await?,
        },
    ];
    let skip: HashSet<Uuid> = seeds.iter().filter_map(|seed| seed.mb_artist_id).collect();
    for seed in seeds.iter().take(3) {
        let Some(mbid) = seed.mb_artist_id else {
            continue;
        };
        sections.push(Section {
            kind: "similar_artists",
            title: format!("Artists like {}", seed.name),
            albums: like(db, mbid, &skip).await?,
        });
    }
    sections.retain(|section| !section.albums.is_empty());
    Ok(Recommendations { sections })
}

/// Fetches, in the background, what recommendations draw on from outside.
pub struct Discovery {
    db: SqlitePool,
    musicbrainz: Arc<MusicBrainz>,
    listenbrainz: Option<ListenBrainz>,
}

/// What one round of background work did.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Round {
    pub similar: u32,
    pub albums: u32,
    pub failed: u32,
}

impl Discovery {
    pub fn new(
        db: SqlitePool,
        musicbrainz: Arc<MusicBrainz>,
        listenbrainz: Option<ListenBrainz>,
    ) -> Self {
        Self {
            db,
            musicbrainz,
            listenbrainz,
        }
    }

    pub fn start(self: Arc<Self>) {
        tokio::spawn(async move {
            loop {
                match self.run_round().await {
                    Ok(round) if round != Round::default() => {
                        tracing::info!(?round, "fetched what recommendations draw on");
                    }
                    Ok(_) => {}
                    Err(error) => tracing::error!(%error, "could not prepare recommendations"),
                }
                tokio::time::sleep(LOOK_EVERY).await;
            }
        });
    }

    async fn stale(&self, kind: &str, artist: Uuid) -> sqlx::Result<bool> {
        let fetched: Option<i64> = sqlx::query_scalar(
            "SELECT fetched_at FROM discovery_fetch WHERE kind = ? AND artist_mbid = ?",
        )
        .bind(kind)
        .bind(artist)
        .fetch_optional(&self.db)
        .await?;
        Ok(fetched.is_none_or(|at| unix_seconds() - at > KEEP_FOR.as_secs() as i64))
    }

    async fn note(&self, kind: &str, artist: Uuid, error: Option<String>) -> sqlx::Result<()> {
        sqlx::query(
            "INSERT INTO discovery_fetch (kind, artist_mbid, fetched_at, error) VALUES (?, ?, ?, ?)
             ON CONFLICT (kind, artist_mbid) DO UPDATE SET
                 fetched_at = excluded.fetched_at, error = excluded.error",
        )
        .bind(kind)
        .bind(artist)
        .bind(unix_seconds())
        .bind(error)
        .execute(&self.db)
        .await?;
        Ok(())
    }

    /// Fetches what is missing or out of date, a little at a time: artists
    /// like the ones people here play most, and those artists' albums.
    pub async fn run_round(&self) -> sqlx::Result<Round> {
        let mut round = Round::default();
        let seeds = seeds(&self.db, None, SEED_ARTISTS * 2).await?;
        let seed_ids: Vec<Uuid> = seeds.iter().filter_map(|seed| seed.mb_artist_id).collect();

        if let Some(listenbrainz) = &self.listenbrainz {
            for &artist in &seed_ids {
                if !self.stale("similar", artist).await? {
                    continue;
                }
                match listenbrainz.similar_artists(artist).await {
                    Ok(similar) => {
                        let mut tx = self.db.begin().await?;
                        sqlx::query("DELETE FROM similar_artist WHERE artist_mbid = ?")
                            .bind(artist)
                            .execute(&mut *tx)
                            .await?;
                        for other in similar.iter().take(20) {
                            sqlx::query(
                                "INSERT OR REPLACE INTO similar_artist
                                     (artist_mbid, similar_mbid, name, score)
                                 VALUES (?, ?, ?, ?)",
                            )
                            .bind(artist)
                            .bind(other.musicbrainz_id)
                            .bind(&other.name)
                            .bind(other.score)
                            .execute(&mut *tx)
                            .await?;
                        }
                        tx.commit().await?;
                        self.note("similar", artist, None).await?;
                        round.similar += 1;
                    }
                    Err(error) => {
                        tracing::info!(%error, "could not ask ListenBrainz for similar artists");
                        self.note("similar", artist, Some(error.to_string()))
                            .await?;
                        round.failed += 1;
                    }
                }
            }
        }

        // The albums of the artists that recommendations would show.
        let mut wanted: Vec<Uuid> = Vec::new();
        for &artist in &seed_ids {
            let similar: Vec<Uuid> = sqlx::query_scalar(
                "SELECT similar_mbid FROM similar_artist
                 WHERE artist_mbid = ? ORDER BY score DESC LIMIT ?",
            )
            .bind(artist)
            .bind((SIMILAR_PER_ARTIST + SEED_ARTISTS as usize) as i64)
            .fetch_all(&self.db)
            .await?;
            wanted.extend(
                similar
                    .into_iter()
                    .filter(|other| !seed_ids.contains(other)),
            );
        }
        let mut lookups = 0;
        for artist in wanted {
            if lookups >= LOOKUPS_PER_ROUND {
                break;
            }
            if !self.stale("albums", artist).await? {
                continue;
            }
            let in_catalog: bool = sqlx::query_scalar(
                "SELECT EXISTS (
                     SELECT 1 FROM album_artist aa JOIN artist ar ON ar.id = aa.artist_id
                     WHERE ar.mb_artist_id = ?
                 )",
            )
            .bind(artist)
            .fetch_one(&self.db)
            .await?;
            if in_catalog {
                continue;
            }
            lookups += 1;
            match self.musicbrainz.artist_albums(artist).await {
                Ok(albums) => {
                    let mut tx = self.db.begin().await?;
                    sqlx::query("DELETE FROM artist_album WHERE artist_mbid = ?")
                        .bind(artist)
                        .execute(&mut *tx)
                        .await?;
                    for album in albums.iter().take(5) {
                        sqlx::query(
                            "INSERT OR REPLACE INTO artist_album
                                 (artist_mbid, release_group_mbid, title, first_release_date, release_count)
                             VALUES (?, ?, ?, ?, ?)",
                        )
                        .bind(artist)
                        .bind(album.id)
                        .bind(&album.title)
                        .bind(&album.first_release_date)
                        .bind(album.release_count.unwrap_or(0))
                        .execute(&mut *tx)
                        .await?;
                    }
                    tx.commit().await?;
                    self.note("albums", artist, None).await?;
                    round.albums += 1;
                }
                Err(error) => {
                    tracing::info!(%error, "could not ask MusicBrainz for an artist's albums");
                    self.note("albums", artist, Some(error.to_string())).await?;
                    round.failed += 1;
                }
            }
        }
        Ok(round)
    }
}
