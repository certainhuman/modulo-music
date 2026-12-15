//! Songs streamed from a source, downloaded from it once.
//!
//! When a song starts streaming, its audio is downloaded from the source
//! once, into a file of its own, and everything that wants it reads that
//! download as it arrives: every client the song is relayed to, the one
//! decode that works out its loudness and levels, and, when the server keeps
//! the song, the copy it keeps. Before, a streamed song could be fetched
//! from the source three times over.
//!
//! The download is asked for in bounded parts, as YouTube sends a file asked
//! for without a range at a crawl, and an address the source refuses is
//! looked up again. A client that jumps far ahead of what has arrived is
//! answered straight from the source, so that it does not wait for the rest.
//! A file goes once nobody has used it for a while, and whatever an
//! interrupted server left behind is cleared away when it starts.
//!
//! Until it goes, it is what a song plays from, also once the server has
//! kept a copy of it: the copy is another file, and a player that began
//! with the download is still reading it, a part at a time, when the copy
//! is made. A part of the copy after a part of the download is noise to a
//! player, which gives the song up there.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use axum::body::Body;
use axum::http::header::{ACCEPT_RANGES, CONTENT_LENGTH, CONTENT_RANGE, CONTENT_TYPE};
use axum::http::{HeaderValue, StatusCode};
use axum::response::Response;
use modulo_core::levels::Levels;
use modulo_core::loudness::Analysis;
use tokio::io::{AsyncReadExt as _, AsyncSeekExt as _, AsyncWriteExt as _};
use tokio::sync::watch;
use uuid::Uuid;

use crate::fetch::upgrade::Offer;
use crate::fetch::{BoxFuture, Streamed, StreamedCopy, Wanted};
use crate::loudness::{Analyzer, Outcome};
use crate::source_levels::SourceLevels;
use crate::stream::{Found, StreamKey, StreamResolver};

/// How much of a song is asked for at a time.
const PART: u64 = 4 * 1024 * 1024;
/// How many times a part is asked for, looking the song up again between.
const TRIES: u32 = 3;
/// How far beyond what has arrived a client may ask to start before it is
/// answered straight from the source.
const FAR: u64 = 2 * 1024 * 1024;
/// How much is read from the file at a time for a client.
const READ: u64 = 64 * 1024;
/// How long a download nobody uses is kept: a song played again, or read
/// on by a player that paused, need not be fetched again.
const IDLE: Duration = Duration::from_secs(10 * 60);
/// How often downloads nobody uses are looked for.
const SWEEP_EVERY: Duration = Duration::from_secs(60);
/// How long the copy kept of a song waits for its loudness and levels.
const ANALYSIS_WAIT: Duration = Duration::from_secs(60);
/// How much more of a song has to arrive before its levels so far are
/// worked out again: several seconds of it, at the rates sources send.
const MORE_FOR_LEVELS: u64 = 128 * 1024;
/// The header that says a response is streamed from a source.
const STREAMED: &str = "x-modulo-streamed";

/// Where a download has got to.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Fetching {
    Running,
    Done,
    /// It stopped, and why.
    Failed(String),
}

/// What has arrived of a download.
#[derive(Debug, Clone)]
pub struct Progress {
    /// Bytes in the file so far.
    pub written: u64,
    /// How long the file is, once the source has said.
    pub total: Option<u64>,
    pub content_type: Option<String>,
    pub state: Fetching,
}

/// How a client is to be answered.
pub enum Answer {
    /// From the download.
    Response(Response),
    /// It asked far ahead of what has arrived: straight from the source,
    /// for these bytes when they are known. A range given by how much of the
    /// end is wanted is given as where it starts, as YouTube does not take
    /// the other.
    Far(Option<String>),
}

/// The songs streamed lately, each downloaded once.
pub struct SourceFetches {
    folder: PathBuf,
    ffmpeg: PathBuf,
    analyzer: Arc<Analyzer>,
    levels: SourceLevels,
    fetches: Mutex<HashMap<String, Arc<SourceFetch>>>,
}

