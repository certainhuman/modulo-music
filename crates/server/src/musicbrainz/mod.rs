//! Client for the MusicBrainz web service (<https://musicbrainz.org/doc/MusicBrainz_API>).

pub mod model;

use std::cmp::Reverse;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::fmt::Write as _;
use std::future::Future;
use std::sync::RwLock;
use std::time::Duration;

use reqwest::header::{RETRY_AFTER, USER_AGENT};
use reqwest::{StatusCode, Url};
use serde::de::DeserializeOwned;
use tokio::sync::Notify;
use tokio::time::Instant;
use uuid::Uuid;

use crate::contact::UserAgent;
use crate::locks::{lock, read, write};

use model::{
    Artist, ArtistLookup, ArtistSearch, Recording, RecordingSearch, Release, ReleaseBrowse,
    ReleaseGroup, ReleaseGroupBrowse, ReleaseGroupSearch, ReleaseSummary,
};

/// The most editions MusicBrainz returns for one browse request.
const BROWSE_LIMIT: u32 = 100;
/// How long an artist looked up is remembered: an artist's photo and page
/// each need them, often one right after the other.
const KEEP_ARTISTS_FOR: Duration = Duration::from_secs(60 * 60);
/// The most artists remembered.
const KEPT_ARTISTS: usize = 1000;
/// The most results MusicBrainz returns for one search request.
const SEARCH_PAGE: u32 = 100;
/// A search that matches no more than this is fetched whole, a page at a
/// time, so that the caller can rank everything that matched. See
/// [`MusicBrainz::search_albums`].
const SEARCH_WHOLE_UP_TO: u32 = 300;
/// The most words of a search that are each required to match.
const SEARCH_WORDS: usize = 12;
/// How many times a request a person waits on is retried after MusicBrainz
/// reports it is busy.
///
/// MusicBrainz sheds load by refusing a share of all requests, whoever sends
/// them, so on a busy day several refusals in a row are normal. When two in
/// three are refused, four retries leave one search in eight failing, to be
/// tried again by hand from the start; nine leave one in fifty.
const BUSY_RETRIES: u32 = 9;
/// The same, for work in the background, which is tried again later.
const BUSY_RETRIES_IN_BACKGROUND: u32 = 4;
/// The longest wait before one retry, whatever MusicBrainz asks for.
const LONGEST_BUSY_WAIT: Duration = Duration::from_secs(4);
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
    /// Wait before retrying after a "busy" answer that does not say how
    /// long to wait; doubles on each retry.
    pub busy_backoff: Duration,
}

impl Default for Pacing {
    /// MusicBrainz allows an average of one request per second per client.
    fn default() -> Self {
        Self {
            min_interval: Duration::from_secs(1),
            busy_backoff: Duration::from_secs(1),
        }
    }
}

/// How soon a request is wanted, which decides who goes first when several
/// wait for MusicBrainz.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Urgency {
    /// Asked for nobody in particular, or for a picture: goes once nothing
    /// a person waits on is waiting.
    Background,
    /// A person waits on the answer, as on a search.
    Waited,
}

tokio::task_local! {
    static URGENCY: Urgency;
}

/// Does `work`, its requests to MusicBrainz going after those a person waits
/// on, such as a search: for what is done unasked, and for pictures.
pub async fn in_background<F: Future>(work: F) -> F::Output {
    URGENCY.scope(Urgency::Background, work).await
}

/// How soon the request being made is wanted.
fn urgency() -> Urgency {
    URGENCY
        .try_with(|urgency| *urgency)
        .unwrap_or(Urgency::Waited)
}

/// Who may ask MusicBrainz next, and when.
struct Slots {
    /// Earliest time the next request may start.
    next: Instant,
    /// Requests waiting their turn, the most urgent first, then the oldest,
    /// each with the earliest it may be sent: later than now while it waits
    /// to be tried again.
    waiting: BTreeMap<Place, Instant>,
    /// The last number given to a request in line.
    numbered: u64,
}

/// A request's place in line, which it keeps while it is tried again.
type Place = (Reverse<Urgency>, u64);

