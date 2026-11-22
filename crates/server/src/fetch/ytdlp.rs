//! YouTube Music as a source of audio, by way of the yt-dlp program
//! (<https://github.com/yt-dlp/yt-dlp>).
//!
//! yt-dlp is run as a separate program, once to search and once to fetch. It
//! needs ffmpeg beside it to turn what YouTube sends into a plain audio file,
//! and YouTube changes often enough that it needs keeping up to date.
//!
//! Searching and finding where a song streams from are first asked of
//! YouTube Music directly ([`Direct`]), which answers in a fraction of the
//! time yt-dlp takes. yt-dlp is asked whenever that fails, for that request.

use std::io;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::Duration;

use reqwest::Url;
use serde::Deserialize;

use super::youtube_music::{Direct, DirectError, from_visionos};
use super::{BoxFuture, Candidate, Source, SourceError, StreamTarget, Wanted};

/// The provider key of audio fetched from YouTube Music.
pub const PROVIDER: &str = "youtube";

/// How many search results are looked at for one track. Each costs a request
/// to YouTube, and the right one is nearly always among the first few.
const CANDIDATES: u32 = 4;
/// The same for videos: a song may be uploaded many times, and the upload of
/// the right length need not come first.
const VIDEO_CANDIDATES: u32 = 8;
const SEARCH_LIMIT: Duration = Duration::from_secs(120);
const FETCH_LIMIT: Duration = Duration::from_secs(600);
/// Finding where a video's audio streams from takes a few seconds.
const STREAM_LIMIT: Duration = Duration::from_secs(60);
/// How much of yt-dlp's complaint is passed on to people.
const LONGEST_REASON: usize = 300;

/// What a run of the program produced.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Output {
    /// Whether it reported success.
    pub success: bool,
    pub stdout: String,
    pub stderr: String,
}

#[derive(Debug, thiserror::Error)]
pub enum RunError {
    #[error("the program was not found")]
    NotFound,
    #[error("it took too long and was stopped")]
    TimedOut,
    #[error("it could not be run: {0}")]
    Io(#[source] io::Error),
}

/// Something that runs yt-dlp with the given arguments. A trait so that
/// tests can stand in for the program.
pub trait Runner: Send + Sync {
    fn run<'a>(
        &'a self,
        arguments: &'a [String],
        limit: Duration,
    ) -> BoxFuture<'a, Result<Output, RunError>>;
}

/// The real program, at a path or a name to be found on `PATH`.
pub struct Program(pub PathBuf);

impl Runner for Program {
    fn run<'a>(
        &'a self,
        arguments: &'a [String],
        limit: Duration,
    ) -> BoxFuture<'a, Result<Output, RunError>> {
        Box::pin(async move {
            // Arguments go to the program as they are, never through a
            // shell, so nothing in a track's title can be taken as a command.
            let child = tokio::process::Command::new(&self.0)
                .args(arguments)
                .stdin(Stdio::null())
                .stdout(Stdio::piped())
                .stderr(Stdio::piped())
                // If the wait below is given up, the program goes with it.
                .kill_on_drop(true)
                .spawn()
                .map_err(|error| match error.kind() {
                    io::ErrorKind::NotFound => RunError::NotFound,
                    _ => RunError::Io(error),
                })?;
            let output = tokio::time::timeout(limit, child.wait_with_output())
                .await
                .map_err(|_| RunError::TimedOut)?
                .map_err(RunError::Io)?;
            Ok(Output {
                success: output.status.success(),
                stdout: String::from_utf8_lossy(&output.stdout).into_owned(),
                stderr: String::from_utf8_lossy(&output.stderr).into_owned(),
            })
        })
    }
}

pub struct YtDlp {
    runner: Box<dyn Runner>,
    /// YouTube Music asked directly, before yt-dlp, if it is to be.
    direct: Option<Direct>,
}

impl YtDlp {
    /// `program` is the path of yt-dlp, or its name if it is on `PATH`.
    pub fn new(program: PathBuf) -> Self {
        Self::with_runner(Box::new(Program(program)))
    }

    pub fn with_runner(runner: Box<dyn Runner>) -> Self {
        Self {
            runner,
            direct: None,
        }
    }

    /// Asks `direct` first when searching and when finding where a song
    /// streams from.
    pub fn with_direct(mut self, direct: Direct) -> Self {
        self.direct = Some(direct);
        self
    }

    /// YouTube Music asked directly, unless it is resting after refusing
    /// several times in a row.
    fn direct(&self) -> Option<&Direct> {
        self.direct.as_ref().filter(|direct| !direct.resting())
    }

    /// Says why asking directly failed, before yt-dlp is asked instead.
    /// [`Direct`] keeps count of refusals itself.
    fn direct_failed(doing: &str, error: &DirectError) {
        tracing::debug!(%error, doing, "asking yt-dlp instead, this time");
    }

