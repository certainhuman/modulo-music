//! Fetching audio for tracks the catalog knows but the server cannot play.
//!
//! A request is queued per track and worked through one at a time in the
//! background. For each, every enabled [`Source`] is asked in turn what it
//! has that might be the track; the best match is fetched into the server's
//! audio folder and recorded as a rendition, after which the track plays
//! like any other.
//!
//! Sources come in two kinds, each with a queue of its own (a [`Lane`]):
//! ones that answer at once, which fill in audio for tracks that have none,
//! and ones that may take hours, which find better audio. A slow download in
//! one queue does not hold up the other. Which sources are enabled, and in
//! what order, is up to the administrator and can change while the server
//! runs.

pub(crate) mod downloaded;
pub mod jobs;
pub mod progress;
pub mod prowlarr;
pub(crate) mod qbittorrent;
pub mod slskd;
pub mod torrent;
pub mod upgrade;
pub mod youtube_music;
pub mod ytdlp;

use std::collections::HashMap;
use std::future::Future;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::{Arc, Mutex, OnceLock, RwLock};
use std::time::Duration;

use modulo_core::file::read_audio_file;
use serde::{Deserialize, Serialize};
use sqlx::SqlitePool;
use tokio::sync::Notify;
use uuid::Uuid;

use crate::locks::{read, write};
use crate::names;

use crate::catalog::store::{self, RenditionInput};
use crate::local::LocalLibrary;
use crate::storage::AudioStore;
use jobs::Job;

/// A future that can be returned from a trait method and held as `dyn`.
pub type BoxFuture<'a, T> = Pin<Box<dyn Future<Output = T> + Send + 'a>>;

/// What streamed from a source lately, which a fetch of the same match can
/// take its copy from instead of downloading it again.
pub trait Streamed: Send + Sync {
    /// A copy of what `offer` streams, as one file in `into`, with its
    /// loudness and levels if they were worked out; `None` if it did not
    /// stream lately, or its download did not finish.
    fn copy_into<'a>(
        &'a self,
        offer: &'a upgrade::Offer,
        into: &'a Path,
    ) -> BoxFuture<'a, Option<StreamedCopy>>;
}

/// A copy of a stream's audio, from [`Streamed::copy_into`].
pub struct StreamedCopy {
    pub file: PathBuf,
    pub analysis: Option<modulo_core::loudness::Analysis>,
}

/// How far a candidate's length may be from the track's and still be taken
/// for it: this much, or [`DURATION_TOLERANCE_SHARE`] of the track's length
/// if that is more. Uploads of the same recording differ by a second or two
/// of silence; another version of the song, by much more.
const DURATION_TOLERANCE: Duration = Duration::from_secs(4);
const DURATION_TOLERANCE_SHARE: f64 = 0.02;
/// How far, as a share of the track's length, the artist's own song of the
/// track's name may be from it, where nothing is as long: a catalog's
/// length can be one release's, seconds off the song's.
const LOOSE_DURATION_SHARE: f64 = 0.1;
/// How long to wait before looking at the queue again after it could not be
/// read.
const PAUSE_AFTER_TROUBLE: Duration = Duration::from_secs(10);

/// The track audio is wanted for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Wanted {
    pub title: String,
    /// As credited, e.g. "A feat. B".
    pub artist: String,
    pub duration_ms: Option<i64>,
    /// The album the track is best known from, if it is on one. Sources
    /// that deal in whole albums, such as torrents, search for this.
    pub album: Option<String>,
}

/// Which queue a source works in.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Lane {
    /// Audio for tracks that have none, from sources that answer at once.
    Fill,
    /// Better audio, from sources that may take a long time.
    Upgrade,
}

impl Lane {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Fill => "fill",
            Self::Upgrade => "upgrade",
        }
    }
}

/// How a candidate's audio is encoded, as far as its source says.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct Quality {
    /// flac, mp3, opus, ... as `modulo-core` names them.
    pub codec: String,
    pub lossless: bool,
    pub bitrate_kbps: Option<u32>,
    pub sample_rate_hz: Option<u32>,
    pub bit_depth: Option<u32>,
}

/// Something a source has that might be the wanted track.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct Candidate {
    /// The source's own ID for it. It can hold what is secret, as a torrent's
    /// links do, so people are never sent it: see `upgrade::Offer::public_id`.
    pub id: String,
    pub title: String,
    pub duration_ms: Option<i64>,
    /// What the source says about the audio, if anything.
    pub quality: Option<Quality>,
    pub size_bytes: Option<u64>,
    /// Who or what offers it, for people: a Soulseek user, a torrent's name.
    pub detail: Option<String>,
}

/// Where a candidate's audio can be streamed from, for a while.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StreamTarget {
    /// An address that serves the audio, with `Range` requests.
    pub url: String,
    /// Unix seconds after which the address stops working, if it says.
    pub expires_at: Option<i64>,
}

/// Why a source could not help, in words fit to show a person.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[error("{0}")]
pub struct SourceError(pub String);

/// Somewhere audio can be fetched from.
pub trait Source: Send + Sync {
    /// The provider its renditions are recorded under, and the name of its
    /// folder in the audio store.
    fn key(&self) -> &'static str;

    /// What to call it when talking to people.
    fn name(&self) -> &'static str;

    /// Which queue it works in.
    fn lane(&self) -> Lane {
        Lane::Fill
    }

