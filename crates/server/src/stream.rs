//! Streaming tracks the server has no audio for, straight from a source,
//! so that anything in the catalog, or found in a search, plays at once.
//!
//! A source that can stream (YouTube Music, through yt-dlp) is asked for its
//! best match for the track and where that match's audio can be read from.
//! The server then passes the audio through to the app, `Range` requests
//! and all, because the address only works for the machine that asked for
//! it. Finding the match and its address takes a few seconds, so what was
//! found is kept until shortly before the address expires, and the songs a
//! search turns up first can be looked up before anyone taps them.
//!
//! A track that streams is also fetched in the background, the same video,
//! so the next time it plays from the server's own copy.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use axum::body::Bytes;
use reqwest::header::{ACCEPT_RANGES, CONTENT_LENGTH, CONTENT_RANGE, CONTENT_TYPE, RANGE};
use tokio::sync::{OnceCell, Semaphore};
use uuid::Uuid;

use crate::fetch::upgrade::Offer;
use crate::fetch::{Candidate, Fetcher, Lane, StreamTarget, Wanted, choose};

/// Lookups run at once: each is a yt-dlp process or two.
const LOOKUPS_AT_ONCE: usize = 3;
/// An address is used until this long before it says it expires.
const EXPIRY_MARGIN: Duration = Duration::from_secs(5 * 60);
/// How long an address that does not say when it expires is used.
const UNDATED_LIFETIME: Duration = Duration::from_secs(60 * 60);
/// Waiting for the source to start sending.
const CONNECT_TIMEOUT: Duration = Duration::from_secs(20);
/// How long a source may send nothing while more of its answer is waited
/// for, its headers included, before it is taken to have stalled: a stalled
/// stream would otherwise hold up the player, and the download that a copy
/// of the track is kept from, for good.
pub const READ_IDLE: Duration = Duration::from_secs(30);
/// How long a lookup that failed is remembered: a player opening a track
/// early and again when it is reached, and an app asking why it failed, all
/// get the same answer at once instead of a lookup each.
const REMEMBER_FAILURES_FOR: Duration = Duration::from_secs(2 * 60);
/// How long a track kept from a stream is not asked to be kept again.
const KEEP_ASKED_FOR: Duration = Duration::from_secs(60 * 60);
/// The most tracks pinned to their own pages at once.
const MOST_PINNED: usize = 1000;

/// What is looked up: a catalog track, or a MusicBrainz recording that may
/// not be in the catalog yet. A track with a recording ID is looked up by
/// that, so a song looked up from a search is found again once added.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum StreamKey {
    Track(Uuid),
    Recording(Uuid),
}

impl StreamKey {
    pub fn of_track(track: &crate::catalog::Track) -> Self {
        track
            .musicbrainz_id
            .map_or(Self::Track(track.id), Self::Recording)
    }
}

/// A match found for a track, and where its audio streams from.
#[derive(Debug, Clone)]
pub struct Found {
    pub source: String,
    pub candidate: Candidate,
    pub target: StreamTarget,
    /// Unix seconds after which it is looked up again.
    usable_until: i64,
}

type Lookup = Arc<OnceCell<Result<Found, String>>>;

fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |since| since.as_secs() as i64)
}

/// Finds where tracks stream from, and remembers it.
pub struct StreamResolver {
    fetcher: Option<Arc<Fetcher>>,
    http: reqwest::Client,
    found: Mutex<HashMap<StreamKey, Found>>,
    /// Why lookups failed lately, and when.
    failed: Mutex<HashMap<StreamKey, (String, Instant)>>,
    /// Lookups under way, so a second request for the same track waits for
    /// the first rather than starting another.
    looking: Mutex<HashMap<StreamKey, Lookup>>,
    permits: Semaphore,
    /// See [`READ_IDLE`].
    read_idle: Duration,
    /// Tracks a copy has been asked for since the server started.
    kept: Mutex<HashMap<Uuid, Instant>>,
    /// The very match of tracks added from a link: their own pages, which
    /// are streamed from rather than searched for.
    pinned: Mutex<HashMap<StreamKey, Candidate>>,
}

impl StreamResolver {
    pub fn new(fetcher: Option<Arc<Fetcher>>) -> Self {
        Self {
            fetcher,
            http: reqwest::Client::builder()
                .connect_timeout(CONNECT_TIMEOUT)
                .build()
                .expect("a plain client can be built"),
            found: Mutex::new(HashMap::new()),
            failed: Mutex::new(HashMap::new()),
            looking: Mutex::new(HashMap::new()),
            permits: Semaphore::new(LOOKUPS_AT_ONCE),
            read_idle: READ_IDLE,
            kept: Mutex::new(HashMap::new()),
            pinned: Mutex::new(HashMap::new()),
        }
    }

    /// Takes a source to have stalled after `idle` without a byte, rather
    /// than [`READ_IDLE`].
    pub fn with_read_idle(mut self, idle: Duration) -> Self {
        self.read_idle = idle;
        self
    }