/// One song's download.
pub struct SourceFetch {
    name: String,
    file: PathBuf,
    progress: watch::Sender<Progress>,
    /// Its loudness and levels, once decoded.
    analysis: watch::Sender<Option<Result<Arc<Analysis>, String>>>,
    /// The levels of what had arrived when last asked for, and how much
    /// that was. Held while they are worked out, so that once is enough
    /// for everyone asking.
    so_far: tokio::sync::Mutex<Option<(u64, Arc<Levels>)>>,
    users: AtomicUsize,
    used: Mutex<Instant>,
}

impl SourceFetches {
    /// Downloads into `folder`, which is the server's own; `ffmpeg` decodes
    /// what is downloaded, and makes the copy kept of it.
    pub fn new(folder: PathBuf, ffmpeg: PathBuf) -> Self {
        Self {
            folder,
            analyzer: Arc::new(Analyzer::new(ffmpeg.clone())),
            ffmpeg,
            levels: SourceLevels::new(),
            fetches: Mutex::new(HashMap::new()),
        }
    }

    /// The levels of what streamed lately.
    pub fn levels(&self) -> &SourceLevels {
        &self.levels
    }

    /// Clears away what an interrupted server left, then lets go of
    /// downloads nobody uses, from now on.
    pub fn start(self: &Arc<Self>) {
        let cleared = self.clear_leftovers();
        if cleared > 0 {
            tracing::info!(cleared, "cleared away unfinished downloads of streams");
        }
        let fetches = Arc::downgrade(self);
        tokio::spawn(async move {
            loop {
                tokio::time::sleep(SWEEP_EVERY).await;
                let Some(fetches) = fetches.upgrade() else {
                    return;
                };
                fetches.sweep(IDLE);
            }
        });
    }

    /// Deletes every file in the folder, which nothing can be using yet.
    /// Returns how many there were.
    pub fn clear_leftovers(&self) -> usize {
        if let Err(error) = std::fs::create_dir_all(&self.folder) {
            tracing::error!(%error, folder = %self.folder.display(), "could not make the folder for streams");
            return 0;
        }
        let Ok(entries) = std::fs::read_dir(&self.folder) else {
            return 0;
        };
        entries
            .filter_map(Result::ok)
            .filter(|entry| entry.path().is_file())
            .filter(|entry| std::fs::remove_file(entry.path()).is_ok())
            .count()
    }

    /// Lets go of the downloads that have finished and that nobody has used
    /// for `idle`, deleting their files. Returns how many.
    pub fn sweep(&self, idle: Duration) -> usize {
        let mut fetches = self.fetches();
        let idle_ones: Vec<String> = fetches
            .iter()
            .filter(|(_, fetch)| fetch.is_idle(idle))
            .map(|(name, _)| name.clone())
            .collect();
        for name in &idle_ones {
            if let Some(fetch) = fetches.remove(name) {
                let _ = std::fs::remove_file(&fetch.file);
            }
        }
        idle_ones.len()
    }

    /// The download of what `found` streams, started now unless one is
    /// under way or finished. `key` and `wanted` find it again if the
    /// source refuses its address.
    pub fn fetch(
        self: &Arc<Self>,
        streams: Arc<StreamResolver>,
        key: StreamKey,
        wanted: Wanted,
        found: Found,
    ) -> Arc<SourceFetch> {
        let name = SourceLevels::key_of(&found);
        let fetch = {
            let mut fetches = self.fetches();
            if let Some(fetch) = fetches.get(&name)
                && !fetch.failed()
            {
                fetch.touch();
                return Arc::clone(fetch);
            }
            let file = self.folder.join(file_name(&name));
            let fetch = Arc::new(SourceFetch::new(name.clone(), file));
            fetches.insert(name.clone(), Arc::clone(&fetch));
            fetch
        };
        self.levels.working(&name);
        tokio::spawn(download(Arc::clone(&fetch), streams, key, wanted, found));
        tokio::spawn(decode(Arc::clone(self), Arc::clone(&fetch)));
        fetch
    }