    /// Whether it can be used as set up, in words fit to show a person.
    fn check(&self) -> BoxFuture<'_, Result<String, SourceError>> {
        Box::pin(async { Ok("Ready.".to_owned()) })
    }

    /// How asking the source's service directly is going, for one that
    /// does.
    fn direct_status(&self) -> Option<youtube_music::DirectStatus> {
        None
    }

    /// Whether it can stream a candidate's audio straight away, without
    /// fetching it first.
    fn can_stream(&self) -> bool {
        false
    }

    /// Where a candidate's audio can be streamed from. Only asked of a
    /// source that [`Self::can_stream`].
    fn stream<'a>(
        &'a self,
        _candidate: &'a Candidate,
    ) -> BoxFuture<'a, Result<StreamTarget, SourceError>> {
        Box::pin(async { Err(SourceError("This source cannot stream.".into())) })
    }

    /// Told when the source refused the address [`Self::stream`] gave for
    /// `candidate`, as it was read. The way it was found may have closed.
    fn refused(&self, _candidate: &Candidate, _target: &StreamTarget) {}

    /// What the source has that might be the wanted track, most likely
    /// first.
    fn find<'a>(&'a self, wanted: &'a Wanted)
    -> BoxFuture<'a, Result<Vec<Candidate>, SourceError>>;

    /// Fetches a candidate's audio into the empty folder `into` and returns
    /// the file.
    fn fetch<'a>(
        &'a self,
        candidate: &'a Candidate,
        into: &'a Path,
    ) -> BoxFuture<'a, Result<PathBuf, SourceError>>;

    /// As [`Self::fetch`], telling `report` where the download stands as it
    /// goes. A source that takes a while, and can say how it is going,
    /// does; the others fetch as they always do.
    fn fetch_reporting<'a>(
        &'a self,
        candidate: &'a Candidate,
        into: &'a Path,
        report: &'a progress::Report,
    ) -> BoxFuture<'a, Result<PathBuf, SourceError>> {
        let _ = report;
        self.fetch(candidate, into)
    }

    /// What `candidate` is best fetched together with: candidates of the
    /// same key download side by side as one, as the files of one torrent
    /// do, or files one person shares on Soulseek, who queues them
    /// together. `None` if it stands alone.
    fn batch_key(&self, _candidate: &Candidate) -> Option<String> {
        None
    }

    /// Has the source give up fetching `candidate`, as when someone stops
    /// an upgrade, dropping what it has of it where it can.
    fn cancel<'a>(&'a self, _candidate: &'a Candidate) -> BoxFuture<'a, ()> {
        Box::pin(async {})
    }

    /// Whether each of its batches sends one file at a time, as someone
    /// sharing on Soulseek does: requests with copies as good in several
    /// batches are then spread over them, rather than wait in one.
    fn spreads(&self) -> bool {
        false
    }

    /// How many of its batches download at once.
    fn downloads_at_once(&self) -> usize {
        upgrade::MOST_DOWNLOADS
    }

    /// How long one download may go with nothing arriving before the
    /// source gives up on it.
    fn time_limit(&self) -> Option<Duration> {
        None
    }
}

/// Picks the candidate to fetch for a track, if any is close enough.
///
/// When the track's length is known, a candidate must be about as long (see
/// [`DURATION_TOLERANCE`]): that tells the album version from the live one,
/// the radio edit and the ten-hour loop. Among those, one whose title has
/// all the words of the track's title is preferred.
///
/// Where none of those has its title, the artist's own song of that name
/// is taken a little further from the track's length (see
/// [`LOOSE_DURATION_SHARE`]), the nearest first, if its title names no
/// other take: the catalog's length may be out. Failing that, a candidate
/// as long as the track is taken if its title has most of the words of
/// the track's, as "Motion Picture Soundtrack" for "Motion Picture
/// Soundtrack / [untitled]": never another song of the artist's that
/// happens to be as long.
///
/// When the length is not known the title is all there is to go on, so it
/// must match.
///
/// Either way, a candidate that is [`another_take`] of the song, such as
/// its instrumental or a live recording, is never taken: it can be as long
/// as the song, and has its title.
pub fn choose<'a>(wanted: &Wanted, candidates: &'a [Candidate]) -> Option<&'a Candidate> {
    let wanted_words: Vec<String> = words(&wanted.title).collect();
    let title_fits = |candidate: &&Candidate| {
        let theirs: Vec<String> = words(&candidate.title).collect();
        !wanted_words.is_empty() && wanted_words.iter().all(|word| theirs.contains(word))
    };
    let this_take = || {
        candidates
            .iter()
            .filter(|candidate| !another_take(wanted, &candidate.title))
    };

    let Some(wanted_ms) = wanted.duration_ms else {
        return this_take().find(title_fits);
    };
    let as_long = |candidate: &&Candidate| {
        candidate
            .duration_ms
            .is_some_and(|theirs| lengths_match(wanted_ms, theirs))
    };
    let distance = |candidate: &&Candidate| {
        candidate
            .duration_ms
            .map_or(i64::MAX, |theirs| (theirs - wanted_ms).abs())
    };
    let loosely_as_long = |candidate: &&Candidate| {
        distance(candidate) as f64 <= wanted_ms as f64 * LOOSE_DURATION_SHARE
    };
    let mostly_named_so = |candidate: &&Candidate| {
        let theirs: Vec<String> = words(&candidate.title).collect();
        let shared = wanted_words
            .iter()
            .filter(|word| theirs.contains(word))
            .count();
        shared * 2 > wanted_words.len()
    };
    this_take()
        .filter(as_long)
        .find(title_fits)
        .or_else(|| {
            this_take()
                .filter(title_fits)
                .filter(loosely_as_long)
                .filter(|candidate| by_the_artist(wanted, candidate))
                .filter(|candidate| !names_another_version(wanted, &candidate.title))
                .min_by_key(distance)
        })
        .or_else(|| this_take().filter(as_long).find(mostly_named_so))
}

/// Whether the source says `candidate` is the track's artist's: a song's
/// artist, or the channel that put a video up, "Radiohead - Topic" for
/// Radiohead.
fn by_the_artist(wanted: &Wanted, candidate: &Candidate) -> bool {
    let artist = format!(" {} ", names::key(&wanted.artist));
    candidate.detail.as_deref().is_some_and(|channel| {
        let channel = names::key(&names::clean_artist(channel));
        !channel.is_empty() && artist.contains(&format!(" {channel} "))
    })
}

/// Whether `title` names a version ("Live", "Piano Cover", "Extended",
/// "sped up") that neither the track's title nor its album's does.
fn names_another_version(wanted: &Wanted, title: &str) -> bool {
    let mut takes = names::versions(&wanted.title);
    takes.extend(names::unwanted_in(&wanted.title));
    if let Some(album) = &wanted.album {
        takes.extend(names::versions(album));
    }
    names::versions(title)
        .into_iter()
        .chain(names::unwanted_in(title))
        .any(|take| !takes.contains(&take))
}

