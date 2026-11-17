//! Playing songs straight from a search: what they are, kept for a while
//! after the search, so that a song tapped can be added to the catalog and
//! played without asking MusicBrainz again; and the rest of a song's album,
//! to play after it.

use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use serde::Serialize;
use sqlx::SqlitePool;
use uuid::Uuid;

use crate::catalog::import::{self, ImportError};
use crate::catalog::store;
use crate::fetch::Wanted;
use crate::musicbrainz::MusicBrainz;
use crate::musicbrainz::model::{Recording, display_credit};
use crate::stream::{StreamKey, StreamResolver};

/// Recordings kept from searches and album lists.
const KEPT_RECORDINGS: usize = 500;
/// How long an album's track list is kept.
const KEEP_ALBUMS_FOR: Duration = Duration::from_secs(60 * 60);
/// Songs of a search got ready to stream before anyone taps them.
pub const WARMED_FROM_SEARCH: usize = 3;

/// A song to play next, which may not be in the catalog yet.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Upcoming {
    pub musicbrainz_id: Uuid,
    pub title: String,
    pub artist: String,
    pub duration_ms: Option<u64>,
}

impl Upcoming {
    fn of(recording: &Recording) -> Self {
        Self {
            musicbrainz_id: recording.id,
            title: recording.title.clone(),
            artist: display_credit(&recording.artist_credit),
            duration_ms: recording.length,
        }
    }
}

/// What to look for to stream a recording.
pub fn wanted(recording: &Recording, album: Option<&str>) -> Wanted {
    Wanted {
        title: recording.title.clone(),
        artist: display_credit(&recording.artist_credit),
        duration_ms: recording
            .length
            .and_then(|length| i64::try_from(length).ok()),
        album: album.map(str::to_owned),
    }
}

#[derive(Default)]
struct Kept {
    recordings: HashMap<Uuid, Recording>,
    order: VecDeque<Uuid>,
    albums: HashMap<Uuid, (Vec<Recording>, Instant)>,
}

/// Recordings and album track lists seen lately.
#[derive(Default)]
pub struct ListenCache {
    kept: Mutex<Kept>,
}

impl ListenCache {
    pub fn new() -> Self {
        Self::default()
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, Kept> {
        self.kept
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Keeps recordings a search or album list found, newest kept longest.
    pub fn remember<'a>(&self, recordings: impl IntoIterator<Item = &'a Recording>) {
        let mut kept = self.lock();
        for recording in recordings {
            if kept
                .recordings
                .insert(recording.id, recording.clone())
                .is_none()
            {
                kept.order.push_back(recording.id);
            }
        }
        while kept.order.len() > KEPT_RECORDINGS {
            if let Some(oldest) = kept.order.pop_front() {
                kept.recordings.remove(&oldest);
            }
        }
    }

    pub fn recording(&self, id: Uuid) -> Option<Recording> {
        self.lock().recordings.get(&id).cloned()
    }

    /// The track list of an album: kept, or asked of MusicBrainz.
    async fn album(
        &self,
        musicbrainz: &MusicBrainz,
        release_group: Uuid,
    ) -> Result<Vec<Recording>, ImportError> {
        if let Some((tracks, at)) = self.lock().albums.get(&release_group)
            && at.elapsed() < KEEP_ALBUMS_FOR
        {
            return Ok(tracks.clone());
        }
        let tracks = import::album_recordings(musicbrainz, release_group).await?;
        self.remember(&tracks);
        self.lock()
            .albums
            .insert(release_group, (tracks.clone(), Instant::now()));
        Ok(tracks)
    }
}

/// The catalog track for a recording, adding it as a song on its own if
/// the catalog does not have it: from what a search found if it can, so
/// without waiting for MusicBrainz.
pub async fn track_for(
    db: &SqlitePool,
    musicbrainz: &MusicBrainz,
    cache: &ListenCache,
    recording: Uuid,
) -> Result<Uuid, ImportError> {
    if let Some(track) = store::track_id_by_recording(db, recording).await? {
        return Ok(track);
    }
    match cache.recording(recording) {
        Some(found) => Ok(import::import_recording(db, &found).await?),
        None => import::import_track(db, musicbrainz, recording).await,
    }
}

/// The songs after `recording` on the album `release_group`, in order. If
/// the album lists the song under another recording, everything on it but
/// songs of the same title. The first is got ready to stream.
pub async fn after(
    musicbrainz: &MusicBrainz,
    cache: &ListenCache,
    streams: &Arc<StreamResolver>,
    recording: Uuid,
    release_group: Uuid,
) -> Result<Vec<Upcoming>, ImportError> {
    let tracks = cache.album(musicbrainz, release_group).await?;
    let title = cache
        .recording(recording)
        .map(|found| found.title.to_lowercase());
    let rest: Vec<&Recording> = match tracks.iter().position(|track| track.id == recording) {
        Some(at) => tracks[at + 1..].iter().collect(),
        None => tracks
            .iter()
            .filter(|track| Some(track.title.to_lowercase()) != title)
            .collect(),
    };
    if let Some(next) = rest.first() {
        streams.warm(StreamKey::Recording(next.id), wanted(next, None));
    }
    Ok(rest.into_iter().map(Upcoming::of).collect())
}
