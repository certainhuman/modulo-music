//! Recommendations, for the app's Home: albums someone played lately, what
//! artists they follow have just released, albums they may like from what
//! they play and favourite, what others on the server play, and artists
//! like theirs.
//!
//! Recommendations are worked out when asked for, from the database alone,
//! so they come at once. What they draw on from outside (artists like the
//! ones people here play, from ListenBrainz, and those artists' best-known
//! albums, from MusicBrainz) is fetched in the background beforehand, a
//! little at a time as MusicBrainz asks, and kept for a week.

use std::collections::HashSet;
use std::sync::{Arc, PoisonError, RwLock};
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
/// How often what followed artists have released is fetched again.
const RELEASES_EVERY: Duration = Duration::from_secs(24 * 60 * 60);
/// How far back their releases are kept, and how far back they are new.
const RELEASES_KEPT_FOR: Duration = Duration::from_secs(365 * 24 * 60 * 60);
const NEW_FOR: Duration = Duration::from_secs(90 * 24 * 60 * 60);
/// The most of an artist's releases looked at.
const MOST_RELEASES: u32 = 300;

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
    /// The whole date, for a new release.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub released: Option<String>,
    /// Whether the server has audio for any of its tracks.
    pub playable: bool,
}

/// An artist to suggest.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ArtistSuggestion {
    pub musicbrainz_id: Uuid,
    pub name: String,
    /// Set when the catalog has them.
    pub catalog_id: Option<Uuid>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Section {
    /// `jump_back_in`, `new_releases`, `your_artists`, `others_playing`,
    /// `similar_artists` or `artists_to_try`.
    pub kind: &'static str,
    pub title: String,
    pub albums: Vec<Suggestion>,
    /// For a section of artists rather than albums.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub artists: Vec<ArtistSuggestion>,
}

impl Section {
    fn of_albums(kind: &'static str, title: impl Into<String>, albums: Vec<Suggestion>) -> Self {
        Self {
            kind,
            title: title.into(),
            albums,
            artists: Vec::new(),
        }
    }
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
                released: None,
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
            released: None,
            playable: false,
        }));
    }
    albums.truncate(SECTION_SIZE);
    Ok(albums)
}

/// The albums `account` played lately, the most recent first.
async fn jump_back_in(db: &SqlitePool, account: Uuid) -> sqlx::Result<Vec<Suggestion>> {
    let ids: Vec<Uuid> = sqlx::query_scalar(
        "SELECT at.album_id
         FROM play p JOIN album_track at ON at.track_id = p.track_id
         WHERE p.account_id = ?
         GROUP BY at.album_id
         ORDER BY MAX(p.played_at) DESC
         LIMIT ?",
    )
    .bind(account)
    .bind(SECTION_SIZE as i64)
    .fetch_all(db)
    .await?;
    catalog_albums(db, &ids).await
}

/// The date, as MusicBrainz writes them, from which a release is new.
fn new_since() -> String {
    date_of(now().saturating_sub(NEW_FOR))
}

/// `YYYY-MM-DD` of a time since the Unix epoch, in UTC.
pub fn date_of(since_epoch: Duration) -> String {
    // Howard Hinnant's days-to-civil.
    let days = (since_epoch.as_secs() / 86_400) as i64 + 719_468;
    let era = days.div_euclid(146_097);
    let day_of_era = days - era * 146_097;
    let year_of_era =
        (day_of_era - day_of_era / 1460 + day_of_era / 36_524 - day_of_era / 146_096) / 365;
    let day_of_year = day_of_era - (365 * year_of_era + year_of_era / 4 - year_of_era / 100);
    let month_index = (5 * day_of_year + 2) / 153;
    let day = day_of_year - (153 * month_index + 2) / 5 + 1;
    let month = if month_index < 10 {
        month_index + 3
    } else {
        month_index - 9
    };
    let year = year_of_era + era * 400 + i64::from(month <= 2);
    format!("{year:04}-{month:02}-{day:02}")
}

/// A row of [`new_releases`]: release group, title, date, artist, catalog
/// album, and whether it has audio.
type NewRelease = (Uuid, String, Option<String>, String, Option<Uuid>, bool);

