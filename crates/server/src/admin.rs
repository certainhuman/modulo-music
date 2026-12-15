//! What the Administration page tells administrators of the server: how it
//! is, what it is working on, what went wrong, and how much room it takes.
//!
//! Administrators see which songs failed to fetch or upgrade, each by title
//! and artist, with why. That can include a song someone streamed or
//! favorited, as a copy is fetched of those, though it is never said who.
//! Beyond that they do not get to see what people do with the server:
//!
//! - Who asked for a fetch or an upgrade is never given.
//! - The queues are only counted. A copy is queued of a song as it streams,
//!   so the songs in them are as good as what is playing now.
//! - The server's log is not shown. It has what was searched for in it.
//!
//! Nor does a reason carry a source's secrets: see [`without_secrets`].

use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use serde::Serialize;
use sqlx::SqlitePool;
use tokio::sync::Mutex;
use uuid::Uuid;

use crate::fetch::Lane;
use crate::fetch::ytdlp::{Program, RunError, Runner};
use crate::time::unix_secs;

/// How long what the programs said of themselves stands before they are run
/// again.
const TOOLS_STAND: Duration = Duration::from_secs(5 * 60);
/// How long a program may take to say which version it is. yt-dlp's own
/// build unpacks itself first, which takes seconds on a slow machine.
const TOOL_LIMIT: Duration = Duration::from_secs(15);
/// How long a count of what the folders hold stands.
const STORAGE_STANDS: Duration = Duration::from_secs(60);
/// A disk with less room than this is low: a few albums of lossless audio
/// would fill it.
pub const LOW_SPACE: u64 = 5 * 1024 * 1024 * 1024;
/// What stands in for what is taken out of a reason.
const REMOVED: &str = "…";
/// What is shown for a reason that cannot be shown without a secret.
const REASON_HELD_BACK: &str = "The reason has a secret setting in it, so it is not shown.";
/// A secret shorter than this is not cut out of a reason, where the gaps
/// would spell it: the reason is held back if it is in it as a word.
const CAN_BE_CUT_OUT: usize = 4;
/// The last words of names that secrets go under: `X-Api-Key`, `api_key`,
/// `access_token`.
const SECRET_NAMES_END: &[&str] = &[
    "key",
    "token",
    "password",
    "passwd",
    "passphrase",
    "secret",
    "authorization",
    "cookie",
    "cookies",
    "credentials",
];
/// And names that are secrets' only as they are.
const SECRET_NAMES: &[&str] = &["auth", "sid", "pass", "pwd", "bearer", "sig", "signature"];

/// How many failures are listed.
const FAILURES_LISTED: u32 = 20;

/// Where the server keeps what it keeps.
#[derive(Debug, Clone, Default)]
pub struct Places {
    /// The data folder, whose disk has to have room.
    pub data: PathBuf,
    pub database: PathBuf,
    pub audio: PathBuf,
    pub pictures: PathBuf,
    pub streaming: PathBuf,
    pub music: Option<PathBuf>,
}

/// What the server knows of itself that is not in the database.
pub struct Overview {
    started: Instant,
    places: Places,
    ytdlp: Option<PathBuf>,
    ffmpeg: PathBuf,
    /// Held while the programs run, so that they run once however many ask.
    tools: Mutex<Option<(Instant, Tools)>>,
    /// Held while the folders are counted, for the same reason.
    storage: Mutex<Option<(Instant, Storage)>>,
}

/// Whether a program the server runs can be run.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum ToolState {
    Ready,
    /// The server has not been told where it is.
    NotSet,
    NotFound,
    /// It is there and did not say which version it is.
    Failed,
}

#[derive(Debug, Clone, Serialize)]
pub struct Tool {
    pub state: ToolState,
    pub version: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
pub struct Tools {
    pub ytdlp: Tool,
    pub ffmpeg: Tool,
    /// Unix seconds.
    pub checked_at: i64,
}

/// Which of the server's folders a disk holds.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Holds {
    Data,
    Music,
}

#[derive(Debug, Clone, Serialize)]
pub struct Disk {
    pub holds: Holds,
    pub free_bytes: u64,
    pub total_bytes: u64,
    /// Less than [`LOW_SPACE`] free.
    pub low: bool,
}

