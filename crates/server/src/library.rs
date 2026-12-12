//! Each person's own library: the albums they have saved and the artists
//! they follow, over the catalog everyone shares.
//!
//! An album gets into a library when its owner adds it, and into everyone's
//! when a file of it turns up in the server's music folder, which is the
//! server's own collection. New accounts start with the music folder's
//! albums. Taking an album out of a library leaves the catalog, and its
//! audio, as they were.

use std::collections::{HashMap, HashSet};

use serde::{Deserialize, Serialize};
use sqlx::{SqliteConnection, SqlitePool};
use uuid::Uuid;

use crate::catalog::store::{self, ArtistInput};
use crate::catalog::{Album, Artist};
use crate::collections::{self, ListedTrack};
use crate::listening::facts;
use crate::local;
use crate::musicbrainz::{self, MusicBrainz};

fn unix_now() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |since| since.as_secs() as i64)
}

/// An album in someone's library.
#[derive(Debug, Clone, Serialize)]
pub struct SavedAlbum {
    #[serde(flatten)]
    pub album: Album,
    /// When it was added, in Unix seconds.
    pub added_at: i64,
    /// How many tracks it has.
    pub track_count: u32,
    /// How many of them the server has audio for: none, and the album
    /// only streams.
    pub tracks_with_audio: u32,
}

/// A song on an album in someone's library.
#[derive(Debug, Clone, Serialize)]
pub struct SavedSong {
    #[serde(flatten)]
    pub listed: ListedTrack,
    /// When its album was added, in Unix seconds.
    pub added_at: i64,
    /// How often the account has played it, on a page ordered by that.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub plays: Option<i64>,
}

/// An artist in someone's library: one credited on an album they have
/// saved, or one they follow.
#[derive(Debug, Clone, Serialize)]
pub struct LibraryArtist {
    #[serde(flatten)]
    pub artist: Artist,
    /// How many of their albums the library has.
    pub albums: u32,
    pub following: bool,
}

