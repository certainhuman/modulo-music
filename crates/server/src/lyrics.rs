//! Lyrics for tracks: from the music folder when a file has them, and
//! otherwise from LRCLIB (<https://lrclib.net>), a free, open database of
//! lyrics, many of them timed line by line.
//!
//! In the music folder, an `.lrc` file beside the audio, with the same name,
//! comes first, then lyrics in the file's own tags. Those are read afresh
//! each time. What LRCLIB says is kept in the database: lyrics for good, and
//! that there are none for two weeks. LRCLIB is asked by title, artist,
//! album and length first, as it suggests, and failing that searched by
//! title and artist, taking a match of about the same length, timed as most
//! such matches are.
//!
//! Where lyrics say when each word is sung, that is kept too: in enhanced
//! LRC (`<mm:ss.xx>` before each word) in a file, and in LRCLIB's word-timed
//! lyrics, which come in a Lyricsfile (YAML). Lyrics kept from LRCLIB before
//! the way they are chosen last changed are asked for again, gently, as the
//! server starts.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, RwLock};
use std::time::{Duration, Instant};

use reqwest::header::USER_AGENT;
use reqwest::{StatusCode, Url};
use serde::{Deserialize, Serialize};
use sqlx::SqlitePool;
use tokio::sync::{OnceCell, Semaphore};
use uuid::Uuid;

use crate::contact::UserAgent;
use crate::local::{self, LocalLibrary};
use crate::locks::{lock, read, write};
use crate::time::unix_secs;

/// How long a lookup may take; LRCLIB looks further afield when it has
/// nothing, which can take a while.
const REQUEST_LIMIT: Duration = Duration::from_secs(20);
/// How long that LRCLIB had nothing is believed.
const RETRY_MISSING_AFTER: Duration = Duration::from_secs(14 * 24 * 60 * 60);
/// How long a failure to reach LRCLIB is remembered.
const RETRY_FAILED_AFTER: Duration = Duration::from_secs(5 * 60);
/// Requests to LRCLIB at once.
const AT_ONCE: usize = 2;
/// How far a search result's length may be from the track's, in seconds.
const LENGTH_SLACK: f64 = 3.0;
/// How far apart two search results' first and last sung lines may start
/// for them to be timed alike, in milliseconds.
const TIMING_SLACK_MS: u64 = 2_000;

/// One line of lyrics, and when it is sung.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Line {
    pub time_ms: u64,
    /// Empty for a pause.
    pub text: String,
    /// When each word is sung, where that is known. Together their texts
    /// are the line's. Left out of the API where it is not known, as it
    /// was before word times were kept.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub words: Option<Vec<Word>>,
}

/// One word of a line, and when it is sung.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Word {
    pub time_ms: u64,
    /// As written, with any space after it, so that a line's words make up
    /// its text.
    pub text: String,
}

/// Where lyrics came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Source {
    /// An `.lrc` file beside the audio.
    File,
    /// The audio file's own tags.
    Tags,
    Lrclib,
}

impl Source {
    fn as_str(self) -> &'static str {
        match self {
            Self::File => "file",
            Self::Tags => "tags",
            Self::Lrclib => "lrclib",
        }
    }

    fn parse(text: &str) -> Self {
        match text {
            "file" => Self::File,
            "tags" => Self::Tags,
            _ => Self::Lrclib,
        }
    }
}

/// A track's lyrics.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Found {
    /// Each line with its time, when they are timed.
    pub lines: Option<Vec<Line>>,
    /// The words alone, when they are not timed or as well.
    pub plain: Option<String>,
    /// A track with no words.
    pub instrumental: bool,
    pub source: Source,
}

impl Found {
    /// From lyrics as written: LRC if any line has a time, otherwise plain.
    /// "[Instrumental]" alone, as taggers write for a song without words, is
    /// an instrumental, and a last line saying where they were found
    /// ("Source: https://lrclib.net/api/get/…", as beets adds) is left out.
    fn from_text(text: &str, source: Source) -> Option<Self> {
        let text = without_source_line(text.trim_start_matches('\u{feff}').trim());
        if text.is_empty() {
            return None;
        }
        if is_instrumental_mark(text) {
            return Some(Self {
                lines: None,
                plain: None,
                instrumental: true,
                source,
            });
        }
        let lines = parse_lrc(text);
        Some(if lines.is_empty() {
            Self {
                lines: None,
                plain: Some(text.to_owned()),
                instrumental: false,
                source,
            }
        } else {
            Self {
                plain: Some(plain_of(&lines)),
                lines: Some(lines),
                instrumental: false,
                source,
            }
        })
    }
}

/// Lyrics without a last line that says where they came from: "Source:"
/// and a web address, and nothing else.
fn without_source_line(text: &str) -> &str {
    let Some((before, last)) = text.rsplit_once('\n') else {
        return text;
    };
    let last = last.trim();
    let address = last
        .get(..7)
        .filter(|start| start.eq_ignore_ascii_case("source:"))
        .map(|_| last[7..].trim());
    match address {
        Some(address) if address.starts_with("http") && !address.contains(char::is_whitespace) => {
            before.trim_end()
        }
        _ => text,
    }
}

