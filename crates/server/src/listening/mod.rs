//! What a person has listened to, worked out for them alone: how often a
//! song, an album or an artist, what the last weeks held, and a look back
//! at a year.
//!
//! Everything here reads the plays made on this server (`play`, with
//! `skip` for songs left early) and the plays brought in from another
//! service (`imported_play`) together, and this module is the one place
//! that says how:
//!
//! - **A counted play** is a row of `play`, which the app sends only once a
//!   song counts, or an imported play that counts by [`imported_counts`].
//! - **An imported play is a play of a catalog track** when its song has
//!   that track, or the track's MusicBrainz recording.
//! - **One song** is a catalog track where there is one, else a
//!   MusicBrainz recording, else the song as an import names it.
//! - **Time listened** is everything heard, counted or not, skips
//!   included. An imported play that does not say how long is estimated
//!   (see [`read`]), and whatever such an estimate went into says so.
//! - **The listener's own day and hour** are a play's time shifted by the
//!   offset from UTC it was made with, and for a play with none, by the
//!   one the request gives.
//!
//! Nothing here is read by anything else: what is popular on the server,
//! what is recommended and what is kept go by `play` alone, as before.

pub mod facts;
pub mod window;
pub mod year;

use std::collections::HashMap;
use std::time::{SystemTime, UNIX_EPOCH};

use serde::Serialize;
use sqlx::SqlitePool;
use uuid::Uuid;

use crate::collections::{self, ListedTrack};

/// Whether an imported play counts, in SQL, of an `imported_play p` on an
/// `imported_song s`, given the expression for its catalog track's length
/// (or `NULL`). One that does not say how long it was heard counts; one
/// that does, if that was half the song or four minutes, whichever is
/// less, as the app counts its own (`PlaybackController.enoughToCount`);
/// and where the song's length is not known, if it was thirty seconds.
macro_rules! imported_counts {
    ($length:literal) => {
        concat!(
            "(p.listened_ms IS NULL OR p.listened_ms >= CASE
                 WHEN COALESCE(s.duration_ms, ",
            $length,
            ") IS NULL THEN 30000
                 ELSE MIN(240000, COALESCE(s.duration_ms, ",
            $length,
            ") / 2) END)"
        )
    };
}
pub(crate) use imported_counts;

/// The most an imported play that does not say is taken to have lasted,
/// where the song's length is not known either.
const LONGEST_GUESS_MS: i64 = 240_000;

/// How far past a stretch of time imported plays are read, to find the
/// play after one that does not say how long it lasted.
const LOOK_AHEAD_MS: i64 = 12 * HOUR_MS;

pub(crate) const MINUTE_MS: i64 = 60_000;
pub(crate) const HOUR_MS: i64 = 60 * MINUTE_MS;
pub(crate) const DAY_MS: i64 = 24 * HOUR_MS;

/// The furthest a clock is set from UTC, with room to spare: how far either
/// side of a stretch of the listener's days plays must be read to have
/// them all.
pub(crate) const WIDEST_OFFSET_MS: i64 = 18 * HOUR_MS;

/// A song, with how often it was played.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Heard {
    pub plays: i64,
    pub title: String,
    pub artist: String,
    /// The catalog's track for it, where it has one.
    pub track: Option<ListedTrack>,
    /// Its MusicBrainz recording, where that is known.
    pub recording: Option<Uuid>,
}

/// An artist, with how often their songs were played.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct HeardArtist {
    pub plays: i64,
    pub name: String,
    pub artist_id: Option<Uuid>,
    pub musicbrainz_id: Option<Uuid>,
}

/// An album, with how often its songs were played. Its cover is found by
/// `album_id` or `release_group`; with neither it has none.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct HeardAlbum {
    pub plays: i64,
    pub title: String,
    pub artist: String,
    pub album_id: Option<Uuid>,
    pub release_group: Option<Uuid>,
}

