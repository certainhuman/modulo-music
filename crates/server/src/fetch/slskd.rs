//! Soulseek as a source of audio, by way of slskd
//! (<https://github.com/slskd/slskd>), a Soulseek client with an HTTP API.
//!
//! slskd runs separately, signed in to Soulseek with its own account and
//! sharing its own files. The server asks it to search, picks a file, asks
//! it to download that, and takes the finished file from slskd's downloads
//! folder, which must be visible to the server too. slskd keeps its copy.
//!
//! Soulseek is people sharing their own files, which can take minutes or
//! hours to arrive, so it works in the upgrade queue.
//!
//! A track on an album is looked for in folders of that album first: one
//! search for the artist and album serves all the tracks of an album
//! upgraded together. Only a track none of those folders has is searched
//! for by its own title.

use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use reqwest::{StatusCode, Url};
use serde::{Deserialize, Serialize};
use serde_json::json;
use tokio::sync::Semaphore;
use tokio::time::Instant;

use super::downloaded::{arrived, copy_into, last_part, quality_of};
use super::progress::{self, Patience, Report};
use super::{BoxFuture, Candidate, Lane, Source, SourceError, Wanted, another_take, words};

/// The provider key of audio fetched from Soulseek.
pub const PROVIDER: &str = "soulseek";

const REQUEST_TIMEOUT: Duration = Duration::from_secs(20);
/// How long Soulseek is searched: slskd ends a search once peers have
/// been quiet this long.
const SEARCH_TIME: Duration = Duration::from_secs(15);

/// Responses kept from one search, and files looked at.
const MOST_RESPONSES: u32 = 100;
const MOST_FILES: u32 = 1000;
/// How long what an album's search found is used again for its other
/// tracks.
const ALBUM_SEARCH_KEPT: Duration = Duration::from_secs(10 * 60);
/// How long a download may go with nothing arriving from whoever shares
/// it, unless the administrator says otherwise.
pub const DEFAULT_TIME_LIMIT: Duration = Duration::from_secs(60 * 60);
/// How many people are downloaded from at once, unless the administrator
/// says otherwise. Each sends one file at a time.
pub const DEFAULT_DOWNLOADS_AT_ONCE: usize = 4;
/// The most people downloaded from at once, whatever the administrator
/// says: slskd's connections go through a VPN.
pub const MOST_DOWNLOADS_AT_ONCE: usize = 10;
/// The most downloads slskd queues at once, for everyone using it: it turns
/// away more (HTTP 429) rather than have them wait.
pub const MOST_QUEUED_AT_ONCE: usize = 2;
/// How many times a request slskd turned away as busy is sent, at
/// [`Polling::busy`] apart: a minute at the usual 3 s.
const BUSY_TRIES: u32 = 20;

/// How often slskd is asked how things are going.
#[derive(Debug, Clone, Copy)]
pub struct Polling {
    pub search: Duration,
    pub download: Duration,
    /// How long to wait before asking again when slskd was busy.
    pub busy: Duration,
    /// How long a search may go on before it is stopped: a little longer
    /// than peers are waited for.
    pub stop_after: Duration,
    /// How long a search asked to stop has to end and save what it found.
    pub stopping: Duration,
}

impl Default for Polling {
    fn default() -> Self {
        Self {
            search: Duration::from_secs(1),
            download: Duration::from_secs(3),
            busy: Duration::from_secs(3),
            stop_after: SEARCH_TIME + Duration::from_secs(10),
            stopping: Duration::from_secs(10),
        }
    }
}

/// slskd, and where its finished downloads can be found.
pub struct Slskd {
    http: reqwest::Client,
    base: Url,
    api_key: String,
    downloads: PathBuf,
    time_limit: Duration,
    downloads_at_once: usize,
    polling: Polling,
    /// slskd starts one search at a time, for everyone using it.
    searching: Semaphore,
    /// And queues [`MOST_QUEUED_AT_ONCE`] downloads; the server asks for
    /// fewer, as the administrator says.
    queuing: Semaphore,
    /// What albums' searches found lately, by what was searched for.
    albums_found: Mutex<HashMap<String, (Instant, Arc<Vec<Response>>)>>,
    /// Held while an album is searched for, so that its other tracks wait
    /// for that search rather than start the same one.
    searching_album: tokio::sync::Mutex<()>,
}