/// Whether lyrics are only a mark that the song has no words:
/// "[Instrumental]", "(Instrumental)" or "Instrumental".
fn is_instrumental_mark(text: &str) -> bool {
    text.trim_matches(|c: char| matches!(c, '[' | ']' | '(' | ')') || c.is_whitespace())
        .eq_ignore_ascii_case("instrumental")
}

/// The words of timed lines, without the times.
fn plain_of(lines: &[Line]) -> String {
    lines
        .iter()
        .map(|line| line.text.as_str())
        .collect::<Vec<_>>()
        .join("\n")
        .trim()
        .to_owned()
}

/// The timed lines of LRC text, in time order: `[mm:ss.xx]words`, a line
/// sung more than once having several times. Tags such as `[ar:...]` are
/// left out. Enhanced LRC's word times (`<mm:ss.xx>` before a word) give
/// the line its [`Line::words`]; for a line sung more than once, they are
/// taken to be the first time's, and moved along for the others.
pub fn parse_lrc(text: &str) -> Vec<Line> {
    let mut lines = Vec::new();
    for raw in text.lines() {
        let mut rest = raw.trim();
        let mut times = Vec::new();
        while let Some(after) = rest.strip_prefix('[') {
            let Some(end) = after.find(']') else { break };
            match parse_time(&after[..end]) {
                Some(time) => times.push(time),
                // A tag, not a time: the line is not lyrics.
                None if times.is_empty() => break,
                None => {}
            }
            rest = &after[end + 1..];
        }
        let Some(&first) = times.iter().min() else {
            continue;
        };
        let (text, words) = words_of(rest, first);
        for time_ms in times {
            let words = words.as_ref().map(|words| {
                words
                    .iter()
                    .map(|word| Word {
                        time_ms: word.time_ms + (time_ms - first),
                        text: word.text.clone(),
                    })
                    .collect()
            });
            lines.push(Line {
                time_ms,
                text: text.clone(),
                words,
            });
        }
    }
    lines.sort_by_key(|line| line.time_ms);
    lines
}

/// A line of enhanced LRC after its time, sung from `line_ms`, as its text
/// and its words: each `<mm:ss.xx>` starts a word, and anything before the
/// first is a word sung at the line's own time. `None` for the words when
/// there are no word times.
fn words_of(rest: &str, line_ms: u64) -> (String, Option<Vec<Word>>) {
    let mut pieces = Vec::new();
    let mut time_ms = line_ms;
    let mut text = String::new();
    let mut timed = false;
    let mut rest = rest;
    while let Some(start) = rest.find('<') {
        text.push_str(&rest[..start]);
        let tag = rest[start + 1..]
            .find('>')
            .and_then(|end| Some((end, parse_time(&rest[start + 1..start + 1 + end])?)));
        match tag {
            Some((end, at)) => {
                pieces.push((time_ms, std::mem::take(&mut text)));
                time_ms = at;
                timed = true;
                rest = &rest[start + end + 2..];
            }
            None => {
                text.push('<');
                rest = &rest[start + 1..];
            }
        }
    }
    text.push_str(rest);
    pieces.push((time_ms, text));
    if !timed {
        let (_, text) = pieces.pop().unwrap_or_default();
        return (text.trim().to_owned(), None);
    }
    let words = words_from(pieces);
    let text = words
        .as_deref()
        .map(|words| words.iter().map(|word| word.text.as_str()).collect())
        .unwrap_or_default();
    (text, words)
}

/// Words from what is sung when: one that is only space joins the word
/// before it, and the line's first and last words lose the space at their
/// ends, so that together the words make up the line's text. `None` when
/// that leaves none.
fn words_from(pieces: impl IntoIterator<Item = (u64, String)>) -> Option<Vec<Word>> {
    let mut words: Vec<Word> = Vec::new();
    for (time_ms, text) in pieces {
        if text.trim().is_empty() {
            if let Some(last) = words.last_mut() {
                last.text.push_str(&text);
            }
            continue;
        }
        let text = if words.is_empty() {
            text.trim_start().to_owned()
        } else {
            text
        };
        words.push(Word { time_ms, text });
    }
    if let Some(last) = words.last_mut() {
        last.text.truncate(last.text.trim_end().len());
    }
    (!words.is_empty()).then_some(words)
}

