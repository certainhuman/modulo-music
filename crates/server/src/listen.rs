//! Playing songs straight from a search: what they are, kept for a while
//! after the search, so that a song tapped can be added to the catalog and
//! played without asking MusicBrainz again; the rest of a song's album, to
//! play after it; and albums as adding them would bring them in, to look at
//! and play without adding them.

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
use crate::musicbrainz::model::{Credit, Recording, Release, credits, display_credit};
use crate::stream::{StreamKey, StreamResolver};

/// Recordings kept from searches, album lists and radio: radio brings in
/// many, and one forgotten before it plays costs a MusicBrainz lookup.
const KEPT_RECORDINGS: usize = 2000;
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
    /// Each artist credited, to open their page by.
    pub artists: Vec<Credit>,
    pub duration_ms: Option<u64>,
}

impl Upcoming {
    pub(crate) fn of(recording: &Recording) -> Self {
        Self {
            musicbrainz_id: recording.id,
            title: recording.title.clone(),
            artist: display_credit(&recording.artist_credit),
            artists: credits(&recording.artist_credit),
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
    /// The edition of each album looked at, by release group.
    albums: HashMap<Uuid, (Release, Instant)>,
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

    /// The edition of an album that adding it brings in: kept, or asked of
    /// MusicBrainz. Its recordings are remembered, to be added without
    /// asking again when they play.
    async fn album(
        &self,
        musicbrainz: &MusicBrainz,
        release_group: Uuid,
    ) -> Result<Release, ImportError> {
        if let Some((release, at)) = self.lock().albums.get(&release_group)
            && at.elapsed() < KEEP_ALBUMS_FOR
        {
            return Ok(release.clone());
        }
        let release = import::chosen_release(musicbrainz, release_group).await?;
        self.remember(&import::recordings_of(&release));
        let mut kept = self.lock();
        kept.albums
            .retain(|_, (_, at)| at.elapsed() < KEEP_ALBUMS_FOR);
        kept.albums
            .insert(release_group, (release.clone(), Instant::now()));
        Ok(release)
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
    let release = cache.album(musicbrainz, release_group).await?;
    let tracks = import::recordings_of(&release);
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
        streams.warm(
            StreamKey::Recording(next.id),
            wanted(next, Some(&release.release_group.title)),
        );
    }
    Ok(rest.into_iter().map(Upcoming::of).collect())
}

/// An album as adding it would bring it in, without adding it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct AlbumPreview {
    /// MusicBrainz release group; pass it to `POST /catalog/albums` to add
    /// the album.
    pub musicbrainz_id: Uuid,
    pub title: String,
    pub artist: String,
    /// Each artist credited, to open their page by.
    pub artists: Vec<Credit>,
    /// Album, Single, EP, ...
    pub kind: Option<String>,
    pub first_release_date: Option<String>,
    /// The album's ID in the catalog, if it has been added already.
    pub catalog_id: Option<Uuid>,
    pub tracks: Vec<PreviewTrack>,
}

/// One track of an album looked at without adding it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct PreviewTrack {
    /// MusicBrainz recording. It streams at `/listen/{recording}/stream`,
    /// which adds it as a song on its own.
    pub musicbrainz_id: Uuid,
    pub title: String,
    pub artist: String,
    pub artists: Vec<Credit>,
    /// On this edition, or the recording's own.
    pub duration_ms: Option<u64>,
    /// Disc and place on it, counted from 1.
    pub disc: u32,
    pub position: u32,
}

/// The album `release_group` as adding it would bring it in: the same
/// edition, with its tracks. Nothing is added. The first track is got
/// ready to stream, being the likeliest to be played.
pub async fn preview(
    db: &SqlitePool,
    musicbrainz: &MusicBrainz,
    cache: &ListenCache,
    streams: &Arc<StreamResolver>,
    release_group: Uuid,
) -> Result<AlbumPreview, ImportError> {
    let release = cache.album(musicbrainz, release_group).await?;
    let group = &release.release_group;
    if let Some(first) = import::recordings_of(&release).first() {
        streams.warm(
            StreamKey::Recording(first.id),
            wanted(first, Some(&group.title)),
        );
    }
    let catalog_id = store::albums_by_musicbrainz_id(db, &[release_group])
        .await?
        .get(&release_group)
        .copied();
    let credited = if group.artist_credit.is_empty() {
        &release.artist_credit
    } else {
        &group.artist_credit
    };
    let artist = display_credit(credited);
    let artists = credits(credited);
    Ok(AlbumPreview {
        musicbrainz_id: release_group,
        title: group.title.clone(),
        artist,
        artists,
        kind: group.primary_type.clone(),
        first_release_date: group.first_release_date.clone(),
        catalog_id,
        tracks: release
            .media
            .iter()
            .flat_map(|medium| {
                medium.tracks.iter().map(|track| PreviewTrack {
                    musicbrainz_id: track.recording.id,
                    title: track.recording.title.clone(),
                    artist: display_credit(&track.recording.artist_credit),
                    artists: credits(&track.recording.artist_credit),
                    duration_ms: track.length.or(track.recording.length),
                    disc: medium.position,
                    position: track.position,
                })
            })
            .collect(),
    })
}
