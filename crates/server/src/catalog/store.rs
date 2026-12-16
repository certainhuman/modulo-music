//! SQL for reading and writing the catalog.
//!
//! Writes take a connection so callers can group them in a transaction.
//! Every write keyed by a MusicBrainz ID is an upsert.

use std::collections::{HashMap, HashSet};

use sqlx::{SqliteConnection, SqliteExecutor, SqlitePool};
use uuid::Uuid;

use super::{
    Album, AlbumDetail, AlbumTrack, Artist, ArtistCredit, ArtistDetail, Page, Rendition, Track,
};
use crate::time::unix_ms;

pub struct ArtistInput<'a> {
    pub musicbrainz_id: Uuid,
    pub name: &'a str,
    pub sort_name: &'a str,
    pub disambiguation: Option<&'a str>,
}

pub struct AlbumInput<'a> {
    pub musicbrainz_release_group_id: Uuid,
    pub musicbrainz_release_id: Uuid,
    pub title: &'a str,
    pub kind: Option<&'a str>,
    pub first_release_date: Option<&'a str>,
}

pub struct TrackInput<'a> {
    pub musicbrainz_id: Uuid,
    pub title: &'a str,
    pub duration_ms: Option<i64>,
}

pub struct CreditInput<'a> {
    pub artist_id: Uuid,
    pub credited_name: &'a str,
    pub join_phrase: &'a str,
}

pub struct AlbumTrackInput {
    pub disc: u32,
    pub position: u32,
    pub track_id: Uuid,
}

/// Inserts the artist, or updates it if its MusicBrainz ID is already known.
/// Returns the catalog ID either way.
pub async fn upsert_artist(
    conn: &mut SqliteConnection,
    artist: &ArtistInput<'_>,
) -> sqlx::Result<Uuid> {
    sqlx::query_scalar(
        "INSERT INTO artist (id, mb_artist_id, name, sort_name, disambiguation)
         VALUES (?, ?, ?, ?, ?)
         ON CONFLICT (mb_artist_id) DO UPDATE SET
             name = excluded.name,
             sort_name = excluded.sort_name,
             disambiguation = excluded.disambiguation
         RETURNING id",
    )
    .bind(Uuid::now_v7())
    .bind(artist.musicbrainz_id)
    .bind(artist.name)
    .bind(artist.sort_name)
    .bind(artist.disambiguation)
    .fetch_one(conn)
    .await
}

/// The catalog's artist for `artist`, added if the catalog lacks them but
/// left as it is if not: for an artist known only in part.
pub async fn ensure_artist(
    conn: &mut SqliteConnection,
    artist: &ArtistInput<'_>,
) -> sqlx::Result<Uuid> {
    sqlx::query_scalar(
        "INSERT INTO artist (id, mb_artist_id, name, sort_name, disambiguation)
         VALUES (?, ?, ?, ?, ?)
         ON CONFLICT (mb_artist_id) DO UPDATE SET mb_artist_id = mb_artist_id
         RETURNING id",
    )
    .bind(Uuid::now_v7())
    .bind(artist.musicbrainz_id)
    .bind(artist.name)
    .bind(artist.sort_name)
    .bind(artist.disambiguation)
    .fetch_one(conn)
    .await
}

/// The catalog's artist with this MusicBrainz ID, if it has one.
pub async fn artist_id_by_musicbrainz_id(
    db: impl SqliteExecutor<'_>,
    mbid: Uuid,
) -> sqlx::Result<Option<Uuid>> {
    sqlx::query_scalar("SELECT id FROM artist WHERE mb_artist_id = ?")
        .bind(mbid)
        .fetch_optional(db)
        .await
}

pub async fn upsert_album(
    conn: &mut SqliteConnection,
    album: &AlbumInput<'_>,
) -> sqlx::Result<Uuid> {
    sqlx::query_scalar(
        "INSERT INTO album
             (id, mb_release_group_id, mb_release_id, title, kind, first_release_date)
         VALUES (?, ?, ?, ?, ?, ?)
         ON CONFLICT (mb_release_group_id) DO UPDATE SET
             mb_release_id = excluded.mb_release_id,
             title = excluded.title,
             kind = excluded.kind,
             first_release_date = excluded.first_release_date
         RETURNING id",
    )
    .bind(Uuid::now_v7())
    .bind(album.musicbrainz_release_group_id)
    .bind(album.musicbrainz_release_id)
    .bind(album.title)
    .bind(album.kind)
    .bind(album.first_release_date)
    .fetch_one(conn)
    .await
}

/// A missing duration never overwrites a known one: the same recording can
/// arrive with a length from one source and without it from another.
pub async fn upsert_track(
    conn: &mut SqliteConnection,
    track: &TrackInput<'_>,
) -> sqlx::Result<Uuid> {
    sqlx::query_scalar(
        "INSERT INTO track (id, mb_recording_id, title, duration_ms)
         VALUES (?, ?, ?, ?)
         ON CONFLICT (mb_recording_id) DO UPDATE SET
             title = excluded.title,
             duration_ms = coalesce(excluded.duration_ms, track.duration_ms)
         RETURNING id",
    )
    .bind(Uuid::now_v7())
    .bind(track.musicbrainz_id)
    .bind(track.title)
    .bind(track.duration_ms)
    .fetch_one(conn)
    .await
}