impl Slots {
    /// The request that goes next, if one may be sent `now`: the first in
    /// line that may. Work in the background waits while anything a person
    /// waits on is in line, even one waiting to be tried again.
    fn next_up(&self, now: Instant) -> Option<Place> {
        let mut waited = false;
        for (place, not_before) in &self.waiting {
            let (Reverse(urgency), _) = *place;
            match urgency {
                Urgency::Background if waited => return None,
                Urgency::Background => {}
                Urgency::Waited => waited = true,
            }
            if *not_before <= now {
                return Some(*place);
            }
        }
        None
    }
}

/// What a search found, for the caller to rank.
#[derive(Debug)]
pub struct Found<T> {
    /// In MusicBrainz's order, which says little: see [`Matching`].
    pub items: Vec<T>,
    pub matching: Matching,
    /// Whether `items` is everything that matched. When it is not, the best
    /// match may be among those left out, and a more specific search (the
    /// artist's name added to a title) is the way to reach it.
    pub complete: bool,
}

/// How the results of a search were matched.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Matching {
    /// Every word searched for is in the title or the artist's name, and
    /// there is an official release. MusicBrainz's scores are of little use
    /// here, because a word found in both title and artist counts double.
    EveryWord,
    /// MusicBrainz's own free-text matching against titles, used when nothing
    /// has every word: a misspelling, or a word from somewhere else such as
    /// "live". Its scores say how close each title is.
    Loose,
}

/// One page of a search answer.
trait SearchPage: DeserializeOwned {
    type Item;
    /// The number that matched in all, and the items on this page.
    fn into_parts(self) -> (u32, Vec<Self::Item>);
    fn id(item: &Self::Item) -> Uuid;
}

impl SearchPage for ReleaseGroupSearch {
    type Item = ReleaseGroup;
    fn into_parts(self) -> (u32, Vec<ReleaseGroup>) {
        (self.count, self.release_groups)
    }
    fn id(item: &ReleaseGroup) -> Uuid {
        item.id
    }
}

impl SearchPage for RecordingSearch {
    type Item = Recording;
    fn into_parts(self) -> (u32, Vec<Recording>) {
        (self.count, self.recordings)
    }
    fn id(item: &Recording) -> Uuid {
        item.id
    }
}

pub struct MusicBrainz {
    http: reqwest::Client,
    /// Sent with each request, so a new contact is sent at once.
    user_agent: UserAgent,
    /// The web service root, e.g. `https://musicbrainz.org/ws/2/`. Changed
    /// on the Administration page, as for a mirror, from the next request.
    root: RwLock<Url>,
    pacing: RwLock<Pacing>,
    /// Who asks next: one request at a time, at the pace allowed, those a
    /// person waits on first and otherwise in the order they came.
    slots: std::sync::Mutex<Slots>,
    /// Told when those waiting change, so that each sees whether it is next.
    turn: Notify,
    /// Artists looked up lately, and when.
    artists: std::sync::Mutex<HashMap<Uuid, (ArtistLookup, Instant)>>,
}

/// The most often MusicBrainz's own servers are asked: once a second, as
/// they ask of every client.
const OWN_SERVERS_EVERY: Duration = Duration::from_secs(1);

/// Whether `url` is one of MusicBrainz's own servers, rather than a mirror.
pub fn is_musicbrainz_org(url: &Url) -> bool {
    url.host_str()
        .is_some_and(|host| host == "musicbrainz.org" || host.ends_with(".musicbrainz.org"))
}

/// The web service root of the site at `base_url`.
fn root_of(base_url: &str) -> Result<Url, SetupError> {
    let invalid = |reason: String| SetupError::Url {
        url: base_url.to_owned(),
        reason,
    };
    let root = Url::parse(&format!("{}/ws/2/", base_url.trim_end_matches('/')))
        .map_err(|error| invalid(error.to_string()))?;
    if !matches!(root.scheme(), "http" | "https") {
        return Err(invalid("it must start with http:// or https://".to_owned()));
    }
    Ok(root)
}

/// `pacing`, but never quicker than MusicBrainz's own servers allow when
/// `root` is one of them.
fn within_limits(root: &Url, mut pacing: Pacing) -> Pacing {
    if is_musicbrainz_org(root) {
        pacing.min_interval = pacing.min_interval.max(OWN_SERVERS_EVERY);
    }
    pacing
}

