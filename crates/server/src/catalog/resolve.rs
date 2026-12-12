//! Finding, or creating, the catalog track that a provider's audio belongs to.
//!
//! A provider describes what it has by names and, when it knows them,
//! MusicBrainz IDs. Matching is deliberately conservative: when in doubt a new
//! entry is created, because a visible duplicate can be merged later while two
//! different tracks merged by mistake silently lose one of them.
//!
//! Names are compared ignoring ASCII case only.

use sqlx::SqliteConnection;
use uuid::Uuid;

/// What a provider knows about one track.
#[derive(Debug, Clone)]
pub struct TrackDescription<'a> {
    pub title: &'a str,
    pub artist: &'a str,
    pub artist_mbid: Option<Uuid>,
    pub recording_mbid: Option<Uuid>,
    pub duration_ms: Option<i64>,
    pub album: Option<AlbumDescription<'a>>,
}

/// The album a described track sits on, and where.
#[derive(Debug, Clone)]
pub struct AlbumDescription<'a> {
    pub title: &'a str,
    pub artist: &'a str,
    pub artist_mbid: Option<Uuid>,
    pub release_group_mbid: Option<Uuid>,
    pub disc: u32,
    pub position: Option<u32>,
    /// The catalog's album, when it is known: as when an album is refreshed
    /// from the page it came from, whatever that page now calls it.
    pub catalog_id: Option<Uuid>,
}

/// Returns the catalog track matching the description, creating the track
/// and its artist and album as needed.
///
/// A recording ID is decisive. Without one, a track only matches an existing
/// track with the same title at the same place on the same album, or, for a
/// track with no album, the same title by the same artist.
pub async fn resolve_track(
    conn: &mut SqliteConnection,
    described: &TrackDescription<'_>,
) -> sqlx::Result<Uuid> {
    match find_track(conn, described).await? {
        Found::Recording(track_id)
        | Found::ByName {
            track: Some(track_id),
            ..
        } => Ok(track_id),
        Found::ByName {
            track: None,
            artist_id,
            album_id,
        } => {
            let track_id = Uuid::now_v7();
            sqlx::query(
                "INSERT INTO track (id, mb_recording_id, title, duration_ms) VALUES (?, ?, ?, ?)",
            )
            .bind(track_id)
            .bind(described.recording_mbid)
            .bind(described.title)
            .bind(described.duration_ms)
            .execute(&mut *conn)
            .await?;
            credit_and_place(conn, track_id, described, artist_id, album_id).await?;
            Ok(track_id)
        }
    }
}

/// Resolves the new description of audio that belonged to `previous` until
/// the caller took its rendition away, as when a file is retagged.
///
/// A track that only that audio vouched for, with no MusicBrainz ID and no
/// other rendition, is the same track with its tags corrected. It keeps its
/// ID, and with it everyone's favorites, playlists and plays, and takes on
/// the description, unless the description is of another track the catalog
/// has. Then what people kept of `previous` moves to that track, and the
/// caller is to prune `previous`.
pub async fn resolve_retagged(
    conn: &mut SqliteConnection,
    previous: Uuid,
    described: &TrackDescription<'_>,
) -> sqlx::Result<Uuid> {
    let only_that_audio: bool = sqlx::query_scalar(
        "SELECT EXISTS (
             SELECT 1 FROM track
             WHERE id = ?1 AND mb_recording_id IS NULL
               AND NOT EXISTS (SELECT 1 FROM rendition r WHERE r.track_id = ?1)
         )",
    )
    .bind(previous)
    .fetch_one(&mut *conn)
    .await?;
    if !only_that_audio {
        return resolve_track(conn, described).await;
    }
    // Its places on albums are free for the description to take.
    sqlx::query("DELETE FROM album_track WHERE track_id = ?")
        .bind(previous)
        .execute(&mut *conn)
        .await?;
    let other = match find_track(conn, described).await? {
        Found::Recording(track_id) => track_id,
        Found::ByName {
            track: Some(track_id),
            ..
        } if track_id != previous => track_id,
        Found::ByName {
            artist_id,
            album_id,
            ..
        } => {
            rewrite_track(conn, previous, described, artist_id, album_id).await?;
            return Ok(previous);
        }
    };
    // What a person kept of one is theirs of the other, unless they kept it
    // of both already.
    for statement in [
        "UPDATE OR IGNORE favorite_track SET track_id = ?2 WHERE track_id = ?1",
        "UPDATE playlist_entry SET track_id = ?2 WHERE track_id = ?1",
        "UPDATE OR IGNORE play SET track_id = ?2 WHERE track_id = ?1",
        "UPDATE OR IGNORE skip SET track_id = ?2 WHERE track_id = ?1",
    ] {
        sqlx::query(statement)
            .bind(previous)
            .bind(other)
            .execute(&mut *conn)
            .await?;
    }
    Ok(other)
}

