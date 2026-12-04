//! Sending songs at a lower bitrate than their own, for a connection that
//! cannot carry a lossless file as it plays: `?max_kbps=` on the stream
//! routes.
//!
//! A song over the ceiling asked for is converted whole to Opus, once, and
//! kept in a folder of its own, so it is sent like any file the server has:
//! in parts, as a player seeking about asks. Converting a song of a few
//! minutes takes a second or two, and a player that opens the next song
//! early finds it converted by the time it is reached. The conversion
//! leaves out any cover the file carries, which a player would otherwise
//! read through before the first note.
//!
//! It needs an ffmpeg with libopus: ffmpeg's own Opus encoder is
//! experimental and poor at these bitrates. Without one, songs are sent as
//! they are, whatever is asked.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime};

use tokio::process::Command;
use tokio::sync::{OnceCell, Semaphore, watch};
use uuid::Uuid;

use crate::catalog::Rendition;

/// The bitrates songs are converted to, highest first: what the app calls
/// High and Low.
pub const HIGH_KBPS: u32 = 192;
pub const LOW_KBPS: u32 = 96;
const LEVELS: [u32; 2] = [HIGH_KBPS, LOW_KBPS];

/// How far over what it would be sent at a file may be and still be sent
/// as it is: converting lossy audio again for so little would only make it
/// sound worse.
const SLACK: f64 = 1.25;
/// How long a request waits for a song to be converted before the song is
/// sent as it is instead. Under the app's 30 seconds, after which it gives
/// up on a song that sends nothing.
const WAIT: Duration = Duration::from_secs(20);
/// How long ffmpeg may take over one song.
const CONVERT_LIMIT: Duration = Duration::from_secs(15 * 60);
/// Songs converted at once.
const AT_ONCE: usize = 2;
/// How long a song sent as it is, in place of a conversion that was not
/// ready or failed, goes on being sent as it is after it was last asked
/// for: a player part way through one file must not be sent parts of
/// another.
const HELD_FOR: Duration = Duration::from_secs(2 * 60);
/// How long a conversion is kept after it was last sent.
pub const UNUSED_KEPT: Duration = Duration::from_secs(7 * 24 * 60 * 60);
/// The most room conversions take in all, the least lately sent going
/// first.
pub const BUDGET_BYTES: u64 = 5 * 1024 * 1024 * 1024;

/// The bitrate `rendition` is sent at for a ceiling of `ceiling` kbps, if it
/// is to be converted: the highest level under the ceiling, or the lowest.
pub fn target(rendition: &Rendition, ceiling: u32) -> Option<u32> {
    let level = LEVELS
        .iter()
        .copied()
        .find(|&level| level <= ceiling)
        .unwrap_or(LOW_KBPS);
    let own = rendition.bitrate_kbps.or_else(|| {
        let bytes = u64::try_from(rendition.size_bytes?).ok()?;
        let ms = u64::try_from(rendition.duration_ms?)
            .ok()
            .filter(|&ms| ms > 0)?;
        u32::try_from(bytes * 8 / ms).ok()
    });
    let over = match own {
        Some(kbps) => f64::from(kbps) > f64::from(ceiling.max(level)) * SLACK,
        None => rendition.lossless,
    };
    over.then_some(level)
}

type Key = (Uuid, u32);
type Outcome = watch::Receiver<Option<Result<(), String>>>;

/// Songs converted to lower bitrates, kept in a folder by the rendition
/// and bitrate they are of.
pub struct Transcodes {
    dir: PathBuf,
    ffmpeg: PathBuf,
    /// Whether ffmpeg has libopus, once asked.
    usable: OnceCell<bool>,
    converting: Mutex<HashMap<Key, Outcome>>,
    permits: Semaphore,
    /// Songs sent as they are in place of a conversion, and when last.
    held: Mutex<HashMap<Key, Instant>>,
    /// When each conversion was last sent since the server started. Its
    /// file's time is when it was made, and stays so: players tell one
    /// file from another by it.
    sent: Mutex<HashMap<Key, SystemTime>>,
    wait: Duration,
}

fn lock<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

impl Transcodes {
    pub fn new(dir: PathBuf, ffmpeg: PathBuf) -> Self {
        Self {
            dir,
            ffmpeg,
            usable: OnceCell::new(),
            converting: Mutex::new(HashMap::new()),
            permits: Semaphore::new(AT_ONCE),
            held: Mutex::new(HashMap::new()),
            sent: Mutex::new(HashMap::new()),
            wait: WAIT,
        }
    }

