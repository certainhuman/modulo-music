//! Pictures of albums and artists.
//!
//! Album covers come from the Cover Art Archive, by MusicBrainz release
//! group or edition, or from the music folder: a `cover.jpg` beside the
//! files, or a picture inside one. Artist photos come from Wikimedia
//! Commons: the "image" of the artist's Wikidata entry, which MusicBrainz
//! links to, or else the freely licensed picture that leads the artist's
//! Wikipedia article. Their licenses ask for their authors to be named, so
//! each carries a credit.
//!
//! Each picture is fetched once, kept in the data folder's `art/` folder
//! and served from there. That none could be found is remembered too, and
//! asked about again after a month. A failure to reach a service is
//! remembered for a few minutes, so a screen full of covers does not ask
//! again for each.
//!
//! The Cover Art Archive and Commons make pictures in the sizes asked for.
//! An album's own picture is kept as it was found, and made smaller for
//! each size asked for (see `resize`), so a small cover is not a download
//! of a large one.

use std::collections::HashMap;
use std::future::Future;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, PoisonError, RwLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use reqwest::header::USER_AGENT;
use reqwest::{StatusCode, Url};
use serde_json::Value;
use sqlx::SqlitePool;
use tokio::sync::{OnceCell, Semaphore};
use uuid::Uuid;

use crate::catalog::store;
use crate::contact::UserAgent;
use crate::local::{self, LocalLibrary};
use crate::musicbrainz::{self, MusicBrainz};

mod resize;

/// What could not be found is asked about again after this long.
const RETRY_MISSING_AFTER: Duration = Duration::from_secs(30 * 24 * 60 * 60);
/// What could not be reached is not asked again for this long.
const RETRY_FAILED_AFTER: Duration = Duration::from_secs(5 * 60);
/// Requests to the Cover Art Archive at once. It sets no rate limit but
/// can answer 503.
const COVER_ART_AT_ONCE: usize = 4;
/// Wikimedia asks for no more than two at once.
const WIKIMEDIA_AT_ONCE: usize = 2;
/// Artist lookups waiting in MusicBrainz's one-a-second queue at once, so
/// photos never hold up searches for long.
const ARTIST_LOOKUPS_AT_ONCE: usize = 1;
/// Own pictures made smaller at once. A large one takes a moment and much
/// memory to decode.
const RESIZES_AT_ONCE: usize = 2;
const REQUEST_LIMIT: Duration = Duration::from_secs(20);
/// Pictures larger than this are not kept.
const LARGEST: usize = 15 * 1024 * 1024;
/// File names a music folder's cover goes by, without extension.
const FOLDER_COVERS: [&str; 4] = ["cover", "folder", "front", "album"];
const FOLDER_COVER_EXTENSIONS: [&str; 3] = ["jpg", "jpeg", "png"];

/// The sizes pictures come in, by width.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Size {
    Small,
    Medium,
    Large,
}

impl Size {
    /// The smallest size at least `pixels` wide; medium if not said.
    pub fn at_least(pixels: Option<u32>) -> Self {
        match pixels {
            None => Self::Medium,
            Some(pixels) if pixels <= 250 => Self::Small,
            Some(pixels) if pixels <= 500 => Self::Medium,
            Some(_) => Self::Large,
        }
    }

    /// As the Cover Art Archive makes them.
    fn cover_art(self) -> u32 {
        match self {
            Self::Small => 250,
            Self::Medium => 500,
            Self::Large => 1200,
        }
    }

    /// As Wikimedia makes them: only some widths are served.
    fn commons(self) -> u32 {
        match self {
            Self::Small => 250,
            Self::Medium => 500,
            Self::Large => 960,
        }
    }
}

/// Where the Cover Art Archive answers, unless the Administration page says
/// otherwise.
pub const COVER_ART_ARCHIVE: &str = "https://coverartarchive.org/";

/// Where pictures are asked for: the real services, or stand-ins in tests.
#[derive(Debug, Clone)]
pub struct Services {
    pub cover_art: Url,
    pub wikidata: Url,
    pub commons: Url,
    /// Every Wikipedia, in place of each language's own. `None` asks the
    /// one an article is on.
    pub wikipedia: Option<Url>,
}

impl Default for Services {
    fn default() -> Self {
        Self {
            cover_art: Url::parse(COVER_ART_ARCHIVE).expect("a fixed address"),
            wikidata: Url::parse("https://www.wikidata.org/").expect("a fixed address"),
            commons: Url::parse("https://commons.wikimedia.org/").expect("a fixed address"),
            wikipedia: None,
        }
    }
}

/// A picture kept in the art folder, ready to serve.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Picture {
    pub path: PathBuf,
    pub mime_type: String,
    /// Who to thank, where the license asks for it.
    pub credit: Option<String>,
}

/// A picture just fetched.
struct Fetched {
    data: Vec<u8>,
    mime_type: &'static str,
    credit: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
enum Kind {
    ReleaseGroup,
    Release,
    Album,
    Artist,
}

impl Kind {
    fn as_str(self) -> &'static str {
        match self {
            Self::ReleaseGroup => "release_group",
            Self::Release => "release",
            Self::Album => "album",
            Self::Artist => "artist",
        }
    }
}

type Key = (Kind, Uuid, u32);
/// An `artwork` row: file, media type, credit, when it was fetched, and
/// when it was last served.
type Row = (
    Option<String>,
    Option<String>,
    Option<String>,
    i64,
    Option<i64>,
);

