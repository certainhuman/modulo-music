//! The catalog: the artists, albums and tracks the server knows about.
//!
//! Catalog entries are metadata. The audio available for a track is described
//! by its renditions, which providers add and remove.

pub mod import;
pub(crate) mod resolve;
pub mod store;

use std::cmp::Reverse;

use serde::Serialize;
use uuid::Uuid;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Artist {
    pub id: Uuid,
    pub musicbrainz_id: Option<Uuid>,
    pub name: String,
    pub sort_name: String,
    pub disambiguation: Option<String>,
}

/// One entry in an artist credit such as "A feat. B".
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ArtistCredit {
    pub artist_id: Uuid,
    /// The artist's MusicBrainz ID, when known: what their page is found by.
    pub musicbrainz_id: Option<Uuid>,
    /// The name as credited, which can differ from the artist's own name.
    pub name: String,
    /// Text between this credit and the next, e.g. `" feat. "`.
    pub join_phrase: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Album {
    pub id: Uuid,
    /// MusicBrainz release group.
    pub musicbrainz_id: Option<Uuid>,
    pub title: String,
    /// MusicBrainz primary type: Album, Single, EP, ...
    pub kind: Option<String>,
    /// `YYYY`, `YYYY-MM` or `YYYY-MM-DD`.
    pub first_release_date: Option<String>,
    pub artists: Vec<ArtistCredit>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Track {
    pub id: Uuid,
    /// MusicBrainz recording.
    pub musicbrainz_id: Option<Uuid>,
    pub title: String,
    pub duration_ms: Option<i64>,
    pub artists: Vec<ArtistCredit>,
    /// Available audio, best quality first. Empty when there is none yet.
    pub renditions: Vec<Rendition>,
}

/// One playable version of a track.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Rendition {
    pub id: Uuid,
    /// Which provider supplies it; `local` is a file in the music folder.
    pub provider: String,
    /// flac, mp3, aac, ...
    pub codec: String,
    pub lossless: bool,
    pub bitrate_kbps: Option<u32>,
    pub sample_rate_hz: Option<u32>,
    pub bit_depth: Option<u32>,
    pub channels: Option<u32>,
    pub duration_ms: Option<i64>,
    pub size_bytes: Option<i64>,
    /// Integrated loudness in LUFS (EBU R 128), once measured.
    pub loudness_lufs: Option<f64>,
    /// The highest true peak, in dBTP, once measured.
    pub true_peak_dbtp: Option<f64>,
    /// Whether its levels, for drawing bars that move with the music, have
    /// been worked out: `GET /catalog/tracks/{id}/levels` has them.
    pub levels: bool,
}

impl Rendition {
    /// Orders renditions best first: lossless before lossy, then by
    /// resolution for lossless audio and by bitrate for lossy audio.
    ///
    /// Bitrates are compared across codecs as they are, although a modern
    /// codec sounds better than an older one at the same bitrate.
    pub fn quality_order(&self) -> impl Ord + use<> {
        let resolution = if self.lossless {
            (
                self.bit_depth.unwrap_or(0),
                self.sample_rate_hz.unwrap_or(0),
            )
        } else {
            (0, 0)
        };
        Reverse((self.lossless, resolution, self.bitrate_kbps.unwrap_or(0)))
    }
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct AlbumTrack {
    pub disc: u32,
    pub position: u32,
    #[serde(flatten)]
    pub track: Track,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct AlbumDetail {
    #[serde(flatten)]
    pub album: Album,
    /// The MusicBrainz release (edition) the track list came from.
    pub musicbrainz_release_id: Option<Uuid>,
    pub tracks: Vec<AlbumTrack>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ArtistDetail {
    #[serde(flatten)]
    pub artist: Artist,
    pub albums: Vec<Album>,
}

/// A window into a list.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Page {
    pub limit: u32,
    pub offset: u32,
}