/// One song among what was read.
#[derive(Debug, Clone)]
pub(crate) struct Song {
    pub title: String,
    /// Everyone credited, as written out.
    pub by: String,
    pub track: Option<Uuid>,
    pub recording: Option<Uuid>,
    /// Its first credited artist, among [`Reading::artists`].
    pub artist: usize,
    pub duration_ms: Option<i64>,
}

#[derive(Debug, Clone)]
pub(crate) struct ArtistOf {
    pub name: String,
    pub artist_id: Option<Uuid>,
    pub musicbrainz_id: Option<Uuid>,
}

#[derive(Debug, Clone)]
pub(crate) struct AlbumOf {
    pub title: String,
    pub artist: String,
    pub album_id: Option<Uuid>,
    pub release_group: Option<Uuid>,
}

/// One stretch of listening to one song: a play, a song left early, or a
/// play made elsewhere.
#[derive(Debug, Clone)]
pub(crate) struct Listen {
    /// When it began, Unix milliseconds.
    pub at: i64,
    /// The same on the listener's own clock: `at` shifted by the offset.
    pub local: i64,
    pub listened_ms: i64,
    /// Whether `listened_ms` is a guess.
    pub estimated: bool,
    pub counts: bool,
    /// A song left before it counted, here.
    pub skipped: bool,
    /// Among [`Reading::songs`].
    pub song: usize,
    /// Among [`Reading::albums`].
    pub album: Option<usize>,
    /// phone, computer, tablet, web or other.
    pub platform: Option<&'static str>,
    pub source: Option<String>,
    pub party: bool,
}

impl Listen {
    /// The listener's day it began on, as days since 1970.
    pub fn day(&self) -> i64 {
        self.local.div_euclid(DAY_MS)
    }
}

/// Everything listened to in a stretch of time, oldest first, with the
/// songs, artists and albums it was of, each once.
#[derive(Debug, Default)]
pub(crate) struct Reading {
    pub listens: Vec<Listen>,
    pub songs: Vec<Song>,
    pub artists: Vec<ArtistOf>,
    pub albums: Vec<AlbumOf>,
    listed: HashMap<Uuid, ListedTrack>,
}

impl Reading {
    /// The artist a listen is counted toward: the first credited on its
    /// song, where anyone is named.
    pub fn artist_of(&self, listen: &Listen) -> Option<usize> {
        let artist = self.songs[listen.song].artist;
        (!self.artists[artist].name.trim().is_empty()).then_some(artist)
    }

    pub fn heard(&self, song: usize, plays: i64) -> Heard {
        let of = &self.songs[song];
        Heard {
            plays,
            title: of.title.clone(),
            artist: of.by.clone(),
            track: of.track.and_then(|track| self.listed.get(&track).cloned()),
            recording: of.recording,
        }
    }

    pub fn heard_artist(&self, artist: usize, plays: i64) -> HeardArtist {
        let of = &self.artists[artist];
        HeardArtist {
            plays,
            name: of.name.clone(),
            artist_id: of.artist_id,
            musicbrainz_id: of.musicbrainz_id,
        }
    }

    pub fn heard_album(&self, album: usize, plays: i64) -> HeardAlbum {
        let of = &self.albums[album];
        HeardAlbum {
            plays,
            title: of.title.clone(),
            artist: of.artist.clone(),
            album_id: of.album_id,
            release_group: of.release_group,
        }
    }
}

/// What tells one song, artist or album from another.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
enum Key {
    Catalog(Uuid),
    MusicBrainz(Uuid),
    Named(String),
}

type PlayRow = (
    Uuid,
    i64,
    i64,
    Option<i64>,
    Option<String>,
    Option<Uuid>,
    Option<String>,
    Option<String>,
);
type SkipRow = (Uuid, i64, i64, Option<i64>);
type ImportedRow = (
    Uuid,
    i64,
    Option<i64>,
    Option<i64>,
    Option<String>,
    Uuid,
    Option<String>,
    Option<String>,
    Option<String>,
    Option<Uuid>,
    Option<Uuid>,
    Option<Uuid>,
    Option<i64>,
    bool,
    Option<Uuid>,
);

