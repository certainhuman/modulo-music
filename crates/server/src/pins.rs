//! What each person has pinned to the sidebar of the desktop and web apps,
//! in their order, so that it is the same wherever they sign in. Until they
//! first change it, their favorite songs alone are pinned.

use std::collections::HashSet;

use serde::{Deserialize, Serialize};
use sqlx::SqlitePool;
use uuid::Uuid;

use crate::time::unix_secs;

/// The most anyone can pin: far more than a sidebar shows at once.
pub const MOST: usize = 500;

/// One thing pinned: `{"kind": "album", "id": …}`, or `{"kind":
/// "favorites"}` for the person's favorite songs.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(tag = "kind", content = "id", rename_all = "snake_case")]
pub enum Pin {
    Favorites,
    Album(Uuid),
    Playlist(Uuid),
    Artist(Uuid),
    Collection(Uuid),
}

impl Pin {
    /// What a missing one is called, in an error.
    fn noun(self) -> &'static str {
        match self {
            Pin::Favorites => "favorites",
            Pin::Album(_) => "album",
            Pin::Playlist(_) => "playlist",
            Pin::Artist(_) => "artist",
            Pin::Collection(_) => "collection",
        }
    }
}

/// Why pins could not be saved.
#[derive(Debug, thiserror::Error)]
pub enum PinError {
    /// What one of them is of is not on the server.
    #[error("no such {0}")]
    Missing(&'static str),
    #[error("no more than {MOST} can be pinned")]
    TooMany,
    #[error(transparent)]
    Db(#[from] sqlx::Error),
}

/// What `account` has pinned, in order.
pub async fn list(db: &SqlitePool, account: Uuid) -> sqlx::Result<Vec<Pin>> {
    let chosen: bool =
        sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM pins_chosen WHERE account_id = ?)")
            .bind(account)
            .fetch_one(db)
            .await?;
    if !chosen {
        return Ok(vec![Pin::Favorites]);
    }
    // A pin's album, playlist, artist or collection: one of them, or none
    // for the favorites.
    type Row = (Option<Uuid>, Option<Uuid>, Option<Uuid>, Option<Uuid>);
    let rows: Vec<Row> = sqlx::query_as(
        "SELECT album_id, playlist_id, artist_id, collection_id FROM pin
         WHERE account_id = ? ORDER BY position",
    )
    .bind(account)
    .fetch_all(db)
    .await?;
    Ok(rows
        .into_iter()
        .map(|row| match row {
            (Some(id), _, _, _) => Pin::Album(id),
            (_, Some(id), _, _) => Pin::Playlist(id),
            (_, _, Some(id), _) => Pin::Artist(id),
            (_, _, _, Some(id)) => Pin::Collection(id),
            _ => Pin::Favorites,
        })
        .collect())
}

/// Pins `pins` for `account`, in their order, in place of what was pinned:
/// how a pin is added, taken off, or moved. The same one twice is kept
/// where it is first.
pub async fn replace(db: &SqlitePool, account: Uuid, pins: &[Pin]) -> Result<(), PinError> {
    let mut seen = HashSet::new();
    let pins: Vec<Pin> = pins
        .iter()
        .copied()
        .filter(|pin| seen.insert(*pin))
        .collect();
    if pins.len() > MOST {
        return Err(PinError::TooMany);
    }
    for pin in &pins {
        let (sql, id) = match *pin {
            Pin::Favorites => continue,
            Pin::Album(id) => ("SELECT EXISTS (SELECT 1 FROM album WHERE id = ?)", id),
            Pin::Playlist(id) => ("SELECT EXISTS (SELECT 1 FROM playlist WHERE id = ?)", id),
            Pin::Artist(id) => ("SELECT EXISTS (SELECT 1 FROM artist WHERE id = ?)", id),
            Pin::Collection(id) => ("SELECT EXISTS (SELECT 1 FROM collection WHERE id = ?)", id),
        };
        let exists: bool = sqlx::query_scalar(sql).bind(id).fetch_one(db).await?;
        if !exists {
            return Err(PinError::Missing(pin.noun()));
        }
    }

    let mut tx = db.begin().await?;
    sqlx::query("DELETE FROM pin WHERE account_id = ?")
        .bind(account)
        .execute(&mut *tx)
        .await?;
    for (position, pin) in pins.iter().enumerate() {
        let (album, playlist, artist, collection) = match *pin {
            Pin::Favorites => (None, None, None, None),
            Pin::Album(id) => (Some(id), None, None, None),
            Pin::Playlist(id) => (None, Some(id), None, None),
            Pin::Artist(id) => (None, None, Some(id), None),
            Pin::Collection(id) => (None, None, None, Some(id)),
        };
        sqlx::query(
            "INSERT INTO pin
             (account_id, position, album_id, playlist_id, artist_id, collection_id)
             VALUES (?, ?, ?, ?, ?, ?)",
        )
        .bind(account)
        .bind(position as i64)
        .bind(album)
        .bind(playlist)
        .bind(artist)
        .bind(collection)
        .execute(&mut *tx)
        .await?;
    }
    sqlx::query(
        "INSERT INTO pins_chosen (account_id, chosen_at) VALUES (?, ?)
         ON CONFLICT (account_id) DO UPDATE SET chosen_at = excluded.chosen_at",
    )
    .bind(account)
    .bind(unix_secs())
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(())
}
