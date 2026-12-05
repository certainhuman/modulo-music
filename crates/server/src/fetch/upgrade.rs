//! Finding better audio for a track than it has: the upgrade queue.
//!
//! Every enabled upgrade source is asked what it has. What it offers is
//! kept with the request, so people can see it while the server works. The
//! server takes the best offer that is about as long as the track and
//! better than its best audio, fetches it, and checks the file itself: if it
//! turns out not to be better after all, or not as long as the track, it is
//! thrown away and the next offer is tried, up to three.
//!
//! Asking the sources takes seconds and downloading can take hours, so the
//! two are done apart. Requests are searched for a few at a time as soon as
//! they are made, so a track with nothing better hears so at once. Downloads
//! then run side by side, as many at a time as each source says, where they
//! used to wait for each other: a copy sitting in someone's Soulseek queue
//! holds up nothing else. Downloads a source does together, as the files of
//! one torrent or files one person shares on Soulseek, count as one, so a
//! whole album from one torrent downloads at once. Someone on Soulseek sends
//! one file at a time, though, so the tracks of an album are spread over the
//! people who share copies as good, rather than all wait for one of them.
//!
//! Someone can also choose an offer themselves, which is then fetched and
//! kept even if the server would not have ranked it best, or it is not as
//! long as the track. And whoever asked can stop an upgrade: one under way
//! is canceled at its source.
//!
//! Once better audio has arrived, audio fetched for the track before is
//! deleted. Files in the music folder are never touched.

use std::collections::HashMap;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tokio::sync::Notify;
use tokio::task::JoinSet;
use uuid::Uuid;

use super::jobs::{self, Job, UpgradeEnding, UpgradeJob};
use super::progress::{CopyView, Live, Report, Step, Tried, unix_now};
use super::{
    Candidate, Fetcher, Lane, PAUSE_AFTER_TROUBLE, Quality, Wanted, adds_a_take, lengths_match,
};
use crate::catalog::store;
use crate::catalog::{Rendition, Track};

/// How many offers are fetched before the server gives up on a request.
const MOST_TRIES: usize = 3;
/// How many requests the sources are asked about at once.
pub const MOST_SEARCHES: usize = 3;
/// How many downloads run at once, for a source that does not say.
/// Downloads a source does together count as one.
pub const MOST_DOWNLOADS: usize = 3;
/// How many waiting requests are looked at each time downloads are started.
const MOST_LOOKED_AT: u32 = 1000;
/// How long stopping an upgrade under way waits for it to end, so that the
/// answer can say it did.
const STOP_WAIT: Duration = Duration::from_secs(5);

const NO_SOURCE: &str = "No source of better audio is set up on the server.";

/// Something a source offered for a track.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Offer {
    /// The source's key.
    pub source: String,
    pub candidate: Candidate,
}

/// Which offer was, or is to be, fetched.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Choice {
    pub source: String,
    pub id: String,
    /// A person chose it, rather than the server: it is fetched and kept
    /// whatever the server thinks of it.
    #[serde(default)]
    pub by_person: bool,
}

impl Offer {
    /// What people know the offer by, and choose it with. The source's own ID
    /// stays on the server, as it can hold secrets: Prowlarr's links carry
    /// its API key, and magnet links passkeys. A one-way hash of it names the
    /// same offer, whenever it was saved, and says nothing else.
    pub fn public_id(&self) -> String {
        Sha256::digest(self.candidate.id.as_bytes())
            .iter()
            .map(|byte| format!("{byte:02x}"))
            .collect()
    }

    pub fn is(&self, choice: &Choice) -> bool {
        self.source == choice.source && self.candidate.id == choice.id
    }

    /// The offer as people may see it, without the source's own ID.
    pub fn view(&self) -> CopyView {
        CopyView {
            source: self.source.clone(),
            title: self.candidate.title.clone(),
            quality: self.candidate.quality.clone(),
            size_bytes: self.candidate.size_bytes,
            detail: self.candidate.detail.clone(),
        }
    }
}