/// What identifies a file on Soulseek: who shares it, and its path there.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct FileRef {
    user: String,
    file: String,
    size: u64,
}

impl Slskd {
    pub fn new(
        base: &str,
        api_key: &str,
        downloads: PathBuf,
        time_limit: Option<Duration>,
    ) -> Result<Self, String> {
        let base = Url::parse(&format!("{}/", base.trim_end_matches('/')))
            .map_err(|_| "The address of slskd is not valid.".to_owned())?;
        let http = reqwest::Client::builder()
            .timeout(REQUEST_TIMEOUT)
            .build()
            .map_err(|error| error.to_string())?;
        Ok(Self {
            http,
            base,
            api_key: api_key.to_owned(),
            downloads,
            time_limit: time_limit.unwrap_or(DEFAULT_TIME_LIMIT),
            downloads_at_once: DEFAULT_DOWNLOADS_AT_ONCE,
            polling: Polling::default(),
            searching: Semaphore::new(1),
            queuing: Semaphore::new(1),
            albums_found: Mutex::default(),
            searching_album: tokio::sync::Mutex::new(()),
        })
    }

    /// For tests, which cannot wait seconds between questions.
    pub fn with_polling(mut self, polling: Polling) -> Self {
        self.polling = polling;
        self
    }

    /// How many downloads are asked of slskd at once: one unless the
    /// administrator says two, which is as many as slskd takes.
    pub fn queuing_at_once(mut self, at_once: usize) -> Self {
        self.queuing = Semaphore::new(at_once.clamp(1, MOST_QUEUED_AT_ONCE));
        self
    }

    /// How many people are downloaded from at once, as the administrator
    /// says.
    pub fn downloading_at_once(mut self, at_once: usize) -> Self {
        self.downloads_at_once = at_once.clamp(1, MOST_DOWNLOADS_AT_ONCE);
        self
    }

    fn url(&self, path: &str) -> Result<Url, SourceError> {
        self.base
            .join(path)
            .map_err(|_| SourceError("The address of slskd is not valid.".into()))
    }

    fn request(
        &self,
        method: reqwest::Method,
        path: &str,
    ) -> Result<reqwest::RequestBuilder, SourceError> {
        Ok(self
            .http
            .request(method, self.url(path)?)
            .header("X-API-Key", &self.api_key))
    }

    /// Sends a request and reads the JSON answer.
    async fn call<T: serde::de::DeserializeOwned>(
        &self,
        request: reqwest::RequestBuilder,
    ) -> Result<T, SourceError> {
        let response = request.send().await.map_err(unreachable)?;
        read(check_status(response)?).await
    }

    /// Sends a request of a kind slskd takes only so many of at once, for
    /// everyone using it, and turns away beyond that (HTTP 429): holding
    /// one of `turns` while it is under way, and asking again a little
    /// later, for up to a minute, when slskd is busy all the same, as when
    /// someone is using slskd's own page.
    async fn when_free(
        &self,
        turns: &Semaphore,
        request: impl Fn() -> Result<reqwest::RequestBuilder, SourceError>,
    ) -> Result<reqwest::Response, SourceError> {
        for attempt in 1..=BUSY_TRIES {
            let response = {
                // Never closed, so a turn always comes.
                let _turn = turns.acquire().await.ok();
                request()?.send().await.map_err(unreachable)?
            };
            if response.status() != StatusCode::TOO_MANY_REQUESTS {
                return check_status(response);
            }
            if attempt < BUSY_TRIES {
                tokio::time::sleep(self.polling.busy).await;
            }
        }
        Err(SourceError(
            "slskd was too busy with other requests to take this one for a minute.".into(),
        ))
    }

