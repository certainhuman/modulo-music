//! ListenBrainz (<https://listenbrainz.org>), for artists like a given one,
//! and for radio: songs by an artist and by artists like them.
//!
//! Only artists' and recordings' MusicBrainz IDs are sent; nothing about
//! who listens to them. The similar-artists data comes from ListenBrainz
//! Labs, which is not an officially documented API, so the server copes
//! without it: with it gone, recommendations leave out what they would have
//! drawn from it. Radio uses ListenBrainz's own API ([`ListenBrainzApi`]),
//! which does without a token for what is asked of it here.

use std::collections::HashMap;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use reqwest::Url;
use reqwest::header::USER_AGENT;
use serde::Deserialize;
use uuid::Uuid;

use crate::contact::UserAgent;
use crate::locks::lock;

/// ListenBrainz Labs, where similar artists are served.
pub const DEFAULT_URL: &str = "https://labs.api.listenbrainz.org";
/// Which of ListenBrainz's similarity data sets to use: the one its own
/// site uses for "similar artists".
const ALGORITHM: &str =
    "session_based_days_7500_session_300_contribution_5_threshold_10_limit_100_filter_True_skip_30";
const REQUEST_TIMEOUT: Duration = Duration::from_secs(30);

/// An artist like another, by how often people listen to both.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct SimilarArtist {
    #[serde(rename = "artist_mbid")]
    pub musicbrainz_id: Uuid,
    pub name: String,
    pub score: i64,
}

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("ListenBrainz could not be reached: {0}")]
    Transport(#[source] reqwest::Error),
    #[error("ListenBrainz answered with HTTP {0}")]
    Status(u16),
    #[error("ListenBrainz answered in a way the server did not understand: {0}")]
    Decode(#[source] reqwest::Error),
    /// ListenBrainz asked for fewer requests lately, and the time it gave
    /// has not yet passed.
    #[error("ListenBrainz asked to be asked less often, and is being left alone a while")]
    Busy,
}

pub struct ListenBrainz {
    http: reqwest::Client,
    /// Sent with each request, so a new contact is sent at once.
    user_agent: UserAgent,
    base: Url,
}

impl ListenBrainz {
    pub fn new(base: &str, user_agent: impl Into<UserAgent>) -> Result<Self, String> {
        let base = Url::parse(&format!("{}/", base.trim_end_matches('/')))
            .map_err(|_| format!("{base} is not an address"))?;
        let http = reqwest::Client::builder()
            .timeout(REQUEST_TIMEOUT)
            .build()
            .map_err(|error| error.to_string())?;
        Ok(Self {
            http,
            user_agent: user_agent.into(),
            base,
        })
    }

    /// Artists like `artist`, most alike first. Empty when ListenBrainz
    /// knows of none.
    pub async fn similar_artists(&self, artist: Uuid) -> Result<Vec<SimilarArtist>, Error> {
        let url = self
            .base
            .join("similar-artists/json")
            .expect("a fixed path joins");
        let response = self
            .http
            .get(url)
            .header(USER_AGENT, self.user_agent.header())
            .query(&[
                ("artist_mbids", artist.to_string()),
                ("algorithm", ALGORITHM.to_owned()),
            ])
            .send()
            .await
            .map_err(Error::Transport)?;
        if !response.status().is_success() {
            return Err(Error::Status(response.status().as_u16()));
        }
        let mut similar: Vec<SimilarArtist> = response.json().await.map_err(Error::Decode)?;
        similar.retain(|other| other.musicbrainz_id != artist);
        similar.sort_by_key(|other| std::cmp::Reverse(other.score));
        Ok(similar)
    }
}

/// ListenBrainz's own API, where radio is served.
pub const DEFAULT_API_URL: &str = "https://api.listenbrainz.org";
/// Radio is asked for while someone waits for it to start playing.
const API_TIMEOUT: Duration = Duration::from_secs(10);
/// How long to leave ListenBrainz alone after it asks for that without
/// saying how long.
const BUSY_FOR: Duration = Duration::from_secs(60);
/// How many recordings are described in one request.
const DESCRIBED_AT_ONCE: usize = 25;

/// How far a radio strays from its artist, as ListenBrainz has it: from
/// the artist and those most like them, to artists further afield.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Mode {
    Medium,
    Hard,
}

impl Mode {
    fn as_str(self) -> &'static str {
        match self {
            Self::Medium => "medium",
            Self::Hard => "hard",
        }
    }
}

/// A recording for a radio, by the artist asked about or by one like them.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct RadioRecording {
    pub recording_mbid: Uuid,
    /// Whose recording it is: the artist asked about, or one like them.
    pub similar_artist_mbid: Uuid,
    pub similar_artist_name: String,
    /// How often it has been listened to on ListenBrainz.
    #[serde(default)]
    pub total_listen_count: i64,
}