/// How stale `artwork.used_at` may get before it is written again: a
/// picture served all day is written once.
const USED_AT_EVERY: i64 = 24 * 60 * 60;
type Lookup = Arc<OnceCell<Result<Option<Picture>, String>>>;

fn unix_now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |since| since.as_secs() as i64)
}

fn lock<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Finds, keeps and hands out pictures.
pub struct Art {
    db: SqlitePool,
    folder: PathBuf,
    http: reqwest::Client,
    /// Sent with each request, so a new contact is sent at once.
    user_agent: UserAgent,
    services: Services,
    /// Where the Cover Art Archive answers, or `None` while it is turned
    /// off on the Administration page.
    cover_art_archive: RwLock<Option<Url>>,
    /// Whether Wikimedia is asked for artists' photos.
    wikimedia_on: AtomicBool,
    musicbrainz: Arc<MusicBrainz>,
    local: Option<Arc<LocalLibrary>>,
    cover_art: Semaphore,
    wikimedia: Semaphore,
    artist_lookups: Semaphore,
    resizes: Semaphore,
    /// Lookups under way, so several asking for one picture share one.
    looking: Mutex<HashMap<Key, Lookup>>,
    /// Why lookups failed lately, and when.
    failed: Mutex<HashMap<Key, (String, Instant)>>,
}

impl Art {
    /// `user_agent` names the server and how to reach whoever runs it, as
    /// Wikimedia asks of everyone using its services.
    pub fn new(
        db: SqlitePool,
        folder: PathBuf,
        user_agent: impl Into<UserAgent>,
        musicbrainz: Arc<MusicBrainz>,
        local: Option<Arc<LocalLibrary>>,
        services: Services,
    ) -> Self {
        Self {
            db,
            folder,
            http: reqwest::Client::builder()
                .timeout(REQUEST_LIMIT)
                .build()
                .expect("a plain client can be built"),
            user_agent: user_agent.into(),
            cover_art_archive: RwLock::new(Some(services.cover_art.clone())),
            wikimedia_on: AtomicBool::new(true),
            services,
            musicbrainz,
            local,
            cover_art: Semaphore::new(COVER_ART_AT_ONCE),
            wikimedia: Semaphore::new(WIKIMEDIA_AT_ONCE),
            artist_lookups: Semaphore::new(ARTIST_LOOKUPS_AT_ONCE),
            resizes: Semaphore::new(RESIZES_AT_ONCE),
            looking: Mutex::new(HashMap::new()),
            failed: Mutex::new(HashMap::new()),
        }
    }

    /// Asks the Cover Art Archive at `at` from now on; or, with `None`,
    /// asks it nothing, and shows only the covers already kept.
    pub fn use_cover_art_archive(&self, at: Option<Url>) {
        *self
            .cover_art_archive
            .write()
            .unwrap_or_else(PoisonError::into_inner) = at;
        lock(&self.failed).clear();
    }

    /// Whether Wikimedia is asked for artists' photos from now on. Off,
    /// only the photos already kept are shown.
    pub fn use_wikimedia(&self, on: bool) {
        self.wikimedia_on.store(on, Ordering::Relaxed);
        lock(&self.failed).clear();
    }