    /// The download of `id` from `source`, if it streamed lately.
    pub fn of(&self, source: &str, id: &str) -> Option<Arc<SourceFetch>> {
        self.fetches().get(&format!("{source}:{id}")).cloned()
    }

    /// The download called `name`, as [`SourceFetch::name`] has it, if all
    /// of it arrived and it has not been let go of.
    pub fn finished(&self, name: &str) -> Option<Arc<SourceFetch>> {
        self.fetches()
            .get(name)
            .filter(|fetch| fetch.progress().state == Fetching::Done)
            .cloned()
    }

    /// The levels of as much of the download called `name` as has arrived,
    /// for drawing while the rest comes: worked out again only once a good
    /// deal more has. `None` if there is no such download, it failed, or
    /// too little of it has come to decode.
    pub async fn levels_so_far(&self, name: &str) -> Option<Arc<Levels>> {
        let fetch = self.fetches().get(name).cloned()?;
        let mut so_far = fetch.so_far.lock().await;
        let written = {
            let progress = fetch.progress.borrow();
            if matches!(progress.state, Fetching::Failed(_)) {
                return None;
            }
            progress.written
        };
        if written == 0 {
            return None;
        }
        if let Some((at, levels)) = so_far.as_ref()
            && written < at + MORE_FOR_LEVELS
        {
            return Some(Arc::clone(levels));
        }
        let _holding = fetch.hold();
        let analyzer = Arc::clone(&self.analyzer);
        let file = fetch.file.clone();
        let levels = tokio::task::spawn_blocking(move || analyzer.levels_so_far(&file))
            .await
            .ok()
            .flatten()
            .map(Arc::new);
        match levels {
            Some(levels) => {
                *so_far = Some((written, Arc::clone(&levels)));
                Some(levels)
            }
            // What was worked out before, if anything.
            None => so_far.as_ref().map(|(_, levels)| Arc::clone(levels)),
        }
    }

    fn fetches(&self) -> std::sync::MutexGuard<'_, HashMap<String, Arc<SourceFetch>>> {
        self.fetches
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// A copy of the finished download in `into`, in the container its
    /// audio is kept in, without re-encoding it: as yt-dlp would have
    /// fetched it.
    async fn copy(&self, fetch: &SourceFetch, into: &Path) -> Option<PathBuf> {
        let content_type = fetch.progress.borrow().content_type.clone();
        let extensions: &[&str] = match content_type.as_deref().map(mime_essence) {
            Some("audio/webm" | "video/webm") => &["opus", "ogg"],
            Some("audio/mp4" | "video/mp4" | "audio/m4a" | "audio/x-m4a") => &["m4a"],
            Some("audio/mpeg") => &["mp3"],
            Some("audio/ogg" | "audio/opus") => &["opus", "ogg"],
            _ => return None,
        };
        for extension in extensions {
            let file = into.join(format!("audio.{extension}"));
            let status = tokio::process::Command::new(&self.ffmpeg)
                .args(["-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-i"])
                .arg(&fetch.file)
                .args(["-map", "0:a:0", "-vn", "-c:a", "copy"])
                .arg(&file)
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .kill_on_drop(true)
                .status()
                .await;
            if status.is_ok_and(|status| status.success()) {
                return Some(file);
            }
            let _ = tokio::fs::remove_file(&file).await;
        }
        None
    }
}

impl Streamed for SourceFetches {
    fn copy_into<'a>(
        &'a self,
        offer: &'a Offer,
        into: &'a Path,
    ) -> BoxFuture<'a, Option<StreamedCopy>> {
        Box::pin(async move {
            let fetch = self.of(&offer.source, &offer.candidate.id)?;
            let _holding = fetch.hold();
            fetch.finished().await.ok()?;
            let file = self.copy(&fetch, into).await?;
            let analysis = fetch.analysis(ANALYSIS_WAIT).await;
            Some(StreamedCopy { file, analysis })
        })
    }
}

