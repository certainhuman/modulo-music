//! What a person brings in from another service's export: their listening
//! history there, and their playlists, liked songs, saved albums and
//! followed artists.
//!
//! The app reads the export on the device and sends only what is kept
//! here, in pieces: the file itself never reaches the server. Plays are
//! kept at once, in tables of their own and never in `play`, so nothing
//! that reads `play` is changed by an import. The songs named are then
//! found in the background ([`job`]), and each list is made, as a
//! playlist, as favorites, as library albums or as follows, once it is all
//! here and every item of it is settled.

pub(crate) mod job;
pub(crate) mod matching;

use serde::{Deserialize, Serialize};
use sqlx::{SqliteConnection, SqlitePool};
use uuid::Uuid;

use crate::names;
use crate::plays::{cut, offset, one_of};
use crate::time::unix_secs;

pub use job::Importer;

/// The services whose exports can be brought in.
pub const SERVICES: [&str; 3] = ["spotify", "apple_music", "youtube_music"];

/// Plays taken in one request.
pub const MOST_PLAYS: usize = 1000;

/// Items of lists taken in one request, over all its pieces.
pub const MOST_ITEMS: usize = 2000;

/// The most a name kept from an export may be, in characters.
const NAME_LENGTH: usize = 300;
const EXT_ID_LENGTH: usize = 200;
const PLATFORM_LENGTH: usize = 40;

/// What is not found is listed this many at a time, at most.
pub const MOST_MISSING: u32 = 1000;

/// One play somewhere else, as the app read it from the export.
#[derive(Debug, Clone, Default, Deserialize)]
pub struct PlayIn {
    /// Unix milliseconds, when it began.
    pub at: i64,
    #[serde(default)]
    pub listened_ms: Option<i64>,
    #[serde(default)]
    pub ended: Option<String>,
    #[serde(default)]
    pub utc_offset_min: Option<i64>,
    #[serde(default)]
    pub platform: Option<String>,
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub artist: Option<String>,
    #[serde(default)]
    pub album: Option<String>,
    #[serde(default)]
    pub ext_id: Option<String>,
    #[serde(default)]
    pub duration_ms: Option<i64>,
}

/// Part of a list: a playlist's songs, the liked songs, the saved albums
/// or the followed artists, from the place `from` on.
#[derive(Debug, Clone, Deserialize)]
pub struct ListPiece {
    pub key: String,
    pub kind: String,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub from: i64,
    #[serde(default)]
    pub items: Vec<ItemIn>,
}

#[derive(Debug, Clone, Default, Deserialize)]
pub struct ItemIn {
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub artist: Option<String>,
    #[serde(default)]
    pub album: Option<String>,
    #[serde(default)]
    pub ext_id: Option<String>,
    #[serde(default)]
    pub duration_ms: Option<i64>,
    /// Unix milliseconds, when it was added there.
    #[serde(default)]
    pub added_at: Option<i64>,
}

/// Why something sent for an import was not taken.
#[derive(Debug, thiserror::Error)]
pub enum TakeError {
    /// Not the asker's, or not there.
    #[error("no such import")]
    NotFound,
    /// `finish` has been sent for it.
    #[error("this import has been finished")]
    Finished,
    #[error("at most {MOST_PLAYS} plays, or {MOST_ITEMS} items of lists, can be sent at once")]
    TooMany,
    #[error("a list is a playlist, liked, albums or artists")]
    UnknownKind,
    #[error(transparent)]
    Database(#[from] sqlx::Error),
}

/// How many of an import's songs, or of a list's items, are found, still
/// to be looked for, and not found.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize)]
pub struct Counts {
    pub found: i64,
    pub waiting: i64,
    pub missing: i64,
}

/// One list of an import, as the app shows it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ListOut {
    pub id: Uuid,
    pub kind: String,
    pub name: Option<String>,
    pub items: i64,
    pub found: i64,
    pub waiting: i64,
    pub missing: i64,
    /// The playlist it made, once made and while that exists.
    pub playlist_id: Option<Uuid>,
    /// Whether what it makes has been made.
    pub made: bool,
}

/// One import, as the app shows it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ImportOut {
    pub id: Uuid,
    pub service: String,
    pub created_at: i64,
    pub state: String,
    pub plays: i64,
    pub first_play: Option<i64>,
    pub last_play: Option<i64>,
    /// The distinct songs its plays and its lists name.
    pub songs: Counts,
    pub lists: Vec<ListOut>,
}

