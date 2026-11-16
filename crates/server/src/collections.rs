//! What each person has gathered for themselves: favourite tracks and
//! playlists.
//!
//! Everything here belongs to one account. Every function takes the account
//! it is acting for and touches nothing of anyone else's, so a handler
//! cannot forget to check whose playlist it has been handed: one that is
//! somebody else's is simply not found.

use std::collections::HashMap;

use serde::Serialize;
use sqlx::{SqliteConnection, SqlitePool};
use uuid::Uuid;

use crate::auth::unix_now;
use crate::catalog::Track;
use crate::catalog::store;

/// The longest name a playlist can have, in characters.
pub const LONGEST_NAME: usize = 200;

/// A track as it stands in someone's favourites or in a playlist: by
/// itself, away from any album page, so it says which album it is from.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ListedTrack {
    #[serde(flatten)]
    pub track: Track,
    /// `None` for a track that is on no album.
    pub album: Option<AlbumRef>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct AlbumRef {
    pub id: Uuid,
    pub title: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, sqlx::FromRow)]
pub struct Playlist {
    pub id: Uuid,
    pub name: String,
    pub track_count: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct PlaylistDetail {
    #[serde(flatten)]
    pub playlist: Playlist,
    pub tracks: Vec<PlaylistTrack>,
}

/// A track at its place in a playlist.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct PlaylistTrack {
    /// Identifies this place in the playlist, as opposed to the track,
    /// which can be in the playlist more than once.
    pub entry_id: Uuid,
    #[serde(flatten)]
    pub track: ListedTrack,
}

/// Why a playlist could not be made or renamed.
#[derive(Debug, thiserror::Error)]
pub enum NameError {
    #[error("a playlist needs a name")]
    Empty,
    #[error("a playlist's name can be at most {LONGEST_NAME} characters")]
    TooLong,
    #[error("you already have a playlist with that name")]
    Taken,
    #[error(transparent)]
    Database(sqlx::Error),
}

impl From<sqlx::Error> for NameError {
    fn from(error: sqlx::Error) -> Self {
        let duplicate = error
            .as_database_error()
            .is_some_and(|database| database.is_unique_violation());
        if duplicate {
            Self::Taken
        } else {
            Self::Database(error)
        }
    }
}

/// A name as it will be stored: without space around it.
fn checked_name(name: &str) -> Result<&str, NameError> {
    let name = name.trim();
    if name.is_empty() {
        Err(NameError::Empty)
    } else if name.chars().count() > LONGEST_NAME {
        Err(NameError::TooLong)
    } else {
        Ok(name)
    }
}

/// The tracks with these IDs, each with the album it is from. An ID the
/// catalog does not have is not in the answer.
async fn listed(db: &SqlitePool, ids: &[Uuid]) -> sqlx::Result<HashMap<Uuid, ListedTrack>> {
    let tracks = store::tracks_by_id(db, ids).await?;
    let mut albums = store::albums_of_tracks(db, ids).await?;
    Ok(tracks
        .into_iter()
        .map(|(id, track)| {
            let album = albums.remove(&id).map(|(id, title)| AlbumRef { id, title });
            (id, ListedTrack { track, album })
        })
        .collect())
}

// --- Favourites -------------------------------------------------------------

/// The account's favourite tracks, the most recently added first.
pub async fn favourites(db: &SqlitePool, account: Uuid) -> sqlx::Result<Vec<ListedTrack>> {
    let ids: Vec<Uuid> = sqlx::query_scalar(
        "SELECT track_id FROM favourite_track
         WHERE account_id = ?
         ORDER BY created_at DESC, rowid DESC",
    )
    .bind(account)
    .fetch_all(db)
    .await?;
    let mut tracks = listed(db, &ids).await?;
    Ok(ids.iter().filter_map(|id| tracks.remove(id)).collect())
}

/// Makes the track a favourite. Returns `false`, changing nothing, if the
/// catalog has no such track. A track that is already a favourite keeps its
/// place in the list.
pub async fn add_favourite(db: &SqlitePool, account: Uuid, track: Uuid) -> sqlx::Result<bool> {
    if !store::track_exists(db, track).await? {
        return Ok(false);
    }
    sqlx::query(
        "INSERT OR IGNORE INTO favourite_track (account_id, track_id, created_at)
         VALUES (?, ?, ?)",
    )
    .bind(account)
    .bind(track)
    .bind(unix_now())
    .execute(db)
    .await?;
    Ok(true)
}

