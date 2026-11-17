//! The parts of MusicBrainz's JSON responses that Modulo reads.
//!
//! MusicBrainz sends far more fields than these; unknown ones are ignored.

use serde::{Deserialize, Deserializer};
use uuid::Uuid;

/// MusicBrainz uses `""` for "no value" in several text fields.
fn empty_as_none<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Option<String>, D::Error> {
    let value = Option::<String>::deserialize(deserializer)?;
    Ok(value.filter(|text| !text.is_empty()))
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub struct Artist {
    pub id: Uuid,
    pub name: String,
    pub sort_name: String,
    #[serde(default, deserialize_with = "empty_as_none")]
    pub disambiguation: Option<String>,
    /// Person, Group, Orchestra, ...
    #[serde(default, rename = "type")]
    pub kind: Option<String>,
    #[serde(default)]
    pub country: Option<String>,
    /// Search relevance from 0 to 100. Only present in search results.
    #[serde(default)]
    pub score: Option<u8>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct ArtistCredit {
    /// The name as credited, which can differ from the artist's own name.
    pub name: String,
    #[serde(default)]
    pub joinphrase: String,
    pub artist: Artist,
}

/// Renders a credit list the way it is printed, e.g. "A feat. B".
pub fn display_credit(credits: &[ArtistCredit]) -> String {
    credits
        .iter()
        .flat_map(|credit| [credit.name.as_str(), credit.joinphrase.as_str()])
        .collect()
}

/// An album in the abstract, across all of its editions.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub struct ReleaseGroup {
    pub id: Uuid,
    pub title: String,
    /// Album, Single, EP, ...
    #[serde(default)]
    pub primary_type: Option<String>,
    #[serde(default, deserialize_with = "empty_as_none")]
    pub first_release_date: Option<String>,
    #[serde(default)]
    pub artist_credit: Vec<ArtistCredit>,
    #[serde(default)]
    pub score: Option<u8>,
    /// How many editions the release group has. Only present in search
    /// results, where it serves as a rough measure of how well known it is.
    #[serde(default, rename = "count")]
    pub release_count: Option<u32>,
    /// Compilation, Live, Remix, ... Empty for a studio album.
    #[serde(default)]
    pub secondary_types: Vec<String>,
}

/// One edition of a release group, as listed when browsing: enough to choose
/// between editions, without the track list.
#[derive(Debug, Clone, Deserialize)]
pub struct ReleaseSummary {
    pub id: Uuid,
    /// Official, Promotion, Bootleg, ...
    #[serde(default)]
    pub status: Option<String>,
    #[serde(default, deserialize_with = "empty_as_none")]
    pub date: Option<String>,
    #[serde(default)]
    pub media: Vec<MediumSummary>,
}

impl ReleaseSummary {
    pub fn track_count(&self) -> u32 {
        self.media.iter().map(|medium| medium.track_count).sum()
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub struct MediumSummary {
    pub track_count: u32,
}

/// One edition with its full track list.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub struct Release {
    pub id: Uuid,
    pub release_group: ReleaseGroup,
    #[serde(default)]
    pub artist_credit: Vec<ArtistCredit>,
    #[serde(default)]
    pub media: Vec<Medium>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct Medium {
    /// Disc number, starting at 1.
    pub position: u32,
    #[serde(default)]
    pub tracks: Vec<MediumTrack>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct MediumTrack {
    /// Position on the disc, starting at 1.
    pub position: u32,
    /// Length of this track on this edition, in milliseconds.
    #[serde(default)]
    pub length: Option<u64>,
    pub recording: Recording,
}

/// A distinct piece of recorded audio, which can appear on many releases.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub struct Recording {
    pub id: Uuid,
    pub title: String,
    /// Milliseconds.
    #[serde(default)]
    pub length: Option<u64>,
    #[serde(default)]
    pub artist_credit: Vec<ArtistCredit>,
    #[serde(default, deserialize_with = "empty_as_none")]
    pub first_release_date: Option<String>,
    /// Releases the recording appears on. Only present in search results.
    #[serde(default)]
    pub releases: Vec<RecordingRelease>,
    #[serde(default)]
    pub score: Option<u8>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub struct RecordingRelease {
    pub title: String,
    /// Official, Promotion, Bootleg, ...
    #[serde(default)]
    pub status: Option<String>,
    #[serde(default, deserialize_with = "empty_as_none")]
    pub date: Option<String>,
    #[serde(default)]
    pub release_group: Option<RecordingReleaseGroup>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub struct RecordingReleaseGroup {
    pub id: Uuid,
    #[serde(default)]
    pub title: Option<String>,
    /// Album, Single, EP, ...
    #[serde(default)]
    pub primary_type: Option<String>,
    /// Compilation, Live, Soundtrack, ... Empty for a plain studio release.
    #[serde(default)]
    pub secondary_types: Option<Vec<String>>,
}

#[derive(Debug, Deserialize)]
pub(super) struct ArtistSearch {
    pub artists: Vec<Artist>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub(super) struct ReleaseGroupSearch {
    /// How many matched in all, of which this answer holds one page.
    #[serde(default)]
    pub count: u32,
    pub release_groups: Vec<ReleaseGroup>,
}

#[derive(Debug, Deserialize)]
pub(super) struct RecordingSearch {
    /// How many matched in all, of which this answer holds one page.
    #[serde(default)]
    pub count: u32,
    pub recordings: Vec<Recording>,
}

#[derive(Debug, Deserialize)]
pub(super) struct ReleaseBrowse {
    pub releases: Vec<ReleaseSummary>,
}