/// What [`find_track`] found.
enum Found {
    /// The track with the described recording ID.
    Recording(Uuid),
    /// The track matching the description's names, if one does, and the
    /// artist and album the description names, which are added if the
    /// catalog has neither.
    ByName {
        track: Option<Uuid>,
        artist_id: Uuid,
        album_id: Option<Uuid>,
    },
}

/// Finds the track matching the description by the rules of
/// [`resolve_track`], adding the artist and album it names if needed.
async fn find_track(
    conn: &mut SqliteConnection,
    described: &TrackDescription<'_>,
) -> sqlx::Result<Found> {
    if let Some(mbid) = described.recording_mbid
        && let Some(track_id) = track_by_mbid(conn, mbid).await?
    {
        if let Some(album) = &described.album {
            let album_id = resolve_album(conn, album).await?;
            ensure_on_album(conn, album_id, album, track_id).await?;
        }
        return Ok(Found::Recording(track_id));
    }

    let artist_id = resolve_artist(conn, described.artist, described.artist_mbid).await?;
    let album_id = match &described.album {
        Some(album) => Some(resolve_album(conn, album).await?),
        None => None,
    };

    let existing = match (&described.album, album_id) {
        (Some(album), Some(album_id)) => {
            track_on_album(conn, album_id, album, described.title).await?
        }
        _ => loose_track(conn, described.title, artist_id).await?,
    };
    // A match that already carries a different recording ID is a different
    // recording, however alike the names are. (The same ID was handled above.)
    let existing = existing
        .filter(|(_, existing_mbid)| existing_mbid.is_none() || described.recording_mbid.is_none());

    if let Some((track_id, _)) = existing {
        sqlx::query(
            "UPDATE track SET
                 mb_recording_id = coalesce(mb_recording_id, ?),
                 duration_ms = coalesce(duration_ms, ?)
             WHERE id = ?",
        )
        .bind(described.recording_mbid)
        .bind(described.duration_ms)
        .bind(track_id)
        .execute(&mut *conn)
        .await?;
    }
    Ok(Found::ByName {
        track: existing.map(|(track_id, _)| track_id),
        artist_id,
        album_id,
    })
}

/// Makes `track_id`, which is on no album, the described track: its title,
/// recording, length, artist and place on the album. Lyrics found for its
/// old title or artist go, to be looked up again.
async fn rewrite_track(
    conn: &mut SqliteConnection,
    track_id: Uuid,
    described: &TrackDescription<'_>,
    artist_id: Uuid,
    album_id: Option<Uuid>,
) -> sqlx::Result<()> {
    sqlx::query(
        "DELETE FROM lyrics
         WHERE track_id = ?1 AND NOT EXISTS (
             SELECT 1 FROM track t
             JOIN track_artist c ON c.track_id = t.id AND c.position = 0
             WHERE t.id = ?1 AND t.title = ?2 AND c.credited_name = ?3
         )",
    )
    .bind(track_id)
    .bind(described.title)
    .bind(described.artist)
    .execute(&mut *conn)
    .await?;
    sqlx::query(
        "UPDATE track SET
             title = ?,
             mb_recording_id = coalesce(?, mb_recording_id),
             duration_ms = coalesce(?, duration_ms)
         WHERE id = ?",
    )
    .bind(described.title)
    .bind(described.recording_mbid)
    .bind(described.duration_ms)
    .bind(track_id)
    .execute(&mut *conn)
    .await?;
    sqlx::query("DELETE FROM track_artist WHERE track_id = ?")
        .bind(track_id)
        .execute(&mut *conn)
        .await?;
    credit_and_place(conn, track_id, described, artist_id, album_id).await
}

/// Credits a track that has no artist to `artist_id`, under the described
/// name, and puts it on the described album.
async fn credit_and_place(
    conn: &mut SqliteConnection,
    track_id: Uuid,
    described: &TrackDescription<'_>,
    artist_id: Uuid,
    album_id: Option<Uuid>,
) -> sqlx::Result<()> {
    sqlx::query(
        "INSERT INTO track_artist (track_id, position, artist_id, credited_name, join_phrase)
         VALUES (?, 0, ?, ?, '')",
    )
    .bind(track_id)
    .bind(artist_id)
    .bind(described.artist)
    .execute(&mut *conn)
    .await?;
    if let (Some(album), Some(album_id)) = (&described.album, album_id) {
        place_on_album(conn, album_id, album, track_id).await?;
    }
    Ok(())
}

