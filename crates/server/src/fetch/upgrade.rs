//! Finding better audio for a track than it has: the upgrade queue.
//!
//! Every enabled upgrade source is asked what it has. What it offers is
//! kept with the request, so people can see it while the server works. The
//! server takes the best offer that is about as long as the track and
//! better than its best audio, fetches it, and checks the file itself: if it
//! turns out not to be better after all, or not as long as the track, it is
//! thrown away and the next offer is tried, up to three.
//!
//! Someone can also choose an offer themselves, which is then fetched and
//! kept even if the server would not have ranked it best, or it is not as
//! long as the track.
//!
//! Once better audio has arrived, audio fetched for the track before is
//! deleted. Files in the music folder are never touched.

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use uuid::Uuid;

use super::jobs::{self, Job};
use super::{Candidate, Fetcher, Lane, Quality, Wanted, lengths_match};
use crate::catalog::store;
use crate::catalog::{Rendition, Track};

/// How many offers are fetched before the server gives up on a request.
const MOST_TRIES: usize = 3;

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
/// and as long as the track when the source says how long they are.
fn worth_trying<'a>(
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
        .collect();
    // Stable, so among equals each source's own order stands.
    worth
        .sort_by_key(|offer| std::cmp::Reverse(offer.candidate.quality.as_ref().map(quality_rank)));
    worth.truncate(MOST_TRIES);
    worth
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

    /// Works on the upgrade that has waited longest. Returns `false` if
    /// none was waiting.
    pub async fn run_next_upgrade(&self) -> sqlx::Result<bool> {
        if !self.can_upgrade() {
            return Ok(false);
        }
        let Some(job) = jobs::claim_next(&self.db, Lane::Upgrade).await? else {
            return Ok(false);
        };
        let outcome = self.upgrade(job).await;
        self.store.discard_work_folder(job.id).await;
        match &outcome {
            Ok(()) => {
                tracing::info!(track = %job.track_id, "found better audio for a track");
                if let Some(fetched) = self.fetched.get() {
                    fetched.notify_one();
                }
            }
            Err(reason) => {
                tracing::info!(track = %job.track_id, %reason, "found no better audio for a track");
            }
        }
        jobs::finish(&self.db, job.id, outcome.as_ref().err().map(String::as_str)).await?;
        Ok(true)
    }

    async fn upgrade(&self, job: Job) -> Result<(), String> {
        let internal = |error: &dyn std::fmt::Display| {
            tracing::error!(%error, "internal error while upgrading audio");
            "The server ran into a problem of its own.".to_owned()
        };
        let track: Track = store::get_track(&self.db, job.track_id)
            .await
            .map_err(|error| internal(&error))?
            .ok_or("The track is no longer in the library.")?;
        let best = track.renditions.first().cloned();
        let row = jobs::upgrade_job(&self.db, job.id)
            .await
            .map_err(|error| internal(&error))?
            .ok_or("The request has gone.")?;
        let sources = self.sources_in(Lane::Upgrade);
        if sources.is_empty() {
            return Err("No source of better audio is set up on the server.".into());
        }
        let wanted = self
            .wanted(track.clone())
            .await
            .map_err(|error| internal(&error))?;

        let chosen: Option<Choice> = row
            .chosen
            .as_deref()
            .and_then(|chosen| serde_json::from_str(chosen).ok());
        let offers: Vec<Offer> = match (&chosen, &row.candidates) {
            // Asked before, as when someone chose an offer or the server
            // restarted part-way: the same offers stand.
            (Some(_), Some(saved)) => serde_json::from_str(saved).unwrap_or_default(),
            _ => {
                let mut offers = Vec::new();
                let mut problems = Vec::new();
                for source in &sources {
                    match source.find(&wanted).await {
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
                offers
            }
        };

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
                    worth_trying(&offers, &wanted, best.as_ref())
                        .into_iter()
                        .filter(|other| !std::ptr::eq(*other, offer)),
                )
                .take(MOST_TRIES)
                .collect(),
            None => worth_trying(&offers, &wanted, best.as_ref()),
        };
        if tries.is_empty() {
            return Err(if offers.is_empty() {
                "Nothing was found for this track.".into()
            } else {
                "Nothing found is better than the audio the track has.".into()
            });
        }

        let mut reason = String::new();
        for offer in tries {
            let Some(source) = sources.iter().find(|source| source.key() == offer.source) else {
                reason = "The source of that copy is no longer enabled.".into();
                continue;
            };
            let choice = Choice {
                source: offer.source.clone(),
                id: offer.candidate.id.clone(),
                by_person,
            };
            let encoded = serde_json::to_string(&choice).map_err(|error| internal(&error))?;
            jobs::record_chosen(&self.db, job.id, &encoded)
                .await
                .map_err(|error| internal(&error))?;

            let folder = self
                .store
                .work_folder(job.id)
                .await
                .map_err(|error| internal(&error))?;
            let file = match source.fetch(&offer.candidate, &folder).await {
                Ok(file) => file,
                Err(error) => {
                    reason = format!("{}: {error}", source.name());
                    continue;
                }
            };
            let reading = file.clone();
            let audio = match tokio::task::spawn_blocking(move || {
                modulo_core::file::read_audio_file(reading)
            })
            .await
            {
                Ok(Ok(audio)) => audio,
                _ => {
                    reason = format!("{}: what arrived is not audio.", source.name());
                    continue;
                }
            };
            let length = i64::try_from(audio.tags.duration.as_millis()).unwrap_or(0);
            // A person's own choice is theirs to make: a live version, say.
            if !by_person
                && let Some(wanted_ms) = wanted.duration_ms
                && !lengths_match(wanted_ms, length)
            {
                reason = format!(
                    "{}: what arrived is not as long as the track.",
                    source.name()
                );
                continue;
            }
            if !by_person && !is_better(&file_quality(&audio), best.as_ref()) {
                reason = format!(
                    "{}: what arrived is no better than the audio the track has.",
                    source.name()
                );
                continue;
            }

            let kept = self
                .keep_read(job.track_id, source.key(), &offer.candidate, file, &audio)
                .await
                .map_err(|error| internal(&error))?;
            // What was fetched before is not needed any more, nor a copy
            // the server saved into the music folder.
            let replaced = store::remove_other_fetched(
                &self.db,
                job.track_id,
                (&kept.provider, &kept.reference),
                self.music.is_some(),
            )
            .await
            .map_err(|error| internal(&error))?;
            for old in replaced {
                match (&self.music, old.provider.as_str()) {
                    (Some(music), crate::local::PROVIDER) => {
                        music.remove_saved(&old.provider_ref).await;
                    }
                    _ => self.store.remove(&old.provider_ref).await,
                }
            }
            return Ok(());
        }
        Err(reason)
    }
}
