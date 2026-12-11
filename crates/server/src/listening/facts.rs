//! How often a person has played a song, an album or an artist, and when
//! first and last: all of time, plays brought in from elsewhere included.

use std::collections::HashMap;

use serde::Serialize;
use sqlx::SqlitePool;
use uuid::Uuid;

use super::imported_counts;
use crate::catalog::store;
use crate::collections::{self, ListedTrack};

/// How often something was played, and when first and last.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize)]
pub struct Counted {
    pub plays: i64,
    /// Unix milliseconds; `None` for what was never played.
    pub first_played: Option<i64>,
    pub last_played: Option<i64>,
}

impl Counted {
    fn with(self, other: Counted) -> Counted {
        let earliest = |a: Option<i64>, b: Option<i64>| match (a, b) {
            (Some(a), Some(b)) => Some(a.min(b)),
            (a, b) => a.or(b),
        };
        let latest = |a: Option<i64>, b: Option<i64>| match (a, b) {
            (Some(a), Some(b)) => Some(a.max(b)),
            (a, b) => a.or(b),
        };
        Counted {
            plays: self.plays + other.plays,
            first_played: earliest(self.first_played, other.first_played),
            last_played: latest(self.last_played, other.last_played),
        }
    }
}

/// The tracks to count plays of.
#[derive(Debug, Clone, Copy)]
enum Of {
    Track(Uuid),
    Album(Uuid),
    Artist(Uuid),
}

/// The counted plays of each of some tracks: those played here, and those
/// brought in of a song that is the track, by its place in the catalog or
/// by its recording.
macro_rules! per_track {
    ($tracks:literal) => {
        concat!(
            "WITH wanted AS (SELECT id, mb_recording_id, duration_ms FROM track WHERE id IN (",
            $tracks,
            "))
             SELECT track_id, COUNT(*), MIN(at), MAX(at) FROM (
                 SELECT p.track_id AS track_id, p.played_at AS at
                 FROM play p
                 WHERE p.account_id = ?1 AND p.track_id IN (SELECT id FROM wanted)
                 UNION ALL
                 SELECT t.id, p.played_at
                 FROM wanted t
                 JOIN imported_song s ON s.track_id = t.id AND s.account_id = ?1
                 JOIN imported_play p ON p.account_id = ?1 AND p.song_id = s.id
                 WHERE ",
            imported_counts!("t.duration_ms"),
            "
                 UNION ALL
                 SELECT t.id, p.played_at
                 FROM wanted t
                 JOIN imported_song s ON s.mb_recording_id = t.mb_recording_id
                                     AND s.track_id IS NULL AND s.account_id = ?1
                 JOIN imported_play p ON p.account_id = ?1 AND p.song_id = s.id
                 WHERE ",
            imported_counts!("t.duration_ms"),
            "
             ) GROUP BY track_id"
        )
    };
}

async fn per_track(db: &SqlitePool, account: Uuid, of: Of) -> sqlx::Result<HashMap<Uuid, Counted>> {
    let (sql, id) = match of {
        Of::Track(id) => (per_track!("SELECT ?2"), id),
        Of::Album(id) => (
            per_track!("SELECT track_id FROM album_track WHERE album_id = ?2"),
            id,
        ),
        Of::Artist(id) => (
            per_track!("SELECT track_id FROM track_artist WHERE artist_id = ?2"),
            id,
        ),
    };
    let rows: Vec<(Uuid, i64, Option<i64>, Option<i64>)> = sqlx::query_as(sql)
        .bind(account)
        .bind(id)
        .fetch_all(db)
        .await?;
    Ok(rows
        .into_iter()
        .map(|(track, plays, first_played, last_played)| {
            (
                track,
                Counted {
                    plays,
                    first_played,
                    last_played,
                },
            )
        })
        .collect())
}

fn together(counts: &HashMap<Uuid, Counted>) -> Counted {
    counts
        .values()
        .fold(Counted::default(), |all, one| all.with(*one))
}

/// How often the account has played a track. `None` for a track the
/// catalog does not have.
pub async fn track(db: &SqlitePool, account: Uuid, track: Uuid) -> sqlx::Result<Option<Counted>> {
    if !store::track_exists(db, track).await? {
        return Ok(None);
    }
    Ok(Some(together(
        &per_track(db, account, Of::Track(track)).await?,
    )))
}

/// One of an album's tracks, with how often it was played.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct TrackPlays {
    pub track_id: Uuid,
    pub plays: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct AlbumHeard {
    #[serde(flatten)]
    pub counted: Counted,
    /// Those of its tracks that were played, in the album's order.
    pub tracks: Vec<TrackPlays>,
}