#[derive(Debug, Clone, Serialize)]
pub struct Storage {
    /// The database, with what is yet to be written into it.
    pub database_bytes: u64,
    pub fetched_bytes: u64,
    /// Of that, the audio of songs nobody saved: what the room set for
    /// streamed audio holds (see docs/persistence.md).
    pub cached_audio_bytes: u64,
    pub pictures_bytes: u64,
    pub streaming_bytes: u64,
    /// The audio in the music folder, as last scanned. `None` without one.
    pub music_bytes: Option<u64>,
    pub disks: Vec<Disk>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, sqlx::FromRow)]
pub struct LibraryCounts {
    pub albums: i64,
    pub tracks: i64,
    pub tracks_with_audio: i64,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize)]
pub struct Queue {
    pub waiting: i64,
    pub running: i64,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize)]
pub struct Queues {
    pub fill: Queue,
    pub upgrade: Queue,
}

/// A fetch or upgrade that failed and has not worked since.
#[derive(Debug, Clone, Serialize)]
pub struct Failure {
    /// `fill` or `upgrade`.
    pub kind: String,
    pub title: String,
    /// As credited; `None` for a track that credits nobody.
    pub artist: Option<String>,
    /// Why, without any secrets.
    pub error: String,
    /// Unix seconds.
    pub failed_at: Option<i64>,
}

impl Overview {
    /// Of a server starting now, that keeps things in `places` and runs
    /// `ytdlp` and `ffmpeg`.
    pub fn new(places: Places, ytdlp: Option<PathBuf>, ffmpeg: PathBuf) -> Self {
        Self {
            started: Instant::now(),
            places,
            ytdlp,
            ffmpeg,
            tools: Mutex::new(None),
            storage: Mutex::new(None),
        }
    }

    pub fn uptime(&self) -> Duration {
        self.started.elapsed()
    }

    /// Which versions yt-dlp and ffmpeg are, if they run at all: as found
    /// lately, or now if `fresh`.
    pub async fn tools(&self, fresh: bool) -> Tools {
        let mut kept = self.tools.lock().await;
        if let Some((at, tools)) = kept.as_ref()
            && !fresh
            && at.elapsed() < TOOLS_STAND
        {
            return tools.clone();
        }
        let ytdlp = async {
            match &self.ytdlp {
                Some(program) => ask_version(program, "--version", ytdlp_version).await,
                None => Tool {
                    state: ToolState::NotSet,
                    version: None,
                },
            }
        };
        let ffmpeg = ask_version(&self.ffmpeg, "-version", ffmpeg_version);
        let (ytdlp, ffmpeg) = tokio::join!(ytdlp, ffmpeg);
        let tools = Tools {
            ytdlp,
            ffmpeg,
            checked_at: unix_secs(),
        };
        *kept = Some((Instant::now(), tools.clone()));
        tools
    }

    /// How much room what the server keeps takes, and how much is left: as
    /// counted lately, or now if `fresh`.
    pub async fn storage(&self, db: &SqlitePool, fresh: bool) -> sqlx::Result<Storage> {
        let mut kept = self.storage.lock().await;
        if let Some((at, storage)) = kept.as_ref()
            && !fresh
            && at.elapsed() < STORAGE_STANDS
        {
            return Ok(storage.clone());
        }
        // Taken from the database: a music folder can be too big to walk
        // each time someone looks.
        let music_bytes = if self.places.music.is_some() {
            let bytes: i64 = sqlx::query_scalar(
                "SELECT COALESCE(SUM(size_bytes), 0) FROM rendition WHERE provider = ?",
            )
            .bind(crate::local::PROVIDER)
            .fetch_one(db)
            .await?;
            Some(u64::try_from(bytes).unwrap_or(0))
        } else {
            None
        };
        let cached_audio_bytes = crate::housekeeping::cached_audio_bytes(db).await?;
        let places = self.places.clone();
        let storage =
            tokio::task::spawn_blocking(move || measure(&places, music_bytes, cached_audio_bytes))
                .await
                .map_err(|error| sqlx::Error::Io(std::io::Error::other(error)))?;
        *kept = Some((Instant::now(), storage.clone()));
        Ok(storage)
    }
}

/// Runs `program` with `argument` and reads its version off what it prints.
async fn ask_version(program: &Path, argument: &str, read: fn(&str) -> Option<String>) -> Tool {
    let runner = Program(program.to_owned());
    let (state, version) = match runner.run(&[argument.to_owned()], TOOL_LIMIT).await {
        Ok(output) if output.success => match read(&output.stdout) {
            Some(version) => (ToolState::Ready, Some(version)),
            None => (ToolState::Failed, None),
        },
        Err(RunError::NotFound) => (ToolState::NotFound, None),
        Ok(_) | Err(RunError::TimedOut | RunError::Io(_)) => (ToolState::Failed, None),
    };
    Tool { state, version }
}