    /// The first few songs YouTube Music has for the track, or the videos
    /// it has for `words`: asked of it directly, and of yt-dlp if that fails
    /// or finds nothing.
    async fn search(
        &self,
        wanted: &Wanted,
        words: &str,
        section: Section,
    ) -> Result<Vec<Candidate>, SourceError> {
        if let Some(direct) = self.direct() {
            let found = match section {
                Section::Songs => direct.search(wanted).await,
                Section::Videos => direct.search_videos(words).await,
            };
            match found {
                Ok(candidates) if !candidates.is_empty() => return Ok(candidates),
                // Same search as yt-dlp's, but an answer that changed
                // shape could read as nothing.
                Ok(_) => tracing::debug!(
                    title = %wanted.title,
                    ?section,
                    "nothing found asking directly; asking yt-dlp"
                ),
                Err(error) => Self::direct_failed("searching", &error),
            }
        }
        let mut arguments = common_arguments();
        arguments.extend([
            // Describe each result instead of fetching it.
            "--dump-json".to_owned(),
            "--playlist-end".to_owned(),
            match section {
                Section::Songs => CANDIDATES,
                Section::Videos => VIDEO_CANDIDATES,
            }
            .to_string(),
            "--".to_owned(),
            search_url(words, section),
        ]);
        let output = self.run(&arguments, SEARCH_LIMIT).await?;
        let candidates = parse_candidates(&output.stdout);
        // yt-dlp reports failure if any one result could not be read,
        // which is no reason to throw away the ones that could.
        if candidates.is_empty() && !output.success {
            return Err(SourceError(reason(&output.stderr)));
        }
        Ok(candidates)
    }

    async fn run(&self, arguments: &[String], limit: Duration) -> Result<Output, SourceError> {
        self.runner.run(arguments, limit).await.map_err(|error| {
            SourceError(match error {
                RunError::NotFound => {
                    "yt-dlp is not installed where the server looks for it.".to_owned()
                }
                RunError::TimedOut => "yt-dlp took too long and was stopped.".to_owned(),
                RunError::Io(error) => format!("yt-dlp could not be run: {error}."),
            })
        })
    }
}

/// The arguments every run starts with.
fn common_arguments() -> Vec<String> {
    [
        // The server's behaviour must not depend on a configuration file
        // that happens to be lying around.
        "--ignore-config",
        "--no-warnings",
        "--no-progress",
        "--socket-timeout",
        "20",
    ]
    .map(str::to_owned)
    .to_vec()
}

/// When a YouTube stream address stops working: its `expire` parameter, in
/// Unix seconds.
pub(super) fn expiry(url: &str) -> Option<i64> {
    Url::parse(url)
        .ok()?
        .query_pairs()
        .find(|(key, _)| key == "expire")?
        .1
        .parse()
        .ok()
}

/// Which part of YouTube Music's search to look in.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Section {
    /// The album recordings as the labels supplied them, which is what a
    /// track in the catalog is.
    Songs,
    /// Uploads: music videos, with their intros and different lengths, but
    /// also music that YouTube Music has no song of.
    Videos,
}

/// The page of YouTube Music's search that lists songs, or videos, for
/// these words.
fn search_url(words: &str, section: Section) -> String {
    let mut url = Url::parse_with_params("https://music.youtube.com/search", [("q", words)])
        .expect("the address is fixed and the words are encoded");
    url.set_fragment(Some(match section {
        Section::Songs => "songs",
        Section::Videos => "videos",
    }));
    url.into()
}

/// A video's ID as YouTube writes them. Checked before an ID goes back to
/// yt-dlp inside an address.
pub(crate) fn is_video_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 32
        && id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
}

/// The parts of yt-dlp's description of a video that are read here.
#[derive(Debug, Deserialize)]
struct Video {
    id: String,
    #[serde(default)]
    title: Option<String>,
    /// The song's title, when YouTube knows the video as a song.
    #[serde(default)]
    track: Option<String>,
    /// Seconds.
    #[serde(default)]
    duration: Option<f64>,
    /// Who it is by, as YouTube knows it.
    #[serde(default)]
    artist: Option<String>,
    #[serde(default)]
    channel: Option<String>,
}

/// Reads the videos yt-dlp described, one JSON object to a line. Lines that
/// are something else are passed over.
fn parse_candidates(stdout: &str) -> Vec<Candidate> {
    stdout
        .lines()
        .filter_map(|line| serde_json::from_str::<Video>(line.trim()).ok())
        .filter(|video| is_video_id(&video.id))
        .map(|video| Candidate {
            detail: video.artist.or(video.channel),
            title: video.track.or(video.title).unwrap_or_default(),
            duration_ms: video
                .duration
                .filter(|seconds| seconds.is_finite() && *seconds > 0.0)
                .map(|seconds| (seconds * 1000.0).round() as i64),
            id: video.id,
            ..Candidate::default()
        })
        .collect()
}

/// What yt-dlp said went wrong: its last error line, without the label, or
/// failing that something to say instead.
fn reason(stderr: &str) -> String {
    let said = stderr
        .lines()
        .rev()
        .map(str::trim)
        .find_map(|line| line.strip_prefix("ERROR:"))
        .map(str::trim)
        .filter(|said| !said.is_empty());
    match said {
        Some(said) => {
            let short: String = said.chars().take(LONGEST_REASON).collect();
            format!("yt-dlp said: {short}")
        }
        None => "yt-dlp failed without saying why.".to_owned(),
    }
}

