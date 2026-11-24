//! YouTube Music asked directly, over the API its own apps use (InnerTube),
//! instead of through yt-dlp: a song search as YouTube Music's web client,
//! and where a song's audio is as YouTube's visionOS app, the client yt-dlp
//! itself uses for that today. Each is one request of a few hundred
//! milliseconds, where yt-dlp takes seconds to start and answer.
//!
//! YouTube changes what its clients may do without notice, so this is only
//! ever tried first: the YouTube Music source asks yt-dlp whenever it fails
//! (see [`super::ytdlp`]). A video YouTube would not give this way goes to
//! yt-dlp for a while, and only refusals several times in a row stop it
//! being tried for everything.

use std::collections::HashMap;
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use reqwest::header::USER_AGENT;
use reqwest::{StatusCode, Url};
use serde_json::{Value, json};

use super::ytdlp::{expiry, is_video_id};
use super::{Candidate, StreamTarget, Wanted};

/// YouTube Music's web client, as yt-dlp describes it.
const MUSIC_CLIENT: &str = "WEB_REMIX";
const MUSIC_CLIENT_ID: &str = "67";
const MUSIC_CLIENT_VERSION: &str = "1.20260707.12.00";
const BROWSER_USER_AGENT: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 \
     (KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36";

/// YouTube's visionOS app, as yt-dlp describes it. Its answers carry
/// addresses that work as they are, for whole files, without a token.
const VISIONOS_CLIENT: &str = "VISIONOS";
const VISIONOS_CLIENT_ID: &str = "101";
const VISIONOS_CLIENT_VERSION: &str = "1.02";
const VISIONOS_USER_AGENT: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) \
     AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";

/// YouTube Music's search filter for songs, as ytmusicapi builds it.
const SONGS: &str = "EgWKAQIIAWoMEA4QChADEAQQCRAF";
/// The same, for videos only: uploads not released as songs.
const VIDEOS: &str = "EgWKAQIQAWoMEA4QChADEAQQCRAF";
/// The same, for albums, singles and EPs.
const ALBUMS: &str = "EgWKAQIYAWoMEA4QChADEAQQCRAF";
/// The same, for playlists people made.
const COMMUNITY_PLAYLISTS: &str = "EgeKAQQoAEABagwQDhAKEAMQBBAJEAU=";
/// The same, for YouTube Music's own playlists.
const FEATURED_PLAYLISTS: &str = "EgeKAQQoADgBagwQDhAKEAMQBBAJEAU=";
/// How many songs of a search are offered, as many as yt-dlp is asked for.
const CANDIDATES: usize = 4;
/// How many videos: all of one answer, about twenty. A song may be uploaded
/// many times, and the upload of the right take need not come first.
const VIDEO_CANDIDATES: usize = 40;
/// The most albums, and the most singles and EPs, read of an artist: the
/// first page of all of them, where YouTube Music has one.
const MOST_OF_A_KIND: usize = 100;
/// Opus at around 130 to 160 kbps: what yt-dlp's `bestaudio` picks.
const OPUS: i64 = 251;

const REQUEST_LIMIT: Duration = Duration::from_secs(10);
/// How long a visitor ID is used before a fresh one is asked for.
const VISITOR_LIFETIME: Duration = Duration::from_secs(6 * 60 * 60);
/// Refusals in a row, without an answer between, after which YouTube Music
/// is not asked directly for [`REST`]. One alone may be a blip.
pub const REFUSALS_BEFORE_RESTING: u32 = 3;
/// How long YouTube Music is not asked directly once it kept refusing.
pub const REST: Duration = Duration::from_secs(10 * 60);
/// How long a video YouTube would not give this way is asked of yt-dlp.
pub const AVOID: Duration = Duration::from_secs(30 * 60);

/// Why YouTube Music could not be asked directly.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum DirectError {
    /// YouTube refused the client itself, so asking again soon is no use:
    /// a bot check, a refused request, or an answer no longer understood.
    #[error("YouTube refused to be asked directly: {0}")]
    Refused(String),
    /// This one video cannot be played this way.
    #[error("YouTube will not play this video this way: {0}")]
    Unavailable(String),
    /// The request did not get through, this time.
    #[error("YouTube Music could not be asked directly: {0}")]
    Unreachable(String),
}

/// Asks YouTube Music directly. Holds the visitor ID YouTube gave, which
/// every request for audio must carry, and how asking has been going.
pub struct Direct {
    http: reqwest::Client,
    /// `https://music.youtube.com`, or a stand-in in tests.
    music: Url,
    /// `https://www.youtube.com`, or a stand-in in tests.
    youtube: Url,
    visitor: Mutex<Option<(String, Instant)>>,
    health: Mutex<Health>,
}

/// How asking YouTube Music directly is going.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "snake_case")]
pub enum DirectState {
    /// Not asked since the server started, its sources changed, or it
    /// rested.
    Untried,
    Answering,
    Unreachable,
    /// Refused lately, but not often enough in a row to rest.
    Refusing,
    Resting,
}

/// [`DirectState`], and while resting, for how much longer.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
pub struct DirectStatus {
    pub state: DirectState,
    pub resting_seconds: Option<u64>,
}

#[derive(Default)]
struct Health {
    /// Whether the last request got an answer, or could not reach YouTube;
    /// `None` before one has done either.
    last_reached: Option<bool>,
    /// Refusals since YouTube last answered.
    refusals_in_a_row: u32,
    resting_until: Option<Instant>,
    /// Videos asked of yt-dlp, until when.
    avoided: HashMap<String, Instant>,
}