#[derive(Debug, thiserror::Error)]
pub enum FollowError {
    #[error(transparent)]
    MusicBrainz(#[from] musicbrainz::Error),
    #[error(transparent)]
    Database(#[from] sqlx::Error),
}

/// An artist row: ID, MusicBrainz ID, name, sort name, disambiguation, how
/// many saved albums, and whether followed.
type ArtistRow = (
    Uuid,
    Option<Uuid>,
    String,
    String,
    Option<String>,
    i64,
    bool,
);

/// The account's albums, the most recently added first.
pub async fn albums(db: &SqlitePool, account: Uuid) -> sqlx::Result<Vec<SavedAlbum>> {
    let saved: Vec<(Uuid, i64)> = sqlx::query_as(
        "SELECT album_id, added_at FROM library_album
         WHERE account_id = ?
         ORDER BY added_at DESC, rowid DESC",
    )
    .bind(account)
    .fetch_all(db)
    .await?;
    let ids: Vec<Uuid> = saved.iter().map(|(id, _)| *id).collect();
    let mut albums = store::albums_by_id(db, &ids).await?;
    let counts: HashMap<Uuid, (i64, i64)> = sqlx::query_as(
        "SELECT at.album_id, COUNT(*),
                COALESCE(SUM(EXISTS (SELECT 1 FROM rendition r WHERE r.track_id = at.track_id)), 0)
         FROM library_album la
         JOIN album_track at ON at.album_id = la.album_id
         WHERE la.account_id = ?
         GROUP BY at.album_id",
    )
    .bind(account)
    .fetch_all(db)
    .await?
    .into_iter()
    .map(|(album, tracks, with_audio)| (album, (tracks, with_audio)))
    .collect();
    let count = |n: i64| u32::try_from(n).unwrap_or(0);
    Ok(saved
        .into_iter()
        .filter_map(|(id, added_at)| {
            let (tracks, with_audio) = counts.get(&id).copied().unwrap_or_default();
            albums.remove(&id).map(|album| SavedAlbum {
                album,
                added_at,
                track_count: count(tracks),
                tracks_with_audio: count(with_audio),
            })
        })
        .collect())
}

/// Adds the album to the account's library. Returns `false`, changing
/// nothing, if the catalog has no such album. An album already there keeps
/// its place.
pub async fn add_album(db: &SqlitePool, account: Uuid, album: Uuid) -> sqlx::Result<bool> {
    let added = sqlx::query(
        "INSERT INTO library_album (account_id, album_id, added_at)
         SELECT ?, id, ? FROM album WHERE id = ?
         ON CONFLICT (account_id, album_id) DO NOTHING",
    )
    .bind(account)
    .bind(unix_now())
    .bind(album)
    .execute(db)
    .await?
    .rows_affected();
    if added == 1 {
        return Ok(true);
    }
    sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM album WHERE id = ?)")
        .bind(album)
        .fetch_one(db)
        .await
}

/// Takes the album out of the account's library, whether or not it was
/// there.
pub async fn remove_album(db: &SqlitePool, account: Uuid, album: Uuid) -> sqlx::Result<()> {
    sqlx::query("DELETE FROM library_album WHERE account_id = ? AND album_id = ?")
        .bind(account)
        .bind(album)
        .execute(db)
        .await?;
    Ok(())
}

/// The songs on the account's albums: albums most recently added first, and
/// each in its order. A song on two of them is listed once.
pub async fn songs(db: &SqlitePool, account: Uuid) -> sqlx::Result<Vec<SavedSong>> {
    let rows: Vec<(Uuid, i64)> = sqlx::query_as(
        "SELECT at.track_id, la.added_at
         FROM library_album la
         JOIN album_track at ON at.album_id = la.album_id
         WHERE la.account_id = ?
         ORDER BY la.added_at DESC, la.rowid DESC, at.disc, at.position",
    )
    .bind(account)
    .fetch_all(db)
    .await?;
    let mut seen = HashSet::with_capacity(rows.len());
    let rows: Vec<(Uuid, i64)> = rows
        .into_iter()
        .filter(|(id, _)| seen.insert(*id))
        .collect();
    let ids: Vec<Uuid> = rows.iter().map(|(id, _)| *id).collect();
    let mut listed = collections::listed(db, &ids).await?;
    Ok(rows
        .into_iter()
        .filter_map(|(id, added_at)| {
            listed
                .remove(&id)
                .map(|listed| SavedSong {
                    listed,
                    added_at,
                    plays: None,
                })
        })
        .collect())
}

/// How a page of the library's songs is ordered.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum SongOrder {
    /// As [`songs`] lists them: albums most recently added first.
    #[default]
    Added,
    Title,
    Artist,
    Album,
    /// The account's most played first; of those played as often, the one
    /// played last first; and those never played after, as added.
    Plays,
}

/// What a page of the library's songs is asked for.
#[derive(Debug, Clone, Default)]
pub struct SongQuery {
    /// Words every song listed has in its title, artist or album, in any
    /// case. Empty for every song.
    pub words: String,
    pub order: SongOrder,
    /// How many matching songs come before the page.
    pub offset: usize,
    pub limit: usize,
}

/// A page of the songs on the account's albums that match a [`SongQuery`].
#[derive(Debug, Clone, Serialize)]
pub struct SongPage {
    pub items: Vec<SavedSong>,
    pub offset: usize,
    /// How many songs match, on every page.
    pub total: usize,
    /// How many songs the library has, whether they match or not.
    pub library_total: usize,
    /// Changes whenever songs come into the library or leave it, as
    /// [`songs_version`] has it: a page of another version may have its
    /// songs elsewhere.
    pub version: String,
}

/// A song as the library's lists find and order it.
struct IndexedSong {
    id: Uuid,
    added_at: i64,
    /// What the app shows of it, when it is to be found or ordered by that.
    text: Option<SongText>,
}

struct SongText {
    title: String,
    /// Its credits as printed, as in "A feat. B".
    artist: String,
    /// The title of the album it is listed with, as [`collections::listed`]
    /// picks it.
    album: Option<String>,
}

