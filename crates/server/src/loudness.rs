//! Measuring how loud every rendition is, in the background, so that players
//! can even out the volume between tracks, and working out its levels from
//! moment to moment, so that they can draw bars that move with the music.
//! One decode of a file does both.
//!
//! A rendition is recorded first and measured afterwards: scanning a large
//! music folder should not wait for every file to be decoded. Measuring wakes
//! after each scan and each fetch, and also looks round every few minutes.
//! Renditions whose levels are by an older analysis, or that were measured
//! before levels existed, are gone through again, one at a time, until they
//! have them; one that someone starts to play meanwhile goes first.
//!
//! Files are decoded by `modulo-core` where it can. What it cannot decode,
//! Opus from YouTube among them, is decoded by ffmpeg, and measured by the
//! same code. So is AAC, which ffmpeg starts where players do.

use std::collections::HashMap;
use std::io::Read as _;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use modulo_core::levels::Levels;
use modulo_core::loudness::{Analysis, LoudnessError, Meters, analyze_file};
use serde::Serialize;
use sqlx::SqlitePool;
use tokio::sync::{Notify, Semaphore};
use uuid::Uuid;

use crate::catalog::store::{self, Unmeasured};
use crate::local::LocalLibrary;
use crate::storage::{AudioStore, rendition_file};

/// How often measuring looks for work when nothing has woken it, which picks
/// up files that could not be measured before, for instance because ffmpeg
/// was missing then.
const LOOK_AGAIN: Duration = Duration::from_secs(5 * 60);
/// Renditions read from the database at a time.
const BATCH: u32 = 32;
/// How much of ffmpeg's complaint to keep.
const MAX_ERROR_LENGTH: usize = 300;

/// What became of one attempt to measure a file.
#[derive(Debug)]
pub enum Outcome {
    /// Its levels, and its loudness unless it is silent.
    Measured(Analysis),
    /// The file cannot be measured as it is: it is silent, or nothing here
    /// can decode it. Not tried again until it changes.
    Failed(String),
    /// Something outside the file stood in the way, such as ffmpeg being
    /// missing or the file having gone. Tried again later.
    Skipped(String),
}

/// Measures files.
pub struct Analyzer {
    ffmpeg: PathBuf,
}

impl Analyzer {
    /// `ffmpeg` is the program used for files `modulo-core` cannot decode.
    pub fn new(ffmpeg: PathBuf) -> Self {
        Self { ffmpeg }
    }

    /// Measures the file at `path`. `channels` and `sample_rate_hz`, when
    /// known, keep ffmpeg's output as the file is. This blocks for as long as
    /// decoding takes.
    pub fn measure(
        &self,
        path: &Path,
        channels: Option<u32>,
        sample_rate_hz: Option<u32>,
    ) -> Outcome {
        // AAC begins with samples its encoder put there to prime a decoder.
        // Players skip them, as ffmpeg does and `modulo-core` does not, so
        // what it measured would be that much late: 14 to 23 ms on the files
        // tried, which shows in what is drawn. Where ffmpeg is there, it
        // decodes these.
        if is_primed(path)
            && let Ok(analysis) = analyze_with_ffmpeg(
                &self.ffmpeg,
                path,
                channels,
                sample_rate_hz,
                Decoding::Whole,
            )
        {
            return Outcome::Measured(analysis);
        }
        let own = match analyze_file(path) {
            Ok(analysis) => return Outcome::Measured(analysis),
            // Not a single sample in it.
            Err(LoudnessError::Silent) => return Outcome::Failed("The audio is silent.".into()),
            Err(LoudnessError::Io(error)) => {
                return Outcome::Skipped(format!("could not read the file: {error}"));
            }
            Err(error) => error,
        };
        match analyze_with_ffmpeg(
            &self.ffmpeg,
            path,
            channels,
            sample_rate_hz,
            Decoding::Whole,
        ) {
            Ok(analysis) => Outcome::Measured(analysis),
            Err(FfmpegError::Missing) => Outcome::Skipped(format!(
                "{own}, and ffmpeg ({}) is not there to try",
                self.ffmpeg.display()
            )),
            Err(FfmpegError::Failed(reason)) => Outcome::Failed(reason),
        }
    }

