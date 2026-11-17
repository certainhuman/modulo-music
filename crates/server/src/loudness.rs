//! Measuring how loud every rendition is, in the background, so that players
//! can even out the volume between tracks.
//!
//! A rendition is recorded first and measured afterwards: scanning a large
//! music folder should not wait for every file to be decoded. Measuring wakes
//! after each scan and each fetch, and also looks round every few minutes.
//!
//! Files are decoded by `modulo-core` where it can. What it cannot decode,
//! Opus from YouTube among them, is decoded by ffmpeg, and measured by the
//! same code.

use std::io::Read as _;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use modulo_core::loudness::{Loudness, LoudnessError, Meter, measure_file};
use serde::Serialize;
use sqlx::SqlitePool;
use tokio::sync::Notify;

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
    Measured(Loudness),
    /// The file cannot be measured as it is: it is silent, or nothing here
    /// can decode it. Not tried again until it changes.
    Failed(String),
    /// Something outside the file stood in the way, such as ffmpeg being
    /// missing or the file having gone. Tried again later.
    Skipped(String),
}

/// Measures files.
pub struct Analyser {
    ffmpeg: PathBuf,
}

impl Analyser {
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
        let own = match measure_file(path) {
            Ok(loudness) => return Outcome::Measured(loudness),
            Err(LoudnessError::Silent) => return Outcome::Failed("The audio is silent.".into()),
            Err(LoudnessError::Io(error)) => {
                return Outcome::Skipped(format!("could not read the file: {error}"));
            }
            Err(error) => error,
        };
        match measure_with_ffmpeg(&self.ffmpeg, path, channels, sample_rate_hz) {
            Ok(loudness) => Outcome::Measured(loudness),
            Err(FfmpegError::Missing) => Outcome::Skipped(format!(
                "{own}, and ffmpeg ({}) is not there to try",
                self.ffmpeg.display()
            )),
            Err(FfmpegError::Failed(reason)) => Outcome::Failed(reason),
        }
    }
}

enum FfmpegError {
    /// The program could not be started at all.
    Missing,
    Failed(String),
}

fn measure_with_ffmpeg(
    program: &Path,
    path: &Path,
    channels: Option<u32>,
    sample_rate_hz: Option<u32>,
) -> Result<Loudness, FfmpegError> {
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

    let result =
        (|| {
            let mut meter = Meter::new(channels, rate).map_err(|error| error.to_string())?;
            let mut stdout = child.stdout.take().expect("stdout is piped");
            let mut bytes = vec![0u8; 64 * 1024];
            let mut carried = 0;
            let mut samples = Vec::with_capacity(bytes.len() / 4);
            loop {
                let read = stdout
                    .read(&mut bytes[carried..])
                    .map_err(|error| error.to_string())?;
                if read == 0 {
                    break;
                }
                let available = carried + read;
                let whole = available - available % 4;
                samples.clear();
                samples.extend(bytes[..whole].chunks_exact(4).map(|sample| {
                    f32::from_le_bytes([sample[0], sample[1], sample[2], sample[3]])
                }));
                meter.add(&samples).map_err(|error| error.to_string())?;
                bytes.copy_within(whole..available, 0);
                carried = available - whole;
            }
            meter.finish().map_err(|error| match error {
                LoudnessError::Silent => "The audio is silent.".to_owned(),
                other => other.to_string(),
            })
        })();

    let status = child.wait();
    let complaints = complaints.join().unwrap_or_default();
    match status {
        Ok(status) if status.success() => result.map_err(FfmpegError::Failed),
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
    analyser: Arc<Analyser>,
    wake: Arc<Notify>,
    running: AtomicBool,
}

impl LoudnessWorker {
    pub fn new(
        db: SqlitePool,
        local: Option<Arc<LocalLibrary>>,
        audio: Arc<AudioStore>,
        analyser: Analyser,
    ) -> Self {
        Self {
            db,
            local,
            audio,
            analyser: Arc::new(analyser),
            wake: Arc::new(Notify::new()),
            running: AtomicBool::new(false),
        }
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
                            "measured the loudness of new audio"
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
                    Outcome::Measured(loudness) => {
                        store::record_loudness(&self.db, &rendition, Ok(loudness)).await?;
                        report.measured += 1;
                    }
                    Outcome::Failed(reason) => {
                        tracing::warn!(
                            file = %rendition.provider_ref,
                            %reason,
                            "could not measure the loudness of a file"
                        );
                        store::record_loudness(&self.db, &rendition, Err(&reason)).await?;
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
        let analyser = Arc::clone(&self.analyser);
        let (channels, rate) = (rendition.channels, rendition.sample_rate_hz);
        tokio::task::spawn_blocking(move || analyser.measure(&path, channels, rate))
            .await
            .unwrap_or_else(|error| Outcome::Skipped(format!("measuring stopped: {error}")))
    }

    pub async fn status(&self) -> sqlx::Result<LoudnessStatus> {
        let (measured, waiting, failed) = store::loudness_counts(&self.db).await?;
        Ok(LoudnessStatus {
            running: self.running.load(Ordering::SeqCst),
            measured,
            waiting,
            failed,
        })
    }
}