/// Something an import names that was not found.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Missing {
    pub title: Option<String>,
    pub artist: Option<String>,
    pub album: Option<String>,
}

/// Starts an import of `service`'s export for the account. `None` for a
/// service whose exports are not read.
pub async fn create(db: &SqlitePool, account: Uuid, service: &str) -> sqlx::Result<Option<Uuid>> {
    if !SERVICES.contains(&service) {
        return Ok(None);
    }
    let id = Uuid::now_v7();
    sqlx::query(
        "INSERT INTO account_import (id, account_id, service, state, created_at)
         VALUES (?, ?, ?, 'receiving', ?)",
    )
    .bind(id)
    .bind(account)
    .bind(service)
    .bind(unix_secs())
    .execute(db)
    .await?;
    Ok(Some(id))
}

/// The service of the account's import, if it is still being sent. Begin
/// the write transaction before this read so a background write cannot
/// invalidate the snapshot before the batch's first insert.
async fn receiving(
    conn: &mut SqliteConnection,
    account: Uuid,
    import: Uuid,
) -> Result<String, TakeError> {
    let found: Option<(String, String)> =
        sqlx::query_as("SELECT service, state FROM account_import WHERE id = ? AND account_id = ?")
            .bind(import)
            .bind(account)
            .fetch_optional(conn)
            .await?;
    match found {
        None => Err(TakeError::NotFound),
        Some((service, state)) if state == "receiving" => Ok(service),
        Some(_) => Err(TakeError::Finished),
    }
}

/// A name as it is kept: without space around it, nothing if that leaves
/// nothing, and no longer than a name is.
fn name(text: Option<&str>) -> Option<String> {
    cut(text, NAME_LENGTH)
}

/// What tells a song from the account's others from the same service: the
/// service's own ID for it, or failing that its names, folded. `None` for
/// what names nothing.
fn song_key(
    ext_id: Option<&str>,
    title: Option<&str>,
    artist: Option<&str>,
    album: Option<&str>,
) -> Option<String> {
    if let Some(ext_id) = ext_id {
        return Some(format!("id:{ext_id}"));
    }
    let title = names::key(title?);
    if title.is_empty() {
        return None;
    }
    Some(format!(
        "names:{title}|{}|{}",
        names::key(artist.unwrap_or_default()),
        names::key(album.unwrap_or_default())
    ))
}

/// A song as a play or a list's item names it.
struct Naming<'a> {
    title: Option<&'a str>,
    artist: Option<&'a str>,
    album: Option<&'a str>,
    ext_id: Option<&'a str>,
    duration_ms: Option<i64>,
}

/// The account's row for the song so named, made if this is the first that
/// is heard of it. What an earlier naming left out, such as the title of a
/// song known only by its ID, is filled in from this one. `None` for what
/// names no song.
async fn song_for(
    conn: &mut SqliteConnection,
    account: Uuid,
    service: &str,
    naming: Naming<'_>,
) -> sqlx::Result<Option<Uuid>> {
    let (title, artist, album) = (name(naming.title), name(naming.artist), name(naming.album));
    let ext_id = cut(naming.ext_id, EXT_ID_LENGTH);
    let duration_ms = naming.duration_ms;
    let Some(key) = song_key(
        ext_id.as_deref(),
        title.as_deref(),
        artist.as_deref(),
        album.as_deref(),
    ) else {
        return Ok(None);
    };
    let id: Uuid = sqlx::query_scalar(
        "INSERT INTO imported_song
             (id, account_id, service, key, title, artist, album, ext_id, duration_ms)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT (account_id, service, key) DO UPDATE SET
             title = COALESCE(imported_song.title, excluded.title),
             artist = COALESCE(imported_song.artist, excluded.artist),
             album = COALESCE(imported_song.album, excluded.album),
             duration_ms = COALESCE(imported_song.duration_ms, excluded.duration_ms)
         RETURNING id",
    )
    .bind(Uuid::now_v7())
    .bind(account)
    .bind(service)
    .bind(key)
    .bind(title)
    .bind(artist)
    .bind(album)
    .bind(ext_id)
    .bind(duration_ms.filter(|length| *length > 0))
    .fetch_one(conn)
    .await?;
    Ok(Some(id))
}