/// How good audio is, in the order `Rendition::quality_order` gives:
/// lossless first, then resolution for lossless audio, then bitrate.
fn rank(
    lossless: bool,
    bit_depth: Option<u32>,
    sample_rate: Option<u32>,
    bitrate: Option<u32>,
) -> (bool, (u32, u32), u32) {
    let resolution = if lossless {
        (bit_depth.unwrap_or(0), sample_rate.unwrap_or(0))
    } else {
        (0, 0)
    };
    (lossless, resolution, bitrate.unwrap_or(0))
}

pub fn quality_rank(quality: &Quality) -> (bool, (u32, u32), u32) {
    rank(
        quality.lossless,
        quality.bit_depth,
        quality.sample_rate_hz,
        quality.bitrate_kbps,
    )
}

fn rendition_rank(rendition: &Rendition) -> (bool, (u32, u32), u32) {
    rank(
        rendition.lossless,
        rendition.bit_depth,
        rendition.sample_rate_hz,
        rendition.bitrate_kbps,
    )
}

/// How good a rendition's audio is, as a source would say it.
pub fn rendition_quality(rendition: &Rendition) -> Quality {
    Quality {
        codec: rendition.codec.clone(),
        lossless: rendition.lossless,
        bitrate_kbps: rendition.bitrate_kbps,
        sample_rate_hz: rendition.sample_rate_hz,
        bit_depth: rendition.bit_depth,
    }
}

/// Whether `quality` would be better than the track's best audio.
pub fn is_better(quality: &Quality, best: Option<&Rendition>) -> bool {
    best.is_none_or(|best| quality_rank(quality) > rendition_rank(best))
}

fn file_quality(audio: &modulo_core::file::AudioFile) -> Quality {
    let format = &audio.format;
    Quality {
        codec: format.codec.as_str().to_owned(),
        lossless: format.codec.is_lossless(),
        bitrate_kbps: format.bitrate_kbps,
        sample_rate_hz: format.sample_rate_hz,
        bit_depth: format.bit_depth.map(u32::from),
    }
}

/// The offers worth fetching, best first: better than what the track has,
/// as long as the track when the source says how long they are, and not
/// named as a take of it the track is not, such as its instrumental. Those
/// tried are the first few.
fn worth_trying<'a>(
    offers: &'a [Offer],
    wanted: &Wanted,
    best: Option<&Rendition>,
) -> Vec<&'a Offer> {
    let mut worth = worth_fetching(offers, wanted, best);
    worth.truncate(MOST_TRIES);
    worth
}

/// As [`worth_trying`], all of them.
fn worth_fetching<'a>(
    offers: &'a [Offer],
    wanted: &Wanted,
    best: Option<&Rendition>,
) -> Vec<&'a Offer> {
    let mut worth: Vec<&Offer> = offers
        .iter()
        .filter(|offer| {
            offer
                .candidate
                .quality
                .as_ref()
                .is_some_and(|quality| is_better(quality, best))
        })
        .filter(
            |offer| match (wanted.duration_ms, offer.candidate.duration_ms) {
                (Some(wanted), Some(theirs)) => lengths_match(wanted, theirs),
                _ => true,
            },
        )
        // An instrumental is as long as the song: only its name tells.
        .filter(|offer| !adds_a_take(wanted, &offer.candidate.title))
        .collect();
    // Stable, so among equals each source's own order stands.
    worth
        .sort_by_key(|offer| std::cmp::Reverse(offer.candidate.quality.as_ref().map(quality_rank)));
    worth
}

/// Why nothing will be fetched for a request.
fn nothing_better(offers: &[Offer]) -> String {
    if offers.is_empty() {
        "Nothing was found for this track.".into()
    } else {
        "Nothing found is better than the audio the track has.".into()
    }
}

/// What the download of a searched request will try, best first.
struct Plan {
    tries: Vec<Offer>,
    /// A person chose the one offer to try.
    by_person: bool,
}