/// A play made elsewhere, as read.
struct Imported {
    import: Uuid,
    at: i64,
    listened_ms: Option<i64>,
    offset: Option<i64>,
    platform: Option<String>,
    song: Uuid,
    title: Option<String>,
    artist: Option<String>,
    album: Option<String>,
    recording: Option<Uuid>,
    artist_mbid: Option<Uuid>,
    track: Option<Uuid>,
    length: Option<i64>,
    counts: bool,
    /// The album MusicBrainz has the song on, where it was found.
    release_group: Option<Uuid>,
}

/// Reads everything `account` listened to from `from` up to but not
/// including `to` (Unix milliseconds), here and elsewhere, oldest first.
/// `offset_min` is the offset from UTC a play is taken to have been made
/// with where it does not say.
///
/// An imported play that does not say how long it lasted is taken to have
/// lasted until the next play of its import began, at most the song's
/// length where that is known and four minutes where it is not.
pub(crate) async fn read(
    db: &SqlitePool,
    account: Uuid,
    from: i64,
    to: i64,
    offset_min: i64,
) -> sqlx::Result<Reading> {
    let plays: Vec<PlayRow> = sqlx::query_as(
        "SELECT track_id, played_at, listened_ms, utc_offset_min, source, album_id, platform,
                party
         FROM play
         WHERE account_id = ? AND played_at >= ? AND played_at < ?",
    )
    .bind(account)
    .bind(from)
    .bind(to)
    .fetch_all(db)
    .await?;
    let skips: Vec<SkipRow> = sqlx::query_as(
        "SELECT track_id, started_at, listened_ms, utc_offset_min
         FROM skip
         WHERE account_id = ? AND started_at >= ? AND started_at < ?",
    )
    .bind(account)
    .bind(from)
    .bind(to)
    .fetch_all(db)
    .await?;
    let imported: Vec<ImportedRow> = sqlx::query_as(concat!(
        "SELECT p.import_id, p.played_at, p.listened_ms, p.utc_offset_min, p.platform,
                s.id, s.title, s.artist, s.album, s.mb_recording_id, s.mb_artist_id,
                COALESCE(s.track_id, t2.id),
                COALESCE(s.duration_ms, t1.duration_ms, t2.duration_ms),
                ",
        imported_counts!("COALESCE(t1.duration_ms, t2.duration_ms)"),
        ",
                s.mb_release_group_id
         FROM imported_play p
         JOIN imported_song s ON s.id = p.song_id
         LEFT JOIN track t1 ON t1.id = s.track_id
         LEFT JOIN track t2 ON s.track_id IS NULL AND t2.mb_recording_id = s.mb_recording_id
         WHERE p.account_id = ? AND p.played_at >= ? AND p.played_at < ?
         ORDER BY p.played_at"
    ))
    .bind(account)
    .bind(from)
    .bind(to.saturating_add(LOOK_AHEAD_MS))
    .fetch_all(db)
    .await?;
    let imported: Vec<Imported> = imported
        .into_iter()
        .map(
            |(
                import,
                at,
                listened_ms,
                offset,
                platform,
                song,
                title,
                artist,
                album,
                recording,
                artist_mbid,
                track,
                length,
                counts,
                release_group,
            )| Imported {
                import,
                at,
                listened_ms,
                offset,
                platform,
                song,
                title,
                artist,
                album,
                recording,
                artist_mbid,
                track,
                length,
                counts,
                release_group,
            },
        )
        .collect();

    // The catalog's word on every track played.
    let mut tracks: Vec<Uuid> = plays
        .iter()
        .map(|play| play.0)
        .chain(skips.iter().map(|skip| skip.0))
        .chain(imported.iter().filter_map(|play| play.track))
        .collect();
    tracks.sort_unstable();
    tracks.dedup();
    let listed = collections::listed(db, &tracks).await?;
    let mut albums: Vec<Uuid> = plays
        .iter()
        .filter_map(|play| play.5)
        .chain(
            listed
                .values()
                .filter_map(|track| track.album.as_ref().map(|album| album.id)),
        )
        .collect();
    albums.sort_unstable();
    albums.dedup();
    let albums = albums_by_id(db, &albums).await?;
    let mut artist_mbids: Vec<Uuid> = imported
        .iter()
        .filter_map(|play| play.artist_mbid)
        .collect();
    artist_mbids.sort_unstable();
    artist_mbids.dedup();
    let artists = artists_by_mbid(db, &artist_mbids).await?;

    let mut reading = Gathering {
        reading: Reading {
            listed,
            ..Reading::default()
        },
        albums_known: albums,
        artists_known: artists,
        ..Gathering::default()
    };
    // The catalog's songs first, so that one an import only names can be
    // told to be the same artist's or album's by its name.
    let mut listens = Vec::with_capacity(plays.len() + skips.len() + imported.len());
    for (track, at, listened_ms, offset, source, album, platform, party) in plays {
        let Some(song) = reading.track_song(track) else {
            continue;
        };
        let album = match album.and_then(|album| reading.catalog_album(album)) {
            Some(album) => Some(album),
            None => reading.album_of_track(track),
        };
        listens.push(Listen {
            at,
            local: at + offset.unwrap_or(offset_min) * MINUTE_MS,
            listened_ms,
            estimated: false,
            counts: true,
            skipped: false,
            song,
            album,
            platform: platform.as_deref().map(platform_kind),
            source: source.filter(|source| !source.is_empty()),
            party: party.is_some(),
        });
    }
    for (track, at, listened_ms, offset) in skips {
        let Some(song) = reading.track_song(track) else {
            continue;
        };
        listens.push(Listen {
            at,
            local: at + offset.unwrap_or(offset_min) * MINUTE_MS,
            listened_ms,
            estimated: false,
            counts: false,
            skipped: true,
            song,
            album: reading.album_of_track(track),
            platform: None,
            source: None,
            party: false,
        });
    }
    // The play after each in its import, for those that do not say how
    // long they lasted.
    let mut next_of: HashMap<Uuid, i64> = HashMap::new();
    let mut lasted: Vec<(i64, bool)> = Vec::with_capacity(imported.len());
    for play in imported.iter().rev() {
        let next = next_of.insert(play.import, play.at);
        lasted.push(match play.listened_ms {
            Some(listened_ms) => (listened_ms.max(0), false),
            None => {
                let most = play
                    .length
                    .filter(|length| *length > 0)
                    .unwrap_or(LONGEST_GUESS_MS);
                let until_next = next.map_or(most, |next| (next - play.at).max(0));
                (until_next.min(most), true)
            }
        });
    }
    lasted.reverse();
    for (play, (listened_ms, estimated)) in imported.into_iter().zip(lasted) {
        if play.at >= to {
            // Read only to see when the one before it ended.
            continue;
        }
        let known = play
            .track
            .and_then(|track| Some((track, reading.track_song(track)?)));
        let (song, album) = match known {
            Some((track, song)) => (song, reading.album_of_track(track)),
            None => (reading.imported_song(&play), None),
        };
        // Where the catalog has no album for it, the album as the export
        // names it.
        let album = match album {
            Some(album) => Some(album),
            None => {
                let by = reading.reading.artists[reading.reading.songs[song].artist]
                    .name
                    .clone();
                reading.named_album(play.album.as_deref(), &by, play.release_group)
            }
        };
        listens.push(Listen {
            at: play.at,
            local: play.at + play.offset.unwrap_or(offset_min) * MINUTE_MS,
            listened_ms,
            estimated,
            counts: play.counts,
            skipped: false,
            song,
            album,
            platform: play.platform.as_deref().map(platform_kind),
            source: None,
            party: false,
        });
    }
    listens.sort_by_key(|listen| listen.at);
    reading.reading.listens = listens;
    Ok(reading.reading)
}