    fn cover_art_archive(&self) -> Option<Url> {
        self.cover_art_archive
            .read()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    /// Whether Wikidata answers, as it is asked for an artist's photo.
    pub async fn check_wikimedia(&self) -> Result<(), String> {
        // Radiohead.
        self.wikidata_image("Q44190").await.map(|_| ())
    }

    /// What is kept for `key`, without looking for it anywhere.
    async fn only_kept(&self, key: Key) -> Result<Option<Picture>, String> {
        Ok(self.kept(key).await?.flatten())
    }

    /// The cover of a MusicBrainz release group: the one the Cover Art
    /// Archive picks for it.
    pub async fn release_group(&self, mbid: Uuid, size: Size) -> Result<Option<Picture>, String> {
        let px = size.cover_art();
        let key = (Kind::ReleaseGroup, mbid, px);
        let Some(archive) = self.cover_art_archive() else {
            return self.only_kept(key).await;
        };
        self.kept_or(key, || {
            self.fetch_cover_art(archive, "release-group", mbid, px)
        })
        .await
    }

    /// The cover of a catalog album: its release group's, or its edition's,
    /// or failing those the music folder's own. `None` for an album the
    /// catalog does not have, or that has no cover anywhere.
    pub async fn album(&self, id: Uuid, size: Size) -> Result<Option<Picture>, String> {
        let row: Option<(Option<Uuid>, Option<Uuid>)> =
            sqlx::query_as("SELECT mb_release_group_id, mb_release_id FROM album WHERE id = ?")
                .bind(id)
                .fetch_optional(&self.db)
                .await
                .map_err(|error| error.to_string())?;
        let Some((release_group, release)) = row else {
            return Ok(None);
        };
        // A failure to reach the Cover Art Archive is only reported if the
        // music folder has nothing either.
        let mut failure = None;
        if let Some(release_group) = release_group {
            match self.release_group(release_group, size).await {
                Ok(Some(picture)) => return Ok(Some(picture)),
                Ok(None) => {}
                Err(error) => failure = Some(error),
            }
        }
        if let Some(release) = release {
            let key = (Kind::Release, release, size.cover_art());
            let found = match self.cover_art_archive() {
                Some(archive) => {
                    self.kept_or(key, || {
                        self.fetch_cover_art(archive, "release", release, key.2)
                    })
                    .await
                }
                None => self.only_kept(key).await,
            };
            match found {
                Ok(Some(picture)) => return Ok(Some(picture)),
                Ok(None) => {}
                Err(error) => failure = failure.or(Some(error)),
            }
        }
        match self.own(id, size.cover_art()).await? {
            Some(picture) => Ok(Some(picture)),
            None => failure.map_or(Ok(None), Err),
        }
    }

    /// An album's own picture, made to fit `px`: kept once as it was found,
    /// and once for each size asked for.
    async fn own(&self, id: Uuid, px: u32) -> Result<Option<Picture>, String> {
        let key = (Kind::Album, id, px);
        self.kept_or_found(key, || async move {
            match self
                .kept_or((Kind::Album, id, 0), || self.find_own(id))
                .await?
            {
                Some(found) => self.keep_fitted(key, found).await.map(Some),
                None => Ok(None),
            }
        })
        .await
    }

    /// Keeps `found`, an album's own picture as it was found, made to fit
    /// `key`'s size: a smaller copy, or `found` itself where that fits
    /// already or cannot be made smaller.
    async fn keep_fitted(&self, key: Key, found: Picture) -> Result<Picture, String> {
        let (_, id, px) = key;
        let data = tokio::fs::read(&found.path)
            .await
            .map_err(|error| format!("could not read a kept picture: {error}"))?;
        let resized = {
            let _permit = self
                .resizes
                .acquire()
                .await
                .map_err(|error| error.to_string())?;
            tokio::task::spawn_blocking(move || resize::fit(&data, px))
                .await
                .map_err(|error| error.to_string())?
        };
        let resized = resized.unwrap_or_else(|error| {
            tracing::warn!(
                %error,
                album = %id,
                "could not make a cover smaller, so it is sent whole"
            );
            None
        });
        match resized {
            Some(resized) => {
                let fetched = Fetched {
                    data: resized.data,
                    mime_type: resized.mime_type,
                    credit: found.credit,
                };
                let picture = self.keep(key, Some(fetched)).await?;
                Ok(picture.expect("a picture kept is one"))
            }
            None => {
                self.keep_as_found(key).await?;
                Ok(found)
            }
        }
    }

    /// Keeps the picture kept as found for `key`'s album as its picture at
    /// `key`'s size too: the same file.
    async fn keep_as_found(&self, (kind, id, size): Key) -> Result<(), String> {
        sqlx::query(
            "INSERT INTO artwork (kind, key, size, file, mime_type, credit, fetched_at) \
             SELECT kind, key, ?, file, mime_type, credit, ? FROM artwork \
             WHERE kind = ? AND key = ? AND size = 0 \
             ON CONFLICT (kind, key, size) DO UPDATE SET file = excluded.file, \
             mime_type = excluded.mime_type, credit = excluded.credit, \
             fetched_at = excluded.fetched_at",
        )
        .bind(i64::from(size))
        .bind(unix_now())
        .bind(kind.as_str())
        .bind(id)
        .execute(&self.db)
        .await
        .map_err(|error| error.to_string())?;
        Ok(())
    }

    /// Forgets what is kept of an album's cover, and that it had none, so
    /// that it is looked for afresh: in the Cover Art Archive, the music
    /// folder, and the page it came from. Files fetched again replace those
    /// kept; the album's own pictures, as found and made smaller, go at
    /// once, as one found afresh may not need every size made.
    pub async fn forget_album(&self, id: Uuid) -> Result<(), String> {
        let row: Option<(Option<Uuid>, Option<Uuid>)> =
            sqlx::query_as("SELECT mb_release_group_id, mb_release_id FROM album WHERE id = ?")
                .bind(id)
                .fetch_optional(&self.db)
                .await
                .map_err(|error| error.to_string())?;
        let (release_group, release) = row.unwrap_or_default();
        let own: Vec<String> = sqlx::query_scalar(
            "SELECT DISTINCT file FROM artwork \
             WHERE kind = ? AND key = ? AND file IS NOT NULL",
        )
        .bind(Kind::Album.as_str())
        .bind(id)
        .fetch_all(&self.db)
        .await
        .map_err(|error| error.to_string())?;
        let keys = [
            (Kind::Album, Some(id)),
            (Kind::ReleaseGroup, release_group),
            (Kind::Release, release),
        ];
        for (kind, key) in keys {
            let Some(key) = key else { continue };
            sqlx::query("DELETE FROM artwork WHERE kind = ? AND key = ?")
                .bind(kind.as_str())
                .bind(key)
                .execute(&self.db)
                .await
                .map_err(|error| error.to_string())?;
            lock(&self.failed).retain(|(failed_kind, failed_key, _), _| {
                (*failed_kind, *failed_key) != (kind, key)
            });
        }
        for file in own {
            match tokio::fs::remove_file(self.folder.join(&file)).await {
                Err(error) if error.kind() != std::io::ErrorKind::NotFound => {
                    tracing::debug!(%error, file, "could not remove a forgotten cover");
                }
                _ => {}
            }
        }
        Ok(())
    }

    /// Removes the pictures of catalog albums that are no longer there, with
    /// their files. Returns how many files went.
    pub async fn forget_gone_albums(&self) -> Result<usize, String> {
        let files: Vec<String> = sqlx::query_scalar(
            "SELECT DISTINCT file FROM artwork
             WHERE kind = 'album' AND file IS NOT NULL
               AND key NOT IN (SELECT id FROM album)",
        )
        .fetch_all(&self.db)
        .await
        .map_err(|error| error.to_string())?;
        sqlx::query(
            "DELETE FROM artwork WHERE kind = 'album' AND key NOT IN (SELECT id FROM album)",
        )
        .execute(&self.db)
        .await
        .map_err(|error| error.to_string())?;
        Ok(self.remove_files(&files).await)
    }

    /// Removes kept pictures nothing saved needs, least recently used
    /// first, until those left take no more than `budget` bytes. Pictures
    /// of albums in someone's library, or holding someone's favorite or
    /// playlist song, and of the artists of those or followed, are kept
    /// whatever their size. Returns how many files went, and their bytes.
    pub async fn trim(&self, budget: u64) -> Result<(usize, u64), String> {
        let rows: Vec<(String, Uuid, i64, String, i64)> = sqlx::query_as(
            "WITH saved_album AS (
                 SELECT album_id AS id FROM library_album
                 UNION SELECT album_id FROM collection_item WHERE album_id IS NOT NULL
                 UNION SELECT at.album_id FROM album_track at
                       JOIN favorite_track f ON f.track_id = at.track_id
                 UNION SELECT at.album_id FROM album_track at
                       JOIN playlist_entry e ON e.track_id = at.track_id
             ),
             saved_key AS (
                 SELECT 'album' AS kind, id AS key FROM saved_album
                 UNION SELECT 'release_group', a.mb_release_group_id FROM album a
                       WHERE a.id IN (SELECT id FROM saved_album)
                         AND a.mb_release_group_id IS NOT NULL
                 UNION SELECT 'release', a.mb_release_id FROM album a
                       WHERE a.id IN (SELECT id FROM saved_album) AND a.mb_release_id IS NOT NULL
                 UNION SELECT 'artist', ar.mb_artist_id FROM artist ar
                       WHERE ar.mb_artist_id IS NOT NULL
                         AND (ar.id IN (SELECT artist_id FROM library_artist)
                              OR ar.id IN (SELECT c.artist_id FROM album_artist c
                                           WHERE c.album_id IN (SELECT id FROM saved_album)))
             )
             SELECT kind, key, size, file, COALESCE(used_at, fetched_at) AS used
             FROM artwork w
             WHERE file IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM saved_key s WHERE s.kind = w.kind AND s.key = w.key)
             ORDER BY used DESC",
        )
        .fetch_all(&self.db)
        .await
        .map_err(|error| error.to_string())?;
        // Newest used first: what is past the budget, counting from there,
        // goes. Fitted sizes may share their file, which is counted once.
        let mut counted = std::collections::HashSet::new();
        let mut taken = 0u64;
        let mut going = Vec::new();
        for (kind, key, size, file, _) in rows {
            let bytes = if counted.insert(file.clone()) {
                tokio::fs::metadata(self.folder.join(&file))
                    .await
                    .map(|metadata| metadata.len())
                    .unwrap_or(0)
            } else {
                0
            };
            if taken + bytes <= budget && !going.iter().any(|(_, _, _, f, _)| f == &file) {
                taken += bytes;
            } else {
                going.push((kind, key, size, file, bytes));
            }
        }
        let mut freed = 0u64;
        let mut files = Vec::new();
        for (kind, key, size, file, bytes) in &going {
            sqlx::query("DELETE FROM artwork WHERE kind = ? AND key = ? AND size = ?")
                .bind(kind)
                .bind(key)
                .bind(size)
                .execute(&self.db)
                .await
                .map_err(|error| error.to_string())?;
            freed += bytes;
            files.push(file.clone());
        }
        // A file another size still uses stays.
        let mut unused = Vec::new();
        for file in files {
            let still: bool =
                sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM artwork WHERE file = ?)")
                    .bind(&file)
                    .fetch_one(&self.db)
                    .await
                    .map_err(|error| error.to_string())?;
            if !still {
                unused.push(file);
            }
        }
        let removed = self.remove_files(&unused).await;
        Ok((removed, freed))
    }

    async fn remove_files(&self, files: &[String]) -> usize {
        let mut removed = 0;
        for file in files {
            match tokio::fs::remove_file(self.folder.join(file)).await {
                Ok(()) => removed += 1,
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
                Err(error) => tracing::debug!(%error, file, "could not remove a picture"),
            }
        }
        removed
    }

    /// A photo of a MusicBrainz artist, from Wikimedia Commons, with its
    /// credit.
    pub async fn artist(&self, mbid: Uuid, size: Size) -> Result<Option<Picture>, String> {
        let px = size.commons();
        if !self.wikimedia_on.load(Ordering::Relaxed) {
            return self.only_kept((Kind::Artist, mbid, px)).await;
        }
        self.kept_or((Kind::Artist, mbid, px), || {
            self.fetch_from_commons(mbid, px)
        })
        .await
    }

    /// What is kept for `key`, or else what `fetch` finds, which is then
    /// kept.
    async fn kept_or<F, Fut>(&self, key: Key, fetch: F) -> Result<Option<Picture>, String>
    where
        F: FnOnce() -> Fut,
        Fut: Future<Output = Result<Option<Fetched>, String>>,
    {
        self.kept_or_found(key, || async move {
            let fetched = fetch().await?;
            self.keep(key, fetched).await
        })
        .await
    }

    /// What is kept for `key`, or else what `find` finds and keeps. Those
    /// asking for one picture at once share one lookup, and a failure is
    /// not tried again for a while.
    async fn kept_or_found<F, Fut>(&self, key: Key, find: F) -> Result<Option<Picture>, String>
    where
        F: FnOnce() -> Fut,
        Fut: Future<Output = Result<Option<Picture>, String>>,
    {
        if let Some(kept) = self.kept(key).await? {
            return Ok(kept);
        }
        if let Some((reason, at)) = lock(&self.failed).get(&key)
            && at.elapsed() < RETRY_FAILED_AFTER
        {
            return Err(reason.clone());
        }
        let lookup = Arc::clone(lock(&self.looking).entry(key).or_default());
        let result = lookup.get_or_init(find).await.clone();
        lock(&self.looking).remove(&key);
        if let Err(reason) = &result {
            let mut failed = lock(&self.failed);
            failed.retain(|_, (_, at)| at.elapsed() < RETRY_FAILED_AFTER);
            failed.insert(key, (reason.clone(), Instant::now()));
        }
        result
    }

    /// What is kept for `key`: `Some(Some(_))` for a picture,
    /// `Some(None)` for knowing lately that there is none, and `None` for
    /// not knowing.
    async fn kept(&self, (kind, id, size): Key) -> Result<Option<Option<Picture>>, String> {
        let row: Option<Row> = sqlx::query_as(
            "SELECT file, mime_type, credit, fetched_at, used_at FROM artwork \
             WHERE kind = ? AND key = ? AND size = ?",
        )
        .bind(kind.as_str())
        .bind(id)
        .bind(i64::from(size))
        .fetch_optional(&self.db)
        .await
        .map_err(|error| error.to_string())?;
        Ok(match row {
            Some((Some(file), mime_type, credit, fetched_at, used_at)) => {
                let path = self.folder.join(&file);
                // A file that has gone is fetched again.
                let found = path.is_file();
                let now = unix_now();
                if found && now - used_at.unwrap_or(fetched_at) >= USED_AT_EVERY {
                    // That it was used is only worth a write once a day.
                    let _ = sqlx::query(
                        "UPDATE artwork SET used_at = ? WHERE kind = ? AND key = ? AND size = ?",
                    )
                    .bind(now)
                    .bind(kind.as_str())
                    .bind(id)
                    .bind(i64::from(size))
                    .execute(&self.db)
                    .await;
                }
                found.then(|| {
                    Some(Picture {
                        path,
                        mime_type: mime_type.unwrap_or_else(|| "image/jpeg".to_owned()),
                        credit,
                    })
                })
            }
            Some((None, _, _, fetched_at, _))
                if unix_now() - fetched_at < RETRY_MISSING_AFTER.as_secs() as i64 =>
            {
                Some(None)
            }
            _ => None,
        })
    }

    /// Keeps what was fetched for `key`, or that there was nothing.
    async fn keep(
        &self,
        (kind, id, size): Key,
        fetched: Option<Fetched>,
    ) -> Result<Option<Picture>, String> {
        let picture = match fetched {
            Some(fetched) => {
                let extension = match fetched.mime_type {
                    "image/png" => "png",
                    "image/webp" => "webp",
                    "image/gif" => "gif",
                    _ => "jpg",
                };
                let file = format!("{}/{id}-{size}.{extension}", kind.as_str());
                let path = self.folder.join(&file);
                write_atomically(&path, &fetched.data)
                    .await
                    .map_err(|error| format!("could not keep a picture: {error}"))?;
                Some((
                    file,
                    Picture {
                        path,
                        mime_type: fetched.mime_type.to_owned(),
                        credit: fetched.credit,
                    },
                ))
            }
            None => None,
        };
        sqlx::query(
            "INSERT INTO artwork (kind, key, size, file, mime_type, credit, fetched_at) \
             VALUES (?, ?, ?, ?, ?, ?, ?) \
             ON CONFLICT (kind, key, size) DO UPDATE SET file = excluded.file, \
             mime_type = excluded.mime_type, credit = excluded.credit, \
             fetched_at = excluded.fetched_at",
        )
        .bind(kind.as_str())
        .bind(id)
        .bind(i64::from(size))
        .bind(picture.as_ref().map(|(file, _)| file.clone()))
        .bind(
            picture
                .as_ref()
                .map(|(_, picture)| picture.mime_type.clone()),
        )
        .bind(
            picture
                .as_ref()
                .and_then(|(_, picture)| picture.credit.clone()),
        )
        .bind(unix_now())
        .execute(&self.db)
        .await
        .map_err(|error| error.to_string())?;
        Ok(picture.map(|(_, picture)| picture))
    }

    /// A front cover from the Cover Art Archive. `what` is
    /// `release-group` or `release`.
    async fn fetch_cover_art(
        &self,
        archive: Url,
        what: &str,
        mbid: Uuid,
        px: u32,
    ) -> Result<Option<Fetched>, String> {
        let url = archive
            .join(&format!("{what}/{mbid}/front-{px}"))
            .map_err(|error| error.to_string())?;
        let _permit = self
            .cover_art
            .acquire()
            .await
            .map_err(|error| error.to_string())?;
        let mut wait = Duration::from_secs(1);
        for attempt in 0..3 {
            let response = self
                .http
                .get(url.clone())
                .header(USER_AGENT, self.user_agent.header())
                .send()
                .await
                .map_err(|_| "The Cover Art Archive could not be reached.".to_owned())?;
            match response.status() {
                status if status.is_success() => {
                    return Ok(picture_of(read_limited(response).await?, None));
                }
                // No such release, or no front cover chosen for it.
                StatusCode::NOT_FOUND | StatusCode::BAD_REQUEST => return Ok(None),
                StatusCode::SERVICE_UNAVAILABLE | StatusCode::TOO_MANY_REQUESTS if attempt < 2 => {
                    tokio::time::sleep(retry_after(&response).unwrap_or(wait)).await;
                    wait *= 2;
                }
                status => {
                    return Err(format!(
                        "The Cover Art Archive answered HTTP {}.",
                        status.as_u16()
                    ));
                }
            }
        }
        Err("The Cover Art Archive is busy.".to_owned())
    }

    /// A cover from the music folder: a `cover.jpg` or the like beside the
    /// album's files, or else a picture inside one of them.
    /// An album's own cover, for one without the Cover Art Archive's: from
    /// the music folder, or from the site a link brought it from.
    async fn find_own(&self, album: Uuid) -> Result<Option<Fetched>, String> {
        if let Some(found) = self.find_in_music_folder(album).await? {
            return Ok(Some(found));
        }
        let cover = store::album_cover_source(&self.db, album)
            .await
            .map_err(|error| error.to_string())?;
        match cover.as_deref().and_then(crate::links::picture_allowed) {
            Some(url) => Ok(self
                .download_picture(url)
                .await?
                .and_then(|data| picture_of(data, None))),
            None => Ok(None),
        }
    }

    /// A picture from one of the music sites, by its address: a song's
    /// thumbnail in search results. Not kept: browsers keep it a while.
    pub async fn remote(&self, address: &str) -> Result<Option<(Vec<u8>, String)>, String> {
        let Some(url) = crate::links::picture_allowed(address) else {
            return Ok(None);
        };
        Ok(self.download_picture(url).await?.and_then(|data| {
            let mime_type = modulo_core::picture::image_type(&data)?;
            Some((data, mime_type.to_owned()))
        }))
    }

    async fn download_picture(&self, url: Url) -> Result<Option<Vec<u8>>, String> {
        let response = self
            .http
            .get(url)
            .header(USER_AGENT, self.user_agent.header())
            .send()
            .await
            .map_err(|_| "The picture's site could not be reached.".to_owned())?;
        if response.status() == StatusCode::NOT_FOUND {
            return Ok(None);
        }
        if !response.status().is_success() {
            return Err(format!(
                "The picture's site answered HTTP {}.",
                response.status().as_u16()
            ));
        }
        read_limited(response).await.map(Some)
    }

    async fn find_in_music_folder(&self, album: Uuid) -> Result<Option<Fetched>, String> {
        let Some(library) = self.local.clone() else {
            return Ok(None);
        };
        let references: Vec<String> = sqlx::query_scalar(
            "SELECT r.provider_ref FROM rendition r \
             JOIN album_track at ON at.track_id = r.track_id \
             WHERE at.album_id = ? AND r.provider = ? \
             ORDER BY at.disc, at.position LIMIT 5",
        )
        .bind(album)
        .bind(local::PROVIDER)
        .fetch_all(&self.db)
        .await
        .map_err(|error| error.to_string())?;
        let files: Vec<PathBuf> = references
            .iter()
            .filter_map(|reference| library.path_of(reference))
            .collect();
        tokio::task::spawn_blocking(move || {
            files
                .first()
                .and_then(|file| folder_cover(file))
                .or_else(|| {
                    files.iter().find_map(|file| {
                        let picture = modulo_core::picture::front_cover(file).ok()??;
                        Some(Fetched {
                            data: picture.data,
                            mime_type: picture.mime_type,
                            credit: None,
                        })
                    })
                })
        })
        .await
        .map_err(|error| error.to_string())
    }

    /// A photo of an artist, as a file on Wikimedia Commons: the "image" of
    /// the Wikidata entry MusicBrainz names, or else the free picture that
    /// leads their Wikipedia article, as MusicBrainz or Wikidata links it.
    /// Many artists have an article with a photo and an entry without one.
    async fn fetch_from_commons(&self, artist: Uuid, px: u32) -> Result<Option<Fetched>, String> {
        let lookup = {
            let _permit = self
                .artist_lookups
                .acquire()
                .await
                .map_err(|error| error.to_string())?;
            match self.musicbrainz.artist(artist).await {
                Ok(lookup) => lookup,
                Err(musicbrainz::Error::NotFound) => return Ok(None),
                Err(error) => return Err(error.to_string()),
            }
        };
        let entity = lookup.wikidata();
        let articles = lookup.wikipedia();
        if entity.is_none() && articles.is_empty() {
            return Ok(None);
        }
        let _permit = self
            .wikimedia
            .acquire()
            .await
            .map_err(|error| error.to_string())?;

        let mut file = match entity {
            Some(entity) => self.wikidata_image(entity).await?,
            None => None,
        };
        if file.is_none() {
            let article = match (articles.first(), entity) {
                (Some(article), _) => Some((*article).to_owned()),
                (None, Some(entity)) => self.wikipedia_article_of(entity).await?,
                (None, None) => None,
            };
            if let Some(article) = article {
                file = self.wikipedia_lead_image(&article).await?;
            }
        }
        let Some(file) = file else {
            return Ok(None);
        };
        // Wikidata names files with spaces, Wikipedia with underscores.
        let file = file.replace('_', " ");

        let mut info = self
            .services
            .commons
            .join("w/api.php")
            .map_err(|e| e.to_string())?;
        info.query_pairs_mut()
            .append_pair("action", "query")
            .append_pair("prop", "imageinfo")
            .append_pair("iiprop", "url|extmetadata")
            .append_pair("iiurlwidth", &px.to_string())
            .append_pair("titles", &format!("File:{file}"))
            .append_pair("format", "json");
        let info = self.json(info, "Wikimedia Commons").await?;
        let Some(image) = info["query"]["pages"]
            .as_object()
            .and_then(|pages| pages.values().next())
            .map(|page| &page["imageinfo"][0])
        else {
            return Ok(None);
        };
        let Some(address) = image["thumburl"].as_str().or(image["url"].as_str()) else {
            return Ok(None);
        };
        let address = Url::parse(address).map_err(|error| error.to_string())?;
        if !self.is_wikimedia(&address) {
            return Err("Wikimedia Commons gave an address elsewhere.".to_owned());
        }
        let response = self
            .http
            .get(address)
            .header(USER_AGENT, self.user_agent.header())
            .send()
            .await
            .map_err(|_| "Wikimedia Commons could not be reached.".to_owned())?;
        if !response.status().is_success() {
            return Err(format!(
                "Wikimedia Commons answered HTTP {}.",
                response.status().as_u16()
            ));
        }
        let metadata = &image["extmetadata"];
        let author = metadata["Artist"]["value"].as_str().map(plain_text);
        let license = metadata["LicenseShortName"]["value"]
            .as_str()
            .map(plain_text);
        let credit = match (
            author.filter(|a| !a.is_empty()),
            license.filter(|l| !l.is_empty()),
        ) {
            (Some(author), Some(license)) => {
                format!("Photo: {author}, {license}, via Wikimedia Commons")
            }
            (Some(author), None) => format!("Photo: {author}, via Wikimedia Commons"),
            (None, Some(license)) => format!("Photo: {license}, via Wikimedia Commons"),
            (None, None) => "Photo via Wikimedia Commons".to_owned(),
        };
        Ok(picture_of(read_limited(response).await?, Some(credit)))
    }

    /// The file Wikidata gives as the entity's "image" (P18), if any.
    async fn wikidata_image(&self, entity: &str) -> Result<Option<String>, String> {
        let mut claims = self
            .services
            .wikidata
            .join("w/api.php")
            .map_err(|e| e.to_string())?;
        claims
            .query_pairs_mut()
            .append_pair("action", "wbgetclaims")
            .append_pair("entity", entity)
            .append_pair("property", "P18")
            .append_pair("format", "json");
        let claims = self.json(claims, "Wikidata").await?;
        Ok(claims["claims"]["P18"][0]["mainsnak"]["datavalue"]["value"]
            .as_str()
            .map(str::to_owned))
    }

    /// The English Wikipedia article on the entity, as Wikidata links it.
    async fn wikipedia_article_of(&self, entity: &str) -> Result<Option<String>, String> {
        let mut links = self
            .services
            .wikidata
            .join("w/api.php")
            .map_err(|e| e.to_string())?;
        links
            .query_pairs_mut()
            .append_pair("action", "wbgetentities")
            .append_pair("ids", entity)
            .append_pair("props", "sitelinks/urls")
            .append_pair("sitefilter", "enwiki")
            .append_pair("format", "json");
        let links = self.json(links, "Wikidata").await?;
        Ok(links["entities"][entity]["sitelinks"]["enwiki"]["url"]
            .as_str()
            .map(str::to_owned))
    }

    /// The file of the picture that leads a Wikipedia article, if it is
    /// freely licensed, as only those are on Commons with a credit to give.
    async fn wikipedia_lead_image(&self, article: &str) -> Result<Option<String>, String> {
        let Ok(article) = Url::parse(article) else {
            return Ok(None);
        };
        let host = article.host_str().unwrap_or_default();
        let Some(title) = article
            .path()
            .strip_prefix("/wiki/")
            .and_then(percent_decoded)
            .filter(|title| !title.is_empty())
        else {
            return Ok(None);
        };
        let mut api = match &self.services.wikipedia {
            Some(stand_in) => stand_in.join("w/api.php").map_err(|e| e.to_string())?,
            None if host.ends_with(".wikipedia.org") => {
                Url::parse(&format!("https://{host}/w/api.php")).map_err(|e| e.to_string())?
            }
            None => return Ok(None),
        };
        api.query_pairs_mut()
            .append_pair("action", "query")
            .append_pair("prop", "pageimages")
            .append_pair("piprop", "name")
            .append_pair("pilicense", "free")
            .append_pair("redirects", "1")
            .append_pair("titles", &title)
            .append_pair("format", "json")
            .append_pair("formatversion", "2");
        let pages = self.json(api, "Wikipedia").await?;
        Ok(pages["query"]["pages"][0]["pageimage"]
            .as_str()
            .map(str::to_owned))
    }

    async fn json(&self, url: Url, service: &str) -> Result<Value, String> {
        let response = self
            .http
            .get(url)
            .header(USER_AGENT, self.user_agent.header())
            .send()
            .await
            .map_err(|_| format!("{service} could not be reached."))?;
        if !response.status().is_success() {
            return Err(format!(
                "{service} answered HTTP {}.",
                response.status().as_u16()
            ));
        }
        response
            .json()
            .await
            .map_err(|_| format!("{service}'s answer was not understood."))
    }

    /// Whether `url` is one of Wikimedia's, or the stand-in for Commons.
    fn is_wikimedia(&self, url: &Url) -> bool {
        let host = url.host_str().unwrap_or_default();
        host == self.services.commons.host_str().unwrap_or_default()
            || host == "wikimedia.org"
            || host.ends_with(".wikimedia.org")
    }
}