    /// Waits `wait` for a conversion rather than [`WAIT`].
    pub fn with_wait(mut self, wait: Duration) -> Self {
        self.wait = wait;
        self
    }

    /// The ffmpeg it converts with.
    pub fn ffmpeg(&self) -> &Path {
        &self.ffmpeg
    }

    /// Where `rendition` converted to `kbps` is, or will be.
    pub fn path(&self, rendition: Uuid, kbps: u32) -> PathBuf {
        self.dir.join(format!("{rendition}-{kbps}.webm"))
    }

    /// Whether ffmpeg can convert to Opus, asking it the first time.
    pub async fn usable(&self) -> bool {
        *self
            .usable
            .get_or_init(|| async {
                let found = Command::new(&self.ffmpeg)
                    .args(["-hide_banner", "-encoders"])
                    .kill_on_drop(true)
                    .output()
                    .await
                    .is_ok_and(|output| {
                        output.status.success()
                            && String::from_utf8_lossy(&output.stdout)
                                .lines()
                                .any(|line| line.split_whitespace().nth(1) == Some("libopus"))
                    });
                if !found {
                    tracing::warn!(
                        ffmpeg = %self.ffmpeg.display(),
                        "ffmpeg has no libopus, so songs are sent at their own bitrate, whatever is asked"
                    );
                }
                found
            })
            .await
    }

    /// The file of `rendition`, read from `source`, converted to `kbps`:
    /// converted now if it has not been, waiting a while for it. `None`
    /// sends the song as it is: it cannot be converted, or not in time, or
    /// it was sent as it is lately and may still be being read.
    pub async fn get(
        self: &Arc<Self>,
        rendition: Uuid,
        kbps: u32,
        source: &Path,
    ) -> Option<PathBuf> {
        let key = (rendition, kbps);
        if self.still_held(key) {
            return None;
        }
        let path = self.path(rendition, kbps);
        if !path.is_file() {
            if !self.usable().await {
                return None;
            }
            let mut outcome = self.convert_once(key, source.to_owned());
            match tokio::time::timeout(self.wait, outcome.wait_for(Option::is_some)).await {
                Ok(Ok(done)) if matches!(*done, Some(Ok(()))) => {}
                Ok(_) => {
                    self.hold(key);
                    return None;
                }
                Err(_) => {
                    tracing::info!(%rendition, kbps, "converting took too long, so the song is sent as it is");
                    self.hold(key);
                    return None;
                }
            }
        }
        lock(&self.sent).insert(key, SystemTime::now());
        Some(path)
    }

    fn still_held(&self, key: Key) -> bool {
        let mut held = lock(&self.held);
        held.retain(|_, at| at.elapsed() < HELD_FOR);
        match held.get_mut(&key) {
            Some(at) => {
                *at = Instant::now();
                true
            }
            None => false,
        }
    }

    fn hold(&self, key: Key) {
        lock(&self.held).insert(key, Instant::now());
    }

    /// The conversion of `key` under way, or one started now. It runs on
    /// whether or not anyone waits for it.
    fn convert_once(self: &Arc<Self>, key: Key, source: PathBuf) -> Outcome {
        let mut converting = lock(&self.converting);
        if let Some(outcome) = converting.get(&key) {
            return outcome.clone();
        }
        let (done, outcome) = watch::channel(None);
        converting.insert(key, outcome.clone());
        let this = Arc::clone(self);
        tokio::spawn(async move {
            let started = Instant::now();
            let result = this.convert(key, &source).await;
            match &result {
                Ok(()) => tracing::debug!(
                    rendition = %key.0,
                    kbps = key.1,
                    took_ms = started.elapsed().as_millis() as u64,
                    "converted a song to a lower bitrate"
                ),
                Err(error) => tracing::warn!(
                    %error,
                    rendition = %key.0,
                    kbps = key.1,
                    "could not convert a song to a lower bitrate"
                ),
            }
            // Its file is in place, if made, before it is no longer under way.
            lock(&this.converting).remove(&key);
            let _ = done.send(Some(result));
        });
        outcome
    }