/// What the artists `account` follows have released lately, the newest
/// first. Only releases with a day of release count: a year alone could be
/// any time in it.
async fn new_releases(db: &SqlitePool, account: Uuid) -> sqlx::Result<Vec<Suggestion>> {
    let rows: Vec<NewRelease> = sqlx::query_as(
        "SELECT r.release_group_mbid, r.title, r.first_release_date, ar.name, a.id,
                EXISTS (
                    SELECT 1 FROM album_track at JOIN rendition rd ON rd.track_id = at.track_id
                    WHERE at.album_id = a.id
                ) AS playable
         FROM library_artist la
         JOIN artist ar ON ar.id = la.artist_id
         JOIN artist_release r ON r.artist_mbid = ar.mb_artist_id
         LEFT JOIN album a ON a.mb_release_group_id = r.release_group_mbid
         WHERE la.account_id = ?
           AND length(r.first_release_date) = 10
           AND r.first_release_date >= ?
         ORDER BY r.first_release_date DESC, r.title
         LIMIT ?",
    )
    .bind(account)
    .bind(new_since())
    .bind(SECTION_SIZE as i64)
    .fetch_all(db)
    .await?;
    Ok(rows
        .into_iter()
        .map(
            |(mbid, title, date, artist, catalog_id, playable)| Suggestion {
                catalog_id,
                musicbrainz_id: Some(mbid),
                title,
                artist,
                year: year(date.as_deref()),
                released: date,
                playable,
            },
        )
        .collect())
}

/// Artists like the ones `account` plays, best match first, but not those
/// already in their library.
async fn artists_to_try(
    db: &SqlitePool,
    account: Uuid,
    seeds: &[Seed],
) -> sqlx::Result<Vec<ArtistSuggestion>> {
    let mut scores: Vec<(Uuid, String, i64)> = Vec::new();
    for seed in seeds {
        let Some(mbid) = seed.mb_artist_id else {
            continue;
        };
        let similar: Vec<(Uuid, String, i64)> = sqlx::query_as(
            "SELECT s.similar_mbid, s.name, s.score FROM similar_artist s
             WHERE s.artist_mbid = ?1
               AND NOT EXISTS (
                   SELECT 1 FROM artist ar
                   WHERE ar.mb_artist_id = s.similar_mbid
                     AND (ar.id IN (SELECT artist_id FROM library_artist WHERE account_id = ?2)
                          OR ar.id IN (SELECT c.artist_id FROM album_artist c
                                       JOIN library_album la ON la.album_id = c.album_id
                                       WHERE la.account_id = ?2))
               )",
        )
        .bind(mbid)
        .bind(account)
        .fetch_all(db)
        .await?;
        for (similar_mbid, name, score) in similar {
            match scores
                .iter_mut()
                .find(|(known, _, _)| *known == similar_mbid)
            {
                Some((_, _, total)) => *total += score,
                None => scores.push((similar_mbid, name, score)),
            }
        }
    }
    let seed_ids: HashSet<Uuid> = seeds.iter().filter_map(|seed| seed.mb_artist_id).collect();
    scores.retain(|(mbid, _, _)| !seed_ids.contains(mbid));
    scores.sort_by(|a, b| b.2.cmp(&a.2).then_with(|| a.1.cmp(&b.1)));
    let mut artists = Vec::new();
    for (musicbrainz_id, name, _) in scores.into_iter().take(SECTION_SIZE) {
        let catalog_id: Option<Uuid> =
            sqlx::query_scalar("SELECT id FROM artist WHERE mb_artist_id = ?")
                .bind(musicbrainz_id)
                .fetch_optional(db)
                .await?;
        artists.push(ArtistSuggestion {
            musicbrainz_id,
            name,
            catalog_id,
        });
    }
    Ok(artists)
}

/// What to suggest to `account`. Sections with nothing in them are left out.
pub async fn recommend(db: &SqlitePool, account: Uuid) -> sqlx::Result<Recommendations> {
    let seeds = seeds(db, Some(account), SEED_ARTISTS).await?;
    let mut sections = vec![
        Section::of_albums(
            "jump_back_in",
            "Jump back in",
            jump_back_in(db, account).await?,
        ),
        Section::of_albums(
            "new_releases",
            "New from artists you follow",
            new_releases(db, account).await?,
        ),
        Section::of_albums(
            "your_artists",
            "More from artists you play",
            more_from(db, account, &seeds).await?,
        ),
        Section::of_albums(
            "others_playing",
            "Others here are playing",
            others_playing(db, account).await?,
        ),
    ];
    let skip: HashSet<Uuid> = seeds.iter().filter_map(|seed| seed.mb_artist_id).collect();
    for seed in seeds.iter().take(3) {
        let Some(mbid) = seed.mb_artist_id else {
            continue;
        };
        sections.push(Section::of_albums(
            "similar_artists",
            format!("Artists like {}", seed.name),
            like(db, mbid, &skip).await?,
        ));
    }
    sections.push(Section {
        kind: "artists_to_try",
        title: "Artists you might like".into(),
        albums: Vec::new(),
        artists: artists_to_try(db, account, &seeds).await?,
    });
    sections.retain(|section| !section.albums.is_empty() || !section.artists.is_empty());
    Ok(Recommendations { sections })
}