pub async fn replace_album_artists(
    conn: &mut SqliteConnection,
    album_id: Uuid,
    credits: &[CreditInput<'_>],
) -> sqlx::Result<()> {
    sqlx::query("DELETE FROM album_artist WHERE album_id = ?")
        .bind(album_id)
        .execute(&mut *conn)
        .await?;
    for (position, credit) in credits.iter().enumerate() {
        sqlx::query(
            "INSERT INTO album_artist
                 (album_id, position, artist_id, credited_name, join_phrase)
             VALUES (?, ?, ?, ?, ?)",
        )
        .bind(album_id)
        .bind(position as u32)
        .bind(credit.artist_id)
        .bind(credit.credited_name)
        .bind(credit.join_phrase)
        .execute(&mut *conn)
        .await?;
    }
    Ok(())
}

pub async fn replace_track_artists(
    conn: &mut SqliteConnection,
    track_id: Uuid,
    credits: &[CreditInput<'_>],
) -> sqlx::Result<()> {
    sqlx::query("DELETE FROM track_artist WHERE track_id = ?")
        .bind(track_id)
        .execute(&mut *conn)
        .await?;
    for (position, credit) in credits.iter().enumerate() {
        sqlx::query(
            "INSERT INTO track_artist
                 (track_id, position, artist_id, credited_name, join_phrase)
             VALUES (?, ?, ?, ?, ?)",
        )
        .bind(track_id)
        .bind(position as u32)
        .bind(credit.artist_id)
        .bind(credit.credited_name)
        .bind(credit.join_phrase)
        .execute(&mut *conn)
        .await?;
    }
    Ok(())
}

pub async fn replace_album_tracks(
    conn: &mut SqliteConnection,
    album_id: Uuid,
    tracks: &[AlbumTrackInput],
) -> sqlx::Result<()> {
    sqlx::query("DELETE FROM album_track WHERE album_id = ?")
        .bind(album_id)
        .execute(&mut *conn)
        .await?;
    for entry in tracks {
        sqlx::query(
            "INSERT INTO album_track (album_id, disc, position, track_id)
             VALUES (?, ?, ?, ?)",
        )
        .bind(album_id)
        .bind(entry.disc)
        .bind(entry.position)
        .bind(entry.track_id)
        .execute(&mut *conn)
        .await?;
    }
    Ok(())
}

#[derive(sqlx::FromRow)]
struct ArtistRow {
    id: Uuid,
    mb_artist_id: Option<Uuid>,
    name: String,
    sort_name: String,
    disambiguation: Option<String>,
}

impl From<ArtistRow> for Artist {
    fn from(row: ArtistRow) -> Self {
        Self {
            id: row.id,
            musicbrainz_id: row.mb_artist_id,
            name: row.name,
            sort_name: row.sort_name,
            disambiguation: row.disambiguation,
        }
    }
}

pub async fn list_artists(db: &SqlitePool, page: Page) -> sqlx::Result<Vec<Artist>> {
    let rows: Vec<ArtistRow> = sqlx::query_as(
        "SELECT id, mb_artist_id, name, sort_name, disambiguation
         FROM artist
         ORDER BY sort_name COLLATE NOCASE, id
         LIMIT ? OFFSET ?",
    )
    .bind(page.limit)
    .bind(page.offset)
    .fetch_all(db)
    .await?;
    Ok(rows.into_iter().map(Artist::from).collect())
}

/// The artist and every album they are credited on, oldest first.
pub async fn get_artist(db: &SqlitePool, id: Uuid) -> sqlx::Result<Option<ArtistDetail>> {
    let row: Option<ArtistRow> = sqlx::query_as(
        "SELECT id, mb_artist_id, name, sort_name, disambiguation FROM artist WHERE id = ?",
    )
    .bind(id)
    .fetch_optional(db)
    .await?;
    let Some(row) = row else { return Ok(None) };

    let albums: Vec<AlbumRow> = sqlx::query_as(
        "SELECT a.id, a.mb_release_group_id, a.mb_release_id, a.title, a.kind,
                a.first_release_date, c.artist_id, c.credited_name, c.join_phrase, ar.mb_artist_id AS artist_mbid
         FROM album a
         LEFT JOIN album_artist c ON c.album_id = a.id
         LEFT JOIN artist ar ON ar.id = c.artist_id
         WHERE a.id IN (SELECT album_id FROM album_artist WHERE artist_id = ?)
         ORDER BY a.first_release_date, a.title COLLATE NOCASE, a.id, c.position",
    )
    .bind(id)
    .fetch_all(db)
    .await?;

    Ok(Some(ArtistDetail {
        artist: row.into(),
        albums: fold_albums(albums)
            .into_iter()
            .map(|(album, _)| album)
            .collect(),
    }))
}

/// One row per album credit; albums without credits still produce one row.
#[derive(sqlx::FromRow)]
struct AlbumRow {
    id: Uuid,
    mb_release_group_id: Option<Uuid>,
    mb_release_id: Option<Uuid>,
    title: String,
    kind: Option<String>,
    first_release_date: Option<String>,
    artist_id: Option<Uuid>,
    credited_name: Option<String>,
    join_phrase: Option<String>,
    artist_mbid: Option<Uuid>,
}

/// Groups credit rows back into albums, paired with each album's release ID.
/// Rows for the same album must be adjacent and in credit order.
fn fold_albums(rows: Vec<AlbumRow>) -> Vec<(Album, Option<Uuid>)> {
    let mut albums: Vec<(Album, Option<Uuid>)> = Vec::new();
    for row in rows {
        if albums.last().map(|(album, _)| album.id) != Some(row.id) {
            albums.push((
                Album {
                    id: row.id,
                    musicbrainz_id: row.mb_release_group_id,
                    title: row.title,
                    kind: row.kind,
                    first_release_date: row.first_release_date,
                    artists: Vec::new(),
                },
                row.mb_release_id,
            ));
        }
        let credit = credit_from_parts(
            row.artist_id,
            row.credited_name,
            row.join_phrase,
            row.artist_mbid,
        );
        if let (Some(credit), Some((album, _))) = (credit, albums.last_mut()) {
            album.artists.push(credit);
        }
    }
    albums
}

fn credit_from_parts(
    artist_id: Option<Uuid>,
    credited_name: Option<String>,
    join_phrase: Option<String>,
    artist_mbid: Option<Uuid>,
) -> Option<ArtistCredit> {
    Some(ArtistCredit {
        artist_id: artist_id?,
        musicbrainz_id: artist_mbid,
        name: credited_name?,
        join_phrase: join_phrase.unwrap_or_default(),
    })
}

/// Which of these MusicBrainz release groups are in the catalog, and under
/// which catalog ID.
pub async fn albums_by_musicbrainz_id(
    db: &SqlitePool,
    release_group_ids: &[Uuid],
) -> sqlx::Result<HashMap<Uuid, Uuid>> {
    if release_group_ids.is_empty() {
        return Ok(HashMap::new());
    }
    let mut query = sqlx::QueryBuilder::new(
        "SELECT mb_release_group_id, id FROM album WHERE mb_release_group_id IN (",
    );
    let mut ids = query.separated(", ");
    for id in release_group_ids {
        ids.push_bind(*id);
    }
    query.push(")");
    let rows: Vec<(Uuid, Uuid)> = query.build_query_as().fetch_all(db).await?;
    Ok(rows.into_iter().collect())
}

pub async fn list_albums(db: &SqlitePool, page: Page) -> sqlx::Result<Vec<Album>> {
    let rows: Vec<AlbumRow> = sqlx::query_as(
        "SELECT a.id, a.mb_release_group_id, a.mb_release_id, a.title, a.kind,
                a.first_release_date, c.artist_id, c.credited_name, c.join_phrase, ar.mb_artist_id AS artist_mbid
         FROM (SELECT * FROM album ORDER BY title COLLATE NOCASE, id LIMIT ? OFFSET ?) a
         LEFT JOIN album_artist c ON c.album_id = a.id
         LEFT JOIN artist ar ON ar.id = c.artist_id
         ORDER BY a.title COLLATE NOCASE, a.id, c.position",
    )
    .bind(page.limit)
    .bind(page.offset)
    .fetch_all(db)
    .await?;
    Ok(fold_albums(rows)
        .into_iter()
        .map(|(album, _)| album)
        .collect())
}

/// The albums with these IDs, by ID. IDs the catalog does not have are left
/// out.
pub async fn albums_by_id(db: &SqlitePool, ids: &[Uuid]) -> sqlx::Result<HashMap<Uuid, Album>> {
    let mut albums = HashMap::with_capacity(ids.len());
    for ids in ids.chunks(IDS_PER_QUERY) {
        let mut query = sqlx::QueryBuilder::new(
            "SELECT a.id, a.mb_release_group_id, a.mb_release_id, a.title, a.kind,
                    a.first_release_date, c.artist_id, c.credited_name, c.join_phrase,
                    ar.mb_artist_id AS artist_mbid
             FROM album a
             LEFT JOIN album_artist c ON c.album_id = a.id
             LEFT JOIN artist ar ON ar.id = c.artist_id
             WHERE a.id IN (",
        );
        let mut list = query.separated(", ");
        for id in ids {
            list.push_bind(*id);
        }
        query.push(") ORDER BY a.id, c.position");
        let rows: Vec<AlbumRow> = query.build_query_as().fetch_all(db).await?;
        albums.extend(
            fold_albums(rows)
                .into_iter()
                .map(|(album, _)| (album.id, album)),
        );
    }
    Ok(albums)
}

pub async fn get_album(db: &SqlitePool, id: Uuid) -> sqlx::Result<Option<AlbumDetail>> {
    let rows: Vec<AlbumRow> = sqlx::query_as(
        "SELECT a.id, a.mb_release_group_id, a.mb_release_id, a.title, a.kind,
                a.first_release_date, c.artist_id, c.credited_name, c.join_phrase, ar.mb_artist_id AS artist_mbid
         FROM album a
         LEFT JOIN album_artist c ON c.album_id = a.id
         LEFT JOIN artist ar ON ar.id = c.artist_id
         WHERE a.id = ?
         ORDER BY c.position",
    )
    .bind(id)
    .fetch_all(db)
    .await?;
    let Some((album, musicbrainz_release_id)) = fold_albums(rows).into_iter().next() else {
        return Ok(None);
    };

    let rows: Vec<TrackRow> = sqlx::query_as(
        "SELECT at.disc, at.position, t.id, t.mb_recording_id, t.title, t.duration_ms,
                c.artist_id, c.credited_name, c.join_phrase, ar.mb_artist_id AS artist_mbid
         FROM album_track at
         JOIN track t ON t.id = at.track_id
         LEFT JOIN track_artist c ON c.track_id = t.id
         LEFT JOIN artist ar ON ar.id = c.artist_id
         WHERE at.album_id = ?
         ORDER BY at.disc, at.position, c.position",
    )
    .bind(id)
    .fetch_all(db)
    .await?;

    let mut tracks = fold_tracks(rows);

    let renditions: Vec<RenditionRow> = sqlx::query_as(
        "SELECT id, track_id, provider, provider_ref, codec, lossless, bitrate_kbps,
                sample_rate_hz, bit_depth, channels, duration_ms, size_bytes,
                loudness_lufs, true_peak_dbtp,
                EXISTS (SELECT 1 FROM rendition_levels
                        WHERE rendition_id = rendition.id AND data IS NOT NULL) AS levels
         FROM rendition
         WHERE track_id IN (SELECT track_id FROM album_track WHERE album_id = ?)",
    )
    .bind(id)
    .fetch_all(db)
    .await?;
    let by_track = group_renditions(renditions);
    for entry in &mut tracks {
        if let Some(renditions) = by_track.get(&entry.track.id) {
            entry.track.renditions = renditions.iter().map(|(r, _)| r.clone()).collect();
        }
    }

    Ok(Some(AlbumDetail {
        album,
        musicbrainz_release_id,
        tracks,
    }))
}

/// One row per track credit. `disc` and `position` are the track's place on
/// an album, and zero when the track was not selected through one.
#[derive(sqlx::FromRow)]
struct TrackRow {
    disc: u32,
    position: u32,
    id: Uuid,
    mb_recording_id: Option<Uuid>,
    title: String,
    duration_ms: Option<i64>,
    artist_id: Option<Uuid>,
    credited_name: Option<String>,
    join_phrase: Option<String>,
    artist_mbid: Option<Uuid>,
}

/// Groups credit rows back into tracks. Rows for the same album position
/// must be adjacent and in credit order.
fn fold_tracks(rows: Vec<TrackRow>) -> Vec<AlbumTrack> {
    let mut tracks: Vec<AlbumTrack> = Vec::new();
    for row in rows {
        let same_entry = tracks
            .last()
            .is_some_and(|last| (last.disc, last.position) == (row.disc, row.position));
        if !same_entry {
            tracks.push(AlbumTrack {
                disc: row.disc,
                position: row.position,
                track: Track {
                    id: row.id,
                    musicbrainz_id: row.mb_recording_id,
                    title: row.title,
                    duration_ms: row.duration_ms,
                    artists: Vec::new(),
                    renditions: Vec::new(),
                },
            });
        }
        let credit = credit_from_parts(
            row.artist_id,
            row.credited_name,
            row.join_phrase,
            row.artist_mbid,
        );
        if let (Some(credit), Some(entry)) = (credit, tracks.last_mut()) {
            entry.track.artists.push(credit);
        }
    }
    tracks
}

pub async fn get_track(db: &SqlitePool, id: Uuid) -> sqlx::Result<Option<Track>> {
    let rows: Vec<TrackRow> = sqlx::query_as(
        "SELECT 0 AS disc, 0 AS position, t.id, t.mb_recording_id, t.title, t.duration_ms,
                c.artist_id, c.credited_name, c.join_phrase, ar.mb_artist_id AS artist_mbid
         FROM track t
         LEFT JOIN track_artist c ON c.track_id = t.id
         LEFT JOIN artist ar ON ar.id = c.artist_id
         WHERE t.id = ?
         ORDER BY c.position",
    )
    .bind(id)
    .fetch_all(db)
    .await?;
    let Some(mut track) = fold_tracks(rows)
        .into_iter()
        .next()
        .map(|entry| entry.track)
    else {
        return Ok(None);
    };
    track.renditions = renditions_of_track(db, id)
        .await?
        .into_iter()
        .map(|(rendition, _)| rendition)
        .collect();
    Ok(Some(track))
}

/// The most IDs put into one query. SQLite allows far more; this keeps any
/// one statement to a sensible size.
const IDS_PER_QUERY: usize = 500;

/// The tracks with these IDs, each with its credits and renditions. IDs the
/// catalog does not have are simply not in the answer.
pub async fn tracks_by_id(db: &SqlitePool, ids: &[Uuid]) -> sqlx::Result<HashMap<Uuid, Track>> {
    let mut tracks: HashMap<Uuid, Track> = HashMap::with_capacity(ids.len());
    for ids in ids.chunks(IDS_PER_QUERY) {
        let mut query = sqlx::QueryBuilder::new(
            "SELECT 0 AS disc, 0 AS position, t.id, t.mb_recording_id, t.title, t.duration_ms,
                    c.artist_id, c.credited_name, c.join_phrase, ar.mb_artist_id AS artist_mbid
             FROM track t
             LEFT JOIN track_artist c ON c.track_id = t.id
         LEFT JOIN artist ar ON ar.id = c.artist_id
             WHERE t.id IN (",
        );
        let mut list = query.separated(", ");
        for id in ids {
            list.push_bind(*id);
        }
        query.push(") ORDER BY t.id, c.position");
        let rows: Vec<TrackRow> = query.build_query_as().fetch_all(db).await?;
        // One row per credit, in credit order.
        for row in rows {
            let track = tracks.entry(row.id).or_insert_with(|| Track {
                id: row.id,
                musicbrainz_id: row.mb_recording_id,
                title: row.title,
                duration_ms: row.duration_ms,
                artists: Vec::new(),
                renditions: Vec::new(),
            });
            if let Some(credit) = credit_from_parts(
                row.artist_id,
                row.credited_name,
                row.join_phrase,
                row.artist_mbid,
            ) {
                track.artists.push(credit);
            }
        }

        let mut query = sqlx::QueryBuilder::new(
            "SELECT id, track_id, provider, provider_ref, codec, lossless, bitrate_kbps,
                    sample_rate_hz, bit_depth, channels, duration_ms, size_bytes,
                loudness_lufs, true_peak_dbtp,
                EXISTS (SELECT 1 FROM rendition_levels
                        WHERE rendition_id = rendition.id AND data IS NOT NULL) AS levels
             FROM rendition
             WHERE track_id IN (",
        );
        let mut list = query.separated(", ");
        for id in ids {
            list.push_bind(*id);
        }
        query.push(")");
        let rows: Vec<RenditionRow> = query.build_query_as().fetch_all(db).await?;
        for (track_id, renditions) in group_renditions(rows) {
            if let Some(track) = tracks.get_mut(&track_id) {
                track.renditions = renditions.into_iter().map(|(r, _)| r).collect();
            }
        }
    }
    Ok(tracks)
}

/// For each of these tracks that is on an album, the ID and title of one:
/// the earliest released, which for a track on its original album and on
/// later compilations is the album people know it from.
pub async fn albums_of_tracks(
    db: &SqlitePool,
    track_ids: &[Uuid],
) -> sqlx::Result<HashMap<Uuid, (Uuid, String)>> {
    let mut albums = HashMap::with_capacity(track_ids.len());
    for ids in track_ids.chunks(IDS_PER_QUERY) {
        let mut query = sqlx::QueryBuilder::new(
            "SELECT at.track_id, a.id, a.title
             FROM album_track at
             JOIN album a ON a.id = at.album_id
             WHERE at.track_id IN (",
        );
        let mut list = query.separated(", ");
        for id in ids {
            list.push_bind(*id);
        }
        // Undated albums last; the ID settles what is left, so the choice
        // is the same every time.
        query.push(
            ") ORDER BY at.track_id, a.first_release_date IS NULL, a.first_release_date, a.id",
        );
        let rows: Vec<(Uuid, Uuid, String)> = query.build_query_as().fetch_all(db).await?;
        for (track_id, album_id, title) in rows {
            albums.entry(track_id).or_insert((album_id, title));
        }
    }
    Ok(albums)
}

pub struct RenditionInput<'a> {
    pub track_id: Uuid,
    pub provider: &'a str,
    pub provider_ref: &'a str,
    /// Where fetched audio came from, in its source's own terms.
    pub origin: Option<&'a str>,
    pub codec: &'a str,
    pub lossless: bool,
    pub bitrate_kbps: Option<u32>,
    pub sample_rate_hz: Option<u32>,
    pub bit_depth: Option<u32>,
    pub channels: Option<u32>,
    pub duration_ms: Option<i64>,
    pub size_bytes: Option<i64>,
    pub modified_at: Option<i64>,
}

/// Records the rendition, or replaces what is known about it if the provider
/// already supplied something under the same reference. Returns `true` when
/// it is new.
pub async fn upsert_rendition(
    conn: &mut SqliteConnection,
    rendition: &RenditionInput<'_>,
) -> sqlx::Result<bool> {
    let new = record_rendition(&mut *conn, rendition).await?;
    if let Some(stored) = new.err() {
        // The file may sound different now: work its levels out again.
        sqlx::query("DELETE FROM rendition_levels WHERE rendition_id = ?")
            .bind(stored)
            .execute(&mut *conn)
            .await?;
    }
    Ok(new.is_ok())
}

/// Records the rendition as [`upsert_rendition`] says. `Ok` with the new
/// rendition's ID, or `Err` with the ID of the one it replaced.
async fn record_rendition(
    conn: &mut SqliteConnection,
    rendition: &RenditionInput<'_>,
) -> sqlx::Result<Result<Uuid, Uuid>> {
    let id = Uuid::now_v7();
    let stored: Uuid = sqlx::query_scalar(
        "INSERT INTO rendition
             (id, track_id, provider, provider_ref, origin, codec, lossless, bitrate_kbps,
              sample_rate_hz, bit_depth, channels, duration_ms, size_bytes, modified_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT (provider, provider_ref) DO UPDATE SET
             track_id = excluded.track_id,
             origin = excluded.origin,
             codec = excluded.codec,
             lossless = excluded.lossless,
             bitrate_kbps = excluded.bitrate_kbps,
             sample_rate_hz = excluded.sample_rate_hz,
             bit_depth = excluded.bit_depth,
             channels = excluded.channels,
             duration_ms = excluded.duration_ms,
             size_bytes = excluded.size_bytes,
             modified_at = excluded.modified_at,
             -- The file may sound different now: measure it again.
             loudness_lufs = NULL,
             true_peak_dbtp = NULL,
             loudness_error = NULL
         RETURNING id",
    )
    .bind(id)
    .bind(rendition.track_id)
    .bind(rendition.provider)
    .bind(rendition.provider_ref)
    .bind(rendition.origin)
    .bind(rendition.codec)
    .bind(rendition.lossless)
    .bind(rendition.bitrate_kbps)
    .bind(rendition.sample_rate_hz)
    .bind(rendition.bit_depth)
    .bind(rendition.channels)
    .bind(rendition.duration_ms)
    .bind(rendition.size_bytes)
    .bind(rendition.modified_at)
    .fetch_one(conn)
    .await?;
    Ok(if stored == id { Ok(id) } else { Err(stored) })
}

/// Removes the rendition and returns the track it belonged to, if it existed.
pub async fn delete_rendition(
    conn: &mut SqliteConnection,
    provider: &str,
    provider_ref: &str,
) -> sqlx::Result<Option<Uuid>> {
    sqlx::query_scalar(
        "DELETE FROM rendition WHERE provider = ? AND provider_ref = ? RETURNING track_id",
    )
    .bind(provider)
    .bind(provider_ref)
    .fetch_optional(conn)
    .await
}

/// What makes a track worth keeping without audio of its own, as a
/// condition on `track` that holds when nothing does: a MusicBrainz ID, a
/// source it streams from (a link, YouTube Music), or someone's favorite,
/// playlist entry or play. Such a track stays whatever a scan finds; see
/// docs/persistence.md. A macro, so that the statements using it are still
/// fixed text.
macro_rules! unanchored {
    () => {
        "track.mb_recording_id IS NULL
         AND NOT EXISTS (SELECT 1 FROM rendition r WHERE r.track_id = track.id)
         AND NOT EXISTS (SELECT 1 FROM track_source s WHERE s.track_id = track.id)
         AND NOT EXISTS (SELECT 1 FROM favorite_track f WHERE f.track_id = track.id)
         AND NOT EXISTS (SELECT 1 FROM playlist_entry e WHERE e.track_id = track.id)
         AND NOT EXISTS (SELECT 1 FROM play p WHERE p.track_id = track.id)
         AND NOT EXISTS (SELECT 1 FROM share_link l WHERE l.track_id = track.id)
         AND NOT EXISTS (SELECT 1 FROM album_track at JOIN share_link l ON l.album_id = at.album_id
                         WHERE at.track_id = track.id)"
    };
}

/// Removes one track, and its places on albums, if nothing anchors it any
/// more. See [`prune_unanchored`].
pub async fn prune_track(conn: &mut SqliteConnection, track_id: Uuid) -> sqlx::Result<()> {
    sqlx::query(concat!(
        "DELETE FROM album_track WHERE track_id = ?1 AND EXISTS (
             SELECT 1 FROM track WHERE track.id = ?1 AND ",
        unanchored!(),
        ")"
    ))
    .bind(track_id)
    .execute(&mut *conn)
    .await?;
    sqlx::query(concat!(
        "DELETE FROM track WHERE track.id = ?1 AND ",
        unanchored!()
    ))
    .bind(track_id)
    .execute(&mut *conn)
    .await?;
    Ok(())
}

/// The size and modification time recorded for each of a provider's stored
/// files, keyed by provider reference.
pub async fn stored_files(
    db: &SqlitePool,
    provider: &str,
) -> sqlx::Result<HashMap<String, (Option<i64>, Option<i64>)>> {
    let rows: Vec<(String, Option<i64>, Option<i64>)> = sqlx::query_as(
        "SELECT provider_ref, size_bytes, modified_at FROM rendition WHERE provider = ?",
    )
    .bind(provider)
    .fetch_all(db)
    .await?;
    Ok(rows
        .into_iter()
        .map(|(provider_ref, size, modified)| (provider_ref, (size, modified)))
        .collect())
}

/// A rendition whose loudness or levels have not been measured, with what is
/// needed to find and decode its file.
#[derive(Debug, Clone, sqlx::FromRow)]
pub struct Unmeasured {
    pub id: Uuid,
    pub provider: String,
    pub provider_ref: String,
    pub channels: Option<u32>,
    pub sample_rate_hz: Option<u32>,
    size_bytes: Option<i64>,
    modified_at: Option<i64>,
}

/// Up to `limit` renditions not measured yet, in ID order, after `after`:
/// their loudness, or their levels by the current analysis. Renditions
/// measured before levels existed are among them until they have levels.
pub async fn unmeasured_renditions(
    db: &SqlitePool,
    after: Option<Uuid>,
    limit: u32,
) -> sqlx::Result<Vec<Unmeasured>> {
    // Always after something, so that SQLite starts reading there rather
    // than reading every rendition before it again for each batch. Every ID
    // comes after an empty blob.
    let after = after.map(|id| id.as_bytes().to_vec()).unwrap_or_default();
    sqlx::query_as(
        "SELECT r.id, r.provider, r.provider_ref, r.channels, r.sample_rate_hz,
                r.size_bytes, r.modified_at
         FROM rendition r
         WHERE r.id > ?1
           AND ((r.loudness_lufs IS NULL AND r.loudness_error IS NULL)
                OR NOT EXISTS (SELECT 1 FROM rendition_levels l
                               WHERE l.rendition_id = r.id AND l.version >= ?3))
         ORDER BY r.id
         LIMIT ?2",
    )
    .bind(after)
    .bind(limit)
    .bind(modulo_core::levels::ANALYSIS_VERSION)
    .fetch_all(db)
    .await
}

/// Records how loud a rendition is, or why it could not be measured.
///
/// Nothing is recorded if the rendition changed while it was being measured:
/// its file was replaced, or it was measured already. Returns whether
/// anything was.
pub async fn record_loudness(
    db: &SqlitePool,
    rendition: &Unmeasured,
    outcome: Result<modulo_core::loudness::Loudness, &str>,
) -> sqlx::Result<bool> {
    let (lufs, peak, error) = match outcome {
        Ok(loudness) => (
            Some(loudness.integrated_lufs),
            Some(loudness.true_peak_dbtp),
            None,
        ),
        Err(reason) => (None, None, Some(reason)),
    };
    let result = sqlx::query(
        "UPDATE rendition SET loudness_lufs = ?, true_peak_dbtp = ?, loudness_error = ?
         WHERE id = ? AND size_bytes IS ? AND modified_at IS ?
           AND loudness_lufs IS NULL AND loudness_error IS NULL",
    )
    .bind(lufs)
    .bind(peak)
    .bind(error)
    .bind(rendition.id)
    .bind(rendition.size_bytes)
    .bind(rendition.modified_at)
    .execute(db)
    .await?;
    Ok(result.rows_affected() > 0)
}

/// The rendition recorded for `provider_ref` of `provider`, with what is
/// needed to record what is measured of it.
pub async fn unmeasured_by_reference(
    db: &SqlitePool,
    provider: &str,
    provider_ref: &str,
) -> sqlx::Result<Option<Unmeasured>> {
    sqlx::query_as(
        "SELECT id, provider, provider_ref, channels, sample_rate_hz, size_bytes, modified_at
         FROM rendition
         WHERE provider = ? AND provider_ref = ?",
    )
    .bind(provider)
    .bind(provider_ref)
    .fetch_optional(db)
    .await
}

/// The rendition `id`, with what is needed to measure it and record what is
/// measured.
pub async fn unmeasured_by_id(db: &SqlitePool, id: Uuid) -> sqlx::Result<Option<Unmeasured>> {
    sqlx::query_as(
        "SELECT id, provider, provider_ref, channels, sample_rate_hz, size_bytes, modified_at
         FROM rendition
         WHERE id = ?",
    )
    .bind(id)
    .fetch_optional(db)
    .await
}

/// Records a rendition's levels, or why they could not be worked out.
///
/// As with [`record_loudness`], nothing is recorded if the file changed while
/// it was being measured, and levels by an older analysis are replaced but
/// never the other way round. Returns whether anything was recorded.
pub async fn record_levels(
    db: &SqlitePool,
    rendition: &Unmeasured,
    outcome: Result<&modulo_core::levels::Levels, &str>,
) -> sqlx::Result<bool> {
    let (frame_ms, bands, error, data) = match outcome {
        Ok(levels) => (
            Some(i64::from(levels.frame_ms)),
            Some(i64::from(levels.bands)),
            None,
            Some(levels.values.as_slice()),
        ),
        Err(reason) => (None, None, Some(reason), None),
    };
    let result = sqlx::query(
        "INSERT INTO rendition_levels
             (rendition_id, version, frame_ms, bands, error, measured_at, data)
         SELECT id, ?2, ?3, ?4, ?5, ?6, ?7 FROM rendition
         WHERE id = ?1 AND size_bytes IS ?8 AND modified_at IS ?9
         ON CONFLICT (rendition_id) DO UPDATE SET
             version = excluded.version,
             frame_ms = excluded.frame_ms,
             bands = excluded.bands,
             error = excluded.error,
             measured_at = excluded.measured_at,
             data = excluded.data
         WHERE rendition_levels.version < excluded.version",
    )
    .bind(rendition.id)
    .bind(modulo_core::levels::ANALYSIS_VERSION)
    .bind(frame_ms)
    .bind(bands)
    .bind(error)
    .bind(unix_ms())
    .bind(data)
    .bind(rendition.size_bytes)
    .bind(rendition.modified_at)
    .execute(db)
    .await?;
    Ok(result.rows_affected() > 0)
}

/// A rendition's levels, as worked out, by which analysis, and when.
#[derive(Debug, Clone)]
pub struct StoredLevels {
    pub levels: modulo_core::levels::Levels,
    /// The analysis that made them: see
    /// [`modulo_core::levels::ANALYSIS_VERSION`]. Those of an older one are
    /// kept, and sent, until the rendition is measured again.
    pub version: u32,
    /// Unix milliseconds.
    pub measured_at: i64,
}

/// The rendition's levels, if they have been worked out.
pub async fn rendition_levels(
    db: &SqlitePool,
    rendition_id: Uuid,
) -> sqlx::Result<Option<StoredLevels>> {
    let row: Option<(u32, i64, i64, i64, Vec<u8>)> = sqlx::query_as(
        "SELECT version, frame_ms, bands, measured_at, data FROM rendition_levels
         WHERE rendition_id = ? AND data IS NOT NULL",
    )
    .bind(rendition_id)
    .fetch_optional(db)
    .await?;
    Ok(
        row.and_then(|(version, frame_ms, bands, measured_at, values)| {
            Some(StoredLevels {
                levels: modulo_core::levels::Levels {
                    frame_ms: u16::try_from(frame_ms).ok()?,
                    bands: u8::try_from(bands).ok()?,
                    values,
                },
                version,
                measured_at,
            })
        }),
    )
}

/// Whether working out the rendition's levels failed.
pub async fn rendition_levels_failed(db: &SqlitePool, rendition_id: Uuid) -> sqlx::Result<bool> {
    sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM rendition_levels
                        WHERE rendition_id = ? AND error IS NOT NULL)",
    )
    .bind(rendition_id)
    .fetch_one(db)
    .await
}

/// Where a rendition's audio came from, in its source's terms, such as
/// `youtube:<video ID>` for a stream the server kept.
pub async fn rendition_origin(db: &SqlitePool, rendition_id: Uuid) -> sqlx::Result<Option<String>> {
    Ok(
        sqlx::query_scalar::<_, Option<String>>("SELECT origin FROM rendition WHERE id = ?")
            .bind(rendition_id)
            .fetch_optional(db)
            .await?
            .flatten(),
    )
}

/// How many renditions have levels by the current analysis, are waiting
/// for them, and cannot have them until their file changes. Those with
/// levels by an older analysis are waiting: they are measured again.
pub async fn levels_counts(db: &SqlitePool) -> sqlx::Result<(u32, u32, u32)> {
    sqlx::query_as(
        // Measured is a row without an error. Counting `l.data` says the
        // same and reads every blob to say it, some forty times slower,
        // which the Administration page asks for every few seconds.
        "SELECT COUNT(l.rendition_id) - COUNT(l.error),
                COUNT(*) - COUNT(l.rendition_id),
                COUNT(l.error)
         FROM rendition r
         LEFT JOIN rendition_levels l ON l.rendition_id = r.id AND l.version >= ?",
    )
    .bind(modulo_core::levels::ANALYSIS_VERSION)
    .fetch_one(db)
    .await
}

/// How many renditions are measured, waiting to be, and unmeasurable.
pub async fn loudness_counts(db: &SqlitePool) -> sqlx::Result<(u32, u32, u32)> {
    sqlx::query_as(
        "SELECT COUNT(loudness_lufs),
                COUNT(*) - COUNT(loudness_lufs) - COUNT(loudness_error),
                COUNT(loudness_error)
         FROM rendition",
    )
    .fetch_one(db)
    .await
}

/// Where a rendition's audio comes from. Kept out of [`Rendition`] because
/// provider references, such as server file paths, are not for clients.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Source {
    pub provider: String,
    pub provider_ref: String,
}

/// The track's best rendition and where its audio is, if it has any.
pub async fn best_rendition(
    db: &SqlitePool,
    track_id: Uuid,
) -> sqlx::Result<Option<(Rendition, Source)>> {
    let renditions = renditions_of_track(db, track_id).await?;
    Ok(renditions.into_iter().next())
}

/// One of the track's renditions and where its audio is, if the track has
/// one with that ID.
pub async fn rendition_of_track(
    db: &SqlitePool,
    track_id: Uuid,
    rendition_id: Uuid,
) -> sqlx::Result<Option<(Rendition, Source)>> {
    let renditions = renditions_of_track(db, track_id).await?;
    Ok(renditions
        .into_iter()
        .find(|(rendition, _)| rendition.id == rendition_id))
}

/// The catalog track of a MusicBrainz recording, if there is one.
/// Remembers where the audio of a song added from a link is.
pub async fn set_track_source(
    conn: &mut SqliteConnection,
    track_id: Uuid,
    source: &str,
) -> sqlx::Result<()> {
    sqlx::query(
        "INSERT INTO track_source (track_id, source) VALUES (?, ?)
         ON CONFLICT (track_id) DO UPDATE SET source = excluded.source",
    )
    .bind(track_id)
    .bind(source)
    .execute(conn)
    .await?;
    Ok(())
}

/// Where a song added from a link has its audio, if it was.
pub async fn track_source(db: &SqlitePool, track_id: Uuid) -> sqlx::Result<Option<String>> {
    sqlx::query_scalar("SELECT source FROM track_source WHERE track_id = ?")
        .bind(track_id)
        .fetch_optional(db)
        .await
}

/// Fills in what a link says of an album that its songs could not: its
/// kind and year, where nothing else has, and its cover's address.
pub async fn set_album_details(
    conn: &mut SqliteConnection,
    album_id: Uuid,
    kind: &str,
    year: Option<&str>,
    cover: Option<&str>,
) -> sqlx::Result<()> {
    sqlx::query(
        "UPDATE album SET kind = COALESCE(kind, ?),
                          first_release_date = COALESCE(first_release_date, ?)
         WHERE id = ?",
    )
    .bind(kind)
    .bind(year)
    .bind(album_id)
    .execute(&mut *conn)
    .await?;
    if let Some(cover) = cover {
        sqlx::query(
            "INSERT INTO album_cover_source (album_id, url) VALUES (?, ?)
             ON CONFLICT (album_id) DO UPDATE SET url = excluded.url",
        )
        .bind(album_id)
        .bind(cover)
        .execute(&mut *conn)
        .await?;
    }
    Ok(())
}

/// The address of an album's cover on the site it came from, if any.
pub async fn album_cover_source(db: &SqlitePool, album_id: Uuid) -> sqlx::Result<Option<String>> {
    sqlx::query_scalar("SELECT url FROM album_cover_source WHERE album_id = ?")
        .bind(album_id)
        .fetch_optional(db)
        .await
}

/// Remembers the album a song added on its own comes from.
pub async fn set_lone_album(
    conn: &mut SqliteConnection,
    track_id: Uuid,
    release_group: Uuid,
    title: &str,
) -> sqlx::Result<()> {
    sqlx::query(
        "INSERT INTO track_release_group (track_id, mb_release_group_id, title)
         VALUES (?, ?, ?)
         ON CONFLICT (track_id) DO UPDATE SET
             mb_release_group_id = excluded.mb_release_group_id,
             title = excluded.title",
    )
    .bind(track_id)
    .bind(release_group)
    .bind(title)
    .execute(conn)
    .await?;
    Ok(())
}

/// The albums songs on no catalog album come from, as MusicBrainz release
/// groups and their titles, for those of `ids` that have one.
pub async fn lone_albums(
    db: &SqlitePool,
    ids: &[Uuid],
) -> sqlx::Result<HashMap<Uuid, (Uuid, String)>> {
    let mut albums = HashMap::new();
    for ids in ids.chunks(IDS_PER_QUERY) {
        let mut query = sqlx::QueryBuilder::new(
            "SELECT track_id, mb_release_group_id, title FROM track_release_group
             WHERE track_id IN (",
        );
        let mut list = query.separated(", ");
        for id in ids {
            list.push_bind(*id);
        }
        query.push(")");
        let rows: Vec<(Uuid, Uuid, String)> = query.build_query_as().fetch_all(db).await?;
        for (track, release_group, title) in rows {
            albums.insert(track, (release_group, title));
        }
    }
    Ok(albums)
}

/// Songs of MusicBrainz on no catalog album and without a remembered album
/// of their own, as their catalog and MusicBrainz IDs.
pub async fn lone_tracks(db: &SqlitePool) -> sqlx::Result<Vec<(Uuid, Uuid)>> {
    sqlx::query_as(
        "SELECT t.id, t.mb_recording_id FROM track t
         WHERE t.mb_recording_id IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM album_track at WHERE at.track_id = t.id)
           AND NOT EXISTS (SELECT 1 FROM track_release_group trg WHERE trg.track_id = t.id)",
    )
    .fetch_all(db)
    .await
}

pub async fn track_id_by_recording(db: &SqlitePool, recording: Uuid) -> sqlx::Result<Option<Uuid>> {
    sqlx::query_scalar("SELECT id FROM track WHERE mb_recording_id = ?")
        .bind(recording)
        .fetch_optional(db)
        .await
}

/// The catalog's tracks for `recordings`, by recording. Those it does not
/// have are left out.
pub async fn tracks_by_recording(
    db: &SqlitePool,
    recordings: &[Uuid],
) -> sqlx::Result<HashMap<Uuid, Uuid>> {
    if recordings.is_empty() {
        return Ok(HashMap::new());
    }
    let mut query =
        sqlx::QueryBuilder::new("SELECT mb_recording_id, id FROM track WHERE mb_recording_id IN (");
    let mut ids = query.separated(", ");
    for id in recordings {
        ids.push_bind(*id);
    }
    query.push(")");
    let rows: Vec<(Uuid, Uuid)> = query.build_query_as().fetch_all(db).await?;
    Ok(rows.into_iter().collect())
}

/// Remembers the page an album came from, to refresh it from.
pub async fn set_album_page(
    conn: &mut SqliteConnection,
    album_id: Uuid,
    url: &str,
) -> sqlx::Result<()> {
    sqlx::query(
        "INSERT INTO album_page (album_id, url) VALUES (?, ?)
         ON CONFLICT (album_id) DO UPDATE SET url = excluded.url",
    )
    .bind(album_id)
    .bind(url)
    .execute(conn)
    .await?;
    Ok(())
}

/// The page an album came from, if it came from one.
pub async fn album_page(db: &SqlitePool, album_id: Uuid) -> sqlx::Result<Option<String>> {
    sqlx::query_scalar("SELECT url FROM album_page WHERE album_id = ?")
        .bind(album_id)
        .fetch_optional(db)
        .await
}

/// The album's songs that came from links, in order, each with its title,
/// its first artist as credited, and its source.
pub async fn album_link_songs(
    db: &SqlitePool,
    album_id: Uuid,
) -> sqlx::Result<Vec<(String, String, String)>> {
    sqlx::query_as(
        "SELECT t.title, coalesce(ta.credited_name, ''), ts.source
         FROM album_track at
         JOIN track t ON t.id = at.track_id
         JOIN track_source ts ON ts.track_id = t.id
         LEFT JOIN track_artist ta ON ta.track_id = t.id AND ta.position = 0
         WHERE at.album_id = ?
         ORDER BY at.disc, at.position",
    )
    .bind(album_id)
    .fetch_all(db)
    .await
}

/// The music folder's files of the album's tracks.
pub async fn album_files(
    db: &SqlitePool,
    album_id: Uuid,
    provider: &str,
) -> sqlx::Result<Vec<String>> {
    sqlx::query_scalar(
        "SELECT r.provider_ref FROM rendition r
         JOIN album_track at ON at.track_id = r.track_id
         WHERE at.album_id = ? AND r.provider = ?
         ORDER BY at.disc, at.position",
    )
    .bind(album_id)
    .bind(provider)
    .fetch_all(db)
    .await
}

/// The catalog track that came from `source` (a link's page, or a YouTube
/// video's ID), if any.
pub async fn track_by_source(
    conn: &mut SqliteConnection,
    source: &str,
) -> sqlx::Result<Option<Uuid>> {
    sqlx::query_scalar("SELECT track_id FROM track_source WHERE source = ? LIMIT 1")
        .bind(source)
        .fetch_optional(conn)
        .await
}

/// The catalog's tracks for `sources`, by source, each with the album it is
/// on that has the most tracks: a song added on its own and then with its
/// album is on both. Sources the catalog has no track from are left out.
pub async fn tracks_by_source(
    db: &SqlitePool,
    sources: &[String],
) -> sqlx::Result<HashMap<String, (Uuid, Option<Uuid>)>> {
    if sources.is_empty() {
        return Ok(HashMap::new());
    }
    let mut query = sqlx::QueryBuilder::new(
        "SELECT s.source, s.track_id,
                (SELECT at.album_id FROM album_track at
                 WHERE at.track_id = s.track_id
                 ORDER BY (SELECT count(*) FROM album_track o WHERE o.album_id = at.album_id) DESC
                 LIMIT 1)
         FROM track_source s WHERE s.source IN (",
    );
    let mut ids = query.separated(", ");
    for source in sources {
        ids.push_bind(source.as_str());
    }
    query.push(")");
    let rows: Vec<(String, Uuid, Option<Uuid>)> = query.build_query_as().fetch_all(db).await?;
    Ok(rows
        .into_iter()
        .map(|(source, track, album)| (source, (track, album)))
        .collect())
}

/// Whether anyone has the track among their favorites, or on an album in
/// their library, or shares it or its album by a link.
pub async fn wanted_by_anyone(db: &SqlitePool, track: Uuid) -> sqlx::Result<bool> {
    sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM favorite_track WHERE track_id = ?1)
             OR EXISTS (SELECT 1 FROM album_track t
                        JOIN library_album l ON l.album_id = t.album_id
                        WHERE t.track_id = ?1)
             OR EXISTS (SELECT 1 FROM share_link WHERE track_id = ?1)
             OR EXISTS (SELECT 1 FROM album_track t
                        JOIN share_link l ON l.album_id = t.album_id
                        WHERE t.track_id = ?1)",
    )
    .bind(track)
    .fetch_one(db)
    .await
}

/// Whether someone keeps a track: it is on an album in a library, a
/// favorite, in a playlist or collection, or shared by a link. Its
/// audio is then theirs, not a cache (see docs/persistence.md).
pub async fn is_saved(db: &SqlitePool, track: Uuid) -> sqlx::Result<bool> {
    sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM favorite_track WHERE track_id = ?1)
             OR EXISTS (SELECT 1 FROM playlist_entry WHERE track_id = ?1)
             OR EXISTS (SELECT 1 FROM album_track t
                        JOIN library_album l ON l.album_id = t.album_id
                        WHERE t.track_id = ?1)
             OR EXISTS (SELECT 1 FROM album_track t
                        JOIN collection_item c ON c.album_id = t.album_id
                        WHERE t.track_id = ?1)
             OR EXISTS (SELECT 1 FROM share_link WHERE track_id = ?1)
             OR EXISTS (SELECT 1 FROM album_track t
                        JOIN share_link l ON l.album_id = t.album_id
                        WHERE t.track_id = ?1)",
    )
    .bind(track)
    .fetch_one(db)
    .await
}