impl SongText {
    /// Whether the song has every one of `words`, which are in lower case,
    /// in its title, artist or album.
    fn matches(&self, words: &[String]) -> bool {
        let text = [Some(&self.title), Some(&self.artist), self.album.as_ref()]
            .into_iter()
            .flatten()
            .map(String::as_str)
            .collect::<Vec<_>>()
            .join(" ")
            .to_lowercase();
        words.iter().all(|word| text.contains(word.as_str()))
    }
}

/// Text as people expect it ordered: without regard to case, and with any
/// "The " in front left out. Compared as UTF-16, as the app compares it.
fn sortable(text: &str) -> Vec<u16> {
    let lower = text.to_lowercase();
    lower
        .strip_prefix("the ")
        .unwrap_or(&lower)
        .encode_utf16()
        .collect()
}

/// A short mark of which songs a library has, in its order, which changes
/// when songs come or go. What is shown of them is not part of it: that
/// would take finding it for every song, which only a search or an order
/// by text needs.
fn version_of(songs: impl IntoIterator<Item = (Uuid, i64)>) -> String {
    use std::hash::{DefaultHasher, Hash, Hasher};
    let mut hasher = DefaultHasher::new();
    for song in songs {
        song.hash(&mut hasher);
    }
    format!("{:016x}", hasher.finish())
}

/// The version of the library these songs, as [`songs`] lists them, are:
/// the same as a [`SongPage`] of the same library says.
pub fn songs_version(songs: &[SavedSong]) -> String {
    version_of(
        songs
            .iter()
            .map(|song| (song.listed.track.id, song.added_at)),
    )
}

/// The songs on the account's albums in the order of [`songs`], without
/// building the songs themselves, and if `text`, with what they are found
/// and ordered by.
async fn song_index(db: &SqlitePool, account: Uuid, text: bool) -> sqlx::Result<Vec<IndexedSong>> {
    type Row = (Uuid, i64, Option<String>, Option<String>, Option<String>);
    macro_rules! in_order {
        ($columns:literal) => {
            concat!(
                "SELECT at.track_id, la.added_at, ",
                $columns,
                " FROM library_album la
                  JOIN album_track at ON at.album_id = la.album_id
                  JOIN track t ON t.id = at.track_id
                  WHERE la.account_id = ?
                  ORDER BY la.added_at DESC, la.rowid DESC, at.disc, at.position"
            )
        };
    }
    let sql = if text {
        // Its credits in order, and its album as `collections::listed`
        // picks one: the earliest released, undated last, then by ID.
        in_order!(
            "t.title,
             (SELECT group_concat(c.credited_name || c.join_phrase, '' ORDER BY c.position)
              FROM track_artist c WHERE c.track_id = at.track_id),
             (SELECT a.title FROM album_track other
              JOIN album a ON a.id = other.album_id
              WHERE other.track_id = at.track_id
              ORDER BY a.first_release_date IS NULL, a.first_release_date, a.id
              LIMIT 1)"
        )
    } else {
        in_order!("NULL, NULL, NULL")
    };
    let rows: Vec<Row> = sqlx::query_as(sql).bind(account).fetch_all(db).await?;
    let mut seen = HashSet::with_capacity(rows.len());
    Ok(rows
        .into_iter()
        .filter(|(id, ..)| seen.insert(*id))
        .map(|(id, added_at, title, artist, album)| IndexedSong {
            id,
            added_at,
            text: title.map(|title| SongText {
                title,
                artist: artist.unwrap_or_default(),
                album,
            }),
        })
        .collect())
}