/// Makes the track no longer a favourite. Nothing happens if it was not one.
pub async fn remove_favourite(db: &SqlitePool, account: Uuid, track: Uuid) -> sqlx::Result<()> {
    sqlx::query("DELETE FROM favourite_track WHERE account_id = ? AND track_id = ?")
        .bind(account)
        .bind(track)
        .execute(db)
        .await?;
    Ok(())
}

// --- Playlists --------------------------------------------------------------

/// The account's playlists, by name.
pub async fn playlists(db: &SqlitePool, account: Uuid) -> sqlx::Result<Vec<Playlist>> {
    sqlx::query_as(
        "SELECT p.id, p.name,
                (SELECT COUNT(*) FROM playlist_entry e WHERE e.playlist_id = p.id) AS track_count
         FROM playlist p
         WHERE p.account_id = ?
         ORDER BY p.name, p.id",
    )
    .bind(account)
    .fetch_all(db)
    .await
}

/// One of the account's playlists, without its tracks. `None` if the
/// account has no such playlist.
async fn summary(
    conn: &mut SqliteConnection,
    account: Uuid,
    playlist: Uuid,
) -> sqlx::Result<Option<Playlist>> {
    sqlx::query_as(
        "SELECT p.id, p.name,
                (SELECT COUNT(*) FROM playlist_entry e WHERE e.playlist_id = p.id) AS track_count
         FROM playlist p
         WHERE p.id = ? AND p.account_id = ?",
    )
    .bind(playlist)
    .bind(account)
    .fetch_optional(conn)
    .await
}

pub async fn create_playlist(
    db: &SqlitePool,
    account: Uuid,
    name: &str,
) -> Result<Playlist, NameError> {
    let name = checked_name(name)?;
    let id = Uuid::now_v7();
    sqlx::query("INSERT INTO playlist (id, account_id, name, created_at) VALUES (?, ?, ?, ?)")
        .bind(id)
        .bind(account)
        .bind(name)
        .bind(unix_now())
        .execute(db)
        .await?;
    Ok(Playlist {
        id,
        name: name.to_owned(),
        track_count: 0,
    })
}

/// One of the account's playlists with its tracks in order. `None` if the
/// account has no such playlist.
pub async fn playlist(
    db: &SqlitePool,
    account: Uuid,
    playlist: Uuid,
) -> sqlx::Result<Option<PlaylistDetail>> {
    let mut conn = db.acquire().await?;
    let Some(found) = summary(&mut conn, account, playlist).await? else {
        return Ok(None);
    };
    let entries = entries(&mut conn, playlist).await?;
    drop(conn);

    let ids: Vec<Uuid> = entries.iter().map(|(_, track)| *track).collect();
    let tracks = listed(db, &ids).await?;
    Ok(Some(PlaylistDetail {
        playlist: found,
        tracks: entries
            .into_iter()
            .filter_map(|(entry_id, track_id)| {
                // Cloned because a track can be in a playlist twice.
                let track = tracks.get(&track_id)?.clone();
                Some(PlaylistTrack { entry_id, track })
            })
            .collect(),
    }))
}

/// A playlist's entries in order, each as its own ID and its track's.
async fn entries(conn: &mut SqliteConnection, playlist: Uuid) -> sqlx::Result<Vec<(Uuid, Uuid)>> {
    sqlx::query_as(
        "SELECT id, track_id FROM playlist_entry
         WHERE playlist_id = ?
         ORDER BY position, rowid",
    )
    .bind(playlist)
    .fetch_all(conn)
    .await
}

/// Renames one of the account's playlists. `Ok(None)` if it has no such
/// playlist.
pub async fn rename_playlist(
    db: &SqlitePool,
    account: Uuid,
    playlist: Uuid,
    name: &str,
) -> Result<Option<Playlist>, NameError> {
    let name = checked_name(name)?;
    let mut conn = db.acquire().await?;
    sqlx::query("UPDATE playlist SET name = ? WHERE id = ? AND account_id = ?")
        .bind(name)
        .bind(playlist)
        .bind(account)
        .execute(&mut *conn)
        .await?;
    Ok(summary(&mut conn, account, playlist).await?)
}