    async fn search(&self, text: &str) -> Result<Vec<Response>, SourceError> {
        let response = self
            .when_free(&self.searching, || {
                Ok(self
                    .request(reqwest::Method::POST, "api/v0/searches")?
                    .json(&json!({
                        "searchText": text,
                        "searchTimeout": SEARCH_TIME.as_millis() as u64,
                        "filterResponses": true,
                        "minimumResponseFileCount": 1,
                        "responseLimit": MOST_RESPONSES,
                        "fileLimit": MOST_FILES,
                    })))
            })
            .await?;
        let search: Search = read(response).await?;

        // slskd ends a search once peers have been quiet for SEARCH_TIME, or
        // it has answers enough; while answers keep coming, it goes on. Past
        // a little longer than that it is stopped, which ends it too. Its
        // answers are saved only once it has ended: read before, there are
        // none, and a search deleted before fails to save them.
        let path = format!("api/v0/searches/{}", search.id);
        let stop_at = Instant::now() + self.polling.stop_after;
        let give_up_at = stop_at + self.polling.stopping;
        let mut stopped = false;
        let mut state = search.clone();
        while state.ended_at.is_none() {
            let now = Instant::now();
            if now >= give_up_at {
                return Err(SourceError(
                    "slskd did not end the search when asked.".into(),
                ));
            }
            if now >= stop_at && !stopped {
                // Whether this works, the search is waited for a little more.
                if let Ok(request) = self.request(reqwest::Method::PUT, &path) {
                    let _ = request.send().await;
                }
                stopped = true;
            }
            tokio::time::sleep(self.polling.search).await;
            state = self
                .call(self.request(reqwest::Method::GET, &path)?)
                .await?;
        }
        let responses: Vec<Response> = self
            .call(self.request(
                reqwest::Method::GET,
                &format!("api/v0/searches/{}/responses", search.id),
            )?)
            .await?;
        // Searches pile up in slskd's list otherwise. Whether this works
        // makes no difference to the answer.
        if let Ok(request) = self.request(
            reqwest::Method::DELETE,
            &format!("api/v0/searches/{}", search.id),
        ) {
            let _ = request.send().await;
        }
        Ok(responses)
    }

    /// What a search for an album found: from the last few minutes' search
    /// for it, if there was one, so that the album's tracks upgraded
    /// together search for it once.
    async fn search_album(&self, text: &str) -> Result<Arc<Vec<Response>>, SourceError> {
        let key = text.to_lowercase();
        let lately = || {
            self.albums_found
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .get(&key)
                .filter(|(at, _)| at.elapsed() < ALBUM_SEARCH_KEPT)
                .map(|(_, found)| Arc::clone(found))
        };
        if let Some(found) = lately() {
            return Ok(found);
        }
        let _alone = self.searching_album.lock().await;
        // Another of its tracks may have searched for it meanwhile.
        if let Some(found) = lately() {
            return Ok(found);
        }
        let found = Arc::new(self.search(text).await?);
        let mut albums_found = self
            .albums_found
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        albums_found.retain(|_, (at, _)| at.elapsed() < ALBUM_SEARCH_KEPT);
        albums_found.insert(key, (Instant::now(), Arc::clone(&found)));
        Ok(found)
    }

    /// Every download slskd has from `user`.
    async fn transfers_from(&self, user: &str) -> Result<Vec<Transfer>, SourceError> {
        let response = self
            .request(
                reqwest::Method::GET,
                &format!("api/v0/transfers/downloads/{}", encode(user)),
            )?
            .send()
            .await
            .map_err(unreachable)?;
        if response.status() == StatusCode::NOT_FOUND {
            return Ok(Vec::new());
        }
        let user: UserTransfers = check_status(response)?.json().await.map_err(|_| {
            SourceError("slskd answered in a way the server did not understand.".into())
        })?;
        Ok(user
            .directories
            .into_iter()
            .flat_map(|directory| directory.files)
            .collect())
    }