/// Fetches, in the background, what recommendations draw on from outside.
pub struct Discovery {
    db: SqlitePool,
    musicbrainz: Arc<MusicBrainz>,
    /// Changed on the Administration page; `None` while it is off.
    listenbrainz: RwLock<Option<Arc<ListenBrainz>>>,
}

/// What one round of background work did.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Round {
    pub similar: u32,
    pub albums: u32,
    /// Followed artists whose releases were fetched.
    pub releases: u32,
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
            listenbrainz: RwLock::new(listenbrainz.map(Arc::new)),
        }
    }

    /// Asks `listenbrainz` for similar artists from the next round on, or,
    /// with `None`, nobody.
    pub fn set_listenbrainz(&self, listenbrainz: Option<ListenBrainz>) {
        *self
            .listenbrainz
            .write()
            .unwrap_or_else(PoisonError::into_inner) = listenbrainz.map(Arc::new);
    }

    fn listenbrainz(&self) -> Option<Arc<ListenBrainz>> {
        self.listenbrainz
            .read()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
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

        if let Some(listenbrainz) = self.listenbrainz() {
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

        // What artists people follow have released lately, newest news
        // first in line.
        let followed: Vec<Uuid> = sqlx::query_scalar(
            "SELECT DISTINCT ar.mb_artist_id
             FROM library_artist la JOIN artist ar ON ar.id = la.artist_id
             LEFT JOIN artist_release_fetch f ON f.artist_mbid = ar.mb_artist_id
             WHERE ar.mb_artist_id IS NOT NULL
               AND (f.fetched_at IS NULL OR f.fetched_at < ?)
             ORDER BY f.fetched_at",
        )
        .bind(unix_seconds() - RELEASES_EVERY.as_secs() as i64)
        .fetch_all(&self.db)
        .await?;
        for artist in followed {
            if lookups >= LOOKUPS_PER_ROUND {
                break;
            }
            lookups += 1;
            let fetched = self
                .musicbrainz
                .release_groups_by_artist(artist, MOST_RELEASES)
                .await;
            let error = match fetched {
                Ok(releases) => {
                    let since = date_of(now().saturating_sub(RELEASES_KEPT_FOR));
                    let mut tx = self.db.begin().await?;
                    sqlx::query("DELETE FROM artist_release WHERE artist_mbid = ?")
                        .bind(artist)
                        .execute(&mut *tx)
                        .await?;
                    for release in releases.iter().filter(|release| {
                        release
                            .first_release_date
                            .as_deref()
                            .is_some_and(|date| date >= since.as_str())
                    }) {
                        sqlx::query(
                            "INSERT OR REPLACE INTO artist_release
                                 (artist_mbid, release_group_mbid, title, kind, first_release_date)
                             VALUES (?, ?, ?, ?, ?)",
                        )
                        .bind(artist)
                        .bind(release.id)
                        .bind(&release.title)
                        .bind(&release.primary_type)
                        .bind(&release.first_release_date)
                        .execute(&mut *tx)
                        .await?;
                    }
                    tx.commit().await?;
                    round.releases += 1;
                    None
                }
                Err(error) => {
                    tracing::info!(%error, "could not ask MusicBrainz what an artist released");
                    round.failed += 1;
                    Some(error.to_string())
                }
            };
            sqlx::query(
                "INSERT INTO artist_release_fetch (artist_mbid, fetched_at, error) VALUES (?, ?, ?)
                 ON CONFLICT (artist_mbid) DO UPDATE SET
                     fetched_at = excluded.fetched_at, error = excluded.error",
            )
            .bind(artist)
            .bind(unix_seconds())
            .bind(error)
            .execute(&self.db)
            .await?;
        }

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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dates_are_written_as_musicbrainz_writes_them() {
        for (seconds, date) in [
            (0, "1970-01-01"),
            (951_782_400, "2000-02-29"),
            (1_735_603_200 + 86_399, "2024-12-31"),
            (1_794_873_600, "2026-11-17"),
        ] {
            assert_eq!(date_of(Duration::from_secs(seconds)), date);
        }
    }
}