fn plan(job: &UpgradeJob, best: Option<&Rendition>, wanted: &Wanted) -> Result<Plan, String> {
    let offers: Vec<Offer> = job
        .candidates
        .as_deref()
        .and_then(|offers| serde_json::from_str(offers).ok())
        .unwrap_or_default();
    let chosen: Option<Choice> = job
        .chosen
        .as_deref()
        .and_then(|chosen| serde_json::from_str(chosen).ok());
    // Someone's own choice is fetched whatever the server thinks of it.
    // A choice the server made before it was stopped is tried first, as
    // the source may have it half done.
    let earlier = chosen
        .as_ref()
        .and_then(|chosen| offers.iter().find(|offer| offer.is(chosen)));
    let by_person = chosen.as_ref().is_some_and(|chosen| chosen.by_person) && earlier.is_some();
    let tries: Vec<&Offer> = match earlier {
        Some(offer) if by_person => vec![offer],
        Some(offer) => std::iter::once(offer)
            .chain(
                worth_trying(&offers, wanted, best)
                    .into_iter()
                    .filter(|other| !std::ptr::eq(*other, offer)),
            )
            .take(MOST_TRIES)
            .collect(),
        None => worth_trying(&offers, wanted, best),
    };
    if tries.is_empty() {
        return Err(nothing_better(&offers));
    }
    Ok(Plan {
        tries: tries.into_iter().cloned().collect(),
        by_person,
    })
}

/// Where a waiting request can download: the batches its copies are in at
/// their source, best first, each with the copy to choose for it there, if
/// not the first planned.
#[derive(Debug, Clone)]
struct Options {
    /// The source of the copy planned first.
    source: String,
    batches: Vec<(String, Option<Choice>)>,
}

/// How many downloads each batch has under way, and their source.
type UnderWay = HashMap<String, (String, usize)>;

/// Which of a waiting request's batches it downloads in now, if any: the
/// best not under way, while its source has room for another; or else the
/// one under way with the fewest downloads, to wait its turn there.
fn pick(options: &Options, under_way: &UnderWay, room: bool) -> Option<(String, Option<Choice>)> {
    if room
        && let Some(fresh) = options
            .batches
            .iter()
            .find(|(batch, _)| !under_way.contains_key(batch))
    {
        return Some(fresh.clone());
    }
    options
        .batches
        .iter()
        .filter_map(|option| Some((option, under_way.get(&option.0)?.1)))
        .min_by_key(|(_, downloads)| *downloads)
        .map(|(option, _)| option.clone())
}

fn internal(error: &dyn std::fmt::Display) -> String {
    tracing::error!(%error, "internal error while upgrading audio");
    "The server ran into a problem of its own.".to_owned()
}

/// Why a download did not end with better audio.
enum Failure {
    Stopped,
    Because(String),
}

impl From<String> for Failure {
    fn from(reason: String) -> Self {
        Self::Because(reason)
    }
}

impl From<&str> for Failure {
    fn from(reason: &str) -> Self {
        Self::Because(reason.to_owned())
    }
}

/// What tells an upgrade under way to stop.
#[derive(Debug, Default)]
pub struct Stop {
    said: AtomicBool,
    notify: Notify,
}

impl Stop {
    fn say(&self) {
        self.said.store(true, Ordering::SeqCst);
        self.notify.notify_one();
    }

    fn said(&self) -> bool {
        self.said.load(Ordering::SeqCst)
    }

    async fn heard(&self) {
        if !self.said() {
            self.notify.notified().await;
        }
    }
}

/// Gives up on a copy: notes it with why, and returns the reason the request
/// fails with if no other copy works, as the source would put it.
fn give_up(tried: &mut Vec<Tried>, copy: CopyView, source: &str, why: &str) -> String {
    let mut letters = why.chars();
    let sentence = letters
        .next()
        .map(|first| first.to_uppercase().chain(letters).collect())
        .unwrap_or_default();
    tried.push(Tried {
        copy,
        reason: sentence,
    });
    format!("{source}: {why}")
}

impl Fetcher {
    /// Whether anything can look for better audio.
    pub fn can_upgrade(&self) -> bool {
        !self.sources_in(Lane::Upgrade).is_empty()
    }