    async fn convert(&self, (rendition, kbps): Key, source: &Path) -> Result<(), String> {
        let _permit = self
            .permits
            .acquire()
            .await
            .map_err(|error| error.to_string())?;
        tokio::fs::create_dir_all(&self.dir)
            .await
            .map_err(|error| error.to_string())?;
        let part = self.dir.join(format!("{rendition}-{kbps}.webm.part"));
        let mut command = Command::new(&self.ffmpeg);
        command
            .args(["-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-i"])
            .arg(source)
            // The sound alone: no cover, tags or chapters.
            .args([
                "-map",
                "0:a:0",
                "-map_metadata",
                "-1",
                "-map_chapters",
                "-1",
            ])
            .args([
                "-c:a",
                "libopus",
                "-b:a",
                &format!("{kbps}k"),
                "-ar",
                "48000",
            ])
            .args(["-f", "webm"])
            .arg(&part)
            .kill_on_drop(true);
        let finished = tokio::time::timeout(CONVERT_LIMIT, command.output()).await;
        let output = match finished {
            Ok(Ok(output)) => output,
            Ok(Err(error)) => return Err(format!("ffmpeg did not run: {error}")),
            Err(_) => {
                let _ = tokio::fs::remove_file(&part).await;
                return Err("ffmpeg took too long".to_owned());
            }
        };
        if !output.status.success() {
            let _ = tokio::fs::remove_file(&part).await;
            return Err(format!(
                "ffmpeg failed: {}",
                String::from_utf8_lossy(&output.stderr).trim()
            ));
        }
        tokio::fs::rename(&part, self.path(rendition, kbps))
            .await
            .map_err(|error| error.to_string())
    }

    /// Removes conversions of renditions not in `renditions`, those not sent
    /// for [`UNUSED_KEPT`] as of `now`, the least lately sent past
    /// [`BUDGET_BYTES`], and anything left half made. Returns how many files
    /// went and their bytes.
    pub async fn keep_only(&self, renditions: &HashSet<Uuid>, now: SystemTime) -> (u64, u64) {
        self.keep_within(renditions, now, UNUSED_KEPT, BUDGET_BYTES)
            .await
    }

    async fn keep_within(
        &self,
        renditions: &HashSet<Uuid>,
        now: SystemTime,
        unused: Duration,
        budget: u64,
    ) -> (u64, u64) {
        let Ok(mut entries) = tokio::fs::read_dir(&self.dir).await else {
            return (0, 0);
        };
        let converting: HashSet<Key> = lock(&self.converting).keys().copied().collect();
        let sent = lock(&self.sent).clone();
        let mut going = Vec::new();
        let mut kept = Vec::new();
        while let Ok(Some(entry)) = entries.next_entry().await {
            let name = entry.file_name();
            let name = name.to_string_lossy();
            let Ok(metadata) = entry.metadata().await else {
                continue;
            };
            let key = parse_name(&name);
            if key.is_some_and(|key| converting.contains(&key)) {
                continue;
            }
            let size = metadata.len();
            let Some(key) = key.filter(|_| name.ends_with(".webm")) else {
                going.push((entry.path(), size));
                continue;
            };
            let made = metadata.modified().unwrap_or(now);
            let last = sent.get(&key).copied().map_or(made, |at| at.max(made));
            let idle = now.duration_since(last).unwrap_or_default();
            if !renditions.contains(&key.0) || idle > unused {
                going.push((entry.path(), size));
            } else {
                kept.push((entry.path(), size, last));
            }
        }
        // Most lately sent first, keeping what fits.
        kept.sort_by(|a, b| b.2.cmp(&a.2));
        let mut total = 0u64;
        for (path, size, _) in kept {
            total += size;
            if total > budget {
                going.push((path, size));
            }
        }
        let (mut files, mut bytes) = (0, 0);
        for (path, size) in going {
            if tokio::fs::remove_file(&path).await.is_ok() {
                files += 1;
                bytes += size;
            }
        }
        (files, bytes)
    }
}