/// Deletes one of the account's playlists. Returns whether there was one.
pub async fn delete_playlist(db: &SqlitePool, account: Uuid, playlist: Uuid) -> sqlx::Result<bool> {
    let deleted = sqlx::query("DELETE FROM playlist WHERE id = ? AND account_id = ?")
        .bind(playlist)
        .bind(account)
        .execute(db)
        .await?;
    Ok(deleted.rows_affected() > 0)
}

/// What became of adding a track to a playlist.
#[derive(Debug, PartialEq, Eq)]
pub enum Added {
    /// It is now the playlist's last track.
    Yes(Playlist),
    NoSuchPlaylist,
    NoSuchTrack,
}

/// Puts the track at the end of one of the account's playlists. A track
/// already in the playlist is added again.
pub async fn add_to_playlist(
    db: &SqlitePool,
    account: Uuid,
    playlist: Uuid,
    track: Uuid,
) -> sqlx::Result<Added> {
    let mut tx = db.begin().await?;
    if summary(&mut tx, account, playlist).await?.is_none() {
        return Ok(Added::NoSuchPlaylist);
    }
    let known: bool = sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM track WHERE id = ?)")
        .bind(track)
        .fetch_one(&mut *tx)
        .await?;
    if !known {
        return Ok(Added::NoSuchTrack);
    }
    sqlx::query(
        "INSERT INTO playlist_entry (id, playlist_id, track_id, position, added_at)
         VALUES (?, ?, ?,
                 (SELECT COALESCE(MAX(position), -1) + 1 FROM playlist_entry WHERE playlist_id = ?),
                 ?)",
    )
    .bind(Uuid::now_v7())
    .bind(playlist)
    .bind(track)
    .bind(playlist)
    .bind(unix_now())
    .execute(&mut *tx)
    .await?;
    let after = summary(&mut tx, account, playlist).await?;
    tx.commit().await?;
    Ok(after.map_or(Added::NoSuchPlaylist, Added::Yes))
}

/// Takes one entry out of one of the account's playlists. Returns whether
/// the playlist had it.
pub async fn remove_from_playlist(
    db: &SqlitePool,
    account: Uuid,
    playlist: Uuid,
    entry: Uuid,
) -> sqlx::Result<bool> {
    let removed = sqlx::query(
        "DELETE FROM playlist_entry
         WHERE id = ? AND playlist_id = ?
           AND EXISTS (SELECT 1 FROM playlist WHERE id = ? AND account_id = ?)",
    )
    .bind(entry)
    .bind(playlist)
    .bind(playlist)
    .bind(account)
    .execute(db)
    .await?;
    Ok(removed.rows_affected() > 0)
}

/// Moves one entry of one of the account's playlists to `index`, counted
/// from zero, shifting the others along. An index past the end means the
/// end. Returns whether the playlist had the entry.
pub async fn move_in_playlist(
    db: &SqlitePool,
    account: Uuid,
    playlist: Uuid,
    entry: Uuid,
    index: usize,
) -> sqlx::Result<bool> {
    let mut tx = db.begin().await?;
    if summary(&mut tx, account, playlist).await?.is_none() {
        return Ok(false);
    }
    let mut order: Vec<Uuid> = entries(&mut tx, playlist)
        .await?
        .into_iter()
        .map(|(id, _)| id)
        .collect();
    let Some(from) = order.iter().position(|id| *id == entry) else {
        return Ok(false);
    };
    order.remove(from);
    order.insert(index.min(order.len()), entry);

    // Renumbered from the top, which also closes any gaps left by removals.
    for (position, id) in order.iter().enumerate() {
        sqlx::query("UPDATE playlist_entry SET position = ? WHERE id = ?")
            .bind(position as i64)
            .bind(id)
            .execute(&mut *tx)
            .await?;
    }
    tx.commit().await?;
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_are_trimmed_and_must_say_something() {
        assert_eq!(checked_name("  Running  ").unwrap(), "Running");
        assert!(matches!(checked_name("   "), Err(NameError::Empty)));
        assert!(matches!(checked_name(""), Err(NameError::Empty)));
    }

    #[test]
    fn names_have_a_longest_length_counted_in_characters() {
        let longest = "é".repeat(LONGEST_NAME);
        assert_eq!(checked_name(&longest).unwrap(), longest);
        let too_long = "é".repeat(LONGEST_NAME + 1);
        assert!(matches!(checked_name(&too_long), Err(NameError::TooLong)));
    }
}