/// A reading as it is put together: what has been seen of each song,
/// artist and album so far.
#[derive(Default)]
struct Gathering {
    reading: Reading,
    albums_known: HashMap<Uuid, AlbumOf>,
    artists_known: HashMap<Uuid, Uuid>,
    songs: HashMap<Key, usize>,
    artists: HashMap<Key, usize>,
    artists_by_name: HashMap<String, usize>,
    albums: HashMap<Key, usize>,
    albums_by_name: HashMap<String, usize>,
}

impl Gathering {
    /// The catalog's track among the songs, or nothing for one it no longer
    /// has.
    fn track_song(&mut self, track: Uuid) -> Option<usize> {
        if let Some(song) = self.songs.get(&Key::Catalog(track)) {
            return Some(*song);
        }
        let listed = self.reading.listed.get(&track)?;
        let title = listed.track.title.clone();
        let duration_ms = listed.track.duration_ms;
        let recording = listed.track.musicbrainz_id;
        let by: String = listed
            .track
            .artists
            .iter()
            .map(|credit| format!("{}{}", credit.name, credit.join_phrase))
            .collect();
        let first = listed.track.artists.first().cloned();
        let artist = match first {
            Some(credit) => self.artist(
                Key::Catalog(credit.artist_id),
                &credit.name,
                Some(credit.artist_id),
                credit.musicbrainz_id,
            ),
            None => self.artist(Key::Named(String::new()), "", None, None),
        };
        let song = self.reading.songs.len();
        self.reading.songs.push(Song {
            title,
            by,
            track: Some(track),
            recording,
            artist,
            duration_ms,
        });
        self.songs.insert(Key::Catalog(track), song);
        if let Some(recording) = recording {
            self.songs.insert(Key::MusicBrainz(recording), song);
        }
        Some(song)
    }

