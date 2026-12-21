//! The local-files provider: audio files in a folder on the server.
//!
//! A scan walks the music folder and makes the catalog's `local` renditions
//! mirror it. Each new or changed file is read, matched to a catalog track by
//! its tags, and recorded as a rendition; renditions whose file has gone are
//! removed. Scanning never contacts MusicBrainz, so it works offline, but
//! MusicBrainz IDs found in tags are used and kept.

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use modulo_core::file::{AudioFile, read_audio_file};
use serde::Serialize;
use sqlx::SqlitePool;
use tokio::sync::Notify;
use walkdir::WalkDir;

use crate::catalog::resolve::{
    AlbumDescription, TrackDescription, resolve_retagged, resolve_track,
};
use crate::catalog::store::{self, RenditionInput};
use crate::locks::lock;
use crate::storage::path_under;
use crate::time::{ms_of, unix_secs};

/// Provider key of renditions that are files in the music folder.
pub const PROVIDER: &str = "local";

/// File extensions that are read as audio. Anything else is ignored.
const AUDIO_EXTENSIONS: &[&str] = &[
    "aac", "aif", "aiff", "ape", "flac", "m4a", "mp3", "mp4", "mpc", "oga", "ogg", "opus", "wav",
    "wv",
];
const UNKNOWN_ARTIST: &str = "Unknown Artist";
/// How many per-file failures a report lists in full.
const MAX_LISTED_FAILURES: usize = 100;

pub struct LocalLibrary {
    root: PathBuf,
    db: SqlitePool,
    running: AtomicBool,
    /// Files the server is putting into the folder this moment, which a
    /// scan leaves to it.
    arriving: Mutex<HashSet<String>>,
    last: Mutex<LastScan>,
    /// Signaled after each scan that recorded something.
    changed: OnceLock<Arc<Notify>>,
    /// Told when a scan found new files, whose albums go in everyone's
    /// library.
    devices: OnceLock<Arc<crate::devices::Devices>>,
}

#[derive(Default)]
struct LastScan {
    report: Option<ScanReport>,
    error: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ScanStatus {
    pub running: bool,
    /// The most recent scan that completed, if any.
    pub last_scan: Option<ScanReport>,
    /// Why the most recent scan stopped early, if it did.
    pub last_error: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize)]
pub struct ScanReport {
    /// Unix seconds.
    pub started_at: i64,
    pub finished_at: i64,
    /// Audio files found in the folder.
    pub files: u32,
    pub added: u32,
    /// Files that changed since the previous scan and were read again.
    pub updated: u32,
    pub unchanged: u32,
    /// Files that were recorded before and are gone now.
    pub removed: u32,
    /// Files and folders that could not be read.
    pub failed: u32,
    /// The first failures in detail.
    pub failures: Vec<ScanFailure>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ScanFailure {
    pub path: String,
    pub error: String,
}

#[derive(Debug, thiserror::Error)]
pub enum ScanError {
    #[error("a scan is already running")]
    AlreadyRunning,
    #[error("could not read the music folder {}: {source}", path.display())]
    Root {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
    #[error(transparent)]
    Database(#[from] sqlx::Error),
    #[error("the scan was interrupted: {0}")]
    Interrupted(#[from] tokio::task::JoinError),
}

/// Marks a scan as running for as long as it is alive, so the flag is cleared
/// even if the scan panics.
struct Claim<'a>(&'a AtomicBool);

impl Drop for Claim<'_> {
    fn drop(&mut self) {
        self.0.store(false, Ordering::SeqCst);
    }
}

impl LocalLibrary {
    pub fn new(root: PathBuf, db: SqlitePool) -> Self {
        Self {
            root,
            db,
            running: AtomicBool::new(false),
            arriving: Mutex::new(HashSet::new()),
            last: Mutex::new(LastScan::default()),
            changed: OnceLock::new(),
            devices: OnceLock::new(),
        }
    }

    /// Has every account's devices told when a scan puts albums in their
    /// libraries. Only the first call counts.
    pub fn tell(&self, devices: Arc<crate::devices::Devices>) {
        let _ = self.devices.set(devices);
    }

