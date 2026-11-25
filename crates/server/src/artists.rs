//! Artists' pages: who they are and everything they have released, from
//! MusicBrainz, with what the catalog has of it marked, and their songs most
//! played on this server. For an artist some of whose songs came from
//! YouTube Music, their page there, which the app shows instead when
//! MusicBrainz does not know them or lists nothing of theirs.
//!
//! What MusicBrainz says is kept for an hour: an artist's page is often
//! opened several times in a row, and it costs two or more of MusicBrainz's
//! one-a-second requests. What YouTube Music has of an artist is kept as
//! long.

use std::collections::HashMap;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use serde::Serialize;
use sqlx::SqlitePool;
use uuid::Uuid;

use crate::catalog::store;
use crate::collections::{self, ListedTrack};
use crate::fetch::youtube_music::{Direct, DirectError, ListKind, Release};
use crate::fetch::ytdlp::is_video_id;
use crate::library;
use crate::musicbrainz::model::{ArtistLookup, ReleaseGroup};
use crate::musicbrainz::{self, MusicBrainz};
use crate::names;

/// How long what MusicBrainz said about an artist is kept.
const KEEP_FOR: Duration = Duration::from_secs(60 * 60);
/// The most releases listed: past this, an artist's page is long enough.
const MOST_RELEASES: u32 = 300;
/// Songs shown as most played here.
const POPULAR: u32 = 10;
/// How many of an artist's songs from YouTube Music are searched for, at
/// most, to find which artist on YouTube Music they are.
const SONGS_TRIED: usize = 3;

