//! Finding the songs imports name, and making their lists, in the
//! background.
//!
//! Everything it does is written down in the tables as it is done, so it
//! picks up after a restart where it left off: a song still waiting is
//! looked for, a list not yet made is made. It asks MusicBrainz at most
//! every other time MusicBrainz may be asked, so that searches people make
//! meanwhile are not kept waiting behind an import of thousands of songs.

use std::collections::{HashMap, HashSet};
use std::sync::{Arc, OnceLock};
use std::time::Duration;

use sqlx::SqlitePool;
use tokio::sync::{Mutex, Notify};
use tokio::time::Instant;
use uuid::Uuid;

use super::matching::{self, Named, Rule};
use crate::catalog::import::{self, ImportError};
use crate::catalog::resolve::resolve_artist;
use crate::catalog::store;
use crate::collections::{self, NameError};
use crate::devices::{Change, Devices};
use crate::fetch::ytdlp::is_video_id;
use crate::library;
use crate::links::{self, LinkError, LinkPreview, LinkTrack, Links};
use crate::musicbrainz::model::Recording;
use crate::musicbrainz::{self, MusicBrainz};
use crate::names;
use crate::time::unix_secs;

/// How long the work rests after it could not go on, as when MusicBrainz
/// cannot be reached.
const PAUSE_AFTER_TROUBLE: Duration = Duration::from_secs(60);

/// A busy database has already waited for a writer. Give the writer a
/// moment to finish before retrying the import.
const PAUSE_AFTER_BUSY: Duration = Duration::from_millis(250);

/// An import the app began and never finished sending is taken as it is
/// after this long, in seconds, so that what did arrive is not held
/// forever.
const STALE_AFTER: i64 = 24 * 60 * 60;

/// Check for unfinished uploads even when no new import wakes the worker.
const CHECK_STALE_EVERY: Duration = Duration::from_secs(60);

/// How often devices are told of albums put in a library as they are
/// found: rather than once for each, which come every second or two.
const TELL_ALBUMS_EVERY: Duration = Duration::from_secs(10);