/// The lines of a Lyricsfile, the YAML LRCLIB keeps lyrics in, where they
/// say when each word is sung: each line's `start_ms` and `text`, and its
/// `words`, each with its own. `None` where a line has no time, or none
/// has words, which LRCLIB's line-timed lyrics say as well.
fn lines_of_lyricsfile(text: &str) -> Option<Vec<Line>> {
    use yaml_rust2::{Yaml, YamlLoader};
    fn ms(value: &Yaml) -> Option<u64> {
        match value {
            Yaml::Integer(ms) => u64::try_from(*ms).ok(),
            Yaml::Real(_) => value.as_f64().filter(|ms| *ms >= 0.0).map(|ms| ms as u64),
            _ => None,
        }
    }
    let documents = YamlLoader::load_from_str(text).ok()?;
    let mut lines = Vec::new();
    for line in documents.first()?["lines"].as_vec()? {
        let time_ms = ms(&line["start_ms"])?;
        let words = line["words"].as_vec().and_then(|words| {
            words_from(words.iter().filter_map(|word| {
                Some((ms(&word["start_ms"])?, word["text"].as_str()?.to_owned()))
            }))
        });
        let text = match &words {
            Some(words) => words.iter().map(|word| word.text.as_str()).collect(),
            None => line["text"].as_str().unwrap_or_default().trim().to_owned(),
        };
        lines.push(Line {
            time_ms,
            text,
            words,
        });
    }
    if !lines.iter().any(|line| line.words.is_some()) {
        return None;
    }
    lines.sort_by_key(|line| line.time_ms);
    Some(lines)
}

/// Lines as LRC, with enhanced LRC's word times where they are known: how
/// they are kept in the database.
fn lrc_of(lines: &[Line]) -> String {
    fn time(ms: u64) -> String {
        format!("{:02}:{:02}.{:03}", ms / 60_000, ms / 1000 % 60, ms % 1000)
    }
    lines
        .iter()
        .map(|line| match &line.words {
            Some(words) => format!(
                "[{}]{}",
                time(line.time_ms),
                words
                    .iter()
                    .map(|word| format!("<{}>{}", time(word.time_ms), word.text))
                    .collect::<String>()
            ),
            None => format!("[{}]{}", time(line.time_ms), line.text),
        })
        .collect::<Vec<_>>()
        .join("\n")
}

/// `mm:ss`, `mm:ss.x`, `mm:ss.xx` or `mm:ss.xxx`, in milliseconds.
fn parse_time(text: &str) -> Option<u64> {
    let (minutes, seconds) = text.split_once(':')?;
    let minutes: u64 = minutes.trim().parse().ok()?;
    let (whole, fraction) = seconds.split_once(['.', ':']).unwrap_or((seconds, ""));
    let whole: u64 = whole.trim().parse().ok()?;
    if whole >= 60 || !fraction.chars().all(|c| c.is_ascii_digit()) {
        return None;
    }
    let fraction_ms = match fraction.len() {
        0 => 0,
        1 => fraction.parse::<u64>().ok()? * 100,
        2 => fraction.parse::<u64>().ok()? * 10,
        _ => fraction[..3].parse::<u64>().ok()?,
    };
    Some(minutes * 60_000 + whole * 1000 + fraction_ms)
}

#[derive(Debug, thiserror::Error)]
pub enum LyricsError {
    #[error("no such track")]
    NoTrack,
    /// LRCLIB could not be asked just now; says why.
    #[error("{0}")]
    Unavailable(String),
    #[error(transparent)]
    Database(#[from] sqlx::Error),
}

/// What LRCLIB says about one track.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Record {
    #[serde(default)]
    duration: Option<f64>,
    #[serde(default)]
    instrumental: bool,
    #[serde(default)]
    plain_lyrics: Option<String>,
    #[serde(default)]
    synced_lyrics: Option<String>,
    /// Whether [`Self::lyricsfile`] says when each word is sung.
    #[serde(default)]
    has_word_sync: bool,
    /// The lyrics as LRCLIB keeps them (YAML), word times and all.
    #[serde(default)]
    lyricsfile: Option<String>,
}

impl Record {
    fn has_words(&self) -> bool {
        [&self.synced_lyrics, &self.plain_lyrics]
            .iter()
            .any(|text| text.as_deref().is_some_and(|text| !text.trim().is_empty()))
    }

    /// Its timed lines: word-timed where it has them, and otherwise
    /// line-timed.
    fn lines(&self) -> Option<Vec<Line>> {
        let worded = self
            .lyricsfile
            .as_deref()
            .filter(|_| self.has_word_sync)
            .and_then(lines_of_lyricsfile);
        worded.or_else(|| self.synced_lyrics.as_deref().map(parse_lrc))
    }
}

/// When the first and last lines with words start, in milliseconds.
fn span_of(lines: &[Line]) -> Option<(u64, u64)> {
    let mut sung = lines.iter().filter(|line| !line.text.trim().is_empty());
    let first = sung.next()?.time_ms;
    Some((first, sung.last().map_or(first, |line| line.time_ms)))
}

/// Whether two spans of sung lines are timed alike.
fn alike((first, last): (u64, u64), (other_first, other_last): (u64, u64)) -> bool {
    first.abs_diff(other_first) <= TIMING_SLACK_MS && last.abs_diff(other_last) <= TIMING_SLACK_MS
}