/// Whether `name`, a candidate's title or file name, names a take of the
/// song without its voice, or with only it ("Instrumental", "A Cappella",
/// "Karaoke"), or a [live](adds_live) one, that the track is not, by its
/// title or its album's.
pub fn adds_a_take(wanted: &Wanted, name: &str) -> bool {
    let ours = names::stripped_takes(&wanted.title);
    let album = wanted
        .album
        .as_deref()
        .map(names::stripped_takes)
        .unwrap_or_default();
    names::stripped_takes(name)
        .iter()
        .any(|take| !ours.contains(take) && !album.contains(take))
        || adds_live(wanted, name)
}

/// Whether `name` is of a live recording the track is not: it says "live"
/// more often than the track's title and artist do, as "Settle (Live at
/// Brixton Academy)" does for "Settle" and "Live Forever (Live)" for "Live
/// Forever", and the track's album is no [concert's](names::names_a_concert).
/// A live take can be as long as the song, and has its title.
fn adds_live(wanted: &Wanted, name: &str) -> bool {
    let ours = names::live_count(&wanted.title) + names::live_count(&wanted.artist);
    names::live_count(name) > ours && !wanted.album.as_deref().is_some_and(names::names_a_concert)
}

/// Whether `name` is of another take of the song than the track: one it
/// [adds](adds_a_take), or, where the track's own title names one, as
/// "Secret Knock (instrumental)" does, a name without it.
pub fn another_take(wanted: &Wanted, name: &str) -> bool {
    let theirs = names::stripped_takes(name);
    adds_a_take(wanted, name)
        || names::stripped_takes(&wanted.title)
            .iter()
            .any(|take| !theirs.contains(take))
}

/// Whether a candidate fits the track well: about as long, where the
/// track's length is known, with all the words of its title, and not
/// [`another_take`] of it. A song that fits less well may still be taken
/// (see [`choose`]), but a video that fits well comes before it.
pub fn fits_well(wanted: &Wanted, candidate: &Candidate) -> bool {
    let wanted_words: Vec<String> = words(&wanted.title).collect();
    let theirs: Vec<String> = words(&candidate.title).collect();
    let title_fits =
        !wanted_words.is_empty() && wanted_words.iter().all(|word| theirs.contains(word));
    title_fits
        && !another_take(wanted, &candidate.title)
        && wanted.duration_ms.is_none_or(|wanted_ms| {
            candidate
                .duration_ms
                .is_some_and(|theirs| lengths_match(wanted_ms, theirs))
        })
}

/// Words of an artist's or an album's name that say too little to show a
/// video is of them.
const COMMON_WORDS: &[&str] = &[
    "the",
    "and",
    "feat",
    "with",
    "original",
    "soundtrack",
    "ost",
    "game",
    "music",
    "songs",
    "vol",
    "volume",
    "part",
    "edition",
    "deluxe",
    "remastered",
    "version",
    "collection",
];

/// Whether a video, where YouTube Music has no song, can stand for the
/// track. Anyone may upload a video, so more must fit than for a song: it
/// is as long as the track, its title has all the words of the track's,
/// it is no other take ("Piano Cover", "Extended", "sped up") unless the
/// track or its album is one or the artist put it up, and something
/// besides the title says it is this song, the artist's name or the
/// album's, as in "Katawa Shoujo OST - Lullaby of Open Eyes" for a song of
/// "Katawa Shoujo Enigmatic Box of Sound".
pub fn video_fits(wanted: &Wanted, video: &Candidate) -> bool {
    if wanted.duration_ms.is_none() || !fits_well(wanted, video) {
        return false;
    }
    if names_another_version(wanted, &video.title) && !by_the_artist(wanted, video) {
        return false;
    }
    let title_words: Vec<String> = words(&wanted.title).collect();
    let theirs: Vec<String> = words(&video.title)
        .chain(video.detail.iter().flat_map(|detail| words(detail)))
        .collect();
    words(&wanted.artist)
        .chain(wanted.album.iter().flat_map(|album| words(album)))
        .filter(|word| {
            word.chars().count() >= 3
                && !title_words.contains(word)
                && !COMMON_WORDS.contains(&word.as_str())
        })
        .any(|word| theirs.contains(&word))
}

/// Whether something `theirs` milliseconds long can be a track of `wanted`
/// milliseconds: within [`DURATION_TOLERANCE`], or
/// [`DURATION_TOLERANCE_SHARE`] of the track's length if that is more.
pub fn lengths_match(wanted: i64, theirs: i64) -> bool {
    let tolerance = (DURATION_TOLERANCE.as_millis() as f64)
        .max(wanted as f64 * DURATION_TOLERANCE_SHARE) as i64;
    (theirs - wanted).abs() <= tolerance
}

/// The words of a title, lower-cased, without punctuation.
pub(crate) fn words(text: &str) -> impl Iterator<Item = String> + '_ {
    text.split(|character: char| !character.is_alphanumeric())
        .filter(|word| !word.is_empty())
        .map(str::to_lowercase)
}

/// Queues requests for audio and works through them in the background.
pub struct Fetcher {
    db: SqlitePool,
    store: Arc<AudioStore>,
    /// Where the server files saved audio and replaces upgraded copies.
    music: Option<Arc<LocalLibrary>>,
    /// The enabled sources, in the order they are asked.
    sources: RwLock<Vec<Arc<dyn Source>>>,
    /// Signaled when something is queued, or sources change.
    wake: Notify,
    /// The same, for the upgrade queue: something is waiting to be
    /// searched for.
    wake_upgrade: Notify,
    /// Signaled when an upgrade has something to download, or a download
    /// has ended.
    wake_downloads: Notify,
    /// Where each upgrade under way has got to.
    board: Arc<progress::Board>,
    /// What tells each upgrade under way to stop, by request.
    stops: Mutex<HashMap<Uuid, Arc<upgrade::Stop>>>,
    /// Signaled when audio has been fetched.
    fetched: OnceLock<Arc<Notify>>,
    /// What streamed lately, to keep a copy of without fetching it again.
    streamed: OnceLock<Arc<dyn Streamed>>,
}

