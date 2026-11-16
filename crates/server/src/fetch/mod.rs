//! Fetching audio for tracks the catalog knows but the server cannot play.
//!
//! A request is queued per track and worked through one at a time in the
//! background. For each, every configured [`Source`] is asked in turn what it
//! has that might be the track; the best match is fetched into the server's
//! audio folder and recorded as a rendition, after which the track plays
//! like any other.

pub mod jobs;
pub mod ytdlp;

use std::future::Future;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::Arc;
use std::time::Duration;

use modulo_core::file::read_audio_file;
use sqlx::SqlitePool;
use tokio::sync::Notify;
use uuid::Uuid;

use crate::catalog::store::{self, RenditionInput};
use crate::storage::AudioStore;
use jobs::Job;

/// A future that can be returned from a trait method and held as `dyn`.
pub type BoxFuture<'a, T> = Pin<Box<dyn Future<Output = T> + Send + 'a>>;

/// How far a candidate's length may be from the track's and still be taken
/// for it: this much, or [`DURATION_TOLERANCE_SHARE`] of the track's length
/// if that is more. Uploads of the same recording differ by a second or two
/// of silence; another version of the song, by much more.
const DURATION_TOLERANCE: Duration = Duration::from_secs(4);
const DURATION_TOLERANCE_SHARE: f64 = 0.02;
/// How long to wait before looking at the queue again after it could not be
/// read.
const PAUSE_AFTER_TROUBLE: Duration = Duration::from_secs(10);

/// The track audio is wanted for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Wanted {
    pub title: String,
    /// As credited, e.g. "A feat. B".
    pub artist: String,
    pub duration_ms: Option<i64>,
}

/// Something a source has that might be the wanted track.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Candidate {
    /// The source's own ID for it.
    pub id: String,
    pub title: String,
    pub duration_ms: Option<i64>,
}

/// Why a source could not help, in words fit to show a person.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[error("{0}")]
pub struct SourceError(pub String);

/// Somewhere audio can be fetched from.
pub trait Source: Send + Sync {
    /// The provider its renditions are recorded under, and the name of its
    /// folder in the audio store.
    fn key(&self) -> &'static str;

    /// What to call it when talking to people.
    fn name(&self) -> &'static str;

    /// What the source has that might be the wanted track, most likely
    /// first.
    fn find<'a>(&'a self, wanted: &'a Wanted)
    -> BoxFuture<'a, Result<Vec<Candidate>, SourceError>>;

    /// Fetches a candidate's audio into the empty folder `into` and returns
    /// the file.
    fn fetch<'a>(
        &'a self,
        candidate: &'a Candidate,
        into: &'a Path,
    ) -> BoxFuture<'a, Result<PathBuf, SourceError>>;
}

/// Picks the candidate to fetch for a track, if any is close enough.
///
/// When the track's length is known, a candidate must be about as long (see
/// [`DURATION_TOLERANCE`]): that tells the album version from the live one,
/// the radio edit and the ten-hour loop. Among those, one whose title has
/// all the words of the track's title is preferred, and otherwise the
/// source's own order decides.
///
/// When the length is not known the title is all there is to go on, so it
/// must match.
pub fn choose<'a>(wanted: &Wanted, candidates: &'a [Candidate]) -> Option<&'a Candidate> {
    let wanted_words: Vec<String> = words(&wanted.title).collect();
    let title_fits = |candidate: &&Candidate| {
        let theirs: Vec<String> = words(&candidate.title).collect();
        !wanted_words.is_empty() && wanted_words.iter().all(|word| theirs.contains(word))
    };

    let Some(wanted_ms) = wanted.duration_ms else {
        return candidates.iter().find(title_fits);
    };
    let tolerance_ms = (DURATION_TOLERANCE.as_millis() as f64)
        .max(wanted_ms as f64 * DURATION_TOLERANCE_SHARE) as i64;
    let as_long = |candidate: &&Candidate| {
        candidate
            .duration_ms
            .is_some_and(|theirs| (theirs - wanted_ms).abs() <= tolerance_ms)
    };
    candidates
        .iter()
        .filter(as_long)
        .find(title_fits)
        .or_else(|| candidates.iter().find(as_long))
}

/// The words of a title, lower-cased, without punctuation.
fn words(text: &str) -> impl Iterator<Item = String> + '_ {
    text.split(|character: char| !character.is_alphanumeric())
        .filter(|word| !word.is_empty())
        .map(str::to_lowercase)
}