async fn track_by_mbid(conn: &mut SqliteConnection, mbid: Uuid) -> sqlx::Result<Option<Uuid>> {
    sqlx::query_scalar("SELECT id FROM track WHERE mb_recording_id = ?")
        .bind(mbid)
        .fetch_optional(conn)
        .await
}

/// An artist with this MusicBrainz ID, else one with this name. A name match
/// that has no MusicBrainz ID yet takes on the given one.
async fn resolve_artist(
    conn: &mut SqliteConnection,
    name: &str,
    mbid: Option<Uuid>,
) -> sqlx::Result<Uuid> {
    if let Some(mbid) = mbid {
        let by_mbid: Option<Uuid> =
            sqlx::query_scalar("SELECT id FROM artist WHERE mb_artist_id = ?")
                .bind(mbid)
                .fetch_optional(&mut *conn)
                .await?;
        if let Some(id) = by_mbid {
            return Ok(id);
        }
    }

    // With an ID in hand, an artist of the same name under another ID is a
    // different artist; only one without an ID can be the same.
    let by_name: Option<Uuid> = sqlx::query_scalar(
        "SELECT id FROM artist
         WHERE name = ? COLLATE NOCASE AND (? IS NULL OR mb_artist_id IS NULL)
         ORDER BY mb_artist_id IS NULL, id
         LIMIT 1",
    )
    .bind(name)
    .bind(mbid)
    .fetch_optional(&mut *conn)
    .await?;
    if let Some(id) = by_name {
        sqlx::query("UPDATE artist SET mb_artist_id = coalesce(mb_artist_id, ?) WHERE id = ?")
            .bind(mbid)
            .bind(id)
            .execute(&mut *conn)
            .await?;
        return Ok(id);
    }

    let id = Uuid::now_v7();
    sqlx::query("INSERT INTO artist (id, mb_artist_id, name, sort_name) VALUES (?, ?, ?, ?)")
        .bind(id)
        .bind(mbid)
        .bind(name)
        .bind(name)
        .execute(&mut *conn)
        .await?;
    Ok(id)
}

/// The catalog's album for the description, added if it has none.
pub async fn album_for(
    conn: &mut SqliteConnection,
    album: &AlbumDescription<'_>,
) -> sqlx::Result<Uuid> {
    resolve_album(conn, album).await
}

/// Puts a track known to be the described one some other way, such as the
/// page it came from, at its place on the album: moved there if the album
/// has it elsewhere, as a song added on its own and then with its album is,
/// where the place is free. Returns the album.
pub async fn place_known_track(
    conn: &mut SqliteConnection,
    album: &AlbumDescription<'_>,
    track_id: Uuid,
) -> sqlx::Result<Uuid> {
    let album_id = resolve_album(conn, album).await?;
    let at: Option<(i64, i64)> = sqlx::query_as(
        "SELECT disc, position FROM album_track WHERE album_id = ? AND track_id = ? LIMIT 1",
    )
    .bind(album_id)
    .bind(track_id)
    .fetch_optional(&mut *conn)
    .await?;
    match (at, album.position) {
        (None, _) => place_on_album(conn, album_id, album, track_id).await?,
        (Some(place), Some(wanted)) if place != (i64::from(album.disc), i64::from(wanted)) => {
            sqlx::query(
                "UPDATE album_track SET disc = ?1, position = ?2
                 WHERE album_id = ?3 AND track_id = ?4
                   AND NOT EXISTS (SELECT 1 FROM album_track
                                   WHERE album_id = ?3 AND disc = ?1 AND position = ?2)",
            )
            .bind(album.disc)
            .bind(wanted)
            .bind(album_id)
            .bind(track_id)
            .execute(&mut *conn)
            .await?;
        }
        _ => {}
    }
    Ok(album_id)
}