    /// Queues a search for better audio for a track. Returns whether it was
    /// queued; it is not if one is already waiting or under way.
    pub async fn request_upgrade(
        &self,
        track_id: Uuid,
        requested_by: Option<Uuid>,
        choice: Option<(&[Offer], &Choice)>,
    ) -> sqlx::Result<bool> {
        let encoded = choice.map(|(offers, chosen)| {
            (
                serde_json::to_string(offers).unwrap_or_default(),
                serde_json::to_string(chosen).unwrap_or_default(),
            )
        });
        let queued = jobs::enqueue_upgrade(
            &self.db,
            track_id,
            requested_by,
            encoded
                .as_ref()
                .map(|(offers, chosen)| (offers.as_str(), chosen.as_str())),
        )
        .await?;
        if queued {
            self.wake_upgrade.notify_one();
            self.wake_downloads.notify_one();
        }
        Ok(queued)
    }

    /// Queues a search for better audio for each track of the album.
    pub async fn request_album_upgrade(
        &self,
        album_id: Uuid,
        requested_by: Option<Uuid>,
    ) -> sqlx::Result<u32> {
        let queued = jobs::enqueue_album_upgrades(&self.db, album_id, requested_by).await?;
        if queued > 0 {
            self.wake_upgrade.notify_one();
        }
        Ok(queued)
    }

    /// Where an upgrade under way has got to, while the server works on it.
    pub fn live(&self, job: Uuid) -> Option<Live> {
        self.board.get(job)
    }

    /// The requests the sources are being asked about at this moment.
    pub fn being_searched(&self) -> Vec<Uuid> {
        self.board.searching()
    }

    fn stop_for(&self, job: Uuid) -> Arc<Stop> {
        let mut stops = self
            .stops
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        Arc::clone(stops.entry(job).or_default())
    }