    /// A song the catalog has no track for, as its import names it: one
    /// song with any other of the same recording, or, with no recording,
    /// of the same title by the same artist.
    fn imported_song(&mut self, play: &Imported) -> usize {
        let title = play.title.clone().unwrap_or_default();
        let by = play.artist.clone().unwrap_or_default();
        let key = match play.recording {
            Some(recording) => Key::MusicBrainz(recording),
            None if title.trim().is_empty() => Key::Catalog(play.song),
            None => Key::Named(format!("{}\u{1f}{}", folded(&title), folded(&by))),
        };
        if let Some(song) = self.songs.get(&key) {
            return *song;
        }
        let artist = match play.artist_mbid {
            Some(mbid) => match self.artists_known.get(&mbid).copied() {
                Some(id) => self.artist(Key::Catalog(id), &by, Some(id), Some(mbid)),
                None => self.artist(Key::MusicBrainz(mbid), &by, None, Some(mbid)),
            },
            None => match self.artists_by_name.get(&folded(&by)) {
                Some(artist) => *artist,
                None => self.artist(Key::Named(folded(&by)), &by, None, None),
            },
        };
        let song = self.reading.songs.len();
        self.reading.songs.push(Song {
            title,
            by,
            track: None,
            recording: play.recording,
            artist,
            duration_ms: play.length,
        });
        self.songs.insert(key, song);
        song
    }

    fn artist(
        &mut self,
        key: Key,
        name: &str,
        artist_id: Option<Uuid>,
        musicbrainz_id: Option<Uuid>,
    ) -> usize {
        if let Some(artist) = self.artists.get(&key) {
            return *artist;
        }
        // The same artist by their MusicBrainz ID, seen before through
        // the catalog or the other way about.
        let other = match (&key, musicbrainz_id) {
            (Key::Catalog(_), Some(mbid)) => self.artists.get(&Key::MusicBrainz(mbid)).copied(),
            _ => None,
        }
        .or_else(|| {
            // One known so far by name alone is taken to be the same.
            let named = *self.artists_by_name.get(&folded(name))?;
            let known = &self.reading.artists[named];
            (known.artist_id.is_none() && known.musicbrainz_id.is_none()).then_some(named)
        });
        let artist = match other {
            Some(artist) => {
                let known = &mut self.reading.artists[artist];
                known.artist_id = known.artist_id.or(artist_id);
                known.musicbrainz_id = known.musicbrainz_id.or(musicbrainz_id);
                artist
            }
            None => {
                self.reading.artists.push(ArtistOf {
                    name: name.to_owned(),
                    artist_id,
                    musicbrainz_id,
                });
                self.reading.artists.len() - 1
            }
        };
        self.artists.insert(key, artist);
        if let Some(mbid) = musicbrainz_id {
            self.artists.entry(Key::MusicBrainz(mbid)).or_insert(artist);
        }
        self.artists_by_name.entry(folded(name)).or_insert(artist);
        artist
    }