/// The best of what a search found for a track: of those timed, the one
/// whose timing the most others share, as LRCLIB keeps many copies of a
/// song's lyrics and the odd one is timed for another cut of it, or badly.
/// Among those timed alike, word-timed first, then line-timed, then the
/// first found. Failing all that, plain words, and then an instrumental.
fn best_of<'a>(records: &[&'a Record]) -> Option<&'a Record> {
    let worded: Vec<(&Record, Option<(u64, u64)>)> = records
        .iter()
        .filter(|record| record.has_words())
        .map(|record| (*record, record.lines().as_deref().and_then(span_of)))
        .collect();
    let sharing = |span: Option<(u64, u64)>| {
        span.map_or(0, |span| {
            worded
                .iter()
                .filter(|(_, other)| other.is_some_and(|other| alike(span, other)))
                .count()
        })
    };
    worded
        .iter()
        .rev()
        .max_by_key(|(record, span)| {
            (
                sharing(*span),
                record.has_word_sync,
                record.synced_lyrics.is_some(),
            )
        })
        .map(|(record, _)| *record)
        .or_else(|| records.iter().find(|record| record.instrumental).copied())
}

/// What a lookup is about.
struct Wanted {
    title: String,
    artist: String,
    album: Option<String>,
    seconds: Option<f64>,
    /// The track's files in the music folder.
    files: Vec<PathBuf>,
}

type Lookup = Arc<OnceCell<Result<Option<Found>, String>>>;
/// A `lyrics` row: synced, plain, instrumental, source and when fetched.
type KeptRow = (Option<String>, Option<String>, bool, Option<String>, i64);

/// Finds and keeps lyrics.
pub struct Lyrics {
    db: SqlitePool,
    http: reqwest::Client,
    /// Sent with each request, so a new contact is sent at once.
    user_agent: UserAgent,
    /// LRCLIB's root, or `None` to ask nobody. Changed on the
    /// Administration page.
    lrclib: RwLock<Option<Url>>,
    local: Option<Arc<LocalLibrary>>,
    permits: Semaphore,
    looking: Mutex<HashMap<Uuid, Lookup>>,
    failed: Mutex<HashMap<Uuid, (String, Instant)>>,
}

impl Lyrics {
    /// `user_agent` names the server and how to reach whoever runs it, as
    /// LRCLIB asks.
    pub fn new(
        db: SqlitePool,
        lrclib: Option<Url>,
        user_agent: impl Into<UserAgent>,
        local: Option<Arc<LocalLibrary>>,
    ) -> Self {
        Self {
            db,
            http: reqwest::Client::builder()
                .timeout(REQUEST_LIMIT)
                .build()
                .expect("a plain client can be built"),
            user_agent: user_agent.into(),
            lrclib: RwLock::new(lrclib),
            local,
            permits: Semaphore::new(AT_ONCE),
            looking: Mutex::new(HashMap::new()),
            failed: Mutex::new(HashMap::new()),
        }
    }

    /// Asks LRCLIB at `root` from now on, or, with `None`, nobody.
    pub fn use_lrclib(&self, root: Option<Url>) {
        *write(&self.lrclib) = root;
        lock(&self.failed).clear();
    }

    fn lrclib(&self) -> Option<Url> {
        read(&self.lrclib).clone()
    }

    /// The lyrics of the catalog track `id`, or `None` if none were found.
    pub async fn for_track(&self, id: Uuid) -> Result<Option<Found>, LyricsError> {
        let wanted = self.wanted(id).await?.ok_or(LyricsError::NoTrack)?;
        if let Some(found) = self.in_music_folder(&wanted).await {
            return Ok(Some(found));
        }
        if let Some(kept) = self.kept(id).await? {
            return Ok(kept);
        }
        if self.lrclib().is_none() {
            return Ok(None);
        }
        if let Some((reason, at)) = lock(&self.failed).get(&id)
            && at.elapsed() < RETRY_FAILED_AFTER
        {
            return Err(LyricsError::Unavailable(reason.clone()));
        }

        let lookup = Arc::clone(lock(&self.looking).entry(id).or_default());
        let result = lookup
            .get_or_init(|| async {
                let found = self.ask_lrclib(&wanted).await?;
                self.keep(id, found.as_ref())
                    .await
                    .map_err(|error| error.to_string())?;
                Ok(found)
            })
            .await
            .clone();
        lock(&self.looking).remove(&id);
        result.map_err(|reason| {
            let mut failed = lock(&self.failed);
            failed.retain(|_, (_, at)| at.elapsed() < RETRY_FAILED_AFTER);
            failed.insert(id, (reason.clone(), Instant::now()));
            LyricsError::Unavailable(reason)
        })
    }