/// Keeps plays of an import still being sent. A play already kept, by this
/// import or an earlier one of the same service, is not kept again; one
/// that names no song, or cannot be (before 1970, or lasting less than
/// nothing), is left out. Returns how many were newly kept.
pub async fn take_plays(
    db: &SqlitePool,
    account: Uuid,
    import: Uuid,
    plays: &[PlayIn],
) -> Result<u32, TakeError> {
    if plays.len() > MOST_PLAYS {
        return Err(TakeError::TooMany);
    }
    let mut tx = db.begin_with("BEGIN IMMEDIATE").await?;
    let service = receiving(&mut tx, account, import).await?;
    let mut taken = 0;
    for play in plays {
        if play.at < 0 {
            continue;
        }
        let naming = Naming {
            title: play.title.as_deref(),
            artist: play.artist.as_deref(),
            album: play.album.as_deref(),
            ext_id: play.ext_id.as_deref(),
            duration_ms: play.duration_ms,
        };
        let Some(song) = song_for(&mut tx, account, &service, naming).await? else {
            continue;
        };
        let kept = sqlx::query(
            "INSERT OR IGNORE INTO imported_play
                 (id, import_id, account_id, song_id, played_at, listened_ms, ended,
                  utc_offset_min, platform)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
        )
        .bind(Uuid::now_v7())
        .bind(import)
        .bind(account)
        .bind(song)
        .bind(play.at)
        .bind(play.listened_ms.filter(|listened| *listened >= 0))
        .bind(one_of(
            play.ended.as_deref(),
            &["finished", "skipped", "stopped"],
        ))
        .bind(offset(play.utc_offset_min))
        .bind(cut(play.platform.as_deref(), PLATFORM_LENGTH))
        .execute(&mut *tx)
        .await?;
        taken += kept.rows_affected() as u32;
    }
    tx.commit().await?;
    Ok(taken)
}

/// Keeps pieces of the lists of an import still being sent. An item
/// already kept, at its place in its list, stays as it is; one that names
/// nothing is left out. Returns how many were newly kept.
pub async fn take_lists(
    db: &SqlitePool,
    account: Uuid,
    import: Uuid,
    pieces: &[ListPiece],
) -> Result<u32, TakeError> {
    if pieces.iter().map(|piece| piece.items.len()).sum::<usize>() > MOST_ITEMS {
        return Err(TakeError::TooMany);
    }
    if pieces.iter().any(|piece| {
        !matches!(
            piece.kind.as_str(),
            "playlist" | "liked" | "albums" | "artists"
        )
    }) {
        return Err(TakeError::UnknownKind);
    }
    let mut tx = db.begin_with("BEGIN IMMEDIATE").await?;
    let service = receiving(&mut tx, account, import).await?;
    let mut taken = 0;
    for piece in pieces {
        let Some(key) = cut(Some(&piece.key), EXT_ID_LENGTH) else {
            continue;
        };
        let list: Uuid = sqlx::query_scalar(
            "INSERT INTO imported_list (id, import_id, account_id, key, kind, name)
             VALUES (?, ?, ?, ?, ?, ?)
             ON CONFLICT (import_id, key) DO UPDATE SET
                 name = COALESCE(imported_list.name, excluded.name)
             RETURNING id",
        )
        .bind(Uuid::now_v7())
        .bind(import)
        .bind(account)
        .bind(key)
        .bind(&piece.kind)
        .bind(name(piece.name.as_deref()))
        .fetch_one(&mut *tx)
        .await?;
        for (place, item) in (piece.from.max(0)..).zip(&piece.items) {
            let (song, title, artist) = match piece.kind.as_str() {
                "playlist" | "liked" => {
                    let naming = Naming {
                        title: item.title.as_deref(),
                        artist: item.artist.as_deref(),
                        album: item.album.as_deref(),
                        ext_id: item.ext_id.as_deref(),
                        duration_ms: item.duration_ms,
                    };
                    let song = song_for(&mut tx, account, &service, naming).await?;
                    if song.is_none() {
                        continue;
                    }
                    (song, None, None)
                }
                "albums" => {
                    let (title, artist) =
                        (name(item.title.as_deref()), name(item.artist.as_deref()));
                    if title.is_none() || artist.is_none() {
                        continue;
                    }
                    (None, title, artist)
                }
                _ => {
                    let artist = name(item.artist.as_deref());
                    if artist.is_none() {
                        continue;
                    }
                    (None, None, artist)
                }
            };
            let kept = sqlx::query(
                "INSERT OR IGNORE INTO imported_list_item
                     (list_id, position, song_id, title, artist, added_at)
                 VALUES (?, ?, ?, ?, ?, ?)",
            )
            .bind(list)
            .bind(place)
            .bind(song)
            .bind(title)
            .bind(artist)
            .bind(item.added_at.filter(|at| *at > 0))
            .execute(&mut *tx)
            .await?;
            taken += kept.rows_affected() as u32;
        }
    }
    tx.commit().await?;
    Ok(taken)
}