impl Default for Direct {
    fn default() -> Self {
        Self::new()
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

impl Direct {
    pub fn new() -> Self {
        Self::with_hosts(
            Url::parse("https://music.youtube.com").expect("a fixed address"),
            Url::parse("https://www.youtube.com").expect("a fixed address"),
        )
    }

    /// Asks `music` and `youtube` instead of YouTube's own hosts.
    pub fn with_hosts(music: Url, youtube: Url) -> Self {
        Self {
            http: reqwest::Client::builder()
                .timeout(REQUEST_LIMIT)
                .build()
                .expect("a plain client can be built"),
            music,
            youtube,
            visitor: Mutex::new(None),
            health: Mutex::new(Health::default()),
        }
    }

    /// Whether YouTube Music is not being asked directly for now, after it
    /// refused [`REFUSALS_BEFORE_RESTING`] times in a row.
    pub fn resting(&self) -> bool {
        lock(&self.health)
            .resting_until
            .is_some_and(|until| Instant::now() < until)
    }

    /// How asking directly is going, for administrators to see.
    pub fn status(&self) -> DirectStatus {
        let health = lock(&self.health);
        let now = Instant::now();
        let resting_seconds = health
            .resting_until
            .filter(|until| now < *until)
            .map(|until| (until - now).as_secs_f64().ceil() as u64);
        let state = if resting_seconds.is_some() {
            DirectState::Resting
        } else if health.refusals_in_a_row > 0 {
            DirectState::Refusing
        } else {
            match health.last_reached {
                Some(true) => DirectState::Answering,
                Some(false) => DirectState::Unreachable,
                None => DirectState::Untried,
            }
        };
        DirectStatus {
            state,
            resting_seconds,
        }
    }

    /// Whether `video_id`'s audio is to be asked for directly: not while
    /// resting, nor for a video YouTube lately would not give this way.
    pub fn asks_for(&self, video_id: &str) -> bool {
        if self.resting() {
            return false;
        }
        let mut health = lock(&self.health);
        let now = Instant::now();
        health.avoided.retain(|_, until| *until > now);
        !health.avoided.contains_key(video_id)
    }

    /// Notes that YouTube refused an address this or yt-dlp got for
    /// `video_id` as the visionOS client, when it was read: that video goes
    /// to yt-dlp for a while, and it counts as a refusal.
    pub fn address_refused(&self, video_id: &str) {
        self.avoid(video_id);
        self.refused("YouTube refused an address it gave the visionOS client");
    }

    fn avoid(&self, video_id: &str) {
        lock(&self.health)
            .avoided
            .insert(video_id.to_owned(), Instant::now() + AVOID);
    }

    /// Counts a refusal, and rests once there have been enough in a row.
    fn refused(&self, why: &str) {
        let mut health = lock(&self.health);
        health.refusals_in_a_row += 1;
        if health.refusals_in_a_row < REFUSALS_BEFORE_RESTING {
            tracing::debug!(%why, in_a_row = health.refusals_in_a_row, "YouTube refused to be asked directly");
            return;
        }
        tracing::info!(
            %why,
            in_a_row = health.refusals_in_a_row,
            minutes = REST.as_secs() / 60,
            "YouTube keeps refusing to be asked directly, so only yt-dlp is asked for a while"
        );
        health.refusals_in_a_row = 0;
        health.last_reached = None;
        health.resting_until = Some(Instant::now() + REST);
    }

    /// Notes how a request went: an answer, whatever it said, ends a run of
    /// refusals; a refusal adds to one.
    fn note<T>(&self, result: &Result<T, DirectError>) {
        match result {
            Err(DirectError::Refused(why)) => self.refused(why),
            Err(DirectError::Unreachable(_)) => lock(&self.health).last_reached = Some(false),
            Ok(_) | Err(DirectError::Unavailable(_)) => {
                let mut health = lock(&self.health);
                health.refusals_in_a_row = 0;
                health.last_reached = Some(true);
            }
        }
    }

    /// The first few songs YouTube Music finds for the artist and title.
    pub async fn search(&self, wanted: &Wanted) -> Result<Vec<Candidate>, DirectError> {
        let result = self
            .search_for(&format!("{} {}", wanted.artist, wanted.title))
            .await
            .map(|answer| songs(&answer, CANDIDATES));
        self.note(&result);
        result
    }

    /// The videos YouTube Music finds for `words`, for a song it has no song
    /// of: uploads of game soundtracks, say.
    pub async fn search_videos(&self, words: &str) -> Result<Vec<Candidate>, DirectError> {
        let result = self
            .search_with(words, VIDEOS)
            .await
            .map(|answer| songs(&answer, VIDEO_CANDIDATES));
        self.note(&result);
        result
    }

    /// The YouTube Music ID of the album the song `video_id` is on, found by
    /// searching its songs for `words` (its artist and title): `None` if no
    /// song found is that video, or it names no album.
    pub async fn album_of(
        &self,
        video_id: &str,
        words: &str,
    ) -> Result<Option<String>, DirectError> {
        let result = self.search_with(words, SONGS).await.map(|answer| {
            let mut items = Vec::new();
            collect(&answer, "musicResponsiveListItemRenderer", &mut items);
            items
                .into_iter()
                .filter_map(|item| music_row(item, RowKind::Song))
                .find(|row| row.video_id == video_id)
                .and_then(|row| row.album_id)
        });
        self.note(&result);
        result
    }

    /// What YouTube Music finds for `words`, as songs and as videos, each
    /// row as it describes it. For searches people make, not for matching.
    pub async fn find(&self, words: &str) -> Result<Vec<MusicRow>, DirectError> {
        let (songs, videos) = tokio::join!(
            self.search_with(words, SONGS),
            self.search_with(words, VIDEOS),
        );
        let result = match (songs, videos) {
            (Err(error), Err(_)) => Err(error),
            (songs, videos) => {
                let mut rows = Vec::new();
                for (answer, kind) in [(songs, RowKind::Song), (videos, RowKind::Video)] {
                    if let Ok(answer) = answer {
                        let mut items = Vec::new();
                        collect(&answer, "musicResponsiveListItemRenderer", &mut items);
                        rows.extend(items.into_iter().filter_map(|item| music_row(item, kind)));
                    }
                }
                Ok(rows)
            }
        };
        self.note(&result);
        result
    }

    /// The albums, singles and EPs YouTube Music finds for `words`, in its
    /// order, each as it describes it.
    pub async fn find_albums(&self, words: &str) -> Result<Vec<MusicList>, DirectError> {
        let result = self
            .search_with(words, ALBUMS)
            .await
            .map(|answer| lists(&answer, false));
        self.note(&result);
        result
    }

    /// The playlists YouTube Music finds for `words`: its own, then those
    /// people made, each in its order.
    pub async fn find_playlists(&self, words: &str) -> Result<Vec<MusicList>, DirectError> {
        let (featured, community) = tokio::join!(
            self.search_with(words, FEATURED_PLAYLISTS),
            self.search_with(words, COMMUNITY_PLAYLISTS),
        );
        let result = match (featured, community) {
            (Err(error), Err(_)) => Err(error),
            (featured, community) => Ok([(featured, true), (community, false)]
                .into_iter()
                .filter_map(|(answer, featured)| Some(lists(&answer.ok()?, featured)))
                .flatten()
                .collect()),
        };
        self.note(&result);
        result
    }

    /// The YouTube Music artist (`UC…`) the song `video_id` is credited
    /// to, found by searching its songs for `words` (its artist and title):
    /// the one named `name` where it names several, else the first. `None`
    /// if no song found is that video, or it names no artist with a page.
    pub async fn artist_of(
        &self,
        video_id: &str,
        words: &str,
        name: &str,
    ) -> Result<Option<String>, DirectError> {
        let result = self.search_with(words, SONGS).await.map(|answer| {
            let mut items = Vec::new();
            collect(&answer, "musicResponsiveListItemRenderer", &mut items);
            let item = items
                .into_iter()
                .find(|item| item["playlistItemData"]["videoId"] == video_id)?;
            let artists = row_artists(item);
            let wanted = crate::names::key(name);
            artists
                .iter()
                .find(|(credited, _)| crate::names::key(credited) == wanted)
                .or(artists.first())
                .map(|(_, id)| id.clone())
        });
        self.note(&result);
        result
    }

    /// The YouTube Music page of the artist `artist` (`UC…`): their name,
    /// photo, and albums, then singles and EPs, each in its order. Where a
    /// shelf of them leads to a page of all of them, that page's, at most a
    /// hundred of each.
    pub async fn artist_page(&self, artist: &str) -> Result<ArtistPage, DirectError> {
        let result = self.read_artist_page(artist).await;
        self.note(&result);
        result
    }

    async fn read_artist_page(&self, artist: &str) -> Result<ArtistPage, DirectError> {
        if !is_artist_id(artist) {
            return Err(DirectError::Unavailable(
                "that is not a YouTube Music artist".to_owned(),
            ));
        }
        let page = self.browse(artist, None).await?;
        let header = page["header"]
            .as_object()
            .and_then(|header| header.values().next())
            .unwrap_or(&Value::Null);
        let name = title_runs(&header["title"]).trim().to_owned();
        let picture = banner(header);
        let mut shelves = Vec::new();
        collect(&page, "musicCarouselShelfRenderer", &mut shelves);
        let mut releases: Vec<Release> = Vec::new();
        for shelf in shelves {
            let header = &shelf["header"]["musicCarouselShelfBasicHeaderRenderer"];
            let label = match title_runs(&header["title"]).as_str() {
                "Albums" => "Album",
                "Singles" | "EPs" | "Singles & EPs" | "Singles and EPs" => "Single",
                _ => continue,
            };
            let all = &header["moreContentButton"]["buttonRenderer"]["navigationEndpoint"]["browseEndpoint"];
            let more = match all["browseId"].as_str() {
                Some(id) => Some(self.browse(id, all["params"].as_str()).await?),
                None => None,
            };
            let mut items = Vec::new();
            match &more {
                Some(more) => collect(more, "musicTwoRowItemRenderer", &mut items),
                None => collect(&shelf["contents"], "musicTwoRowItemRenderer", &mut items),
            }
            for release in items
                .into_iter()
                .filter_map(|item| release(item, &name, label))
                .take(MOST_OF_A_KIND)
            {
                if !releases.iter().any(|kept| kept.list.id == release.list.id) {
                    releases.push(release);
                }
            }
        }
        Ok(ArtistPage {
            name,
            picture,
            releases,
        })
    }

    async fn browse(&self, id: &str, params: Option<&str>) -> Result<Value, DirectError> {
        let mut body = json!({
            "context": { "client": {
                "clientName": MUSIC_CLIENT,
                "clientVersion": MUSIC_CLIENT_VERSION,
                "hl": "en",
            } },
            "browseId": id,
        });
        if let Some(params) = params {
            body["params"] = json!(params);
        }
        self.call(
            endpoint(&self.music, "youtubei/v1/browse?prettyPrint=false"),
            Client::Music,
            None,
            body,
        )
        .await
    }

    /// Where `video_id`'s audio streams from, asked as YouTube's visionOS
    /// app. Without a visitor ID at hand, one is had by searching for
    /// `words`. A video YouTube will not give this way goes to yt-dlp for
    /// [`AVOID`].
    pub async fn audio(&self, video_id: &str, words: &str) -> Result<StreamTarget, DirectError> {
        if !is_video_id(video_id) {
            return Err(DirectError::Unavailable(
                "that is not a YouTube video".to_owned(),
            ));
        }
        let result = self.ask_for_audio(video_id, words).await;
        if let Err(DirectError::Unavailable(_)) = &result {
            self.avoid(video_id);
        }
        self.note(&result);
        result
    }

    async fn ask_for_audio(
        &self,
        video_id: &str,
        words: &str,
    ) -> Result<StreamTarget, DirectError> {
        let (visitor, fresh) = self.visitor(words).await?;
        let mut answer = self.player(video_id, &visitor).await?;
        if !fresh && answer["playabilityStatus"]["status"] == "LOGIN_REQUIRED" {
            // An old visitor ID may have worn out: once more with a new one.
            *lock(&self.visitor) = None;
            let (visitor, _) = self.visitor(words).await?;
            answer = self.player(video_id, &visitor).await?;
        }
        audio_in(&answer)
    }

    async fn search_for(&self, words: &str) -> Result<Value, DirectError> {
        self.search_with(words, SONGS).await
    }

    async fn search_with(&self, words: &str, filter: &str) -> Result<Value, DirectError> {
        let answer = self
            .call(
                endpoint(&self.music, "youtubei/v1/search?prettyPrint=false"),
                Client::Music,
                None,
                json!({
                    "context": { "client": {
                        "clientName": MUSIC_CLIENT,
                        "clientVersion": MUSIC_CLIENT_VERSION,
                        "hl": "en",
                    } },
                    "query": words,
                    "params": filter,
                }),
            )
            .await?;
        if let Some(visitor) = answer["responseContext"]["visitorData"]
            .as_str()
            .filter(|visitor| !visitor.is_empty())
        {
            *lock(&self.visitor) = Some((visitor.to_owned(), Instant::now()));
        }
        Ok(answer)
    }

    /// The visitor ID to send, and whether it was had just now.
    async fn visitor(&self, words: &str) -> Result<(String, bool), DirectError> {
        let kept = lock(&self.visitor).clone();
        if let Some((visitor, since)) = kept
            && since.elapsed() < VISITOR_LIFETIME
        {
            return Ok((visitor, false));
        }
        self.search_for(words).await?;
        let kept = lock(&self.visitor).clone();
        kept.map(|(visitor, _)| (visitor, true))
            .ok_or_else(|| DirectError::Refused("YouTube Music gave no visitor ID".to_owned()))
    }

    async fn player(&self, video_id: &str, visitor: &str) -> Result<Value, DirectError> {
        self.call(
            endpoint(&self.youtube, "youtubei/v1/player?prettyPrint=false"),
            Client::VisionOs,
            Some(visitor),
            json!({
                "context": { "client": {
                    "clientName": VISIONOS_CLIENT,
                    "clientVersion": VISIONOS_CLIENT_VERSION,
                    "deviceMake": "Apple",
                    "deviceModel": "RealityDevice17,1",
                    "userAgent": VISIONOS_USER_AGENT,
                    "osName": "visionOS",
                    "osVersion": "26.5.23O471",
                    "hl": "en",
                    "visitorData": visitor,
                } },
                "videoId": video_id,
                "contentCheckOk": true,
                "racyCheckOk": true,
            }),
        )
        .await
    }

    async fn call(
        &self,
        url: Url,
        client: Client,
        visitor: Option<&str>,
        body: Value,
    ) -> Result<Value, DirectError> {
        let (user_agent, id, version) = match client {
            Client::Music => (BROWSER_USER_AGENT, MUSIC_CLIENT_ID, MUSIC_CLIENT_VERSION),
            Client::VisionOs => (
                VISIONOS_USER_AGENT,
                VISIONOS_CLIENT_ID,
                VISIONOS_CLIENT_VERSION,
            ),
        };
        let mut request = self
            .http
            .post(url.clone())
            .header(USER_AGENT, user_agent)
            .header("Origin", url.origin().ascii_serialization())
            .header("X-YouTube-Client-Name", id)
            .header("X-YouTube-Client-Version", version)
            .json(&body);
        if let Some(visitor) = visitor {
            request = request.header("X-Goog-Visitor-Id", visitor);
        }
        let response = request
            .send()
            .await
            .map_err(|error| DirectError::Unreachable(error.without_url().to_string()))?;
        let status = response.status();
        if matches!(
            status,
            StatusCode::FORBIDDEN | StatusCode::TOO_MANY_REQUESTS
        ) {
            return Err(DirectError::Refused(format!(
                "it answered HTTP {}",
                status.as_u16()
            )));
        }
        if !status.is_success() {
            return Err(DirectError::Unreachable(format!(
                "it answered HTTP {}",
                status.as_u16()
            )));
        }
        response
            .json()
            .await
            .map_err(|_| DirectError::Refused("its answer was not understood".to_owned()))
    }
}

/// One of YouTube's API endpoints on `host`.
fn endpoint(host: &Url, path: &str) -> Url {
    host.join(path).expect("a fixed path joins any address")
}

#[derive(Clone, Copy)]
enum Client {
    Music,
    VisionOs,
}

/// Whether `url` is an address of YouTube's visionOS client, whoever asked
/// for it. If YouTube refuses one when it is read, that client is closed.
pub fn from_visionos(url: &str) -> bool {
    Url::parse(url).is_ok_and(|url| {
        url.query_pairs()
            .any(|(key, value)| key == "c" && value == VISIONOS_CLIENT)
    })
}

/// Whether a row of a search is a song, as released, or a video, as
/// uploaded.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RowKind {
    Song,
    Video,
}

/// One row of a YouTube Music search, as it describes it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MusicRow {
    pub kind: RowKind,
    pub video_id: String,
    pub title: String,
    /// Each artist, or for a video, the channel.
    pub artists: Vec<String>,
    /// The album a song is on.
    pub album: Option<String>,
    /// That album's YouTube Music ID (`MPREb_…`), which opens it as
    /// `https://music.youtube.com/browse/<id>`.
    pub album_id: Option<String>,
    pub duration_ms: Option<i64>,
    /// How often it has been played or watched.
    pub plays: Option<u64>,
    /// Its picture: a song's album cover, a video's frame.
    pub picture: Option<String>,
}