/// A page of the songs on the account's albums: those matching the query,
/// in its order, and among songs ordered alike, in the order of [`songs`].
/// Words are matched and text ordered as the app does for the songs it has
/// saved, so a page reads the same with the server as without it.
pub async fn song_page(
    db: &SqlitePool,
    account: Uuid,
    query: &SongQuery,
) -> sqlx::Result<SongPage> {
    let words: Vec<String> = query
        .words
        .to_lowercase()
        .split_whitespace()
        .map(str::to_owned)
        .collect();
    let key: Option<fn(&SongText) -> &str> = match query.order {
        SongOrder::Added | SongOrder::Plays => None,
        SongOrder::Title => Some(|song| &song.title),
        SongOrder::Artist => Some(|song| &song.artist),
        SongOrder::Album => Some(|song| song.album.as_deref().unwrap_or("")),
    };
    let index = song_index(db, account, !words.is_empty() || key.is_some()).await?;
    let version = version_of(index.iter().map(|song| (song.id, song.added_at)));
    let library_total = index.len();

    let mut shown: Vec<&IndexedSong> = index
        .iter()
        .filter(|song| match &song.text {
            Some(text) => text.matches(&words),
            None => true,
        })
        .collect();
    if let Some(key) = key {
        // A stable sort: songs ordered alike stay in the order they were
        // added.
        let mut keyed: Vec<(Vec<u16>, &IndexedSong)> = shown
            .into_iter()
            .map(|song| {
                (
                    song.text
                        .as_ref()
                        .map(key)
                        .map(sortable)
                        .unwrap_or_default(),
                    song,
                )
            })
            .collect();
        keyed.sort_by(|(a, _), (b, _)| a.cmp(b));
        shown = keyed.into_iter().map(|(_, song)| song).collect();
    }
    // How often each was played, plays brought in from elsewhere included:
    // what the page is ordered by, and says of each song.
    let heard = match query.order {
        SongOrder::Plays => Some(facts::every_track(db, account).await?),
        _ => None,
    };
    if let Some(heard) = &heard {
        // A stable sort: songs played alike, and those never played, stay
        // in the order they were added.
        shown.sort_by_key(|song| std::cmp::Reverse(heard.get(&song.id).copied().unwrap_or((0, 0))));
    }

    let page: Vec<&IndexedSong> = shown
        .iter()
        .skip(query.offset)
        .take(query.limit)
        .copied()
        .collect();
    let ids: Vec<Uuid> = page.iter().map(|song| song.id).collect();
    let mut listed = collections::listed(db, &ids).await?;
    let items = page
        .iter()
        .filter_map(|song| {
            listed.remove(&song.id).map(|listed| SavedSong {
                listed,
                added_at: song.added_at,
                plays: heard
                    .as_ref()
                    .map(|heard| heard.get(&song.id).map_or(0, |(plays, _)| *plays)),
            })
        })
        .collect();
    Ok(SongPage {
        items,
        offset: query.offset,
        total: shown.len(),
        library_total,
        version,
    })
}

/// The artists credited on the account's albums, and those it follows, by
/// name.
pub async fn artists(db: &SqlitePool, account: Uuid) -> sqlx::Result<Vec<LibraryArtist>> {
    let rows: Vec<ArtistRow> = sqlx::query_as(
        "SELECT ar.id, ar.mb_artist_id, ar.name, ar.sort_name, ar.disambiguation,
                    (SELECT COUNT(DISTINCT c.album_id)
                     FROM album_artist c
                     JOIN library_album la ON la.album_id = c.album_id AND la.account_id = ?1
                     WHERE c.artist_id = ar.id) AS albums,
                    EXISTS (SELECT 1 FROM library_artist f
                            WHERE f.account_id = ?1 AND f.artist_id = ar.id) AS following
             FROM artist ar
             WHERE ar.id IN (SELECT c.artist_id
                             FROM album_artist c
                             JOIN library_album la ON la.album_id = c.album_id
                             WHERE la.account_id = ?1)
                OR ar.id IN (SELECT artist_id FROM library_artist WHERE account_id = ?1)
             ORDER BY ar.sort_name COLLATE NOCASE, ar.id",
    )
    .bind(account)
    .fetch_all(db)
    .await?;
    Ok(rows
        .into_iter()
        .map(
            |(id, musicbrainz_id, name, sort_name, disambiguation, albums, following)| {
                LibraryArtist {
                    artist: Artist {
                        id,
                        musicbrainz_id,
                        name,
                        sort_name,
                        disambiguation,
                    },
                    albums: albums as u32,
                    following,
                }
            },
        )
        .collect())
}