pub async fn album_exists(db: impl SqliteExecutor<'_>, id: Uuid) -> sqlx::Result<bool> {
    sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM album WHERE id = ?)")
        .bind(id)
        .fetch_one(db)
        .await
}

pub async fn track_exists(db: &SqlitePool, id: Uuid) -> sqlx::Result<bool> {
    sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM track WHERE id = ?)")
        .bind(id)
        .fetch_one(db)
        .await
}

#[derive(sqlx::FromRow)]
struct RenditionRow {
    id: Uuid,
    track_id: Uuid,
    provider: String,
    provider_ref: String,
    codec: String,
    lossless: bool,
    bitrate_kbps: Option<u32>,
    sample_rate_hz: Option<u32>,
    bit_depth: Option<u32>,
    channels: Option<u32>,
    duration_ms: Option<i64>,
    size_bytes: Option<i64>,
    loudness_lufs: Option<f64>,
    true_peak_dbtp: Option<f64>,
    levels: bool,
}

/// Groups renditions by track, each group best first. Renditions of equal
/// quality stay in the order they were added, oldest first.
fn group_renditions(mut rows: Vec<RenditionRow>) -> HashMap<Uuid, Vec<(Rendition, Source)>> {
    rows.sort_by_key(|row| row.id);
    let mut by_track: HashMap<Uuid, Vec<(Rendition, Source)>> = HashMap::new();
    for row in rows {
        let source = Source {
            provider: row.provider.clone(),
            provider_ref: row.provider_ref,
        };
        let rendition = Rendition {
            id: row.id,
            provider: row.provider,
            codec: row.codec,
            lossless: row.lossless,
            bitrate_kbps: row.bitrate_kbps,
            sample_rate_hz: row.sample_rate_hz,
            bit_depth: row.bit_depth,
            channels: row.channels,
            duration_ms: row.duration_ms,
            size_bytes: row.size_bytes,
            loudness_lufs: row.loudness_lufs,
            true_peak_dbtp: row.true_peak_dbtp,
            levels: row.levels,
        };
        by_track
            .entry(row.track_id)
            .or_default()
            .push((rendition, source));
    }
    for renditions in by_track.values_mut() {
        renditions.sort_by_key(|(rendition, _)| rendition.quality_order());
    }
    by_track
}