/// A row of a song or video search: its title in the first column, then
/// "Artist • Album • 4:20" for a song or "Channel • 1.2M views • 4:20" for
/// a video, with a song's plays in a third.
fn music_row(item: &Value, kind: RowKind) -> Option<MusicRow> {
    if item["musicItemRendererDisplayPolicy"] == "MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT" {
        return None;
    }
    let video_id = item["playlistItemData"]["videoId"]
        .as_str()
        .filter(|id| is_video_id(id))?
        .to_owned();
    let columns = item["flexColumns"].as_array()?;
    let title: String = runs(columns.first()?).concat().trim().to_owned();
    if title.is_empty() {
        return None;
    }
    let mut artists = Vec::new();
    let mut album = None;
    let mut album_id = None;
    let mut duration_ms = None;
    let mut plays = None;
    for column in columns.iter().skip(1) {
        for run in column["musicResponsiveListItemFlexColumnRenderer"]["text"]["runs"]
            .as_array()
            .into_iter()
            .flatten()
        {
            let Some(text) = run["text"].as_str().map(str::trim) else {
                continue;
            };
            let page = run["navigationEndpoint"]["browseEndpoint"]
                ["browseEndpointContextSupportedConfigs"]["browseEndpointContextMusicConfig"]
                ["pageType"]
                .as_str()
                .unwrap_or_default();
            if text.is_empty() || text == "•" || text == "&" || text == "," {
                continue;
            }
            match page {
                "MUSIC_PAGE_TYPE_ALBUM" => {
                    album = Some(text.to_owned());
                    album_id = run["navigationEndpoint"]["browseEndpoint"]["browseId"]
                        .as_str()
                        .filter(|id| id.starts_with("MPREb_") && is_video_id(id))
                        .map(str::to_owned);
                }
                "MUSIC_PAGE_TYPE_ARTIST" | "MUSIC_PAGE_TYPE_USER_CHANNEL" => {
                    artists.push(text.to_owned());
                }
                _ => {
                    if let Some(length) = clock(text) {
                        duration_ms = Some(length);
                    } else if text.ends_with("plays") || text.ends_with("views") {
                        plays = crate::names::count(text);
                    } else if artists.is_empty() && album.is_none() && duration_ms.is_none() {
                        // An artist the row does not link to.
                        artists.push(text.to_owned());
                    }
                }
            }
        }
    }
    let picture = item["thumbnail"]["musicThumbnailRenderer"]["thumbnail"]["thumbnails"]
        .as_array()
        .and_then(|pictures| pictures.last())
        .and_then(|picture| picture["url"].as_str())
        .map(str::to_owned);
    Some(MusicRow {
        kind,
        video_id,
        title,
        artists,
        album,
        album_id,
        duration_ms,
        plays,
        picture,
    })
}