impl Fetcher {
    /// `sources` are tried in the order given.
    pub fn new(db: SqlitePool, store: Arc<AudioStore>, sources: Vec<Arc<dyn Source>>) -> Self {
        Self {
            db,
            store,
            music: None,
            sources: RwLock::new(sources),
            wake: Notify::new(),
            wake_upgrade: Notify::new(),
            wake_downloads: Notify::new(),
            board: Arc::default(),
            stops: Mutex::default(),
            fetched: OnceLock::new(),
            streamed: OnceLock::new(),
        }
    }

    /// Has a request for the match a track streamed from take its copy
    /// from that stream's download, while there is one. Only the first call
    /// counts.
    pub fn take_streams_from(&self, streamed: Arc<dyn Streamed>) {
        let _ = self.streamed.set(streamed);
    }

    pub fn with_music_folder(mut self, music: Option<Arc<LocalLibrary>>) -> Self {
        self.music = music;
        self
    }

    /// Replaces the sources, as when the administrator changes them. A
    /// request already being worked on finishes with the sources it began
    /// with.
    pub fn set_sources(&self, sources: Vec<Arc<dyn Source>>) {
        *write(&self.sources) = sources;
        self.wake.notify_one();
        self.wake_upgrade.notify_one();
        self.wake_downloads.notify_one();
    }

    /// The enabled sources that work in `lane`, in order.
    pub fn sources_in(&self, lane: Lane) -> Vec<Arc<dyn Source>> {
        read(&self.sources)
            .iter()
            .filter(|source| source.lane() == lane)
            .cloned()
            .collect()
    }

    /// Whether anything can fetch audio for tracks that have none.
    pub fn can_fill(&self) -> bool {
        !self.sources_in(Lane::Fill).is_empty()
    }

    /// Has `notify` signaled each time audio has been fetched and recorded.
    /// Only the first call counts.
    pub fn notify_fetched(&self, notify: Arc<Notify>) {
        let _ = self.fetched.set(notify);
    }

    /// Starts working through both queues in the background, beginning
    /// with whatever was left unfinished when the server last stopped, after
    /// clearing away files no rendition refers to any more.
    pub fn start(self: &Arc<Self>) {
        let fetcher = Arc::clone(self);
        tokio::spawn(async move {
            match jobs::requeue_interrupted(&fetcher.db).await {
                Ok(0) => {}
                Ok(requeued) => tracing::info!(requeued, "resuming interrupted fetches"),
                Err(error) => tracing::error!(%error, "could not resume interrupted fetches"),
            }
            match store::fetched_references(&fetcher.db).await {
                Ok(kept) => {
                    let deleted = fetcher.store.sweep(&kept).await;
                    if deleted > 0 {
                        tracing::info!(deleted, "deleted fetched audio that nothing refers to");
                    }
                }
                Err(error) => tracing::error!(%error, "could not look for stray audio files"),
            }
            fetcher.start_upgrades();
            loop {
                match fetcher.run_next().await {
                    Ok(true) => {}
                    Ok(false) => fetcher.wake.notified().await,
                    Err(error) => {
                        tracing::error!(%error, "could not read the fetch queue");
                        tokio::time::sleep(PAUSE_AFTER_TROUBLE).await;
                    }
                }
            }
        });
    }

    /// Queues a request for audio for one track, unless one is waiting
    /// already. With `chosen`, that match is fetched first.
    pub async fn request_track(
        &self,
        track_id: Uuid,
        requested_by: Option<Uuid>,
        chosen: Option<&upgrade::Offer>,
    ) -> sqlx::Result<bool> {
        let chosen = chosen.and_then(|offer| serde_json::to_string(offer).ok());
        let queued =
            jobs::enqueue_track(&self.db, track_id, requested_by, chosen.as_deref()).await?;
        if queued {
            self.wake.notify_one();
        }
        Ok(queued)
    }

    /// Queues a request for each track of the album that has no audio.
    /// Returns how many were queued.
    pub async fn request_album(
        &self,
        album_id: Uuid,
        requested_by: Option<Uuid>,
    ) -> sqlx::Result<u32> {
        let queued = jobs::enqueue_album(&self.db, album_id, requested_by).await?;
        if queued > 0 {
            self.wake.notify_one();
        }
        Ok(queued)
    }

    /// Queues a request for each track of the playlist that has no audio.
    /// Returns how many were queued.
    pub async fn request_playlist(
        &self,
        playlist_id: Uuid,
        requested_by: Option<Uuid>,
    ) -> sqlx::Result<u32> {
        let queued = jobs::enqueue_playlist(&self.db, playlist_id, requested_by).await?;
        if queued > 0 {
            self.wake.notify_one();
        }
        Ok(queued)
    }

    /// Works on the request that has waited longest. Returns `false` if
    /// none was waiting.
    ///
    /// [`Self::start`] calls this in a loop. It is public so that tests can
    /// work through a queue step by step.
    pub async fn run_next(&self) -> sqlx::Result<bool> {
        if !self.can_fill() {
            // Waits until a source is enabled.
            return Ok(false);
        }
        let Some(job) = jobs::claim_next(&self.db, Lane::Fill).await? else {
            return Ok(false);
        };
        let outcome = self.fetch(job).await;
        self.store.discard_work_folder(job.id).await;
        match &outcome {
            Ok(()) => {
                tracing::info!(track = %job.track_id, "fetched audio for a track");
                if let Some(fetched) = self.fetched.get() {
                    fetched.notify_one();
                }
            }
            Err(reason) => {
                tracing::warn!(track = %job.track_id, %reason, "could not fetch audio for a track");
            }
        }
        jobs::finish(&self.db, job.id, outcome.as_ref().err().map(String::as_str)).await?;
        Ok(true)
    }