async fn renditions_of_track(
    db: &SqlitePool,
    track_id: Uuid,
) -> sqlx::Result<Vec<(Rendition, Source)>> {
    let rows: Vec<RenditionRow> = sqlx::query_as(
        "SELECT id, track_id, provider, provider_ref, codec, lossless, bitrate_kbps,
                sample_rate_hz, bit_depth, channels, duration_ms, size_bytes,
                loudness_lufs, true_peak_dbtp,
                EXISTS (SELECT 1 FROM rendition_levels
                        WHERE rendition_id = rendition.id AND data IS NOT NULL) AS levels
         FROM rendition
         WHERE track_id = ?",
    )
    .bind(track_id)
    .fetch_all(db)
    .await?;
    Ok(group_renditions(rows).remove(&track_id).unwrap_or_default())
}

/// What [`prune_unanchored`] removed.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Pruned {
    pub tracks: u64,
    pub albums: u64,
    pub artists: u64,
}

/// Removes catalog entries that existed only because of a music-folder file
/// that is now gone: tracks nothing anchors any more (see `unanchored!`),
/// then albums and artists left empty the same way.
///
/// Entries with a MusicBrainz ID are kept: they are real catalog items for
/// which audio can be found again. So are songs that stream from a link or
/// YouTube Music, whose audio is fetched when they play, and songs someone
/// made a favorite, put in a playlist or played.
pub async fn prune_unanchored(conn: &mut SqliteConnection) -> sqlx::Result<Pruned> {
    sqlx::query(concat!(
        "DELETE FROM album_track WHERE track_id IN (SELECT id FROM track WHERE ",
        unanchored!(),
        ")"
    ))
    .execute(&mut *conn)
    .await?;
    let tracks = sqlx::query(concat!("DELETE FROM track WHERE ", unanchored!()))
        .execute(&mut *conn)
        .await?
        .rows_affected();

    let albums = sqlx::query(
        "DELETE FROM album
         WHERE mb_release_group_id IS NULL
           AND NOT EXISTS (SELECT 1 FROM album_track at WHERE at.album_id = album.id)",
    )
    .execute(&mut *conn)
    .await?
    .rows_affected();

    let artists = sqlx::query(
        "DELETE FROM artist
         WHERE mb_artist_id IS NULL
           AND NOT EXISTS (SELECT 1 FROM album_artist c WHERE c.artist_id = artist.id)
           AND NOT EXISTS (SELECT 1 FROM track_artist c WHERE c.artist_id = artist.id)",
    )
    .execute(&mut *conn)
    .await?
    .rows_affected();

    Ok(Pruned {
        tracks,
        albums,
        artists,
    })
}