/// What a list a search found is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ListKind {
    Album,
    Playlist,
}

/// An album or a playlist in a YouTube Music search, as it describes it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MusicList {
    pub kind: ListKind,
    /// An album's YouTube Music ID (`MPREb_…`), or a playlist's own.
    pub id: String,
    pub title: String,
    /// "Album", "Single" or "EP"; "Playlist" for a playlist.
    pub label: String,
    /// An album's artists, or who made a playlist.
    pub by: Vec<String>,
    pub year: Option<String>,
    /// How many songs it has, where the row says.
    pub songs: Option<u64>,
    /// How often a playlist has been played, where the row says.
    pub views: Option<u64>,
    /// Whether YouTube Music made it, rather than a person.
    pub featured: bool,
    /// Whether YouTube Music plays it only for its Premium members, as it
    /// does some soundtracks: neither it nor yt-dlp gives the server its
    /// audio.
    pub premium: bool,
    pub picture: Option<String>,
}

impl MusicList {
    /// Its page on YouTube Music, which `POST /links` reads.
    pub fn link(&self) -> String {
        match self.kind {
            ListKind::Album => format!("https://music.youtube.com/browse/{}", self.id),
            ListKind::Playlist => format!("https://music.youtube.com/playlist?list={}", self.id),
        }
    }
}

/// The albums or playlists in a YouTube Music search answer, in its order.
fn lists(answer: &Value, featured: bool) -> Vec<MusicList> {
    let mut items = Vec::new();
    collect(answer, "musicResponsiveListItemRenderer", &mut items);
    items
        .into_iter()
        .filter_map(|item| music_list(item, featured))
        .collect()
}

/// A row of an album or playlist search: its title in the first column,
/// then "Album • Artist • 2013" for an album, or "Maker • 36K views" (or
/// "• 151 songs") for a playlist.
fn music_list(item: &Value, featured: bool) -> Option<MusicList> {
    if item["musicItemRendererDisplayPolicy"] == "MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT" {
        return None;
    }
    let browse = &item["navigationEndpoint"]["browseEndpoint"];
    let browse_id = browse["browseId"].as_str()?;
    let page = browse["browseEndpointContextSupportedConfigs"]["browseEndpointContextMusicConfig"]
        ["pageType"]
        .as_str()?;
    let (kind, id) = match page {
        "MUSIC_PAGE_TYPE_ALBUM" if browse_id.starts_with("MPREb_") => (ListKind::Album, browse_id),
        "MUSIC_PAGE_TYPE_PLAYLIST" => (ListKind::Playlist, browse_id.strip_prefix("VL")?),
        _ => return None,
    };
    // Longer than a video's: "RDCLAK5uy_…" is 43 characters.
    let fits = (10..=64).contains(&id.len())
        && id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_');
    if !fits {
        return None;
    }
    let columns = item["flexColumns"].as_array()?;
    let title: String = runs(columns.first()?).concat().trim().to_owned();
    if title.is_empty() {
        return None;
    }
    // The second column's parts, between its dots, each the names in it.
    let mut parts: Vec<Vec<String>> = vec![Vec::new()];
    for text in columns.get(1).map(runs).unwrap_or_default() {
        let text = text.trim();
        match text {
            "•" => parts.push(Vec::new()),
            "" | "," | "&" => {}
            _ => parts.last_mut()?.push(text.to_owned()),
        }
    }
    parts.retain(|part| !part.is_empty());

    let mut list = MusicList {
        kind,
        id: id.to_owned(),
        title,
        label: "Playlist".to_owned(),
        by: Vec::new(),
        year: None,
        songs: None,
        views: None,
        featured,
        // Its play button offers Premium instead of playing it.
        premium: item["overlay"]["musicItemThumbnailOverlayRenderer"]["content"]
            ["musicPlayButtonRenderer"]["playNavigationEndpoint"]["showDialogCommand"]
            ["panelLoadingStrategy"]["requestTemplate"]["panelId"]
            .as_str()
            .is_some_and(|panel| panel.contains("premium")),
        picture: item["thumbnail"]["musicThumbnailRenderer"]["thumbnail"]["thumbnails"]
            .as_array()
            .and_then(|pictures| pictures.last())
            .and_then(|picture| picture["url"].as_str())
            .map(str::to_owned),
    };
    let mut parts = parts.into_iter().peekable();
    if kind == ListKind::Album {
        list.label = "Album".to_owned();
        if let Some(label) =
            parts.next_if(|part| matches!(part.concat().as_str(), "Album" | "Single" | "EP"))
        {
            list.label = label.concat();
        }
    }
    for part in parts {
        let text = part.concat();
        if text.len() == 4 && text.chars().all(|c| c.is_ascii_digit()) {
            list.year = Some(text);
        } else if [" views", " view", " plays"]
            .iter()
            .any(|end| text.ends_with(end))
        {
            list.views = crate::names::count(&text);
        } else if text.ends_with(" songs") || text.ends_with(" song") {
            list.songs = crate::names::count(&text);
        } else if list.by.is_empty() {
            list.by = part;
        }
    }
    Some(list)
}

/// An artist's page on YouTube Music.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ArtistPage {
    pub name: String,
    /// The picture at the top of their page: wide, with them in the middle.
    pub picture: Option<String>,
    /// Their albums, then their singles and EPs.
    pub releases: Vec<Release>,
}

/// The picture at the top of an artist's page, about 1440 pixels wide,
/// where it has one.
fn banner(header: &Value) -> Option<String> {
    let pictures =
        header["thumbnail"]["musicThumbnailRenderer"]["thumbnail"]["thumbnails"].as_array()?;
    let width = |picture: &Value| picture["width"].as_u64().unwrap_or(0);
    pictures
        .iter()
        .filter(|picture| width(picture) <= 1440)
        .max_by_key(|picture| width(picture))
        .or(pictures.last())
        .and_then(|picture| picture["url"].as_str())
        .filter(|url| url.starts_with("https://"))
        .map(str::to_owned)
}

/// An album, single or EP on an artist's YouTube Music page.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Release {
    pub list: MusicList,
    /// The playlist its songs play as (`OLAK5uy_…`), which a link to it may
    /// name instead of the album.
    pub playlist: Option<String>,
}