/// yt-dlp prints its version and nothing else.
fn ytdlp_version(printed: &str) -> Option<String> {
    printed.split_whitespace().next().map(str::to_owned)
}

/// ffmpeg's first line reads `ffmpeg version 7.1 Copyright ...`.
fn ffmpeg_version(printed: &str) -> Option<String> {
    let after = printed.lines().next()?.strip_prefix("ffmpeg version ")?;
    after.split_whitespace().next().map(str::to_owned)
}

fn measure(places: &Places, music_bytes: Option<u64>, cached_audio_bytes: u64) -> Storage {
    let database_bytes = ["", "-wal", "-shm"]
        .iter()
        .map(|suffix| {
            let mut file = places.database.clone().into_os_string();
            file.push(suffix);
            std::fs::metadata(file).map_or(0, |metadata| metadata.len())
        })
        .sum();
    let disks = std::iter::once((Holds::Data, &places.data))
        .chain(places.music.as_ref().map(|music| (Holds::Music, music)))
        .filter_map(|(holds, folder)| disk(holds, folder))
        .collect();
    Storage {
        database_bytes,
        fetched_bytes: folder_bytes(&places.audio),
        cached_audio_bytes,
        pictures_bytes: folder_bytes(&places.pictures),
        streaming_bytes: folder_bytes(&places.streaming),
        music_bytes,
        disks,
    }
}

/// What the files in `folder` and below add up to; nothing if it is not
/// there, as before anything has been kept in it.
fn folder_bytes(folder: &Path) -> u64 {
    walkdir::WalkDir::new(folder)
        .into_iter()
        .filter_map(Result::ok)
        .filter(|entry| entry.file_type().is_file())
        .filter_map(|entry| entry.metadata().ok())
        .map(|metadata| metadata.len())
        .sum()
}

/// The disk `folder` is on, if the system will say.
fn disk(holds: Holds, folder: &Path) -> Option<Disk> {
    match fs4::statvfs(folder) {
        Ok(stats) => Some(Disk {
            holds,
            free_bytes: stats.available_space(),
            total_bytes: stats.total_space(),
            low: is_low(stats.available_space()),
        }),
        Err(error) => {
            tracing::debug!(folder = %folder.display(), %error, "could not tell how much room is left");
            None
        }
    }
}

fn is_low(free_bytes: u64) -> bool {
    free_bytes < LOW_SPACE
}

pub async fn library_counts(db: &SqlitePool) -> sqlx::Result<LibraryCounts> {
    sqlx::query_as(
        "SELECT (SELECT COUNT(*) FROM album) AS albums,
                (SELECT COUNT(*) FROM track) AS tracks,
                (SELECT COUNT(DISTINCT track_id) FROM rendition) AS tracks_with_audio",
    )
    .fetch_one(db)
    .await
}

/// How many requests wait and are being worked on in each queue, and no
/// more than how many: see the module's notes.
pub async fn queues(db: &SqlitePool) -> sqlx::Result<Queues> {
    let rows: Vec<(String, String, i64)> = sqlx::query_as(
        "SELECT kind, state, COUNT(*) FROM fetch_job
         WHERE state IN ('queued', 'running')
         GROUP BY kind, state",
    )
    .fetch_all(db)
    .await?;
    let mut queues = Queues::default();
    for (kind, state, count) in rows {
        let queue = if kind == Lane::Upgrade.as_str() {
            &mut queues.upgrade
        } else {
            &mut queues.fill
        };
        if state == "running" {
            queue.running = count;
        } else {
            queue.waiting = count;
        }
    }
    Ok(queues)
}

#[derive(sqlx::FromRow)]
struct FailedJob {
    track_id: Uuid,
    kind: String,
    error: String,
    finished_at: Option<i64>,
    title: String,
}