impl SourceFetch {
    fn new(name: String, file: PathBuf) -> Self {
        let (progress, _) = watch::channel(Progress {
            written: 0,
            total: None,
            content_type: None,
            state: Fetching::Running,
        });
        let (analysis, _) = watch::channel(None);
        Self {
            name,
            file,
            progress,
            analysis,
            so_far: tokio::sync::Mutex::new(None),
            users: AtomicUsize::new(0),
            used: Mutex::new(Instant::now()),
        }
    }

    /// The source's name for it, such as `youtube:<video ID>`.
    pub fn name(&self) -> &str {
        &self.name
    }

    pub fn progress(&self) -> Progress {
        self.progress.borrow().clone()
    }

    fn failed(&self) -> bool {
        matches!(self.progress.borrow().state, Fetching::Failed(_))
    }

    fn touch(&self) {
        *self
            .used
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = Instant::now();
    }

    fn is_idle(&self, idle: Duration) -> bool {
        self.progress.borrow().state != Fetching::Running
            && self.users.load(Ordering::SeqCst) == 0
            && self
                .used
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .elapsed()
                >= idle
    }

    /// Keeps the file while the holding lasts.
    fn hold(self: &Arc<Self>) -> Holding {
        self.users.fetch_add(1, Ordering::SeqCst);
        self.touch();
        Holding(Arc::clone(self))
    }

    /// Waits for the download to end: `Ok` if all of it arrived.
    pub async fn finished(&self) -> Result<(), String> {
        let mut progress = self.progress.subscribe();
        let ended = progress
            .wait_for(|progress| progress.state != Fetching::Running)
            .await
            .map_err(|_| "The download was let go of.".to_owned())?;
        match &ended.state {
            Fetching::Failed(reason) => Err(reason.clone()),
            _ => Ok(()),
        }
    }

    /// Its loudness and levels, waiting up to `wait` for them to be decoded.
    async fn analysis(&self, wait: Duration) -> Option<Analysis> {
        let mut analysis = self.analysis.subscribe();
        let decoded = tokio::time::timeout(wait, analysis.wait_for(Option::is_some))
            .await
            .ok()?
            .ok()?;
        match decoded.as_ref()? {
            Ok(analysis) => Some(Analysis::clone(analysis)),
            Err(_) => None,
        }
    }

    /// Answers a request for `range` of the song, or all of it, from the
    /// download, as it arrives. `Err` says why there is nothing to send.
    pub async fn answer(
        self: &Arc<Self>,
        range: Option<&HeaderValue>,
        asked_for_part: bool,
    ) -> Result<Answer, String> {
        self.touch();
        // A jump far ahead goes straight to the source, without waiting for
        // even the first of the download.
        let now = self.progress();
        if now.state == Fetching::Running
            && asked_start(range).is_some_and(|start| start > now.written + FAR)
        {
            return Ok(Answer::Far(None));
        }
        let mut progress = self.progress.subscribe();
        // Its length is known once the source first answers.
        let known = progress
            .wait_for(|progress| progress.total.is_some() || progress.state != Fetching::Running)
            .await
            .map_err(|_| "The download was let go of.".to_owned())?
            .clone();
        if let Fetching::Failed(reason) = &known.state
            && known.written == 0
        {
            return Err(reason.clone());
        }
        let total = known.total.unwrap_or(known.written);
        let content_type = known
            .content_type
            .clone()
            .unwrap_or_else(|| "application/octet-stream".to_owned());
        let Some((start, end)) = wanted_range(range, total) else {
            let mut response = Response::new(Body::empty());
            *response.status_mut() = StatusCode::RANGE_NOT_SATISFIABLE;
            insert(&mut response, CONTENT_RANGE, &format!("bytes */{total}"));
            return Ok(Answer::Response(response));
        };
        if known.state == Fetching::Running && start > known.written + FAR {
            return Ok(Answer::Far(Some(format!("bytes={start}-{}", end - 1))));
        }

        let reading = Reading {
            _holding: self.hold(),
            fetch: Arc::clone(self),
            progress,
            file: None,
            position: start,
            end,
            stopped: false,
        };
        let body = Body::from_stream(futures_util::stream::unfold(reading, Reading::next));
        let mut response = Response::new(body);
        let whole = start == 0 && end == total;
        if asked_for_part || !whole {
            *response.status_mut() = StatusCode::PARTIAL_CONTENT;
            insert(
                &mut response,
                CONTENT_RANGE,
                &format!("bytes {start}-{}/{total}", end.saturating_sub(1)),
            );
        }
        insert(&mut response, CONTENT_LENGTH, &(end - start).to_string());
        insert(&mut response, CONTENT_TYPE, &content_type);
        insert(&mut response, ACCEPT_RANGES, "bytes");
        response
            .headers_mut()
            .insert(STREAMED, HeaderValue::from_static("true"));
        Ok(Answer::Response(response))
    }
}