    fn catalog_album(&mut self, album: Uuid) -> Option<usize> {
        if let Some(known) = self.albums.get(&Key::Catalog(album)) {
            return Some(*known);
        }
        let of = self.albums_known.get(&album)?.clone();
        Some(self.album(Key::Catalog(album), of))
    }

    /// The album a track is played as part of where the play does not say:
    /// its album in the catalog, else the album it is known to come from.
    fn album_of_track(&mut self, track: Uuid) -> Option<usize> {
        let listed = self.reading.listed.get(&track)?;
        if let Some(album) = listed.album.as_ref().map(|album| album.id) {
            return self.catalog_album(album);
        }
        let lone = listed.release_group.clone()?;
        if let Some(known) = self.albums.get(&Key::MusicBrainz(lone.musicbrainz_id)) {
            return Some(*known);
        }
        let artist = listed
            .track
            .artists
            .first()
            .map(|credit| credit.name.clone())
            .unwrap_or_default();
        Some(self.album(
            Key::MusicBrainz(lone.musicbrainz_id),
            AlbumOf {
                title: lone.title,
                artist,
                album_id: None,
                release_group: Some(lone.musicbrainz_id),
            },
        ))
    }

    /// An album known only by what an import calls it: one the catalog's
    /// songs have already shown, where its name and artist are the same.
    fn named_album(
        &mut self,
        title: Option<&str>,
        artist: &str,
        release_group: Option<Uuid>,
    ) -> Option<usize> {
        let title = title.map(str::trim).filter(|title| !title.is_empty())?;
        let name = format!("{}\u{1f}{}", folded(title), folded(artist));
        if let Some(known) = self.albums_by_name.get(&name) {
            // Known by name alone until a play says which album it is.
            let of = &mut self.reading.albums[*known];
            if of.album_id.is_none() && of.release_group.is_none() {
                of.release_group = release_group;
            }
            return Some(*known);
        }
        Some(self.album(
            Key::Named(name),
            AlbumOf {
                title: title.to_owned(),
                artist: artist.to_owned(),
                album_id: None,
                release_group,
            },
        ))
    }

    fn album(&mut self, key: Key, of: AlbumOf) -> usize {
        let name = format!("{}\u{1f}{}", folded(&of.title), folded(&of.artist));
        self.reading.albums.push(of);
        let album = self.reading.albums.len() - 1;
        self.albums.insert(key, album);
        self.albums_by_name.entry(name).or_insert(album);
        album
    }
}

/// Text as it is compared: without case, or space at its ends.
fn folded(text: &str) -> String {
    text.trim().to_lowercase()
}

/// As many IDs as one statement is given.
const IDS_PER_QUERY: usize = 500;