    /// Finds and stores audio for the job's track. The error is for people.
    async fn fetch(&self, job: Job) -> Result<(), String> {
        let internal = |error: &dyn std::fmt::Display| {
            tracing::error!(%error, "internal error while fetching audio");
            "The server ran into a problem of its own.".to_owned()
        };

        let track = store::get_track(&self.db, job.track_id)
            .await
            .map_err(|error| internal(&error))?
            .ok_or("The track is no longer in the library.")?;
        if !track.renditions.is_empty() {
            // Audio turned up some other way while the request waited.
            return Ok(());
        }
        let wanted = self.wanted(track).await.map_err(|error| internal(&error))?;

        // Asked for with a particular match, as when the track streamed:
        // that one is fetched, so the copy kept is what was heard.
        let chosen: Option<String> =
            sqlx::query_scalar("SELECT chosen FROM fetch_job WHERE id = ?")
                .bind(job.id)
                .fetch_optional(&self.db)
                .await
                .map_err(|error| internal(&error))?
                .flatten();
        let chosen: Option<upgrade::Offer> =
            chosen.and_then(|chosen| serde_json::from_str(&chosen).ok());
        if let Some(offer) = chosen
            && let Some(source) = self
                .sources_in(Lane::Fill)
                .into_iter()
                .find(|source| source.key() == offer.source)
        {
            let folder = self
                .store
                .work_folder(job.id)
                .await
                .map_err(|error| internal(&error))?;
            // It streamed lately: the copy kept is that download's, and its
            // loudness and levels are already known.
            if let Some(streamed) = self.streamed.get()
                && let Some(copy) = streamed.copy_into(&offer, &folder).await
            {
                match self
                    .keep(job.track_id, source.key(), &offer.candidate, copy.file)
                    .await
                {
                    Ok(kept) => {
                        if let Some(analysis) = &copy.analysis {
                            self.record_analysis(&kept, analysis).await;
                        }
                        tracing::info!(
                            track = %job.track_id,
                            measured = copy.analysis.is_some(),
                            "kept the download a track streamed from"
                        );
                        return Ok(());
                    }
                    Err(error) => {
                        tracing::info!(%error, "could not keep the copy that streamed; fetching it again");
                    }
                }
            }
            match source.fetch(&offer.candidate, &folder).await {
                Ok(file) => {
                    return self
                        .keep(job.track_id, source.key(), &offer.candidate, file)
                        .await
                        .map(|_| ())
                        .map_err(|error| internal(&error));
                }
                Err(error) => {
                    tracing::info!(%error, "could not fetch the match that streamed; searching again");
                }
            }
        }

        // The reason given is the last source's: with several, the one tried
        // last is the one of last resort.
        let mut reason = "No source of audio is set up on the server.".to_owned();
        for source in &self.sources_in(Lane::Fill) {
            let candidates = match source.find(&wanted).await {
                Ok(candidates) => candidates,
                Err(error) => {
                    reason = format!("{}: {error}", source.name());
                    continue;
                }
            };
            let Some(candidate) = choose(&wanted, &candidates) else {
                reason = format!("Nothing on {} matches this track.", source.name());
                continue;
            };

            let folder = self
                .store
                .work_folder(job.id)
                .await
                .map_err(|error| internal(&error))?;
            let file = match source.fetch(candidate, &folder).await {
                Ok(file) => file,
                Err(error) => {
                    reason = format!("{}: {error}", source.name());
                    continue;
                }
            };
            return self
                .keep(job.track_id, source.key(), candidate, file)
                .await
                .map(|_| ())
                .map_err(|error| internal(&error));
        }
        Err(reason)
    }

    /// Records the loudness and levels worked out from a stream for the
    /// rendition kept of it, so that it is not decoded again. If they
    /// cannot be recorded, the rendition is measured as any other is.
    async fn record_analysis(&self, kept: &Kept, analysis: &modulo_core::loudness::Analysis) {
        let rendition =
            match store::unmeasured_by_reference(&self.db, &kept.provider, &kept.reference).await {
                Ok(Some(rendition)) => rendition,
                Ok(None) => return,
                Err(error) => {
                    tracing::warn!(%error, "could not look up the rendition kept of a stream");
                    return;
                }
            };
        let loudness = analysis.loudness.ok_or("The audio is silent.");
        let recorded = async {
            store::record_loudness(&self.db, &rendition, loudness).await?;
            store::record_levels(&self.db, &rendition, Ok(&analysis.levels)).await
        };
        if let Err(error) = recorded.await {
            tracing::warn!(%error, "could not record what was measured of a stream");
        }
    }

    /// What to look for to find audio for `track`.
    pub async fn wanted(&self, track: crate::catalog::Track) -> sqlx::Result<Wanted> {
        let album = store::albums_of_tracks(&self.db, &[track.id])
            .await?
            .remove(&track.id)
            .map(|(_, title)| title);
        // A song on no album of the catalog's, as the radio plays, still
        // has the album it comes from, as MusicBrainz says: a concert's
        // songs are live.
        let album = match album {
            Some(album) => Some(album),
            None => {
                sqlx::query_scalar("SELECT title FROM track_release_group WHERE track_id = ?")
                    .bind(track.id)
                    .fetch_optional(&self.db)
                    .await?
            }
        };
        Ok(Wanted {
            artist: track
                .artists
                .iter()
                .flat_map(|credit| [credit.name.as_str(), credit.join_phrase.as_str()])
                .collect(),
            title: track.title,
            duration_ms: track.duration_ms,
            album,
        })
    }

    /// Checks the fetched file and records where the track is stored.
    async fn keep(
        &self,
        track_id: Uuid,
        provider: &str,
        candidate: &Candidate,
        file: PathBuf,
    ) -> Result<Kept, Box<dyn std::error::Error + Send + Sync>> {
        // Read before it is moved: a file that is not audio after all is
        // left in the work folder, to be thrown away with it.
        let reading = file.clone();
        let audio = tokio::task::spawn_blocking(move || read_audio_file(reading)).await??;
        self.keep_read(track_id, provider, candidate, file, &audio)
            .await
    }