    /// The levels of as much of the file at `path` as has arrived, for one
    /// still being downloaded: ffmpeg decodes it up to where it stops. `None`
    /// without ffmpeg, or while too little has come to decode. This blocks
    /// for as long as decoding takes.
    pub fn levels_so_far(&self, path: &Path) -> Option<Levels> {
        analyze_with_ffmpeg(&self.ffmpeg, path, None, None, Decoding::Arriving)
            .ok()
            .map(|analysis| analysis.levels)
    }
}

/// How much of a file there is to decode.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Decoding {
    /// All of it: ffmpeg's complaints are the file's.
    Whole,
    /// What has arrived of it so far, which ends part way through. ffmpeg
    /// may call that an error; what it decoded before stands.
    Arriving,
}

/// Whether the file at `path` is one that holds AAC, by its name.
fn is_primed(path: &Path) -> bool {
    path.extension()
        .and_then(|extension| extension.to_str())
        .is_some_and(|extension| {
            ["m4a", "m4b", "m4r", "mp4", "aac"]
                .iter()
                .any(|primed| extension.eq_ignore_ascii_case(primed))
        })
}

enum FfmpegError {
    /// The program could not be started at all.
    Missing,
    Failed(String),
}

/// Turns 32-bit little-endian float samples, as ffmpeg writes them, into
/// whole frames: a read can end part way through a frame, and the rest of
/// it comes with the next.
pub(crate) struct F32Frames {
    frame_bytes: usize,
    carried: Vec<u8>,
    samples: Vec<f32>,
}

impl F32Frames {
    pub(crate) fn new(channels: u32) -> Self {
        Self {
            frame_bytes: 4 * channels.max(1) as usize,
            carried: Vec::new(),
            samples: Vec::new(),
        }
    }

    /// The whole frames `bytes` completes, interleaved.
    pub(crate) fn take(&mut self, bytes: &[u8]) -> &[f32] {
        self.carried.extend_from_slice(bytes);
        let whole = self.carried.len() - self.carried.len() % self.frame_bytes;
        self.samples.clear();
        self.samples.extend(
            self.carried[..whole]
                .chunks_exact(4)
                .map(|sample| f32::from_le_bytes([sample[0], sample[1], sample[2], sample[3]])),
        );
        self.carried.drain(..whole);
        &self.samples
    }
}

fn analyze_with_ffmpeg(
    program: &Path,
    path: &Path,
    channels: Option<u32>,
    sample_rate_hz: Option<u32>,
    decoding: Decoding,
) -> Result<Analysis, FfmpegError> {
    let channels = channels.filter(|&channels| channels > 0).unwrap_or(2);
    let rate = sample_rate_hz.filter(|&rate| rate > 0).unwrap_or(48_000);
    let mut child = Command::new(program)
        .args(["-nostdin", "-hide_banner", "-loglevel", "error", "-i"])
        .arg(path)
        .args([
            "-map",
            "0:a:0",
            "-vn",
            "-f",
            "f32le",
            "-acodec",
            "pcm_f32le",
        ])
        .args(["-ac", &channels.to_string(), "-ar", &rate.to_string(), "-"])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|error| match error.kind() {
            std::io::ErrorKind::NotFound | std::io::ErrorKind::PermissionDenied => {
                FfmpegError::Missing
            }
            _ => FfmpegError::Failed(format!("could not run ffmpeg: {error}")),
        })?;

    // Read what ffmpeg says on the side, so that it never stalls on a full
    // pipe while its audio is being read.
    let mut stderr = child.stderr.take().expect("stderr is piped");
    let complaints = std::thread::spawn(move || {
        let mut text = String::new();
        let _ = stderr.read_to_string(&mut text);
        text
    });

    let result = (|| {
        let mut meters = Meters::new(channels, rate).map_err(|error| error.to_string())?;
        let mut stdout = child.stdout.take().expect("stdout is piped");
        let mut bytes = vec![0u8; 64 * 1024];
        let mut frames = F32Frames::new(channels);
        loop {
            let read = stdout.read(&mut bytes).map_err(|error| error.to_string())?;
            if read == 0 {
                break;
            }
            meters
                .add(frames.take(&bytes[..read]))
                .map_err(|error| error.to_string())?;
        }
        let analysis = meters.finish().map_err(|error| error.to_string())?;
        if analysis.levels.frames() == 0 {
            return Err("The audio is silent.".to_owned());
        }
        Ok(analysis)
    })();

    let status = child.wait();
    let complaints = complaints.join().unwrap_or_default();
    match status {
        Ok(status) if status.success() => result.map_err(FfmpegError::Failed),
        Ok(_) if decoding == Decoding::Arriving && result.is_ok() => {
            result.map_err(FfmpegError::Failed)
        }
        Ok(_) | Err(_) => {
            let said = complaints
                .lines()
                .last()
                .unwrap_or("it gave no reason")
                .trim();
            let mut reason = format!("ffmpeg could not decode the file: {said}");
            reason.truncate(MAX_ERROR_LENGTH);
            Err(FfmpegError::Failed(reason))
        }
    }
}

