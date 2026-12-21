//! What each person has gathered for themselves: favorite tracks and
//! playlists.
//!
//! Everything here belongs to one account. Every function takes the account
//! it is acting for and touches nothing it may not, so a handler cannot
//! forget to check whose playlist it has been handed: one that is somebody
//! else's, and not shared with the account, is simply not found.
//!
//! A playlist's owner can share it with others on the server, to listen to
//! or also to change its tracks. Only the owner can rename or delete it, or
//! change whom it is shared with. Putting it in a collection shares it too,
//! to listen to, with whoever can see the collection (see [`crate::groups`]).

use std::collections::HashMap;

use serde::Serialize;
use sqlx::{SqliteConnection, SqlitePool};
use uuid::Uuid;

use crate::catalog::Track;
use crate::catalog::store;
use crate::groups::through_a_collection;
use crate::time::unix_secs;

/// The longest name a playlist can have, in characters.
pub const LONGEST_NAME: usize = 200;

/// A track as it stands in someone's favorites or in a playlist: by
/// itself, away from any album page, so it says which album it is from.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct ListedTrack {
    #[serde(flatten)]
    pub track: Track,
    /// `None` for a track that is on no album.
    pub album: Option<AlbumRef>,
    /// For a song on no album of the catalog, added on its own, the album
    /// MusicBrainz says it comes from: its cover and name are the song's.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub release_group: Option<ReleaseGroupRef>,
}

/// An album as MusicBrainz knows it, not in the catalog.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ReleaseGroupRef {
    pub musicbrainz_id: Uuid,
    pub title: String,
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
    /// The owner's username.
    pub owner: String,
    /// Whether it is the account's own.
    pub is_owner: bool,
    /// Whether the account may change its tracks: its own, or shared with
    /// it to change.
    pub can_edit: bool,
    /// Whether the account sees it only for its being in a collection it
    /// can see: it is not among the account's playlists, and there is
    /// nothing to leave.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub through_collection: bool,
    /// The covers of its first few albums, each once, in playing order:
    /// what it is pictured by wherever it is listed. Filled in by
    /// [`with_covers`] and [`playlists`]; empty until then.
    #[sqlx(skip)]
    pub covers: Vec<Cover>,
}

/// How many covers a playlist is pictured by, four to a square.
pub const COVERS: usize = 4;

/// The cover of one of a playlist's albums, as its tracks show it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Cover {
    /// A catalog album's, by its ID.
    Album(Uuid),
    /// For a song on no album of the catalog, that of the album MusicBrainz
    /// says it comes from, by its release group.
    ReleaseGroup(Uuid),
}