/// Catalog albums by ID: each with its name, who it is credited to and its
/// release group.
async fn albums_by_id(db: &SqlitePool, ids: &[Uuid]) -> sqlx::Result<HashMap<Uuid, AlbumOf>> {
    let mut albums = HashMap::with_capacity(ids.len());
    for ids in ids.chunks(IDS_PER_QUERY) {
        let mut query = sqlx::QueryBuilder::new(
            "SELECT a.id, a.title, a.mb_release_group_id,
                    (SELECT group_concat(credit, '')
                     FROM (SELECT c.credited_name || c.join_phrase AS credit
                           FROM album_artist c
                           WHERE c.album_id = a.id ORDER BY c.position))
             FROM album a WHERE a.id IN (",
        );
        let mut list = query.separated(", ");
        for id in ids {
            list.push_bind(*id);
        }
        query.push(")");
        let rows: Vec<(Uuid, String, Option<Uuid>, Option<String>)> =
            query.build_query_as().fetch_all(db).await?;
        for (id, title, release_group, artist) in rows {
            albums.insert(
                id,
                AlbumOf {
                    title,
                    artist: artist.unwrap_or_default(),
                    album_id: Some(id),
                    release_group,
                },
            );
        }
    }
    Ok(albums)
}

/// The catalog's artists for MusicBrainz IDs, where it has them.
async fn artists_by_mbid(db: &SqlitePool, mbids: &[Uuid]) -> sqlx::Result<HashMap<Uuid, Uuid>> {
    let mut artists = HashMap::with_capacity(mbids.len());
    for mbids in mbids.chunks(IDS_PER_QUERY) {
        let mut query =
            sqlx::QueryBuilder::new("SELECT mb_artist_id, id FROM artist WHERE mb_artist_id IN (");
        let mut list = query.separated(", ");
        for mbid in mbids {
            list.push_bind(*mbid);
        }
        query.push(")");
        let rows: Vec<(Uuid, Uuid)> = query.build_query_as().fetch_all(db).await?;
        artists.extend(rows);
    }
    Ok(artists)
}

/// What kind of device a play was made on, from what was written down of
/// it: the app's own `os/shape` (`windows/laptop`, `web/android/phone`), or
/// another service's name for it (`Android OS`, `web_player`).
pub(crate) fn platform_kind(platform: &str) -> &'static str {
    let platform = platform.to_lowercase();
    let has = |word: &str| platform.contains(word);
    let is = |word: &str| {
        platform
            .split(|c: char| !c.is_alphanumeric())
            .any(|part| part == word)
    };
    if is("web") || has("browser") {
        "web"
    } else if has("tablet") || has("ipad") {
        "tablet"
    } else if has("phone") || has("ipod") || has("android") || is("ios") {
        "phone"
    } else if has("windows")
        || has("mac")
        || has("os x")
        || has("osx")
        || has("linux")
        || has("desktop")
        || has("laptop")
        || has("chromeos")
        || has("computer")
        || is("pc")
    {
        "computer"
    } else {
        "other"
    }
}

/// Days since 1970 of a date in the calendar.
pub(crate) fn days_from_civil(year: i64, month: i64, day: i64) -> i64 {
    let year = if month <= 2 { year - 1 } else { year };
    let era = year.div_euclid(400);
    let of_era = year.rem_euclid(400);
    let of_year = (153 * (month + if month > 2 { -3 } else { 9 }) + 2) / 5 + day - 1;
    let day_of_era = of_era * 365 + of_era / 4 - of_era / 100 + of_year;
    era * 146_097 + day_of_era - 719_468
}

/// The date in the calendar of a day counted from 1970: year, month, day.
pub(crate) fn civil_from_days(days: i64) -> (i64, i64, i64) {
    let days = days + 719_468;
    let era = days.div_euclid(146_097);
    let of_era = days.rem_euclid(146_097);
    let year_of_era = (of_era - of_era / 1460 + of_era / 36_524 - of_era / 146_096) / 365;
    let of_year = of_era - (365 * year_of_era + year_of_era / 4 - year_of_era / 100);
    let shifted = (5 * of_year + 2) / 153;
    let day = of_year - (153 * shifted + 2) / 5 + 1;
    let month = if shifted < 10 {
        shifted + 3
    } else {
        shifted - 9
    };
    let year = year_of_era + era * 400 + i64::from(month <= 2);
    (year, month, day)
}

/// A day as `YYYY-MM-DD`.
pub(crate) fn date(days: i64) -> String {
    let (year, month, day) = civil_from_days(days);
    format!("{year:04}-{month:02}-{day:02}")
}