impl Source for YtDlp {
    fn key(&self) -> &'static str {
        PROVIDER
    }

    fn name(&self) -> &'static str {
        "YouTube Music"
    }

    fn can_stream(&self) -> bool {
        true
    }

    fn stream<'a>(
        &'a self,
        candidate: &'a Candidate,
    ) -> BoxFuture<'a, Result<StreamTarget, SourceError>> {
        Box::pin(async move {
            // A YouTube video, or a song's page from a link.
            let Some(address) = crate::links::audio_address(&candidate.id) else {
                return Err(SourceError("That is not a YouTube video.".to_owned()));
            };
            if let Some(direct) = self
                .direct()
                .filter(|_| is_video_id(&candidate.id))
                .filter(|direct| direct.asks_for(&candidate.id))
            {
                match direct.audio(&candidate.id, &candidate.title).await {
                    Ok(target) => return Ok(target),
                    Err(error) => Self::direct_failed("finding the audio", &error),
                }
            }
            let mut arguments = common_arguments();
            arguments.extend([
                "--no-playlist".to_owned(),
                "--format".to_owned(),
                "bestaudio".to_owned(),
                // Only where the audio is: nothing is downloaded.
                "--get-url".to_owned(),
                "--".to_owned(),
                address,
            ]);
            let output = self.run(&arguments, STREAM_LIMIT).await?;
            if !output.success {
                return Err(SourceError(reason(&output.stderr)));
            }
            let url = output
                .stdout
                .lines()
                .map(str::trim)
                .find(|line| line.starts_with("https://"))
                .ok_or_else(|| SourceError("yt-dlp did not say where the audio is.".to_owned()))?;
            Ok(StreamTarget {
                url: url.to_owned(),
                expires_at: expiry(url),
            })
        })
    }

    fn direct_status(&self) -> Option<super::youtube_music::DirectStatus> {
        self.direct.as_ref().map(Direct::status)
    }

    fn refused(&self, candidate: &Candidate, target: &StreamTarget) {
        // yt-dlp asks as the visionOS client too. Either way, asking directly
        // again for this video would likely get the same: it is looked up
        // again with yt-dlp.
        if let Some(direct) = &self.direct
            && from_visionos(&target.url)
        {
            direct.address_refused(&candidate.id);
        }
    }

    fn check(&self) -> BoxFuture<'_, Result<String, SourceError>> {
        Box::pin(async {
            let output = self
                .run(&["--version".to_owned()], Duration::from_secs(20))
                .await?;
            let version = output.stdout.trim();
            if output.success && !version.is_empty() {
                Ok(format!("yt-dlp {version} is ready."))
            } else {
                Err(SourceError(
                    "yt-dlp did not say which version it is.".into(),
                ))
            }
        })
    }

    /// YouTube Music's songs for the track, or, where none fits it well,
    /// the videos that do (see [`super::video_fits`]): much music is there
    /// only as uploads, game soundtracks among it. Videos are searched for
    /// by the artist and title, and then by the album and title, which
    /// finds uploads of a game's soundtrack named after the game. A song
    /// that fits only by length comes after a video that fits.
    fn find<'a>(
        &'a self,
        wanted: &'a Wanted,
    ) -> BoxFuture<'a, Result<Vec<Candidate>, SourceError>> {
        Box::pin(async move {
            let by_artist = format!("{} {}", wanted.artist, wanted.title);
            let songs = self.search(wanted, &by_artist, Section::Songs).await;
            if let Ok(found) = &songs
                && found.iter().any(|song| super::fits_well(wanted, song))
            {
                return songs;
            }
            let mut searches = vec![by_artist];
            if let Some(album) = wanted.album.as_deref().map(str::trim)
                && !album.is_empty()
                && !album.eq_ignore_ascii_case(wanted.title.trim())
            {
                searches.push(format!("{album} {}", wanted.title));
            }
            for words in &searches {
                match self.search(wanted, words, Section::Videos).await {
                    Ok(videos) => {
                        let mut fitting: Vec<Candidate> = videos
                            .into_iter()
                            .filter(|video| super::video_fits(wanted, video))
                            .collect();
                        if !fitting.is_empty() {
                            fitting.extend(songs.unwrap_or_default());
                            return Ok(fitting);
                        }
                    }
                    Err(error) => {
                        tracing::debug!(%error, "could not search YouTube Music's videos");
                    }
                }
            }
            songs
        })
    }

    fn fetch<'a>(
        &'a self,
        candidate: &'a Candidate,
        into: &'a Path,
    ) -> BoxFuture<'a, Result<PathBuf, SourceError>> {
        Box::pin(async move {
            // A YouTube video, or a song's page from a link.
            let Some(address) = crate::links::audio_address(&candidate.id) else {
                return Err(SourceError("That is not a YouTube video.".to_owned()));
            };
            let mut arguments = common_arguments();
            arguments.extend([
                "--no-playlist".to_owned(),
                // The best audio YouTube has, taken out of its video
                // wrapping into an audio file of the same encoding.
                // Nothing is re-encoded, so nothing is lost.
                "--format".to_owned(),
                "bestaudio".to_owned(),
                "--extract-audio".to_owned(),
                "--paths".to_owned(),
                into.to_string_lossy().into_owned(),
                // Named by us, not by the video's title.
                "--output".to_owned(),
                "audio.%(ext)s".to_owned(),
                "--".to_owned(),
                address,
            ]);
            let output = self.run(&arguments, FETCH_LIMIT).await?;
            if !output.success {
                return Err(SourceError(reason(&output.stderr)));
            }
            // Whatever it is called, the one file in the folder is the audio.
            fetched_file(into)
                .ok_or_else(|| SourceError("yt-dlp finished but left no audio file.".to_owned()))
        })
    }
}