/// What a recording is, as ListenBrainz describes it.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct RecordingMetadata {
    #[serde(default)]
    pub recording: MetadataRecording,
    #[serde(default)]
    pub artist: MetadataCredit,
    #[serde(default)]
    pub release: Option<MetadataRelease>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
pub struct MetadataRecording {
    #[serde(default)]
    pub name: String,
    /// In milliseconds, when known.
    #[serde(default)]
    pub length: Option<u64>,
    /// Its ISRCs, `None` or empty when it has none.
    #[serde(default)]
    pub isrcs: Option<Vec<String>>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
pub struct MetadataCredit {
    /// The credit as printed, as "Blur & Khyam Allami".
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub artists: Vec<MetadataArtist>,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct MetadataArtist {
    pub artist_mbid: Uuid,
    pub name: String,
    #[serde(default)]
    pub join_phrase: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct MetadataRelease {
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub mbid: Option<Uuid>,
    #[serde(default)]
    pub release_group_mbid: Option<Uuid>,
    #[serde(default)]
    pub year: Option<i32>,
}

/// ListenBrainz's own API, for radio.
pub struct ListenBrainzApi {
    http: reqwest::Client,
    /// Sent with each request, so a new contact is sent at once.
    user_agent: UserAgent,
    base: Url,
    /// Until when ListenBrainz asked not to be asked.
    busy_until: Mutex<Option<Instant>>,
}

impl ListenBrainzApi {
    pub fn new(base: &str, user_agent: impl Into<UserAgent>) -> Result<Self, String> {
        let base = Url::parse(&format!("{}/", base.trim_end_matches('/')))
            .map_err(|_| format!("{base} is not an address"))?;
        let http = reqwest::Client::builder()
            .timeout(API_TIMEOUT)
            .build()
            .map_err(|error| error.to_string())?;
        Ok(Self {
            http,
            user_agent: user_agent.into(),
            base,
            busy_until: Mutex::new(None),
        })
    }

    /// Recordings by `artist` and by artists like them, `per_artist` each
    /// from at most `similar` others, among those listened to at least
    /// somewhat (`popularity` percent and up, of each artist's own).
    pub async fn artist_radio(
        &self,
        artist: Uuid,
        mode: Mode,
        similar: u32,
        per_artist: u32,
        popularity: u32,
    ) -> Result<Vec<RadioRecording>, Error> {
        let url = self
            .base
            .join(&format!("1/lb-radio/artist/{artist}"))
            .expect("a path of an ID joins");
        let by_artist: HashMap<Uuid, Vec<RadioRecording>> = self
            .get(
                url,
                &[
                    ("mode", mode.as_str().to_owned()),
                    ("max_similar_artists", similar.to_string()),
                    ("max_recordings_per_artist", per_artist.to_string()),
                    ("pop_begin", popularity.min(100).to_string()),
                    ("pop_end", "100".to_owned()),
                ],
            )
            .await?;
        Ok(by_artist.into_values().flatten().collect())
    }

    /// What each of `recordings` is. Those ListenBrainz does not know are
    /// left out.
    pub async fn recording_metadata(
        &self,
        recordings: &[Uuid],
    ) -> Result<HashMap<Uuid, RecordingMetadata>, Error> {
        let mut described = HashMap::new();
        for chunk in recordings.chunks(DESCRIBED_AT_ONCE) {
            let ids: Vec<String> = chunk.iter().map(Uuid::to_string).collect();
            let url = self
                .base
                .join("1/metadata/recording/")
                .expect("a fixed path joins");
            let answer: HashMap<Uuid, RecordingMetadata> = self
                .get(
                    url,
                    &[
                        ("recording_mbids", ids.join(",")),
                        ("inc", "artist release".to_owned()),
                    ],
                )
                .await?;
            described.extend(answer);
        }
        Ok(described)
    }

    async fn get<T: serde::de::DeserializeOwned>(
        &self,
        url: Url,
        query: &[(&str, String)],
    ) -> Result<T, Error> {
        {
            let mut busy = lock(&self.busy_until);
            match *busy {
                Some(until) if Instant::now() < until => return Err(Error::Busy),
                Some(_) => *busy = None,
                None => {}
            }
        }
        let response = self
            .http
            .get(url)
            .header(USER_AGENT, self.user_agent.header())
            .query(query)
            .send()
            .await
            .map_err(Error::Transport)?;
        let status = response.status();
        if status == reqwest::StatusCode::TOO_MANY_REQUESTS {
            let wait = response
                .headers()
                .get("X-RateLimit-Reset-In")
                .and_then(|value| value.to_str().ok())
                .and_then(|value| value.trim().parse::<u64>().ok())
                .map(Duration::from_secs)
                .unwrap_or(BUSY_FOR);
            *lock(&self.busy_until) = Some(Instant::now() + wait);
            return Err(Error::Status(status.as_u16()));
        }
        if !status.is_success() {
            return Err(Error::Status(status.as_u16()));
        }
        response.json().await.map_err(Error::Decode)
    }
}
