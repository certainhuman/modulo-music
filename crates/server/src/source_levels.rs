//! Levels of songs streamed from a source before the server has a file of
//! its own, so that bars move with them from their first play.
//!
//! When a song starts streaming, the same audio is read once more from the
//! source, decoded by ffmpeg and turned into levels, which usually takes a
//! few seconds. They are kept in memory, for the songs played lately, under
//! the source's own name for the audio, such as `youtube:<video ID>`. A
//! rendition the server keeps of the song says where it came from, so the
//! kept file has them too until its own are worked out (see
//! [`SourceLevels::key_of_rendition`]). Songs played from radio, which the
//! server does not keep, have them all the same.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use modulo_core::levels::{Levels, LevelsMeter};
use reqwest::header::{CONTENT_RANGE, HeaderValue};
use tokio::io::{AsyncReadExt as _, AsyncWriteExt as _};
use tokio::process::ChildStdin;

use crate::loudness::F32Frames;
use crate::stream::{Found, StreamKey, StreamResolver};

/// How many songs' levels are kept: about 5 MB.
const KEPT: usize = 64;
/// How long a failure is remembered before trying again.
const REMEMBER_FAILURES_FOR: Duration = Duration::from_secs(2 * 60);
/// ffmpeg resamples to this, in mono: all the levels need.
const RATE: u32 = 48_000;
/// How much of ffmpeg's complaint to keep.
const MAX_ERROR_LENGTH: usize = 300;
/// How much of a stream is asked for at a time.
const PART: u64 = 4 * 1024 * 1024;
/// How many times a part is asked for before giving up.
const TRIES: u32 = 3;

/// What is known of a stream's levels.
#[derive(Debug, Clone)]
pub enum SourceLevelsState {
    Ready(Arc<Levels>),
    /// Being worked out now.
    Working,
    /// They could not be worked out, lately.
    Failed,
    /// Nothing has been tried.
    Unknown,
}

enum Entry {
    Working,
    Ready(Arc<Levels>),
    Failed(Instant),
}

/// The levels of streams played lately.
pub struct SourceLevels {
    /// `None` when streams' levels are not worked out at all.
    ffmpeg: Option<PathBuf>,
    entries: Mutex<HashMap<String, (Entry, u64)>>,
    clock: Mutex<u64>,
}

impl SourceLevels {
    /// `ffmpeg` decodes what the sources send.
    pub fn new(ffmpeg: PathBuf) -> Self {
        Self {
            ffmpeg: Some(ffmpeg),
            entries: Mutex::new(HashMap::new()),
            clock: Mutex::new(0),
        }
    }

    /// Works nothing out: streams have no levels until the server keeps
    /// them. For tests that count what a source is asked.
    pub fn disabled() -> Self {
        Self {
            ffmpeg: None,
            entries: Mutex::new(HashMap::new()),
            clock: Mutex::new(0),
        }
    }

    /// The name of what `found` streams: its source and the source's own
    /// name for it.
    pub fn key_of(found: &Found) -> String {
        format!("{}:{}", found.source, found.candidate.id)
    }

    /// The name of the stream a rendition was kept from, by its provider and
    /// origin. A copy in the server's own folder has the source as its
    /// provider and the source's name for it as its origin; one saved into
    /// the music folder has both in its origin.
    pub fn key_of_rendition(provider: &str, origin: &str) -> String {
        if origin.contains(':') {
            origin.to_owned()
        } else {
            format!("{provider}:{origin}")
        }
    }

    pub fn get(&self, key: &str) -> SourceLevelsState {
        let tick = self.tick();
        let mut entries = self.entries();
        match entries.get_mut(key) {
            Some((Entry::Ready(levels), used)) => {
                *used = tick;
                SourceLevelsState::Ready(Arc::clone(levels))
            }
            Some((Entry::Working, _)) => SourceLevelsState::Working,
            Some((Entry::Failed(at), _)) if at.elapsed() < REMEMBER_FAILURES_FOR => {
                SourceLevelsState::Failed
            }
            _ => SourceLevelsState::Unknown,
        }
    }

    /// Starts working out the levels of what `found` streams for `key`,
    /// unless they are known, under way, or failed lately.
    pub fn start(self: &Arc<Self>, streams: Arc<StreamResolver>, key: StreamKey, found: Found) {
        let Some(ffmpeg) = self.ffmpeg.clone() else {
            return;
        };
        let stream_key = key;
        let key = Self::key_of(&found);
        let tick = self.tick();
        {
            // Looked at and claimed at once, so that the parts of one song
            // asked for together start it once.
            let mut entries = self.entries();
            let tried = match entries.get(&key) {
                None => false,
                Some((Entry::Failed(at), _)) => at.elapsed() < REMEMBER_FAILURES_FOR,
                Some(_) => true,
            };
            if tried {
                return;
            }
            entries.insert(key.clone(), (Entry::Working, tick));
        }
        let levels = Arc::clone(self);
        tokio::spawn(async move {
            let started = Instant::now();
            let outcome = work_out(&ffmpeg, streams, stream_key, found).await;
            let tick = levels.tick();
            let mut entries = levels.entries();
            match outcome {
                Ok(worked_out) => {
                    tracing::debug!(
                        %key,
                        frames = worked_out.frames(),
                        after_ms = started.elapsed().as_millis() as u64,
                        "worked out the levels of a stream"
                    );
                    entries.insert(key, (Entry::Ready(Arc::new(worked_out)), tick));
                }
                Err(reason) => {
                    tracing::warn!(%key, %reason, "could not work out the levels of a stream");
                    entries.insert(key, (Entry::Failed(Instant::now()), tick));
                }
            }
            // The songs played longest ago go, never one being worked out.
            while entries.len() > KEPT {
                let oldest = entries
                    .iter()
                    .filter(|(_, (entry, _))| !matches!(entry, Entry::Working))
                    .min_by_key(|(_, (_, used))| *used)
                    .map(|(key, _)| key.clone());
                let Some(oldest) = oldest else { break };
                entries.remove(&oldest);
            }
        });
    }
}