#[derive(Debug, thiserror::Error)]
pub enum PageError {
    #[error(transparent)]
    MusicBrainz(#[from] musicbrainz::Error),
    #[error(transparent)]
    Database(#[from] sqlx::Error),
}

#[derive(Debug, thiserror::Error)]
pub enum YoutubeMusicError {
    #[error(transparent)]
    YoutubeMusic(#[from] DirectError),
    #[error(transparent)]
    Database(#[from] sqlx::Error),
}

/// A catalog artist's page, from what their page on YouTube Music has.
#[derive(Debug, Clone, Serialize)]
pub struct YoutubeMusicArtist {
    /// The artist's ID in the catalog.
    pub catalog_id: Uuid,
    /// As the catalog names them.
    pub name: String,
    /// Their page on YouTube Music; `null` if they were not found there.
    pub page: Option<String>,
    /// The picture at the top of that page, wide, for `GET /art/remote`.
    pub picture: Option<String>,
    /// Whether whoever asked follows them.
    pub following: bool,
    /// Their albums, then their singles and EPs, as YouTube Music orders
    /// them.
    pub releases: Vec<YoutubeMusicRelease>,
    /// Their songs most played on this server, most first.
    pub popular: Vec<ListedTrack>,
}

/// What is kept of an artist's page on YouTube Music.
#[derive(Debug, Clone, Default)]
struct OnYoutubeMusic {
    page: Option<String>,
    picture: Option<String>,
    releases: Vec<Release>,
}

/// An album, single or EP of an artist's on YouTube Music.
#[derive(Debug, Clone, Serialize)]
pub struct YoutubeMusicRelease {
    /// Its page: pass it to `POST /links/preview` to see its songs, and to
    /// `POST /links` to play or add it.
    pub link: String,
    pub title: String,
    pub artist: String,
    /// Album, Single or EP.
    pub kind: String,
    pub year: Option<String>,
    /// Its cover's address, for `GET /art/remote`.
    pub picture: Option<String>,
    /// The album's ID in the catalog, where it was added from YouTube Music.
    pub catalog_id: Option<Uuid>,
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

/// Builds artists' pages, and keeps what MusicBrainz and YouTube Music said
/// for a while.
#[derive(Default)]
pub struct ArtistPages {
    kept: Mutex<HashMap<Uuid, (Kept, Instant)>>,
    /// What YouTube Music has, by catalog artist.
    on_youtube_music: Mutex<HashMap<Uuid, (OnYoutubeMusic, Instant)>>,
}

impl ArtistPages {
    pub fn new() -> Self {
        Self::default()
    }

    /// What MusicBrainz says of the artist `mbid`, kept for an hour.
    async fn musicbrainz(
        &self,
        musicbrainz: &MusicBrainz,
        mbid: Uuid,
    ) -> Result<Kept, musicbrainz::Error> {
        if let Some(kept) = self.kept(mbid) {
            return Ok(kept);
        }
        let artist = musicbrainz.artist(mbid).await?;
        let releases = musicbrainz
            .release_groups_by_artist(mbid, MOST_RELEASES)
            .await?;
        let kept = Kept { artist, releases };
        let mut all = self.kept.lock().unwrap_or_else(|p| p.into_inner());
        all.retain(|_, (_, at)| at.elapsed() < KEEP_FOR);
        all.insert(mbid, (kept.clone(), Instant::now()));
        Ok(kept)
    }

    /// The page of the MusicBrainz artist `mbid`, as `account` sees it.
    pub async fn page(
        &self,
        db: &SqlitePool,
        musicbrainz: &MusicBrainz,
        mbid: Uuid,
        account: Uuid,
    ) -> Result<ArtistPage, PageError> {
        let kept = self.musicbrainz(musicbrainz, mbid).await?;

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

    /// The page of the catalog artist `artist` from YouTube Music, as
    /// `account` sees it: found through their songs that came from YouTube,
    /// which say which artist on YouTube Music they are, so that another of
    /// the same name is not taken for them. With no page there for an artist
    /// none of whose songs did. `None` if the catalog has no such artist.
    pub async fn youtube_music(
        &self,
        db: &SqlitePool,
        direct: &Direct,
        artist: Uuid,
        account: Uuid,
    ) -> Result<Option<YoutubeMusicArtist>, YoutubeMusicError> {
        let Some(name): Option<String> = sqlx::query_scalar("SELECT name FROM artist WHERE id = ?")
            .bind(artist)
            .fetch_optional(db)
            .await?
        else {
            return Ok(None);
        };
        let found = self
            .found_on_youtube_music(db, direct, artist, &name)
            .await?;
        // What the catalog has is asked every time: an album added from
        // here a moment ago is marked.
        let pages: Vec<(Uuid, String)> = sqlx::query_as("SELECT album_id, url FROM album_page")
            .fetch_all(db)
            .await?;
        let releases = found
            .releases
            .into_iter()
            .map(|release| {
                let catalog_id = pages
                    .iter()
                    .find(|(_, url)| {
                        url.contains(&release.list.id)
                            || release
                                .playlist
                                .as_deref()
                                .is_some_and(|playlist| url.contains(playlist))
                    })
                    .map(|(album, _)| *album);
                YoutubeMusicRelease {
                    link: release.list.link(),
                    artist: names::unique_artists(&release.list.by).join(", "),
                    title: release.list.title,
                    kind: release.list.label,
                    year: release.list.year,
                    picture: release.list.picture,
                    catalog_id,
                }
            })
            .collect();
        Ok(Some(YoutubeMusicArtist {
            catalog_id: artist,
            name,
            page: found.page,
            picture: found.picture,
            following: library::follows(db, account, artist).await?,
            releases,
            popular: popular(db, artist).await?,
        }))
    }

    /// The picture at the top of the catalog artist `artist`'s page on
    /// YouTube Music, found as for [`Self::youtube_music`]: a photo for one
    /// whom MusicBrainz leads to none of.
    pub async fn youtube_music_picture(
        &self,
        db: &SqlitePool,
        direct: &Direct,
        artist: Uuid,
    ) -> Result<Option<String>, YoutubeMusicError> {
        let Some(name): Option<String> = sqlx::query_scalar("SELECT name FROM artist WHERE id = ?")
            .bind(artist)
            .fetch_optional(db)
            .await?
        else {
            return Ok(None);
        };
        Ok(self
            .found_on_youtube_music(db, direct, artist, &name)
            .await?
            .picture)
    }

    /// What YouTube Music has of the catalog artist `artist`, called
    /// `name`: kept for an hour.
    async fn found_on_youtube_music(
        &self,
        db: &SqlitePool,
        direct: &Direct,
        artist: Uuid,
        name: &str,
    ) -> Result<OnYoutubeMusic, YoutubeMusicError> {
        if let Some(found) = self.kept_on_youtube_music(artist) {
            return Ok(found);
        }
        let found = on_youtube_music(db, direct, artist, name).await?;
        let mut all = self
            .on_youtube_music
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        all.retain(|_, (_, at)| at.elapsed() < KEEP_FOR);
        all.insert(artist, (found.clone(), Instant::now()));
        Ok(found)
    }

    fn kept_on_youtube_music(&self, artist: Uuid) -> Option<OnYoutubeMusic> {
        let all = self
            .on_youtube_music
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        all.get(&artist)
            .filter(|(_, at)| at.elapsed() < KEEP_FOR)
            .map(|(found, _)| found.clone())
    }
}

/// Asks YouTube Music for the page of the catalog artist `artist`, called
/// `name`, through their songs that came from there.
async fn on_youtube_music(
    db: &SqlitePool,
    direct: &Direct,
    artist: Uuid,
    name: &str,
) -> Result<OnYoutubeMusic, YoutubeMusicError> {
    // Songs where they come first, before those they only appear on.
    let songs: Vec<(String, String)> = sqlx::query_as(
        "SELECT t.title, ts.source FROM track_artist ta
         JOIN track t ON t.id = ta.track_id
         JOIN track_source ts ON ts.track_id = ta.track_id
         WHERE ta.artist_id = ?
         ORDER BY ta.position, t.title",
    )
    .bind(artist)
    .fetch_all(db)
    .await?;
    let mut channel = None;
    for (title, video) in songs
        .iter()
        .filter(|(_, source)| is_video_id(source))
        .take(SONGS_TRIED)
    {
        channel = direct
            .artist_of(video, &format!("{name} {title}"), name)
            .await?;
        if channel.is_some() {
            break;
        }
    }
    let Some(channel) = channel else {
        return Ok(OnYoutubeMusic::default());
    };
    let page = direct.artist_page(&channel).await?;
    Ok(OnYoutubeMusic {
        page: Some(format!("https://music.youtube.com/channel/{channel}")),
        picture: page.picture,
        // Nothing of it would play.
        releases: page
            .releases
            .into_iter()
            .filter(|release| release.list.kind == ListKind::Album && !release.list.premium)
            .collect(),
    })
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