/// An album with this release group ID, else one with this title whose first
/// credited artist is the described album artist.
async fn resolve_album(
    conn: &mut SqliteConnection,
    album: &AlbumDescription<'_>,
) -> sqlx::Result<Uuid> {
    if let Some(id) = album.catalog_id {
        return Ok(id);
    }
    if let Some(mbid) = album.release_group_mbid {
        let by_mbid: Option<Uuid> =
            sqlx::query_scalar("SELECT id FROM album WHERE mb_release_group_id = ?")
                .bind(mbid)
                .fetch_optional(&mut *conn)
                .await?;
        if let Some(id) = by_mbid {
            return Ok(id);
        }
    }

    let artist_id = resolve_artist(conn, album.artist, album.artist_mbid).await?;
    // Same rule as for artists: an album of the same name under another
    // release group ID is a different album (self-titled albums, for one).
    let by_name: Option<Uuid> = sqlx::query_scalar(
        "SELECT a.id FROM album a
         JOIN album_artist c ON c.album_id = a.id AND c.position = 0
         WHERE a.title = ? COLLATE NOCASE AND c.artist_id = ?
           AND (? IS NULL OR a.mb_release_group_id IS NULL)
         ORDER BY a.mb_release_group_id IS NULL, a.id
         LIMIT 1",
    )
    .bind(album.title)
    .bind(artist_id)
    .bind(album.release_group_mbid)
    .fetch_optional(&mut *conn)
    .await?;
    if let Some(id) = by_name {
        sqlx::query(
            "UPDATE album SET mb_release_group_id = coalesce(mb_release_group_id, ?) WHERE id = ?",
        )
        .bind(album.release_group_mbid)
        .bind(id)
        .execute(&mut *conn)
        .await?;
        return Ok(id);
    }

    let id = Uuid::now_v7();
    sqlx::query("INSERT INTO album (id, mb_release_group_id, title) VALUES (?, ?, ?)")
        .bind(id)
        .bind(album.release_group_mbid)
        .bind(album.title)
        .execute(&mut *conn)
        .await?;
    sqlx::query(
        "INSERT INTO album_artist (album_id, position, artist_id, credited_name, join_phrase)
         VALUES (?, 0, ?, ?, '')",
    )
    .bind(id)
    .bind(artist_id)
    .bind(album.artist)
    .execute(&mut *conn)
    .await?;
    Ok(id)
}

/// The track with this title at the described place on the album. When the
/// description has no position, the title must be unique on the album.
async fn track_on_album(
    conn: &mut SqliteConnection,
    album_id: Uuid,
    album: &AlbumDescription<'_>,
    title: &str,
) -> sqlx::Result<Option<(Uuid, Option<Uuid>)>> {
    let mut matches: Vec<(Uuid, Option<Uuid>)> = sqlx::query_as(
        "SELECT t.id, t.mb_recording_id
         FROM album_track at
         JOIN track t ON t.id = at.track_id
         WHERE at.album_id = ? AND t.title = ? COLLATE NOCASE
           AND (? IS NULL OR (at.disc = ? AND at.position = ?))
         LIMIT 2",
    )
    .bind(album_id)
    .bind(title)
    .bind(album.position)
    .bind(album.disc)
    .bind(album.position)
    .fetch_all(conn)
    .await?;
    Ok(if matches.len() == 1 {
        matches.pop()
    } else {
        None
    })
}

/// A track with this title by this artist that is not on any album.
async fn loose_track(
    conn: &mut SqliteConnection,
    title: &str,
    artist_id: Uuid,
) -> sqlx::Result<Option<(Uuid, Option<Uuid>)>> {
    sqlx::query_as(
        "SELECT t.id, t.mb_recording_id
         FROM track t
         JOIN track_artist c ON c.track_id = t.id AND c.position = 0
         WHERE t.title = ? COLLATE NOCASE AND c.artist_id = ?
           AND NOT EXISTS (SELECT 1 FROM album_track at WHERE at.track_id = t.id)
         ORDER BY t.id
         LIMIT 1",
    )
    .bind(title)
    .bind(artist_id)
    .fetch_optional(conn)
    .await
}

async fn ensure_on_album(
    conn: &mut SqliteConnection,
    album_id: Uuid,
    album: &AlbumDescription<'_>,
    track_id: Uuid,
) -> sqlx::Result<()> {
    let already: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM album_track WHERE album_id = ? AND track_id = ?)",
    )
    .bind(album_id)
    .bind(track_id)
    .fetch_one(&mut *conn)
    .await?;
    if !already {
        place_on_album(conn, album_id, album, track_id).await?;
    }
    Ok(())
}

/// Puts the track at its described place on the album, or after the last
/// track of that disc when the place is unknown or taken by another track.
async fn place_on_album(
    conn: &mut SqliteConnection,
    album_id: Uuid,
    album: &AlbumDescription<'_>,
    track_id: Uuid,
) -> sqlx::Result<()> {
    sqlx::query(
        "INSERT INTO album_track (album_id, disc, position, track_id)
         SELECT ?1, ?2,
                CASE
                    WHEN ?3 IS NOT NULL AND NOT EXISTS (
                        SELECT 1 FROM album_track
                        WHERE album_id = ?1 AND disc = ?2 AND position = ?3
                    ) THEN ?3
                    ELSE (
                        SELECT coalesce(max(position), 0) + 1 FROM album_track
                        WHERE album_id = ?1 AND disc = ?2
                    )
                END,
                ?4",
    )
    .bind(album_id)
    .bind(album.disc)
    .bind(album.position)
    .bind(track_id)
    .execute(conn)
    .await?;
    Ok(())
}