    /// Has `notify` signaled after each scan that added or changed a
    /// rendition. Only the first call counts.
    pub fn notify_changes(&self, notify: Arc<Notify>) {
        let _ = self.changed.set(notify);
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    pub fn status(&self) -> ScanStatus {
        let last = lock(&self.last);
        ScanStatus {
            running: self.running.load(Ordering::SeqCst),
            last_scan: last.report.clone(),
            last_error: last.error.clone(),
        }
    }

    /// Starts a scan in the background. Returns `false`, starting nothing,
    /// if one is already running.
    pub fn start_scan(self: &Arc<Self>) -> bool {
        if self.running.swap(true, Ordering::SeqCst) {
            return false;
        }
        let library = Arc::clone(self);
        tokio::spawn(async move {
            let _ = library.scan_claimed().await;
        });
        true
    }

    /// Scans now and waits for the result.
    pub async fn scan(&self) -> Result<ScanReport, ScanError> {
        if self.running.swap(true, Ordering::SeqCst) {
            return Err(ScanError::AlreadyRunning);
        }
        self.scan_claimed().await
    }

    /// Tells every account's devices that their libraries changed, as when
    /// a scan found new files.
    async fn tell_albums_found(&self) {
        let Some(devices) = self.devices.get() else {
            return;
        };
        let everyone: sqlx::Result<Vec<uuid::Uuid>> = sqlx::query_scalar("SELECT id FROM account")
            .fetch_all(&self.db)
            .await;
        match everyone {
            Ok(everyone) => devices.changed(everyone, None, crate::devices::Change::Library),
            Err(error) => tracing::warn!(%error, "could not tell of albums found"),
        }
    }

    /// Runs a scan whose `running` flag the caller has already set.
    async fn scan_claimed(&self) -> Result<ScanReport, ScanError> {
        let _claim = Claim(&self.running);
        tracing::info!(folder = %self.root.display(), "scanning music folder");
        let result = self.run().await;
        if let Ok(report) = &result
            && report.added > 0
        {
            self.tell_albums_found().await;
        }

        let mut last = lock(&self.last);
        match &result {
            Ok(report) => {
                tracing::info!(
                    files = report.files,
                    added = report.added,
                    updated = report.updated,
                    removed = report.removed,
                    failed = report.failed,
                    "music folder scan finished"
                );
                last.report = Some(report.clone());
                last.error = None;
                if report.added + report.updated > 0
                    && let Some(changed) = self.changed.get()
                {
                    changed.notify_one();
                }
            }
            Err(error) => {
                tracing::error!(%error, "music folder scan stopped early");
                last.error = Some(error.to_string());
            }
        }
        result
    }

    async fn run(&self) -> Result<ScanReport, ScanError> {
        let mut report = ScanReport {
            started_at: unix_secs(),
            ..ScanReport::default()
        };

        let root = self.root.clone();
        let (found, unreadable) = tokio::task::spawn_blocking(move || walk(&root)).await??;
        for failure in unreadable {
            report.fail(failure);
        }
        report.files = found.len() as u32;

        // Taken after the walk and before the database is read: a file the
        // walk found that is no longer arriving has its rendition by now.
        let arriving = self.arriving();
        let known = store::stored_files(&self.db, PROVIDER).await?;
        let mut present = HashSet::with_capacity(found.len());
        for file in found {
            if arriving.contains(&file.provider_ref) {
                present.insert(file.provider_ref);
                continue;
            }
            let fingerprint = (Some(file.size), Some(file.modified_at));
            let previous = known.get(&file.provider_ref);
            if previous == Some(&fingerprint) {
                report.unchanged += 1;
                present.insert(file.provider_ref);
                continue;
            }

            let path = file.path.clone();
            let audio = tokio::task::spawn_blocking(move || read_audio_file(path)).await?;
            match audio {
                Ok(audio) => {
                    self.record(&file, &audio, previous.is_none()).await?;
                    match previous {
                        Some(_) => report.updated += 1,
                        None => report.added += 1,
                    }
                    present.insert(file.provider_ref);
                }
                // A file that was readable before and no longer is counts as
                // gone, so its stale rendition is removed below.
                Err(error) => report.fail(ScanFailure {
                    path: file.provider_ref,
                    error: error.source.to_string(),
                }),
            }
        }

        let mut tx = self.db.begin().await?;
        for provider_ref in known.keys().filter(|known| !present.contains(*known)) {
            // Put in place by the server since the walk.
            if arriving.contains(provider_ref)
                || self
                    .path_of(provider_ref)
                    .is_some_and(|path| path.is_file())
            {
                continue;
            }
            store::delete_rendition(&mut tx, PROVIDER, provider_ref).await?;
            report.removed += 1;
        }
        store::prune_unanchored(&mut tx).await?;
        tx.commit().await?;

        report.finished_at = unix_secs();
        Ok(report)
    }

    /// Reads the files at `provider_refs` again where they have changed
    /// since they were last read, as a scan would, without walking the
    /// whole folder: what refreshing an album from the music folder does. A
    /// file that has gone loses its rendition. Unchanged files are left as
    /// they are: a scan matches a changed file afresh, which a track known
    /// only from the folder does not survive. Refused while a scan is
    /// running.
    pub async fn rescan(&self, provider_refs: &[String]) -> Result<ScanReport, ScanError> {
        if self.running.swap(true, Ordering::SeqCst) {
            return Err(ScanError::AlreadyRunning);
        }
        let _claim = Claim(&self.running);
        let mut report = ScanReport {
            started_at: unix_secs(),
            ..ScanReport::default()
        };
        let known = store::stored_files(&self.db, PROVIDER).await?;
        let mut gone = Vec::new();
        for provider_ref in provider_refs {
            let Some(path) = self.path_of(provider_ref) else {
                continue;
            };
            let metadata = match std::fs::metadata(&path) {
                Ok(metadata) if metadata.is_file() => metadata,
                _ => {
                    gone.push(provider_ref.clone());
                    continue;
                }
            };
            report.files += 1;
            let file = FoundFile {
                path: path.clone(),
                provider_ref: provider_ref.clone(),
                size: i64::try_from(metadata.len()).unwrap_or(i64::MAX),
                modified_at: metadata.modified().map(ms_of).unwrap_or(0),
            };
            let previous = known.get(&file.provider_ref);
            if previous == Some(&(Some(file.size), Some(file.modified_at))) {
                report.unchanged += 1;
                continue;
            }
            let audio = tokio::task::spawn_blocking(move || read_audio_file(path)).await?;
            match audio {
                Ok(audio) => {
                    self.record(&file, &audio, previous.is_none()).await?;
                    report.updated += 1;
                }
                Err(error) => report.fail(ScanFailure {
                    path: file.provider_ref,
                    error: error.source.to_string(),
                }),
            }
        }
        let mut tx = self.db.begin().await?;
        for provider_ref in &gone {
            store::delete_rendition(&mut tx, PROVIDER, provider_ref).await?;
            report.removed += 1;
        }
        store::prune_unanchored(&mut tx).await?;
        tx.commit().await?;
        if report.updated > 0
            && let Some(changed) = self.changed.get()
        {
            changed.notify_one();
        }
        report.finished_at = unix_secs();
        Ok(report)
    }

    /// Matches one file to a catalog track and records it as a rendition.
    /// A file not seen before puts its album in everyone's library.
    async fn record(
        &self,
        file: &FoundFile,
        audio: &AudioFile,
        is_new: bool,
    ) -> Result<(), sqlx::Error> {
        let tags = &audio.tags;
        let file_stem = file
            .path
            .file_stem()
            .map(|stem| stem.to_string_lossy().into_owned())
            .unwrap_or_default();
        let artist = tags
            .artist
            .as_deref()
            .or(tags.album_artist.as_deref())
            .unwrap_or(UNKNOWN_ARTIST);
        let duration_ms = i64::try_from(tags.duration.as_millis())
            .ok()
            .filter(|&duration| duration > 0);

        let described = TrackDescription {
            title: tags.title.as_deref().unwrap_or(&file_stem),
            artist,
            artist_mbid: tags.musicbrainz.artist,
            recording_mbid: tags.musicbrainz.recording,
            duration_ms,
            album: tags.album.as_deref().map(|title| AlbumDescription {
                title,
                artist: tags.album_artist.as_deref().unwrap_or(artist),
                // Without an album artist tag the album is credited to the
                // track's artist, so that artist's ID applies to it too.
                artist_mbid: match tags.album_artist {
                    Some(_) => tags.musicbrainz.album_artist,
                    None => tags.musicbrainz.artist,
                },
                release_group_mbid: tags.musicbrainz.release_group,
                disc: tags.disc_number.unwrap_or(1),
                position: tags.track_number,
                catalog_id: None,
            }),
        };

        let format = &audio.format;
        let mut tx = self.db.begin().await?;
        // A changed file is matched again. A track only this file vouched
        // for is corrected rather than replaced, so that the favorites,
        // playlists and plays it has stay with it.
        let track_id = match store::delete_rendition(&mut tx, PROVIDER, &file.provider_ref).await? {
            Some(previous) => {
                let track_id = resolve_retagged(&mut tx, previous, &described).await?;
                if track_id != previous {
                    store::prune_track(&mut tx, previous).await?;
                }
                track_id
            }
            None => resolve_track(&mut tx, &described).await?,
        };
        store::upsert_rendition(
            &mut tx,
            &RenditionInput {
                track_id,
                provider: PROVIDER,
                provider_ref: &file.provider_ref,
                origin: None,
                codec: format.codec.as_str(),
                lossless: format.codec.is_lossless(),
                bitrate_kbps: format.bitrate_kbps,
                sample_rate_hz: format.sample_rate_hz,
                bit_depth: format.bit_depth.map(u32::from),
                channels: format.channels.map(u32::from),
                duration_ms,
                size_bytes: Some(file.size),
                modified_at: Some(file.modified_at),
            },
        )
        .await?;
        if is_new {
            crate::library::share_albums_of(&mut tx, track_id).await?;
        }
        tx.commit().await
    }

    fn arriving(&self) -> HashSet<String> {
        lock(&self.arriving).clone()
    }

    /// Moves `file` into the folder at `wanted`, a relative path with
    /// forward slashes, or beside it as `Title (2).opus` and so on if that
    /// is taken. A scan leaves the file alone until the returned
    /// [`Arrival`] is dropped, which is to be after its rendition is
    /// recorded.
    pub async fn take_in(&self, file: &Path, wanted: &str) -> std::io::Result<Arrival<'_>> {
        let (provider_ref, destination) = self.claim_free_name(wanted)?;
        let mut arrival = Arrival {
            library: self,
            provider_ref,
            size: 0,
            modified_at: 0,
        };
        // A scan skips symlinks. Do not write through one either, even if a
        // directory outside the library happens to have the right name.
        let mut folder = self.root.clone();
        if let Some((components, _)) = arrival.provider_ref.rsplit_once('/') {
            for part in components.split('/') {
                folder.push(part);
                if let Err(error) = tokio::fs::create_dir(&folder).await
                    && (error.kind() != std::io::ErrorKind::AlreadyExists
                        || !tokio::fs::symlink_metadata(&folder).await?.is_dir())
                {
                    return Err(error);
                }
            }
        }
        move_into_place(file, &destination).await?;
        let metadata = tokio::fs::metadata(&destination).await?;
        arrival.size = i64::try_from(metadata.len()).unwrap_or(i64::MAX);
        arrival.modified_at = metadata.modified().map(ms_of).unwrap_or(0);
        Ok(arrival)
    }