/// One cover of an artist's page: its title, then "Single • 2026" (or just
/// "2026" on the albums' shelf), opening the album. `by` is the artist
/// whose page it is, and `label` what the shelf holds where the cover does
/// not say.
fn release(item: &Value, by: &str, label: &str) -> Option<Release> {
    let browse = &item["navigationEndpoint"]["browseEndpoint"];
    let id = browse["browseId"]
        .as_str()
        .filter(|id| id.starts_with("MPREb_") && is_video_id(id))?;
    if browse["browseEndpointContextSupportedConfigs"]["browseEndpointContextMusicConfig"]["pageType"]
        != "MUSIC_PAGE_TYPE_ALBUM"
    {
        return None;
    }
    let title = title_runs(&item["title"]).trim().to_owned();
    if title.is_empty() {
        return None;
    }
    let mut list = MusicList {
        kind: ListKind::Album,
        id: id.to_owned(),
        title,
        label: label.to_owned(),
        by: [by.trim()]
            .into_iter()
            .filter(|by| !by.is_empty())
            .map(str::to_owned)
            .collect(),
        year: None,
        songs: None,
        views: None,
        featured: false,
        premium: false,
        picture: item["thumbnailRenderer"]["musicThumbnailRenderer"]["thumbnail"]["thumbnails"]
            .as_array()
            .and_then(|pictures| pictures.last())
            .and_then(|picture| picture["url"].as_str())
            .map(str::to_owned),
    };
    for part in title_runs(&item["subtitle"]).split('•').map(str::trim) {
        match part {
            "Album" | "Single" | "EP" => list.label = part.to_owned(),
            year if year.len() == 4 && year.chars().all(|c| c.is_ascii_digit()) => {
                list.year = Some(year.to_owned());
            }
            _ => {}
        }
    }
    let play = &item["thumbnailOverlay"]["musicItemThumbnailOverlayRenderer"]["content"]["musicPlayButtonRenderer"]
        ["playNavigationEndpoint"];
    list.premium = play["showDialogCommand"]["panelLoadingStrategy"]["requestTemplate"]["panelId"]
        .as_str()
        .is_some_and(|panel| panel.contains("premium"));
    let playlist = play["watchPlaylistEndpoint"]["playlistId"]
        .as_str()
        .filter(|id| id.starts_with("OLAK5uy_") && (10..=64).contains(&id.len()))
        .filter(|id| {
            id.chars()
                .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
        })
        .map(str::to_owned);
    Some(Release { list, playlist })
}

/// The artists a song or video row credits that have a page, as each is
/// credited and that page's ID (`UC…`), in order.
fn row_artists(item: &Value) -> Vec<(String, String)> {
    let mut artists = Vec::new();
    for column in item["flexColumns"].as_array().into_iter().flatten().skip(1) {
        for run in column["musicResponsiveListItemFlexColumnRenderer"]["text"]["runs"]
            .as_array()
            .into_iter()
            .flatten()
        {
            let browse = &run["navigationEndpoint"]["browseEndpoint"];
            let artist = browse["browseEndpointContextSupportedConfigs"]["browseEndpointContextMusicConfig"]
                ["pageType"]
                == "MUSIC_PAGE_TYPE_ARTIST";
            if let (true, Some(text), Some(id)) = (
                artist,
                run["text"].as_str().map(str::trim),
                browse["browseId"].as_str().filter(|id| is_artist_id(id)),
            ) {
                artists.push((text.to_owned(), id.to_owned()));
            }
        }
    }
    artists
}

/// A YouTube channel's ID, as an artist's page has: "UC" and 22 more.
fn is_artist_id(id: &str) -> bool {
    id.len() == 24
        && id.starts_with("UC")
        && id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
}

/// All the text of a `{"runs": [...]}`, as one.
fn title_runs(text: &Value) -> String {
    text["runs"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|run| run["text"].as_str())
        .collect()
}

/// The songs (or videos) in a YouTube Music search answer, at most `most`.
fn songs(answer: &Value, most: usize) -> Vec<Candidate> {
    let mut items = Vec::new();
    collect(answer, "musicResponsiveListItemRenderer", &mut items);
    items.into_iter().filter_map(song).take(most).collect()
}

/// Everything under `key`, anywhere in `value`.
fn collect<'a>(value: &'a Value, key: &str, found: &mut Vec<&'a Value>) {
    match value {
        Value::Object(fields) => {
            for (name, inner) in fields {
                if name == key {
                    found.push(inner);
                } else {
                    collect(inner, key, found);
                }
            }
        }
        Value::Array(items) => {
            for item in items {
                collect(item, key, found);
            }
        }
        _ => {}
    }
}

/// One row of a search: its video, its title, who it is by (the first thing
/// in its second column, the artist or the channel), and its length, the
/// last thing there, as in "Artist • Album • 4:20".
fn song(item: &Value) -> Option<Candidate> {
    if item["musicItemRendererDisplayPolicy"] == "MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT" {
        // Shown, but YouTube Music will not play it.
        return None;
    }
    let id = item["playlistItemData"]["videoId"]
        .as_str()
        .filter(|id| is_video_id(id))?;
    let columns = item["flexColumns"].as_array()?;
    let title: String = runs(columns.first()?).concat();
    if title.is_empty() {
        return None;
    }
    let duration_ms = columns
        .iter()
        .skip(1)
        .flat_map(runs)
        .filter_map(|text| clock(&text))
        .next_back();
    let by = columns
        .get(1)
        .map(runs)
        .and_then(|runs| runs.into_iter().next())
        .filter(|by| !by.trim().is_empty());
    Some(Candidate {
        id: id.to_owned(),
        title,
        duration_ms,
        detail: by,
        ..Candidate::default()
    })
}

fn runs(column: &Value) -> Vec<String> {
    column["musicResponsiveListItemFlexColumnRenderer"]["text"]["runs"]
        .as_array()
        .map(|runs| {
            runs.iter()
                .filter_map(|run| run["text"].as_str().map(str::to_owned))
                .collect()
        })
        .unwrap_or_default()
}

/// A length written as YouTube does, "4:20" or "1:02:03", in milliseconds.
fn clock(text: &str) -> Option<i64> {
    let parts: Vec<&str> = text.trim().split(':').collect();
    if !(2..=3).contains(&parts.len())
        || parts[1..].iter().any(|part| part.len() != 2)
        || parts
            .iter()
            .any(|part| part.is_empty() || !part.chars().all(|c| c.is_ascii_digit()))
    {
        return None;
    }
    let seconds = parts.iter().try_fold(0i64, |total, part| {
        Some(total * 60 + part.parse::<i64>().ok()?)
    })?;
    Some(seconds * 1000)
}

/// The best audio in a player answer, and until when its address works.
fn audio_in(answer: &Value) -> Result<StreamTarget, DirectError> {
    let playability = &answer["playabilityStatus"];
    let reason = playability["reason"].as_str().unwrap_or("no reason given");
    match playability["status"].as_str() {
        Some("OK") => {}
        // A check for robots applies to everything asked this way; other
        // sign-ins, as for videos with an age limit, to this video.
        Some("LOGIN_REQUIRED") if reason.contains("bot") => {
            return Err(DirectError::Refused(format!("YouTube said: {reason}")));
        }
        Some(status) => {
            return Err(DirectError::Unavailable(format!("{status}: {reason}")));
        }
        None => {
            return Err(DirectError::Refused(
                "its answer was not understood".to_owned(),
            ));
        }
    }
    let formats = answer["streamingData"]["adaptiveFormats"]
        .as_array()
        .map(Vec::as_slice)
        .unwrap_or_default();
    let audio: Vec<&Value> = formats
        .iter()
        .filter(|format| {
            format["mimeType"]
                .as_str()
                .is_some_and(|mime| mime.starts_with("audio/"))
                // Not the version with its loudness evened out, nor a dub.
                && format["isDrc"] != true
                && format["audioTrack"]["audioIsDefault"] != false
        })
        .collect();
    let best = audio
        .iter()
        .find(|format| format["itag"] == OPUS)
        .or_else(|| {
            audio
                .iter()
                .max_by_key(|format| format["bitrate"].as_i64().unwrap_or(0))
        })
        .ok_or_else(|| DirectError::Unavailable("it has no audio".to_owned()))?;
    let url = best["url"].as_str().ok_or_else(|| {
        // Addresses that need deciphering are for yt-dlp.
        DirectError::Refused("its addresses are not plain".to_owned())
    })?;
    let expires_at = expiry(url).or_else(|| {
        let seconds: i64 = answer["streamingData"]["expiresInSeconds"]
            .as_str()?
            .parse()
            .ok()?;
        let now = SystemTime::now().duration_since(UNIX_EPOCH).ok()?.as_secs() as i64;
        Some(now + seconds)
    });
    Ok(StreamTarget {
        url: url.to_owned(),
        expires_at,
    })
}