    /// Where slskd says a download of `file` from `user` stands, if it has
    /// one.
    async fn transfer(&self, file: &FileRef) -> Result<Option<Transfer>, SourceError> {
        Ok(latest(self.transfers_from(&file.user).await?, file))
    }

    async fn cancel_transfer(&self, file: &FileRef, transfer: &Transfer) {
        if let Ok(request) = self.request(
            reqwest::Method::DELETE,
            &format!(
                "api/v0/transfers/downloads/{}/{}?remove=true",
                encode(&file.user),
                transfer.id
            ),
        ) {
            let _ = request.send().await;
        }
    }

    async fn download(
        &self,
        file: &FileRef,
        into: &Path,
        report: &Report,
    ) -> Result<PathBuf, SourceError> {
        // A download slskd already has, as after the server restarted, is
        // waited for rather than asked for again.
        let existing = self.transfer(file).await?;
        let still_useful = existing
            .as_ref()
            .is_some_and(|transfer| !transfer.state.contains("Completed") || transfer.succeeded());
        if !still_useful {
            self.when_free(&self.queuing, || {
                Ok(self
                    .request(
                        reqwest::Method::POST,
                        &format!("api/v0/transfers/downloads/{}", encode(&file.user)),
                    )?
                    .json(&json!([{ "filename": file.file, "size": file.size }])))
            })
            .await?;
        }

        // Given up on once nothing has arrived from whoever shares it for a
        // while: waiting behind another file they are sending is no reason.
        let mut patience = Patience::new(self.time_limit);
        report.gives_up_at(patience.gives_up_at());
        loop {
            let transfers = self.transfers_from(&file.user).await?;
            let mut more = false;
            for transfer in &transfers {
                more |= patience.arrived(&transfer.id, transfer.bytes_transferred.unwrap_or(0));
            }
            if more {
                report.gives_up_at(patience.gives_up_at());
            }
            let transfer = latest(transfers, file);
            say_where(report, transfer.as_ref());
            match transfer {
                Some(transfer) if transfer.succeeded() => break,
                Some(transfer) if transfer.state.contains("Completed") => {
                    return Err(SourceError(format!(
                        "The download from {} did not finish: {}.",
                        file.user,
                        transfer.state.to_lowercase()
                    )));
                }
                transfer => {
                    if patience.run_out() {
                        if let Some(transfer) = transfer {
                            self.cancel_transfer(file, &transfer).await;
                        }
                        return Err(SourceError(format!(
                            "Nothing arrived from {} for too long, so the download was stopped.",
                            file.user
                        )));
                    }
                }
            }
            tokio::time::sleep(self.polling.download).await;
        }

        // slskd puts a file in a folder named after the one it was in.
        let name = last_part(&file.file);
        let parent = file
            .file
            .rsplit(['/', '\\'])
            .nth(1)
            .map(|parent| PathBuf::from(parent).join(name));
        let expected: Vec<PathBuf> = parent.into_iter().chain([PathBuf::from(name)]).collect();
        // slskd says so before it has moved the file out of its incomplete
        // folder.
        let found = arrived(
            self.downloads.clone(),
            expected,
            name.to_owned(),
            Some(file.size),
            self.polling.download,
        )
        .await
        .ok_or_else(|| {
            SourceError(
                "slskd says the download finished, but the file is not in its downloads \
                 folder as the server sees it."
                    .into(),
            )
        })?;
        copy_into(&found, into).await.map_err(|error| {
            SourceError(format!("The downloaded file could not be copied: {error}."))
        })
    }
}