/// How far measuring has got.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct LoudnessStatus {
    /// Whether a pass over the renditions is under way.
    pub running: bool,
    pub measured: u32,
    /// Renditions not measured yet, including ones skipped for now.
    pub waiting: u32,
    /// Renditions that cannot be measured until their file changes.
    pub failed: u32,
    /// How far working out levels has got, counted the same way.
    pub levels: LevelsCounts,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct LevelsCounts {
    pub measured: u32,
    pub waiting: u32,
    pub failed: u32,
}

/// What one pass over the unmeasured renditions did.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct PassReport {
    pub measured: u32,
    pub failed: u32,
    pub skipped: u32,
}

/// Works through renditions that have not been measured.
pub struct LoudnessWorker {
    db: SqlitePool,
    local: Option<Arc<LocalLibrary>>,
    audio: Arc<AudioStore>,
    analyzer: Arc<Analyzer>,
    wake: Arc<Notify>,
    running: AtomicBool,
    /// Renditions being measured ahead of their turn, and those that could
    /// not be, lately.
    hurried: Mutex<HashMap<Uuid, Hurried>>,
    /// One of those at a time.
    hurrying: Arc<Semaphore>,
}

enum Hurried {
    Working,
    /// It could not be measured just now.
    GaveUp(Instant),
}

/// How long a rendition that could not be measured ahead of its turn is
/// left before that is tried again.
const HURRY_AGAIN_AFTER: Duration = Duration::from_secs(10 * 60);

impl LoudnessWorker {
    pub fn new(
        db: SqlitePool,
        local: Option<Arc<LocalLibrary>>,
        audio: Arc<AudioStore>,
        analyzer: Analyzer,
    ) -> Self {
        Self {
            db,
            local,
            audio,
            analyzer: Arc::new(analyzer),
            wake: Arc::new(Notify::new()),
            running: AtomicBool::new(false),
            hurried: Mutex::new(HashMap::new()),
            hurrying: Arc::new(Semaphore::new(1)),
        }
    }

    /// Measures `rendition` ahead of its turn: asked for one whose levels
    /// are by an older analysis, as someone starts to play it, while the
    /// rest of the library waits its turn to be measured again.
    ///
    /// Says whether it is being measured, now or already. If not, it could
    /// not be, lately, and what there is of it will have to do.
    pub fn sooner(self: &Arc<Self>, rendition: Uuid) -> bool {
        {
            let mut hurried = self.hurried();
            match hurried.get(&rendition) {
                Some(Hurried::Working) => return true,
                Some(Hurried::GaveUp(at)) if at.elapsed() < HURRY_AGAIN_AFTER => return false,
                _ => {}
            }
            hurried.insert(rendition, Hurried::Working);
        }
        let worker = Arc::clone(self);
        tokio::spawn(async move {
            let measured = worker.measure_ahead(rendition).await;
            let mut hurried = worker.hurried();
            if measured {
                hurried.remove(&rendition);
            } else {
                hurried.insert(rendition, Hurried::GaveUp(Instant::now()));
            }
            // Those given up on long ago are forgotten.
            hurried.retain(|_, state| match state {
                Hurried::Working => true,
                Hurried::GaveUp(at) => at.elapsed() < HURRY_AGAIN_AFTER,
            });
        });
        true
    }

    /// Whether `rendition` now has levels by the current analysis.
    async fn measure_ahead(&self, rendition: Uuid) -> bool {
        let Ok(_turn) = self.hurrying.acquire().await else {
            return false;
        };
        let Ok(Some(rendition)) = store::unmeasured_by_id(&self.db, rendition).await else {
            return false;
        };
        let Outcome::Measured(analysis) = self.measure(&rendition).await else {
            return false;
        };
        // Its loudness is recorded only if it has none.
        let loudness = analysis.loudness.ok_or("The audio is silent.");
        if let Err(error) = store::record_loudness(&self.db, &rendition, loudness).await {
            tracing::error!(%error, "could not record loudness");
        }
        match store::record_levels(&self.db, &rendition, Ok(&analysis.levels)).await {
            Ok(recorded) => recorded,
            Err(error) => {
                tracing::error!(%error, "could not record levels");
                false
            }
        }
    }

