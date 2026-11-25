//! Songs, albums and playlists one person on the server sends another.
//!
//! A send is shown to its recipient until they dismiss it, and goes after
//! [`KEPT`] in any case. Sending a playlist also shares it with them, to
//! listen to, if it is not shared with them already.

use std::collections::HashMap;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use sqlx::SqlitePool;
use uuid::Uuid;

use crate::auth::unix_now;
use crate::catalog::{Album, store};
use crate::collections::{self, ListedTrack, Person, Playlist, PlaylistError};

/// How long a send is kept.
pub const KEPT: Duration = Duration::from_secs(30 * 24 * 60 * 60);

/// The most people one thing may be sent to at once.
pub const MOST_AT_ONCE: usize = 50;

/// What is sent.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, sqlx::Type)]
#[serde(rename_all = "lowercase")]
#[sqlx(rename_all = "lowercase")]
pub enum Kind {
    Track,
    Album,
    Playlist,
}

/// Something sent, as its recipient sees it: who sent it, and enough of
/// what it is to show it.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Sent {
    pub id: Uuid,
    pub from: Person,
    pub kind: Kind,
    /// Unix seconds.
    pub sent_at: i64,
    /// Whether the recipient has opened it.
    pub seen: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub track: Option<ListedTrack>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub album: Option<Album>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub playlist: Option<Playlist>,
}

/// Why something could not be sent.
#[derive(Debug, thiserror::Error)]
pub enum SendError {
    #[error("send it to someone")]
    NobodyToSendTo,
    #[error("send it to at most {MOST_AT_ONCE} people at once")]
    TooMany,
    #[error("no such account")]
    NoSuchAccount,
    #[error("you cannot send something to yourself")]
    ToYourself,
    #[error("no such {0}")]
    NotFound(&'static str),
    #[error("{0}")]
    NotAllowed(&'static str),
    #[error(transparent)]
    Database(#[from] sqlx::Error),
}

impl From<PlaylistError> for SendError {
    fn from(error: PlaylistError) -> Self {
        match error {
            PlaylistError::NotFound => Self::NotFound("playlist"),
            PlaylistError::NotAllowed(why) => Self::NotAllowed(why),
            PlaylistError::NoSuchAccount => Self::NoSuchAccount,
            PlaylistError::Name(error) => Self::Database(match error {
                collections::NameError::Database(error) => error,
                other => sqlx::Error::Protocol(other.to_string()),
            }),
        }
    }
}

/// Sends the track, album or playlist `item` from `from` to each of `to`,
/// sharing a playlist with each first. Returns the IDs of the sends, each
/// with whom it went to.
pub async fn send(
    db: &SqlitePool,
    from: Uuid,
    to: &[Uuid],
    kind: Kind,
    item: Uuid,
) -> Result<Vec<(Uuid, Uuid)>, SendError> {
    let mut to: Vec<Uuid> = to.to_vec();
    to.sort_unstable();
    to.dedup();
    if to.is_empty() {
        return Err(SendError::NobodyToSendTo);
    }
    if to.len() > MOST_AT_ONCE {
        return Err(SendError::TooMany);
    }
    if to.contains(&from) {
        return Err(SendError::ToYourself);
    }
    for account in &to {
        let can_sign_in: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM account WHERE id = ? AND disabled = 0)",
        )
        .bind(account)
        .fetch_one(db)
        .await?;
        if !can_sign_in {
            return Err(SendError::NoSuchAccount);
        }
    }
    match kind {
        Kind::Track if !store::track_exists(db, item).await? => {
            return Err(SendError::NotFound("track"));
        }
        Kind::Album if !store::album_exists(db, item).await? => {
            return Err(SendError::NotFound("album"));
        }
        Kind::Playlist => {
            for account in &to {
                let shared: bool = sqlx::query_scalar(
                    "SELECT EXISTS (SELECT 1 FROM playlist_share
                                    WHERE playlist_id = ? AND account_id = ?)",
                )
                .bind(item)
                .bind(account)
                .fetch_one(db)
                .await?;
                // Shared to change already stays so.
                if !shared {
                    collections::share(db, from, item, *account, false).await?;
                }
            }
        }
        _ => {}
    }
    let now = unix_now();
    let mut sent = Vec::new();
    let mut tx = db.begin().await?;
    for account in to {
        let id = Uuid::now_v7();
        sqlx::query(
            "INSERT INTO send (id, from_account, to_account, kind, item_id, created_at)
             VALUES (?, ?, ?, ?, ?, ?)",
        )
        .bind(id)
        .bind(from)
        .bind(account)
        .bind(kind)
        .bind(item)
        .bind(now)
        .execute(&mut *tx)
        .await?;
        sent.push((id, account));
    }
    tx.commit().await?;
    Ok(sent)
}