/// The day a `YYYY-MM-DD` names, counted from 1970.
pub(crate) fn day_of(date: &str) -> Option<i64> {
    let mut parts = date.split('-');
    let year: i64 = parts.next()?.parse().ok()?;
    let month: i64 = parts.next()?.parse().ok()?;
    let day: i64 = parts.next()?.parse().ok()?;
    if parts.next().is_some()
        || !(1970..=9999).contains(&year)
        || !(1..=12).contains(&month)
        || !(1..=31).contains(&day)
    {
        return None;
    }
    let days = days_from_civil(year, month, day);
    // One that is in the calendar: not the 31st of a month with 30.
    (civil_from_days(days) == (year, month, day)).then_some(days)
}

/// The day of the week of a day counted from 1970, Monday 0.
pub(crate) fn weekday(days: i64) -> usize {
    (days + 3).rem_euclid(7) as usize
}

pub(crate) fn unix_now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_millis() as i64)
}

/// The listener's day it is now, counted from 1970, by a clock `offset_min`
/// from UTC.
pub(crate) fn today(offset_min: i64) -> i64 {
    (unix_now_ms() + offset_min * MINUTE_MS).div_euclid(DAY_MS)
}

/// An offset from UTC a request gives, kept to what a clock can be set to.
pub fn offset(given: Option<i64>) -> i64 {
    given.unwrap_or(0).clamp(-18 * 60, 18 * 60)
}

/// Things with how often each was played, most played first; among those
/// played alike, the one played latest, and then the one seen first.
pub(crate) struct Tally {
    plays: HashMap<usize, (i64, i64)>,
}

impl Tally {
    pub fn new() -> Self {
        Self {
            plays: HashMap::new(),
        }
    }

    pub fn add(&mut self, of: usize, at: i64) {
        let entry = self.plays.entry(of).or_insert((0, i64::MIN));
        entry.0 += 1;
        entry.1 = entry.1.max(at);
    }

    pub fn len(&self) -> usize {
        self.plays.len()
    }

    /// The `most` most played, each with how often.
    pub fn top(&self, most: usize) -> Vec<(usize, i64)> {
        let mut all: Vec<(usize, i64, i64)> = self
            .plays
            .iter()
            .map(|(of, (plays, last))| (*of, *plays, *last))
            .collect();
        all.sort_by(|a, b| b.1.cmp(&a.1).then(b.2.cmp(&a.2)).then(a.0.cmp(&b.0)));
        all.into_iter()
            .take(most)
            .map(|(of, plays, _)| (of, plays))
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn days_and_dates_agree() {
        assert_eq!(days_from_civil(1970, 1, 1), 0);
        assert_eq!(date(0), "1970-01-01");
        assert_eq!(day_of("2027-07-17"), Some(days_from_civil(2027, 7, 17)));
        assert_eq!(date(days_from_civil(2028, 2, 29)), "2028-02-29");
        assert_eq!(day_of("2027-02-29"), None);
        assert_eq!(day_of("2027-13-01"), None);
        assert_eq!(day_of("292277026596-12-04"), None);
        assert_eq!(day_of("yesterday"), None);
        // 17 July 2027 is a Saturday.
        assert_eq!(weekday(days_from_civil(2027, 7, 17)), 5);
        assert_eq!(weekday(0), 3);
    }

    #[test]
    fn devices_are_told_by_kind() {
        assert_eq!(platform_kind("windows/laptop"), "computer");
        assert_eq!(platform_kind("android/phone"), "phone");
        assert_eq!(platform_kind("android/tablet"), "tablet");
        assert_eq!(platform_kind("web/android/phone"), "web");
        assert_eq!(platform_kind("Android OS"), "phone");
        assert_eq!(platform_kind("iOS 16.1 (iPhone14,5)"), "phone");
        assert_eq!(platform_kind("web_player windows 10;chrome"), "web");
        assert_eq!(platform_kind("OS X 13.0 [arm 2]"), "computer");
        assert_eq!(platform_kind("Partner sonos_ppc"), "other");
        assert_eq!(platform_kind("webos_tv"), "other");
        assert_eq!(platform_kind("IPAD"), "tablet");
        assert_eq!(platform_kind("MACINTOSH"), "computer");
        assert_eq!(platform_kind("linux"), "computer");
    }
}