/// Why the work could not go on for now. What is wrong with one song or
/// one list is not such a reason: that song or list is left unfound.
#[derive(Debug, thiserror::Error)]
pub enum WorkError {
    #[error(transparent)]
    Database(#[from] sqlx::Error),
    #[error(transparent)]
    MusicBrainz(#[from] musicbrainz::Error),
}

/// A song an import names, as it is kept.
struct Song {
    id: Uuid,
    service: String,
    title: Option<String>,
    artist: Option<String>,
    album: Option<String>,
    ext_id: Option<String>,
    duration_ms: Option<i64>,
}

type SongRow = (
    Uuid,
    String,
    Option<String>,
    Option<String>,
    Option<String>,
    Option<String>,
    Option<i64>,
);

impl From<SongRow> for Song {
    fn from((id, service, title, artist, album, ext_id, duration_ms): SongRow) -> Self {
        Self {
            id,
            service,
            title,
            artist,
            album,
            ext_id,
            duration_ms,
        }
    }
}

impl Song {
    fn is_youtube_music(&self) -> bool {
        self.service == "youtube_music"
    }

    /// The YouTube video it is, for a song of YouTube Music's.
    fn video(&self) -> Option<&str> {
        self.ext_id
            .as_deref()
            .filter(|id| self.is_youtube_music() && is_video_id(id))
    }

    /// What the export means by its names, where it has them.
    fn named(&self) -> Option<Named> {
        let title = self.title.as_deref().filter(|title| !title.is_empty())?;
        let artist = self.artist.as_deref().unwrap_or_default();
        Some(Named::of(
            &self.service,
            title,
            artist,
            self.album.as_deref(),
            self.duration_ms,
        ))
    }
}

/// A list still to be made: its ID, its import's and its account's, its
/// kind, its name, the service it is from, and the playlist begun for it.
type UnmadeList = (
    Uuid,
    Uuid,
    Uuid,
    String,
    Option<String>,
    String,
    Option<Uuid>,
);

/// What was found of a song.
#[derive(Default)]
struct Found {
    /// The catalog's track for it.
    track: Option<Uuid>,
    recording: Option<Uuid>,
    /// The credited artist its artist is, by MusicBrainz's ID.
    artist: Option<Uuid>,
    /// The album MusicBrainz has it on, by its release group, and that
    /// album's title.
    release_group: Option<Uuid>,
    album: Option<String>,
    /// Its names, learned from reading its page, for a song that came with
    /// only its ID.
    title: Option<String>,
    by: Option<String>,
}

/// Finds what imports name and makes their lists, one thing at a time.
pub struct Importer {
    db: SqlitePool,
    musicbrainz: Arc<MusicBrainz>,
    links: Arc<Links>,
    wake: Notify,
    /// When this last asked MusicBrainz.
    asked: Mutex<Option<Instant>>,
    /// Told of what each import makes, for each account's devices.
    devices: OnceLock<Arc<Devices>>,
}

impl Importer {
    pub fn new(db: SqlitePool, musicbrainz: Arc<MusicBrainz>, links: Arc<Links>) -> Self {
        Self {
            db,
            musicbrainz,
            links,
            wake: Notify::new(),
            asked: Mutex::new(None),
            devices: OnceLock::new(),
        }
    }

    /// Has the devices of whoever imported told of the favorites,
    /// playlists, albums and artists made of it. Only the first call counts.
    pub fn tell(&self, devices: Arc<Devices>) {
        let _ = self.devices.set(devices);
    }

    fn changed(&self, account: Uuid, change: Change) {
        if let Some(devices) = self.devices.get() {
            devices.changed([account], None, change);
        }
    }

    /// Works in the background from now on: through whatever waits, as was
    /// left when the server last stopped, and then whenever [woken](Self::wake).
    pub fn start(self: &Arc<Self>) {
        let importer = Arc::clone(self);
        tokio::spawn(async move {
            loop {
                match importer.work().await {
                    Ok(()) => {
                        tokio::select! {
                            () = importer.wake.notified() => {},
                            () = tokio::time::sleep(CHECK_STALE_EVERY) => {},
                        }
                    }
                    Err(WorkError::Database(error)) if crate::db::is_busy(&error) => {
                        tracing::debug!(%error, "import database is busy; retrying");
                        tokio::time::sleep(PAUSE_AFTER_BUSY).await;
                    }
                    Err(error) => {
                        tracing::warn!(%error, "could not go on with what was imported; trying again in a while");
                        tokio::time::sleep(PAUSE_AFTER_TROUBLE).await;
                    }
                }
            }
        });
    }

    /// Says an import has finished uploading and can be processed.
    pub fn wake(&self) {
        self.wake.notify_one();
    }

    /// Does everything that can be done now: finds each song that waits,
    /// those a list names first, then makes each list that is all here and
    /// settled. Returns when nothing waits, or with why it could not go on.
    pub async fn work(&self) -> Result<(), WorkError> {
        // A search, or an album someone adds, goes before the next song.
        crate::musicbrainz::in_background(self.work_through()).await
    }

    async fn work_through(&self) -> Result<(), WorkError> {
        sqlx::query(
            "UPDATE account_import SET state = 'matching'
             WHERE state = 'receiving' AND created_at < ?",
        )
        .bind(unix_secs() - STALE_AFTER)
        .execute(&self.db)
        .await?;
        while let Some((song, listed)) = self.next_song().await? {
            self.settle(&song, listed).await?;
        }
        // The accounts albums were put in the library of, since they were
        // last told.
        let mut gained = HashSet::new();
        let mut told = Instant::now();
        while let Some(album) = self.next_album().await? {
            let account = album.4;
            let settled = self.settle_album(album).await;
            if matches!(settled, Ok(true)) {
                gained.insert(account);
            }
            if settled.is_err() || told.elapsed() >= TELL_ALBUMS_EVERY {
                for account in gained.drain() {
                    self.changed(account, Change::Library);
                }
                told = Instant::now();
            }
            settled?;
        }
        for account in gained {
            self.changed(account, Change::Library);
        }
        self.make_lists().await?;
        sqlx::query(
            "UPDATE account_import SET state = 'done'
             WHERE state = 'matching'
               AND NOT EXISTS (SELECT 1 FROM imported_list l
                               WHERE l.import_id = account_import.id AND l.made_at IS NULL)
               AND NOT EXISTS (SELECT 1 FROM imported_play p
                               JOIN imported_song s ON s.id = p.song_id
                               WHERE p.import_id = account_import.id AND s.matched = 'waiting')
               AND NOT EXISTS (SELECT 1 FROM imported_list_item i
                               JOIN imported_list l ON l.id = i.list_id
                               JOIN imported_song s ON s.id = i.song_id
                               WHERE l.import_id = account_import.id
                                 AND (s.matched = 'waiting'
                                      OR (s.track_id IS NULL AND s.list_tried = 0)))",
        )
        .execute(&self.db)
        .await?;
        Ok(())
    }

    /// Waits until MusicBrainz may be asked again by this: every other
    /// time it may be asked at all.
    async fn pace(&self) {
        let mut asked = self.asked.lock().await;
        if let Some(last) = *asked {
            tokio::time::sleep_until(last + self.musicbrainz.min_interval() * 2).await;
        }
        *asked = Some(Instant::now());
    }

    /// The next song in an import that has finished uploading. List songs
    /// come first, since a list waits on each of its songs.
    async fn next_song(&self) -> sqlx::Result<Option<(Song, bool)>> {
        let listed: Option<SongRow> = sqlx::query_as(
            "SELECT s.id, s.service, s.title, s.artist, s.album, s.ext_id, s.duration_ms
             FROM imported_song s
             WHERE s.track_id IS NULL AND s.list_tried = 0
               AND s.id IN (SELECT i.song_id FROM imported_list_item i
                            JOIN imported_list l ON l.id = i.list_id
                            JOIN account_import a ON a.id = l.import_id
                            WHERE i.song_id IS NOT NULL AND a.state <> 'receiving')
             ORDER BY s.rowid LIMIT 1",
        )
        .fetch_optional(&self.db)
        .await?;
        if let Some(row) = listed {
            return Ok(Some((row.into(), true)));
        }
        let waiting: Option<SongRow> = sqlx::query_as(
            "SELECT s.id, s.service, s.title, s.artist, s.album, s.ext_id, s.duration_ms
             FROM imported_song s
             WHERE s.matched = 'waiting'
               AND EXISTS (SELECT 1 FROM imported_play p
                           JOIN account_import a ON a.id = p.import_id
                           WHERE p.account_id = s.account_id AND p.song_id = s.id
                             AND a.state <> 'receiving')
             ORDER BY s.rowid LIMIT 1",
        )
        .fetch_optional(&self.db)
        .await?;
        Ok(waiting.map(|row| (row.into(), false)))
    }

    /// Looks for one song and writes down what was found. YouTube Music
    /// history can use the export itself, and its lists can use the video.
    /// For other services, ask MusicBrainz when the catalog has no match.
    async fn settle(&self, song: &Song, listed: bool) -> Result<(), WorkError> {
        let mut found = Found::default();
        let named = song.named();
        let video = song.video();

        if let Some(video) = video {
            found.track = track_of_video(&self.db, video).await?;
        }
        if found.track.is_none()
            && let Some(named) = &named
        {
            found.track = catalog_track(&self.db, named).await?;
        }

        if found.track.is_some() {
            // The catalog's own: nothing is asked of anyone.
        } else if listed && let Some(video) = video {
            // A list's song from YouTube Music is that very video.
            self.bring_in_video(song, video, named.as_ref(), &mut found)
                .await?;
        } else if song.is_youtube_music() {
            if listed && let Some(named) = &named {
                found.track = self.youtube_music_song(named).await?;
            }
        } else if let Some(named) = &named {
            let answer = self.ask_musicbrainz(named).await?;
            if listed && let Some(chosen) = matching::choose_recording(named, &answer, Rule::Strict)
            {
                found.track = Some(import::import_recording(&self.db, chosen.recording).await?);
                found.recording = Some(chosen.recording.id);
                found.artist = Some(chosen.artist);
                (found.release_group, found.album) =
                    import::best_album(&chosen.recording.releases).unzip();
            }
            if found.recording.is_none()
                && let Some(chosen) = matching::choose_recording(named, &answer, Rule::Lenient)
            {
                // Known for what it is, for its plays; the catalog gains
                // nothing by it.
                found.recording = Some(chosen.recording.id);
                found.artist = Some(chosen.artist);
                (found.release_group, found.album) =
                    import::best_album(&chosen.recording.releases).unzip();
            }
            if listed && found.track.is_none() {
                found.track = self.youtube_music_song(named).await?;
            }
        }

        if let Some(track) = found.track
            && found.recording.is_none()
        {
            let by = named.as_ref().map(|named| named.artist.as_str());
            (found.recording, found.artist) = ids_of_track(&self.db, track, by).await?;
        }
        let identified_in_history = !listed && video.is_some() && named.is_some();
        sqlx::query(
            "UPDATE imported_song SET
                 track_id = COALESCE(?1, track_id),
                 mb_recording_id = COALESCE(?2, mb_recording_id),
                 mb_artist_id = COALESCE(?3, mb_artist_id),
                 matched = CASE WHEN ?4 OR matched = 'yes' THEN 'yes' ELSE 'no' END,
                 list_tried = MAX(list_tried, ?5),
                 tried_at = ?6,
                 title = COALESCE(title, ?7),
                 artist = COALESCE(artist, ?8),
                 mb_release_group_id = COALESCE(?10, mb_release_group_id),
                 album = COALESCE(album, ?11)
             WHERE id = ?9",
        )
        .bind(found.track)
        .bind(found.recording)
        .bind(found.artist)
        .bind(found.track.is_some() || found.recording.is_some() || identified_in_history)
        .bind(listed)
        .bind(unix_secs())
        .bind(found.title)
        .bind(found.by)
        .bind(song.id)
        .bind(found.release_group)
        .bind(found.album)
        .execute(&self.db)
        .await?;
        Ok(())
    }

    /// The recordings MusicBrainz has that may be the song named: those
    /// with its title by its artist, and, where there are more of those
    /// than one answer holds and none of them is it, those on its album.
    /// Nothing, where MusicBrainz cannot make sense of the question.
    async fn ask_musicbrainz(&self, named: &Named) -> Result<Vec<Recording>, WorkError> {
        let title = matching::base(&named.title);
        let artist = matching::first_named(&named.artist);
        if !title.chars().any(char::is_alphanumeric) || !artist.chars().any(char::is_alphanumeric) {
            return Ok(Vec::new());
        }
        self.pace().await;
        let (total, mut found) =
            match or_nothing(self.musicbrainz.find_recordings(&title, artist, None).await)? {
                Some(answer) => answer,
                None => return Ok(Vec::new()),
            };
        if total as usize > found.len()
            && let Some(album) = &named.album
            && matching::choose_recording(named, &found, Rule::Lenient).is_none()
        {
            self.pace().await;
            let on_album = self
                .musicbrainz
                .find_recordings(&title, artist, Some(&matching::base(album)))
                .await;
            if let Some((_, more)) = or_nothing(on_album)? {
                found.extend(more);
            }
        }
        Ok(found)
    }

    /// Brings a YouTube video into the catalog as the song it is, as a
    /// song from a link is: by the names the export gives it, or, for one
    /// that came with only its ID, by reading its page. Where it cannot be
    /// read, it is not found.
    async fn bring_in_video(
        &self,
        song: &Song,
        video: &str,
        named: Option<&Named>,
        found: &mut Found,
    ) -> Result<(), WorkError> {
        let address = format!("https://music.youtube.com/watch?v={video}");
        let added = match named {
            Some(named) => {
                let preview = one_song(&address, video, named, song.duration_ms);
                links::add_songs(&self.db, &preview)
                    .await
                    .map(|tracks| tracks.first().copied())
            }
            None => match self.links.recent_preview(&address).await {
                Ok(preview) => {
                    // The page of one video has the one song, whatever
                    // YouTube calls its address.
                    let source = preview
                        .tracks
                        .iter()
                        .find(|track| track.source == video)
                        .or(preview.tracks.first())
                        .map(|track| {
                            (
                                track.source.clone(),
                                track.title.clone(),
                                track.artist.clone(),
                            )
                        });
                    match source {
                        Some((source, title, artist)) => {
                            found.title = Some(title);
                            found.by = Some(artist);
                            links::add_song(&self.db, &preview, &source).await.map(Some)
                        }
                        None => Ok(None),
                    }
                }
                Err(error) => Err(error),
            },
        };
        match added {
            Ok(track) => found.track = track,
            Err(LinkError::Database(error)) => return Err(error.into()),
            Err(error) => {
                tracing::debug!(%error, video, "could not bring in a video an import names");
            }
        }
        Ok(())
    }

    /// The song YouTube Music has for the song named, brought into the
    /// catalog as a song from a link is: only where the server asks
    /// YouTube Music directly and can play from it, and only when what it
    /// finds has the song's title and artist.
    async fn youtube_music_song(&self, named: &Named) -> Result<Option<Uuid>, WorkError> {
        if !self.links.searches_youtube_music() {
            return Ok(None);
        }
        let Some(direct) = self.links.direct() else {
            return Ok(None);
        };
        let wanted = crate::fetch::Wanted {
            title: named.title.clone(),
            artist: named.artist.clone(),
            duration_ms: named.duration_ms,
            album: named.album.clone(),
        };
        let candidates = match direct.search(&wanted).await {
            Ok(candidates) => candidates,
            Err(error) => {
                tracing::debug!(%error, "could not ask YouTube Music for a song an import names");
                return Ok(None);
            }
        };
        let Some(video) = matching::choose_video(named, &candidates) else {
            return Ok(None);
        };
        let address = format!("https://music.youtube.com/watch?v={}", video.id);
        let preview = one_song(
            &address,
            &video.id,
            named,
            video.duration_ms.or(named.duration_ms),
        );
        match links::add_songs(&self.db, &preview).await {
            Ok(tracks) => Ok(tracks.first().copied()),
            Err(LinkError::Database(error)) => Err(error.into()),
            Err(error) => {
                tracing::debug!(%error, "could not bring in a song from YouTube Music");
                Ok(None)
            }
        }
    }

    /// The next album a list names that has not been looked for: its list,
    /// its place there, its title and artist, and whose it is.
    async fn next_album(&self) -> sqlx::Result<Option<(Uuid, i64, String, String, Uuid)>> {
        sqlx::query_as(
            "SELECT i.list_id, i.position, i.title, i.artist, l.account_id
             FROM imported_list_item i JOIN imported_list l ON l.id = i.list_id
             JOIN account_import a ON a.id = l.import_id
             WHERE l.kind = 'albums' AND i.state = 'waiting'
               AND i.title IS NOT NULL AND i.artist IS NOT NULL
               AND a.state <> 'receiving'
             ORDER BY l.rowid, i.position LIMIT 1",
        )
        .fetch_optional(&self.db)
        .await
    }

    /// Looks for one album: in the catalog, then on MusicBrainz, from where
    /// it is brought in. One found is put in the person's library at once,
    /// which is all an album in a list comes to, and what keeps it. Says
    /// whether one was.
    async fn settle_album(
        &self,
        (list, position, title, artist, account): (Uuid, i64, String, String, Uuid),
    ) -> Result<bool, WorkError> {
        let mut album = catalog_album(&self.db, &title, &artist).await?;
        if album.is_none() {
            self.pace().await;
            let asked = self
                .musicbrainz
                .find_release_groups(&matching::base(&title), matching::first_named(&artist))
                .await;
            let found = or_nothing(asked)?.unwrap_or_default();
            if let Some(group) = matching::choose_album(&title, &artist, &found) {
                self.pace().await;
                album = match import::import_album(&self.db, &self.musicbrainz, group.id).await {
                    Ok(album) => Some(album),
                    Err(ImportError::Database(error)) => return Err(error.into()),
                    Err(ImportError::MusicBrainz(error)) => {
                        or_nothing::<()>(Err(error))?;
                        None
                    }
                    Err(ImportError::NoTrackList) => None,
                };
            }
        }
        if let Some(album) = album {
            library::add_album(&self.db, account, album).await?;
        }
        sqlx::query(
            "UPDATE imported_list_item SET state = ?, found = ?
             WHERE list_id = ? AND position = ?",
        )
        .bind(if album.is_some() { "yes" } else { "no" })
        .bind(album)
        .bind(list)
        .bind(position)
        .execute(&self.db)
        .await?;
        Ok(album.is_some())
    }

    /// Makes each list that is all here and whose every item is settled.
    async fn make_lists(&self) -> Result<(), WorkError> {
        let lists: Vec<UnmadeList> = sqlx::query_as(
            "SELECT l.id, l.import_id, l.account_id, l.kind, l.name, a.service, l.playlist_id
                 FROM imported_list l JOIN account_import a ON a.id = l.import_id
                 WHERE l.made_at IS NULL AND a.state <> 'receiving'
                 -- The artists last: who they are is told by the songs and
                 -- the albums.
                 ORDER BY l.kind = 'artists', l.rowid",
        )
        .fetch_all(&self.db)
        .await?;
        for (list, import, account, kind, name, service, playlist) in lists {
            if !self.settled(list, import, &kind).await? {
                continue;
            }
            let made = match kind.as_str() {
                "playlist" => self
                    .make_playlist(list, import, account, name.as_deref(), &service, playlist)
                    .await?
                    .map(Change::Playlist),
                "liked" => {
                    self.make_favorites(list, account).await?;
                    Some(Change::Favorites)
                }
                "artists" => {
                    self.follow_artists(list, import, account, &service).await?;
                    Some(Change::Library)
                }
                // An album was put in the library as it was found.
                _ => None,
            };
            sqlx::query("UPDATE imported_list SET made_at = ? WHERE id = ?")
                .bind(unix_secs())
                .bind(list)
                .execute(&self.db)
                .await?;
            if let Some(change) = made {
                self.changed(account, change);
            }
        }
        Ok(())
    }

    /// Whether every item of the list is settled: found, or looked for
    /// and not found. The artists wait on every song and album of their
    /// import, by which they are told.
    async fn settled(&self, list: Uuid, import: Uuid, kind: &str) -> sqlx::Result<bool> {
        let waiting: bool = match kind {
            "artists" => {
                sqlx::query_scalar(
                    "SELECT EXISTS (SELECT 1 FROM imported_play p
                                    JOIN imported_song s ON s.id = p.song_id
                                    WHERE p.import_id = ?1 AND s.matched = 'waiting')
                         OR EXISTS (SELECT 1 FROM imported_list_item i
                                    JOIN imported_list l ON l.id = i.list_id
                                    LEFT JOIN imported_song s ON s.id = i.song_id
                                    WHERE l.import_id = ?1 AND l.kind <> 'artists'
                                      AND CASE WHEN i.song_id IS NOT NULL
                                               THEN s.matched = 'waiting'
                                                    OR (s.track_id IS NULL AND s.list_tried = 0)
                                               ELSE i.state = 'waiting' END)",
                )
                .bind(import)
                .fetch_one(&self.db)
                .await?
            }
            "albums" => {
                sqlx::query_scalar(
                    "SELECT EXISTS (SELECT 1 FROM imported_list_item
                                    WHERE list_id = ? AND state = 'waiting')",
                )
                .bind(list)
                .fetch_one(&self.db)
                .await?
            }
            _ => {
                sqlx::query_scalar(
                    "SELECT EXISTS (SELECT 1 FROM imported_list_item i
                                    JOIN imported_song s ON s.id = i.song_id
                                    WHERE i.list_id = ? AND s.track_id IS NULL
                                      AND s.list_tried = 0)",
                )
                .bind(list)
                .fetch_one(&self.db)
                .await?
            }
        };
        Ok(!waiting)
    }

    /// The songs of a list that were found, in its order, each with when
    /// it was added there, in Unix seconds, where the export says.
    async fn found_songs(&self, list: Uuid) -> sqlx::Result<Vec<(Uuid, Option<i64>)>> {
        sqlx::query_as(
            "SELECT s.track_id, i.added_at / 1000
             FROM imported_list_item i JOIN imported_song s ON s.id = i.song_id
             WHERE i.list_id = ? AND s.track_id IS NOT NULL
             ORDER BY i.position",
        )
        .bind(list)
        .fetch_all(&self.db)
        .await
    }

    /// Makes a playlist of the songs found, in the export's order, each
    /// added when the export says it was. A name the person already has
    /// becomes "Name (2)". A playlist an earlier import of the same
    /// service made from a list of this name is added to instead, with
    /// the songs it lacks, at its end: bringing the same export in twice
    /// makes nothing twice. A list none of whose songs were found makes no
    /// playlist.
    async fn make_playlist(
        &self,
        list: Uuid,
        import: Uuid,
        account: Uuid,
        name: Option<&str>,
        service: &str,
        begun: Option<Uuid>,
    ) -> Result<Option<Uuid>, WorkError> {
        let songs = self.found_songs(list).await?;
        if songs.is_empty() {
            return Ok(None);
        }
        let earlier: Option<Uuid> = match begun {
            // Begun before the server stopped: gone on with.
            Some(playlist) => Some(playlist),
            None => {
                sqlx::query_scalar(
                    "SELECT o.playlist_id FROM imported_list o
                     JOIN account_import a ON a.id = o.import_id
                     WHERE o.account_id = ?1 AND a.service = ?2 AND o.kind = 'playlist'
                       AND o.name IS ?3 AND o.import_id <> ?4 AND o.playlist_id IS NOT NULL
                       AND NOT EXISTS (SELECT 1 FROM imported_list mine
                                       WHERE mine.import_id = ?4
                                         AND mine.playlist_id = o.playlist_id)
                     ORDER BY o.made_at DESC LIMIT 1",
                )
                .bind(account)
                .bind(service)
                .bind(name)
                .bind(import)
                .fetch_optional(&self.db)
                .await?
            }
        };
        let playlist = match earlier {
            Some(playlist) => playlist,
            None => {
                let made = collections::create_playlist_named_after(
                    &self.db,
                    account,
                    name.unwrap_or_default(),
                )
                .await;
                match made {
                    Ok(playlist) => playlist.id,
                    Err(NameError::Database(error)) => return Err(error.into()),
                    Err(error) => {
                        tracing::info!(%error, "could not name a playlist an import carries");
                        return Ok(None);
                    }
                }
            }
        };
        let mut tx = self.db.begin().await?;
        sqlx::query("UPDATE imported_list SET playlist_id = ? WHERE id = ?")
            .bind(playlist)
            .bind(list)
            .execute(&mut *tx)
            .await?;
        let already: Vec<Uuid> =
            sqlx::query_scalar("SELECT track_id FROM playlist_entry WHERE playlist_id = ?")
                .bind(playlist)
                .fetch_all(&mut *tx)
                .await?;
        let mut place: i64 = sqlx::query_scalar(
            "SELECT COALESCE(MAX(position), -1) + 1 FROM playlist_entry WHERE playlist_id = ?",
        )
        .bind(playlist)
        .fetch_one(&mut *tx)
        .await?;
        let now = unix_secs();
        for (track, added_at) in songs {
            // What an earlier bringing-in put there is not put there again;
            // a new playlist has nothing in it, so a song listed twice is
            // there twice.
            if earlier.is_some() && already.contains(&track) {
                continue;
            }
            sqlx::query(
                "INSERT INTO playlist_entry (id, playlist_id, track_id, position, added_at)
                 VALUES (?, ?, ?, ?, ?)",
            )
            .bind(Uuid::now_v7())
            .bind(playlist)
            .bind(track)
            .bind(place)
            .bind(added_at.unwrap_or(now))
            .execute(&mut *tx)
            .await?;
            place += 1;
        }
        tx.commit().await?;
        Ok(Some(playlist))
    }

    /// Makes favorites of the liked songs found, each from when the export
    /// says it was liked. Nothing is queued to be fetched for them, as
    /// favoriting a song in the app does: thousands at once would hold up
    /// everything else asked for. Each gets its copy when it is first
    /// played.
    async fn make_favorites(&self, list: Uuid, account: Uuid) -> Result<(), WorkError> {
        let now = unix_secs();
        let songs = self.found_songs(list).await?;
        let mut tx = self.db.begin().await?;
        for (track, added_at) in songs {
            sqlx::query(
                "INSERT OR IGNORE INTO favorite_track (account_id, track_id, created_at)
                 VALUES (?, ?, ?)",
            )
            .bind(account)
            .bind(track)
            .bind(added_at.unwrap_or(now))
            .execute(&mut *tx)
            .await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// Follows artists identified by songs or albums, or by a matching
    /// name in the account's YouTube Music listening history.
    async fn follow_artists(
        &self,
        list: Uuid,
        import: Uuid,
        account: Uuid,
        service: &str,
    ) -> Result<(), WorkError> {
        // Who the import's songs are by, as MusicBrainz knows them.
        let known: Vec<(String, Uuid)> = sqlx::query_as(
            "SELECT DISTINCT s.artist, s.mb_artist_id FROM imported_song s
             WHERE s.artist IS NOT NULL AND s.mb_artist_id IS NOT NULL
               AND s.id IN (SELECT song_id FROM imported_play WHERE import_id = ?1
                            UNION
                            SELECT i.song_id FROM imported_list_item i
                            JOIN imported_list l ON l.id = i.list_id
                            WHERE l.import_id = ?1 AND i.song_id IS NOT NULL)",
        )
        .bind(import)
        .fetch_all(&self.db)
        .await?;
        // And the catalog's artists credited on its songs and albums there,
        // including tracks identified by YouTube Music history.
        let credited: Vec<(Uuid, String)> = sqlx::query_as(
            "SELECT DISTINCT a.id, a.name FROM artist a
             WHERE a.id IN (SELECT ta.artist_id FROM track_artist ta
                            JOIN imported_song s ON s.track_id = ta.track_id
                            JOIN imported_list_item i ON i.song_id = s.id
                            JOIN imported_list l ON l.id = i.list_id
                            WHERE l.import_id = ?1
                            UNION
                            SELECT ta.artist_id FROM track_artist ta
                            JOIN imported_song s ON s.track_id = ta.track_id
                            JOIN imported_play p ON p.song_id = s.id
                            WHERE p.import_id = ?1 AND s.service = 'youtube_music'
                            UNION
                            SELECT aa.artist_id FROM album_artist aa
                            JOIN imported_list_item i ON i.found = aa.album_id
                            JOIN imported_list l ON l.id = i.list_id
                            WHERE l.import_id = ?1 AND l.kind = 'albums' AND i.state = 'yes')",
        )
        .bind(import)
        .fetch_all(&self.db)
        .await?;
        let youtube_credits: HashMap<String, String> = if service == "youtube_music" {
            // A Takeout subscription can be any YouTube channel. A named
            // credit in YouTube Music history also makes it a music match.
            // Include earlier imports, since repeated plays are deduplicated.
            sqlx::query_scalar::<_, String>(
                "SELECT DISTINCT s.artist FROM imported_song s
                 WHERE s.account_id = ? AND s.service = 'youtube_music'
                   AND s.artist IS NOT NULL AND s.title IS NOT NULL
                   AND EXISTS (SELECT 1 FROM imported_play p
                               WHERE p.account_id = s.account_id AND p.song_id = s.id)
                 ORDER BY s.artist",
            )
            .bind(account)
            .fetch_all(&self.db)
            .await?
            .into_iter()
            .map(|name| names::clean_artist(&name))
            .filter(|name| !name.is_empty())
            .map(|name| (name.to_lowercase(), name))
            .collect()
        } else {
            HashMap::new()
        };
        let items: Vec<(i64, String)> = sqlx::query_as(
            "SELECT position, artist FROM imported_list_item
             WHERE list_id = ? AND state = 'waiting' AND artist IS NOT NULL
             ORDER BY position",
        )
        .bind(list)
        .fetch_all(&self.db)
        .await?;
        for (position, name) in items {
            let mut artist: Option<Uuid> = credited
                .iter()
                .find(|(_, theirs)| names::key(theirs) == names::key(&name))
                .map(|(id, _)| *id);
            if artist.is_none()
                && let Some((_, mbid)) = known.iter().find(|(theirs, _)| {
                    matching::artists_agree(&names::clean_artist(theirs), &name)
                })
            {
                artist = self.artist_of(*mbid).await?;
            }
            if artist.is_none()
                && let Some(credit) =
                    youtube_credits.get(&names::clean_artist(&name).to_lowercase())
            {
                let mut tx = self.db.begin_with("BEGIN IMMEDIATE").await?;
                artist = Some(resolve_artist(&mut tx, credit, None).await?);
                tx.commit().await?;
            }
            if let Some(artist) = artist {
                library::follow(&self.db, account, artist).await?;
            }
            sqlx::query(
                "UPDATE imported_list_item SET state = ?, found = ?
                 WHERE list_id = ? AND position = ?",
            )
            .bind(if artist.is_some() { "yes" } else { "no" })
            .bind(artist)
            .bind(list)
            .bind(position)
            .execute(&self.db)
            .await?;
        }
        Ok(())
    }

    /// The catalog's artist for a MusicBrainz artist, brought in from
    /// MusicBrainz if the catalog lacks them.
    async fn artist_of(&self, mbid: Uuid) -> Result<Option<Uuid>, WorkError> {
        let known = store::artist_id_by_musicbrainz_id(&self.db, mbid).await?;
        if known.is_some() {
            return Ok(known);
        }
        self.pace().await;
        let Some(artist) = or_nothing(self.musicbrainz.artist(mbid).await)? else {
            return Ok(None);
        };
        let mut conn = self.db.acquire().await?;
        let id = store::upsert_artist(
            &mut conn,
            &store::ArtistInput {
                musicbrainz_id: artist.id,
                name: &artist.name,
                sort_name: &artist.sort_name,
                disambiguation: artist.disambiguation.as_deref().filter(|d| !d.is_empty()),
            },
        )
        .await?;
        Ok(Some(id))
    }
}

/// What MusicBrainz answered, or `None` where it has nothing to say to the
/// question (no such thing, or a question it cannot read), which is no
/// reason to stop. That it cannot be reached, or is too busy, is.
fn or_nothing<T>(answer: Result<T, musicbrainz::Error>) -> Result<Option<T>, WorkError> {
    match answer {
        Ok(answer) => Ok(Some(answer)),
        Err(error @ (musicbrainz::Error::Busy | musicbrainz::Error::Transport(_))) => {
            Err(error.into())
        }
        Err(error) => {
            tracing::debug!(%error, "MusicBrainz had no answer for something an import names");
            Ok(None)
        }
    }
}

/// A page with the one song on it, as a link to that song would be read.
fn one_song(address: &str, video: &str, named: &Named, duration_ms: Option<i64>) -> LinkPreview {
    LinkPreview {
        url: address.to_owned(),
        title: named.title.clone(),
        artist: named.artist.clone(),
        kind: "Single".to_owned(),
        year: None,
        picture: None,
        tracks: vec![LinkTrack {
            position: 1,
            title: named.title.clone(),
            artist: named.artist.clone(),
            duration_ms,
            source: video.to_owned(),
            picture: None,
        }],
        is_list: false,
    }
}

/// The catalog's track that is the YouTube video: one that came from it as
/// a link's song does, or one whose audio was fetched from it.
async fn track_of_video(db: &SqlitePool, video: &str) -> sqlx::Result<Option<Uuid>> {
    let from_it = {
        let mut conn = db.acquire().await?;
        store::track_by_source(&mut conn, video).await?
    };
    if from_it.is_some() {
        return Ok(from_it);
    }
    sqlx::query_scalar("SELECT track_id FROM rendition WHERE origin = ? LIMIT 1")
        .bind(video)
        .fetch_optional(db)
        .await
}

/// The catalog's own track for the song named, if it has one: with its
/// title, credited to its artist, and as long where both lengths are
/// known. One MusicBrainz knows before one it does not.
async fn catalog_track(db: &SqlitePool, named: &Named) -> sqlx::Result<Option<Uuid>> {
    let first = matching::first_named(&named.artist);
    if names::key(first).is_empty() {
        return Ok(None);
    }
    let tracks: Vec<(Uuid, String, Option<i64>, String, String, bool)> = sqlx::query_as(
        "SELECT t.id, t.title, t.duration_ms, a.name, ta.credited_name,
                t.mb_recording_id IS NOT NULL
         FROM track t
         JOIN track_artist ta ON ta.track_id = t.id
         JOIN artist a ON a.id = ta.artist_id
         WHERE a.name = ?1 COLLATE NOCASE OR a.name = ?2 COLLATE NOCASE
            OR ta.credited_name = ?1 COLLATE NOCASE OR ta.credited_name = ?2 COLLATE NOCASE
         ORDER BY t.id",
    )
    .bind(&named.artist)
    .bind(first)
    .fetch_all(db)
    .await?;
    Ok(tracks
        .into_iter()
        .filter(|(_, title, duration_ms, artist, credited, _)| {
            matching::is_track(named, title, artist, *duration_ms)
                || matching::is_track(named, title, credited, *duration_ms)
        })
        .min_by_key(|(_, _, _, _, _, on_musicbrainz)| !on_musicbrainz)
        .map(|(id, ..)| id))
}

/// The catalog's album so titled by that artist, if it has one.
async fn catalog_album(db: &SqlitePool, title: &str, artist: &str) -> sqlx::Result<Option<Uuid>> {
    let first = matching::first_named(artist);
    let albums: Vec<(Uuid, String, String)> = sqlx::query_as(
        "SELECT al.id, al.title, a.name
         FROM album al
         JOIN album_artist aa ON aa.album_id = al.id
         JOIN artist a ON a.id = aa.artist_id
         WHERE a.name = ?1 COLLATE NOCASE OR a.name = ?2 COLLATE NOCASE
         ORDER BY al.id",
    )
    .bind(artist)
    .bind(first)
    .fetch_all(db)
    .await?;
    let ours = matching::told_album(title);
    Ok(albums
        .into_iter()
        .find(|(_, theirs, by)| {
            !ours.is_empty()
                && matching::told_album(theirs) == ours
                && matching::artists_agree(artist, by)
        })
        .map(|(id, ..)| id))
}

/// A catalog track's MusicBrainz recording, and the MusicBrainz ID of the
/// artist credited on it that `by` names, where it has them.
async fn ids_of_track(
    db: &SqlitePool,
    track: Uuid,
    by: Option<&str>,
) -> sqlx::Result<(Option<Uuid>, Option<Uuid>)> {
    let recording: Option<Uuid> =
        sqlx::query_scalar("SELECT mb_recording_id FROM track WHERE id = ?")
            .bind(track)
            .fetch_optional(db)
            .await?
            .flatten();
    let credits: Vec<(String, String, Option<Uuid>)> = sqlx::query_as(
        "SELECT a.name, ta.credited_name, a.mb_artist_id
         FROM track_artist ta JOIN artist a ON a.id = ta.artist_id
         WHERE ta.track_id = ? ORDER BY ta.position",
    )
    .bind(track)
    .fetch_all(db)
    .await?;
    let artist = by.and_then(|by| {
        credits
            .iter()
            .find(|(name, credited, _)| {
                matching::artists_agree(by, name) || matching::artists_agree(by, credited)
            })
            .and_then(|(_, _, mbid)| *mbid)
    });
    Ok((recording, artist))
}
