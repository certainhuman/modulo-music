//! Music from a link: a song or album on YouTube, YouTube Music, Bandcamp
//! or SoundCloud, for what MusicBrainz does not have, such as a game's
//! soundtrack or a song only its artist has put up. yt-dlp reads what the
//! page says of it, and the catalog takes it in as music-folder files are,
//! by names rather than MusicBrainz IDs. Each song keeps the page it came
//! from, so its audio is that page's and is never searched for.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant};

use reqwest::Url;
use serde::Serialize;
use serde_json::Value;
use sqlx::SqlitePool;
use uuid::Uuid;

use crate::catalog::resolve::{self, AlbumDescription, TrackDescription, resolve_track};
use crate::catalog::store;
use crate::fetch::Candidate;
use crate::fetch::youtube_music::Direct;
use crate::fetch::ytdlp::{Program, RunError, Runner, is_video_id};
use crate::names;

/// Who a song is by when nothing says.
const UNKNOWN_ARTIST: &str = "Unknown Artist";
/// How long yt-dlp may take to read a page.
const READ_LIMIT: Duration = Duration::from_secs(90);
/// The most songs a link brings in: a channel's every upload is not an
/// album.
const MOST_SONGS: usize = 200;
/// How long what a page had on it is taken as still so: long enough to
/// look at a page and then play or add it without reading it again.
///
/// An album played from a page comes into the catalog a song at a time, as
/// each starts to play, from what was read of the page: an hour lets a long
/// album play through without the page being read again.
const STILL_READ: Duration = Duration::from_secs(60 * 60);
/// The most pages remembered as read.
const PAGES_REMEMBERED: usize = 64;

/// Whether a link may be read: an `http(s)` address on YouTube, YouTube
/// Music, Bandcamp or SoundCloud. Only these: yt-dlp would follow any
/// address, and the server must not be made to visit others, such as the
/// machines beside it.
pub fn allowed(link: &str) -> Option<Url> {
    let url = Url::parse(link.trim()).ok()?;
    if !matches!(url.scheme(), "http" | "https") || !url.username().is_empty() {
        return None;
    }
    let host = url.host_str()?.to_ascii_lowercase();
    let known = matches!(
        host.as_str(),
        "youtube.com"
            | "www.youtube.com"
            | "m.youtube.com"
            | "music.youtube.com"
            | "youtu.be"
            | "soundcloud.com"
            | "www.soundcloud.com"
            | "m.soundcloud.com"
            | "bandcamp.com"
    ) || host.ends_with(".bandcamp.com");
    (known && url.port().is_none()).then_some(url)
}

/// The host and token of a link to a Modulo server's share page,
/// `http(s)://host/s/{token}`, whatever follows it after `?` or `#`. Any
/// server's: whether it is this one's is for the caller to say.
pub fn share_link(link: &str) -> Option<(String, String)> {
    let url = Url::parse(link.trim()).ok()?;
    if !matches!(url.scheme(), "http" | "https") || !url.username().is_empty() {
        return None;
    }
    let host = url.host_str()?.to_ascii_lowercase();
    let mut path = url.path().strip_prefix("/s/")?;
    path = path.strip_suffix('/').unwrap_or(path);
    crate::share::looks_like_token(path).then(|| (host, path.to_owned()))
}

/// Whether a picture's address is one of the sites' own: their covers and
/// thumbnails come from these.
pub fn picture_allowed(address: &str) -> Option<Url> {
    let url = Url::parse(address).ok()?;
    if url.scheme() != "https" || url.port().is_some() {
        return None;
    }
    let host = url.host_str()?.to_ascii_lowercase();
    let known = [
        "ytimg.com",
        "googleusercontent.com",
        "ggpht.com",
        "bcbits.com",
        "sndcdn.com",
    ]
    .iter()
    .any(|site| host == *site || host.ends_with(&format!(".{site}")));
    known.then_some(url)
}