/// The rendition and bitrate of a conversion's file name.
fn parse_name(name: &str) -> Option<Key> {
    let stem = name.split('.').next()?;
    let (id, kbps) = stem.rsplit_once('-')?;
    Some((Uuid::parse_str(id).ok()?, kbps.parse().ok()?))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rendition(lossless: bool, kbps: Option<u32>) -> Rendition {
        Rendition {
            id: Uuid::now_v7(),
            provider: "local".into(),
            codec: if lossless { "flac" } else { "opus" }.into(),
            lossless,
            bitrate_kbps: kbps,
            sample_rate_hz: None,
            bit_depth: None,
            channels: None,
            duration_ms: None,
            size_bytes: None,
            loudness_lufs: None,
            true_peak_dbtp: None,
            levels: false,
        }
    }

    #[test]
    fn songs_over_the_ceiling_go_to_the_highest_level_under_it() {
        let flac = rendition(true, Some(1500));
        assert_eq!(target(&flac, 192), Some(HIGH_KBPS));
        assert_eq!(target(&flac, 1000), Some(HIGH_KBPS));
        assert_eq!(target(&flac, 96), Some(LOW_KBPS));
        assert_eq!(target(&flac, 150), Some(LOW_KBPS));
        // Nothing lower than Low.
        assert_eq!(target(&flac, 30), Some(LOW_KBPS));
        assert_eq!(target(&flac, 2000), None);
    }

    #[test]
    fn songs_a_little_over_are_sent_as_they_are() {
        // YouTube's Opus.
        let opus = rendition(false, Some(130));
        assert_eq!(target(&opus, HIGH_KBPS), None);
        assert_eq!(target(&opus, LOW_KBPS), Some(LOW_KBPS));
        assert_eq!(target(&rendition(false, Some(200)), HIGH_KBPS), None);
        assert_eq!(
            target(&rendition(false, Some(320)), HIGH_KBPS),
            Some(HIGH_KBPS)
        );
        // Under Low already, however low the ceiling.
        assert_eq!(target(&rendition(false, Some(110)), 40), None);
    }

    #[test]
    fn a_bitrate_not_known_is_worked_out_from_the_size() {
        let mut flac = rendition(true, None);
        assert_eq!(target(&flac, HIGH_KBPS), Some(HIGH_KBPS));
        let mut mp3 = rendition(false, None);
        assert_eq!(target(&mp3, HIGH_KBPS), None);
        // 4 MB over 100 s is 320 kbps.
        mp3.size_bytes = Some(4_000_000);
        mp3.duration_ms = Some(100_000);
        assert_eq!(target(&mp3, HIGH_KBPS), Some(HIGH_KBPS));
        flac.size_bytes = Some(1_000_000);
        flac.duration_ms = Some(100_000);
        assert_eq!(target(&flac, HIGH_KBPS), None);
    }

    #[test]
    fn names_are_read_back() {
        let id = Uuid::now_v7();
        assert_eq!(parse_name(&format!("{id}-192.webm")), Some((id, 192)));
        assert_eq!(parse_name(&format!("{id}-96.webm.part")), Some((id, 96)));
        assert_eq!(parse_name("notes.txt"), None);
    }

    /// An ffmpeg on PATH with libopus, or `None` with a note that the test
    /// checks nothing.
    async fn opus_ffmpeg(dir: &Path) -> Option<Arc<Transcodes>> {
        let transcodes = Arc::new(Transcodes::new(dir.join("transcodes"), "ffmpeg".into()));
        if transcodes.usable().await {
            Some(transcodes)
        } else {
            eprintln!("no ffmpeg with libopus on PATH, so this test checks nothing");
            None
        }
    }

    /// A FLAC of `seconds` of tone with a cover in it.
    ///
    /// Made as a tagger makes one: the sound first, then the cover put in
    /// beside it. In one go, ffmpeg 6 (Ubuntu 24.04's) stops writing the
    /// sound when the cover's one frame is written, and leaves a FLAC with
    /// next to none.
    fn flac_with_cover(dir: &Path, seconds: u32) -> PathBuf {
        let ffmpeg = |args: &[&str]| {
            let status = std::process::Command::new("ffmpeg")
                .args(["-hide_banner", "-loglevel", "error", "-y"])
                .args(args)
                .status()
                .unwrap();
            assert!(status.success(), "ffmpeg {args:?}");
        };
        let tone = dir.join("tone.flac");
        let cover = dir.join("cover.jpg");
        let path = dir.join("song.flac");
        let sine = format!("sine=f=440:d={seconds}:r=96000");
        ffmpeg(&["-f", "lavfi", "-i", &sine, "-c:a", "flac", path_str(&tone)]);
        ffmpeg(&[
            "-f",
            "lavfi",
            "-i",
            "color=c=red:s=600x600:d=1",
            "-frames:v",
            "1",
            path_str(&cover),
        ]);
        ffmpeg(&[
            "-i",
            path_str(&tone),
            "-i",
            path_str(&cover),
            "-map",
            "0:a",
            "-map",
            "1:v",
            "-c",
            "copy",
            "-disposition:v",
            "attached_pic",
            path_str(&path),
        ]);
        path
    }

    fn path_str(path: &Path) -> &str {
        path.to_str().unwrap()
    }

    fn streams_of(path: &Path) -> String {
        let out = std::process::Command::new("ffprobe")
            .args([
                "-v",
                "error",
                "-show_entries",
                "stream=codec_name,sample_rate",
            ])
            .args(["-of", "csv=p=0"])
            .arg(path)
            .output()
            .unwrap();
        String::from_utf8_lossy(&out.stdout).trim().to_owned()
    }

    #[tokio::test]
    async fn a_song_is_converted_once_to_opus_without_its_cover() {
        let dir = tempfile::tempdir().unwrap();
        let Some(transcodes) = opus_ffmpeg(dir.path()).await else {
            return;
        };
        let source = flac_with_cover(dir.path(), 5);
        let id = Uuid::now_v7();
        let (first, second) = tokio::join!(
            transcodes.get(id, HIGH_KBPS, &source),
            transcodes.get(id, HIGH_KBPS, &source),
        );
        let path = first.unwrap();
        assert_eq!(second.as_deref(), Some(path.as_path()));
        assert_eq!(path, transcodes.path(id, HIGH_KBPS));
        assert_eq!(streams_of(&path), "opus,48000");
        let made = std::fs::metadata(&path).unwrap().modified().unwrap();
        // Asked again, the same file, untouched.
        assert_eq!(
            transcodes.get(id, HIGH_KBPS, &source).await,
            Some(path.clone())
        );
        assert_eq!(std::fs::metadata(&path).unwrap().modified().unwrap(), made);
        // Nothing half made is left.
        let names: Vec<_> = std::fs::read_dir(dir.path().join("transcodes"))
            .unwrap()
            .map(|entry| entry.unwrap().file_name())
            .collect();
        assert_eq!(names.len(), 1);
    }

    #[tokio::test]
    async fn a_song_that_cannot_be_converted_is_sent_as_it_is_for_a_while() {
        let dir = tempfile::tempdir().unwrap();
        let Some(transcodes) = opus_ffmpeg(dir.path()).await else {
            return;
        };
        let broken = dir.path().join("broken.flac");
        std::fs::write(&broken, b"not audio").unwrap();
        let id = Uuid::now_v7();
        assert_eq!(transcodes.get(id, LOW_KBPS, &broken).await, None);
        // Even once the file is fine: a player may be reading it as it was.
        let fine = flac_with_cover(dir.path(), 2);
        assert_eq!(transcodes.get(id, LOW_KBPS, &fine).await, None);
        assert!(!transcodes.path(id, LOW_KBPS).exists());
    }

    #[tokio::test]
    async fn a_slow_conversion_sends_the_song_as_it_is_and_finishes_for_later() {
        let dir = tempfile::tempdir().unwrap();
        if opus_ffmpeg(dir.path()).await.is_none() {
            return;
        }
        let transcodes = Arc::new(
            Transcodes::new(dir.path().join("transcodes"), "ffmpeg".into())
                .with_wait(Duration::from_millis(1)),
        );
        let source = flac_with_cover(dir.path(), 60);
        let id = Uuid::now_v7();
        assert_eq!(transcodes.get(id, HIGH_KBPS, &source).await, None);
        let path = transcodes.path(id, HIGH_KBPS);
        for _ in 0..200 {
            if path.is_file() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        assert!(
            path.is_file(),
            "the conversion went on without anyone waiting"
        );
    }

    #[tokio::test]
    async fn housekeeping_keeps_what_was_sent_lately_and_fits() {
        let dir = tempfile::tempdir().unwrap();
        let transcodes = Transcodes::new(dir.path().to_owned(), "ffmpeg".into());
        let (a, b, c, gone) = (
            Uuid::now_v7(),
            Uuid::now_v7(),
            Uuid::now_v7(),
            Uuid::now_v7(),
        );
        for (id, kbps) in [(a, 192), (b, 192), (c, 96), (gone, 192)] {
            std::fs::write(transcodes.path(id, kbps), vec![0; 1000]).unwrap();
        }
        std::fs::write(dir.path().join(format!("{a}-96.webm.part")), b"half").unwrap();
        let now = SystemTime::now();
        // b was sent just now; a and c not since they were made.
        lock(&transcodes.sent).insert((b, 192), now + Duration::from_secs(60));
        let renditions: HashSet<Uuid> = [a, b, c].into();

        // Room for two: gone's goes, its rendition gone, then the least
        // lately sent of the rest.
        let (files, bytes) = transcodes
            .keep_within(&renditions, now, UNUSED_KEPT, 2000)
            .await;
        assert_eq!((files, bytes), (3, 2004));
        assert!(transcodes.path(b, 192).exists());
        let left = [transcodes.path(a, 192), transcodes.path(c, 96)]
            .iter()
            .filter(|path| path.exists())
            .count();
        assert_eq!(left, 1);

        // Over a week later, with nothing sent since, the rest go.
        let later = now + UNUSED_KEPT + Duration::from_secs(120);
        transcodes
            .keep_within(&renditions, later, UNUSED_KEPT, u64::MAX)
            .await;
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 0);
    }
}
