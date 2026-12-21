//! Collections: named groups of albums and playlists that one person makes
//! and shares with others on the server.
//!
//! (Favorites and playlists are in [`crate::collections`], an older name.)
//!
//! What each person may do with a collection is its owner's choice: one
//! [`Level`] for everyone on the server, and any person's own over it. Only
//! the owner renames or deletes it, or says who may do what; whoever may
//! change it can put albums and playlists in, take them out and move them.
//!
//! Everything here acts for one account and touches nothing it may not: a
//! collection it may not see is simply not found.
//!
//! A playlist in a collection is listed to whoever may listen to it. A
//! playlist its owner put in may be listened to by whoever can see the
//! collection, while its owner can too; one put in by anyone else only by
//! those it is otherwise shared with. So nobody can share someone else's
//! playlist further by putting it in a collection.

use std::collections::HashMap;

use serde::{Deserialize, Serialize};
use sqlx::{SqliteConnection, SqlitePool};
use uuid::Uuid;

use crate::catalog::{Album, store};
use crate::collections::{self, Cover, Playlist};
use crate::time::unix_secs;

/// The longest name a collection can have, in characters.
pub const LONGEST_NAME: usize = 200;

/// How many covers a collection is pictured by.
pub const COVERS: usize = 4;

/// Whether account `$account` may see playlist `$playlist` for its being in
/// a collection: put in by the playlist's owner, and both of them able to
/// see the collection. Both are SQL expressions.
macro_rules! through_a_collection {
    ($account:literal, $playlist:literal) => {
        concat!(
            "EXISTS (SELECT 1 FROM collection_item gi
                     JOIN collection gc ON gc.id = gi.collection_id
                     JOIN playlist gp ON gp.id = gi.playlist_id
                     LEFT JOIN collection_share gsa
                            ON gsa.collection_id = gc.id AND gsa.account_id = ",
            $account,
            "
                     LEFT JOIN collection_share gso
                            ON gso.collection_id = gc.id AND gso.account_id = gp.account_id
                     WHERE gi.playlist_id = ",
            $playlist,
            "
                       AND gi.added_by = gp.account_id
                       AND (gc.account_id = ",
            $account,
            " OR COALESCE(gsa.level, gc.everyone) > 0)
                       AND (gc.account_id = gp.account_id
                            OR COALESCE(gso.level, gc.everyone) > 0))"
        )
    };
}
pub(crate) use through_a_collection;

/// Whether account `?1` may see the playlist `i.playlist_id`: its own,
/// shared with it, or through a collection.
macro_rules! sees_playlist {
    () => {
        concat!(
            "(EXISTS (SELECT 1 FROM playlist vp
                      LEFT JOIN playlist_share vs
                             ON vs.playlist_id = vp.id AND vs.account_id = ?1
                      WHERE vp.id = i.playlist_id
                        AND (vp.account_id = ?1 OR vs.account_id IS NOT NULL))
              OR ",
            through_a_collection!("?1", "i.playlist_id"),
            ")"
        )
    };
}

/// What someone may do with a collection.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Level {
    /// Not see it.
    None,
    /// See it and play what is in it.
    Listen,
    /// Also put albums and playlists in, take them out and move them.
    Change,
}

impl Level {
    fn from_stored(level: i64) -> Self {
        match level {
            2 => Self::Change,
            1 => Self::Listen,
            _ => Self::None,
        }
    }

    fn stored(self) -> i64 {
        match self {
            Self::None => 0,
            Self::Listen => 1,
            Self::Change => 2,
        }
    }
}

/// A collection as one account sees it, without what is in it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Group {
    pub id: Uuid,
    pub name: String,
    /// The owner's username.
    pub owner: String,
    /// Whether it is the account's own.
    pub is_owner: bool,
    /// Whether the account may change what is in it.
    pub can_edit: bool,
    /// What everyone on the server may do with it, but those given a level
    /// of their own.
    pub everyone: Level,
    /// How many people have a level of their own, other than none.
    pub people: u32,
    /// How many albums are in it.
    pub album_count: u32,
    /// How many playlists are in it that the account may listen to.
    pub playlist_count: u32,
    /// The albums in it, by ID: what the app goes by not to offer to put
    /// one in again.
    pub album_ids: Vec<Uuid>,
    /// The playlists in it the account may listen to, by ID.
    pub playlist_ids: Vec<Uuid>,
    /// The covers of its first few albums and playlists, in its order: an
    /// album's own, a playlist's first.
    pub covers: Vec<Cover>,
}