    fn claim_free_name(&self, wanted: &str) -> std::io::Result<(String, PathBuf)> {
        let (folder, name) = wanted.rsplit_once('/').unwrap_or(("", wanted));
        let (stem, extension) = name.rsplit_once('.').unwrap_or((name, ""));
        let mut arriving = lock(&self.arriving);
        for n in 1..100 {
            let name = match (n, extension) {
                (1, _) => name.to_owned(),
                (n, "") => format!("{stem} ({n})"),
                (n, extension) => format!("{stem} ({n}).{extension}"),
            };
            let reference = match folder {
                "" => name,
                folder => format!("{folder}/{name}"),
            };
            let path = self.path_of(&reference).ok_or_else(|| {
                std::io::Error::new(
                    std::io::ErrorKind::InvalidInput,
                    "the name would lead outside the music folder",
                )
            })?;
            if arriving.contains(&reference) || std::fs::symlink_metadata(&path).is_ok() {
                continue;
            }
            arriving.insert(reference.clone());
            return Ok((reference, path));
        }
        Err(std::io::Error::new(
            std::io::ErrorKind::AlreadyExists,
            "every name for the file is taken",
        ))
    }

    /// Deletes a file the server saved into the folder, and the folders it
    /// leaves empty, as when better audio has replaced it. Never call it
    /// for a file the server did not put there.
    pub async fn remove_saved(&self, provider_ref: &str) {
        let Some(path) = self.path_of(provider_ref) else {
            return;
        };
        if let Err(error) = tokio::fs::remove_file(&path).await
            && error.kind() != std::io::ErrorKind::NotFound
        {
            tracing::warn!(file = %path.display(), %error, "could not delete a saved file");
            return;
        }
        let mut folder = path.parent();
        while let Some(current) = folder {
            if current == self.root
                || !current.starts_with(&self.root)
                || tokio::fs::remove_dir(current).await.is_err()
            {
                break;
            }
            folder = current.parent();
        }
    }

