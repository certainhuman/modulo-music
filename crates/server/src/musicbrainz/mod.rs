//! Client for the MusicBrainz web service (<https://musicbrainz.org/doc/MusicBrainz_API>).

pub mod model;

use std::time::Duration;

use reqwest::{StatusCode, Url};
use serde::de::DeserializeOwned;
use tokio::sync::Mutex;
use tokio::time::Instant;
use uuid::Uuid;

use model::{
    Artist, ArtistSearch, Recording, RecordingSearch, Release, ReleaseBrowse, ReleaseGroup,
    ReleaseGroupSearch, ReleaseSummary,
};

/// The most editions MusicBrainz returns for one browse request.
const BROWSE_LIMIT: u32 = 100;
/// How many times a request is retried after MusicBrainz reports it is busy.
const BUSY_RETRIES: u32 = 2;
const REQUEST_TIMEOUT: Duration = Duration::from_secs(20);

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("MusicBrainz has no such entity")]
    NotFound,
    #[error("MusicBrainz is busy or rate-limiting requests")]
    Busy,
    #[error("MusicBrainz answered with HTTP {0}")]
    Status(u16),
    #[error("could not reach MusicBrainz: {0}")]
    Transport(#[source] reqwest::Error),
    #[error("could not read the MusicBrainz response: {0}")]
    Decode(#[source] reqwest::Error),
}

#[derive(Debug, thiserror::Error)]
pub enum SetupError {
    #[error("the MusicBrainz URL is not valid ({url:?}): {reason}")]
    Url { url: String, reason: String },
    #[error("could not set up the HTTP client: {0}")]
    Client(#[from] reqwest::Error),
}

/// How requests are spaced out.
#[derive(Debug, Clone, Copy)]
pub struct Pacing {
    /// Minimum time between the starts of two requests.
    pub min_interval: Duration,
    /// Wait before retrying after a "busy" answer; doubles on each retry.
    pub busy_backoff: Duration,
}

impl Default for Pacing {
    /// MusicBrainz allows an average of one request per second per client.
    fn default() -> Self {
        Self {
            min_interval: Duration::from_secs(1),
            busy_backoff: Duration::from_secs(2),
        }
    }
}

pub struct MusicBrainz {
    http: reqwest::Client,
    /// The web service root, e.g. `https://musicbrainz.org/ws/2/`.
    root: Url,
    pacing: Pacing,
    /// Earliest time the next request may start. Holding the lock while
    /// waiting makes concurrent callers queue up in order.
    next_slot: Mutex<Instant>,
}

impl MusicBrainz {
    /// `base_url` is the site root, such as `https://musicbrainz.org` or a
    /// mirror of it.
    pub fn new(base_url: &str, user_agent: &str, pacing: Pacing) -> Result<Self, SetupError> {
        let invalid = |reason: String| SetupError::Url {
            url: base_url.to_owned(),
            reason,
        };
        let root = Url::parse(&format!("{}/ws/2/", base_url.trim_end_matches('/')))
            .map_err(|error| invalid(error.to_string()))?;
        if !matches!(root.scheme(), "http" | "https") {
            return Err(invalid("it must start with http:// or https://".to_owned()));
        }

        let http = reqwest::Client::builder()
            .user_agent(user_agent)
            .timeout(REQUEST_TIMEOUT)
            .build()?;
        Ok(Self {
            http,
            root,
            pacing,
            next_slot: Mutex::new(Instant::now()),
        })
    }

    pub async fn search_artists(&self, text: &str, limit: u32) -> Result<Vec<Artist>, Error> {
        let found: ArtistSearch = self.search("artist", text, limit).await?;
        Ok(found.artists)
    }

    /// Searches release groups, which is what listeners mean by "albums".
    pub async fn search_albums(&self, text: &str, limit: u32) -> Result<Vec<ReleaseGroup>, Error> {
        let found: ReleaseGroupSearch = self.search("release-group", text, limit).await?;
        Ok(found.release_groups)
    }

    pub async fn search_tracks(&self, text: &str, limit: u32) -> Result<Vec<Recording>, Error> {
        let found: RecordingSearch = self.search("recording", text, limit).await?;
        Ok(found.recordings)
    }

    /// Lists the editions of a release group, without their track lists.
    /// Very large release groups are cut off at 100 editions.
    pub async fn releases_of_release_group(
        &self,
        release_group_id: Uuid,
    ) -> Result<Vec<ReleaseSummary>, Error> {
        let browse: ReleaseBrowse = self
            .get(
                "release",
                &[
                    ("release-group", release_group_id.to_string()),
                    ("inc", "media".to_owned()),
                    ("limit", BROWSE_LIMIT.to_string()),
                ],
            )
            .await?;
        Ok(browse.releases)
    }

    /// Fetches one edition with its track list, credits and release group.
    pub async fn release(&self, release_id: Uuid) -> Result<Release, Error> {
        self.get(
            &format!("release/{release_id}"),
            // Space-separated: the query encoder turns spaces into the `+` that
            // MusicBrainz documents, whereas a literal `+` would be escaped.
            &[("inc", "recordings artist-credits release-groups".to_owned())],
        )
        .await
    }

    pub async fn recording(&self, recording_id: Uuid) -> Result<Recording, Error> {
        self.get(
            &format!("recording/{recording_id}"),
            &[("inc", "artist-credits".to_owned())],
        )
        .await
    }

    async fn search<T: DeserializeOwned>(
        &self,
        entity: &str,
        text: &str,
        limit: u32,
    ) -> Result<T, Error> {
        self.get(
            entity,
            &[
                ("query", plain_text_query(text)),
                ("limit", limit.to_string()),
            ],
        )
        .await
    }

    async fn get<T: DeserializeOwned>(
        &self,
        path: &str,
        params: &[(&str, String)],
    ) -> Result<T, Error> {
        let url = self
            .root
            .join(path)
            .expect("paths are built from fixed text and UUIDs");

        let mut retries_left = BUSY_RETRIES;
        let mut backoff = self.pacing.busy_backoff;
        loop {
            self.wait_for_slot().await;
            let response = self
                .http
                .get(url.clone())
                .query(params)
                .query(&[("fmt", "json")])
                .send()
                .await
                .map_err(Error::Transport)?;

            let status = response.status();
            if status.is_success() {
                return response.json().await.map_err(Error::Decode);
            }
            let busy = matches!(
                status,
                StatusCode::SERVICE_UNAVAILABLE | StatusCode::TOO_MANY_REQUESTS
            );
            match status {
                StatusCode::NOT_FOUND => return Err(Error::NotFound),
                _ if busy && retries_left > 0 => {
                    tracing::debug!(%status, ?backoff, "MusicBrainz is busy, retrying");
                    retries_left -= 1;
                    tokio::time::sleep(backoff).await;
                    backoff *= 2;
                }
                _ if busy => return Err(Error::Busy),
                _ => return Err(Error::Status(status.as_u16())),
            }
        }
    }

    async fn wait_for_slot(&self) {
        let mut next_slot = self.next_slot.lock().await;
        tokio::time::sleep_until(*next_slot).await;
        *next_slot = Instant::now() + self.pacing.min_interval;
    }
}

/// Turns what a person typed into a MusicBrainz search query.
///
/// MusicBrainz parses queries as Lucene syntax, where characters such as `/`,
/// `:` and `"` and the words AND, OR and NOT are operators. Escaping the
/// characters and lower-casing the text makes "AC/DC" or "Either/Or" search
/// for those words instead of failing to parse.
fn plain_text_query(text: &str) -> String {
    let mut query = String::with_capacity(text.len());
    for character in text.trim().chars() {
        if matches!(
            character,
            '+' | '-'
                | '&'
                | '|'
                | '!'
                | '('
                | ')'
                | '{'
                | '}'
                | '['
                | ']'
                | '^'
                | '"'
                | '~'
                | '*'
                | '?'
                | ':'
                | '\\'
                | '/'
        ) {
            query.push('\\');
        }
        query.extend(character.to_lowercase());
    }
    query
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn plain_text_queries_escape_lucene_syntax() {
        assert_eq!(plain_text_query("ok computer"), "ok computer");
        assert_eq!(plain_text_query("AC/DC"), r"ac\/dc");
        assert_eq!(plain_text_query("  Either/Or  "), r"either\/or");
        assert_eq!(
            plain_text_query(r#"Love AND "Rockets""#),
            r#"love and \"rockets\""#
        );
        assert_eq!(plain_text_query("title:(x)"), r"title\:\(x\)");
    }

    #[test]
    fn rejects_urls_that_are_not_http() {
        let result = MusicBrainz::new("ftp://example.org", "test", Pacing::default());
        assert!(matches!(result, Err(SetupError::Url { .. })));
        let result = MusicBrainz::new("not a url", "test", Pacing::default());
        assert!(matches!(result, Err(SetupError::Url { .. })));
    }

    #[tokio::test(start_paused = true)]
    async fn requests_are_spaced_by_the_minimum_interval() {
        let pacing = Pacing {
            min_interval: Duration::from_secs(1),
            busy_backoff: Duration::from_secs(2),
        };
        let client = MusicBrainz::new("http://localhost", "test", pacing).unwrap();

        let start = Instant::now();
        client.wait_for_slot().await;
        assert_eq!(start.elapsed(), Duration::ZERO);
        client.wait_for_slot().await;
        assert_eq!(start.elapsed(), Duration::from_secs(1));
        client.wait_for_slot().await;
        assert_eq!(start.elapsed(), Duration::from_secs(2));

        // Time already spent elsewhere counts towards the interval.
        tokio::time::sleep(Duration::from_secs(5)).await;
        client.wait_for_slot().await;
        assert_eq!(start.elapsed(), Duration::from_secs(7));
    }
}