/// An album as it stands in a collection.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct GroupAlbum {
    #[serde(flatten)]
    pub album: Album,
    /// How many tracks it has.
    pub track_count: u32,
    /// How many of them the server has audio for.
    pub tracks_with_audio: u32,
}

/// One of a collection's albums or playlists, at its place.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Item {
    /// Identifies its place in the collection.
    pub id: Uuid,
    /// When it was put in, in Unix seconds.
    pub added_at: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub album: Option<GroupAlbum>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub playlist: Option<Playlist>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct GroupDetail {
    #[serde(flatten)]
    pub group: Group,
    pub items: Vec<Item>,
}

/// Someone given a level of their own.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Share {
    pub account_id: Uuid,
    pub username: String,
    pub level: Level,
}

/// Who may do what with a collection.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Shares {
    pub everyone: Level,
    /// Those with a level of their own, by name.
    pub people: Vec<Share>,
}

/// An album or a playlist, to put in a collection.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum What {
    Album(Uuid),
    Playlist(Uuid),
}

/// Why something could not be done to a collection.
#[derive(Debug, thiserror::Error)]
pub enum GroupError {
    #[error("no such collection")]
    NotFound,
    #[error("{0}")]
    NotAllowed(&'static str),
    #[error("no such account")]
    NoSuchAccount,
    #[error("no such album")]
    NoSuchAlbum,
    #[error("no such playlist")]
    NoSuchPlaylist,
    #[error(transparent)]
    Name(#[from] NameError),
}

impl From<sqlx::Error> for GroupError {
    fn from(error: sqlx::Error) -> Self {
        Self::Name(NameError::from(error))
    }
}

/// Why a collection could not be made or renamed.
#[derive(Debug, thiserror::Error)]
pub enum NameError {
    #[error("a collection needs a name")]
    Empty,
    #[error("a collection's name can be at most {LONGEST_NAME} characters")]
    TooLong,
    #[error("you already have a collection with that name")]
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

const OWNER_ONLY: &str = "only the collection's owner can do that";
const LISTEN_ONLY: &str = "this collection is shared with you to listen to, not to change";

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

/// A collection's row as account `?1` sees it, before what is in it.
#[derive(sqlx::FromRow)]
struct Row {
    id: Uuid,
    name: String,
    owner: String,
    is_owner: bool,
    level: i64,
    everyone: i64,
    people: i64,
}

/// The columns of a [`Row`], for account `?1`, of collection `c` joined to
/// the account's share `s`; and whether the account may see it.
macro_rules! row {
    () => {
        "SELECT c.id, c.name, o.username AS owner,
                c.account_id = ?1 AS is_owner,
                CASE WHEN c.account_id = ?1 THEN 2 ELSE COALESCE(s.level, c.everyone) END AS level,
                c.everyone,
                (SELECT COUNT(*) FROM collection_share x
                 WHERE x.collection_id = c.id AND x.level > 0) AS people
         FROM collection c
         JOIN account o ON o.id = c.account_id
         LEFT JOIN collection_share s ON s.collection_id = c.id AND s.account_id = ?1
         WHERE (c.account_id = ?1 OR COALESCE(s.level, c.everyone) > 0)"
    };
}

/// An item's row: its collection, its ID, what it is and when it was put in.
type ItemRow = (Uuid, Uuid, Option<Uuid>, Option<Uuid>, i64);

/// An item's row without its collection.
type Entry = (Uuid, Option<Uuid>, Option<Uuid>, i64);

/// What is in the collections the account may see, or in `only` of them,
/// that it may see too, in each one's order.
async fn item_rows(
    conn: &mut SqliteConnection,
    account: Uuid,
    only: Option<Uuid>,
) -> sqlx::Result<Vec<ItemRow>> {
    sqlx::query_as(concat!(
        "SELECT i.collection_id, i.id, i.album_id, i.playlist_id, i.added_at
         FROM collection_item i
         JOIN collection c ON c.id = i.collection_id
         LEFT JOIN collection_share s ON s.collection_id = c.id AND s.account_id = ?1
         WHERE (c.account_id = ?1 OR COALESCE(s.level, c.everyone) > 0)
           AND (?2 IS NULL OR c.id = ?2)
           AND (i.album_id IS NOT NULL OR ",
        sees_playlist!(),
        ")
         ORDER BY i.collection_id, i.position, i.rowid"
    ))
    .bind(account)
    .bind(only)
    .fetch_all(conn)
    .await
}

fn count(n: impl TryInto<u32>) -> u32 {
    n.try_into().unwrap_or(0)
}

/// The collections the account may see, as rows, with their items' rows,
/// made into what is listed: counts and covers, and items if `full`.
async fn assemble(
    db: &SqlitePool,
    account: Uuid,
    rows: Vec<Row>,
    items: Vec<ItemRow>,
    full: bool,
) -> sqlx::Result<Vec<(Group, Vec<Item>)>> {
    let mut by_group: HashMap<Uuid, Vec<Entry>> = HashMap::new();
    for (group, id, album, playlist, added_at) in items {
        by_group
            .entry(group)
            .or_default()
            .push((id, album, playlist, added_at));
    }
    // Every playlist's cover is wanted only for the first few of each.
    let playlist_ids: Vec<Uuid> = by_group
        .values()
        .flat_map(|items| {
            items
                .iter()
                .take(if full { usize::MAX } else { COVERS })
                .filter_map(|(_, _, playlist, _)| *playlist)
        })
        .collect::<std::collections::HashSet<_>>()
        .into_iter()
        .collect();
    let playlists = if full {
        collections::playlists_by_id(db, account, &playlist_ids).await?
    } else {
        HashMap::new()
    };
    let playlist_covers = if full {
        playlists
            .iter()
            .map(|(id, playlist)| (*id, playlist.covers.clone()))
            .collect()
    } else {
        collections::covers(db, &playlist_ids).await?
    };
    let album_ids: Vec<Uuid> = if full {
        by_group
            .values()
            .flatten()
            .filter_map(|(_, album, _, _)| *album)
            .collect::<std::collections::HashSet<_>>()
            .into_iter()
            .collect()
    } else {
        Vec::new()
    };
    let albums = album_summaries(db, &album_ids).await?;

    let mut out = Vec::with_capacity(rows.len());
    for row in rows {
        let entries = by_group.remove(&row.id).unwrap_or_default();
        let mut covers = Vec::new();
        for (_, album, playlist, _) in &entries {
            if covers.len() == COVERS {
                break;
            }
            let cover = match (album, playlist) {
                (Some(album), _) => Some(Cover::Album(*album)),
                (None, Some(playlist)) => playlist_covers
                    .get(playlist)
                    .and_then(|covers| covers.first().cloned()),
                (None, None) => None,
            };
            if let Some(cover) = cover
                && !covers.contains(&cover)
            {
                covers.push(cover);
            }
        }
        let level = Level::from_stored(row.level);
        let group = Group {
            id: row.id,
            name: row.name,
            owner: row.owner,
            is_owner: row.is_owner,
            can_edit: level == Level::Change,
            everyone: Level::from_stored(row.everyone),
            people: count(row.people),
            album_count: count(entries.iter().filter(|e| e.1.is_some()).count()),
            playlist_count: count(entries.iter().filter(|e| e.2.is_some()).count()),
            album_ids: entries.iter().filter_map(|e| e.1).collect(),
            playlist_ids: entries.iter().filter_map(|e| e.2).collect(),
            covers,
        };
        let items = if full {
            entries
                .into_iter()
                .filter_map(|(id, album, playlist, added_at)| {
                    let album = match album {
                        Some(album) => Some(albums.get(&album)?.clone()),
                        None => None,
                    };
                    let playlist = match playlist {
                        Some(playlist) => Some(playlists.get(&playlist)?.clone()),
                        None => None,
                    };
                    Some(Item {
                        id,
                        added_at,
                        album,
                        playlist,
                    })
                })
                .collect()
        } else {
            Vec::new()
        };
        out.push((group, items));
    }
    Ok(out)
}

/// These albums with how many tracks each has, and has audio for.
async fn album_summaries(db: &SqlitePool, ids: &[Uuid]) -> sqlx::Result<HashMap<Uuid, GroupAlbum>> {
    let mut albums = store::albums_by_id(db, ids).await?;
    let mut out = HashMap::with_capacity(albums.len());
    for (id, album) in albums.drain() {
        let (tracks, with_audio): (i64, i64) = sqlx::query_as(
            "SELECT COUNT(*),
                    COALESCE(SUM(EXISTS (SELECT 1 FROM rendition r
                                         WHERE r.track_id = at.track_id)), 0)
             FROM album_track at WHERE at.album_id = ?",
        )
        .bind(id)
        .fetch_one(db)
        .await?;
        out.insert(
            id,
            GroupAlbum {
                album,
                track_count: count(tracks),
                tracks_with_audio: count(with_audio),
            },
        );
    }
    Ok(out)
}

/// The collections the account may see: its own by name, then those shared
/// with it.
pub async fn groups(db: &SqlitePool, account: Uuid) -> sqlx::Result<Vec<Group>> {
    let mut conn = db.acquire().await?;
    let rows: Vec<Row> = sqlx::query_as(concat!(
        row!(),
        " ORDER BY c.account_id <> ?1, c.name, o.username, c.id"
    ))
    .bind(account)
    .fetch_all(&mut *conn)
    .await?;
    let items = item_rows(&mut conn, account, None).await?;
    drop(conn);
    Ok(assemble(db, account, rows, items, false)
        .await?
        .into_iter()
        .map(|(group, _)| group)
        .collect())
}

/// The collection's row, if the account may see it.
async fn row(conn: &mut SqliteConnection, account: Uuid, group: Uuid) -> sqlx::Result<Option<Row>> {
    sqlx::query_as(concat!(row!(), " AND c.id = ?2"))
        .bind(account)
        .bind(group)
        .fetch_optional(conn)
        .await
}

/// One collection the account may see, with what is in it that it may
/// see. `None` if it may see no such collection.
pub async fn group(
    db: &SqlitePool,
    account: Uuid,
    group: Uuid,
) -> sqlx::Result<Option<GroupDetail>> {
    let mut conn = db.acquire().await?;
    let Some(found) = row(&mut conn, account, group).await? else {
        return Ok(None);
    };
    let items = item_rows(&mut conn, account, Some(group)).await?;
    drop(conn);
    Ok(assemble(db, account, vec![found], items, true)
        .await?
        .pop()
        .map(|(group, items)| GroupDetail { group, items }))
}

/// One collection the account may see, without what is in it.
async fn summary(db: &SqlitePool, account: Uuid, group: Uuid) -> Result<Group, GroupError> {
    let mut conn = db.acquire().await?;
    let found = row(&mut conn, account, group)
        .await?
        .ok_or(GroupError::NotFound)?;
    let items = item_rows(&mut conn, account, Some(group)).await?;
    drop(conn);
    assemble(db, account, vec![found], items, false)
        .await?
        .pop()
        .map(|(group, _)| group)
        .ok_or(GroupError::NotFound)
}

#[derive(Clone, Copy)]
enum Need {
    Owner,
    Change,
}

/// The collection's row, if the account may see it and do what it `need`s.
async fn allowed(
    conn: &mut SqliteConnection,
    account: Uuid,
    group: Uuid,
    need: Need,
) -> Result<Row, GroupError> {
    let found = row(conn, account, group)
        .await?
        .ok_or(GroupError::NotFound)?;
    match need {
        Need::Owner if !found.is_owner => Err(GroupError::NotAllowed(OWNER_ONLY)),
        Need::Change if found.level < Level::Change.stored() => {
            Err(GroupError::NotAllowed(LISTEN_ONLY))
        }
        _ => Ok(found),
    }
}

pub async fn create(db: &SqlitePool, account: Uuid, name: &str) -> Result<Group, GroupError> {
    let name = checked_name(name)?;
    let id = Uuid::now_v7();
    sqlx::query("INSERT INTO collection (id, account_id, name, created_at) VALUES (?, ?, ?, ?)")
        .bind(id)
        .bind(account)
        .bind(name)
        .bind(unix_secs())
        .execute(db)
        .await
        .map_err(NameError::from)?;
    summary(db, account, id).await
}

/// Renames one of the account's own collections, or changes what everyone
/// may do with it, or both.
pub async fn change(
    db: &SqlitePool,
    account: Uuid,
    group: Uuid,
    name: Option<&str>,
    everyone: Option<Level>,
) -> Result<Group, GroupError> {
    let name = name.map(checked_name).transpose()?;
    let mut tx = db.begin().await?;
    allowed(&mut tx, account, group, Need::Owner).await?;
    if let Some(name) = name {
        sqlx::query("UPDATE collection SET name = ? WHERE id = ?")
            .bind(name)
            .bind(group)
            .execute(&mut *tx)
            .await
            .map_err(NameError::from)?;
    }
    if let Some(everyone) = everyone {
        sqlx::query("UPDATE collection SET everyone = ? WHERE id = ?")
            .bind(everyone.stored())
            .bind(group)
            .execute(&mut *tx)
            .await?;
    }
    tx.commit().await?;
    summary(db, account, group).await
}

/// Every account that can see the collection: its owner, and those whose
/// level, or everyone's, lets them. None if there is no such collection.
pub async fn audience(db: &SqlitePool, group: Uuid) -> sqlx::Result<Vec<Uuid>> {
    sqlx::query_scalar(
        "SELECT a.id FROM account a
         JOIN collection c ON c.id = ?
         LEFT JOIN collection_share s ON s.collection_id = c.id AND s.account_id = a.id
         WHERE c.account_id = a.id OR COALESCE(s.level, c.everyone) > 0",
    )
    .bind(group)
    .fetch_all(db)
    .await
}

/// Deletes one of the account's own collections. What was in it stays as
/// it was.
pub async fn delete(db: &SqlitePool, account: Uuid, group: Uuid) -> Result<(), GroupError> {
    let mut conn = db.acquire().await?;
    allowed(&mut conn, account, group, Need::Owner).await?;
    sqlx::query("DELETE FROM collection WHERE id = ? AND account_id = ?")
        .bind(group)
        .bind(account)
        .execute(&mut *conn)
        .await?;
    Ok(())
}

/// Puts an album, or a playlist the account may see, at the end of a
/// collection it may change. One already in it stays where it is; a
/// playlist its owner puts in again is from then on theirs to share by it.
/// Returns the collection's ID for the item.
pub async fn add(
    db: &SqlitePool,
    account: Uuid,
    group: Uuid,
    what: What,
) -> Result<Uuid, GroupError> {
    if let What::Playlist(playlist) = what
        && !collections::can_see(db, account, playlist).await?
    {
        return Err(GroupError::NoSuchPlaylist);
    }
    let mut tx = db.begin().await?;
    allowed(&mut tx, account, group, Need::Change).await?;
    let (album, playlist) = match what {
        What::Album(album) => {
            if !store::album_exists(&mut *tx, album).await? {
                return Err(GroupError::NoSuchAlbum);
            }
            (Some(album), None)
        }
        What::Playlist(playlist) => (None, Some(playlist)),
    };
    let already: Option<Uuid> = sqlx::query_scalar(
        "SELECT id FROM collection_item
         WHERE collection_id = ?1 AND (album_id = ?2 OR playlist_id = ?3)",
    )
    .bind(group)
    .bind(album)
    .bind(playlist)
    .fetch_optional(&mut *tx)
    .await?;
    let id = match already {
        Some(id) => {
            // Its owner putting it in again shares it by the collection.
            sqlx::query(
                "UPDATE collection_item SET added_by = ?2
                 WHERE id = ?1 AND playlist_id IN (SELECT id FROM playlist WHERE account_id = ?2)",
            )
            .bind(id)
            .bind(account)
            .execute(&mut *tx)
            .await?;
            id
        }
        None => {
            let id = Uuid::now_v7();
            sqlx::query(
                "INSERT INTO collection_item
                     (id, collection_id, album_id, playlist_id, added_by, position, added_at)
                 VALUES (?1, ?2, ?3, ?4, ?5,
                         (SELECT COALESCE(MAX(position), -1) + 1 FROM collection_item
                          WHERE collection_id = ?2),
                         ?6)",
            )
            .bind(id)
            .bind(group)
            .bind(album)
            .bind(playlist)
            .bind(account)
            .bind(unix_secs())
            .execute(&mut *tx)
            .await?;
            id
        }
    };
    tx.commit().await?;
    Ok(id)
}

/// Takes an item out of a collection the account may change. Returns
/// whether the collection had it.
pub async fn remove(
    db: &SqlitePool,
    account: Uuid,
    group: Uuid,
    item: Uuid,
) -> Result<bool, GroupError> {
    let mut conn = db.acquire().await?;
    allowed(&mut conn, account, group, Need::Change).await?;
    let removed = sqlx::query("DELETE FROM collection_item WHERE id = ? AND collection_id = ?")
        .bind(item)
        .bind(group)
        .execute(&mut *conn)
        .await?;
    Ok(removed.rows_affected() > 0)
}

/// Moves an item of a collection the account may change to `index`,
/// counted from zero among all its items, shifting the others along. An
/// index past the end means the end. Returns whether the collection had
/// the item.
pub async fn move_item(
    db: &SqlitePool,
    account: Uuid,
    group: Uuid,
    item: Uuid,
    index: usize,
) -> Result<bool, GroupError> {
    let mut tx = db.begin().await?;
    allowed(&mut tx, account, group, Need::Change).await?;
    let mut order: Vec<Uuid> = sqlx::query_scalar(
        "SELECT id FROM collection_item WHERE collection_id = ? ORDER BY position, rowid",
    )
    .bind(group)
    .fetch_all(&mut *tx)
    .await?;
    let Some(from) = order.iter().position(|id| *id == item) else {
        return Ok(false);
    };
    order.remove(from);
    order.insert(index.min(order.len()), item);
    for (position, id) in order.iter().enumerate() {
        sqlx::query("UPDATE collection_item SET position = ? WHERE id = ?")
            .bind(position as i64)
            .bind(id)
            .execute(&mut *tx)
            .await?;
    }
    tx.commit().await?;
    Ok(true)
}

/// Who may do what with one of the account's own collections.
pub async fn shares(db: &SqlitePool, account: Uuid, group: Uuid) -> Result<Shares, GroupError> {
    let mut conn = db.acquire().await?;
    let found = allowed(&mut conn, account, group, Need::Owner).await?;
    let people: Vec<(Uuid, String, i64)> = sqlx::query_as(
        "SELECT s.account_id, a.username, s.level
         FROM collection_share s JOIN account a ON a.id = s.account_id
         WHERE s.collection_id = ?
         ORDER BY a.username",
    )
    .bind(group)
    .fetch_all(&mut *conn)
    .await?;
    Ok(Shares {
        everyone: Level::from_stored(found.everyone),
        people: people
            .into_iter()
            .map(|(account_id, username, level)| Share {
                account_id,
                username,
                level: Level::from_stored(level),
            })
            .collect(),
    })
}

/// Gives `with` a level of their own for one of the account's collections.
/// Someone else may only set their own to none, to stop seeing it.
pub async fn share(
    db: &SqlitePool,
    account: Uuid,
    group: Uuid,
    with: Uuid,
    level: Level,
) -> Result<(), GroupError> {
    let mut conn = db.acquire().await?;
    if with == account {
        let found = row(&mut conn, account, group)
            .await?
            .ok_or(GroupError::NotFound)?;
        if found.is_owner {
            return Err(GroupError::NotAllowed("the collection is yours already"));
        }
        if level != Level::None {
            return Err(GroupError::NotAllowed(OWNER_ONLY));
        }
    } else {
        allowed(&mut conn, account, group, Need::Owner).await?;
        let exists: bool = sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM account WHERE id = ?)")
            .bind(with)
            .fetch_one(&mut *conn)
            .await?;
        if !exists {
            return Err(GroupError::NoSuchAccount);
        }
    }
    sqlx::query(
        "INSERT INTO collection_share (collection_id, account_id, level, created_at)
         VALUES (?, ?, ?, ?)
         ON CONFLICT (collection_id, account_id) DO UPDATE SET level = excluded.level",
    )
    .bind(group)
    .bind(with)
    .bind(level.stored())
    .bind(unix_secs())
    .execute(&mut *conn)
    .await?;
    Ok(())
}

/// Takes away `with`'s own level for one of the account's collections, so
/// that everyone's is theirs.
pub async fn unshare(
    db: &SqlitePool,
    account: Uuid,
    group: Uuid,
    with: Uuid,
) -> Result<(), GroupError> {
    let mut conn = db.acquire().await?;
    allowed(&mut conn, account, group, Need::Owner).await?;
    sqlx::query("DELETE FROM collection_share WHERE collection_id = ? AND account_id = ?")
        .bind(group)
        .bind(with)
        .execute(&mut *conn)
        .await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_are_trimmed_and_must_say_something() {
        assert_eq!(checked_name("  Road trip ").unwrap(), "Road trip");
        assert!(matches!(checked_name("  "), Err(NameError::Empty)));
        let too_long = "é".repeat(LONGEST_NAME + 1);
        assert!(matches!(checked_name(&too_long), Err(NameError::TooLong)));
    }

    #[test]
    fn levels_are_ordered_and_stored_as_numbers() {
        assert!(Level::None < Level::Listen && Level::Listen < Level::Change);
        for level in [Level::None, Level::Listen, Level::Change] {
            assert_eq!(Level::from_stored(level.stored()), level);
        }
    }
}