#[cfg(test)]
mod tests {
    use wiremock::matchers::{body_partial_json, header, method, path};
    use wiremock::{Mock, MockServer, ResponseTemplate};

    use super::*;

    /// What YouTube Music answered to a search for songs matching "Nine
    /// Inch Nails Discipline", cut down to what is read, with one song
    /// greyed out as YouTube does those it will not play.
    const SEARCH: &str = include_str!("../../tests/fixtures/youtube_music/search_songs.json");
    /// What YouTube answered the visionOS client for "Discipline", cut
    /// down, with made-up addresses.
    const PLAYER: &str = include_str!("../../tests/fixtures/youtube_music/player_visionos.json");
    /// What YouTube answered the visionOS client asked without a visitor ID.
    const BOT_CHECK: &str =
        include_str!("../../tests/fixtures/youtube_music/player_login_required.json");
    const VISITOR: &str = "CgtNb2R1bG9UZXN0ZXIo0oLLyQYyCgoCVVMSBBICGgA%3D";
    const DISCIPLINE: &str = "wHxOiAz4NF8";

    fn discipline() -> Wanted {
        Wanted {
            title: "Discipline".to_owned(),
            artist: "Nine Inch Nails".to_owned(),
            duration_ms: Some(260_000),
            album: None,
        }
    }

    fn direct(server: &MockServer) -> Direct {
        let url = Url::parse(&server.uri()).unwrap();
        Direct::with_hosts(url.clone(), url)
    }

    fn json_body(text: &str) -> ResponseTemplate {
        ResponseTemplate::new(200).set_body_raw(text.to_owned(), "application/json")
    }

    async fn mount_search(server: &MockServer) {
        Mock::given(method("POST"))
            .and(path("/youtubei/v1/search"))
            .respond_with(json_body(SEARCH))
            .mount(server)
            .await;
    }

    #[tokio::test]
    async fn a_search_asks_youtube_music_for_songs() {
        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/youtubei/v1/search"))
            .and(header("X-YouTube-Client-Name", "67"))
            .and(body_partial_json(json!({
                "context": { "client": { "clientName": "WEB_REMIX" } },
                "query": "Nine Inch Nails Discipline",
                "params": SONGS,
            })))
            .respond_with(json_body(SEARCH))
            .expect(1)
            .mount(&server)
            .await;

        let found = direct(&server).search(&discipline()).await.unwrap();

        assert_eq!(
            found,
            [
                Candidate {
                    id: DISCIPLINE.to_owned(),
                    title: "Discipline".to_owned(),
                    duration_ms: Some(260_000),
                    detail: Some("Nine Inch Nails".to_owned()),
                    ..Candidate::default()
                },
                // The greyed-out song between these is passed over.
                Candidate {
                    id: "O7gRpIKfSCM".to_owned(),
                    title: "Closer".to_owned(),
                    duration_ms: Some(374_000),
                    detail: Some("Nine Inch Nails".to_owned()),
                    ..Candidate::default()
                },
                Candidate {
                    id: "N_YYbJn5ts8".to_owned(),
                    title: "All Time Low".to_owned(),
                    duration_ms: Some(378_000),
                    detail: Some("Nine Inch Nails".to_owned()),
                    ..Candidate::default()
                },
                Candidate {
                    id: "Gz-fYWDRubk".to_owned(),
                    title: "Into The Void".to_owned(),
                    duration_ms: Some(290_000),
                    detail: Some("Nine Inch Nails".to_owned()),
                    ..Candidate::default()
                },
            ]
        );
    }

    #[tokio::test]
    async fn audio_is_asked_for_as_visionos_with_the_visitor_id_a_search_gave() {
        let server = MockServer::start().await;
        mount_search(&server).await;
        Mock::given(method("POST"))
            .and(path("/youtubei/v1/player"))
            .and(header("X-YouTube-Client-Name", "101"))
            .and(header("X-Goog-Visitor-Id", VISITOR))
            .and(body_partial_json(json!({
                "context": { "client": { "clientName": "VISIONOS", "visitorData": VISITOR } },
                "videoId": DISCIPLINE,
            })))
            .respond_with(json_body(PLAYER))
            .expect(1)
            .mount(&server)
            .await;
        let direct = direct(&server);
        direct.search(&discipline()).await.unwrap();

        let target = direct.audio(DISCIPLINE, "Discipline").await.unwrap();

        // The Opus audio, not the video, nor the other encodings.
        assert_eq!(
            target,
            StreamTarget {
                url:
                    "https://rr1---sn-test.googlevideo.com/videoplayback?expire=1794974421&id=test\
                      &itag=251&c=VISIONOS&clen=4062268"
                        .to_owned(),
                expires_at: Some(1_794_974_421),
            }
        );
        assert!(from_visionos(&target.url));
        // The search's visitor ID was used: no second search.
        let searches = server
            .received_requests()
            .await
            .unwrap()
            .iter()
            .filter(|request| request.url.path() == "/youtubei/v1/search")
            .count();
        assert_eq!(searches, 1);
    }

    #[tokio::test]
    async fn without_a_visitor_id_one_is_had_by_searching_first() {
        let server = MockServer::start().await;
        mount_search(&server).await;
        Mock::given(method("POST"))
            .and(path("/youtubei/v1/player"))
            .and(header("X-Goog-Visitor-Id", VISITOR))
            .respond_with(json_body(PLAYER))
            .mount(&server)
            .await;

        let target = direct(&server).audio(DISCIPLINE, "Discipline").await;

        assert!(target.is_ok(), "{target:?}");
    }

    #[tokio::test]
    async fn a_check_for_robots_is_a_refusal() {
        let server = MockServer::start().await;
        mount_search(&server).await;
        Mock::given(method("POST"))
            .and(path("/youtubei/v1/player"))
            .respond_with(json_body(BOT_CHECK))
            .mount(&server)
            .await;

        let error = direct(&server)
            .audio(DISCIPLINE, "Discipline")
            .await
            .unwrap_err();

        assert!(
            matches!(&error, DirectError::Refused(reason) if reason.contains("not a bot")),
            "{error:?}"
        );
    }

    #[tokio::test]
    async fn a_worn_out_visitor_id_is_replaced_once() {
        let server = MockServer::start().await;
        mount_search(&server).await;
        Mock::given(method("POST"))
            .and(path("/youtubei/v1/player"))
            .respond_with(json_body(BOT_CHECK))
            .up_to_n_times(1)
            .with_priority(1)
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/youtubei/v1/player"))
            .respond_with(json_body(PLAYER))
            .with_priority(2)
            .mount(&server)
            .await;
        let direct = direct(&server);
        direct.search(&discipline()).await.unwrap();

        let target = direct.audio(DISCIPLINE, "Discipline").await;

        assert!(target.is_ok(), "{target:?}");
    }

    #[tokio::test]
    async fn a_video_youtube_will_not_play_is_that_video_only() {
        let server = MockServer::start().await;
        mount_search(&server).await;
        Mock::given(method("POST"))
            .and(path("/youtubei/v1/player"))
            .respond_with(json_body(
                r#"{"playabilityStatus": {"status": "UNPLAYABLE", "reason": "This video is not available"}}"#,
            ))
            .mount(&server)
            .await;

        let error = direct(&server)
            .audio(DISCIPLINE, "Discipline")
            .await
            .unwrap_err();

        assert_eq!(
            error,
            DirectError::Unavailable("UNPLAYABLE: This video is not available".to_owned())
        );
    }