    /// Moves a fetched file that has been read into the music folder or
    /// the audio store, records it as a rendition of the track, and says
    /// where it went. Only audio of a song someone keeps goes into the music
    /// folder: a song streamed and not saved is a cache, kept in the store,
    /// where it may be let go (see docs/persistence.md).
    async fn keep_read(
        &self,
        track_id: Uuid,
        provider: &str,
        candidate: &Candidate,
        file: PathBuf,
        audio: &modulo_core::file::AudioFile,
    ) -> Result<Kept, Box<dyn std::error::Error + Send + Sync>> {
        if let Some(music) = &self.music
            && store::is_saved(&self.db, track_id).await?
        {
            return self
                .save_into(music, track_id, provider, candidate, &file, audio)
                .await;
        }

        let size_bytes = tokio::fs::metadata(&file)
            .await
            .ok()
            .and_then(|metadata| i64::try_from(metadata.len()).ok());
        let reference = self.store.adopt(&file, provider).await?;

        let format = &audio.format;
        let duration_ms = i64::try_from(audio.tags.duration.as_millis())
            .ok()
            .filter(|&duration| duration > 0);
        let mut connection = self.db.acquire().await?;
        store::upsert_rendition(
            &mut connection,
            &RenditionInput {
                track_id,
                provider,
                provider_ref: &reference,
                origin: Some(&candidate.id),
                codec: format.codec.as_str(),
                lossless: format.codec.is_lossless(),
                bitrate_kbps: format.bitrate_kbps,
                sample_rate_hz: format.sample_rate_hz,
                bit_depth: format.bit_depth.map(u32::from),
                channels: format.channels.map(u32::from),
                duration_ms,
                size_bytes,
                modified_at: None,
            },
        )
        .await?;
        Ok(Kept {
            provider: provider.to_owned(),
            reference,
        })
    }

    /// Tags a fetched file with what the catalog says of the track, moves
    /// it into the music folder under its artist and album, and records it
    /// as a file of the folder, saved by the server.
    async fn save_into(
        &self,
        music: &LocalLibrary,
        track_id: Uuid,
        provider: &str,
        candidate: &Candidate,
        file: &Path,
        audio: &modulo_core::file::AudioFile,
    ) -> Result<Kept, Box<dyn std::error::Error + Send + Sync>> {
        let filing = crate::filing::filing_of(&self.db, track_id)
            .await?
            .ok_or("the track is not in the catalog")?;
        let extension =
            crate::storage::usable_extension(file).ok_or("the file has no usable extension")?;

        let tags = filing.tags();
        let tagged = file.to_owned();
        match tokio::task::spawn_blocking(move || modulo_core::tags::write_tags(&tagged, &tags))
            .await
        {
            Ok(Ok(())) => {}
            // Untagged, it is still the track: the rendition says so.
            Ok(Err(error)) => tracing::warn!(%error, "could not tag fetched audio"),
            Err(error) => tracing::warn!(%error, "could not tag fetched audio"),
        }

        let arrival = music.take_in(file, &filing.path(&extension)).await?;

        let format = &audio.format;
        let duration_ms = i64::try_from(audio.tags.duration.as_millis())
            .ok()
            .filter(|&duration| duration > 0);
        let origin = format!("{provider}:{}", candidate.id);
        let mut connection = self.db.acquire().await?;
        store::upsert_rendition(
            &mut connection,
            &RenditionInput {
                track_id,
                provider: crate::local::PROVIDER,
                provider_ref: &arrival.provider_ref,
                origin: Some(&origin),
                codec: format.codec.as_str(),
                lossless: format.codec.is_lossless(),
                bitrate_kbps: format.bitrate_kbps,
                sample_rate_hz: format.sample_rate_hz,
                bit_depth: format.bit_depth.map(u32::from),
                channels: format.channels.map(u32::from),
                duration_ms,
                size_bytes: Some(arrival.size),
                modified_at: Some(arrival.modified_at),
            },
        )
        .await?;
        tracing::info!(file = %arrival.provider_ref, "saved fetched audio into the music folder");
        Ok(Kept {
            provider: crate::local::PROVIDER.to_owned(),
            reference: arrival.provider_ref.clone(),
        })
    }
}

/// Where a fetched file went: the provider and reference of its rendition.
struct Kept {
    provider: String,
    reference: String,
}

#[cfg(test)]
mod tests {
    use super::*;

    fn wanted(title: &str, seconds: Option<i64>) -> Wanted {
        Wanted {
            title: title.to_owned(),
            artist: "Radiohead".to_owned(),
            duration_ms: seconds.map(|seconds| seconds * 1000),
            album: None,
        }
    }

    fn candidate(id: &str, title: &str, seconds: Option<i64>) -> Candidate {
        Candidate {
            id: id.to_owned(),
            title: title.to_owned(),
            duration_ms: seconds.map(|seconds| seconds * 1000),
            ..Candidate::default()
        }
    }

    fn chosen(wanted: &Wanted, candidates: &[Candidate]) -> Option<String> {
        choose(wanted, candidates).map(|candidate| candidate.id.clone())
    }

    #[test]
    fn the_candidate_of_the_right_length_is_chosen_over_other_versions() {
        let candidates = [
            candidate("live", "Karma Police (Live at Glastonbury)", Some(301)),
            candidate("album", "Karma Police", Some(264)),
            candidate("cover", "Karma Police", Some(215)),
        ];

        assert_eq!(
            chosen(&wanted("Karma Police", Some(262)), &candidates).as_deref(),
            Some("album")
        );
    }

    #[test]
    fn nothing_is_chosen_when_nothing_is_about_as_long() {
        let candidates = [
            candidate("live", "Karma Police", Some(301)),
            candidate("edit", "Karma Police", Some(250)),
            candidate("unknown", "Karma Police", None),
        ];

        assert_eq!(
            chosen(&wanted("Karma Police", Some(262)), &candidates),
            None
        );
    }

    #[test]
    fn a_long_track_is_allowed_proportionally_more_slack() {
        let symphony = wanted("Symphony", Some(1200));

        // Two percent of twenty minutes is 24 seconds.
        assert!(chosen(&symphony, &[candidate("a", "Symphony", Some(1220))]).is_some());
        assert!(chosen(&symphony, &[candidate("a", "Symphony", Some(1230))]).is_none());
    }

    #[test]
    fn among_candidates_of_the_right_length_a_matching_title_wins() {
        let candidates = [
            candidate("other", "Paranoid Android", Some(262)),
            candidate("right", "Karma Police (Remastered)", Some(263)),
        ];

        assert_eq!(
            chosen(&wanted("Karma Police", Some(262)), &candidates).as_deref(),
            Some("right")
        );
    }

    #[test]
    fn a_title_written_differently_still_matches_on_length() {
        // The catalog names the hidden track; the upload does not.
        let candidates = [candidate("only", "Motion Picture Soundtrack", Some(420))];

        assert_eq!(
            chosen(
                &wanted("Motion Picture Soundtrack / [untitled]", Some(419)),
                &candidates
            )
            .as_deref(),
            Some("only")
        );
    }