    /// What there is to go on for the track, or `None` if there is no such
    /// track.
    async fn wanted(&self, id: Uuid) -> Result<Option<Wanted>, sqlx::Error> {
        let track: Option<(String, Option<i64>)> =
            sqlx::query_as("SELECT title, duration_ms FROM track WHERE id = ?")
                .bind(id)
                .fetch_optional(&self.db)
                .await?;
        let Some((title, duration_ms)) = track else {
            return Ok(None);
        };
        let credits: Vec<(String, String)> = sqlx::query_as(
            "SELECT credited_name, join_phrase FROM track_artist
             WHERE track_id = ? ORDER BY position",
        )
        .bind(id)
        .fetch_all(&self.db)
        .await?;
        let album: Option<String> = sqlx::query_scalar(
            "SELECT a.title FROM album_track at
             JOIN album a ON a.id = at.album_id
             WHERE at.track_id = ?
             ORDER BY a.mb_release_group_id IS NULL, a.title
             LIMIT 1",
        )
        .bind(id)
        .fetch_optional(&self.db)
        .await?;
        // A song on no album of the catalog's still has the album it comes
        // from, as MusicBrainz says and as it is shown with.
        let album = match album {
            Some(album) => Some(album),
            None => {
                sqlx::query_scalar("SELECT title FROM track_release_group WHERE track_id = ?")
                    .bind(id)
                    .fetch_optional(&self.db)
                    .await?
            }
        };
        let renditions: Vec<(String, String, Option<i64>)> = sqlx::query_as(
            "SELECT provider, provider_ref, duration_ms FROM rendition WHERE track_id = ?",
        )
        .bind(id)
        .fetch_all(&self.db)
        .await?;
        let files = match &self.local {
            Some(local) => renditions
                .iter()
                .filter(|(provider, _, _)| provider == local::PROVIDER)
                .filter_map(|(_, reference, _)| local.path_of(reference))
                .collect(),
            None => Vec::new(),
        };
        let duration_ms =
            duration_ms.or_else(|| renditions.iter().find_map(|(_, _, duration)| *duration));
        Ok(Some(Wanted {
            title,
            artist: credits
                .iter()
                .map(|(name, join)| format!("{name}{join}"))
                .collect(),
            album,
            seconds: duration_ms.map(|ms| ms as f64 / 1000.0),
            files,
        }))
    }

    /// Lyrics in the music folder: beside one of the track's files, or in
    /// its tags.
    async fn in_music_folder(&self, wanted: &Wanted) -> Option<Found> {
        for path in &wanted.files {
            let beside = path.with_extension("lrc");
            if let Ok(text) = tokio::fs::read_to_string(&beside).await
                && let Some(found) = Found::from_text(&text, Source::File)
            {
                return Some(found);
            }
        }
        for path in &wanted.files {
            let path = path.clone();
            let read =
                tokio::task::spawn_blocking(move || modulo_core::lyrics::embedded_lyrics(&path))
                    .await;
            match read {
                Ok(Ok(Some(text))) => {
                    if let Some(found) = Found::from_text(&text, Source::Tags) {
                        return Some(found);
                    }
                }
                Ok(Ok(None)) => {}
                Ok(Err(error)) => tracing::debug!(%error, "could not read a file's lyrics"),
                Err(error) => tracing::debug!(%error, "reading a file's lyrics stopped"),
            }
        }
        None
    }

    /// What is kept from LRCLIB: `Some(Some(_))` for lyrics, `Some(None)`
    /// for knowing lately that there are none, `None` for not knowing.
    async fn kept(&self, id: Uuid) -> Result<Option<Option<Found>>, sqlx::Error> {
        let row: Option<KeptRow> = sqlx::query_as(
            "SELECT synced, plain, instrumental, source, fetched_at FROM lyrics
                 WHERE track_id = ?",
        )
        .bind(id)
        .fetch_optional(&self.db)
        .await?;
        let Some((synced, plain, instrumental, source, fetched_at)) = row else {
            return Ok(None);
        };
        let source = Source::parse(source.as_deref().unwrap_or_default());
        let found = found_from(synced, plain, instrumental, source);
        if found.is_none() && unix_secs() - fetched_at >= RETRY_MISSING_AFTER.as_secs() as i64 {
            return Ok(None);
        }
        Ok(Some(found))
    }

    async fn keep(&self, id: Uuid, found: Option<&Found>) -> Result<(), sqlx::Error> {
        let synced = found.and_then(|found| found.lines.as_deref()).map(lrc_of);
        sqlx::query(
            "INSERT INTO lyrics
                 (track_id, synced, plain, instrumental, source, fetched_at, asked_again)
             VALUES (?, ?, ?, ?, ?, ?, 1)
             ON CONFLICT (track_id) DO UPDATE SET
                 synced = excluded.synced,
                 plain = excluded.plain,
                 instrumental = excluded.instrumental,
                 source = excluded.source,
                 fetched_at = excluded.fetched_at,
                 asked_again = 1",
        )
        .bind(id)
        .bind(synced)
        .bind(found.and_then(|found| found.plain.clone()))
        .bind(found.is_some_and(|found| found.instrumental))
        .bind(found.map(|found| found.source.as_str()))
        .bind(unix_secs())
        .execute(&self.db)
        .await?;
        Ok(())
    }