    #[tokio::test]
    async fn addresses_that_need_deciphering_are_a_refusal() {
        let server = MockServer::start().await;
        mount_search(&server).await;
        let ciphered = PLAYER.replace("\"url\":", "\"signatureCipher\":");
        Mock::given(method("POST"))
            .and(path("/youtubei/v1/player"))
            .respond_with(json_body(&ciphered))
            .mount(&server)
            .await;

        let error = direct(&server)
            .audio(DISCIPLINE, "Discipline")
            .await
            .unwrap_err();

        assert!(matches!(error, DirectError::Refused(_)), "{error:?}");
    }

    #[tokio::test]
    async fn being_turned_away_is_a_refusal_and_a_server_error_is_not() {
        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .respond_with(ResponseTemplate::new(429))
            .up_to_n_times(1)
            .with_priority(1)
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .respond_with(ResponseTemplate::new(503))
            .with_priority(2)
            .mount(&server)
            .await;
        let direct = direct(&server);

        let turned_away = direct.search(&discipline()).await.unwrap_err();
        let broken = direct.search(&discipline()).await.unwrap_err();

        assert_eq!(
            turned_away,
            DirectError::Refused("it answered HTTP 429".to_owned())
        );
        assert_eq!(
            broken,
            DirectError::Unreachable("it answered HTTP 503".to_owned())
        );
    }

    #[test]
    fn only_refusals_in_a_row_stop_asking_directly() {
        let direct = Direct::new();

        direct.refused("one");
        direct.refused("two");
        assert!(!direct.resting());
        // An answer in between starts the count again.
        direct.note::<()>(&Ok(()));
        direct.refused("one");
        direct.refused("two");
        assert!(!direct.resting());
        // Nor does failing to get through count.
        direct.note::<()>(&Err(DirectError::Unreachable("down".to_owned())));
        assert!(!direct.resting());

        direct.refused("three in a row");
        assert!(direct.resting());
        assert!(!direct.asks_for("wHxOiAz4NF8"));
    }

    #[test]
    fn a_refused_address_sends_only_its_video_to_yt_dlp() {
        let direct = Direct::new();

        direct.address_refused("wHxOiAz4NF8");

        assert!(!direct.asks_for("wHxOiAz4NF8"));
        assert!(direct.asks_for("O7gRpIKfSCM"));
        assert!(!direct.resting());
    }

    #[tokio::test]
    async fn a_video_youtube_will_not_give_this_way_is_asked_of_yt_dlp_for_a_while() {
        let server = MockServer::start().await;
        mount_search(&server).await;
        Mock::given(method("POST"))
            .and(path("/youtubei/v1/player"))
            .respond_with(json_body(
                r#"{"playabilityStatus": {"status": "UNPLAYABLE", "reason": "Not here"}}"#,
            ))
            .mount(&server)
            .await;
        let direct = direct(&server);

        direct.audio(DISCIPLINE, "Discipline").await.unwrap_err();

        assert!(!direct.asks_for(DISCIPLINE));
        assert!(direct.asks_for("O7gRpIKfSCM"));
        assert!(!direct.resting());
    }

    #[test]
    fn lengths_are_read_as_youtube_writes_them() {
        assert_eq!(clock("4:20"), Some(260_000));
        assert_eq!(clock("1:02:03"), Some(3_723_000));
        assert_eq!(clock("0:59"), Some(59_000));
        assert_eq!(clock(" • "), None);
        assert_eq!(clock("The Slip"), None);
        assert_eq!(clock("4:2"), None);
        assert_eq!(clock("1:2:03"), None);
        assert_eq!(clock("12:00 PM"), None);
    }

    #[test]
    fn only_visionos_addresses_are_said_to_be_from_it() {
        assert!(from_visionos(
            "https://rr1---sn-test.googlevideo.com/videoplayback?itag=251&c=VISIONOS"
        ));
        assert!(!from_visionos(
            "https://rr1---sn-test.googlevideo.com/videoplayback?itag=251&c=WEB_REMIX"
        ));
        assert!(!from_visionos("not an address"));
    }
}

#[cfg(test)]
mod finding {
    use super::*;
    use wiremock::matchers::{body_partial_json, method, path};
    use wiremock::{Mock, MockServer, ResponseTemplate};

    const SONGS_ANSWER: &str =
        include_str!("../../tests/fixtures/youtube_music/search_bookworm_songs.json");
    const VIDEOS_ANSWER: &str =
        include_str!("../../tests/fixtures/youtube_music/search_bookworm_videos.json");

    #[tokio::test]
    async fn finding_reads_songs_and_videos_as_youtube_music_describes_them() {
        let server = MockServer::start().await;
        for (filter, answer) in [(SONGS, SONGS_ANSWER), (VIDEOS, VIDEOS_ANSWER)] {
            Mock::given(method("POST"))
                .and(path("/youtubei/v1/search"))
                .and(body_partial_json(serde_json::json!({ "params": filter })))
                .respond_with(ResponseTemplate::new(200).set_body_raw(answer, "application/json"))
                .mount(&server)
                .await;
        }
        let url = Url::parse(&server.uri()).unwrap();

        let rows = Direct::with_hosts(url.clone(), url)
            .find("bookworm DEMISE")
            .await
            .unwrap();

        let demise_song = rows
            .iter()
            .find(|row| row.kind == RowKind::Song && row.title == "DEMISE")
            .unwrap();
        assert_eq!(demise_song.video_id, "qj9kRCH6VY0");
        assert_eq!(demise_song.artists, ["bookworm"]);
        assert_eq!(demise_song.album.as_deref(), Some("A New Beginning"));
        assert_eq!(demise_song.duration_ms, Some(124_000));
        assert_eq!(demise_song.plays, Some(19_000));
        assert!(demise_song.picture.is_some());
        let demise_video = rows
            .iter()
            .find(|row| row.kind == RowKind::Video && row.title == "DEMISE")
            .unwrap();
        assert_eq!(demise_video.video_id, "rc5zZYwzwaQ");
        assert_eq!(demise_video.artists, ["bookworm"]);
        assert_eq!(demise_video.album, None);
        assert_eq!(demise_video.plays, Some(130_000));
        assert!(rows.len() > 20, "{}", rows.len());
    }

    const ALBUMS_ANSWER: &str =
        include_str!("../../tests/fixtures/youtube_music/search_wind_rises_albums.json");
    const FEATURED_ANSWER: &str = include_str!(
        "../../tests/fixtures/youtube_music/search_wind_rises_featured_playlists.json"
    );
    const COMMUNITY_ANSWER: &str = include_str!(
        "../../tests/fixtures/youtube_music/search_wind_rises_community_playlists.json"
    );