    #[test]
    fn the_artists_own_song_is_taken_when_the_catalog_has_its_length_wrong() {
        // The catalog says 2:20. YouTube Music's song is 2:13, and the
        // same search turns up the band's "Dividing By Zero", 2:22.
        let wanted = Wanted {
            title: "What Happened to You".to_owned(),
            artist: "The Offspring".to_owned(),
            duration_ms: Some(140_000),
            album: Some("Ixnay on the Hombre".to_owned()),
        };
        let song = |id: &str, title: &str, seconds: i64, artist: &str| Candidate {
            detail: Some(artist.to_owned()),
            ..candidate(id, title, Some(seconds))
        };
        let candidates = [
            song(
                "song",
                "What Happened to You?",
                133,
                "The Offspring - Topic",
            ),
            song("other", "Dividing By Zero", 142, "The Offspring"),
            song("theirs", "What Happened to You?", 135, "Someone Else"),
            song("live", "What Happened to You? (Live)", 150, "The Offspring"),
            song("far", "What Happened to You?", 120, "The Offspring"),
            song(
                "remaster",
                "What Happened to You? (2008 Remaster)",
                133,
                "The Offspring",
            ),
        ];
        assert_eq!(chosen(&wanted, &candidates).as_deref(), Some("song"));
        assert_eq!(
            chosen(&wanted, &candidates[1..]).as_deref(),
            Some("remaster")
        );
        // Without it, nothing: not another of the band's songs as long, nor
        // someone else's of that name, a live take, or one far shorter.
        assert_eq!(chosen(&wanted, &candidates[1..5]), None);
        // Nor one as long that shares only a word of its name.
        assert_eq!(
            chosen(
                &wanted,
                &[song(
                    "kid",
                    "You're Gonna Go Far, Kid",
                    140,
                    "The Offspring"
                )]
            ),
            None
        );
    }

    #[test]
    fn an_instrumental_as_long_as_the_song_is_never_taken_for_it() {
        let secret_knock = Wanted {
            title: "Secret Knock".to_owned(),
            artist: "Aesop Rock".to_owned(),
            duration_ms: Some(212_533),
            album: Some("Black Hole Superette".to_owned()),
        };
        let candidates = [
            candidate("instrumental", "Secret Knock (Instrumental)", Some(213)),
            candidate("karaoke", "Secret Knock (Karaoke Version)", Some(212)),
            candidate("acapella", "Secret Knock - Acapella", Some(212)),
            candidate("song", "Secret Knock", Some(213)),
        ];
        assert_eq!(chosen(&secret_knock, &candidates).as_deref(), Some("song"));
        // Nor when the song itself is missing: then nothing fits.
        assert_eq!(chosen(&secret_knock, &candidates[..3]), None);
        // Not by length alone either, under another title.
        assert_eq!(
            chosen(
                &secret_knock,
                &[candidate("other", "Untitled (Instrumental)", Some(212))]
            ),
            None
        );
        // Nor without a length to go by.
        let unknown_length = Wanted {
            duration_ms: None,
            ..secret_knock.clone()
        };
        assert_eq!(
            chosen(&unknown_length, &candidates).as_deref(),
            Some("song")
        );
        assert!(!fits_well(&secret_knock, &candidates[0]));
        assert!(fits_well(&secret_knock, &candidates[3]));
    }

    #[test]
    fn an_instrumental_track_takes_the_instrumental() {
        let instrumental = Wanted {
            title: "Secret Knock (instrumental)".to_owned(),
            artist: "Aesop Rock".to_owned(),
            duration_ms: Some(212_533),
            album: Some("Black Hole Superette".to_owned()),
        };
        let candidates = [
            candidate("song", "Secret Knock", Some(213)),
            candidate("inst", "Secret Knock (Inst.)", Some(212)),
            candidate("instrumental", "Secret Knock (Instrumental)", Some(213)),
        ];
        assert_eq!(
            chosen(&instrumental, &candidates).as_deref(),
            Some("instrumental")
        );
        // The song is not it, even when it is all there is.
        assert_eq!(chosen(&instrumental, &candidates[..1]), None);
        // However the take is spelled.
        assert_eq!(
            chosen(&instrumental, &candidates[..2]).as_deref(),
            Some("inst")
        );

        // A track of an album of instrumentals, whose own title does not
        // say so, takes an upload that does, and the plain one too.
        let on_instrumentals = Wanted {
            title: "Secret Knock".to_owned(),
            album: Some("Black Hole Superette Instrumentals".to_owned()),
            ..instrumental
        };
        assert_eq!(
            chosen(&on_instrumentals, &candidates[2..]).as_deref(),
            Some("instrumental")
        );
        assert_eq!(
            chosen(&on_instrumentals, &candidates[..1]).as_deref(),
            Some("song")
        );
    }

    #[test]
    fn a_live_take_found_first_is_not_taken_for_the_studio_song() {
        // YouTube Music's search had the concert first, as long as the
        // catalog says the song is, and the album's own song seven seconds
        // shorter.
        let settle = Wanted {
            title: "Settle".to_owned(),
            artist: "Two Door Cinema Club".to_owned(),
            duration_ms: Some(239_007),
            album: Some("Beacon".to_owned()),
        };
        let song = |id: &str, title: &str, seconds: i64| Candidate {
            detail: Some("Two Door Cinema Club".to_owned()),
            ..candidate(id, title, Some(seconds))
        };
        let candidates = [
            song(
                "live",
                "Settle (Live at Brixton Academy, London, 2012)",
                239,
            ),
            song("song", "Settle", 232),
        ];
        assert_eq!(chosen(&settle, &candidates).as_deref(), Some("song"));
        assert!(!fits_well(&settle, &candidates[0]));
        // Nor when the song itself is missing, however the upload says so.
        for title in [
            "Settle (Live at Brixton Academy, London, 2012)",
            "Settle - Live",
            "Settle [LIVE]",
            "Settle (BBC Live Session)",
        ] {
            assert_eq!(
                chosen(&settle, &[song("live", title, 239)]),
                None,
                "{title}"
            );
        }
        // Nor on a song on no album.
        let alone = Wanted {
            album: None,
            ..settle.clone()
        };
        assert_eq!(chosen(&alone, &candidates).as_deref(), Some("song"));
    }