/// A `cover.jpg` or the like in the folder `file` is in.
/// A path segment with its `%XX` escapes undone, as an article's title.
fn percent_decoded(text: &str) -> Option<String> {
    let bytes = text.as_bytes();
    let mut decoded = Vec::with_capacity(bytes.len());
    let mut at = 0;
    while at < bytes.len() {
        if bytes[at] == b'%' {
            let hex = text.get(at + 1..at + 3)?;
            decoded.push(u8::from_str_radix(hex, 16).ok()?);
            at += 3;
        } else {
            decoded.push(bytes[at]);
            at += 1;
        }
    }
    String::from_utf8(decoded).ok()
}

fn folder_cover(file: &Path) -> Option<Fetched> {
    let folder = file.parent()?;
    let entries = std::fs::read_dir(folder).ok()?;
    let mut found: Vec<PathBuf> = entries
        .filter_map(Result::ok)
        .map(|entry| entry.path())
        .filter(|path| {
            let stem = path
                .file_stem()
                .and_then(|stem| stem.to_str())
                .unwrap_or_default()
                .to_lowercase();
            let extension = path
                .extension()
                .and_then(|extension| extension.to_str())
                .unwrap_or_default()
                .to_lowercase();
            FOLDER_COVERS.contains(&stem.as_str())
                && FOLDER_COVER_EXTENSIONS.contains(&extension.as_str())
        })
        .collect();
    // In the order of FOLDER_COVERS, so "cover" wins over "album".
    found.sort_by_key(|path| {
        let stem = path
            .file_stem()
            .and_then(|stem| stem.to_str())
            .unwrap_or_default()
            .to_lowercase();
        FOLDER_COVERS.iter().position(|name| *name == stem)
    });
    found.into_iter().find_map(|path| {
        let data = std::fs::read(path).ok()?;
        (data.len() <= LARGEST).then_some(())?;
        picture_of(data, None)
    })
}