/// Reads what `found` streams from its source, decodes it with `ffmpeg` and
/// works out its levels.
async fn work_out(
    ffmpeg: &Path,
    streams: Arc<StreamResolver>,
    key: StreamKey,
    found: Found,
) -> Result<Levels, String> {
    let mut child = tokio::process::Command::new(ffmpeg)
        .args(["-hide_banner", "-loglevel", "error", "-i", "pipe:0"])
        .args([
            "-map",
            "0:a:0",
            "-vn",
            "-f",
            "f32le",
            "-acodec",
            "pcm_f32le",
        ])
        .args(["-ac", "1", "-ar", &RATE.to_string(), "pipe:1"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true)
        .spawn()
        .map_err(|error| format!("could not run ffmpeg ({}): {error}", ffmpeg.display()))?;

    let mut stdin = child.stdin.take().expect("stdin is piped");
    let feeding = tokio::spawn(async move {
        let fed = feed(&streams, key, found, &mut stdin).await;
        // Closing its input tells ffmpeg the audio has ended.
        drop(stdin);
        fed
    });
    let mut stderr = child.stderr.take().expect("stderr is piped");
    let complaints = tokio::spawn(async move {
        let mut text = String::new();
        let _ = stderr.read_to_string(&mut text).await;
        text
    });

    let mut meter = LevelsMeter::new(1, RATE).map_err(|error| error.to_string())?;
    let mut frames = F32Frames::new(1);
    let mut stdout = child.stdout.take().expect("stdout is piped");
    let mut bytes = vec![0u8; 64 * 1024];
    loop {
        let read = stdout
            .read(&mut bytes)
            .await
            .map_err(|error| error.to_string())?;
        if read == 0 {
            break;
        }
        meter.add(frames.take(&bytes[..read]));
    }
    let fed = feeding.await.map_err(|error| error.to_string())?;
    let status = child.wait().await.map_err(|error| error.to_string())?;
    let complaints = complaints.await.unwrap_or_default();
    // Part of a song would give levels that stop part way.
    fed?;
    if !status.success() {
        let said = complaints
            .lines()
            .last()
            .unwrap_or("it gave no reason")
            .trim();
        let mut reason = format!("ffmpeg could not decode the stream: {said}");
        reason.truncate(MAX_ERROR_LENGTH);
        return Err(reason);
    }
    let levels = meter.finish();
    if levels.frames() == 0 {
        return Err("The stream held no audio.".into());
    }
    Ok(levels)
}

/// Reads the stream into `into` a part at a time, as the stream itself is
/// read: YouTube sends a file asked for without a range at a crawl.
async fn feed(
    streams: &StreamResolver,
    key: StreamKey,
    mut found: Found,
    into: &mut ChildStdin,
) -> Result<(), String> {
    let mut offset: u64 = 0;
    loop {
        let range = format!("bytes={offset}-{}", offset + PART - 1);
        let mut answer = open_part(streams, key, &mut found, &range).await?;
        let status = answer.status().as_u16();
        if status == 416 {
            // Nothing past where it got to.
            return Ok(());
        }
        let total = answer
            .headers()
            .get(CONTENT_RANGE)
            .and_then(|value| value.to_str().ok())
            .and_then(|value| value.rsplit('/').next())
            .and_then(|total| total.parse::<u64>().ok());
        let mut received: u64 = 0;
        while let Some(chunk) = answer.chunk().await.map_err(|error| error.to_string())? {
            received += chunk.len() as u64;
            if into.write_all(&chunk).await.is_err() {
                // ffmpeg stopped reading: it says why.
                return Ok(());
            }
        }
        offset += received;
        // All of it at once, or the last part.
        if status == 200 || received < PART || total.is_some_and(|total| offset >= total) {
            return Ok(());
        }
    }
}

/// Asks the source for `range` of what `found` streams. An address the
/// source refuses, as it sometimes does, is tried again after a moment,
/// with whatever the stream has found since in its place.
async fn open_part(
    streams: &StreamResolver,
    key: StreamKey,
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
        tokio::time::sleep(Duration::from_secs(u64::from(tries))).await;
        tries += 1;
        if let Some(fresh) = streams.found_now(key) {
            *found = fresh;
        }
    }
}

impl SourceLevels {
    fn tick(&self) -> u64 {
        let mut clock = self
            .clock
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        *clock += 1;
        *clock
    }

    fn entries(&self) -> std::sync::MutexGuard<'_, HashMap<String, (Entry, u64)>> {
        self.entries
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}