    /// The file a `local` provider reference points at, or `None` if the
    /// reference would lead outside the music folder.
    pub fn path_of(&self, provider_ref: &str) -> Option<PathBuf> {
        path_under(&self.root, provider_ref)
    }
}

/// A file just put into the music folder by [`LocalLibrary::take_in`].
pub struct Arrival<'a> {
    library: &'a LocalLibrary,
    /// Its path relative to the music folder, with forward slashes.
    pub provider_ref: String,
    pub size: i64,
    /// Unix milliseconds, as a scan reads it.
    pub modified_at: i64,
}

impl Drop for Arrival<'_> {
    fn drop(&mut self) {
        lock(&self.library.arriving).remove(&self.provider_ref);
    }
}

/// Moves a file, copying it where it cannot be renamed, as from one drive
/// to another. The copy is made beside its place under a hidden name, which
/// a scan skips, so the file only ever appears whole.
async fn move_into_place(from: &Path, to: &Path) -> std::io::Result<()> {
    if tokio::fs::rename(from, to).await.is_ok() {
        return Ok(());
    }
    let folder = to.parent().ok_or_else(|| {
        std::io::Error::new(std::io::ErrorKind::InvalidInput, "nowhere to put the file")
    })?;
    let copy = folder.join(format!(".modulo-{}.part", uuid::Uuid::now_v7()));
    let copied = match tokio::fs::copy(from, &copy).await {
        Ok(_) => tokio::fs::rename(&copy, to).await,
        Err(error) => Err(error),
    };
    if let Err(error) = copied {
        let _ = tokio::fs::remove_file(&copy).await;
        return Err(error);
    }
    let _ = tokio::fs::remove_file(from).await;
    Ok(())
}