/// What yt-dlp is given for a song's audio: a YouTube video's ID, or the
/// address of its page on one of the sites links may lead to.
pub fn audio_address(source: &str) -> Option<String> {
    if is_video_id(source) {
        Some(format!("https://music.youtube.com/watch?v={source}"))
    } else {
        allowed(source).map(String::from)
    }
}

/// What a link leads to, as it would be added: an album, or a song on its
/// own as a single.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct LinkPreview {
    /// The page, as the site gives its address.
    pub url: String,
    pub title: String,
    pub artist: String,
    /// Album, or Single for a song on its own.
    pub kind: String,
    pub year: Option<String>,
    /// The cover's address on the site.
    pub picture: Option<String>,
    pub tracks: Vec<LinkTrack>,
    /// Whether the page lists songs, as an album or a playlist does, rather
    /// than being one song's: an album is refreshed from such a page.
    #[serde(skip)]
    pub is_list: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct LinkTrack {
    pub position: u32,
    pub title: String,
    pub artist: String,
    pub duration_ms: Option<i64>,
    /// Where its audio is: a YouTube video's ID, or its page's address.
    pub source: String,
    /// Its own picture, where the page shows one: a video's frame, for a
    /// playlist's songs, which have no cover of their own.
    pub picture: Option<String>,
}