/// Queues requests for audio and works through them in the background.
pub struct Fetcher {
    db: SqlitePool,
    store: Arc<AudioStore>,
    sources: Vec<Arc<dyn Source>>,
    /// Signalled when something is queued.
    wake: Notify,
}

impl Fetcher {
    /// `sources` are tried in the order given.
    pub fn new(db: SqlitePool, store: Arc<AudioStore>, sources: Vec<Arc<dyn Source>>) -> Self {
        Self {
            db,
            store,
            sources,
            wake: Notify::new(),
        }
    }

    /// Starts working through the queue in the background, beginning with
    /// whatever was left unfinished when the server last stopped.
    pub fn start(self: &Arc<Self>) {
        let fetcher = Arc::clone(self);
        tokio::spawn(async move {
            match jobs::requeue_interrupted(&fetcher.db).await {
                Ok(0) => {}
                Ok(requeued) => tracing::info!(requeued, "resuming interrupted fetches"),
                Err(error) => tracing::error!(%error, "could not resume interrupted fetches"),
            }
            loop {
                match fetcher.run_next().await {
                    Ok(true) => {}
                    Ok(false) => fetcher.wake.notified().await,
                    Err(error) => {
                        tracing::error!(%error, "could not read the fetch queue");
                        tokio::time::sleep(PAUSE_AFTER_TROUBLE).await;
                    }
                }
            }
        });
    }

    /// Queues a request for each track of the album that has no audio.
    /// Returns how many were queued.
    pub async fn request_album(
        &self,
        album_id: Uuid,
        requested_by: Option<Uuid>,
    ) -> sqlx::Result<u32> {
        let queued = jobs::enqueue_album(&self.db, album_id, requested_by).await?;
        if queued > 0 {
            self.wake.notify_one();
        }
        Ok(queued)
    }

    /// Works on the request that has waited longest. Returns `false` if
    /// none was waiting.
    ///
    /// [`Self::start`] calls this in a loop. It is public so that tests can
    /// work through a queue step by step.
    pub async fn run_next(&self) -> sqlx::Result<bool> {
        let Some(job) = jobs::claim_next(&self.db).await? else {
            return Ok(false);
        };
        let outcome = self.fetch(job).await;
        self.store.discard_work_folder(job.id).await;
        match &outcome {
            Ok(()) => tracing::info!(track = %job.track_id, "fetched audio for a track"),
            Err(reason) => {
                tracing::warn!(track = %job.track_id, %reason, "could not fetch audio for a track");
            }
        }
        jobs::finish(&self.db, job.id, outcome.as_ref().err().map(String::as_str)).await?;
        Ok(true)
    }

    /// Finds and stores audio for the job's track. The error is for people.
    async fn fetch(&self, job: Job) -> Result<(), String> {
        let internal = |error: &dyn std::fmt::Display| {
            tracing::error!(%error, "internal error while fetching audio");
            "The server ran into a problem of its own.".to_owned()
        };

        let track = store::get_track(&self.db, job.track_id)
            .await
            .map_err(|error| internal(&error))?
            .ok_or("The track is no longer in the library.")?;
        if !track.renditions.is_empty() {
            // Audio turned up some other way while the request waited.
            return Ok(());
        }
        let wanted = Wanted {
            artist: track
                .artists
                .iter()
                .flat_map(|credit| [credit.name.as_str(), credit.join_phrase.as_str()])
                .collect(),
            title: track.title,
            duration_ms: track.duration_ms,
        };

        // The reason given is the last source's: with several, the one tried
        // last is the one of last resort.
        let mut reason = "No source of audio is set up on the server.".to_owned();
        for source in &self.sources {
            let candidates = match source.find(&wanted).await {
                Ok(candidates) => candidates,
                Err(error) => {
                    reason = format!("{}: {error}", source.name());
                    continue;
                }
            };
            let Some(candidate) = choose(&wanted, &candidates) else {
                reason = format!("Nothing on {} matches this track.", source.name());
                continue;
            };

            let folder = self
                .store
                .work_folder(job.id)
                .await
                .map_err(|error| internal(&error))?;
            let file = match source.fetch(candidate, &folder).await {
                Ok(file) => file,
                Err(error) => {
                    reason = format!("{}: {error}", source.name());
                    continue;
                }
            };
            return self
                .keep(job.track_id, source.key(), candidate, file)
                .await
                .map_err(|error| internal(&error));
        }
        Err(reason)
    }