impl MusicBrainz {
    /// `base_url` is the site root, such as `https://musicbrainz.org` or a
    /// mirror of it.
    pub fn new(
        base_url: &str,
        user_agent: impl Into<UserAgent>,
        pacing: Pacing,
    ) -> Result<Self, SetupError> {
        let root = root_of(base_url)?;
        let http = reqwest::Client::builder()
            .timeout(REQUEST_TIMEOUT)
            .build()?;
        Ok(Self {
            http,
            user_agent: user_agent.into(),
            pacing: RwLock::new(within_limits(&root, pacing)),
            root: RwLock::new(root),
            slots: std::sync::Mutex::new(Slots {
                next: Instant::now(),
                waiting: BTreeMap::new(),
                numbered: 0,
            }),
            turn: Notify::new(),
            artists: std::sync::Mutex::new(HashMap::new()),
        })
    }

    /// Asks the site at `base_url` from the next request on, starting
    /// requests at least `min_interval` apart; but MusicBrainz's own servers
    /// never more than once a second.
    pub fn reconfigure(&self, base_url: &str, min_interval: Duration) -> Result<(), SetupError> {
        let root = root_of(base_url)?;
        let mut pacing = *read(&self.pacing);
        pacing.min_interval = min_interval;
        let pacing = within_limits(&root, pacing);
        tracing::info!(
            root = %root,
            every = ?pacing.min_interval,
            "MusicBrainz is asked at"
        );
        *write(&self.pacing) = pacing;
        *write(&self.root) = root;
        Ok(())
    }

    /// The spacing between the starts of two requests.
    pub fn min_interval(&self) -> Duration {
        read(&self.pacing).min_interval
    }

    pub async fn search_artists(&self, text: &str, limit: u32) -> Result<Vec<Artist>, Error> {
        let found: ArtistSearch = self
            .get(
                "artist",
                &[
                    ("query", plain_text_query(text)),
                    ("limit", limit.to_string()),
                ],
            )
            .await?;
        Ok(found.artists)
    }

    /// Searches release groups, which is what listeners mean by "albums",
    /// and returns the candidates for the caller to rank.
    ///
    /// The words may be a title, an artist, or both in any order. MusicBrainz
    /// orders results by how well the text matches and by nothing else, and
    /// returns 100 at a time, so a famous album can sit anywhere among
    /// hundreds of equal matches. Two things are done about that:
    ///
    /// - Each word is required to be in the title or the artist's name, and
    ///   an official release is required, which keeps the candidates few.
    /// - When no more than 300 match, all of them are fetched, at a
    ///   second a page.
    ///
    /// When nothing has every word, MusicBrainz's own looser matching is used
    /// instead. [`Found`] says which happened.
    pub async fn search_albums(&self, text: &str) -> Result<Found<ReleaseGroup>, Error> {
        self.search::<ReleaseGroupSearch>("release-group", "releasegroup", text)
            .await
    }

    /// Searches recordings. Works as [`Self::search_albums`] does.
    pub async fn search_tracks(&self, text: &str) -> Result<Found<Recording>, Error> {
        self.search::<RecordingSearch>("recording", "recording", text)
            .await
    }

    /// The recordings titled `title`, or with it in their title, credited
    /// to `artist`, and with `album`, on a release so named: the first page
    /// of them in MusicBrainz's order, and how many there are in all.
    ///
    /// For finding the song that something else names, as an import does,
    /// rather than for what a person types: the title and the artist are
    /// each asked for as a phrase in their own field, so few come back and
    /// the caller can say which, if any, is the song meant.
    pub async fn find_recordings(
        &self,
        title: &str,
        artist: &str,
        album: Option<&str>,
    ) -> Result<(u32, Vec<Recording>), Error> {
        let mut query = format!("recording:{} AND artist:{}", phrase(title), phrase(artist));
        if let Some(album) = album {
            write!(query, " AND release:{}", phrase(album))
                .expect("writing to a String cannot fail");
        }
        self.search_page::<RecordingSearch>("recording", &query, 0)
            .await
    }