/// The fetches and upgrades that failed last and have not worked since,
/// newest first, each with its song and why, whoever or whatever asked for
/// it, and never who. `secrets` are the sources' secret settings, which no
/// reason may carry.
pub async fn failures(db: &SqlitePool, secrets: &[String]) -> sqlx::Result<Vec<Failure>> {
    let jobs: Vec<FailedJob> = sqlx::query_as(
        "SELECT j.track_id, j.kind, COALESCE(j.error, '') AS error, j.finished_at, t.title
         FROM fetch_job j
         JOIN track t ON t.id = j.track_id
         WHERE j.state = 'failed' AND j.stopped = 0
           AND j.rowid = (SELECT MAX(rowid) FROM fetch_job
                          WHERE track_id = j.track_id AND kind = j.kind)
           AND (j.kind = 'upgrade'
                OR NOT EXISTS (SELECT 1 FROM rendition r WHERE r.track_id = j.track_id))
         ORDER BY j.finished_at DESC, j.rowid DESC
         LIMIT ?",
    )
    .bind(FAILURES_LISTED)
    .fetch_all(db)
    .await?;

    let mut failures = Vec::with_capacity(jobs.len());
    for job in jobs {
        failures.push(Failure {
            artist: artist_credit(db, job.track_id).await?,
            error: without_secrets(&job.error, secrets),
            kind: job.kind,
            title: job.title,
            failed_at: job.finished_at,
        });
    }
    Ok(failures)
}

/// A track's artists as credited.
async fn artist_credit(db: &SqlitePool, track: Uuid) -> sqlx::Result<Option<String>> {
    let parts: Vec<(String, String)> = sqlx::query_as(
        "SELECT credited_name, join_phrase FROM track_artist WHERE track_id = ? ORDER BY position",
    )
    .bind(track)
    .fetch_all(db)
    .await?;
    let credit: String = parts
        .into_iter()
        .flat_map(|(name, join)| [name, join])
        .collect();
    Ok(Some(credit).filter(|credit| !credit.is_empty()))
}

/// `reason` with no secret in it. What a source said is kept as it was,
/// words from outside included, but for three things:
///
/// - the secret settings' own values, as they are or encoded for an address;
/// - whatever follows a name that secrets go under, as in `apikey=` or
///   `Authorization:`, to the end, as a secret may have spaces in it. This
///   catches one since changed, which is in no setting any more;
/// - addresses, but for their scheme, since credentials are put before the
///   host, in the path and in the query alike.
fn without_secrets(reason: &str, secrets: &[String]) -> String {
    let mut secrets: Vec<&str> = secrets
        .iter()
        .map(String::as_str)
        .filter(|secret| !secret.is_empty())
        .collect();
    // The longest first, as one may have another in it.
    secrets.sort_unstable_by_key(|secret| std::cmp::Reverse(secret.len()));

    let mut shown = reason.to_owned();
    for secret in secrets {
        let encoded = encoded(secret);
        let spaces_as_percent = encoded.replace('+', "%20");
        for form in [secret, &encoded, &spaces_as_percent] {
            if form.chars().count() >= CAN_BE_CUT_OUT {
                shown = shown.replace(form, REMOVED);
            } else if has_word(&shown, form) {
                return REASON_HELD_BACK.to_owned();
            }
        }
    }
    without_addresses(&before_named_secret(&shown))
}

/// `value` as it is written in an address's query.
fn encoded(value: &str) -> String {
    let mut url = reqwest::Url::parse("http://localhost/").expect("a fixed address");
    url.query_pairs_mut().append_key_only(value);
    url.query().unwrap_or_default().to_owned()
}

/// Whether `word` is in `text` with nothing of a word either side of it.
fn has_word(text: &str, word: &str) -> bool {
    text.match_indices(word).any(|(at, _)| {
        let before = text[..at].chars().next_back();
        let after = text[at + word.len()..].chars().next();
        !before.is_some_and(char::is_alphanumeric) && !after.is_some_and(char::is_alphanumeric)
    })
}

/// `text` up to the first name that secrets go under and is given a value.
fn before_named_secret(text: &str) -> String {
    let named = text.match_indices([':', '=']).find(|(at, _)| {
        let name = text[..*at]
            .trim_end_matches([' ', '"', '\''])
            .rsplit(|c: char| !(c.is_ascii_alphanumeric() || c == '-' || c == '_'))
            .next()
            .unwrap_or_default()
            .to_ascii_lowercase();
        SECRET_NAMES.contains(&name.as_str())
            || SECRET_NAMES_END.iter().any(|end| name.ends_with(end))
    });
    let cut = [
        named.map(|(at, _)| at + 1),
        // A token is also given with no name before it.
        text.to_ascii_lowercase()
            .find("bearer ")
            .map(|at| at + "bearer ".len()),
    ];
    match cut.into_iter().flatten().min() {
        Some(at) => format!("{}{REMOVED}", &text[..at]),
        None => text.to_owned(),
    }
}