    /// Has `key` stream from `candidate`, its own page, rather than from
    /// what a search finds.
    pub fn pin(&self, key: StreamKey, candidate: Candidate) {
        let mut pinned = self
            .pinned
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        // Pinned again each time such a track streams, so letting them all
        // go now and then costs nothing but bounds them.
        if pinned.len() >= MOST_PINNED {
            pinned.clear();
        }
        pinned.insert(key, candidate);
    }

    pub fn fetcher(&self) -> Option<&Arc<Fetcher>> {
        self.fetcher.as_ref()
    }

    /// Whether anything enabled can stream.
    pub fn can_stream(&self) -> bool {
        self.fetcher.as_ref().is_some_and(|fetcher| {
            fetcher
                .sources_in(Lane::Fill)
                .iter()
                .any(|source| source.can_stream())
        })
    }

    /// Where `wanted` streams from: remembered, or looked up now. A lookup
    /// that failed lately fails again at once, for the same reason.
    pub async fn resolve(&self, key: StreamKey, wanted: &Wanted) -> Result<Found, String> {
        if let Some(found) = self.remembered(key) {
            return Ok(found);
        }
        if let Some(reason) = self.failed_lately(key) {
            return Err(reason);
        }
        let lookup = {
            let mut looking = self
                .looking
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            Arc::clone(looking.entry(key).or_default())
        };
        let result = lookup
            .get_or_init(|| async {
                let _permit = self
                    .permits
                    .acquire()
                    .await
                    .map_err(|error| error.to_string())?;
                self.look_up(key, wanted).await
            })
            .await
            .clone();
        self.looking
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&key);
        match &result {
            Ok(found) => {
                let mut kept = self
                    .found
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                // What can no longer be used goes as more is found.
                let now = now();
                kept.retain(|_, found| found.usable_until > now);
                kept.insert(key, found.clone());
            }
            Err(reason) => {
                let mut failed = self
                    .failed
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                failed.retain(|_, (_, at)| at.elapsed() < REMEMBER_FAILURES_FOR);
                failed.insert(key, (reason.clone(), Instant::now()));
            }
        }
        result
    }

    /// What `key` streams from, if that is known now. Nothing is looked up.
    pub fn found_now(&self, key: StreamKey) -> Option<Found> {
        self.remembered(key)
    }

    /// Whether a copy of the track has been asked for in the last hour: it
    /// will have audio of its own, and levels with it.
    pub fn is_kept(&self, track_id: Uuid) -> bool {
        self.kept
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&track_id)
            .is_some_and(|at| at.elapsed() < KEEP_ASKED_FOR)
    }

    /// Whether looking `key` up failed lately.
    pub fn lookup_failed(&self, key: StreamKey) -> bool {
        self.failed_lately(key).is_some()
    }

    fn failed_lately(&self, key: StreamKey) -> Option<String> {
        let failed = self
            .failed
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        failed
            .get(&key)
            .filter(|(_, at)| at.elapsed() < REMEMBER_FAILURES_FOR)
            .map(|(reason, _)| reason.clone())
    }

    /// Looks `wanted` up ahead of time, so it starts at once when played.
    /// Failures are only logged: they will be met again if it is played.
    pub fn warm(self: &Arc<Self>, key: StreamKey, wanted: Wanted) {
        if !self.can_stream() || self.remembered(key).is_some() {
            return;
        }
        let resolver = Arc::clone(self);
        tokio::spawn(async move {
            match resolver.resolve(key, &wanted).await {
                Ok(_) => tracing::debug!(title = %wanted.title, "a song is ready to stream"),
                Err(reason) => {
                    tracing::debug!(title = %wanted.title, %reason, "could not get a song ready to stream");
                }
            }
        });
    }

    /// Forgets what was found, as when its address stopped working.
    pub fn forget(&self, key: StreamKey) {
        self.found
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&key);
    }

    /// Forgets what was found because the source refused its address, and
    /// tells the source, which may stop finding things that way.
    pub fn refused(&self, key: StreamKey, found: &Found) {
        self.forget(key);
        let source = self.fetcher.as_ref().and_then(|fetcher| {
            fetcher
                .sources_in(Lane::Fill)
                .into_iter()
                .find(|source| source.key() == found.source)
        });
        if let Some(source) = source {
            source.refused(&found.candidate, &found.target);
        }
    }

    fn remembered(&self, key: StreamKey) -> Option<Found> {
        let found = self
            .found
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        found
            .get(&key)
            .filter(|found| found.usable_until > now())
            .cloned()
    }

    async fn look_up(&self, key: StreamKey, wanted: &Wanted) -> Result<Found, String> {
        let pinned = self
            .pinned
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&key)
            .cloned();
        let sources: Vec<_> = self
            .fetcher
            .as_ref()
            .map(|fetcher| fetcher.sources_in(Lane::Fill))
            .unwrap_or_default()
            .into_iter()
            .filter(|source| source.can_stream())
            .collect();
        let mut reason = "Nothing on the server can stream.".to_owned();
        if let Some(candidate) = pinned {
            // Its own page, through yt-dlp.
            let Some(source) = sources
                .iter()
                .find(|source| source.key() == crate::fetch::ytdlp::PROVIDER)
            else {
                return Err("Streaming from a link needs yt-dlp as a source.".to_owned());
            };
            let target = source
                .stream(&candidate)
                .await
                .map_err(|error| format!("{}: {error}", source.name()))?;
            let usable_until = target
                .expires_at
                .map_or(now() + UNDATED_LIFETIME.as_secs() as i64, |expires| {
                    expires - EXPIRY_MARGIN.as_secs() as i64
                });
            return Ok(Found {
                source: source.key().to_owned(),
                candidate,
                target,
                usable_until,
            });
        }
        for source in sources {
            let candidates = match source.find(wanted).await {
                Ok(candidates) => candidates,
                Err(error) => {
                    reason = format!("{}: {error}", source.name());
                    continue;
                }
            };
            let Some(candidate) = choose(wanted, &candidates) else {
                reason = format!("Nothing on {} matches this track.", source.name());
                continue;
            };
            match source.stream(candidate).await {
                Ok(target) => {
                    let usable_until = target
                        .expires_at
                        .map_or(now() + UNDATED_LIFETIME.as_secs() as i64, |expires| {
                            expires - EXPIRY_MARGIN.as_secs() as i64
                        });
                    return Ok(Found {
                        source: source.key().to_owned(),
                        candidate: candidate.clone(),
                        target,
                        usable_until,
                    });
                }
                Err(error) => reason = format!("{}: {error}", source.name()),
            }
        }
        Err(reason)
    }

    /// Asks the source for the audio, passing `range` on.
    pub async fn open(
        &self,
        found: &Found,
        range: Option<&reqwest::header::HeaderValue>,
    ) -> Result<reqwest::Response, String> {
        let mut request = self.http.get(&found.target.url);
        if let Some(range) = range {
            request = request.header(RANGE, range);
        }
        match tokio::time::timeout(CONNECT_TIMEOUT + self.read_idle, request.send()).await {
            Ok(Ok(answer)) => Ok(answer),
            Ok(Err(_)) => Err("The source of the stream could not be reached.".to_owned()),
            Err(_) => Err("The source of the stream did not answer.".to_owned()),
        }
    }

    /// The next part of an answer from [`Self::open`], `None` at its end,
    /// or why there is none: the connection broke, or the source stalled.
    pub async fn next_chunk(
        &self,
        answer: &mut reqwest::Response,
    ) -> Result<Option<Bytes>, String> {
        match tokio::time::timeout(self.read_idle, answer.chunk()).await {
            Ok(chunk) => chunk.map_err(|error| format!("the stream broke off: {error}")),
            Err(_) => Err(format!(
                "the source sent nothing for {} seconds",
                self.read_idle.as_secs_f32()
            )),
        }
    }

    /// The body of an answer from [`Self::open`], to pass on as it comes.
    /// It ends in an error if the source stalls while more is waited for.
    /// A client that stops reading for a while, as a paused player does,
    /// does not count against the source.
    pub fn body_of(
        self: &Arc<Self>,
        answer: reqwest::Response,
    ) -> impl futures_util::Stream<Item = Result<Bytes, std::io::Error>> + Send + 'static {
        let streams = Arc::clone(self);
        futures_util::stream::unfold(Some(answer), move |answer| {
            let streams = Arc::clone(&streams);
            async move {
                let mut answer = answer?;
                match streams.next_chunk(&mut answer).await {
                    Ok(Some(bytes)) => Some((Ok(bytes), Some(answer))),
                    Ok(None) => None,
                    Err(reason) => Some((Err(std::io::Error::other(reason)), None)),
                }
            }
        })
    }

    /// Has the server keep its own copy of a track that streamed: the very
    /// match that streamed, fetched in the background. Asked once per track
    /// an hour: housekeeping may let the copy go later, and a track that
    /// streams again then is kept again.
    pub async fn keep(&self, track_id: Uuid, found: &Found) {
        let Some(fetcher) = &self.fetcher else {
            return;
        };
        let first = {
            let mut kept = self
                .kept
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            kept.retain(|_, at| at.elapsed() < KEEP_ASKED_FOR);
            kept.insert(track_id, Instant::now()).is_none()
        };
        if !first {
            return;
        }
        let offer = Offer {
            source: found.source.clone(),
            candidate: found.candidate.clone(),
        };
        if let Err(error) = fetcher.request_track(track_id, None, Some(&offer)).await {
            tracing::error!(%error, "could not ask for a copy of a streamed track");
        }
    }
}

/// The response headers worth passing on from the source.
pub const PASSED_ON: [reqwest::header::HeaderName; 4] =
    [CONTENT_TYPE, CONTENT_LENGTH, CONTENT_RANGE, ACCEPT_RANGES];