    /// Moves a fetched file into the audio store and records it as a
    /// rendition of the track.
    async fn keep(
        &self,
        track_id: Uuid,
        provider: &str,
        candidate: &Candidate,
        file: PathBuf,
    ) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
        // Read before it is moved: a file that is not audio after all is
        // left in the work folder, to be thrown away with it.
        let reading = file.clone();
        let audio = tokio::task::spawn_blocking(move || read_audio_file(reading)).await??;
        let size_bytes = tokio::fs::metadata(&file)
            .await
            .ok()
            .and_then(|metadata| i64::try_from(metadata.len()).ok());
        let reference = self.store.adopt(&file, provider).await?;

        let format = &audio.format;
        let duration_ms = i64::try_from(audio.tags.duration.as_millis())
            .ok()
            .filter(|&duration| duration > 0);
        let mut connection = self.db.acquire().await?;
        store::upsert_rendition(
            &mut connection,
            &RenditionInput {
                track_id,
                provider,
                provider_ref: &reference,
                origin: Some(&candidate.id),
                codec: format.codec.as_str(),
                lossless: format.codec.is_lossless(),
                bitrate_kbps: format.bitrate_kbps,
                sample_rate_hz: format.sample_rate_hz,
                bit_depth: format.bit_depth.map(u32::from),
                channels: format.channels.map(u32::from),
                duration_ms,
                size_bytes,
                modified_at: None,
            },
        )
        .await?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn wanted(title: &str, seconds: Option<i64>) -> Wanted {
        Wanted {
            title: title.to_owned(),
            artist: "Radiohead".to_owned(),
            duration_ms: seconds.map(|seconds| seconds * 1000),
        }
    }

    fn candidate(id: &str, title: &str, seconds: Option<i64>) -> Candidate {
        Candidate {
            id: id.to_owned(),
            title: title.to_owned(),
            duration_ms: seconds.map(|seconds| seconds * 1000),
        }
    }

    fn chosen(wanted: &Wanted, candidates: &[Candidate]) -> Option<String> {
        choose(wanted, candidates).map(|candidate| candidate.id.clone())
    }

    #[test]
    fn the_candidate_of_the_right_length_is_chosen_over_other_versions() {
        let candidates = [
            candidate("live", "Karma Police (Live at Glastonbury)", Some(301)),
            candidate("album", "Karma Police", Some(264)),
            candidate("cover", "Karma Police", Some(215)),
        ];

        assert_eq!(
            chosen(&wanted("Karma Police", Some(262)), &candidates).as_deref(),
            Some("album")
        );
    }

    #[test]
    fn nothing_is_chosen_when_nothing_is_about_as_long() {
        let candidates = [
            candidate("live", "Karma Police", Some(301)),
            candidate("edit", "Karma Police", Some(250)),
            candidate("unknown", "Karma Police", None),
        ];

        assert_eq!(
            chosen(&wanted("Karma Police", Some(262)), &candidates),
            None
        );
    }

    #[test]
    fn a_long_track_is_allowed_proportionally_more_slack() {
        let symphony = wanted("Symphony", Some(1200));

        // Two percent of twenty minutes is 24 seconds.
        assert!(chosen(&symphony, &[candidate("a", "Symphony", Some(1220))]).is_some());
        assert!(chosen(&symphony, &[candidate("a", "Symphony", Some(1230))]).is_none());
    }

    #[test]
    fn among_candidates_of_the_right_length_a_matching_title_wins() {
        let candidates = [
            candidate("other", "Paranoid Android", Some(262)),
            candidate("right", "Karma Police (Remastered)", Some(263)),
        ];

        assert_eq!(
            chosen(&wanted("Karma Police", Some(262)), &candidates).as_deref(),
            Some("right")
        );
    }

    #[test]
    fn a_title_written_differently_still_matches_on_length() {
        // The catalog names the hidden track; the upload does not.
        let candidates = [candidate("only", "Motion Picture Soundtrack", Some(420))];

        assert_eq!(
            chosen(
                &wanted("Motion Picture Soundtrack / [untitled]", Some(419)),
                &candidates
            )
            .as_deref(),
            Some("only")
        );
    }

    #[test]
    fn without_a_known_length_the_title_must_match() {
        let candidates = [
            candidate("other", "Paranoid Android", Some(262)),
            candidate("right", "karma police!", Some(500)),
        ];

        assert_eq!(
            chosen(&wanted("Karma Police", None), &candidates).as_deref(),
            Some("right")
        );
        assert_eq!(chosen(&wanted("Airbag", None), &candidates), None);
        // A title with no words in it matches nothing rather than everything.
        assert_eq!(chosen(&wanted("( )", None), &candidates), None);
    }
}