/// The picture in `data`, if it is one of the kinds every platform shows.
fn picture_of(data: Vec<u8>, credit: Option<String>) -> Option<Fetched> {
    let mime_type = modulo_core::picture::image_type(&data)?;
    Some(Fetched {
        data,
        mime_type,
        credit,
    })
}

async fn read_limited(response: reqwest::Response) -> Result<Vec<u8>, String> {
    if response
        .content_length()
        .is_some_and(|length| length as usize > LARGEST)
    {
        return Err("The picture is too large to keep.".to_owned());
    }
    let data = response
        .bytes()
        .await
        .map_err(|_| "The picture could not be read.".to_owned())?;
    if data.len() > LARGEST {
        return Err("The picture is too large to keep.".to_owned());
    }
    Ok(data.to_vec())
}

fn retry_after(response: &reqwest::Response) -> Option<Duration> {
    let seconds: u64 = response
        .headers()
        .get(reqwest::header::RETRY_AFTER)?
        .to_str()
        .ok()?
        .trim()
        .parse()
        .ok()?;
    Some(Duration::from_secs(seconds.min(10)))
}

/// Writes `data` to `path` so that nobody ever reads half of it.
async fn write_atomically(path: &Path, data: &[u8]) -> std::io::Result<()> {
    if let Some(folder) = path.parent() {
        tokio::fs::create_dir_all(folder).await?;
    }
    let part = path.with_extension("part");
    tokio::fs::write(&part, data).await?;
    tokio::fs::rename(&part, path).await
}