#[derive(Debug, thiserror::Error)]
pub enum LinkError {
    #[error(
        "Only links to YouTube, YouTube Music, Bandcamp, SoundCloud and this server's share links can be added."
    )]
    NotAllowed,
    /// A link to one of this server's shared pages that has ended: run
    /// out, been taken back, or what it shared is gone.
    #[error("This link has ended.")]
    ShareEnded,
    /// A link to a shared page of another Modulo server, as far as can be
    /// told: its host is not this server's, and no link here has its token.
    #[error("That link is from another Modulo server.")]
    ShareElsewhere,
    #[error("That link is to a listen party: open it in a browser to listen along.")]
    ShareParty,
    /// A shared page's link that is not to what was to be added: a
    /// playlist to add as an album, say. Says what it is to.
    #[error("{0}")]
    ShareKind(&'static str),
    #[error("Adding from links needs yt-dlp on the server (set MODULO_YTDLP).")]
    NoYtDlp,
    #[error("{0}")]
    Unreadable(String),
    #[error("The page has no songs on it.")]
    Empty,
    #[error("That song is not on the page.")]
    NotOnPage,
    #[error(transparent)]
    Database(#[from] sqlx::Error),
}

/// Reading links, and the YouTube Music that searches ask.
pub struct Links {
    ytdlp: Option<Box<dyn Runner>>,
    direct: Option<Direct>,
    /// Pages read lately, by address, and when.
    read: Mutex<HashMap<String, (Instant, LinkPreview)>>,
}

impl Links {
    /// `ytdlp` is the program, if the server has one; `youtube_direct`
    /// says whether YouTube Music is asked directly.
    pub fn new(ytdlp: Option<PathBuf>, youtube_direct: bool) -> Self {
        Self::with(
            ytdlp.map(|program| Box::new(Program(program)) as Box<dyn Runner>),
            youtube_direct.then(Direct::new),
        )
    }

    /// With stand-ins, for tests.
    pub fn with(ytdlp: Option<Box<dyn Runner>>, direct: Option<Direct>) -> Self {
        Self {
            ytdlp,
            direct,
            read: Mutex::new(HashMap::new()),
        }
    }

    fn read_lately(&self) -> MutexGuard<'_, HashMap<String, (Instant, LinkPreview)>> {
        self.read
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// YouTube Music, asked directly, where it may be.
    pub fn direct(&self) -> Option<&Direct> {
        self.direct.as_ref().filter(|direct| !direct.resting())
    }

    pub fn can_read(&self) -> bool {
        self.ytdlp.is_some()
    }

    /// Whether searches may ask YouTube Music for what can then be read
    /// from it: it is asked directly, and links can be read. While it
    /// rests after refusing, [`Links::direct`] is `None` even so.
    pub fn searches_youtube_music(&self) -> bool {
        self.direct.is_some() && self.can_read()
    }

    /// How asking YouTube Music directly for searches is going, where it
    /// is, resting or not.
    pub fn direct_status(&self) -> Option<crate::fetch::youtube_music::DirectStatus> {
        self.direct
            .as_ref()
            .filter(|_| self.can_read())
            .map(Direct::status)
    }

    /// The page an album came from, to refresh it from: as remembered, or,
    /// for an album that began as one song from YouTube, the album YouTube
    /// Music has that song on, asked of it directly.
    pub async fn album_page_for(
        &self,
        db: &SqlitePool,
        album_id: Uuid,
    ) -> Result<Option<String>, LinkError> {
        if let Some(page) = store::album_page(db, album_id).await? {
            return Ok(Some(page));
        }
        let Some(direct) = self.direct() else {
            return Ok(None);
        };
        let songs = store::album_link_songs(db, album_id).await?;
        // A few are enough: YouTube Music names the album of any of them.
        for (title, artist, source) in songs
            .iter()
            .filter(|(_, _, source)| is_video_id(source))
            .take(3)
        {
            match direct.album_of(source, &format!("{artist} {title}")).await {
                Ok(Some(album)) => {
                    return Ok(Some(format!("https://music.youtube.com/browse/{album}")));
                }
                Ok(None) => {}
                Err(error) => {
                    tracing::debug!(%error, "could not ask YouTube Music for a song's album");
                    break;
                }
            }
        }
        Ok(None)
    }

    /// What the page at `link` has on it, as read in the last few minutes
    /// if it was, so that a page looked at is played or added as it was
    /// seen, at once; else read now.
    pub async fn recent_preview(&self, link: &str) -> Result<LinkPreview, LinkError> {
        let url = allowed(link).ok_or(LinkError::NotAllowed)?;
        let kept = self
            .read_lately()
            .get(url.as_str())
            .filter(|(when, _)| when.elapsed() < STILL_READ)
            .map(|(_, preview)| preview.clone());
        match kept {
            Some(preview) => Ok(preview),
            None => self.preview(link).await,
        }
    }

    /// What the page at `link` has on it, as yt-dlp reads it now, without
    /// downloading anything.
    pub async fn preview(&self, link: &str) -> Result<LinkPreview, LinkError> {
        let url = allowed(link).ok_or(LinkError::NotAllowed)?;
        let preview = self.read_preview(&url).await?;
        let mut read = self.read_lately();
        read.retain(|_, (when, _)| when.elapsed() < STILL_READ);
        if read.len() >= PAGES_REMEMBERED
            && let Some(oldest) = read
                .iter()
                .min_by_key(|(_, (when, _))| *when)
                .map(|(page, _)| page.clone())
        {
            read.remove(&oldest);
        }
        read.insert(url.to_string(), (Instant::now(), preview.clone()));
        Ok(preview)
    }

    async fn read_preview(&self, url: &Url) -> Result<LinkPreview, LinkError> {
        let url = url.clone();
        let page = self.read(&url, true).await?;
        let mut preview = read_page(&page).ok_or(LinkError::Empty)?;
        // A list read quickly may lack its artist and cover, as Bandcamp's
        // does: its first song, read in full, has them.
        if page["_type"] == "playlist"
            && (preview.artist == UNKNOWN_ARTIST || preview.picture.is_none())
        {
            match self.read(&url, false).await {
                Ok(first) => fill_in(&mut preview, &first["entries"][0]),
                Err(error) => tracing::info!(%error, "could not read a list's first song"),
            }
        }
        Ok(preview)
    }

    /// What yt-dlp says of the page at `url`: of a list, each entry in
    /// brief if `brief`, else its first entry in full.
    async fn read(&self, url: &Url, brief: bool) -> Result<Value, LinkError> {
        let runner = self.ytdlp.as_ref().ok_or(LinkError::NoYtDlp)?;
        let mut arguments: Vec<String> = [
            "--ignore-config",
            "--no-warnings",
            "--no-progress",
            "--socket-timeout",
            "20",
            "--skip-download",
            "--dump-single-json",
        ]
        .map(str::to_owned)
        .to_vec();
        if brief {
            arguments.extend(["--flat-playlist", "--playlist-end", "200"].map(str::to_owned));
        } else {
            arguments.extend(["--playlist-items", "1"].map(str::to_owned));
        }
        arguments.extend(["--".to_owned(), url.to_string()]);
        let output = runner
            .run(&arguments, READ_LIMIT)
            .await
            .map_err(|error| match error {
                RunError::NotFound => LinkError::NoYtDlp,
                RunError::TimedOut => {
                    LinkError::Unreadable("Reading the page took too long.".to_owned())
                }
                RunError::Io(error) => LinkError::Unreadable(error.to_string()),
            })?;
        if !output.success {
            let reason = output
                .stderr
                .lines()
                .rev()
                .find(|line| line.contains("ERROR"))
                .map(|line| line.trim_start_matches("ERROR:").trim().to_owned())
                .unwrap_or_else(|| "The page could not be read.".to_owned());
            return Err(LinkError::Unreadable(reason));
        }
        serde_json::from_str(&output.stdout)
            .map_err(|_| LinkError::Unreadable("The page could not be read.".to_owned()))
    }
}

/// Fills in what a list's brief reading left out from its first song read
/// in full: the album's artist, its cover, and its year.
pub fn fill_in(preview: &mut LinkPreview, first: &Value) {
    let text = |value: &Value| {
        value
            .as_str()
            .map(str::trim)
            .filter(|text| !text.is_empty())
            .map(str::to_owned)
    };
    if preview.artist == UNKNOWN_ARTIST
        && let Some(artist) = text(&first["album_artist"])
            .or_else(|| text(&first["artist"]))
            .or_else(|| text(&first["uploader"]))
            .map(|artist| names::clean_artist(&artist))
    {
        for track in &mut preview.tracks {
            if track.artist == UNKNOWN_ARTIST {
                track.artist.clone_from(&artist);
            }
        }
        preview.artist = artist;
    }
    if preview.picture.is_none() {
        preview.picture = best_picture(first);
    }
    if preview.year.is_none() {
        preview.year = first["release_year"]
            .as_i64()
            .map(|year| year.to_string())
            .or_else(|| text(&first["release_date"]).map(|date| date.chars().take(4).collect()));
    }
}

/// What yt-dlp said of a page, as an album or a single.
pub fn read_page(page: &Value) -> Option<LinkPreview> {
    let text = |value: &Value| {
        value
            .as_str()
            .map(str::trim)
            .filter(|text| !text.is_empty())
            .map(str::to_owned)
    };
    let url = text(&page["webpage_url"]).or_else(|| text(&page["original_url"]))?;
    let picture = best_picture(page);
    if page["_type"] == "playlist" {
        let entries = page["entries"].as_array()?;
        let mut channels: Vec<String> = entries
            .iter()
            .filter_map(|entry| text(&entry["channel"]).or_else(|| text(&entry["uploader"])))
            .collect();
        channels.sort();
        let most_common = channels
            .chunk_by(|a, b| a == b)
            .max_by_key(|run| run.len())
            .and_then(|run| run.first().cloned());
        let artist = text(&page["uploader"])
            .or_else(|| text(&page["channel"]))
            .or(most_common)
            .map(|artist| names::clean_artist(&artist))
            .unwrap_or_else(|| UNKNOWN_ARTIST.to_owned());
        let title = text(&page["title"])
            .map(|title| {
                // YouTube Music names an album's playlist "Album - Title".
                ["Album - ", "EP - ", "Single - "]
                    .iter()
                    .find_map(|prefix| title.strip_prefix(prefix))
                    .map_or(title.clone(), str::to_owned)
            })
            .unwrap_or_else(|| "Untitled".to_owned());
        let tracks: Vec<LinkTrack> = entries
            .iter()
            .take(MOST_SONGS)
            .filter_map(|entry| {
                let source = entry_source(entry)?;
                let channel = text(&entry["channel"])
                    .or_else(|| text(&entry["uploader"]))
                    .unwrap_or_else(|| artist.clone());
                let named = names::clean(&text(&entry["title"])?, Some(&channel));
                Some((
                    named,
                    source,
                    entry["duration"].as_f64(),
                    best_picture(entry),
                ))
            })
            .enumerate()
            .map(|(at, (named, source, seconds, picture))| LinkTrack {
                position: at as u32 + 1,
                title: named.title,
                artist: named.artist,
                duration_ms: seconds.map(|seconds| (seconds * 1000.0).round() as i64),
                source,
                picture,
            })
            .collect();
        if tracks.is_empty() {
            return None;
        }
        return Some(LinkPreview {
            url,
            title,
            artist,
            kind: "Album".to_owned(),
            year: None,
            picture,
            tracks,
            is_list: true,
        });
    }

    // A song on its own: on its album, as far as the page says.
    let credited: Vec<String> = page["artists"]
        .as_array()
        .map(|artists| artists.iter().filter_map(&text).collect())
        .unwrap_or_default();
    let credited = names::unique_artists(&credited);
    let uploader = text(&page["artist"])
        .or_else(|| text(&page["creator"]))
        .or_else(|| text(&page["uploader"]))
        .or_else(|| text(&page["channel"]));
    let artist_hint = credited.first().cloned().or(uploader);
    let named = names::clean(
        &text(&page["track"]).or_else(|| text(&page["title"]))?,
        artist_hint.as_deref(),
    );
    let artist = if credited.is_empty() {
        named.artist.clone()
    } else {
        credited.join(", ")
    };
    let source = entry_source(page)?;
    let album = text(&page["album"]);
    let year = text(&page["release_year"])
        .or_else(|| page["release_year"].as_i64().map(|year| year.to_string()))
        .or_else(|| text(&page["release_date"]).map(|date| date.chars().take(4).collect()));
    Some(LinkPreview {
        url,
        kind: if album.is_some() { "Album" } else { "Single" }.to_owned(),
        title: album.unwrap_or_else(|| named.title.clone()),
        artist: artist.clone(),
        year,
        picture,
        tracks: vec![LinkTrack {
            position: page["track_number"]
                .as_u64()
                .and_then(|number| u32::try_from(number).ok())
                .unwrap_or(1),
            title: named.title,
            artist,
            duration_ms: page["duration"]
                .as_f64()
                .map(|seconds| (seconds * 1000.0).round() as i64),
            source,
            // The page's picture is the album's.
            picture: None,
        }],
        is_list: false,
    })
}

/// Where an entry's audio is: a YouTube video's ID, or its page.
fn entry_source(entry: &Value) -> Option<String> {
    let id = entry["id"].as_str().unwrap_or_default();
    let youtube = entry["ie_key"]
        .as_str()
        .is_some_and(|key| key.starts_with("Youtube"))
        || entry["extractor_key"]
            .as_str()
            .is_some_and(|key| key.starts_with("Youtube"))
        || entry["url"]
            .as_str()
            .is_some_and(|url| url.contains("youtube.com/") || url.contains("youtu.be/"));
    if youtube && is_video_id(id) {
        return Some(id.to_owned());
    }
    ["webpage_url", "url"]
        .iter()
        .filter_map(|key| entry[*key].as_str())
        .find_map(allowed)
        .map(String::from)
}

/// The page's own picture: a square one if it has one, as album covers
/// are, else its largest.
fn best_picture(page: &Value) -> Option<String> {
    let pictures: Vec<&Value> = page["thumbnails"]
        .as_array()
        .into_iter()
        .flatten()
        .filter(|picture| picture["url"].as_str().is_some_and(fetchable))
        .collect();
    let square = pictures
        .iter()
        .filter(|picture| {
            let (width, height) = (picture["width"].as_u64(), picture["height"].as_u64());
            width.is_some() && width == height
        })
        .max_by_key(|picture| picture["width"].as_u64());
    square
        .or_else(|| pictures.last())
        .and_then(|picture| picture["url"].as_str())
        .or_else(|| page["thumbnail"].as_str().filter(|url| fetchable(url)))
        .and_then(picture_allowed)
        .map(String::from)
}

/// Whether a picture's address can be fetched as it is. YouTube serves a
/// playlist's pictures (under `/s_p/`) only with the signature that comes
/// with them, and yt-dlp lists a largest one without it, which is not
/// there.
fn fetchable(url: &str) -> bool {
    !(url.contains("ytimg.com/s_p/") && !url.contains('?'))
}

/// Adds what a link leads to into the catalog: its album, artist and songs,
/// each song keeping where its audio is, and the album its cover. Adding
/// the same link again changes nothing. Returns the album's catalog ID and
/// its songs'.
pub async fn add_to_catalog(
    db: &SqlitePool,
    preview: &LinkPreview,
    into: Option<Uuid>,
) -> Result<(Uuid, Vec<Uuid>), LinkError> {
    let mut tx = db.begin().await?;
    let place = |track: &LinkTrack| AlbumDescription {
        title: &preview.title,
        artist: &preview.artist,
        artist_mbid: None,
        release_group_mbid: None,
        disc: 1,
        position: Some(track.position),
        catalog_id: into,
    };
    // Songs the catalog has from the same pages are those songs, wherever
    // they are, as a recording ID would say: one added on its own before is
    // moved to its place first, so that the others find theirs free.
    let mut found = Vec::with_capacity(preview.tracks.len());
    for track in &preview.tracks {
        let known = store::track_by_source(&mut tx, &track.source).await?;
        if let Some(track_id) = known {
            resolve::place_known_track(&mut tx, &place(track), track_id).await?;
        }
        found.push(known);
    }
    let mut tracks = Vec::with_capacity(preview.tracks.len());
    for (known, track) in found.into_iter().zip(&preview.tracks) {
        let track_id = match known {
            Some(track_id) => track_id,
            None => {
                let track_id = resolve_track(
                    &mut tx,
                    &TrackDescription {
                        title: &track.title,
                        artist: &track.artist,
                        artist_mbid: None,
                        recording_mbid: None,
                        duration_ms: track.duration_ms,
                        album: Some(place(track)),
                    },
                )
                .await?;
                store::set_track_source(&mut tx, track_id, &track.source).await?;
                track_id
            }
        };
        tracks.push(track_id);
    }
    let Some(first) = preview.tracks.first() else {
        return Err(LinkError::Empty);
    };
    let album = resolve::album_for(&mut tx, &place(first)).await?;
    if preview.is_list {
        store::set_album_page(&mut tx, album, &preview.url).await?;
    }
    store::set_album_details(
        &mut tx,
        album,
        &preview.kind,
        preview.year.as_deref(),
        preview.picture.as_deref(),
    )
    .await?;
    tx.commit().await?;
    Ok((album, tracks))
}

/// Brings each song of a page into the catalog as itself, as a
/// playlist's songs are, rather than as the page's album: one the catalog
/// has from the same page stays where it is, and the rest come in each on
/// its own, as a song from a link does. Returns the catalog's track for
/// each song, in the page's order, the same one for a song listed twice.
pub async fn add_songs(db: &SqlitePool, preview: &LinkPreview) -> Result<Vec<Uuid>, LinkError> {
    if preview.tracks.is_empty() {
        return Err(LinkError::Empty);
    }
    let mut tracks = Vec::with_capacity(preview.tracks.len());
    for track in &preview.tracks {
        let known = {
            let mut conn = db.acquire().await?;
            store::track_by_source(&mut conn, &track.source).await?
        };
        let track_id = match known {
            Some(track_id) => track_id,
            None => {
                let alone = LinkPreview {
                    url: preview.url.clone(),
                    title: track.title.clone(),
                    artist: track.artist.clone(),
                    kind: "Single".to_owned(),
                    year: None,
                    picture: track.picture.clone(),
                    tracks: vec![LinkTrack {
                        position: 1,
                        ..track.clone()
                    }],
                    is_list: false,
                };
                let (_, ids) = add_to_catalog(db, &alone, None).await?;
                ids[0]
            }
        };
        tracks.push(track_id);
    }
    Ok(tracks)
}

/// The catalog's song for the song of a page that streams from `source`,
/// added on its own if the catalog has none from there, with its album's
/// cover, or else its own picture: what playing it does. Only songs
/// played or saved come into the catalog (see docs/persistence.md); an
/// album added later takes the song into its place.
pub async fn add_song(
    db: &SqlitePool,
    preview: &LinkPreview,
    source: &str,
) -> Result<Uuid, LinkError> {
    let track = preview
        .tracks
        .iter()
        .find(|track| track.source == source)
        .ok_or(LinkError::NotOnPage)?;
    let one = LinkPreview {
        tracks: vec![LinkTrack {
            // An album's songs have its cover; a playlist's, their own.
            picture: if preview.kind == "Album" {
                preview.picture.clone().or_else(|| track.picture.clone())
            } else {
                track.picture.clone().or_else(|| preview.picture.clone())
            },
            ..track.clone()
        }],
        ..preview.clone()
    };
    Ok(add_songs(db, &one).await?[0])
}

/// The match a song from a link is fetched and streamed by: its own page.
pub fn exact_candidate(source: &str, title: &str, duration_ms: Option<i64>) -> Candidate {
    Candidate {
        id: source.to_owned(),
        title: title.to_owned(),
        duration_ms,
        ..Candidate::default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn share_links_are_known_by_their_path_on_any_host() {
        let token = "AbCdEfGhIjKlMnOpQrStUv-_";
        let host = |link: &str| share_link(link).map(|(host, found)| {
            assert_eq!(found, token);
            host
        });
        assert_eq!(
            host(&format!("https://Share.Example.org/s/{token}")).as_deref(),
            Some("share.example.org")
        );
        assert_eq!(
            host(&format!(" http://192.168.1.4:4650/s/{token}/?play=2#x ")).as_deref(),
            Some("192.168.1.4")
        );
        for link in [
            format!("https://share.example.org/s/{token}/embed"),
            format!("https://share.example.org/x/s/{token}"),
            format!("https://share.example.org/s/{token}x"),
            format!("ftp://share.example.org/s/{token}"),
            format!("https://me@share.example.org/s/{token}"),
            "https://share.example.org/s/_/share.css".to_owned(),
            "not a link".to_owned(),
        ] {
            assert_eq!(share_link(&link), None, "{link}");
        }
    }

    #[test]
    fn only_links_to_the_music_sites_are_read() {
        for good in [
            "https://www.youtube.com/watch?v=qj9kRCH6VY0",
            "https://music.youtube.com/playlist?list=OLAK5uy_nduU49_B1xdFffl9Odyq2UB414HRAoatE",
            "https://youtu.be/qj9kRCH6VY0",
            "https://c418.bandcamp.com/album/minecraft-volume-alpha",
            "https://soundcloud.com/someone/a-song",
        ] {
            assert!(allowed(good).is_some(), "{good}");
        }
        for bad in [
            "http://10.77.3.103:4650/",
            "https://evil.example/youtube.com",
            "https://youtube.com.evil.example/watch",
            "file:///etc/passwd",
            "https://user@www.youtube.com/watch?v=x",
            "https://www.youtube.com:8443/watch?v=x",
            "not a link",
        ] {
            assert!(allowed(bad).is_none(), "{bad}");
        }
        assert!(picture_allowed("https://i.ytimg.com/vi/x/hqdefault.jpg").is_some());
        assert!(picture_allowed("https://lh3.googleusercontent.com/abc=w544").is_some());
        assert!(picture_allowed("http://i.ytimg.com/vi/x/hqdefault.jpg").is_none());
        assert!(picture_allowed("https://example.com/cover.jpg").is_none());
    }

    fn page(name: &str) -> Value {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("tests/fixtures/ytdlp")
            .join(name);
        serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap()
    }

    #[test]
    fn a_song_is_read_on_its_album_with_its_artist_once() {
        let preview = read_page(&page("link_song_demise.json")).unwrap();

        assert_eq!(preview.title, "A New Beginning");
        assert_eq!(preview.artist, "bookworm");
        assert_eq!(preview.kind, "Album");
        assert_eq!(preview.year.as_deref(), Some("2026"));
        assert_eq!(
            preview.tracks,
            [LinkTrack {
                position: 1,
                title: "DEMISE".to_owned(),
                artist: "bookworm".to_owned(),
                duration_ms: Some(124_000),
                source: "qj9kRCH6VY0".to_owned(),
                picture: preview.tracks[0].picture.clone(),
            }]
        );
        assert!(preview.picture.unwrap().starts_with("https://i.ytimg.com/"));
    }

    #[test]
    fn an_album_is_read_with_its_songs_in_order() {
        let preview = read_page(&page("link_album_a_new_beginning.json")).unwrap();

        assert_eq!(preview.title, "A New Beginning");
        assert_eq!(preview.artist, "bookworm");
        assert_eq!(preview.kind, "Album");
        assert_eq!(preview.tracks.len(), 8);
        assert_eq!(preview.tracks[0].title, "DEMISE");
        assert_eq!(preview.tracks[0].source, "qj9kRCH6VY0");
        assert_eq!(preview.tracks[1].position, 2);
        assert_eq!(preview.tracks[1].title, "Silent Echo");
        assert_eq!(preview.tracks[1].duration_ms, Some(99_000));
        // The square cover, the largest that is there: not the one yt-dlp
        // lists without the signature YouTube asks for.
        let picture = preview.picture.as_deref().unwrap_or_default();
        assert!(
            picture.starts_with("https://i9.ytimg.com/s_p/")
                && picture.contains("/sddefault.jpg?sqp="),
            "{picture}"
        );
    }

    #[test]
    fn a_bandcamp_album_learns_its_artist_and_cover_from_its_first_song() {
        let mut preview = read_page(&page("link_album_bandcamp_brief.json")).unwrap();
        assert_eq!(preview.artist, "Unknown Artist");
        assert_eq!(preview.picture, None);
        assert_eq!(preview.tracks.len(), 24);
        assert_eq!(
            preview.tracks[0].source,
            "https://c418.bandcamp.com/track/key"
        );

        fill_in(
            &mut preview,
            &page("link_album_bandcamp_first.json")["entries"][0],
        );

        assert_eq!(preview.title, "Minecraft - Volume Alpha");
        assert_eq!(preview.artist, "C418");
        assert_eq!(preview.tracks[0].artist, "C418");
        assert_eq!(preview.year.as_deref(), Some("2011"));
        assert_eq!(
            preview.picture.as_deref(),
            Some("https://f4.bcbits.com/img/a3390257927_5.jpg")
        );
    }

    #[test]
    fn a_page_with_nothing_on_it_is_nothing() {
        assert_eq!(
            read_page(&serde_json::json!({
                "_type": "playlist",
                "webpage_url": "https://www.youtube.com/playlist?list=x",
                "entries": [],
            })),
            None
        );
    }
}