/// Says the account's import is all here, so its lists can be made once
/// their songs are found. Doing it twice changes nothing. Returns `false`
/// for an import that is not the account's.
pub async fn finish(db: &SqlitePool, account: Uuid, import: Uuid) -> sqlx::Result<bool> {
    sqlx::query(
        "UPDATE account_import SET state = 'matching'
         WHERE id = ? AND account_id = ? AND state = 'receiving'",
    )
    .bind(import)
    .bind(account)
    .execute(db)
    .await?;
    sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM account_import WHERE id = ? AND account_id = ?)",
    )
    .bind(import)
    .bind(account)
    .fetch_one(db)
    .await
}

/// A list as it is read: its ID, kind and name, the playlist it made,
/// when it was made, and how many items it has, found, waiting and not
/// found.
type ListRow = (
    Uuid,
    String,
    Option<String>,
    Option<Uuid>,
    Option<i64>,
    i64,
    i64,
    i64,
    i64,
);

/// The account's imports, newest first.
pub async fn list(db: &SqlitePool, account: Uuid) -> sqlx::Result<Vec<ImportOut>> {
    let imports: Vec<(Uuid, String, i64, String)> = sqlx::query_as(
        "SELECT id, service, created_at, state FROM account_import
         WHERE account_id = ? ORDER BY created_at DESC, id DESC",
    )
    .bind(account)
    .fetch_all(db)
    .await?;
    let mut out = Vec::with_capacity(imports.len());
    for (id, service, created_at, state) in imports {
        let (plays, first_play, last_play): (i64, Option<i64>, Option<i64>) = sqlx::query_as(
            "SELECT COUNT(*), MIN(played_at), MAX(played_at) FROM imported_play WHERE import_id = ?",
        )
        .bind(id)
        .fetch_one(db)
        .await?;
        let (found, waiting, missing): (i64, i64, i64) = sqlx::query_as(
            "SELECT COALESCE(SUM(s.matched = 'yes'), 0),
                    COALESCE(SUM(s.matched = 'waiting'), 0),
                    COALESCE(SUM(s.matched = 'no'), 0)
             FROM imported_song s
             WHERE s.id IN (SELECT song_id FROM imported_play WHERE import_id = ?1
                            UNION
                            SELECT i.song_id FROM imported_list_item i
                            JOIN imported_list l ON l.id = i.list_id
                            WHERE l.import_id = ?1 AND i.song_id IS NOT NULL)",
        )
        .bind(id)
        .fetch_one(db)
        .await?;
        let lists: Vec<ListRow> = sqlx::query_as(
            "SELECT l.id, l.kind, l.name, l.playlist_id, l.made_at,
                        COUNT(i.position),
                        COALESCE(SUM(CASE WHEN i.song_id IS NOT NULL THEN s.track_id IS NOT NULL
                                          ELSE i.state = 'yes' END), 0),
                        COALESCE(SUM(CASE WHEN i.song_id IS NOT NULL
                                          THEN s.track_id IS NULL AND s.list_tried = 0
                                          ELSE i.state = 'waiting' END), 0),
                        COALESCE(SUM(CASE WHEN i.song_id IS NOT NULL
                                          THEN s.track_id IS NULL AND s.list_tried = 1
                                          ELSE i.state = 'no' END), 0)
                 FROM imported_list l
                 LEFT JOIN imported_list_item i ON i.list_id = l.id
                 LEFT JOIN imported_song s ON s.id = i.song_id
                 WHERE l.import_id = ?
                 GROUP BY l.id
                 ORDER BY l.rowid",
        )
        .bind(id)
        .fetch_all(db)
        .await?;
        out.push(ImportOut {
            id,
            service,
            created_at,
            state,
            plays,
            first_play,
            last_play,
            songs: Counts {
                found,
                waiting,
                missing,
            },
            lists: lists
                .into_iter()
                .map(
                    |(id, kind, name, playlist_id, made_at, items, found, waiting, missing)| {
                        ListOut {
                            id,
                            kind,
                            name,
                            items,
                            found,
                            waiting,
                            missing,
                            playlist_id,
                            made: made_at.is_some(),
                        }
                    },
                )
                .collect(),
        });
    }
    Ok(out)
}