/// Text from Commons' metadata, which comes as HTML: without its tags, and
/// with the few character references it uses.
fn plain_text(html: &str) -> String {
    let mut text = String::with_capacity(html.len());
    let mut in_tag = false;
    for character in html.chars() {
        match character {
            '<' => in_tag = true,
            '>' => in_tag = false,
            _ if !in_tag => text.push(character),
            _ => {}
        }
    }
    let text = text
        .replace("&amp;", "&")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&nbsp;", " ");
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sizes_are_the_smallest_big_enough() {
        assert_eq!(Size::at_least(None), Size::Medium);
        assert_eq!(Size::at_least(Some(48)), Size::Small);
        assert_eq!(Size::at_least(Some(250)), Size::Small);
        assert_eq!(Size::at_least(Some(251)), Size::Medium);
        assert_eq!(Size::at_least(Some(900)), Size::Large);
        assert_eq!(Size::Large.cover_art(), 1200);
        assert_eq!(Size::Large.commons(), 960);
    }

    #[test]
    fn credits_are_plain_text() {
        assert_eq!(
            plain_text(
                r#"<a rel="nofollow" class="external text" href="https://www.flickr.com/photos/raph_ph/">Raph_PH</a>"#
            ),
            "Raph_PH"
        );
        assert_eq!(
            plain_text("Tom &amp; Jerry\n <b>Smith</b>"),
            "Tom & Jerry Smith"
        );
    }
}
