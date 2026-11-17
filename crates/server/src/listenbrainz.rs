//! ListenBrainz (<https://listenbrainz.org>), for artists like a given one.
//!
//! Only artists' MusicBrainz IDs are sent; nothing about who listens to
//! them. The similar-artists data comes from ListenBrainz Labs, which is not
//! an officially documented API, so the server copes without it: with it
//! gone, recommendations leave out what they would have drawn from it.

use std::time::Duration;

use reqwest::Url;
use serde::Deserialize;
use uuid::Uuid;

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
}

pub struct ListenBrainz {
    http: reqwest::Client,
    base: Url,
}

impl ListenBrainz {
    pub fn new(base: &str, user_agent: &str) -> Result<Self, String> {
        let base = Url::parse(&format!("{}/", base.trim_end_matches('/')))
            .map_err(|_| format!("{base} is not an address"))?;
        let http = reqwest::Client::builder()
            .user_agent(user_agent)
            .timeout(REQUEST_TIMEOUT)
            .build()
            .map_err(|error| error.to_string())?;
        Ok(Self { http, base })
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