    /// The release groups titled `title`, or with it in their title,
    /// credited to `artist`: the first page of them. As
    /// [`Self::find_recordings`], for an album something else names.
    pub async fn find_release_groups(
        &self,
        title: &str,
        artist: &str,
    ) -> Result<Vec<ReleaseGroup>, Error> {
        let query = format!(
            "releasegroup:{} AND artist:{}",
            phrase(title),
            phrase(artist)
        );
        let (_, found) = self
            .search_page::<ReleaseGroupSearch>("release-group", &query, 0)
            .await?;
        Ok(found)
    }

    /// An artist's studio albums with an official release, the best known
    /// (the most editions) first.
    pub async fn artist_albums(&self, artist: Uuid) -> Result<Vec<ReleaseGroup>, Error> {
        let query = format!("arid:{artist} AND primarytype:album AND status:official");
        let (_, mut albums) = self
            .search_page::<ReleaseGroupSearch>("release-group", &query, 0)
            .await?;
        albums.retain(|album| album.secondary_types.is_empty());
        albums.sort_by_key(|album| std::cmp::Reverse(album.release_count.unwrap_or(0)));
        Ok(albums)
    }

    /// Lists the editions of a release group, without their track lists,
    /// each with its credit and the release group's. Very large release
    /// groups are cut off at 100 editions.
    pub async fn releases_of_release_group(
        &self,
        release_group_id: Uuid,
    ) -> Result<Vec<ReleaseSummary>, Error> {
        let browse: ReleaseBrowse = self
            .get(
                "release",
                &[
                    ("release-group", release_group_id.to_string()),
                    ("inc", "media artist-credits release-groups".to_owned()),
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

    /// What an artist has released, up to `most` release groups, in
    /// MusicBrainz's order, which is by ID and so tells nothing.
    ///
    /// As on MusicBrainz's own artist pages, release groups with no
    /// official release, such as bootlegs, are left out, which for a band
    /// with many is most of them; unless the artist has nothing else.
    pub async fn release_groups_by_artist(
        &self,
        artist: Uuid,
        most: u32,
    ) -> Result<Vec<ReleaseGroup>, Error> {
        let found = self
            .browse_release_groups(artist, "website-default", most)
            .await?;
        if !found.is_empty() {
            return Ok(found);
        }
        self.browse_release_groups(artist, "all", most).await
    }

    async fn browse_release_groups(
        &self,
        artist: Uuid,
        status: &str,
        most: u32,
    ) -> Result<Vec<ReleaseGroup>, Error> {
        let mut found: Vec<ReleaseGroup> = Vec::new();
        loop {
            let page: ReleaseGroupBrowse = self
                .get(
                    "release-group",
                    &[
                        ("artist", artist.to_string()),
                        ("release-group-status", status.to_owned()),
                        ("limit", BROWSE_LIMIT.to_string()),
                        ("offset", found.len().to_string()),
                    ],
                )
                .await?;
            let got = page.items.len();
            found.extend(page.items);
            if got == 0 || found.len() as u32 >= page.count.min(most) {
                break;
            }
        }
        found.truncate(most as usize);
        Ok(found)
    }

    /// One artist, with the links MusicBrainz keeps for them. Remembered
    /// for a while.
    pub async fn artist(&self, artist_id: Uuid) -> Result<ArtistLookup, Error> {
        let remembered = {
            let artists = lock(&self.artists);
            artists
                .get(&artist_id)
                .filter(|(_, at)| at.elapsed() < KEEP_ARTISTS_FOR)
                .map(|(artist, _)| artist.clone())
        };
        if let Some(artist) = remembered {
            return Ok(artist);
        }
        let artist: ArtistLookup = self
            .get(
                &format!("artist/{artist_id}"),
                &[("inc", "url-rels".to_owned())],
            )
            .await?;
        let mut artists = lock(&self.artists);
        artists.retain(|_, (_, at)| at.elapsed() < KEEP_ARTISTS_FOR);
        if artists.len() >= KEPT_ARTISTS {
            // The one looked up longest ago makes room.
            if let Some(oldest) = artists
                .iter()
                .min_by_key(|(_, (_, at))| *at)
                .map(|(id, _)| *id)
            {
                artists.remove(&oldest);
            }
        }
        artists.insert(artist_id, (artist.clone(), Instant::now()));
        Ok(artist)
    }

    pub async fn recording(&self, recording_id: Uuid) -> Result<Recording, Error> {
        self.get(
            &format!("recording/{recording_id}"),
            // Its releases, to tell the album it comes from.
            &[("inc", "artist-credits releases release-groups".to_owned())],
        )
        .await
    }

    async fn search<P: SearchPage>(
        &self,
        entity: &str,
        title_field: &str,
        text: &str,
    ) -> Result<Found<P::Item>, Error> {
        if let Some(query) = every_word_query(title_field, text) {
            let (total, mut items) = self.search_page::<P>(entity, &query, 0).await?;
            if !items.is_empty() {
                // How far through the matches the pages fetched reach. Not
                // the same as how many items are kept: see below.
                let mut fetched = items.len() as u32;
                let mut seen: HashSet<Uuid> = items.iter().map(P::id).collect();
                // The rest is asked for all at once, so that each page waits
                // only for its turn and not for the page before to arrive.
                // Pages as long as the first: a mirror may give fewer than
                // asked for. Bounded by requests as well as by results.
                let step = fetched;
                let offsets = (1..SEARCH_WHOLE_UP_TO / SEARCH_PAGE)
                    .map(|page| page * step)
                    .take_while(|offset| *offset < total && total <= SEARCH_WHOLE_UP_TO);
                let pages = futures_util::future::join_all(
                    offsets.map(|offset| self.search_page::<P>(entity, &query, offset)),
                )
                .await;
                for page in pages {
                    match page {
                        Ok((_, more)) => {
                            fetched += more.len() as u32;
                            // MusicBrainz orders equal matches differently
                            // from one request to the next, so a later page
                            // can repeat what an earlier one had.
                            items.extend(more.into_iter().filter(|item| seen.insert(P::id(item))));
                        }
                        // What was found is still worth showing.
                        Err(error) => {
                            tracing::warn!(%error, "could not fetch the rest of a search");
                        }
                    }
                }
                return Ok(Found {
                    complete: fetched >= total,
                    items,
                    matching: Matching::EveryWord,
                });
            }
        }

        let (total, items) = self
            .search_page::<P>(entity, &plain_text_query(text), 0)
            .await?;
        Ok(Found {
            complete: items.len() as u32 >= total,
            items,
            matching: Matching::Loose,
        })
    }

    async fn search_page<P: SearchPage>(
        &self,
        entity: &str,
        query: &str,
        offset: u32,
    ) -> Result<(u32, Vec<P::Item>), Error> {
        let page: P = self
            .get(
                entity,
                &[
                    ("query", query.to_owned()),
                    ("limit", SEARCH_PAGE.to_string()),
                    ("offset", offset.to_string()),
                ],
            )
            .await?;
        Ok(page.into_parts())
    }

    async fn get<T: DeserializeOwned>(
        &self,
        path: &str,
        params: &[(&str, String)],
    ) -> Result<T, Error> {
        let url = read(&self.root)
            .join(path)
            .expect("paths are built from fixed text and UUIDs");

        let mut retries_left = match urgency() {
            Urgency::Waited => BUSY_RETRIES,
            Urgency::Background => BUSY_RETRIES_IN_BACKGROUND,
        };
        let mut backoff = read(&self.pacing).busy_backoff;
        let turn = self.join_line();
        let mut not_before = Instant::now();
        loop {
            turn.wait(not_before).await;
            let response = self
                .http
                .get(url.clone())
                .header(USER_AGENT, self.user_agent.header())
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
                    // MusicBrainz says how long to wait, and when it is only
                    // shedding load that is a second at most: about the
                    // spacing between requests. The request keeps its place
                    // in line meanwhile.
                    let wait = retry_after(&response)
                        .unwrap_or(backoff)
                        .min(LONGEST_BUSY_WAIT);
                    tracing::debug!(%status, ?wait, "MusicBrainz is busy, retrying");
                    retries_left -= 1;
                    not_before = Instant::now() + wait;
                    backoff *= 2;
                }
                _ if busy => return Err(Error::Busy),
                _ => return Err(Error::Status(status.as_u16())),
            }
        }
    }

    /// A place in line to ask MusicBrainz, behind those a person waits on
    /// if this is [work in the background](in_background).
    fn join_line(&self) -> Turn<'_> {
        let mut slots = lock(&self.slots);
        slots.numbered += 1;
        Turn {
            client: self,
            place: (Reverse(urgency()), slots.numbered),
        }
    }