/// The file yt-dlp left in `folder`, ignoring anything half-written.
fn fetched_file(folder: &Path) -> Option<PathBuf> {
    std::fs::read_dir(folder)
        .ok()?
        .filter_map(Result::ok)
        .map(|entry| entry.path())
        .filter(|path| path.is_file())
        .find(|path| {
            let extension = path.extension().and_then(|extension| extension.to_str());
            !matches!(extension, None | Some("part" | "ytdl" | "tmp"))
        })
}

#[cfg(test)]
mod tests {
    use std::sync::Mutex;

    use super::*;

    /// Stands in for the program: records what it was asked and answers
    /// with what the test prepared.
    struct FakeProgram {
        runs: Mutex<Vec<Vec<String>>>,
        answer: Result<Output, &'static str>,
        /// The answers to searches of videos, in turn, then `answer`.
        videos: Mutex<Vec<Output>>,
        /// A file to leave in the folder named after `--paths`.
        leaves: Option<&'static str>,
    }

    impl FakeProgram {
        fn answering(answer: Output) -> Self {
            Self {
                runs: Mutex::new(Vec::new()),
                answer: Ok(answer),
                videos: Mutex::new(Vec::new()),
                leaves: None,
            }
        }
    }

    impl Runner for &'static FakeProgram {
        fn run<'a>(
            &'a self,
            arguments: &'a [String],
            _limit: Duration,
        ) -> BoxFuture<'a, Result<Output, RunError>> {
            Box::pin(async move {
                self.runs.lock().unwrap().push(arguments.to_vec());
                if let Some(name) = self.leaves {
                    let folder = arguments
                        .iter()
                        .position(|argument| argument == "--paths")
                        .map(|at| PathBuf::from(&arguments[at + 1]))
                        .unwrap();
                    std::fs::write(folder.join(name), b"sound").unwrap();
                }
                if arguments.last().is_some_and(|url| url.ends_with("#videos")) {
                    let mut videos = self.videos.lock().unwrap();
                    if !videos.is_empty() {
                        return Ok(videos.remove(0));
                    }
                }
                match &self.answer {
                    Ok(output) => Ok(output.clone()),
                    Err("missing") => Err(RunError::NotFound),
                    Err(_) => Err(RunError::TimedOut),
                }
            })
        }
    }

    /// A yt-dlp backed by `program`, which is leaked so the test can look at
    /// it afterwards.
    fn ytdlp(program: FakeProgram) -> (YtDlp, &'static FakeProgram) {
        let program: &'static FakeProgram = Box::leak(Box::new(program));
        (YtDlp::with_runner(Box::new(program)), program)
    }

    fn karma_police() -> Wanted {
        Wanted {
            title: "Karma Police".to_owned(),
            artist: "Radiohead".to_owned(),
            duration_ms: Some(262_000),
            album: None,
        }
    }

    fn ok(stdout: &str) -> Output {
        Output {
            success: true,
            stdout: stdout.to_owned(),
            stderr: String::new(),
        }
    }

    fn failed(stderr: &str) -> Output {
        Output {
            success: false,
            stdout: String::new(),
            stderr: stderr.to_owned(),
        }
    }

    #[test]
    fn searches_are_for_songs_and_encode_what_is_searched_for() {
        let wanted = Wanted {
            title: "Either/Or & #1 Crush?".to_owned(),
            artist: "AC/DC".to_owned(),
            duration_ms: None,
            album: None,
        };

        let words = format!("{} {}", wanted.artist, wanted.title);
        assert_eq!(
            search_url(&words, Section::Songs),
            "https://music.youtube.com/search?q=AC%2FDC+Either%2FOr+%26+%231+Crush%3F#songs"
        );
        assert_eq!(
            search_url(&words, Section::Videos),
            "https://music.youtube.com/search?q=AC%2FDC+Either%2FOr+%26+%231+Crush%3F#videos"
        );
    }

    #[tokio::test]
    async fn without_a_fitting_song_the_videos_that_fit_are_looked_at() {
        let mut program = FakeProgram::answering(ok(concat!(
            r#"{"id": "rPD0u2wESbA", "title": "Lullaby", "duration": 110}"#,
            "\n",
        )));
        program.videos = Mutex::new(vec![ok(concat!(
            r#"{"id": "pRzpTZnzXWc", "title": "Katawa Shoujo OST - Lullaby of Open Eyes", "duration": 190, "channel": "Ravenholme"}"#,
            "\n",
            r#"{"id": "oSMrq-hLp78", "title": "Katawa Shoujo OST - Lullaby of Open Eyes [Extended 1.8 hour]", "duration": 6480}"#,
            "\n",
            r#"{"id": "someoneelse", "title": "Lullaby of Open Eyes", "duration": 189}"#,
            "\n",
        ))]);
        let (source, program) = ytdlp(program);
        let wanted = Wanted {
            title: "Lullaby of Open Eyes".to_owned(),
            artist: "NicolArmarfi & CplCrud".to_owned(),
            duration_ms: Some(189_000),
            album: Some("Katawa Shoujo Enigmatic Box of Sound".to_owned()),
        };

        let candidates = source.find(&wanted).await.unwrap();

        // The upload that names the game, then the songs, which fit only
        // if nothing else does; not the hour-long one, nor one that says
        // nothing of the artist or the game.
        let ids: Vec<&str> = candidates.iter().map(|found| found.id.as_str()).collect();
        assert_eq!(ids, ["pRzpTZnzXWc", "rPD0u2wESbA"]);
        assert_eq!(candidates[0].detail.as_deref(), Some("Ravenholme"));
        assert_eq!(
            super::super::choose(&wanted, &candidates).map(|found| found.id.as_str()),
            Some("pRzpTZnzXWc")
        );
        let runs = program.runs.lock().unwrap();
        assert!(runs[1].last().unwrap().ends_with("#videos"));
    }

    #[tokio::test]
    async fn videos_are_looked_for_by_the_album_too() {
        let mut program = FakeProgram::answering(ok(""));
        program.videos = Mutex::new(vec![
            // By the artist: the game's final soundtrack, a different take.
            ok(concat!(
                r#"{"id": "final", "title": "Katawa Shoujo OST - Daylight", "duration": 106}"#,
                "\n",
            )),
            // By the album: the take on it.
            ok(concat!(
                r#"{"id": "beta", "title": "Katawa Shoujo Beta OST #9 | Daylight", "duration": 145}"#,
                "\n",
            )),
        ]);
        let (source, program) = ytdlp(program);
        let wanted = Wanted {
            title: "Daylight".to_owned(),
            artist: "NicolArmarfi".to_owned(),
            duration_ms: Some(146_000),
            album: Some("Katawa Shoujo Enigmatic Box of Sound".to_owned()),
        };

        let candidates = source.find(&wanted).await.unwrap();

        let ids: Vec<&str> = candidates.iter().map(|found| found.id.as_str()).collect();
        assert_eq!(ids, ["beta"]);
        let runs = program.runs.lock().unwrap();
        let searched: Vec<&str> = runs
            .iter()
            .map(|run| run.last().unwrap().as_str())
            .collect();
        assert_eq!(
            searched,
            [
                "https://music.youtube.com/search?q=NicolArmarfi+Daylight#songs",
                "https://music.youtube.com/search?q=NicolArmarfi+Daylight#videos",
                "https://music.youtube.com/search?q=Katawa+Shoujo+Enigmatic+Box+of+Sound+Daylight#videos",
            ]
        );
    }

    #[tokio::test]
    async fn a_song_that_fits_is_enough() {
        let (source, program) = ytdlp(FakeProgram::answering(ok(concat!(
            r#"{"id": "1uYWYWPc9HU", "title": "Karma Police", "duration": 264}"#,
            "\n",
        ))));

        source.find(&karma_police()).await.unwrap();

        assert_eq!(program.runs.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn finding_asks_for_descriptions_of_the_first_few_songs() {
        let (source, program) = ytdlp(FakeProgram::answering(ok(concat!(
            r#"{"id": "1uYWYWPc9HU", "title": "Karma Police", "track": "Karma Police", "duration": 264, "formats": []}"#,
            "\n",
            r#"{"id": "IBH97ma9YiI", "title": "Radiohead - Karma Police (Live)", "duration": 301.5}"#,
            "\n",
        ))));

        let candidates = source.find(&karma_police()).await.unwrap();

        assert_eq!(
            candidates,
            [
                Candidate {
                    id: "1uYWYWPc9HU".to_owned(),
                    title: "Karma Police".to_owned(),
                    duration_ms: Some(264_000),
                    ..Candidate::default()
                },
                Candidate {
                    id: "IBH97ma9YiI".to_owned(),
                    title: "Radiohead - Karma Police (Live)".to_owned(),
                    duration_ms: Some(301_500),
                    ..Candidate::default()
                },
            ]
        );
        let runs = program.runs.lock().unwrap();
        assert_eq!(
            runs[0],
            [
                "--ignore-config",
                "--no-warnings",
                "--no-progress",
                "--socket-timeout",
                "20",
                "--dump-json",
                "--playlist-end",
                "4",
                "--",
                "https://music.youtube.com/search?q=Radiohead+Karma+Police#songs",
            ]
        );
    }

    /// What yt-dlp really answered when asked for songs matching "Nine Inch
    /// Nails Discipline", cut down to a few of each video's many fields.
    const RECORDED_SEARCH: &str = include_str!("../../tests/fixtures/ytdlp/search_songs.jsonl");

    #[test]
    fn a_recorded_search_holds_the_song_among_others_by_the_artist() {
        let candidates = parse_candidates(RECORDED_SEARCH);

        assert_eq!(
            candidates[0],
            Candidate {
                id: "wHxOiAz4NF8".to_owned(),
                title: "Discipline".to_owned(),
                duration_ms: Some(259_000),
                detail: Some("Nine Inch Nails".to_owned()),
                ..Candidate::default()
            }
        );
        // YouTube Music's search is loose: the rest are other songs.
        let titles: Vec<&str> = candidates.iter().map(|c| c.title.as_str()).collect();
        assert_eq!(
            titles,
            [
                "Discipline",
                "Closer",
                "All Time Low",
                "Happiness In Slavery"
            ]
        );

        let wanted = |title: &str, duration_ms| Wanted {
            title: title.to_owned(),
            artist: "Nine Inch Nails".to_owned(),
            duration_ms: Some(duration_ms),
            album: None,
        };
        let chosen = crate::fetch::choose(&wanted("Discipline", 259_400), &candidates);
        assert_eq!(chosen.map(|c| c.id.as_str()), Some("wHxOiAz4NF8"));
        // A song the search did not turn up is not mistaken for another.
        assert_eq!(
            crate::fetch::choose(&wanted("Echoplex", 285_000), &candidates),
            None
        );
    }

    #[test]
    fn descriptions_that_are_not_videos_are_passed_over() {
        let candidates = parse_candidates(concat!(
            "WARNING: something to do with cookies\n",
            r#"{"id": "good_ID-123", "title": "A", "duration": null}"#,
            "\n",
            r#"{"id": "../../etc", "title": "not an ID"}"#,
            "\n",
            r#"{"title": "no ID at all"}"#,
            "\n\n",
            r#"{"id": "untitled000", "duration": -1}"#,
            "\n",
        ));

        assert_eq!(
            candidates,
            [
                Candidate {
                    id: "good_ID-123".to_owned(),
                    title: "A".to_owned(),
                    duration_ms: None,
                    ..Candidate::default()
                },
                Candidate {
                    id: "untitled000".to_owned(),
                    title: String::new(),
                    duration_ms: None,
                    ..Candidate::default()
                },
            ]
        );
    }

    #[tokio::test]
    async fn results_that_could_be_read_are_kept_when_another_could_not() {
        let (source, _) = ytdlp(FakeProgram::answering(Output {
            success: false,
            stdout: r#"{"id": "1uYWYWPc9HU", "title": "Karma Police", "duration": 264}"#.to_owned(),
            stderr: "ERROR: [youtube] xxxxxxxxxxx: Video unavailable".to_owned(),
        }));

        assert_eq!(source.find(&karma_police()).await.unwrap().len(), 1);
    }

    #[tokio::test]
    async fn a_search_that_fails_passes_on_what_yt_dlp_said() {
        let (source, _) = ytdlp(FakeProgram::answering(failed(concat!(
            "WARNING: unrelated\n",
            "ERROR: [youtube:music:search_url] Unable to download API page: timed out\n",
        ))));

        let error = source.find(&karma_police()).await.unwrap_err();

        assert_eq!(
            error.0,
            "yt-dlp said: [youtube:music:search_url] Unable to download API page: timed out"
        );
    }

    #[tokio::test]
    async fn a_search_that_finds_nothing_is_not_a_failure() {
        let (source, _) = ytdlp(FakeProgram::answering(ok("")));

        assert_eq!(source.find(&karma_police()).await.unwrap(), []);
    }

    #[tokio::test]
    async fn a_missing_or_stuck_program_is_explained() {
        let mut missing = FakeProgram::answering(ok(""));
        missing.answer = Err("missing");
        let (source, _) = ytdlp(missing);
        assert_eq!(
            source.find(&karma_police()).await.unwrap_err().0,
            "yt-dlp is not installed where the server looks for it."
        );

        let mut stuck = FakeProgram::answering(ok(""));
        stuck.answer = Err("stuck");
        let (source, _) = ytdlp(stuck);
        assert_eq!(
            source.find(&karma_police()).await.unwrap_err().0,
            "yt-dlp took too long and was stopped."
        );
    }

    fn candidate(id: &str) -> Candidate {
        Candidate {
            id: id.to_owned(),
            title: "Karma Police".to_owned(),
            duration_ms: Some(264_000),
            ..Candidate::default()
        }
    }

    #[tokio::test]
    async fn fetching_asks_for_the_best_audio_as_an_audio_file() {
        let folder = tempfile::tempdir().unwrap();
        let mut program = FakeProgram::answering(ok(""));
        program.leaves = Some("audio.opus");
        let (source, program) = ytdlp(program);

        let file = source
            .fetch(&candidate("1uYWYWPc9HU"), folder.path())
            .await
            .unwrap();

        assert_eq!(file, folder.path().join("audio.opus"));
        let runs = program.runs.lock().unwrap();
        assert_eq!(
            runs[0][5..],
            [
                "--no-playlist",
                "--format",
                "bestaudio",
                "--extract-audio",
                "--paths",
                &folder.path().to_string_lossy(),
                "--output",
                "audio.%(ext)s",
                "--",
                "https://music.youtube.com/watch?v=1uYWYWPc9HU",
            ]
        );
    }

    #[tokio::test]
    async fn a_fetch_that_fails_passes_on_what_yt_dlp_said() {
        let folder = tempfile::tempdir().unwrap();
        let (source, _) = ytdlp(FakeProgram::answering(failed(
            "ERROR: [youtube] 1uYWYWPc9HU: Sign in to confirm your age\n",
        )));

        let error = source
            .fetch(&candidate("1uYWYWPc9HU"), folder.path())
            .await
            .unwrap_err();

        assert_eq!(
            error.0,
            "yt-dlp said: [youtube] 1uYWYWPc9HU: Sign in to confirm your age"
        );
    }

    #[tokio::test]
    async fn a_fetch_that_leaves_nothing_usable_is_a_failure() {
        let folder = tempfile::tempdir().unwrap();
        let mut program = FakeProgram::answering(ok(""));
        program.leaves = Some("audio.webm.part");
        let (source, _) = ytdlp(program);

        let error = source
            .fetch(&candidate("1uYWYWPc9HU"), folder.path())
            .await
            .unwrap_err();

        assert_eq!(error.0, "yt-dlp finished but left no audio file.");
    }

    #[tokio::test]
    async fn an_id_that_is_not_a_video_id_never_reaches_the_program() {
        let folder = tempfile::tempdir().unwrap();
        let (source, program) = ytdlp(FakeProgram::answering(ok("")));

        let error = source
            .fetch(&candidate("x&list=PL123"), folder.path())
            .await
            .unwrap_err();

        assert_eq!(error.0, "That is not a YouTube video.");
        assert!(program.runs.lock().unwrap().is_empty());
    }

    #[test]
    fn what_yt_dlp_said_is_kept_short() {
        let long = format!("ERROR: {}", "x".repeat(1000));

        assert_eq!(reason(&long).len(), "yt-dlp said: ".len() + LONGEST_REASON);
        assert_eq!(
            reason("nothing useful"),
            "yt-dlp failed without saying why."
        );
        assert_eq!(reason("ERROR:   "), "yt-dlp failed without saying why.");
    }

    #[tokio::test]
    async fn a_stream_address_is_asked_for_without_downloading() {
        let url = "https://rr2---sn.googlevideo.com/videoplayback?expire=1794967050&id=o-abc";
        let (source, program) = ytdlp(FakeProgram::answering(ok(&format!(
            "{url}
"
        ))));

        let target = source.stream(&candidate("fHiGbolFFGw")).await.unwrap();

        assert!(source.can_stream());
        assert_eq!(target.url, url);
        assert_eq!(target.expires_at, Some(1_794_967_050));
        let runs = program.runs.lock().unwrap();
        assert!(runs[0].contains(&"--get-url".to_owned()), "{runs:?}");
        assert!(!runs[0].contains(&"--extract-audio".to_owned()), "{runs:?}");
        assert_eq!(
            runs[0].last().unwrap(),
            "https://music.youtube.com/watch?v=fHiGbolFFGw"
        );
    }

    #[tokio::test]
    async fn no_address_is_explained() {
        let (source, _) = ytdlp(FakeProgram::answering(ok("nothing like an address")));
        let error = source.stream(&candidate("fHiGbolFFGw")).await.unwrap_err();
        assert_eq!(error.0, "yt-dlp did not say where the audio is.");
    }

    // --- Asking YouTube Music directly first ---------------------------------

    use wiremock::matchers::{method, path};
    use wiremock::{Mock, MockServer, ResponseTemplate};

    const DIRECT_SEARCH: &str =
        include_str!("../../tests/fixtures/youtube_music/search_songs.json");
    const DIRECT_PLAYER: &str =
        include_str!("../../tests/fixtures/youtube_music/player_visionos.json");

    /// A stand-in for YouTube Music that answers searches and the visionOS
    /// client as the real one did.
    async fn youtube_music() -> MockServer {
        let server = MockServer::start().await;
        for (at, answer) in [
            ("/youtubei/v1/search", DIRECT_SEARCH),
            ("/youtubei/v1/player", DIRECT_PLAYER),
        ] {
            Mock::given(method("POST"))
                .and(path(at))
                .respond_with(
                    ResponseTemplate::new(200).set_body_raw(answer.to_owned(), "application/json"),
                )
                .mount(&server)
                .await;
        }
        server
    }

    /// A yt-dlp that asks `server` directly first.
    fn asking_directly(server: &MockServer, program: FakeProgram) -> (YtDlp, &'static FakeProgram) {
        let (source, program) = ytdlp(program);
        let url = Url::parse(&server.uri()).unwrap();
        (
            source.with_direct(Direct::with_hosts(url.clone(), url)),
            program,
        )
    }

    fn discipline() -> Wanted {
        Wanted {
            title: "Discipline".to_owned(),
            artist: "Nine Inch Nails".to_owned(),
            duration_ms: Some(260_000),
            album: None,
        }
    }

    #[tokio::test]
    async fn youtube_music_asked_directly_answers_without_yt_dlp() {
        let server = youtube_music().await;
        let (source, program) = asking_directly(
            &server,
            FakeProgram::answering(failed("ERROR: not to be run")),
        );

        let found = source.find(&discipline()).await.unwrap();
        let target = source.stream(&found[0]).await.unwrap();

        assert_eq!(found[0].id, "wHxOiAz4NF8");
        assert_eq!(found.len(), 4);
        assert!(target.url.contains("itag=251"), "{}", target.url);
        assert!(program.runs.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn when_asking_directly_fails_yt_dlp_is_asked() {
        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .respond_with(ResponseTemplate::new(503))
            .mount(&server)
            .await;
        let (searching, _) = asking_directly(
            &server,
            FakeProgram::answering(ok(
                r#"{"id": "wHxOiAz4NF8", "title": "Discipline", "duration": 260}"#,
            )),
        );
        let url = "https://rr2---sn.googlevideo.com/videoplayback?expire=1794967050&id=o-abc";
        let (streaming, program) = asking_directly(&server, FakeProgram::answering(ok(url)));

        let found = searching.find(&discipline()).await.unwrap();
        let target = streaming.stream(&found[0]).await.unwrap();

        assert_eq!(found[0].title, "Discipline");
        assert_eq!(target.url, url);
        assert_eq!(program.runs.lock().unwrap().len(), 1);
        // A server error is no reason to stop asking directly.
        assert!(!searching.direct.as_ref().unwrap().resting());
    }

    #[tokio::test]
    async fn one_refusal_sends_only_that_request_to_yt_dlp() {
        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .respond_with(ResponseTemplate::new(429))
            .up_to_n_times(1)
            .with_priority(1)
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/youtubei/v1/search"))
            .respond_with(
                ResponseTemplate::new(200)
                    .set_body_raw(DIRECT_SEARCH.to_owned(), "application/json"),
            )
            .with_priority(2)
            .mount(&server)
            .await;
        let (source, program) = asking_directly(
            &server,
            FakeProgram::answering(ok(
                r#"{"id": "wHxOiAz4NF8", "title": "Discipline", "duration": 260}"#,
            )),
        );

        source.find(&discipline()).await.unwrap();
        let next = source.find(&discipline()).await.unwrap();

        // The first went to yt-dlp; the next was asked directly again.
        assert_eq!(program.runs.lock().unwrap().len(), 1);
        assert_eq!(server.received_requests().await.unwrap().len(), 2);
        assert_eq!(next.len(), 4);
    }

    #[tokio::test]
    async fn refusals_in_a_row_stop_asking_directly_for_a_while() {
        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .respond_with(ResponseTemplate::new(429))
            .mount(&server)
            .await;
        let (source, program) = asking_directly(
            &server,
            FakeProgram::answering(ok(
                r#"{"id": "wHxOiAz4NF8", "title": "Discipline", "duration": 260}"#,
            )),
        );

        for _ in 0..5 {
            source.find(&discipline()).await.unwrap();
        }

        assert_eq!(
            server.received_requests().await.unwrap().len(),
            super::super::youtube_music::REFUSALS_BEFORE_RESTING as usize
        );
        assert_eq!(program.runs.lock().unwrap().len(), 5);
    }

    #[tokio::test]
    async fn a_refused_visionos_address_sends_only_its_video_to_yt_dlp() {
        let server = youtube_music().await;
        let url = "https://rr2---sn.googlevideo.com/videoplayback?expire=1794967050&id=o-abc";
        let (source, program) = asking_directly(&server, FakeProgram::answering(ok(url)));
        let refused = candidate("wHxOiAz4NF8");
        let given = source.stream(&refused).await.unwrap();

        source.refused(&refused, &given);
        let again = source.stream(&refused).await.unwrap();
        let other = source.stream(&candidate("O7gRpIKfSCM")).await.unwrap();

        // Looked up again with yt-dlp, as the server does after a refusal.
        assert_eq!(again.url, url);
        assert_eq!(program.runs.lock().unwrap().len(), 1);
        // Other videos are still asked for directly.
        assert!(other.url.contains("c=VISIONOS"), "{}", other.url);
        assert!(!source.direct.as_ref().unwrap().resting());
    }

    #[tokio::test]
    async fn other_refused_addresses_change_nothing() {
        let server = youtube_music().await;
        let (source, _) = asking_directly(&server, FakeProgram::answering(ok("")));

        source.refused(
            &candidate("wHxOiAz4NF8"),
            &StreamTarget {
                url: "https://rr2---sn.googlevideo.com/videoplayback?c=WEB_REMIX".to_owned(),
                expires_at: None,
            },
        );

        let direct = source.direct.as_ref().unwrap();
        assert!(direct.asks_for("wHxOiAz4NF8"));
        assert!(!direct.resting());
    }
}