/// Why something could not be done to a playlist.
#[derive(Debug, thiserror::Error)]
pub enum PlaylistError {
    #[error("no such playlist")]
    NotFound,
    #[error("{0}")]
    NotAllowed(&'static str),
    #[error("no such account")]
    NoSuchAccount,
    #[error(transparent)]
    Name(#[from] NameError),
}

impl From<sqlx::Error> for PlaylistError {
    fn from(error: sqlx::Error) -> Self {
        Self::Name(NameError::from(error))
    }
}

const OWNER_ONLY: &str = "only the playlist's owner can do that";
const LISTEN_ONLY: &str = "this playlist is shared with you to listen to, not to change";

/// Someone a playlist is shared with.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, sqlx::FromRow)]
pub struct Share {
    pub account_id: Uuid,
    pub username: String,
    pub can_edit: bool,
}

/// Someone on the server, to share with.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, sqlx::FromRow)]
pub struct Person {
    pub id: Uuid,
    pub username: String,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct PlaylistDetail {
    #[serde(flatten)]
    pub playlist: Playlist,
    pub tracks: Vec<PlaylistTrack>,
}

/// A track at its place in a playlist.
#[derive(Debug, Clone, PartialEq, Serialize)]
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
pub(crate) async fn listed(
    db: &SqlitePool,
    ids: &[Uuid],
) -> sqlx::Result<HashMap<Uuid, ListedTrack>> {
    let tracks = store::tracks_by_id(db, ids).await?;
    let mut albums = store::albums_of_tracks(db, ids).await?;
    let lone: Vec<Uuid> = ids
        .iter()
        .filter(|id| !albums.contains_key(*id))
        .copied()
        .collect();
    let mut lone_albums = store::lone_albums(db, &lone).await?;
    Ok(tracks
        .into_iter()
        .map(|(id, track)| {
            let album = albums.remove(&id).map(|(id, title)| AlbumRef { id, title });
            let release_group = match album {
                Some(_) => None,
                None => lone_albums
                    .remove(&id)
                    .map(|(musicbrainz_id, title)| ReleaseGroupRef {
                        musicbrainz_id,
                        title,
                    }),
            };
            (
                id,
                ListedTrack {
                    track,
                    album,
                    release_group,
                },
            )
        })
        .collect())
}

// --- Favorites -------------------------------------------------------------

/// The account's favorite tracks, the most recently added first.
pub async fn favorites(db: &SqlitePool, account: Uuid) -> sqlx::Result<Vec<ListedTrack>> {
    let ids: Vec<Uuid> = sqlx::query_scalar(
        "SELECT track_id FROM favorite_track
         WHERE account_id = ?
         ORDER BY created_at DESC, rowid DESC",
    )
    .bind(account)
    .fetch_all(db)
    .await?;
    let mut tracks = listed(db, &ids).await?;
    Ok(ids.iter().filter_map(|id| tracks.remove(id)).collect())
}

/// Makes the track a favorite. Returns `false`, changing nothing, if the
/// catalog has no such track. A track that is already a favorite keeps its
/// place in the list.
pub async fn add_favorite(db: &SqlitePool, account: Uuid, track: Uuid) -> sqlx::Result<bool> {
    if !store::track_exists(db, track).await? {
        return Ok(false);
    }
    sqlx::query(
        "INSERT OR IGNORE INTO favorite_track (account_id, track_id, created_at)
         VALUES (?, ?, ?)",
    )
    .bind(account)
    .bind(track)
    .bind(unix_secs())
    .execute(db)
    .await?;
    Ok(true)
}

/// Makes the track no longer a favorite. Nothing happens if it was not one.
pub async fn remove_favorite(db: &SqlitePool, account: Uuid, track: Uuid) -> sqlx::Result<()> {
    sqlx::query("DELETE FROM favorite_track WHERE account_id = ? AND track_id = ?")
        .bind(account)
        .bind(track)
        .execute(db)
        .await?;
    Ok(())
}

// --- Playlists --------------------------------------------------------------

/// The account's playlists by name, then those shared with it, each with
/// its covers.
pub async fn playlists(db: &SqlitePool, account: Uuid) -> sqlx::Result<Vec<Playlist>> {
    let mut playlists: Vec<Playlist> = sqlx::query_as(
        "SELECT p.id, p.name,
                (SELECT COUNT(*) FROM playlist_entry e WHERE e.playlist_id = p.id) AS track_count,
                o.username AS owner,
                p.account_id = ?1 AS is_owner,
                (p.account_id = ?1 OR COALESCE(s.can_edit, 0) = 1) AS can_edit,
                FALSE AS through_collection
         FROM playlist p
         JOIN account o ON o.id = p.account_id
         LEFT JOIN playlist_share s ON s.playlist_id = p.id AND s.account_id = ?1
         WHERE p.account_id = ?1 OR s.account_id IS NOT NULL
         ORDER BY p.account_id <> ?1, p.name, o.username, p.id",
    )
    .bind(account)
    .fetch_all(db)
    .await?;
    let ids: Vec<Uuid> = playlists.iter().map(|playlist| playlist.id).collect();
    let mut covers = covers(db, &ids).await?;
    for playlist in &mut playlists {
        playlist.covers = covers.remove(&playlist.id).unwrap_or_default();
    }
    Ok(playlists)
}

/// The playlist with its covers filled in.
pub async fn with_covers(db: &SqlitePool, mut playlist: Playlist) -> sqlx::Result<Playlist> {
    playlist.covers = covers(db, &[playlist.id])
        .await?
        .remove(&playlist.id)
        .unwrap_or_default();
    Ok(playlist)
}

/// The covers of these playlists' first [`COVERS`] albums, each once, in
/// the order their tracks come: the cover each track shows, which is its
/// album's as [`listed`] picks it, or else its lone album's. Tracks with
/// neither are passed over, and a playlist with none is not in the answer.
pub(crate) async fn covers(
    db: &SqlitePool,
    playlists: &[Uuid],
) -> sqlx::Result<HashMap<Uuid, Vec<Cover>>> {
    let mut covers: HashMap<Uuid, Vec<Cover>> = HashMap::new();
    // As many as SQLite takes in one statement, and more than anyone has.
    for ids in playlists.chunks(500) {
        let mut query = sqlx::QueryBuilder::new(
            // The album is picked as `store::albums_of_tracks` picks it.
            "WITH shown AS (
                 SELECT e.playlist_id,
                        ROW_NUMBER() OVER (
                            PARTITION BY e.playlist_id ORDER BY e.position, e.rowid
                        ) AS place,
                        (SELECT a.id FROM album_track at JOIN album a ON a.id = at.album_id
                         WHERE at.track_id = e.track_id
                         ORDER BY a.first_release_date IS NULL, a.first_release_date, a.id
                         LIMIT 1) AS album_id,
                        (SELECT g.mb_release_group_id FROM track_release_group g
                         WHERE g.track_id = e.track_id) AS release_group_id
                 FROM playlist_entry e
                 WHERE e.playlist_id IN (",
        );
        let mut list = query.separated(", ");
        for id in ids {
            list.push_bind(*id);
        }
        query.push(
            ")
             ),
             first_seen AS (
                 SELECT playlist_id, album_id,
                        CASE WHEN album_id IS NULL THEN release_group_id END AS release_group_id,
                        MIN(place) AS place
                 FROM shown
                 WHERE album_id IS NOT NULL OR release_group_id IS NOT NULL
                 GROUP BY 1, 2, 3
             ),
             ranked AS (
                 SELECT *, ROW_NUMBER() OVER (PARTITION BY playlist_id ORDER BY place) AS n
                 FROM first_seen
             )
             SELECT playlist_id, album_id, release_group_id FROM ranked
             WHERE n <= ",
        );
        query.push_bind(COVERS as i64);
        query.push(" ORDER BY playlist_id, n");
        let rows: Vec<(Uuid, Option<Uuid>, Option<Uuid>)> =
            query.build_query_as().fetch_all(db).await?;
        for (playlist, album, release_group) in rows {
            let cover = match (album, release_group) {
                (Some(album), _) => Cover::Album(album),
                (None, Some(group)) => Cover::ReleaseGroup(group),
                (None, None) => continue,
            };
            covers.entry(playlist).or_default().push(cover);
        }
    }
    Ok(covers)
}

/// The columns of a [`Playlist`] as account `?1` sees playlist `p`, joined
/// to its owner `o` and its share `s` with the account.
macro_rules! seen_as {
    () => {
        "SELECT p.id, p.name,
                (SELECT COUNT(*) FROM playlist_entry e WHERE e.playlist_id = p.id) AS track_count,
                o.username AS owner,
                p.account_id = ?1 AS is_owner,
                (p.account_id = ?1 OR COALESCE(s.can_edit, 0) = 1) AS can_edit,
                (p.account_id <> ?1 AND s.account_id IS NULL) AS through_collection
         FROM playlist p
         JOIN account o ON o.id = p.account_id
         LEFT JOIN playlist_share s ON s.playlist_id = p.id AND s.account_id = ?1"
    };
}

/// Whether account `?1` may see playlist `p`, joined to its share `s` with
/// the account: its own, shared with it, or in a collection it can see.
macro_rules! may_see {
    () => {
        concat!(
            "(p.account_id = ?1 OR s.account_id IS NOT NULL OR ",
            through_a_collection!("?1", "p.id"),
            ")"
        )
    };
}

/// A playlist the account owns, has had shared with it, or can see in a
/// collection, without its tracks. `None` if it has no such playlist.
async fn summary(
    conn: &mut SqliteConnection,
    account: Uuid,
    playlist: Uuid,
) -> sqlx::Result<Option<Playlist>> {
    sqlx::query_as(concat!(seen_as!(), " WHERE p.id = ?2 AND ", may_see!()))
        .bind(account)
        .bind(playlist)
        .fetch_optional(conn)
        .await
}

/// Those of these playlists the account may see, as it sees them, with
/// their covers.
pub(crate) async fn playlists_by_id(
    db: &SqlitePool,
    account: Uuid,
    ids: &[Uuid],
) -> sqlx::Result<HashMap<Uuid, Playlist>> {
    let mut found = HashMap::with_capacity(ids.len());
    let mut conn = db.acquire().await?;
    for id in ids {
        if let Some(playlist) = summary(&mut conn, account, *id).await? {
            found.insert(*id, playlist);
        }
    }
    drop(conn);
    let mut covers = covers(db, ids).await?;
    for (id, playlist) in &mut found {
        playlist.covers = covers.remove(id).unwrap_or_default();
    }
    Ok(found)
}

/// The playlist, if the account may see it and may also `edit` it, or own
/// it when `owner` is set.
async fn allowed(
    conn: &mut SqliteConnection,
    account: Uuid,
    playlist: Uuid,
    need: Need,
) -> Result<Playlist, PlaylistError> {
    let found = summary(conn, account, playlist)
        .await?
        .ok_or(PlaylistError::NotFound)?;
    match need {
        Need::Owner if !found.is_owner => Err(PlaylistError::NotAllowed(OWNER_ONLY)),
        Need::Edit if !found.can_edit => Err(PlaylistError::NotAllowed(LISTEN_ONLY)),
        _ => Ok(found),
    }
}

#[derive(Clone, Copy)]
enum Need {
    Owner,
    Edit,
}

pub async fn create_playlist(
    db: &SqlitePool,
    account: Uuid,
    name: &str,
) -> Result<Playlist, NameError> {
    let name = checked_name(name)?;
    let mut conn = db.acquire().await?;
    let id = insert_playlist(&mut conn, account, name).await?;
    Ok(summary(&mut conn, account, id)
        .await?
        .expect("a playlist just made is there"))
}

/// Adds an empty playlist of the account's called `name`: its ID.
async fn insert_playlist(
    conn: &mut SqliteConnection,
    account: Uuid,
    name: &str,
) -> sqlx::Result<Uuid> {
    let id = Uuid::now_v7();
    sqlx::query("INSERT INTO playlist (id, account_id, name, created_at) VALUES (?, ?, ?, ?)")
        .bind(id)
        .bind(account)
        .bind(name)
        .bind(unix_secs())
        .execute(conn)
        .await?;
    Ok(id)
}

/// Makes a playlist for the account named `name`, or, where it has one of
/// that name, "name (2)" and so on: for a playlist saved from elsewhere,
/// whose name the person did not choose. A name too long is cut short.
pub async fn create_playlist_named_after(
    db: &SqlitePool,
    account: Uuid,
    name: &str,
) -> Result<Playlist, NameError> {
    let name = name.trim();
    let name = if name.is_empty() { "Playlist" } else { name };
    let base: String = name.chars().take(LONGEST_NAME - 5).collect();
    let base = base.trim_end();
    for number in 1..=50 {
        let name = match number {
            1 => name.chars().take(LONGEST_NAME).collect(),
            _ => format!("{base} ({number})"),
        };
        match create_playlist(db, account, &name).await {
            Err(NameError::Taken) => continue,
            made => return made,
        }
    }
    Err(NameError::Taken)
}

/// Whether the account may see the playlist: its own, one shared with it,
/// or one in a collection it can see.
pub async fn can_see(db: &SqlitePool, account: Uuid, playlist: Uuid) -> sqlx::Result<bool> {
    sqlx::query_scalar(concat!(
        "SELECT EXISTS (
             SELECT 1 FROM playlist p
             LEFT JOIN playlist_share s ON s.playlist_id = p.id AND s.account_id = ?1
             WHERE p.id = ?2 AND ",
        may_see!(),
        ")"
    ))
    .bind(account)
    .bind(playlist)
    .fetch_one(db)
    .await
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

/// Renames one of the account's own playlists.
pub async fn rename_playlist(
    db: &SqlitePool,
    account: Uuid,
    playlist: Uuid,
    name: &str,
) -> Result<Playlist, PlaylistError> {
    let name = checked_name(name)?;
    let mut conn = db.acquire().await?;
    allowed(&mut conn, account, playlist, Need::Owner).await?;
    sqlx::query("UPDATE playlist SET name = ? WHERE id = ? AND account_id = ?")
        .bind(name)
        .bind(playlist)
        .bind(account)
        .execute(&mut *conn)
        .await?;
    summary(&mut conn, account, playlist)
        .await?
        .ok_or(PlaylistError::NotFound)
}

/// Deletes one of the account's own playlists.
pub async fn delete_playlist(
    db: &SqlitePool,
    account: Uuid,
    playlist: Uuid,
) -> Result<(), PlaylistError> {
    let mut conn = db.acquire().await?;
    allowed(&mut conn, account, playlist, Need::Owner).await?;
    sqlx::query("DELETE FROM playlist WHERE id = ? AND account_id = ?")
        .bind(playlist)
        .bind(account)
        .execute(&mut *conn)
        .await?;
    Ok(())
}

/// Every account that can see the playlist: its owner, those it is shared
/// with, and those who see it in a collection. None if there is no such
/// playlist.
pub async fn audience(db: &SqlitePool, playlist: Uuid) -> sqlx::Result<Vec<Uuid>> {
    sqlx::query_scalar(concat!(
        "SELECT a.id FROM account a
         WHERE EXISTS (SELECT 1 FROM playlist p WHERE p.id = ?1 AND p.account_id = a.id)
            OR EXISTS (SELECT 1 FROM playlist_share s
                       WHERE s.playlist_id = ?1 AND s.account_id = a.id)
            OR ",
        through_a_collection!("a.id", "?1")
    ))
    .bind(playlist)
    .fetch_all(db)
    .await
}

/// Everyone the account's playlist is shared with.
pub async fn shares(
    db: &SqlitePool,
    account: Uuid,
    playlist: Uuid,
) -> Result<Vec<Share>, PlaylistError> {
    let mut conn = db.acquire().await?;
    allowed(&mut conn, account, playlist, Need::Owner).await?;
    Ok(sqlx::query_as(
        "SELECT s.account_id, a.username, s.can_edit
         FROM playlist_share s JOIN account a ON a.id = s.account_id
         WHERE s.playlist_id = ?
         ORDER BY a.username",
    )
    .bind(playlist)
    .fetch_all(&mut *conn)
    .await?)
}

/// Shares the account's playlist with `with`, to listen to or, with
/// `can_edit`, to change too. Sharing again changes how.
pub async fn share(
    db: &SqlitePool,
    account: Uuid,
    playlist: Uuid,
    with: Uuid,
    can_edit: bool,
) -> Result<(), PlaylistError> {
    let mut conn = db.acquire().await?;
    allowed(&mut conn, account, playlist, Need::Owner).await?;
    if with == account {
        return Err(PlaylistError::NotAllowed("the playlist is yours already"));
    }
    let exists: bool = sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM account WHERE id = ?)")
        .bind(with)
        .fetch_one(&mut *conn)
        .await?;
    if !exists {
        return Err(PlaylistError::NoSuchAccount);
    }
    sqlx::query(
        "INSERT INTO playlist_share (playlist_id, account_id, can_edit, created_at)
         VALUES (?, ?, ?, ?)
         ON CONFLICT (playlist_id, account_id) DO UPDATE SET can_edit = excluded.can_edit",
    )
    .bind(playlist)
    .bind(with)
    .bind(can_edit)
    .bind(unix_secs())
    .execute(&mut *conn)
    .await?;
    Ok(())
}

/// Stops sharing a playlist with `with`. The owner can do this for anyone,
/// and anyone it is shared with for themselves, to stop seeing it.
pub async fn unshare(
    db: &SqlitePool,
    account: Uuid,
    playlist: Uuid,
    with: Uuid,
) -> Result<(), PlaylistError> {
    let mut conn = db.acquire().await?;
    let need = if with == account {
        None
    } else {
        Some(Need::Owner)
    };
    match need {
        Some(need) => {
            allowed(&mut conn, account, playlist, need).await?;
        }
        None => {
            summary(&mut conn, account, playlist)
                .await?
                .ok_or(PlaylistError::NotFound)?;
        }
    }
    sqlx::query("DELETE FROM playlist_share WHERE playlist_id = ? AND account_id = ?")
        .bind(playlist)
        .bind(with)
        .execute(&mut *conn)
        .await?;
    Ok(())
}

/// Puts someone else's playlist among the account's, to listen to as its
/// owner changes it, as if it were shared with the account: for a playlist
/// it was given a share link to, which the caller has checked. The owner
/// sees the account among those it is shared with, and can stop it. One
/// that is the account's own, or shared with it already, is left as it
/// is. Answers it as the account sees it now.
pub async fn follow(
    db: &SqlitePool,
    account: Uuid,
    playlist: Uuid,
) -> sqlx::Result<Option<Playlist>> {
    let mut conn = db.acquire().await?;
    // The WHERE keeps SQLite from reading ON CONFLICT as a join's ON.
    sqlx::query(
        "INSERT INTO playlist_share (playlist_id, account_id, can_edit, created_at)
         SELECT id, ?1, 0, ?2 FROM playlist WHERE id = ?3 AND account_id <> ?1
         ON CONFLICT (playlist_id, account_id) DO NOTHING",
    )
    .bind(account)
    .bind(unix_secs())
    .bind(playlist)
    .execute(&mut *conn)
    .await?;
    summary(&mut conn, account, playlist).await
}

/// Makes the account its own copy of a playlist it can see, named `name`
/// or else as the playlist is.
pub async fn copy_playlist(
    db: &SqlitePool,
    account: Uuid,
    playlist: Uuid,
    name: Option<&str>,
) -> Result<Playlist, PlaylistError> {
    let mut tx = db.begin().await?;
    let original = summary(&mut tx, account, playlist)
        .await?
        .ok_or(PlaylistError::NotFound)?;
    let name = checked_name(name.unwrap_or(&original.name))?;
    let id = insert_playlist(&mut tx, account, name).await?;
    for (position, (_, track)) in entries(&mut tx, playlist).await?.into_iter().enumerate() {
        sqlx::query(
            "INSERT INTO playlist_entry (id, playlist_id, track_id, position, added_at)
             VALUES (?, ?, ?, ?, ?)",
        )
        .bind(Uuid::now_v7())
        .bind(id)
        .bind(track)
        .bind(position as i64)
        .bind(unix_secs())
        .execute(&mut *tx)
        .await?;
    }
    let copy = summary(&mut tx, account, id)
        .await?
        .ok_or(PlaylistError::NotFound)?;
    tx.commit().await?;
    Ok(copy)
}

/// Everyone on the server but the account who can sign in, to share
/// playlists with.
pub async fn others(db: &SqlitePool, account: Uuid) -> sqlx::Result<Vec<Person>> {
    sqlx::query_as(
        "SELECT id, username FROM account WHERE id <> ? AND disabled = 0 ORDER BY username",
    )
    .bind(account)
    .fetch_all(db)
    .await
}

/// What became of adding a track to a playlist.
#[derive(Debug, PartialEq, Eq)]
pub enum Added {
    /// It is now the playlist's last track.
    Yes(Playlist),
    NoSuchPlaylist,
    NoSuchTrack,
    /// Shared with the account to listen to only.
    NotAllowed,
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
    match summary(&mut tx, account, playlist).await? {
        None => return Ok(Added::NoSuchPlaylist),
        Some(found) if !found.can_edit => return Ok(Added::NotAllowed),
        Some(_) => {}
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
    .bind(unix_secs())
    .execute(&mut *tx)
    .await?;
    let after = summary(&mut tx, account, playlist).await?;
    tx.commit().await?;
    Ok(after.map_or(Added::NoSuchPlaylist, Added::Yes))
}

/// Takes one entry out of a playlist the account may change. Returns
/// whether the playlist had it.
pub async fn remove_from_playlist(
    db: &SqlitePool,
    account: Uuid,
    playlist: Uuid,
    entry: Uuid,
) -> Result<bool, PlaylistError> {
    let mut conn = db.acquire().await?;
    allowed(&mut conn, account, playlist, Need::Edit).await?;
    let removed = sqlx::query("DELETE FROM playlist_entry WHERE id = ? AND playlist_id = ?")
        .bind(entry)
        .bind(playlist)
        .execute(&mut *conn)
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
) -> Result<bool, PlaylistError> {
    let mut tx = db.begin().await?;
    allowed(&mut tx, account, playlist, Need::Edit).await?;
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