/// What was not found of one list of the account's import, or without
/// `list`, of all the songs the import names. `None` for an import, or a
/// list of it, that is not the account's.
pub async fn missing(
    db: &SqlitePool,
    account: Uuid,
    import: Uuid,
    list: Option<Uuid>,
    limit: u32,
) -> sqlx::Result<Option<Vec<Missing>>> {
    let theirs: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM account_import WHERE id = ? AND account_id = ?)",
    )
    .bind(import)
    .bind(account)
    .fetch_one(db)
    .await?;
    if !theirs {
        return Ok(None);
    }
    let rows: Vec<(Option<String>, Option<String>, Option<String>)> = match list {
        Some(list) => {
            let of_it: bool = sqlx::query_scalar(
                "SELECT EXISTS (SELECT 1 FROM imported_list WHERE id = ? AND import_id = ?)",
            )
            .bind(list)
            .bind(import)
            .fetch_one(db)
            .await?;
            if !of_it {
                return Ok(None);
            }
            // A song known only by its ID is named by it.
            sqlx::query_as(
                "SELECT COALESCE(s.title, s.ext_id, i.title), COALESCE(s.artist, i.artist), s.album
                 FROM imported_list_item i
                 LEFT JOIN imported_song s ON s.id = i.song_id
                 WHERE i.list_id = ?
                   AND CASE WHEN i.song_id IS NOT NULL
                            THEN s.track_id IS NULL AND s.list_tried = 1
                            ELSE i.state = 'no' END
                 ORDER BY i.position
                 LIMIT ?",
            )
            .bind(list)
            .bind(limit)
            .fetch_all(db)
            .await?
        }
        None => {
            sqlx::query_as(
                "SELECT COALESCE(s.title, s.ext_id), s.artist, s.album
                 FROM imported_song s
                 WHERE s.matched = 'no'
                   AND s.id IN (SELECT song_id FROM imported_play WHERE import_id = ?1
                                UNION
                                SELECT i.song_id FROM imported_list_item i
                                JOIN imported_list l ON l.id = i.list_id
                                WHERE l.import_id = ?1 AND i.song_id IS NOT NULL)
                 ORDER BY s.artist COLLATE NOCASE, s.title COLLATE NOCASE
                 LIMIT ?2",
            )
            .bind(import)
            .bind(limit)
            .fetch_all(db)
            .await?
        }
    };
    Ok(Some(
        rows.into_iter()
            .map(|(title, artist, album)| Missing {
                title,
                artist,
                album,
            })
            .collect(),
    ))
}

/// Removes the account's import: its plays, and its record of the lists
/// it carried. What it made, playlists, favorites, library albums and
/// follows, stays: those are the person's own. Returns `false` for an
/// import that is not the account's.
pub async fn delete(db: &SqlitePool, account: Uuid, import: Uuid) -> sqlx::Result<bool> {
    let mut tx = db.begin().await?;
    let gone = sqlx::query("DELETE FROM account_import WHERE id = ? AND account_id = ?")
        .bind(import)
        .bind(account)
        .execute(&mut *tx)
        .await?
        .rows_affected();
    if gone == 0 {
        return Ok(false);
    }
    // Songs nothing of the account's names any more.
    sqlx::query(
        "DELETE FROM imported_song
         WHERE account_id = ?
           AND NOT EXISTS (SELECT 1 FROM imported_play p WHERE p.song_id = imported_song.id)
           AND NOT EXISTS (SELECT 1 FROM imported_list_item i WHERE i.song_id = imported_song.id)",
    )
    .bind(account)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(true)
}