/// Removes the track's renditions that were fetched (not files in the music
/// folder), other than the one with `keep` as its reference, and returns
/// what they were, so their files can be deleted too.
pub async fn remove_other_fetched(
    db: &SqlitePool,
    track_id: Uuid,
    (keep_provider, keep_ref): (&str, &str),
    saved_too: bool,
) -> sqlx::Result<Vec<Source>> {
    // A file of the music folder with an origin is one the server saved
    // there; one without is the owner's own, and never goes.
    let removed: Vec<(String, String)> = sqlx::query_as(
        "DELETE FROM rendition
         WHERE track_id = ?
           AND (provider <> 'local' OR (? AND origin IS NOT NULL))
           AND NOT (provider = ? AND provider_ref = ?)
         RETURNING provider, provider_ref",
    )
    .bind(track_id)
    .bind(saved_too)
    .bind(keep_provider)
    .bind(keep_ref)
    .fetch_all(db)
    .await?;
    Ok(removed
        .into_iter()
        .map(|(provider, provider_ref)| Source {
            provider,
            provider_ref,
        })
        .collect())
}

/// The references of every fetched rendition, which are paths in the
/// server's own audio folder.
pub async fn fetched_references(db: &SqlitePool) -> sqlx::Result<HashSet<String>> {
    let references: Vec<String> =
        sqlx::query_scalar("SELECT provider_ref FROM rendition WHERE provider <> 'local'")
            .fetch_all(db)
            .await?;
    Ok(references.into_iter().collect())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db;

    #[tokio::test]
    async fn upserting_an_artist_again_updates_it_in_place() {
        let pool = db::open_in_memory().await.unwrap();
        let mut conn = pool.acquire().await.unwrap();
        let musicbrainz_id = Uuid::from_u128(1);
        let input = |name| ArtistInput {
            musicbrainz_id,
            name,
            sort_name: name,
            disambiguation: None,
        };

        let first = upsert_artist(&mut conn, &input("Old Name")).await.unwrap();
        let second = upsert_artist(&mut conn, &input("New Name")).await.unwrap();
        drop(conn);

        assert_eq!(first, second);
        let page = Page {
            limit: 10,
            offset: 0,
        };
        let artists = list_artists(&pool, page).await.unwrap();
        assert_eq!(artists.len(), 1);
        assert_eq!(artists[0].name, "New Name");
    }

    #[tokio::test]
    async fn a_missing_duration_does_not_erase_a_known_one() {
        let pool = db::open_in_memory().await.unwrap();
        let mut conn = pool.acquire().await.unwrap();
        let input = |duration_ms| TrackInput {
            musicbrainz_id: Uuid::from_u128(1),
            title: "Song",
            duration_ms,
        };

        let id = upsert_track(&mut conn, &input(Some(1_000))).await.unwrap();
        upsert_track(&mut conn, &input(None)).await.unwrap();
        drop(conn);
        assert_eq!(
            get_track(&pool, id).await.unwrap().unwrap().duration_ms,
            Some(1_000)
        );

        let mut conn = pool.acquire().await.unwrap();
        upsert_track(&mut conn, &input(Some(2_000))).await.unwrap();
        drop(conn);
        assert_eq!(
            get_track(&pool, id).await.unwrap().unwrap().duration_ms,
            Some(2_000)
        );
    }

    #[tokio::test]
    async fn the_same_track_can_appear_twice_on_an_album() {
        let pool = db::open_in_memory().await.unwrap();
        let mut conn = pool.acquire().await.unwrap();
        let album_id = upsert_album(
            &mut conn,
            &AlbumInput {
                musicbrainz_release_group_id: Uuid::from_u128(1),
                musicbrainz_release_id: Uuid::from_u128(2),
                title: "Album",
                kind: None,
                first_release_date: None,
            },
        )
        .await
        .unwrap();
        let track = TrackInput {
            musicbrainz_id: Uuid::from_u128(3),
            title: "Intro",
            duration_ms: None,
        };
        let track_id = upsert_track(&mut conn, &track).await.unwrap();
        let entries = [(1, 1), (2, 1)].map(|(disc, position)| AlbumTrackInput {
            disc,
            position,
            track_id,
        });
        replace_album_tracks(&mut conn, album_id, &entries)
            .await
            .unwrap();
        drop(conn);

        let album = get_album(&pool, album_id).await.unwrap().unwrap();

        assert_eq!(album.album.artists, []);
        let places: Vec<(u32, u32, Uuid)> = album
            .tracks
            .iter()
            .map(|entry| (entry.disc, entry.position, entry.track.id))
            .collect();
        assert_eq!(places, [(1, 1, track_id), (2, 1, track_id)]);
    }
}