impl ScanReport {
    fn fail(&mut self, failure: ScanFailure) {
        self.failed += 1;
        if self.failures.len() < MAX_LISTED_FAILURES {
            self.failures.push(failure);
        }
    }
}

struct FoundFile {
    path: PathBuf,
    /// Path relative to the music folder, with forward slashes.
    provider_ref: String,
    size: i64,
    /// Unix milliseconds.
    modified_at: i64,
}

/// Lists the audio files under `root`, plus the entries that could not be
/// read. Hidden files and folders are skipped, and symbolic links are not
/// followed.
fn walk(root: &Path) -> Result<(Vec<FoundFile>, Vec<ScanFailure>), ScanError> {
    // Fail loudly if the folder itself is unreadable: treating that as "no
    // files" would wipe every local rendition, for instance when a network
    // drive is not mounted.
    std::fs::read_dir(root).map_err(|source| ScanError::Root {
        path: root.to_owned(),
        source,
    })?;

    let mut found = Vec::new();
    let mut failures = Vec::new();
    let entries = WalkDir::new(root)
        .sort_by_file_name()
        .into_iter()
        .filter_entry(|entry| entry.depth() == 0 || !is_hidden(entry.file_name()));
    for entry in entries {
        let entry = match entry {
            Ok(entry) => entry,
            Err(error) => {
                failures.push(ScanFailure {
                    path: error
                        .path()
                        .map(|path| relative_ref(root, path).unwrap_or_default())
                        .unwrap_or_default(),
                    error: error.to_string(),
                });
                continue;
            }
        };
        if !entry.file_type().is_file() || !has_audio_extension(entry.path()) {
            continue;
        }

        let described = relative_ref(root, entry.path())
            .ok_or("its name is not valid Unicode".to_owned())
            .and_then(|provider_ref| {
                let metadata = entry.metadata().map_err(|error| error.to_string())?;
                Ok((provider_ref, metadata))
            });
        match described {
            Ok((provider_ref, metadata)) => found.push(FoundFile {
                path: entry.path().to_owned(),
                provider_ref,
                size: i64::try_from(metadata.len()).unwrap_or(i64::MAX),
                modified_at: metadata.modified().map(ms_of).unwrap_or(0),
            }),
            Err(error) => failures.push(ScanFailure {
                path: entry.path().to_string_lossy().into_owned(),
                error,
            }),
        }
    }
    Ok((found, failures))
}