/// Keeps a download's file from being let go of.
struct Holding(Arc<SourceFetch>);

impl Drop for Holding {
    fn drop(&mut self) {
        self.0.touch();
        self.0.users.fetch_sub(1, Ordering::SeqCst);
    }
}

/// A client's read of a download, `[position, end)`.
struct Reading {
    _holding: Holding,
    fetch: Arc<SourceFetch>,
    progress: watch::Receiver<Progress>,
    file: Option<tokio::fs::File>,
    position: u64,
    end: u64,
    stopped: bool,
}

impl Reading {
    async fn next(mut self) -> Option<(std::io::Result<Vec<u8>>, Self)> {
        if self.stopped || self.position >= self.end {
            return None;
        }
        let position = self.position;
        let arrived = match self
            .progress
            .wait_for(|progress| progress.written > position || progress.state != Fetching::Running)
            .await
        {
            Ok(progress) => progress.written,
            Err(_) => 0,
        };
        if arrived <= position {
            // The download stopped before it got here.
            self.stopped = true;
            return Some((Err(std::io::Error::other("the download stopped")), self));
        }
        let count = (arrived.min(self.end) - position).min(READ) as usize;
        let read = self.read(position, count).await;
        match read {
            Ok(bytes) => {
                self.position += bytes.len() as u64;
                Some((Ok(bytes), self))
            }
            Err(error) => {
                self.stopped = true;
                Some((Err(error), self))
            }
        }
    }

    async fn read(&mut self, position: u64, count: usize) -> std::io::Result<Vec<u8>> {
        if self.file.is_none() {
            let mut file = tokio::fs::File::open(&self.fetch.file).await?;
            file.seek(std::io::SeekFrom::Start(position)).await?;
            self.file = Some(file);
        }
        let file = self.file.as_mut().expect("just opened");
        let mut bytes = vec![0; count];
        file.read_exact(&mut bytes).await?;
        Ok(bytes)
    }
}

/// Downloads what `found` streams into the fetch's file, and says how it
/// ended.
async fn download(
    fetch: Arc<SourceFetch>,
    streams: Arc<StreamResolver>,
    key: StreamKey,
    wanted: Wanted,
    mut found: Found,
) {
    let started = Instant::now();
    let ended = download_into(&fetch, &streams, key, &wanted, &mut found).await;
    match &ended {
        Ok(()) => tracing::debug!(
            stream = %fetch.name,
            bytes = fetch.progress.borrow().written,
            after_ms = started.elapsed().as_millis() as u64,
            "downloaded a stream"
        ),
        Err(reason) => {
            tracing::warn!(stream = %fetch.name, %reason, "could not download a stream");
        }
    }
    fetch.progress.send_modify(|progress| {
        progress.state = match ended {
            Ok(()) => Fetching::Done,
            Err(reason) => Fetching::Failed(reason),
        };
        if progress.state == Fetching::Done {
            progress.total = Some(progress.written);
        }
    });
}