type SendRow = (Uuid, Uuid, String, Kind, Uuid, i64, Option<i64>);

/// What was sent to `account`, the newest first, leaving out what has
/// gone since: a playlist deleted or no longer shared with them, say.
/// With `only`, just that send.
pub async fn received(
    db: &SqlitePool,
    account: Uuid,
    only: Option<Uuid>,
) -> sqlx::Result<Vec<Sent>> {
    let rows: Vec<SendRow> = sqlx::query_as(
        "SELECT s.id, s.from_account, a.username, s.kind, s.item_id, s.created_at, s.seen_at
         FROM send s
         JOIN account a ON a.id = s.from_account
         WHERE s.to_account = ?1 AND (?2 IS NULL OR s.id = ?2)
         ORDER BY s.created_at DESC, s.id DESC",
    )
    .bind(account)
    .bind(only)
    .fetch_all(db)
    .await?;
    if rows.is_empty() {
        return Ok(Vec::new());
    }
    let track_ids: Vec<Uuid> = rows
        .iter()
        .filter(|row| row.3 == Kind::Track)
        .map(|row| row.4)
        .collect();
    let tracks = collections::listed(db, &track_ids).await?;
    let playlists: HashMap<Uuid, Playlist> = if rows.iter().any(|row| row.3 == Kind::Playlist) {
        collections::playlists(db, account)
            .await?
            .into_iter()
            .map(|playlist| (playlist.id, playlist))
            .collect()
    } else {
        HashMap::new()
    };
    let mut sent = Vec::new();
    for (id, from, username, kind, item, sent_at, seen_at) in rows {
        let mut shown = Sent {
            id,
            from: Person { id: from, username },
            kind,
            sent_at,
            seen: seen_at.is_some(),
            track: None,
            album: None,
            playlist: None,
        };
        match kind {
            Kind::Track => shown.track = tracks.get(&item).cloned(),
            Kind::Album => {
                shown.album = store::get_album(db, item).await?.map(|detail| detail.album);
            }
            Kind::Playlist => shown.playlist = playlists.get(&item).cloned(),
        }
        if shown.track.is_some() || shown.album.is_some() || shown.playlist.is_some() {
            sent.push(shown);
        }
    }
    Ok(sent)
}

/// Notes that `account` has opened send `id`. Returns `false` if it is no
/// send of theirs.
pub async fn seen(db: &SqlitePool, account: Uuid, id: Uuid) -> sqlx::Result<bool> {
    let changed = sqlx::query(
        "UPDATE send SET seen_at = COALESCE(seen_at, ?) WHERE id = ? AND to_account = ?",
    )
    .bind(unix_now())
    .bind(id)
    .bind(account)
    .execute(db)
    .await?;
    Ok(changed.rows_affected() > 0)
}

/// Takes send `id` away from `account`'s. Returns `false` if it is no send
/// of theirs.
pub async fn dismiss(db: &SqlitePool, account: Uuid, id: Uuid) -> sqlx::Result<bool> {
    let removed = sqlx::query("DELETE FROM send WHERE id = ? AND to_account = ?")
        .bind(id)
        .bind(account)
        .execute(db)
        .await?;
    Ok(removed.rows_affected() > 0)
}
