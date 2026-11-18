//! Artists' pages: who they are and everything they have released, from
//! MusicBrainz, with what the catalog has of it marked, and their songs most
//! played on this server.
//!
//! What MusicBrainz says is kept for an hour: an artist's page is often
//! opened several times in a row, and it costs two or more of MusicBrainz's
//! one-a-second requests.

use std::collections::HashMap;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use serde::Serialize;
use sqlx::SqlitePool;
use uuid::Uuid;

use crate::catalog::store;
use crate::collections::{self, ListedTrack};
use crate::library;
use crate::musicbrainz::model::{ArtistLookup, ReleaseGroup};
use crate::musicbrainz::{self, MusicBrainz};

/// How long what MusicBrainz said about an artist is kept.
const KEEP_FOR: Duration = Duration::from_secs(60 * 60);
/// The most releases listed: past this, an artist's page is long enough.
const MOST_RELEASES: u32 = 300;
/// Songs shown as most played here.
const POPULAR: u32 = 10;

#[derive(Debug, thiserror::Error)]
pub enum PageError {
    #[error(transparent)]
    MusicBrainz(#[from] musicbrainz::Error),
    #[error(transparent)]
    Database(#[from] sqlx::Error),
}

/// An artist's page.
#[derive(Debug, Clone, Serialize)]
pub struct ArtistPage {
    pub musicbrainz_id: Uuid,
    pub name: String,
    pub sort_name: String,
    pub disambiguation: Option<String>,
    /// Person, Group, Orchestra, ...
    pub kind: Option<String>,
    pub country: Option<String>,
    /// When they were born or formed, and died or split up, as MusicBrainz
    /// gives dates: `YYYY`, `YYYY-MM` or `YYYY-MM-DD`.
    pub begin: Option<String>,
    pub end: Option<String>,
    /// The artist's ID in the catalog, if it has them.
    pub catalog_id: Option<Uuid>,
    /// Whether whoever asked follows them.
    pub following: bool,
    /// Everything they have released, newest first.
    pub releases: Vec<ArtistRelease>,
    /// Their songs most played on this server, most first.
    pub popular: Vec<ListedTrack>,
}

/// One release group of an artist's.
#[derive(Debug, Clone, Serialize)]
pub struct ArtistRelease {
    pub musicbrainz_id: Uuid,
    pub title: String,
    /// Album, Single, EP, ...
    pub kind: Option<String>,
    /// Compilation, Live, Remix, ...; none for a studio release.
    pub secondary_kinds: Vec<String>,
    pub first_release_date: Option<String>,
    /// The album's ID in the catalog, if it is there.
    pub catalog_id: Option<Uuid>,
}

#[derive(Clone)]
struct Kept {
    artist: ArtistLookup,
    releases: Vec<ReleaseGroup>,
}

/// Builds artists' pages, and keeps what MusicBrainz said for a while.
#[derive(Default)]
pub struct ArtistPages {
    kept: Mutex<HashMap<Uuid, (Kept, Instant)>>,
}

impl ArtistPages {
    pub fn new() -> Self {
        Self::default()
    }

    /// The page of the MusicBrainz artist `mbid`, as `account` sees it.
    pub async fn page(
        &self,
        db: &SqlitePool,
        musicbrainz: &MusicBrainz,
        mbid: Uuid,
        account: Uuid,
    ) -> Result<ArtistPage, PageError> {
        let kept = match self.kept(mbid) {
            Some(kept) => kept,
            None => {
                let artist = musicbrainz.artist(mbid).await?;
                let releases = musicbrainz
                    .release_groups_by_artist(mbid, MOST_RELEASES)
                    .await?;
                let kept = Kept { artist, releases };
                let mut all = self.kept.lock().unwrap_or_else(|p| p.into_inner());
                all.retain(|_, (_, at)| at.elapsed() < KEEP_FOR);
                all.insert(mbid, (kept.clone(), Instant::now()));
                kept
            }
        };

        let ids: Vec<Uuid> = kept.releases.iter().map(|release| release.id).collect();
        let in_catalog = store::albums_by_musicbrainz_id(db, &ids).await?;
        let catalog_id: Option<Uuid> =
            sqlx::query_scalar("SELECT id FROM artist WHERE mb_artist_id = ?")
                .bind(mbid)
                .fetch_optional(db)
                .await?;
        let popular = match catalog_id {
            Some(id) => popular(db, id).await?,
            None => Vec::new(),
        };
        let following = match catalog_id {
            Some(id) => library::follows(db, account, id).await?,
            None => false,
        };

        let mut releases: Vec<ArtistRelease> = kept
            .releases
            .into_iter()
            .map(|release| ArtistRelease {
                musicbrainz_id: release.id,
                catalog_id: in_catalog.get(&release.id).copied(),
                title: release.title,
                kind: release.primary_type,
                secondary_kinds: release.secondary_types,
                first_release_date: release.first_release_date,
            })
            .collect();
        // Newest first; undated last.
        releases.sort_by(|a, b| {
            match (&a.first_release_date, &b.first_release_date) {
                (Some(a), Some(b)) => b.cmp(a),
                (Some(_), None) => std::cmp::Ordering::Less,
                (None, Some(_)) => std::cmp::Ordering::Greater,
                (None, None) => std::cmp::Ordering::Equal,
            }
            .then_with(|| a.title.to_lowercase().cmp(&b.title.to_lowercase()))
        });

        let artist = kept.artist;
        let life_span = artist.life_span.unwrap_or_default();
        Ok(ArtistPage {
            musicbrainz_id: artist.id,
            name: artist.name,
            sort_name: artist.sort_name,
            disambiguation: artist.disambiguation,
            kind: artist.kind,
            country: artist.country,
            begin: life_span.begin,
            end: life_span.end,
            catalog_id,
            following,
            releases,
            popular,
        })
    }

    fn kept(&self, mbid: Uuid) -> Option<Kept> {
        let all = self.kept.lock().unwrap_or_else(|p| p.into_inner());
        all.get(&mbid)
            .filter(|(_, at)| at.elapsed() < KEEP_FOR)
            .map(|(kept, _)| kept.clone())
    }
}

/// The catalog artist's songs played most on this server, most first.
async fn popular(db: &SqlitePool, artist: Uuid) -> sqlx::Result<Vec<ListedTrack>> {
    let ids: Vec<Uuid> = sqlx::query_scalar(
        "SELECT p.track_id FROM play p
         JOIN track_artist ta ON ta.track_id = p.track_id
         WHERE ta.artist_id = ?
         GROUP BY p.track_id
         ORDER BY COUNT(*) DESC, MAX(p.played_at) DESC
         LIMIT ?",
    )
    .bind(artist)
    .bind(POPULAR)
    .fetch_all(db)
    .await?;
    let mut listed = collections::listed(db, &ids).await?;
    Ok(ids.iter().filter_map(|id| listed.remove(id)).collect())
}