    /// Waits for a turn at once, as a request does the first time.
    #[cfg(test)]
    async fn wait_for_slot(&self) {
        self.join_line().wait(Instant::now()).await;
    }
}

/// A request's place in the line for MusicBrainz, given up when dropped.
struct Turn<'a> {
    client: &'a MusicBrainz,
    place: Place,
}

impl Turn<'_> {
    /// Waits until the request may be sent, and not before `not_before`: it
    /// is next up, and the time since the last request started is the least
    /// allowed. Out of line again once this returns, while it is sent.
    async fn wait(&self, not_before: Instant) {
        let client = self.client;
        lock(&client.slots).waiting.insert(self.place, not_before);
        // Those first in line may be behind this one now.
        client.turn.notify_waiters();
        loop {
            let changed = client.turn.notified();
            tokio::pin!(changed);
            changed.as_mut().enable();
            let wake = {
                let mut slots = lock(&client.slots);
                let now = Instant::now();
                match slots.next_up(now) {
                    Some(place) if place == self.place && now >= slots.next => {
                        slots.next = now + client.min_interval();
                        slots.waiting.remove(&self.place);
                        drop(slots);
                        client.turn.notify_waiters();
                        return;
                    }
                    Some(place) if place == self.place => Some(slots.next),
                    // Another goes first, and says so when it has; but who
                    // that is changes as those waiting to be tried again
                    // may be, this one among them.
                    _ => slots
                        .waiting
                        .values()
                        .filter(|at| **at > now)
                        .min()
                        .map(|at| slots.next.max(*at)),
                }
            };
            match wake {
                Some(wake) => tokio::select! {
                    () = tokio::time::sleep_until(wake) => {}
                    () = &mut changed => {}
                },
                None => changed.await,
            }
        }
    }
}