impl Source for Slskd {
    fn key(&self) -> &'static str {
        PROVIDER
    }

    fn name(&self) -> &'static str {
        "Soulseek"
    }

    fn lane(&self) -> Lane {
        Lane::Upgrade
    }

    /// Asks slskd what state it is in, which a key of any role may: slskd
    /// 0.26 lets only Administrator keys read `api/v0/server`, while searching
    /// and downloading take any key.
    fn check(&self) -> BoxFuture<'_, Result<String, SourceError>> {
        Box::pin(async {
            let state: ApplicationState = self
                .call(self.request(reqwest::Method::GET, "api/v0/application")?)
                .await?;
            if !state.server.is_logged_in {
                return Err(SourceError(
                    "slskd answers, but is not signed in to Soulseek.".into(),
                ));
            }
            if !self.downloads.is_dir() {
                return Err(SourceError(format!(
                    "slskd is signed in, but its downloads folder is not at {} as the server sees it.",
                    self.downloads.display()
                )));
            }
            Ok(match state.user.username {
                Some(username) => format!("slskd is signed in to Soulseek as {username}."),
                None => "slskd is signed in to Soulseek.".to_owned(),
            })
        })
    }

    fn find<'a>(
        &'a self,
        wanted: &'a Wanted,
    ) -> BoxFuture<'a, Result<Vec<Candidate>, SourceError>> {
        Box::pin(async move {
            // In the album's folders first. Should that search fail, the
            // track's own may still work.
            let mut candidates = match &wanted.album {
                Some(album) => self
                    .search_album(&format!("{} {album}", wanted.artist))
                    .await
                    .map(|responses| in_folders(&responses, wanted))
                    .unwrap_or_default(),
                None => Vec::new(),
            };
            if candidates.is_empty() {
                let responses = self
                    .search(&format!("{} {}", wanted.artist, wanted.title))
                    .await?;
                candidates = responses
                    .iter()
                    .flat_map(|response| {
                        response
                            .files
                            .iter()
                            .filter(|file| !another_take(wanted, folder_and_name(&file.filename)))
                            .filter_map(move |file| candidate(response, file))
                    })
                    .collect();
            }
            candidates.sort_by(|(a, _), (b, _)| b.cmp(a));
            Ok(candidates
                .into_iter()
                .map(|(_, candidate)| candidate)
                .collect())
        })
    }

    fn fetch<'a>(
        &'a self,
        candidate: &'a Candidate,
        into: &'a Path,
    ) -> BoxFuture<'a, Result<PathBuf, SourceError>> {
        Box::pin(async move { self.fetch_reporting(candidate, into, &Report::none()).await })
    }

    fn fetch_reporting<'a>(
        &'a self,
        candidate: &'a Candidate,
        into: &'a Path,
        report: &'a Report,
    ) -> BoxFuture<'a, Result<PathBuf, SourceError>> {
        Box::pin(async move {
            let file: FileRef = serde_json::from_str(&candidate.id)
                .map_err(|_| SourceError("That is not a file on Soulseek.".into()))?;
            self.download(&file, into, report).await
        })
    }

    /// Who shares it: files asked of the same person wait in their queue
    /// together.
    fn batch_key(&self, candidate: &Candidate) -> Option<String> {
        serde_json::from_str::<FileRef>(&candidate.id)
            .ok()
            .map(|file| file.user)
    }

    /// People on Soulseek send one file at a time each.
    fn spreads(&self) -> bool {
        true
    }

    fn downloads_at_once(&self) -> usize {
        self.downloads_at_once
    }

    fn cancel<'a>(&'a self, candidate: &'a Candidate) -> BoxFuture<'a, ()> {
        Box::pin(async move {
            let Ok(file) = serde_json::from_str::<FileRef>(&candidate.id) else {
                return;
            };
            if let Ok(Some(transfer)) = self.transfer(&file).await
                && !transfer.state.contains("Completed")
            {
                self.cancel_transfer(&file, &transfer).await;
            }
        })
    }

    fn time_limit(&self) -> Option<Duration> {
        Some(self.time_limit)
    }
}

/// The latest of `transfers` of `file`.
fn latest(transfers: Vec<Transfer>, file: &FileRef) -> Option<Transfer> {
    transfers
        .into_iter()
        .filter(|transfer| transfer.filename == file.file)
        .max_by(|a, b| a.requested_at.cmp(&b.requested_at))
}