/// `text` with its addresses cut down to their schemes.
fn without_addresses(text: &str) -> String {
    let words: Vec<&str> = text.split_whitespace().collect();
    let mut kept: Vec<String> = Vec::with_capacity(words.len());
    for (index, word) in words.iter().enumerate() {
        if let Some(at) = word.find("://") {
            kept.push(format!("{}{REMOVED}", &word[..at + 3]));
            // A password with a space in it carries on up to the `@`.
            if words[index + 1..].iter().any(|later| later.contains('@')) {
                break;
            }
        } else if word.contains('@')
            || word.contains("magnet:?")
            || word.to_ascii_lowercase().contains("%2f%2f")
        {
            kept.push(REMOVED.to_owned());
        } else {
            kept.push((*word).to_owned());
        }
    }
    kept.join(" ")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn versions_are_read_off_what_the_programs_print() {
        assert_eq!(
            ytdlp_version("2026.10.22\r\n").as_deref(),
            Some("2026.10.22")
        );
        assert_eq!(ytdlp_version("  \n"), None);
        assert_eq!(
            ffmpeg_version("ffmpeg version 7.1.1-full_build Copyright (c) 2000-2025\nbuilt with")
                .as_deref(),
            Some("7.1.1-full_build")
        );
        assert_eq!(ffmpeg_version("something else"), None);
    }

    #[test]
    fn a_disk_is_low_under_five_gibibytes() {
        assert!(is_low(0));
        assert!(is_low(LOW_SPACE - 1));
        assert!(!is_low(LOW_SPACE));
    }

    #[test]
    fn configured_secrets_are_taken_out_however_they_are_written() {
        let secrets = [
            "test-only-key".to_owned(),
            "test only pass&word".to_owned(),
            "test-only-key-and-more".to_owned(),
        ];
        for (reason, shown) in [
            ("slskd refused test-only-key today", "slskd refused … today"),
            ("refused test-only-key-and-more", "refused …"),
            ("refused test only pass&word today", "refused … today"),
            ("refused test+only+pass%26word today", "refused … today"),
            ("refused test%20only%20pass%26word today", "refused … today"),
            ("refusedtest-only-keyglued", "refused…glued"),
        ] {
            assert_eq!(without_secrets(reason, &secrets), shown, "{reason}");
        }
    }

    #[test]
    fn a_secret_too_short_to_cut_out_holds_the_reason_back() {
        let secrets = ["ab".to_owned()];
        assert_eq!(without_secrets("it said ab.", &secrets), REASON_HELD_BACK);
        // Part of a word, it is not the secret showing.
        assert_eq!(without_secrets("unavailable", &secrets), "unavailable");
    }

    #[test]
    fn credentials_no_setting_has_any_more_are_taken_out() {
        for (reason, shown) in [
            ("refused: apikey=old-one and more", "refused: apikey=…"),
            ("sent X-Api-Key: old-one", "sent X-Api-Key:…"),
            ("sent Authorization: Basic b2xk", "sent Authorization:…"),
            ("said {\"password\": \"old one\"}", "said {\"password\":…"),
            ("sent access_token = old", "sent access_token =…"),
            ("sent Cookie: SID=old", "sent Cookie:…"),
            ("sent Bearer old-one", "sent Bearer …"),
            ("sent bearer old-one", "sent bearer …"),
            ("at http://user:old@nas.local/x?y failed", "at http://…"),
            ("at http://user:old one@nas.local failed", "at http://…"),
            (
                "at https://indexer.example/old-key/announce failed",
                "at https://… failed",
            ),
            ("proxy user:old@10.0.0.1 failed", "proxy … failed"),
            ("bad magnet:?xt=urn:btih:1&tr=old here", "bad … here"),
            ("bad tr http%3A%2F%2Ftracker%2Fold", "bad tr …"),
        ] {
            let got = without_secrets(reason, &[]);
            assert!(!got.contains("old"), "{reason}: {got}");
            if !reason.starts_with("at http://") {
                assert_eq!(got, shown, "{reason}");
            } else {
                assert!(got.starts_with(shown), "{reason}: {got}");
            }
        }
    }

    #[test]
    fn reasons_without_secrets_are_left_as_they_are() {
        for reason in [
            "Nothing on YouTube Music matches this track.",
            "YouTube Music: yt-dlp said: [youtube] dQw4w9WgXcQ: Video unavailable",
            "Soulseek: slskd turned the server away: check the API key.",
            "Prowlarr: qBittorrent turned the server away: check the username and password.",
            "Soulseek: The download from someone did not finish: completed, errored.",
            "YouTube Music: yt-dlp said: Use --cookies for the authentication",
        ] {
            let secrets = ["test-only-key".to_owned()];
            assert_eq!(without_secrets(reason, &secrets), reason);
        }
    }
}