    /// Asks LRCLIB again for lyrics kept before the way they are chosen
    /// last changed (when word times were first kept, and when a search's
    /// matches came to be chosen by the timing most of them share), one
    /// track at a time with `pause` between, those played most lately
    /// first. What LRCLIB gives now takes the place of what is kept where it
    /// differs; where it gives nothing, what is kept stays. Each is asked
    /// about once. Stops at the first failure to reach LRCLIB, to go on when
    /// the server next starts. Says how many tracks' lyrics changed.
    pub async fn ask_again(&self, pause: Duration) -> Result<u32, String> {
        let ids: Vec<Uuid> = sqlx::query_scalar(
            "SELECT l.track_id FROM lyrics l
             WHERE l.source = 'lrclib' AND l.asked_again = 0
               AND (l.synced IS NOT NULL OR l.plain IS NOT NULL)
             ORDER BY (SELECT MAX(p.played_at) FROM play p WHERE p.track_id = l.track_id)
                 DESC NULLS LAST",
        )
        .fetch_all(&self.db)
        .await
        .map_err(|error| error.to_string())?;
        let mut changed = 0;
        for (index, id) in ids.into_iter().enumerate() {
            if index > 0 {
                tokio::time::sleep(pause).await;
            }
            if self.lrclib().is_none() {
                break;
            }
            let Some(wanted) = self.wanted(id).await.map_err(|error| error.to_string())? else {
                continue;
            };
            let found = self.ask_lrclib(&wanted).await?;
            let kept = self
                .kept(id)
                .await
                .map_err(|error| error.to_string())?
                .flatten();
            if found.is_some() && found != kept {
                self.keep(id, found.as_ref())
                    .await
                    .map_err(|error| error.to_string())?;
                changed += 1;
            } else {
                sqlx::query("UPDATE lyrics SET asked_again = 1 WHERE track_id = ?")
                    .bind(id)
                    .execute(&self.db)
                    .await
                    .map_err(|error| error.to_string())?;
            }
        }
        Ok(changed)
    }

    /// Asks LRCLIB. `Ok(None)` when it has nothing.
    async fn ask_lrclib(&self, wanted: &Wanted) -> Result<Option<Found>, String> {
        // Turned off since it was asked for: not knowing is no answer.
        let Some(root) = self.lrclib() else {
            return Err("LRCLIB is turned off.".to_owned());
        };
        let _permit = self
            .permits
            .acquire()
            .await
            .map_err(|error| error.to_string())?;

        if let (Some(album), Some(seconds)) = (&wanted.album, wanted.seconds) {
            let mut url = root.join("api/get").map_err(|error| error.to_string())?;
            url.query_pairs_mut()
                .append_pair("track_name", &wanted.title)
                .append_pair("artist_name", &wanted.artist)
                .append_pair("album_name", album)
                .append_pair("duration", &format!("{}", seconds.round() as i64));
            if let Some(record) = self.fetch::<Record>(url).await?
                && (record.has_words() || record.instrumental)
            {
                return Ok(found_from_record(record));
            }
        }

        let mut url = root.join("api/search").map_err(|error| error.to_string())?;
        url.query_pairs_mut()
            .append_pair("track_name", &wanted.title)
            .append_pair("artist_name", &wanted.artist);
        let records = self.fetch::<Vec<Record>>(url).await?.unwrap_or_default();
        let near: Vec<&Record> = records
            .iter()
            .filter(|record| match (wanted.seconds, record.duration) {
                (Some(wanted), Some(theirs)) => (wanted - theirs).abs() <= LENGTH_SLACK,
                // Without a length to go by, any will do.
                _ => true,
            })
            .collect();
        Ok(best_of(&near).cloned().and_then(found_from_record))
    }

    /// GETs `url` as JSON: `None` for a 404.
    async fn fetch<T: serde::de::DeserializeOwned>(&self, url: Url) -> Result<Option<T>, String> {
        let response = self
            .http
            .get(url)
            .header(USER_AGENT, self.user_agent.header())
            .send()
            .await
            .map_err(|error| format!("could not reach LRCLIB: {error}"))?;
        match response.status() {
            StatusCode::NOT_FOUND => Ok(None),
            status if status.is_success() => response
                .json()
                .await
                .map(Some)
                .map_err(|error| format!("LRCLIB answered in a way not understood: {error}")),
            StatusCode::TOO_MANY_REQUESTS => Err("LRCLIB asks to be asked less often".to_owned()),
            status => Err(format!("LRCLIB answered {status}")),
        }
    }
}

/// What LRCLIB said: its word-timed lyrics where it has them, and
/// otherwise its line-timed ones.
fn found_from_record(record: Record) -> Option<Found> {
    found_from_lines(
        record.lines(),
        record.plain_lyrics,
        record.instrumental,
        Source::Lrclib,
    )
}

fn found_from(
    synced: Option<String>,
    plain: Option<String>,
    instrumental: bool,
    source: Source,
) -> Option<Found> {
    found_from_lines(
        synced.as_deref().map(parse_lrc),
        plain,
        instrumental,
        source,
    )
}