/// Tells `report` where slskd says a download stands.
fn say_where(report: &Report, transfer: Option<&Transfer>) {
    let Some(transfer) = transfer else {
        report.say(progress::Transfer::Starting);
        return;
    };
    let state = transfer.state.as_str();
    if state.contains("Completed") {
        // Done, one way or the other: what follows says which.
        return;
    }
    report.say(if state.contains("InProgress") {
        progress::Transfer::Downloading {
            done_bytes: transfer.bytes_transferred.unwrap_or(0),
            total_bytes: transfer.size,
            bytes_per_second: transfer
                .average_speed
                .filter(|speed| speed.is_finite() && *speed >= 1.0)
                .map(|speed| speed as u64),
            peers: None,
        }
    } else if state.contains("Queued") {
        progress::Transfer::Queued {
            place: transfer.place_in_queue.filter(|place| *place > 0),
            remote: state.contains("Remotely"),
        }
    } else {
        // Requested, or Initializing: being set up between the two.
        progress::Transfer::Starting
    });
}

/// How promising a file is before anything else is known, best highest:
/// lossless first, then resolution and bitrate, then a free upload slot, a
/// short queue and a fast connection.
type Rank = (bool, u32, u32, u32, bool, std::cmp::Reverse<u32>, u64);

fn candidate(response: &Response, file: &ResponseFile) -> Option<(Rank, Candidate)> {
    let name = last_part(&file.filename);
    let quality = quality_of(name, file.bit_rate, file.sample_rate, file.bit_depth)?;
    let rank = (
        quality.lossless,
        quality.bit_depth.unwrap_or(0),
        quality.sample_rate_hz.unwrap_or(0),
        quality.bitrate_kbps.unwrap_or(0),
        response.has_free_upload_slot,
        std::cmp::Reverse(response.queue_length),
        response.upload_speed,
    );
    let id = serde_json::to_string(&FileRef {
        user: response.username.clone(),
        file: file.filename.clone(),
        size: file.size,
    })
    .ok()?;
    let title = Path::new(name)
        .file_stem()
        .and_then(|stem| stem.to_str())
        .unwrap_or(name)
        .to_owned();
    let slot = if response.has_free_upload_slot {
        "a free slot".to_owned()
    } else {
        format!("{} waiting", response.queue_length)
    };
    Some((
        rank,
        Candidate {
            id,
            title,
            duration_ms: file.length.map(|seconds| i64::from(seconds) * 1000),
            quality: Some(quality),
            size_bytes: Some(file.size),
            detail: Some(format!("{}, {slot}", response.username)),
        },
    ))
}

/// The track among the folders an album's search found: in each folder,
/// the audio file whose name has every word of the track's title, and of
/// several, the shortest name ("Victory" before "Victory (Reprise)"). A
/// file that its name or its folder's says is [`another_take`] of the
/// track, as the instrumentals of its album are, is not it.
fn in_folders(responses: &[Response], wanted: &Wanted) -> Vec<(Rank, Candidate)> {
    let title: Vec<String> = words(&wanted.title).collect();
    if title.is_empty() {
        return Vec::new();
    }
    let mut found = Vec::new();
    for response in responses {
        let mut by_folder: BTreeMap<&str, (usize, (Rank, Candidate))> = BTreeMap::new();
        for file in &response.files {
            let name = last_part(&file.filename);
            let theirs: Vec<String> = words(name).collect();
            if !title.iter().all(|word| theirs.contains(word))
                || another_take(wanted, folder_and_name(&file.filename))
            {
                continue;
            }
            let Some(offered) = candidate(response, file) else {
                continue;
            };
            let folder = &file.filename[..file.filename.len() - name.len()];
            match by_folder.get(folder) {
                Some((shortest, _)) if *shortest <= name.len() => {}
                _ => {
                    by_folder.insert(folder, (name.len(), offered));
                }
            }
        }
        found.extend(by_folder.into_values().map(|(_, offered)| offered));
    }
    found
}

