//! The parts of MusicBrainz's JSON responses that Modulo reads.
//!
//! MusicBrainz sends far more fields than these; unknown ones are ignored.

use serde::{Deserialize, Deserializer, Serialize};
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
    /// Known only in part, as from ListenBrainz, which gives no sort name or
    /// disambiguation: the catalog adds such an artist when it lacks them,
    /// but does not overwrite what it already knows with this.
    #[serde(skip)]
    pub provisional: bool,
}

#[derive(Debug, Clone, Deserialize)]
pub struct ArtistCredit {
    /// The name as credited, which can differ from the artist's own name.
    pub name: String,
    #[serde(default)]
    pub joinphrase: String,
    pub artist: Artist,
}

/// A credit as the API shows one for music that may not be in the catalog:
/// the artist's MusicBrainz ID is what their page is found by.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Credit {
    pub musicbrainz_id: Uuid,
    /// The name as credited.
    pub name: String,
    pub join_phrase: String,
}

/// `credits` as the API shows them.
pub fn credits(credits: &[ArtistCredit]) -> Vec<Credit> {
    credits
        .iter()
        .map(|credit| Credit {
            musicbrainz_id: credit.artist.id,
            name: credit.name.clone(),
            join_phrase: credit.joinphrase.clone(),
        })
        .collect()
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

/// An artist's release groups, a page at a time.
#[derive(Debug, Deserialize)]
pub(super) struct ReleaseGroupBrowse {
    #[serde(rename = "release-group-count", default)]
    pub count: u32,
    #[serde(rename = "release-groups", default)]
    pub items: Vec<ReleaseGroup>,
}

/// One edition of a release group, as listed when browsing: enough to choose
/// between editions, without the track list.
#[derive(Debug, Clone, Deserialize)]
pub struct ReleaseSummary {
    pub id: Uuid,
    /// The edition's own title, which may say what it is, as "Black Hole
    /// Superette Instrumentals" does.
    #[serde(default)]
    pub title: String,
    /// What tells it from the album's other editions, such as "clean".
    #[serde(default, deserialize_with = "empty_as_none")]
    pub disambiguation: Option<String>,
    /// Official, Promotion, Bootleg, ...
    #[serde(default)]
    pub status: Option<String>,
    #[serde(default, deserialize_with = "empty_as_none")]
    pub date: Option<String>,
    #[serde(default)]
    pub media: Vec<MediumSummary>,
    /// Who the edition is credited to, which can differ from the album's
    /// credit, as for a reissue under the artist's later name.
    #[serde(default, rename = "artist-credit")]
    pub artist_credit: Vec<ArtistCredit>,
    /// The album it is an edition of, with the album's own credit.
    #[serde(default, rename = "release-group")]
    pub release_group: Option<ReleaseGroup>,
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

/// One artist looked up on their own, with what MusicBrainz links them to.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub struct ArtistLookup {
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
    #[serde(default)]
    pub life_span: Option<LifeSpan>,
    /// Links to other sites, with `inc=url-rels`.
    #[serde(default)]
    pub relations: Vec<Relation>,
}

impl ArtistLookup {
    /// The artist's Wikidata entity, such as `Q44190`, if MusicBrainz links
    /// to one.
    pub fn wikidata(&self) -> Option<&str> {
        self.relations
            .iter()
            .filter(|relation| relation.kind == "wikidata")
            .filter_map(|relation| relation.url.as_ref())
            .filter_map(|url| url.resource.trim_end_matches('/').rsplit('/').next())
            .find(|entity| {
                entity.len() > 1
                    && entity.starts_with('Q')
                    && entity[1..].chars().all(|c| c.is_ascii_digit())
            })
    }

    /// The artist's Wikipedia articles MusicBrainz links to, as addresses,
    /// the English one first.
    pub fn wikipedia(&self) -> Vec<&str> {
        let mut articles: Vec<&str> = self
            .relations
            .iter()
            .filter(|relation| relation.kind == "wikipedia")
            .filter_map(|relation| relation.url.as_ref())
            .map(|url| url.resource.as_str())
            .collect();
        articles.sort_by_key(|article| !article.contains("//en.wikipedia.org/"));
        articles
    }
}

/// When an artist was born or formed, and died or split up.
#[derive(Debug, Clone, Default, Deserialize)]
pub struct LifeSpan {
    #[serde(default, deserialize_with = "empty_as_none")]
    pub begin: Option<String>,
    #[serde(default, deserialize_with = "empty_as_none")]
    pub end: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct Relation {
    /// Such as `wikidata` or `official homepage`.
    #[serde(rename = "type")]
    pub kind: String,
    #[serde(default)]
    pub url: Option<RelationUrl>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct RelationUrl {
    pub resource: String,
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
    /// Releases the recording appears on: in search results and lookups,
    /// and the edition itself for a recording of an edition's track list.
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