    fn forget_stop(&self, job: Uuid) {
        self.stops
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&job);
    }

    /// Stops the track's upgrade if one is waiting or under way: a download
    /// under way is canceled at its source, and waited for a moment to end.
    /// Returns whether there was one.
    pub async fn stop_upgrade(&self, track_id: Uuid) -> sqlx::Result<bool> {
        let Some(job) = jobs::latest_upgrade(&self.db, track_id)
            .await?
            .filter(UpgradeJob::is_active)
        else {
            return Ok(false);
        };
        if job.state == "queued" && jobs::stop_waiting(&self.db, job.id).await? {
            self.board.remove(job.id);
            tracing::info!(track = %track_id, "an upgrade was stopped before it began");
            return Ok(true);
        }
        self.stop_for(job.id).say();
        let deadline = tokio::time::Instant::now() + STOP_WAIT;
        loop {
            let still = jobs::upgrade_job(&self.db, job.id)
                .await?
                .is_some_and(|now| now.is_active());
            if !still {
                self.forget_stop(job.id);
                break;
            }
            if tokio::time::Instant::now() >= deadline {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        Ok(true)
    }

    /// Works on the upgrade that has waited longest, from asking the sources
    /// to the end, and waits for it. Returns `false` if none was waiting.
    ///
    /// [`Fetcher::start`] searches and downloads side by side instead. This
    /// is for tests, which step through a queue one request at a time.
    pub async fn run_next_upgrade(&self) -> sqlx::Result<bool> {
        if !self.can_upgrade() {
            return Ok(false);
        }
        let Some(job) = jobs::claim_next(&self.db, Lane::Upgrade).await? else {
            return Ok(false);
        };
        let stop = self.stop_for(job.id);
        let searched = jobs::upgrade_job(&self.db, job.id)
            .await?
            .is_some_and(|row| row.candidates.is_some());
        let mut ending = None;
        if !searched {
            self.board.set(job.id, Live::searching());
            if let Err(reason) = self.search(job).await {
                ending = Some(UpgradeEnding {
                    error: Some(reason),
                    ..UpgradeEnding::default()
                });
            }
        }
        let ending = match ending {
            Some(ending) => ending,
            None => self.download(job, &stop).await,
        };
        self.end(job, &ending).await?;
        Ok(true)
    }

    /// Searches for and downloads upgrades in the background, side by side,
    /// for as long as the server runs.
    pub(super) fn start_upgrades(self: &Arc<Self>) {
        let searching = Arc::clone(self);
        tokio::spawn(async move { searching.keep_searching().await });
        let downloading = Arc::clone(self);
        tokio::spawn(async move { downloading.keep_downloading().await });
    }

    async fn keep_searching(self: Arc<Self>) {
        let mut under_way = JoinSet::new();
        loop {
            let mut trouble = false;
            while under_way.len() < MOST_SEARCHES && self.can_upgrade() {
                let busy = self.being_searched();
                let next = jobs::unsearched_upgrades(&self.db, (MOST_SEARCHES + busy.len()) as u32)
                    .await
                    .map(|waiting| waiting.into_iter().find(|job| !busy.contains(&job.id)));
                match next {
                    Ok(Some(job)) => {
                        self.board.set(job.id, Live::searching());
                        let fetcher = Arc::clone(&self);
                        under_way.spawn(async move { fetcher.search_alone(job).await });
                    }
                    Ok(None) => break,
                    Err(error) => {
                        tracing::error!(%error, "could not read the upgrade queue");
                        trouble = true;
                        break;
                    }
                }
            }
            if trouble {
                tokio::time::sleep(PAUSE_AFTER_TROUBLE).await;
                continue;
            }
            tokio::select! {
                Some(_) = under_way.join_next(), if !under_way.is_empty() => {}
                () = self.wake_upgrade.notified() => {}
            }
        }
    }

    /// Asks the sources about one request, leaving it to wait for a
    /// download, or ending it if nothing is worth fetching.
    async fn search_alone(&self, job: Job) {
        let searched = self.search(job).await;
        self.board.remove(job.id);
        match searched {
            Ok(()) => self.wake_downloads.notify_one(),
            Err(reason) => {
                tracing::info!(track = %job.track_id, %reason, "found no better audio for a track");
                let ending = UpgradeEnding {
                    error: Some(reason),
                    ..UpgradeEnding::default()
                };
                if let Err(error) = jobs::finish_upgrade(&self.db, job.id, &ending).await {
                    tracing::error!(%error, "could not record how an upgrade ended");
                }
            }
        }
    }

    async fn keep_downloading(self: Arc<Self>) {
        let mut under_way = JoinSet::new();
        // The batch each download under way is fetched in, by task.
        let mut tasks: HashMap<tokio::task::Id, String> = HashMap::new();
        let mut batches = UnderWay::new();
        // Each waiting request's options, worked out once.
        let mut options_of: HashMap<Uuid, Options> = HashMap::new();
        loop {
            if self.can_upgrade() {
                match jobs::searched_upgrades(&self.db, MOST_LOOKED_AT).await {
                    Ok(waiting) => {
                        options_of.retain(|id, _| waiting.iter().any(|row| row.id == *id));
                        let sources = self.sources_in(Lane::Upgrade);
                        for row in waiting {
                            let options = match options_of.get(&row.id) {
                                Some(options) => options.clone(),
                                None => {
                                    let options = self.options_for(&row).await;
                                    options_of.insert(row.id, options.clone());
                                    options
                                }
                            };
                            let most = sources
                                .iter()
                                .find(|source| source.key() == options.source)
                                .map_or(MOST_DOWNLOADS, |source| source.downloads_at_once());
                            let running = batches
                                .values()
                                .filter(|(source, _)| *source == options.source)
                                .count();
                            let Some((batch, choice)) = pick(&options, &batches, running < most)
                            else {
                                continue;
                            };
                            match jobs::claim(&self.db, row.id).await {
                                Ok(true) => {}
                                Ok(false) => continue,
                                Err(error) => {
                                    tracing::error!(%error, "could not start an upgrade");
                                    continue;
                                }
                            }
                            options_of.remove(&row.id);
                            // Planned first from now on, as a copy chosen
                            // before a restart is.
                            if let Some(choice) = choice
                                && let Ok(encoded) = serde_json::to_string(&choice)
                                && let Err(error) =
                                    jobs::record_chosen(&self.db, row.id, &encoded).await
                            {
                                tracing::error!(%error, "could not record the copy chosen");
                            }
                            batches
                                .entry(batch.clone())
                                .or_insert_with(|| (options.source.clone(), 0))
                                .1 += 1;
                            let job = row.job();
                            let stop = self.stop_for(job.id);
                            let fetcher = Arc::clone(&self);
                            let task = under_way.spawn(async move {
                                let ending = fetcher.download(job, &stop).await;
                                if let Err(error) = fetcher.end(job, &ending).await {
                                    tracing::error!(%error, "could not record how an upgrade ended");
                                }
                            });
                            tasks.insert(task.id(), batch);
                        }
                    }
                    Err(error) => {
                        tracing::error!(%error, "could not read the upgrade queue");
                        tokio::time::sleep(PAUSE_AFTER_TROUBLE).await;
                        continue;
                    }
                }
            }
            tokio::select! {
                Some(ended) = under_way.join_next_with_id(), if !under_way.is_empty() => {
                    let task = match ended {
                        Ok((task, ())) => task,
                        Err(error) => error.id(),
                    };
                    if let Some(batch) = tasks.remove(&task)
                        && let Some((_, count)) = batches.get_mut(&batch)
                    {
                        *count -= 1;
                        if *count == 0 {
                            batches.remove(&batch);
                        }
                    }
                }
                () = self.wake_downloads.notified() => {}
            }
        }
    }

    /// Where a waiting request can download: its first copy's batch at its
    /// source, or the request alone; and, where the source [spreads], the
    /// batches of the other copies as good there, unless a copy was chosen
    /// already.
    ///
    /// [spreads]: super::Source::spreads
    async fn options_for(&self, row: &UpgradeJob) -> Options {
        let alone = |source: &str| Options {
            source: source.to_owned(),
            batches: vec![(row.id.to_string(), None)],
        };
        let Ok(Some(track)) = store::get_track(&self.db, row.track_id).await else {
            return alone("");
        };
        let Ok(wanted) = self.wanted(track.clone()).await else {
            return alone("");
        };
        let best = track.renditions.first();
        let Ok(plan) = plan(row, best, &wanted) else {
            return alone("");
        };
        let Some(first) = plan.tries.first() else {
            return alone("");
        };
        let sources = self.sources_in(Lane::Upgrade);
        let Some(source) = sources.iter().find(|source| source.key() == first.source) else {
            return alone(&first.source);
        };
        let batch_of = |offer: &Offer| {
            source
                .batch_key(&offer.candidate)
                .map(|key| format!("{}:{key}", offer.source))
        };
        let Some(batch) = batch_of(first) else {
            return alone(&first.source);
        };
        let mut batches = vec![(batch, None)];
        if source.spreads() && row.chosen.is_none() {
            let offers: Vec<Offer> = row
                .candidates
                .as_deref()
                .and_then(|offers| serde_json::from_str(offers).ok())
                .unwrap_or_default();
            let rank = first.candidate.quality.as_ref().map(quality_rank);
            for offer in worth_fetching(&offers, &wanted, best) {
                if offer.source != first.source
                    || offer.candidate.quality.as_ref().map(quality_rank) != rank
                {
                    continue;
                }
                let Some(batch) = batch_of(offer) else {
                    continue;
                };
                if batches.iter().any(|(other, _)| *other == batch) {
                    continue;
                }
                let choice = Choice {
                    source: offer.source.clone(),
                    id: offer.candidate.id.clone(),
                    by_person: false,
                };
                batches.push((batch, Some(choice)));
            }
        }
        Options {
            source: first.source.clone(),
            batches,
        }
    }

    /// Records how an upgrade ended, and tidies up after it.
    async fn end(&self, job: Job, ending: &UpgradeEnding) -> sqlx::Result<()> {
        self.board.remove(job.id);
        self.forget_stop(job.id);
        self.store.discard_work_folder(job.id).await;
        match (&ending.error, ending.stopped) {
            (None, _) => {
                tracing::info!(track = %job.track_id, "found better audio for a track");
                if let Some(fetched) = self.fetched.get() {
                    fetched.notify_one();
                }
            }
            (Some(_), true) => tracing::info!(track = %job.track_id, "an upgrade was stopped"),
            (Some(reason), false) => {
                tracing::info!(track = %job.track_id, %reason, "found no better audio for a track");
            }
        }
        jobs::finish_upgrade(&self.db, job.id, ending).await?;
        self.wake_downloads.notify_one();
        Ok(())
    }

    async fn upgrade_track(&self, track_id: Uuid) -> Result<Track, String> {
        store::get_track(&self.db, track_id)
            .await
            .map_err(|error| internal(&error))?
            .ok_or_else(|| "The track is no longer in the library.".to_owned())
    }

    /// Asks every upgrade source at once what it has for the request's
    /// track, and keeps what they offer with the request. Fails, saying
    /// why, if nothing is worth fetching.
    async fn search(&self, job: Job) -> Result<(), String> {
        let track = self.upgrade_track(job.track_id).await?;
        let sources = self.sources_in(Lane::Upgrade);
        if sources.is_empty() {
            return Err(NO_SOURCE.into());
        }
        let wanted = self
            .wanted(track.clone())
            .await
            .map_err(|error| internal(&error))?;
        let found =
            futures_util::future::join_all(sources.iter().map(|source| source.find(&wanted))).await;
        let mut offers = Vec::new();
        let mut problems = Vec::new();
        for (source, found) in sources.iter().zip(found) {
            match found {
                Ok(found) => offers.extend(found.into_iter().map(|candidate| Offer {
                    source: source.key().to_owned(),
                    candidate,
                })),
                Err(error) => problems.push(format!("{}: {error}", source.name())),
            }
        }
        let encoded = serde_json::to_string(&offers).map_err(|error| internal(&error))?;
        jobs::record_candidates(&self.db, job.id, &encoded)
            .await
            .map_err(|error| internal(&error))?;
        if offers.is_empty() && !problems.is_empty() {
            return Err(problems.join(" "));
        }
        if worth_trying(&offers, &wanted, track.renditions.first()).is_empty() {
            return Err(nothing_better(&offers));
        }
        Ok(())
    }

    /// Fetches the copies a searched request plans to try, best first,
    /// until one turns out better than the track's audio, and puts that in
    /// its place.
    async fn download(&self, job: Job, stop: &Stop) -> UpgradeEnding {
        let mut tried = Vec::new();
        let mut replaced = None;
        let result = self
            .download_tries(job, stop, &mut tried, &mut replaced)
            .await;
        let (error, stopped) = match result {
            Ok(()) => (None, false),
            Err(Failure::Stopped) => (Some("Stopped.".to_owned()), true),
            Err(Failure::Because(reason)) => (Some(reason), false),
        };
        UpgradeEnding {
            error,
            tries: (!tried.is_empty()).then(|| serde_json::to_string(&tried).unwrap_or_default()),
            replaced: replaced.and_then(|quality| serde_json::to_string(&quality).ok()),
            stopped,
        }
    }

    async fn download_tries(
        &self,
        job: Job,
        stop: &Stop,
        tried: &mut Vec<Tried>,
        replaced: &mut Option<Quality>,
    ) -> Result<(), Failure> {
        if stop.said() {
            return Err(Failure::Stopped);
        }
        let track = self.upgrade_track(job.track_id).await?;
        let best = track.renditions.first().cloned();
        let row = jobs::upgrade_job(&self.db, job.id)
            .await
            .map_err(|error| internal(&error))?
            .ok_or("The request has gone.")?;
        let sources = self.sources_in(Lane::Upgrade);
        if sources.is_empty() {
            return Err(NO_SOURCE.into());
        }
        let wanted = self
            .wanted(track.clone())
            .await
            .map_err(|error| internal(&error))?;
        let plan = plan(&row, best.as_ref(), &wanted)?;
        let planned = u32::try_from(plan.tries.len()).unwrap_or(u32::MAX);

        let mut reason = String::new();
        for (index, offer) in plan.tries.iter().enumerate() {
            if stop.said() {
                return Err(Failure::Stopped);
            }
            let copy = offer.view();
            let Some(source) = sources.iter().find(|source| source.key() == offer.source) else {
                reason = "The source of that copy is no longer enabled.".into();
                tried.push(Tried {
                    copy,
                    reason: reason.clone(),
                });
                continue;
            };
            let choice = Choice {
                source: offer.source.clone(),
                id: offer.candidate.id.clone(),
                by_person: plan.by_person,
            };
            let encoded = serde_json::to_string(&choice).map_err(|error| internal(&error))?;
            jobs::record_chosen(&self.db, job.id, &encoded)
                .await
                .map_err(|error| internal(&error))?;

            let started = unix_now();
            self.board.set(
                job.id,
                Live {
                    step: Step::Fetching,
                    since: started,
                    copy: Some(copy.clone()),
                    try_number: u32::try_from(index + 1).unwrap_or(u32::MAX),
                    tries_planned: planned,
                    gives_up_at: source.time_limit().map(|limit| {
                        started.saturating_add(i64::try_from(limit.as_secs()).unwrap_or(i64::MAX))
                    }),
                    transfer: None,
                    tried: tried.clone(),
                },
            );
            let folder = self
                .store
                .work_folder(job.id)
                .await
                .map_err(|error| internal(&error))?;
            let report = {
                let board = Arc::clone(&self.board);
                let gives_up = Arc::clone(&self.board);
                let id = job.id;
                Report::new(move |transfer| board.change(id, |live| live.transfer = Some(transfer)))
                    .and_gives_up(move |at| gives_up.change(id, |live| live.gives_up_at = Some(at)))
            };
            let fetched = tokio::select! {
                biased;
                () = stop.heard() => None,
                fetched = source.fetch_reporting(&offer.candidate, &folder, &report) => Some(fetched),
            };
            let file = match fetched {
                None => {
                    source.cancel(&offer.candidate).await;
                    return Err(Failure::Stopped);
                }
                Some(Ok(file)) => file,
                Some(Err(error)) => {
                    reason = give_up(tried, copy, source.name(), &error.to_string());
                    continue;
                }
            };

            self.board.change(job.id, |live| {
                live.step = Step::Checking;
                live.since = unix_now();
                live.transfer = None;
            });
            let reading = file.clone();
            let audio = match tokio::task::spawn_blocking(move || {
                modulo_core::file::read_audio_file(reading)
            })
            .await
            {
                Ok(Ok(audio)) => audio,
                _ => {
                    reason = give_up(tried, copy, source.name(), "what arrived is not audio.");
                    continue;
                }
            };
            let length = i64::try_from(audio.tags.duration.as_millis()).unwrap_or(0);
            // A person's own choice is theirs to make: a live version, say.
            if !plan.by_person
                && let Some(wanted_ms) = wanted.duration_ms
                && !lengths_match(wanted_ms, length)
            {
                reason = give_up(
                    tried,
                    copy,
                    source.name(),
                    "what arrived is not as long as the track.",
                );
                continue;
            }
            if !plan.by_person && !is_better(&file_quality(&audio), best.as_ref()) {
                reason = give_up(
                    tried,
                    copy,
                    source.name(),
                    "what arrived is no better than the audio the track has.",
                );
                continue;
            }

            let kept = self
                .keep_read(job.track_id, source.key(), &offer.candidate, file, &audio)
                .await
                .map_err(|error| internal(&error))?;
            // What was fetched before is not needed any more, nor a copy
            // the server saved into the music folder.
            let removed = store::remove_other_fetched(
                &self.db,
                job.track_id,
                (&kept.provider, &kept.reference),
                self.music.is_some(),
            )
            .await
            .map_err(|error| internal(&error))?;
            for old in removed {
                match (&self.music, old.provider.as_str()) {
                    (Some(music), crate::local::PROVIDER) => {
                        music.remove_saved(&old.provider_ref).await;
                    }
                    _ => self.store.remove(&old.provider_ref).await,
                }
            }
            *replaced = best.as_ref().map(rendition_quality);
            return Ok(());
        }
        Err(Failure::Because(reason))
    }
}