async fn download_into(
    fetch: &SourceFetch,
    streams: &StreamResolver,
    key: StreamKey,
    wanted: &Wanted,
    found: &mut Found,
) -> Result<(), String> {
    if let Some(folder) = fetch.file.parent() {
        tokio::fs::create_dir_all(folder)
            .await
            .map_err(|error| format!("could not make a folder for the stream: {error}"))?;
    }
    let mut file = tokio::fs::File::create(&fetch.file)
        .await
        .map_err(|error| format!("could not make a file for the stream: {error}"))?;
    let mut offset: u64 = 0;
    loop {
        let range = format!("bytes={offset}-{}", offset + PART - 1);
        let mut answer = open_part(streams, key, wanted, found, &range).await?;
        let status = answer.status().as_u16();
        if status == 416 {
            // Nothing past where it got to.
            break;
        }
        if offset == 0 {
            let total = if status == 206 {
                answer
                    .headers()
                    .get(CONTENT_RANGE)
                    .and_then(|value| value.to_str().ok())
                    .and_then(|value| value.rsplit('/').next())
                    .and_then(|total| total.parse::<u64>().ok())
            } else {
                answer.content_length()
            };
            let content_type = answer
                .headers()
                .get(CONTENT_TYPE)
                .and_then(|value| value.to_str().ok())
                .map(str::to_owned);
            fetch.progress.send_modify(|progress| {
                progress.total = total;
                progress.content_type = content_type;
            });
        }
        let mut received: u64 = 0;
        while let Some(chunk) = streams.next_chunk(&mut answer).await? {
            file.write_all(&chunk)
                .await
                .map_err(|error| format!("could not write the stream down: {error}"))?;
            // Readers read the file, so it is written through first.
            file.flush()
                .await
                .map_err(|error| format!("could not write the stream down: {error}"))?;
            received += chunk.len() as u64;
            fetch
                .progress
                .send_modify(|progress| progress.written += chunk.len() as u64);
        }
        offset += received;
        let total = fetch.progress.borrow().total;
        let all = match total {
            Some(total) => offset >= total,
            None => received < PART,
        };
        // All of it at once, the last part, or nothing more coming.
        if status == 200 || all || received == 0 {
            break;
        }
    }
    file.sync_all().await.ok();
    Ok(())
}

/// Asks the source for `range`. An address it refuses, as it sometimes
/// does, is looked up again, and the part asked for afresh.
async fn open_part(
    streams: &StreamResolver,
    key: StreamKey,
    wanted: &Wanted,
    found: &mut Found,
    range: &str,
) -> Result<reqwest::Response, String> {
    let range = HeaderValue::from_str(range).map_err(|error| error.to_string())?;
    let mut tries = 1;
    loop {
        let refused = match streams.open(found, Some(&range)).await {
            Ok(answer) if answer.status().is_success() || answer.status().as_u16() == 416 => {
                return Ok(answer);
            }
            Ok(answer) if matches!(answer.status().as_u16(), 403 | 404 | 410) => format!(
                "The source of the stream answered with HTTP {}.",
                answer.status().as_u16()
            ),
            Ok(answer) => {
                return Err(format!(
                    "The source of the stream answered with HTTP {}.",
                    answer.status().as_u16()
                ));
            }
            Err(reason) => reason,
        };
        if tries >= TRIES {
            return Err(refused);
        }
        tries += 1;
        // The address has expired or been refused: find it again.
        streams.refused(key, found);
        *found = streams.resolve(key, wanted).await?;
    }
}

/// Decodes the download once it has all arrived, for its loudness and
/// levels.
async fn decode(fetches: Arc<SourceFetches>, fetch: Arc<SourceFetch>) {
    let decoded = match fetch.finished().await {
        Ok(()) => {
            let _holding = fetch.hold();
            let analyzer = Arc::clone(&fetches.analyzer);
            let file = fetch.file.clone();
            match tokio::task::spawn_blocking(move || analyzer.measure(&file, None, None)).await {
                Ok(Outcome::Measured(analysis)) => Ok(Arc::new(analysis)),
                Ok(Outcome::Failed(reason) | Outcome::Skipped(reason)) => Err(reason),
                Err(error) => Err(error.to_string()),
            }
        }
        Err(reason) => Err(reason),
    };
    match &decoded {
        Ok(analysis) => fetches
            .levels
            .ready(&fetch.name, Arc::new(analysis.levels.clone())),
        Err(reason) => {
            tracing::warn!(stream = %fetch.name, %reason, "could not decode a stream");
            fetches.levels.failed(&fetch.name);
        }
    }
    fetch.analysis.send_replace(Some(decoded));
}