impl Drop for Turn<'_> {
    fn drop(&mut self) {
        if lock(&self.client.slots)
            .waiting
            .remove(&self.place)
            .is_some()
        {
            self.client.turn.notify_waiters();
        }
    }
}

/// The wait a "busy" answer asks for, when it gives one in seconds.
fn retry_after(response: &reqwest::Response) -> Option<Duration> {
    let seconds = response.headers().get(RETRY_AFTER)?.to_str().ok()?;
    Some(Duration::from_secs(seconds.trim().parse().ok()?))
}

/// A query for things that have an official release and every word of `text`
/// in their title or their artist's name, so that "karma police radiohead",
/// "radiohead karma police" and plain "karma police" all find the same song.
///
/// `title_field` is the search field holding the title of the kind of thing
/// searched for. Returns `None` when `text` has no words to require.
fn every_word_query(title_field: &str, text: &str) -> Option<String> {
    let mut query = String::new();
    let words = text
        .split_whitespace()
        // A lone "&" or "-" is no word, and would match nothing.
        .filter(|word| word.chars().any(char::is_alphanumeric))
        .take(SEARCH_WORDS);
    for word in words {
        let word = plain_text_query(word);
        write!(query, "({title_field}:{word} OR artist:{word}) AND ")
            .expect("writing to a String cannot fail");
    }
    if query.is_empty() {
        return None;
    }
    query.push_str("status:official");
    Some(query)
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

/// `text` as a phrase in a MusicBrainz search query: in quotes, where only
/// a quote and a backslash mean anything, lower-cased as the rest is.
fn phrase(text: &str) -> String {
    let mut phrase = String::with_capacity(text.len() + 2);
    phrase.push('"');
    for character in text.trim().chars() {
        if matches!(character, '"' | '\\') {
            phrase.push('\\');
        }
        phrase.extend(character.to_lowercase());
    }
    phrase.push('"');
    phrase
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_phrase_keeps_its_words_together_and_escapes_only_quotes() {
        assert_eq!(phrase(" Either/Or "), "\"either/or\"");
        assert_eq!(phrase("Say \"Hi\""), "\"say \\\"hi\\\"\"");
        assert_eq!(phrase("AC\\DC"), "\"ac\\\\dc\"");
    }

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
    fn every_word_queries_require_each_word_in_the_title_or_artist() {
        assert_eq!(
            every_word_query("recording", "Karma  Police radiohead").as_deref(),
            Some(concat!(
                "(recording:karma OR artist:karma) AND ",
                "(recording:police OR artist:police) AND ",
                "(recording:radiohead OR artist:radiohead) AND ",
                "status:official"
            ))
        );
        // Query syntax in a word is escaped, and punctuation alone is dropped.
        assert_eq!(
            every_word_query("releasegroup", "AC/DC & OR").as_deref(),
            Some(concat!(
                r"(releasegroup:ac\/dc OR artist:ac\/dc) AND ",
                "(releasegroup:or OR artist:or) AND ",
                "status:official"
            ))
        );
        assert_eq!(every_word_query("recording", " - !! "), None);
    }

    #[test]
    fn every_word_queries_stop_at_a_dozen_words() {
        let query = every_word_query("recording", &"word ".repeat(40)).unwrap();
        assert_eq!(query.matches("recording:word").count(), SEARCH_WORDS);
    }

    #[test]
    fn rejects_urls_that_are_not_http() {
        let result = MusicBrainz::new("ftp://example.org", "test", Pacing::default());
        assert!(matches!(result, Err(SetupError::Url { .. })));
        let result = MusicBrainz::new("not a url", "test", Pacing::default());
        assert!(matches!(result, Err(SetupError::Url { .. })));
    }

    #[test]
    fn musicbrainz_org_is_never_asked_more_than_once_a_second() {
        let quick = Pacing {
            min_interval: Duration::from_millis(100),
            busy_backoff: Duration::from_secs(1),
        };
        let client = MusicBrainz::new("https://musicbrainz.org", "test", quick).unwrap();
        assert_eq!(client.min_interval(), Duration::from_secs(1));

        // A mirror may be asked as often as it is set to be.
        client
            .reconfigure("http://mb.lan:5000/", Duration::from_millis(100))
            .unwrap();
        assert_eq!(client.min_interval(), Duration::from_millis(100));
        assert_eq!(read(&client.root).as_str(), "http://mb.lan:5000/ws/2/");

        client
            .reconfigure("https://beta.musicbrainz.org", Duration::ZERO)
            .unwrap();
        assert_eq!(client.min_interval(), Duration::from_secs(1));

        // A bad address changes nothing.
        assert!(client.reconfigure("ftp://mb.lan", Duration::ZERO).is_err());
        assert_eq!(
            read(&client.root).as_str(),
            "https://beta.musicbrainz.org/ws/2/"
        );
    }

    #[tokio::test(start_paused = true)]
    async fn requests_are_spaced_by_the_minimum_interval() {
        let client = MusicBrainz::new("http://localhost", "test", Pacing::default()).unwrap();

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

    /// When each of `requests` got its turn, from `start`, as each started
    /// waiting in that order, a little apart.
    async fn turns(
        client: &std::sync::Arc<MusicBrainz>,
        requests: &[(&'static str, Urgency)],
    ) -> Vec<(&'static str, Duration)> {
        let start = Instant::now();
        let turns = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let mut waiting = Vec::new();
        for (name, urgency) in requests {
            let (client, turns, name) = (
                std::sync::Arc::clone(client),
                std::sync::Arc::clone(&turns),
                *name,
            );
            let wait = async move {
                client.wait_for_slot().await;
                lock(&turns).push((name, start.elapsed()));
            };
            waiting.push(tokio::spawn(URGENCY.scope(*urgency, wait)));
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        for request in waiting {
            request.await.unwrap();
        }
        let turns = lock(&turns).clone();
        turns
    }

    #[tokio::test(start_paused = true)]
    async fn what_people_wait_on_goes_before_what_is_done_in_the_background() {
        let client = std::sync::Arc::new(
            MusicBrainz::new("http://localhost", "test", Pacing::default()).unwrap(),
        );
        // Someone has just asked.
        client.wait_for_slot().await;

        let order = turns(
            &client,
            &[
                ("photo", Urgency::Background),
                ("refresh", Urgency::Background),
                ("search", Urgency::Waited),
                ("next page", Urgency::Waited),
            ],
        )
        .await;

        let order: Vec<(&str, u64)> = order
            .into_iter()
            .map(|(name, at)| (name, at.as_secs()))
            .collect();
        assert_eq!(
            order,
            [
                ("search", 1),
                ("next page", 2),
                ("photo", 3),
                ("refresh", 4)
            ],
        );
    }

    /// Waits for a turn not before `after` from `start`, as a request
    /// MusicBrainz turned away does, and says when it came.
    fn tried_again(
        client: &std::sync::Arc<MusicBrainz>,
        start: Instant,
        after: Duration,
    ) -> tokio::task::JoinHandle<Duration> {
        let client = std::sync::Arc::clone(client);
        tokio::spawn(async move {
            client.join_line().wait(start + after).await;
            start.elapsed()
        })
    }

    #[tokio::test(start_paused = true)]
    async fn work_in_the_background_waits_for_a_search_to_be_tried_again() {
        let client = std::sync::Arc::new(
            MusicBrainz::new("http://localhost", "test", Pacing::default()).unwrap(),
        );
        let start = Instant::now();
        client.wait_for_slot().await;

        let search = tried_again(&client, start, Duration::from_millis(1500));
        tokio::time::sleep(Duration::from_millis(10)).await;
        let photo = {
            let client = std::sync::Arc::clone(&client);
            tokio::spawn(URGENCY.scope(Urgency::Background, async move {
                client.wait_for_slot().await;
                start.elapsed()
            }))
        };

        assert_eq!(search.await.unwrap(), Duration::from_millis(1500));
        assert_eq!(photo.await.unwrap(), Duration::from_millis(2500));
    }

    #[tokio::test(start_paused = true)]
    async fn a_search_waiting_to_be_tried_again_lets_another_go_first() {
        let client = std::sync::Arc::new(
            MusicBrainz::new("http://localhost", "test", Pacing::default()).unwrap(),
        );
        let start = Instant::now();
        client.wait_for_slot().await;

        let again = tried_again(&client, start, Duration::from_secs(3));
        let other = tried_again(&client, start, Duration::ZERO);

        assert_eq!(other.await.unwrap(), Duration::from_secs(1));
        assert_eq!(again.await.unwrap(), Duration::from_secs(3));
    }

    #[tokio::test(start_paused = true)]
    async fn a_search_goes_once_it_may_be_tried_again_whoever_was_next() {
        let client = std::sync::Arc::new(
            MusicBrainz::new("http://localhost", "test", Pacing::default()).unwrap(),
        );
        let start = Instant::now();
        client.wait_for_slot().await;

        let again = tried_again(&client, start, Duration::from_millis(1500));
        let first = tried_again(&client, start, Duration::ZERO);
        let second = tried_again(&client, start, Duration::ZERO);
        let turns = tokio::time::timeout(Duration::from_secs(10), async {
            (
                again.await.unwrap(),
                first.await.unwrap(),
                second.await.unwrap(),
            )
        })
        .await
        .expect("each gets a turn");

        let seconds = |at: Duration| at.as_secs_f64();
        assert_eq!(
            (seconds(turns.0), seconds(turns.1), seconds(turns.2)),
            (2.0, 1.0, 3.0)
        );
    }

    #[tokio::test(start_paused = true)]
    async fn a_request_given_up_leaves_its_turn_to_the_next() {
        let client = std::sync::Arc::new(
            MusicBrainz::new("http://localhost", "test", Pacing::default()).unwrap(),
        );
        let start = Instant::now();
        client.wait_for_slot().await;

        // A search dropped while it waits, as when nobody wants it any more.
        let dropped = {
            let client = std::sync::Arc::clone(&client);
            tokio::spawn(async move { client.wait_for_slot().await })
        };
        tokio::time::sleep(Duration::from_millis(100)).await;
        dropped.abort();

        client.wait_for_slot().await;
        assert_eq!(start.elapsed(), Duration::from_secs(1));
    }
}