    fn hurried(&self) -> std::sync::MutexGuard<'_, HashMap<Uuid, Hurried>> {
        self.hurried
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Signal this when renditions have been added or changed.
    pub fn waker(&self) -> Arc<Notify> {
        Arc::clone(&self.wake)
    }

    /// Starts measuring in the background, now and whenever woken.
    pub fn start(self: &Arc<Self>) {
        let worker = Arc::clone(self);
        tokio::spawn(async move {
            loop {
                match worker.run_pass().await {
                    Ok(report) if report != PassReport::default() => {
                        tracing::info!(
                            measured = report.measured,
                            failed = report.failed,
                            skipped = report.skipped,
                            "measured new audio"
                        );
                    }
                    Ok(_) => {}
                    Err(error) => tracing::error!(%error, "could not measure loudness"),
                }
                tokio::select! {
                    _ = worker.wake.notified() => {}
                    _ = tokio::time::sleep(LOOK_AGAIN) => {}
                }
            }
        });
    }

    /// Measures every rendition that is waiting, one at a time.
    ///
    /// [`Self::start`] calls this. It is public so tests can run a pass and
    /// wait for it.
    pub async fn run_pass(&self) -> sqlx::Result<PassReport> {
        self.running.store(true, Ordering::SeqCst);
        let result = self.pass().await;
        self.running.store(false, Ordering::SeqCst);
        result
    }

    async fn pass(&self) -> sqlx::Result<PassReport> {
        let mut report = PassReport::default();
        let mut after = None;
        loop {
            let batch = store::unmeasured_renditions(&self.db, after, BATCH).await?;
            let Some(last) = batch.last() else {
                return Ok(report);
            };
            after = Some(last.id);
            for rendition in batch {
                match self.measure(&rendition).await {
                    Outcome::Measured(analysis) => {
                        // Recorded only if not yet: a rendition measured
                        // before levels existed keeps its loudness.
                        let loudness = analysis.loudness.ok_or("The audio is silent.");
                        store::record_loudness(&self.db, &rendition, loudness).await?;
                        store::record_levels(&self.db, &rendition, Ok(&analysis.levels)).await?;
                        if loudness.is_ok() {
                            report.measured += 1;
                        } else {
                            report.failed += 1;
                        }
                    }
                    Outcome::Failed(reason) => {
                        tracing::warn!(
                            file = %rendition.provider_ref,
                            %reason,
                            "could not measure a file"
                        );
                        store::record_loudness(&self.db, &rendition, Err(&reason)).await?;
                        store::record_levels(&self.db, &rendition, Err(&reason)).await?;
                        report.failed += 1;
                    }
                    Outcome::Skipped(reason) => {
                        tracing::debug!(
                            file = %rendition.provider_ref,
                            %reason,
                            "left a file to measure later"
                        );
                        report.skipped += 1;
                    }
                }
            }
        }
    }

    async fn measure(&self, rendition: &Unmeasured) -> Outcome {
        let Some(path) = rendition_file(
            self.local.as_deref(),
            &self.audio,
            &rendition.provider,
            &rendition.provider_ref,
        ) else {
            return Outcome::Skipped("the file is not where it can be read".into());
        };
        let analyzer = Arc::clone(&self.analyzer);
        let (channels, rate) = (rendition.channels, rendition.sample_rate_hz);
        tokio::task::spawn_blocking(move || analyzer.measure(&path, channels, rate))
            .await
            .unwrap_or_else(|error| Outcome::Skipped(format!("measuring stopped: {error}")))
    }

    pub async fn status(&self) -> sqlx::Result<LoudnessStatus> {
        let (measured, waiting, failed) = store::loudness_counts(&self.db).await?;
        let (levels_measured, levels_waiting, levels_failed) =
            store::levels_counts(&self.db).await?;
        Ok(LoudnessStatus {
            running: self.running.load(Ordering::SeqCst),
            measured,
            waiting,
            failed,
            levels: LevelsCounts {
                measured: levels_measured,
                waiting: levels_waiting,
                failed: levels_failed,
            },
        })
    }
}