fn found_from_lines(
    lines: Option<Vec<Line>>,
    plain: Option<String>,
    instrumental: bool,
    source: Source,
) -> Option<Found> {
    let lines = lines.filter(|lines| !lines.is_empty());
    let plain = plain
        .map(|plain| plain.trim().to_owned())
        .filter(|plain| !plain.is_empty())
        .or_else(|| lines.as_deref().map(plain_of));
    // A song without words, said in words: LRCLIB has some like that.
    if plain.as_deref().is_some_and(is_instrumental_mark) {
        return Some(Found {
            lines: None,
            plain: None,
            instrumental: true,
            source,
        });
    }
    if lines.is_none() && plain.is_none() && !instrumental {
        return None;
    }
    Some(Found {
        lines,
        plain,
        instrumental,
        source,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn line(time_ms: u64, text: &str) -> Line {
        Line {
            time_ms,
            text: text.to_owned(),
            words: None,
        }
    }

    fn word(time_ms: u64, text: &str) -> Word {
        Word {
            time_ms,
            text: text.to_owned(),
        }
    }

    fn sung(time_ms: u64, words: Vec<Word>) -> Line {
        Line {
            time_ms,
            text: words.iter().map(|word| word.text.as_str()).collect(),
            words: Some(words),
        }
    }

    #[test]
    fn lrc_lines_are_read_in_time_order() {
        let text = "[ti:A song]\n[ar:Someone]\n\n[00:12.30]First\n[01:02.5]Third\n\
                    [00:30.123]<00:30.20>Second <00:31.00>word\n[00:40.00]";
        assert_eq!(
            parse_lrc(text),
            [
                line(12_300, "First"),
                sung(30_123, vec![word(30_200, "Second "), word(31_000, "word")]),
                line(40_000, ""),
                line(62_500, "Third"),
            ]
        );
    }

    #[test]
    fn a_line_sung_twice_has_both_times() {
        assert_eq!(
            parse_lrc("[00:10.00][01:10.00]Again"),
            [line(10_000, "Again"), line(70_000, "Again")]
        );
        // Its word times are the first time's, moved along for the second.
        assert_eq!(
            parse_lrc("[01:10.00][00:10.00]<00:10.00>Once <00:10.50>more"),
            [
                sung(10_000, vec![word(10_000, "Once "), word(10_500, "more")]),
                sung(70_000, vec![word(70_000, "Once "), word(70_500, "more")]),
            ]
        );
    }

    #[test]
    fn enhanced_lrc_words_make_up_their_line() {
        // Words before the first time are sung at the line's; a time with
        // nothing after it ends the last word; space alone joins the word
        // before; something in angle brackets that is no time is words.
        assert_eq!(
            parse_lrc("[00:05.00] Hello <00:06.00>big<00:06.40> <00:07.00>a<b> world <00:08.00>"),
            [sung(
                5_000,
                vec![
                    word(5_000, "Hello "),
                    word(6_000, "big "),
                    word(7_000, "a<b> world")
                ]
            )]
        );
        assert_eq!(
            parse_lrc("[00:05.00]<00:05.00>  <00:06.00>"),
            [line(5_000, "")]
        );
    }

    #[test]
    fn lines_are_kept_as_enhanced_lrc_and_read_back_the_same() {
        let lines = vec![
            sung(
                9_330,
                vec![
                    word(9_330, "I "),
                    word(10_345, "hate "),
                    word(12_110, "you"),
                ],
            ),
            line(15_000, ""),
            line(61_007, "A line without word times"),
        ];
        let kept = lrc_of(&lines);
        assert_eq!(
            kept,
            "[00:09.330]<00:09.330>I <00:10.345>hate <00:12.110>you\n[00:15.000]\n\
             [01:01.007]A line without word times"
        );
        assert_eq!(parse_lrc(&kept), lines);
    }

    #[test]
    fn a_lyricsfile_s_words_are_read_with_their_times() {
        let yaml = "version: '1.0'\nmetadata:\n  title: A song\n  duration_ms: 230000\n\
                    lines:\n\
                    - text: Invented words here\n  start_ms: 9330\n  end_ms: 15330\n  words:\n\
                    \x20 - text: 'Invented '\n    start_ms: 9330\n\
                    \x20 - text: 'words '\n    start_ms: 10340\n\
                    \x20 - text: here\n    start_ms: 12110\n\
                    - text: ''\n  start_ms: 16000\n\
                    - text: That's all\n  start_ms: 20580\n";
        assert_eq!(
            lines_of_lyricsfile(yaml),
            Some(vec![
                sung(
                    9_330,
                    vec![
                        word(9_330, "Invented "),
                        word(10_340, "words "),
                        word(12_110, "here")
                    ]
                ),
                line(16_000, ""),
                line(20_580, "That's all"),
            ])
        );
        // Without any word, or with a line without its time, it says
        // nothing LRC does not.
        assert_eq!(
            lines_of_lyricsfile("lines:\n- text: Words\n  start_ms: 100\n"),
            None
        );
        assert_eq!(
            lines_of_lyricsfile(
                "lines:\n- text: Words\n  words:\n  - text: Words\n    start_ms: 100\n"
            ),
            None
        );
        assert_eq!(lines_of_lyricsfile("lines: [unclosed"), None);
    }

    #[test]
    fn lrclib_s_word_times_come_before_its_line_times() {
        let record = |has_word_sync| Record {
            duration: Some(230.0),
            instrumental: false,
            plain_lyrics: Some("Invented\nWords".into()),
            synced_lyrics: Some("[00:01.00]Invented\n[00:02.00]Words".into()),
            has_word_sync,
            lyricsfile: Some(
                "lines:\n- text: Invented\n  start_ms: 1000\n  words:\n  - text: Invented\n    \
                 start_ms: 1100\n- text: Words\n  start_ms: 2000\n"
                    .into(),
            ),
        };
        let worded = found_from_record(record(true)).unwrap();
        assert_eq!(
            worded.lines,
            Some(vec![
                sung(1_000, vec![word(1_100, "Invented")]),
                line(2_000, "Words")
            ])
        );
        assert_eq!(worded.plain.as_deref(), Some("Invented\nWords"));
        // A Lyricsfile LRCLIB does not say is word-timed is not looked in.
        let timed = found_from_record(record(false)).unwrap();
        assert_eq!(
            timed.lines,
            Some(vec![line(1_000, "Invented"), line(2_000, "Words")])
        );
    }

    #[test]
    fn of_several_matches_the_timing_most_share_is_taken() {
        let timed = |synced: &str, has_word_sync| Record {
            duration: Some(211.0),
            instrumental: false,
            plain_lyrics: Some("Invented\nWords".into()),
            synced_lyrics: Some(synced.into()),
            has_word_sync,
            lyricsfile: has_word_sync.then(|| {
                "lines:\n- text: Invented\n  start_ms: 5000\n  words:\n  - text: Invented\n    \
                 start_ms: 5000\n- text: Words\n  start_ms: 90000\n"
                    .into()
            }),
        };
        let early = timed("[00:05.00]Invented\n[01:30.00]Words", true);
        let usual = timed("[00:11.00]Invented\n[03:00.00]Words", false);
        let near_enough = timed("[00:12.50]Invented\n[02:58.20]Words\n[03:20.00]", false);
        let plain = Record {
            synced_lyrics: None,
            ..timed("", false)
        };
        let pick = |records: &[&Record]| best_of(records).and_then(|record| record.lines());

        // Word times do not make up for timing that the others don't share,
        // and a pause after the last words is no line of them.
        assert_eq!(pick(&[&plain, &early, &usual, &near_enough]), usual.lines());
        // Where none is shared more, word times come first.
        assert_eq!(pick(&[&plain, &usual, &early]), early.lines());
        // Plain words, failing any timed.
        assert_eq!(
            best_of(&[&plain]).map(|record| &record.plain_lyrics),
            Some(&plain.plain_lyrics)
        );
    }

    #[test]
    fn text_without_times_is_plain() {
        let found = Found::from_text("\u{feff}One line\nAnother\n", Source::Tags).unwrap();
        assert_eq!(found.lines, None);
        assert_eq!(found.plain.as_deref(), Some("One line\nAnother"));
        assert_eq!(Found::from_text("  \n", Source::Tags), None);
    }

    #[test]
    fn a_tagger_s_instrumental_mark_is_an_instrumental() {
        let found = Found::from_text(
            "[Instrumental]\n\nSource: https://lrclib.net/api/get/8826907",
            Source::Tags,
        )
        .unwrap();
        assert!(found.instrumental);
        assert_eq!((found.lines, found.plain), (None, None));
        assert!(
            Found::from_text("(instrumental)", Source::File)
                .unwrap()
                .instrumental
        );
    }

    #[test]
    fn lyrics_from_lrclib_that_only_say_instrumental_are_an_instrumental() {
        let plain = found_from(None, Some("[Instrumental]".into()), false, Source::Lrclib).unwrap();
        assert!(plain.instrumental);
        assert_eq!((plain.lines, plain.plain), (None, None));
        let timed = found_from(
            Some("[00:00.00] (Instrumental)".into()),
            None,
            false,
            Source::Lrclib,
        )
        .unwrap();
        assert!(timed.instrumental);
        assert_eq!((timed.lines, timed.plain), (None, None));
        let words = found_from(
            None,
            Some("Instrumental to my heart".into()),
            false,
            Source::Lrclib,
        )
        .unwrap();
        assert!(!words.instrumental);
    }

    #[test]
    fn where_lyrics_were_found_is_not_part_of_them() {
        let found = Found::from_text(
            "One line\nAnother\n\nSource: https://lrclib.net/api/get/1",
            Source::Tags,
        )
        .unwrap();
        assert_eq!(found.plain.as_deref(), Some("One line\nAnother"));
        assert!(!found.instrumental);
        // A line of the song that only begins so stays.
        let kept = Found::from_text("Words\nSource: of all my sorrow", Source::Tags).unwrap();
        assert_eq!(
            kept.plain.as_deref(),
            Some("Words\nSource: of all my sorrow")
        );
        // As do words about being instrumental.
        let song = Found::from_text("Instrumental to my heart", Source::Tags).unwrap();
        assert!(!song.instrumental);
    }

    #[test]
    fn times_out_of_range_are_not_times() {
        assert_eq!(parse_time("01:75.00"), None);
        assert_eq!(parse_time("ar:Someone"), None);
        assert_eq!(parse_time("03:07"), Some(187_000));
    }
}