/// Follows a catalog artist. Returns `false`, changing nothing, if the
/// catalog has no such artist.
pub async fn follow(db: &SqlitePool, account: Uuid, artist: Uuid) -> sqlx::Result<bool> {
    let added = sqlx::query(
        "INSERT INTO library_artist (account_id, artist_id, added_at)
         SELECT ?, id, ? FROM artist WHERE id = ?
         ON CONFLICT (account_id, artist_id) DO NOTHING",
    )
    .bind(account)
    .bind(unix_now())
    .bind(artist)
    .execute(db)
    .await?
    .rows_affected();
    if added == 1 {
        return Ok(true);
    }
    sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM artist WHERE id = ?)")
        .bind(artist)
        .fetch_one(db)
        .await
}

/// Follows an artist by their MusicBrainz ID, adding them to the catalog
/// from MusicBrainz first if it does not have them. Returns their catalog
/// ID.
pub async fn follow_musicbrainz(
    db: &SqlitePool,
    musicbrainz: &MusicBrainz,
    account: Uuid,
    mbid: Uuid,
) -> Result<Uuid, FollowError> {
    let known: Option<Uuid> = sqlx::query_scalar("SELECT id FROM artist WHERE mb_artist_id = ?")
        .bind(mbid)
        .fetch_optional(db)
        .await?;
    let id = match known {
        Some(id) => id,
        None => {
            let artist = musicbrainz.artist(mbid).await?;
            let mut conn = db.acquire().await?;
            store::upsert_artist(
                &mut conn,
                &ArtistInput {
                    musicbrainz_id: artist.id,
                    name: &artist.name,
                    sort_name: &artist.sort_name,
                    disambiguation: artist.disambiguation.as_deref().filter(|d| !d.is_empty()),
                },
            )
            .await?
        }
    };
    follow(db, account, id).await?;
    Ok(id)
}

/// Stops following an artist, whether or not the account did.
pub async fn unfollow(db: &SqlitePool, account: Uuid, artist: Uuid) -> sqlx::Result<()> {
    sqlx::query("DELETE FROM library_artist WHERE account_id = ? AND artist_id = ?")
        .bind(account)
        .bind(artist)
        .execute(db)
        .await?;
    Ok(())
}

/// Whether the account follows the catalog artist.
pub async fn follows(db: &SqlitePool, account: Uuid, artist: Uuid) -> sqlx::Result<bool> {
    sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM library_artist WHERE account_id = ? AND artist_id = ?)",
    )
    .bind(account)
    .bind(artist)
    .fetch_one(db)
    .await
}

/// Gives a new account the music folder's albums.
pub async fn welcome(db: &SqlitePool, account: Uuid) -> sqlx::Result<()> {
    sqlx::query(
        "INSERT INTO library_album (account_id, album_id, added_at)
         SELECT DISTINCT ?, at.album_id, ?
         FROM album_track at
         JOIN rendition r ON r.track_id = at.track_id
         WHERE r.provider = ? AND r.origin IS NULL
         ON CONFLICT (account_id, album_id) DO NOTHING",
    )
    .bind(account)
    .bind(unix_now())
    .bind(local::PROVIDER)
    .execute(db)
    .await?;
    Ok(())
}

/// Puts the albums a track is on into everyone's library, as for a file
/// newly found in the music folder.
pub async fn share_albums_of(conn: &mut SqliteConnection, track: Uuid) -> sqlx::Result<()> {
    sqlx::query(
        "INSERT INTO library_album (account_id, album_id, added_at)
         SELECT account.id, at.album_id, ?
         FROM account, album_track at
         WHERE at.track_id = ?
         ON CONFLICT (account_id, album_id) DO NOTHING",
    )
    .bind(unix_now())
    .bind(track)
    .execute(conn)
    .await?;
    Ok(())
}