/// The bytes `[start, end)` a `Range` header asks for of `total`, or all of
/// them without one. `None` if it asks for none of them.
fn wanted_range(range: Option<&HeaderValue>, total: u64) -> Option<(u64, u64)> {
    let Some(range) = range.and_then(|range| range.to_str().ok()) else {
        return Some((0, total));
    };
    let Some(spec) = range.trim().strip_prefix("bytes=") else {
        return Some((0, total));
    };
    // Several ranges at once are answered with the whole.
    if spec.contains(',') {
        return Some((0, total));
    }
    let (first, last) = spec.split_once('-')?;
    let (start, end) = match (first.trim(), last.trim()) {
        ("", suffix) => {
            let suffix: u64 = suffix.parse().ok()?;
            (total.saturating_sub(suffix), total)
        }
        (first, "") => (first.parse().ok()?, total),
        (first, last) => {
            let last: u64 = last.parse().ok()?;
            (first.parse().ok()?, last.saturating_add(1).min(total))
        }
    };
    (start < end).then_some((start, end))
}

/// Where a `Range` header asks to start, when it says.
fn asked_start(range: Option<&HeaderValue>) -> Option<u64> {
    let spec = range?.to_str().ok()?.trim().strip_prefix("bytes=")?;
    let (first, _) = spec.split_once('-')?;
    first.trim().parse().ok()
}

/// A file name for a download of `name`, unique to this download.
fn file_name(name: &str) -> String {
    let readable: String = name
        .chars()
        .map(|character| {
            if character.is_ascii_alphanumeric() || matches!(character, '-' | '_') {
                character
            } else {
                '_'
            }
        })
        .take(80)
        .collect();
    format!("{readable}-{}.download", Uuid::now_v7().simple())
}

fn mime_essence(content_type: &str) -> &str {
    content_type.split(';').next().unwrap_or("").trim()
}

fn insert(response: &mut Response, name: axum::http::HeaderName, value: &str) {
    if let Ok(value) = HeaderValue::from_str(value) {
        response.headers_mut().insert(name, value);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn range(value: &str) -> Option<(u64, u64)> {
        wanted_range(Some(&HeaderValue::from_str(value).unwrap()), 5000)
    }

    #[test]
    fn ranges_are_read_as_players_send_them() {
        assert_eq!(wanted_range(None, 5000), Some((0, 5000)));
        assert_eq!(range("bytes=0-"), Some((0, 5000)));
        assert_eq!(range("bytes=1000-"), Some((1000, 5000)));
        assert_eq!(range("bytes=1000-1999"), Some((1000, 2000)));
        assert_eq!(range("bytes=4000-9999"), Some((4000, 5000)));
        assert_eq!(range("bytes=-500"), Some((4500, 5000)));
        assert_eq!(range("bytes=5000-"), None);
        assert_eq!(range("bytes=0-99,200-299"), Some((0, 5000)));
        assert_eq!(range("bytes=x-"), None);
        let start = |value| asked_start(Some(&HeaderValue::from_static(value)));
        assert_eq!(start("bytes=3000000-"), Some(3_000_000));
        assert_eq!(start("bytes=-500"), None);
        assert_eq!(asked_start(None), None);
    }

    #[test]
    fn file_names_are_tame_and_unique() {
        let one = file_name("youtube:a/b?c");
        let two = file_name("youtube:a/b?c");
        assert!(one.starts_with("youtube_a_b_c-"), "{one}");
        assert!(one.ends_with(".download"));
        assert_ne!(one, two);
    }
}