    async fn answering(answers: &[(&str, &'static str)]) -> (MockServer, Direct) {
        let server = MockServer::start().await;
        for (filter, answer) in answers {
            Mock::given(method("POST"))
                .and(path("/youtubei/v1/search"))
                .and(body_partial_json(serde_json::json!({ "params": filter })))
                .respond_with(ResponseTemplate::new(200).set_body_raw(*answer, "application/json"))
                .mount(&server)
                .await;
        }
        let url = Url::parse(&server.uri()).unwrap();
        (server, Direct::with_hosts(url.clone(), url))
    }

    #[tokio::test]
    async fn albums_are_read_as_youtube_music_describes_them() {
        let (_server, direct) = answering(&[(ALBUMS, ALBUMS_ANSWER)]).await;

        let albums = direct.find_albums("The Wind Rises").await.unwrap();

        assert_eq!(
            albums[0],
            MusicList {
                kind: ListKind::Album,
                id: "MPREb_8w6768D59yo".to_owned(),
                title: "The Wind Rises Soundtrack".to_owned(),
                label: "Album".to_owned(),
                by: vec!["Joe Hisaishi".to_owned()],
                year: Some("2013".to_owned()),
                songs: None,
                views: None,
                featured: false,
                // YouTube Music plays Studio Ghibli's soundtracks only for
                // its Premium members.
                premium: true,
                picture: albums[0].picture.clone(),
            }
        );
        assert!(albums[0].picture.as_deref().unwrap().contains("w544-h544"));
        assert_eq!(
            albums[0].link(),
            "https://music.youtube.com/browse/MPREb_8w6768D59yo"
        );
        let several = albums
            .iter()
            .find(|album| album.id == "MPREb_mCmDKgmVmRv")
            .unwrap();
        assert_eq!(several.label, "Single");
        assert_eq!(several.by, ["beigecatt", "GNOD IAD", "Piano Dreamers"]);
        assert!(!several.premium);
        // A row with no year.
        let undated = albums
            .iter()
            .find(|album| album.id == "MPREb_n48OeeMJiAz")
            .unwrap();
        assert_eq!(undated.by, ["Ban AM"]);
        assert_eq!(undated.year, None);
        assert_eq!(albums.len(), 19);
    }

    #[tokio::test]
    async fn playlists_are_youtube_musics_own_then_those_people_made() {
        let (_server, direct) = answering(&[
            (FEATURED_PLAYLISTS, FEATURED_ANSWER),
            (COMMUNITY_PLAYLISTS, COMMUNITY_ANSWER),
        ])
        .await;

        let playlists = direct.find_playlists("The Wind Rises").await.unwrap();

        let own = &playlists[0];
        assert!(own.featured);
        assert_eq!(own.kind, ListKind::Playlist);
        assert_eq!(own.id, "RDCLAK5uy_nIRgGCv8-e7YuKIc9WFyuz9cGyrM1P4Rg");
        assert_eq!(own.by, ["YouTube Music"]);
        assert_eq!(own.songs, Some(151));
        assert_eq!(
            own.link(),
            "https://music.youtube.com/playlist?list=RDCLAK5uy_nIRgGCv8-e7YuKIc9WFyuz9cGyrM1P4Rg"
        );
        let made = &playlists[2];
        assert!(!made.featured);
        assert_eq!(made.id, "PLefCP1-8Equ8vVCJcbSM0KxNzIE47Zy--");
        assert_eq!(made.by, ["RTAF Channel"]);
        assert_eq!(made.views, Some(1_300));
        assert_eq!(made.label, "Playlist");
        let counted = playlists
            .iter()
            .find(|list| list.id == "PLldVQ3jFa-yuZQkog1s4DRYRL-nLtorS3")
            .unwrap();
        assert_eq!(counted.songs, Some(34));
        assert_eq!(counted.views, None);
        assert_eq!(playlists.len(), 22);
    }

    #[tokio::test]
    async fn playlists_still_come_when_one_kind_cannot_be_asked() {
        let (_server, direct) = answering(&[(COMMUNITY_PLAYLISTS, COMMUNITY_ANSWER)]).await;

        let playlists = direct.find_playlists("The Wind Rises").await.unwrap();

        assert_eq!(playlists.len(), 20);
    }

    #[tokio::test]
    async fn a_songs_artist_is_the_one_its_row_links_to() {
        let (_server, direct) = answering(&[(SONGS, SONGS_ANSWER)]).await;

        // Two artists are called bookworm; the song says which.
        let demise = direct
            .artist_of("qj9kRCH6VY0", "bookworm DEMISE", "Bookworm")
            .await
            .unwrap();
        assert_eq!(demise.as_deref(), Some("UCwq4KnUVZ3SR2NHaZ8GShDA"));
        let due_time = direct
            .artist_of("YWWOmNXE5P8", "bookworm Due Time", "bookworm.")
            .await
            .unwrap();
        assert_eq!(due_time.as_deref(), Some("UCgMptNxSLZIrsJxq1ITzpCA"));
        // A row that links to no artist.
        let unlinked = direct
            .artist_of("_SDRceAJ0a8", "Bubonic Sunshine", "Bubonic Sunshine")
            .await
            .unwrap();
        assert_eq!(unlinked, None);
        let missing = direct
            .artist_of("aaaaaaaaaaa", "bookworm DEMISE", "Bookworm")
            .await
            .unwrap();
        assert_eq!(missing, None);
    }

    const BOOKWORM_ARTIST: &str =
        include_str!("../../tests/fixtures/youtube_music/browse_bookworm_artist.json");
    const GNOD_IAD_ARTIST: &str =
        include_str!("../../tests/fixtures/youtube_music/browse_gnod_iad_artist.json");
    const GNOD_IAD_SINGLES: &str =
        include_str!("../../tests/fixtures/youtube_music/browse_gnod_iad_singles.json");

    async fn browsing(pages: &[(serde_json::Value, &'static str)]) -> (MockServer, Direct) {
        let server = MockServer::start().await;
        for (asked, answer) in pages {
            Mock::given(method("POST"))
                .and(path("/youtubei/v1/browse"))
                .and(body_partial_json(asked))
                .respond_with(ResponseTemplate::new(200).set_body_raw(*answer, "application/json"))
                .expect(1)
                .mount(&server)
                .await;
        }
        let url = Url::parse(&server.uri()).unwrap();
        (server, Direct::with_hosts(url.clone(), url))
    }

    #[tokio::test]
    async fn an_artists_albums_then_singles_are_read_from_their_page() {
        let (_server, direct) = browsing(&[(
            serde_json::json!({ "browseId": "UCwq4KnUVZ3SR2NHaZ8GShDA" }),
            BOOKWORM_ARTIST,
        )])
        .await;

        let page = direct
            .artist_page("UCwq4KnUVZ3SR2NHaZ8GShDA")
            .await
            .unwrap();
        let releases = &page.releases;

        assert_eq!(page.name, "bookworm");
        assert!(page.picture.as_deref().unwrap().contains("w1440"));

        let album = &releases[0];
        assert_eq!(album.list.id, "MPREb_ZLw7oUkRWXD");
        assert_eq!(album.list.title, "A New Beginning");
        assert_eq!(album.list.label, "Album");
        assert_eq!(album.list.year.as_deref(), Some("2026"));
        assert_eq!(album.list.by, ["bookworm"]);
        assert!(!album.list.premium);
        assert!(album.list.picture.as_deref().unwrap().contains("w544-h544"));
        assert_eq!(
            album.playlist.as_deref(),
            Some("OLAK5uy_nduU49_B1xdFffl9Odyq2UB414HRAoatE")
        );
        let single = &releases[1];
        assert_eq!(single.list.title, "Detachment");
        assert_eq!(single.list.label, "Single");
        assert_eq!(single.list.year.as_deref(), Some("2026"));
        // Nine singles; not the playlists the artist made.
        assert_eq!(releases.len(), 10);
        assert!(
            releases
                .iter()
                .all(|release| release.list.id.starts_with("MPREb_"))
        );
    }

    #[tokio::test]
    async fn a_shelf_that_leads_to_all_of_them_is_read_from_there() {
        let (_server, direct) = browsing(&[
            (
                serde_json::json!({ "browseId": "UCGP94_hd1s1TMPhiSjPzpjg" }),
                GNOD_IAD_ARTIST,
            ),
            (
                serde_json::json!({
                    "browseId": "MPADUCGP94_hd1s1TMPhiSjPzpjg",
                    "params": "ggMIegYIAhoCAQI%3D",
                }),
                GNOD_IAD_SINGLES,
            ),
        ])
        .await;

        let releases = direct
            .artist_page("UCGP94_hd1s1TMPhiSjPzpjg")
            .await
            .unwrap()
            .releases;

        let titles: Vec<(&str, &str)> = releases
            .iter()
            .map(|release| (release.list.title.as_str(), release.list.label.as_str()))
            .collect();
        assert_eq!(
            titles,
            [
                (
                    "Tea for One: Cozy Solo Piano (Rain & Forest Stream)",
                    "Album"
                ),
                ("Wildflower Path (Rain & Forest Stream)", "Album"),
                ("September 25", "Album"),
                ("Cat After Hours", "Single"),
                ("Fading Summer (Rain & Forest Stream)", "Single"),
                // Not on the shelf itself, only on the page of all of them.
                ("Little Cat, Little Dream", "Single"),
                ("Belong Together", "Single"),
            ]
        );
        assert_eq!(releases[5].list.year.as_deref(), Some("2025"));
    }

    #[tokio::test]
    async fn only_an_artists_page_is_asked_for() {
        let (_server, direct) = browsing(&[]).await;

        let error = direct.artist_page("MPREb_ZLw7oUkRWXD").await.unwrap_err();

        assert!(matches!(error, DirectError::Unavailable(_)), "{error}");
    }
}
