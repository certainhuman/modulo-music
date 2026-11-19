//! Each person's own library: the albums they have saved and the artists
//! they follow, over the catalog everyone shares.
//!
//! An album gets into a library when its owner adds it, and into everyone's
//! when a file of it turns up in the server's music folder, which is the
//! server's own collection. New accounts start with the music folder's
//! albums. Taking an album out of a library leaves the catalog, and its
//! audio, as they were.

use std::collections::{HashMap, HashSet};

use serde::Serialize;
use sqlx::{SqliteConnection, SqlitePool};
use uuid::Uuid;

use crate::catalog::store::{self, ArtistInput};
use crate::catalog::{Album, Artist};
use crate::collections::{self, ListedTrack};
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
                .map(|listed| SavedSong { listed, added_at })
        })
        .collect())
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