/// The end of a shared file's path that says what it is: its folder and
/// its name, as "Album (Instrumentals)\01 Song.flac". Folders above it
/// are the sharer's own sorting.
fn folder_and_name(path: &str) -> &str {
    let name = last_part(path);
    let folder = &path[..path.len() - name.len()];
    let above = folder
        .trim_end_matches(['/', '\\'])
        .rfind(['/', '\\'])
        .map_or(0, |at| at + 1);
    &path[above..]
}

/// A Soulseek username as one segment of a URL path.
fn encode(text: &str) -> String {
    let mut encoded = String::with_capacity(text.len());
    for byte in text.bytes() {
        if byte.is_ascii_alphanumeric() || b"-._~".contains(&byte) {
            encoded.push(char::from(byte));
        } else {
            encoded.push_str(&format!("%{byte:02X}"));
        }
    }
    encoded
}

fn unreachable(error: reqwest::Error) -> SourceError {
    SourceError(if error.is_timeout() {
        "slskd did not answer in time.".to_owned()
    } else {
        "slskd could not be reached.".to_owned()
    })
}

/// Reads slskd's JSON answer.
async fn read<T: serde::de::DeserializeOwned>(
    response: reqwest::Response,
) -> Result<T, SourceError> {
    response
        .json()
        .await
        .map_err(|_| SourceError("slskd answered in a way the server did not understand.".into()))
}

fn check_status(response: reqwest::Response) -> Result<reqwest::Response, SourceError> {
    match response.status() {
        status if status.is_success() => Ok(response),
        StatusCode::UNAUTHORIZED | StatusCode::FORBIDDEN => Err(SourceError(
            "slskd turned the server away: check the API key.".into(),
        )),
        status => Err(SourceError(format!(
            "slskd answered with HTTP {}.",
            status.as_u16()
        ))),
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Search {
    id: String,
    /// Set once the search has ended and its answers are saved: only then
    /// can they be read. (`isComplete` comes a moment before.)
    #[serde(default)]
    ended_at: Option<String>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Response {
    username: String,
    #[serde(default)]
    has_free_upload_slot: bool,
    #[serde(default)]
    queue_length: u32,
    #[serde(default)]
    upload_speed: u64,
    #[serde(default)]
    files: Vec<ResponseFile>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct ResponseFile {
    filename: String,
    size: u64,
    bit_rate: Option<u32>,
    sample_rate: Option<u32>,
    bit_depth: Option<u32>,
    /// In seconds.
    length: Option<u32>,
}

#[derive(Debug, Deserialize)]
struct UserTransfers {
    #[serde(default)]
    directories: Vec<TransferDirectory>,
}

#[derive(Debug, Deserialize)]
struct TransferDirectory {
    #[serde(default)]
    files: Vec<Transfer>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Transfer {
    id: String,
    filename: String,
    /// Such as "Queued, Remotely", "InProgress", "Completed, Succeeded".
    state: String,
    #[serde(default)]
    requested_at: Option<String>,
    #[serde(default)]
    size: Option<u64>,
    #[serde(default)]
    bytes_transferred: Option<u64>,
    /// Bytes a second.
    #[serde(default)]
    average_speed: Option<f64>,
    /// Its place in the queue of whoever shares it, while it waits there.
    #[serde(default)]
    place_in_queue: Option<u32>,
}

impl Transfer {
    fn succeeded(&self) -> bool {
        self.state.contains("Succeeded")
    }
}

/// What slskd says of itself (`api/v0/application`), as much as checking it
/// needs.
#[derive(Debug, Default, Deserialize)]
#[serde(default)]
struct ApplicationState {
    server: ServerState,
    user: UserState,
}

#[derive(Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct ServerState {
    is_logged_in: bool,
}

#[derive(Debug, Default, Deserialize)]
#[serde(default)]
struct UserState {
    username: Option<String>,
}