fn is_hidden(name: &std::ffi::OsStr) -> bool {
    name.to_string_lossy().starts_with('.')
}

fn has_audio_extension(path: &Path) -> bool {
    path.extension()
        .and_then(|extension| extension.to_str())
        .is_some_and(|extension| {
            AUDIO_EXTENSIONS
                .iter()
                .any(|known| known.eq_ignore_ascii_case(extension))
        })
}

/// `path` relative to `root` with forward slashes on every platform, so a
/// library keeps its references when moved between operating systems.
fn relative_ref(root: &Path, path: &Path) -> Option<String> {
    let relative = path.strip_prefix(root).ok()?;
    let parts: Option<Vec<&str>> = relative
        .components()
        .map(|component| component.as_os_str().to_str())
        .collect();
    Some(parts?.join("/"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn audio_files_are_recognized_by_extension_in_any_case() {
        assert!(has_audio_extension(Path::new("a/b/song.flac")));
        assert!(has_audio_extension(Path::new("SONG.MP3")));
        assert!(!has_audio_extension(Path::new("cover.jpg")));
        assert!(!has_audio_extension(Path::new("flac")));
    }

    #[tokio::test]
    async fn references_cannot_point_outside_the_music_folder() {
        let db = crate::db::open_in_memory().await.unwrap();
        let library = LocalLibrary::new(PathBuf::from("music"), db);

        assert_eq!(
            library.path_of("Artist/Album/01 Song.flac"),
            Some(Path::new("music").join("Artist/Album/01 Song.flac"))
        );
        assert_eq!(library.path_of("../secrets.txt"), None);
        assert_eq!(library.path_of("Artist/../../secrets.txt"), None);
        assert_eq!(library.path_of("/etc/passwd"), None);
        assert_eq!(library.path_of(""), None);
    }

    #[test]
    fn references_use_forward_slashes() {
        let root = Path::new("music");
        let path = root.join("Artist").join("Album").join("01 Song.flac");
        assert_eq!(
            relative_ref(root, &path).as_deref(),
            Some("Artist/Album/01 Song.flac")
        );
        assert_eq!(relative_ref(root, Path::new("elsewhere/x.flac")), None);
    }
}