/// How often the account has played an album's tracks, together and each.
/// `None` for an album the catalog does not have.
pub async fn album(
    db: &SqlitePool,
    account: Uuid,
    album: Uuid,
) -> sqlx::Result<Option<AlbumHeard>> {
    let order: Vec<Uuid> = sqlx::query_scalar(
        "SELECT track_id FROM album_track WHERE album_id = ? ORDER BY disc, position",
    )
    .bind(album)
    .fetch_all(db)
    .await?;
    if order.is_empty() {
        let known: bool = sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM album WHERE id = ?)")
            .bind(album)
            .fetch_one(db)
            .await?;
        if !known {
            return Ok(None);
        }
    }
    let counts = per_track(db, account, Of::Album(album)).await?;
    let mut seen = std::collections::HashSet::new();
    let tracks = order
        .into_iter()
        .filter(|track| seen.insert(*track))
        .filter_map(|track| {
            counts.get(&track).map(|counted| TrackPlays {
                track_id: track,
                plays: counted.plays,
            })
        })
        .collect();
    Ok(Some(AlbumHeard {
        counted: together(&counts),
        tracks,
    }))
}

/// A song of an artist's, with how often it was played.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct TopSong {
    #[serde(flatten)]
    pub listed: ListedTrack,
    pub plays: i64,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct ArtistHeard {
    #[serde(flatten)]
    pub counted: Counted,
    /// The account's most played of their songs: empty until enough
    /// different ones have been played.
    pub top: Vec<TopSong>,
}

/// How many of an artist's songs are listed as most played, and how many
/// different ones must have been played before any are.
const TOP_SONGS: usize = 5;

/// How often the account has played songs crediting an artist, and which
/// most. Plays brought in of songs of theirs the catalog has no track for
/// count too, toward how often. `None` for an artist the catalog does not
/// have.
pub async fn artist(
    db: &SqlitePool,
    account: Uuid,
    artist: Uuid,
) -> sqlx::Result<Option<ArtistHeard>> {
    let known: Option<(Option<Uuid>,)> =
        sqlx::query_as("SELECT mb_artist_id FROM artist WHERE id = ?")
            .bind(artist)
            .fetch_optional(db)
            .await?;
    let Some((mbid,)) = known else {
        return Ok(None);
    };
    let counts = per_track(db, account, Of::Artist(artist)).await?;
    let mut counted = together(&counts);
    if let Some(mbid) = mbid {
        // Songs of theirs known only by what an import names: found to be
        // theirs, with no track here to count them on.
        let (plays, first_played, last_played): (i64, Option<i64>, Option<i64>) =
            sqlx::query_as(concat!(
                "SELECT COUNT(*), MIN(p.played_at), MAX(p.played_at)
                 FROM imported_song s
                 JOIN imported_play p ON p.account_id = ?1 AND p.song_id = s.id
                 WHERE s.account_id = ?1 AND s.mb_artist_id = ?2 AND s.track_id IS NULL
                   AND NOT EXISTS (SELECT 1 FROM track t
                                   WHERE t.mb_recording_id = s.mb_recording_id)
                   AND ",
                imported_counts!("NULL")
            ))
            .bind(account)
            .bind(mbid)
            .fetch_one(db)
            .await?;
        counted = counted.with(Counted {
            plays,
            first_played,
            last_played,
        });
    }

    let mut most: Vec<(Uuid, Counted)> = counts.into_iter().collect();
    let top = if most.len() < TOP_SONGS {
        Vec::new()
    } else {
        most.sort_by(|(a_id, a), (b_id, b)| {
            b.plays
                .cmp(&a.plays)
                .then(b.last_played.cmp(&a.last_played))
                .then(a_id.cmp(b_id))
        });
        most.truncate(TOP_SONGS);
        let ids: Vec<Uuid> = most.iter().map(|(id, _)| *id).collect();
        let mut listed = collections::listed(db, &ids).await?;
        most.into_iter()
            .filter_map(|(id, counted)| {
                listed.remove(&id).map(|listed| TopSong {
                    listed,
                    plays: counted.plays,
                })
            })
            .collect()
    };
    Ok(Some(ArtistHeard { counted, top }))
}

/// How often the account has played each catalog track, and when last:
/// what the library's songs are ordered by, most played first.
pub async fn every_track(
    db: &SqlitePool,
    account: Uuid,
) -> sqlx::Result<HashMap<Uuid, (i64, i64)>> {
    let rows: Vec<(Uuid, i64, i64)> = sqlx::query_as(concat!(
        "SELECT track_id, COUNT(*), MAX(at) FROM (
             SELECT track_id, played_at AS at FROM play WHERE account_id = ?1
             UNION ALL
             SELECT COALESCE(s.track_id, t2.id) AS track_id, p.played_at
             FROM imported_play p
             JOIN imported_song s ON s.id = p.song_id
             LEFT JOIN track t1 ON t1.id = s.track_id
             LEFT JOIN track t2 ON s.track_id IS NULL AND t2.mb_recording_id = s.mb_recording_id
             WHERE p.account_id = ?1 AND COALESCE(s.track_id, t2.id) IS NOT NULL AND ",
        imported_counts!("COALESCE(t1.duration_ms, t2.duration_ms)"),
        "
         ) GROUP BY track_id"
    ))
    .bind(account)
    .fetch_all(db)
    .await?;
    Ok(rows
        .into_iter()
        .map(|(track, plays, last)| (track, (plays, last)))
        .collect())
}