    #[test]
    fn a_song_of_a_concert_takes_its_live_take() {
        let settle = Wanted {
            title: "Settle".to_owned(),
            artist: "Two Door Cinema Club".to_owned(),
            duration_ms: Some(276_000),
            album: Some("Live at Brixton Academy".to_owned()),
        };
        let candidates = [
            candidate("song", "Settle", Some(232)),
            candidate("live", "Settle (Live at Brixton Academy)", Some(276)),
        ];
        assert_eq!(chosen(&settle, &candidates).as_deref(), Some("live"));
        // A concert named for its date is one too.
        let dated = Wanted {
            album: Some("2012-12-14: Brixton Academy, London".to_owned()),
            ..settle.clone()
        };
        assert_eq!(chosen(&dated, &candidates).as_deref(), Some("live"));
        // And a song whose own title says so, on any album.
        let titled = Wanted {
            title: "Settle (Live)".to_owned(),
            album: Some("Beacon".to_owned()),
            ..settle
        };
        assert_eq!(chosen(&titled, &candidates).as_deref(), Some("live"));
    }

    #[test]
    fn a_song_named_live_is_still_told_from_its_live_take() {
        let live_forever = Wanted {
            title: "Live Forever".to_owned(),
            artist: "Oasis".to_owned(),
            duration_ms: Some(276_000),
            album: Some("Definitely Maybe".to_owned()),
        };
        let candidates = [
            candidate("live", "Live Forever (Live at Knebworth)", Some(276)),
            candidate("song", "Live Forever", Some(276)),
        ];
        assert_eq!(chosen(&live_forever, &candidates).as_deref(), Some("song"));
        assert!(fits_well(
            &live_forever,
            &candidate("video", "Oasis - Live Forever (Official Video)", Some(277))
        ));

        // Nor is the band Live's name a take.
        let lightning = Wanted {
            title: "Lightning Crashes".to_owned(),
            artist: "Live".to_owned(),
            duration_ms: Some(325_000),
            album: Some("Throwing Copper".to_owned()),
        };
        let video = |title: &str| Candidate {
            detail: Some("Live".to_owned()),
            ..candidate("video", title, Some(325))
        };
        assert!(video_fits(
            &lightning,
            &video("Live - Lightning Crashes (Official Music Video)")
        ));
        assert!(!fits_well(
            &lightning,
            &video("Live - Lightning Crashes (Live at Woodstock 1999)")
        ));
    }

    #[test]
    fn a_video_stands_for_a_track_only_when_more_than_its_title_fits() {
        let lullaby = Wanted {
            title: "Lullaby of Open Eyes".to_owned(),
            artist: "NicolArmarfi & CplCrud".to_owned(),
            duration_ms: Some(189_000),
            album: Some("Katawa Shoujo Enigmatic Box of Sound".to_owned()),
        };
        let video = |title: &str, seconds: i64, channel: Option<&str>| Candidate {
            title: title.to_owned(),
            duration_ms: Some(seconds * 1000),
            detail: channel.map(str::to_owned),
            ..Candidate::default()
        };

        // The game's name, or the artist's, in the title or the channel.
        assert!(video_fits(
            &lullaby,
            &video("Katawa Shoujo OST - Lullaby of Open Eyes", 190, None)
        ));
        assert!(video_fits(
            &lullaby,
            &video("NicolArmarfi & CplCrud // Lullaby of Open Eyes", 189, None)
        ));
        assert!(video_fits(
            &lullaby,
            &video("Lullaby of Open Eyes", 189, Some("NicolArmarfi"))
        ));
        // Nothing but the title.
        assert!(!video_fits(
            &lullaby,
            &video("Lullaby of Open Eyes", 189, Some("Someone"))
        ));
        // Not as long.
        assert!(!video_fits(
            &lullaby,
            &video(
                "Katawa Shoujo OST - Lullaby of Open Eyes [Extended 1.8 hour]",
                6480,
                None
            )
        ));
        // Another take, however long.
        assert!(!video_fits(
            &lullaby,
            &video(
                "Katawa Shoujo - Lullaby of Open Eyes (Piano Cover)",
                189,
                None
            )
        ));
        // Only "Original Soundtrack" in common says nothing.
        let theme = Wanted {
            title: "Main Theme".to_owned(),
            artist: "Someone".to_owned(),
            duration_ms: Some(120_000),
            album: Some("Some Game Original Soundtrack".to_owned()),
        };
        assert!(!video_fits(
            &theme,
            &video("Another Game Original Soundtrack - Main Theme", 120, None)
        ));
        // The artist's own upload of their piano take, or one from an album
        // of them.
        let raindrops = Wanted {
            title: "Raindrops and Puddles".to_owned(),
            artist: "88Bit".to_owned(),
            duration_ms: Some(396_977),
            album: Some("Katawa Shoujo Enigmatic Box of Sound".to_owned()),
        };
        let upload = "Raindrops and Puddles from Katawa Shoujo - Official Piano Collections";
        assert!(video_fits(&raindrops, &video(upload, 401, Some("88bit"))));
        assert!(!video_fits(
            &raindrops,
            &video(upload, 401, Some("Someone"))
        ));
        let mut collection = raindrops.clone();
        collection.album = Some("Katawa Shoujo Piano Collections".to_owned());
        assert!(video_fits(
            &collection,
            &video(upload, 401, Some("Someone"))
        ));
        // Without the track's length, a video is never taken.
        let mut unmeasured = lullaby.clone();
        unmeasured.duration_ms = None;
        assert!(!video_fits(
            &unmeasured,
            &video("Katawa Shoujo OST - Lullaby of Open Eyes", 190, None)
        ));
    }

    #[test]
    fn without_a_known_length_the_title_must_match() {
        let candidates = [
            candidate("other", "Paranoid Android", Some(262)),
            candidate("right", "karma police!", Some(500)),
        ];

        assert_eq!(
            chosen(&wanted("Karma Police", None), &candidates).as_deref(),
            Some("right")
        );
        assert_eq!(chosen(&wanted("Airbag", None), &candidates), None);
        // A title with no words in it matches nothing rather than everything.
        assert_eq!(chosen(&wanted("( )", None), &candidates), None);
    }
}
