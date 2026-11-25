//! Searching MusicBrainz for things that could be added to the catalog,
//! and YouTube Music for what MusicBrainz lacks.

use std::collections::HashSet;

use axum::extract::{Path, Query, State};
use axum::{Extension, Json};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::Items;
use super::error::ApiError;
use crate::AppState;
use crate::artists::{ArtistPage, PageError, YoutubeMusicArtist, YoutubeMusicError};
use crate::auth::CurrentSession;
use crate::catalog::import::best_album;
use crate::catalog::store;
use crate::fetch::youtube_music::Direct;
use crate::listen;
use crate::music_search::{self, Known, KnownAlbum, Offered, OfferedAlbum, OfferedPlaylist};
use crate::musicbrainz::model::{Credit, credits, display_credit};
use crate::musicbrainz::{Found, Matching};
use crate::stream::StreamKey;

const DEFAULT_LIMIT: u32 = 20;
const MAX_LIMIT: u32 = 100;

/// How much being well known counts against how well the words match: the
/// points given for each doubling of the number of releases. A perfect match
/// of the words is worth 100, so ten doublings (about a thousand releases)
/// would outweigh it, and the 87 editions of a famous album are worth 65.
const POPULARITY_WEIGHT: f64 = 10.0;

#[derive(Debug, Deserialize)]
pub struct SearchParams {
    q: String,
    limit: Option<u32>,
}

impl SearchParams {
    fn text(&self) -> Result<&str, ApiError> {
        let text = self.q.trim();
        if text.is_empty() {
            return Err(ApiError::BadRequest("q must not be empty".to_owned()));
        }
        Ok(text)
    }

    fn limit(&self) -> usize {
        self.limit.unwrap_or(DEFAULT_LIMIT).clamp(1, MAX_LIMIT) as usize
    }
}

/// The best matches for a search, best first.
#[derive(Debug, Serialize)]
pub struct SearchResults<T> {
    items: Vec<T>,
    /// True when more matched than the server could look at, so the best
    /// match may not be among `items`. A more specific search, such as a
    /// title with the artist's name, is the way to reach it.
    partial: bool,
}

/// A song search: MusicBrainz's songs, and YouTube Music's that it lacks.
#[derive(Debug, Serialize)]
pub struct TrackSearch {
    #[serde(flatten)]
    results: SearchResults<TrackResult>,
    /// Songs YouTube Music has that MusicBrainz did not find, cleaned,
    /// each once, best first. Empty where the server cannot read links.
    youtube_music: Vec<Offered>,
}

/// An album search: MusicBrainz's albums, and YouTube Music's that it
/// lacks.
#[derive(Debug, Serialize)]
pub struct AlbumSearch {
    #[serde(flatten)]
    results: SearchResults<AlbumResult>,
    /// Albums YouTube Music has that MusicBrainz did not find, best first.
    /// Empty where the server cannot read links. Named apart from a song
    /// search's `youtube_music`, which apps before these read as songs.
    youtube_music_albums: Vec<OfferedAlbum>,
}

#[derive(Debug, Serialize)]
pub struct ArtistResult {
    musicbrainz_id: Uuid,
    name: String,
    sort_name: String,
    disambiguation: Option<String>,
    /// Person, Group, Orchestra, ...
    kind: Option<String>,
    country: Option<String>,
    /// MusicBrainz's relevance, 0 to 100.
    score: Option<u8>,
}

#[derive(Debug, Serialize)]
pub struct AlbumResult {
    /// MusicBrainz release group; pass it to `POST /catalog/albums`.
    musicbrainz_id: Uuid,
    title: String,
    artist: String,
    /// Each artist credited, to open their page by.
    artists: Vec<Credit>,
    /// Album, Single, EP, ...
    kind: Option<String>,
    first_release_date: Option<String>,
    /// The album's ID in the catalog, if it has been added already.
    catalog_id: Option<Uuid>,
}

#[derive(Debug, Serialize)]
pub struct TrackResult {
    /// MusicBrainz recording.
    musicbrainz_id: Uuid,
    title: String,
    artist: String,
    /// Each artist credited, to open their page by.
    artists: Vec<Credit>,
    duration_ms: Option<u64>,
    first_release_date: Option<String>,
    /// The album to add in order to get this track, when MusicBrainz lists
    /// one.
    album: Option<TrackResultAlbum>,
    /// The catalog's track for the recording, if it has been played or added
    /// before: what a favourite is of.
    track_id: Option<Uuid>,
}

#[derive(Debug, Serialize)]
pub struct TrackResultAlbum {
    /// MusicBrainz release group; pass it to `POST /catalog/albums`.
    musicbrainz_id: Uuid,
    title: String,
    /// The album's ID in the catalog, if it has been added already.
    catalog_id: Option<Uuid>,
}

/// What ranking needs to know about one result.
struct Standing<'a> {
    title: &'a str,
    /// As credited, e.g. "A feat. B".
    artist: String,
    /// MusicBrainz's relevance, 0 to 100.
    score: Option<u8>,
    /// How many releases the thing has or appears on. A rough stand-in for
    /// how well known it is: famous music is reissued and anthologised far
    /// more than obscure music.
    popularity: usize,
}

/// Puts what was found in order, best first.
///
/// MusicBrainz orders by how well the text matches and nothing else, which
/// leaves a famous album and an obscure single of the same name tied. Here
/// each result gets up to 100 points for how well the words match, plus
/// [`POPULARITY_WEIGHT`] for each doubling of its popularity, so that among
/// equal matches the well-known one comes first, and a very well-known near
/// match can pass an obscure exact one.
///
/// How well the words match is judged in one of two ways:
///
/// - When every word was required to be in the title or the artist, it is
///   the share of the title's words that were searched for, or of the
///   artist's if that is higher. Searching "thriller" then makes a full match
///   of the album "Thriller", and half of one of "Thriller (remix)";
///   searching "radiohead" makes a full match of everything by Radiohead.
///   MusicBrainz's score is no use here: it counts a word twice when it is in
///   both title and artist, which favours a band called Thriller over the
///   album.
/// - When MusicBrainz matched loosely, its score is the only measure there
///   is.
///
/// MusicBrainz's order breaks any remaining tie.
fn rank<T>(found: Found<T>, text: &str, standing: impl Fn(&T) -> Standing<'_>) -> Vec<T> {
    let searched: HashSet<String> = words(text).collect();
    let mut ranked: Vec<(f64, T)> = found
        .items
        .into_iter()
        .map(|item| {
            let standing = standing(&item);
            let match_points = match found.matching {
                Matching::EveryWord => {
                    let title = coverage(&searched, standing.title);
                    let artist = coverage(&searched, &standing.artist);
                    100.0 * title.max(artist)
                }
                Matching::Loose => f64::from(standing.score.unwrap_or(0)),
            };
            let popularity_points = POPULARITY_WEIGHT * (1.0 + standing.popularity as f64).log2();
            (match_points + popularity_points, item)
        })
        .collect();
    // Stable, so equal points keep MusicBrainz's order.
    ranked.sort_by(|(a, _), (b, _)| b.total_cmp(a));
    ranked.into_iter().map(|(_, item)| item).collect()
}

/// The words of a name or a search, lower-cased, without punctuation.
fn words(text: &str) -> impl Iterator<Item = String> + '_ {
    text.split(|character: char| !character.is_alphanumeric())
        .filter(|word| !word.is_empty())
        .map(str::to_lowercase)
}

/// The share of a name's words that were searched for, from 0 to 1.
fn coverage(searched: &HashSet<String>, name: &str) -> f64 {
    let (mut all, mut wanted) = (0u32, 0u32);
    for word in words(name) {
        all += 1;
        if searched.contains(&word) {
            wanted += 1;
        }
    }
    if all == 0 {
        0.0
    } else {
        f64::from(wanted) / f64::from(all)
    }
}

pub async fn search_artists(
    State(state): State<AppState>,
    Query(params): Query<SearchParams>,
) -> Result<Json<Items<ArtistResult>>, ApiError> {
    // Artists come with nothing to judge fame by, so MusicBrainz's order
    // stands.
    let artists = state
        .musicbrainz
        .search_artists(params.text()?, params.limit() as u32)
        .await?;
    let items = artists
        .into_iter()
        .map(|artist| ArtistResult {
            musicbrainz_id: artist.id,
            name: artist.name,
            sort_name: artist.sort_name,
            disambiguation: artist.disambiguation,
            kind: artist.kind,
            country: artist.country,
            score: artist.score,
        })
        .collect();
    Ok(Json(Items { items }))
}

/// An artist's page: who they are, everything they have released, and their
/// songs most played here.
pub async fn artist(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(mbid): Path<Uuid>,
) -> Result<Json<ArtistPage>, ApiError> {
    state
        .artists
        .page(&state.db, &state.musicbrainz, mbid, session.user.id)
        .await
        .map(Json)
        .map_err(|error| match error {
            PageError::MusicBrainz(error) => ApiError::MusicBrainz(error),
            PageError::Database(error) => ApiError::Database(error),
        })
}

/// A catalog artist's page from YouTube Music, for an artist some of whose
/// songs came from there.
pub async fn artist_on_youtube_music(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(artist): Path<Uuid>,
) -> Result<Json<YoutubeMusicArtist>, ApiError> {
    let Some(direct) = youtube_music(&state) else {
        return Err(ApiError::YoutubeMusicUnavailable(
            "YouTube Music cannot be asked just now".to_owned(),
        ));
    };
    state
        .artists
        .youtube_music(&state.db, direct, artist, session.user.id)
        .await
        .map_err(|error| match error {
            YoutubeMusicError::YoutubeMusic(error) => {
                tracing::info!(%error, "could not ask YouTube Music about an artist");
                ApiError::YoutubeMusicUnavailable(error.to_string())
            }
            YoutubeMusicError::Database(error) => ApiError::Database(error),
        })?
        .map(Json)
        .ok_or(ApiError::NotFound("artist"))
}

/// An album (a release group) as adding it would bring it in, its tracks
/// and all, without adding it.
pub async fn album(
    State(state): State<AppState>,
    Path(release_group): Path<Uuid>,
) -> Result<Json<listen::AlbumPreview>, ApiError> {
    Ok(Json(
        listen::preview(
            &state.db,
            &state.musicbrainz,
            &state.listening,
            &state.streams,
            release_group,
        )
        .await?,
    ))
}

/// YouTube Music, where a search may ask it.
pub(super) fn youtube_music(state: &AppState) -> Option<&Direct> {
    state
        .links
        .direct()
        .filter(|_| state.links.searches_youtube_music())
}

pub async fn search_albums(
    State(state): State<AppState>,
    Query(params): Query<SearchParams>,
) -> Result<Json<AlbumSearch>, ApiError> {
    let text = params.text()?;
    // YouTube Music is asked at the same time, for what MusicBrainz lacks
    // or names otherwise: a film's soundtrack under its English title.
    let youtube = async {
        match youtube_music(&state) {
            Some(direct) => match direct.find_albums(text).await {
                Ok(lists) => Some(lists),
                Err(error) => {
                    tracing::info!(%error, "could not ask YouTube Music for albums");
                    None
                }
            },
            None => None,
        }
    };
    let (found, lists) = tokio::join!(state.musicbrainz.search_albums(text), youtube);
    let found = found?;
    let partial = !found.complete;
    let mut groups = rank(found, text, |group| Standing {
        title: &group.title,
        artist: display_credit(&group.artist_credit),
        score: group.score,
        popularity: group.release_count.unwrap_or(0) as usize,
    });
    groups.truncate(params.limit());

    let ids: Vec<Uuid> = groups.iter().map(|group| group.id).collect();
    let in_catalog = store::albums_by_musicbrainz_id(&state.db, &ids).await?;
    let credited: Vec<String> = groups
        .iter()
        .map(|group| display_credit(&group.artist_credit))
        .collect();
    let known: Vec<KnownAlbum<'_>> = groups
        .iter()
        .zip(&credited)
        .map(|(group, artist)| KnownAlbum {
            title: &group.title,
            artist,
        })
        .collect();
    let youtube_music_albums = lists
        .map(|lists| music_search::offer_albums(lists, text, &known))
        .unwrap_or_default();
    let items = groups
        .into_iter()
        .map(|group| AlbumResult {
            musicbrainz_id: group.id,
            artist: display_credit(&group.artist_credit),
            artists: credits(&group.artist_credit),
            title: group.title,
            kind: group.primary_type,
            first_release_date: group.first_release_date,
            catalog_id: in_catalog.get(&group.id).copied(),
        })
        .collect();
    Ok(Json(AlbumSearch {
        results: SearchResults { items, partial },
        youtube_music_albums,
    }))
}

/// YouTube Music's playlists for a search, best first: MusicBrainz has
/// none.
pub async fn search_playlists(
    State(state): State<AppState>,
    Query(params): Query<SearchParams>,
) -> Result<Json<SearchResults<OfferedPlaylist>>, ApiError> {
    let text = params.text()?;
    if !state.links.searches_youtube_music() {
        return Err(ApiError::Conflict {
            code: "youtube_music_off",
            message: "Playlists come from YouTube Music, which this server does not search. \
                      It needs yt-dlp (MODULO_YTDLP) and MODULO_YOUTUBE_DIRECT left on.",
        });
    }
    let direct = state.links.direct().ok_or_else(|| {
        ApiError::YoutubeMusicUnavailable(
            "YouTube Music turned the server away lately. Try again in a few minutes.".to_owned(),
        )
    })?;
    let lists = direct
        .find_playlists(text)
        .await
        .map_err(|error| ApiError::YoutubeMusicUnavailable(error.to_string()))?;
    let mut items = music_search::offer_playlists(lists, text);
    items.truncate(params.limit());
    Ok(Json(SearchResults {
        items,
        partial: false,
    }))
}

pub async fn search_tracks(
    State(state): State<AppState>,
    Query(params): Query<SearchParams>,
) -> Result<Json<TrackSearch>, ApiError> {
    let text = params.text()?;
    // YouTube Music is asked at the same time, for what MusicBrainz lacks:
    // a game's soundtrack, a song only its artist has put up.
    let youtube = async {
        match youtube_music(&state) {
            Some(direct) => match direct.find(text).await {
                Ok(rows) => Some(rows),
                Err(error) => {
                    tracing::info!(%error, "could not ask YouTube Music for a search");
                    None
                }
            },
            None => None,
        }
    };
    let (found, rows) = tokio::join!(state.musicbrainz.search_tracks(text), youtube);
    let found = found?;
    let partial = !found.complete;
    let recordings = rank(found, text, |recording| Standing {
        title: &recording.title,
        artist: display_credit(&recording.artist_credit),
        score: recording.score,
        popularity: recording.releases.len(),
    });

    // MusicBrainz keeps every take of a song as a recording of its own, and
    // several can come from the same album: the album version and the demo
    // on its anniversary edition, say. Adding either adds that album, so
    // only the best ranked is offered.
    let mut offered = HashSet::new();
    let mut tracks = Vec::new();
    for recording in recordings {
        let album = best_album(&recording.releases);
        let artist = display_credit(&recording.artist_credit);
        if let Some((album_id, _)) = &album {
            let same = (*album_id, recording.title.to_lowercase(), artist.clone());
            if !offered.insert(same) {
                continue;
            }
        }
        tracks.push((recording, artist, album));
        if tracks.len() == params.limit() {
            break;
        }
    }

    // Tapping a song plays it: kept so it can be added without asking
    // MusicBrainz again, and the first few got ready to stream.
    state
        .listening
        .remember(tracks.iter().map(|(recording, _, _)| recording));
    for (recording, _, album) in tracks.iter().take(listen::WARMED_FROM_SEARCH) {
        let album = album.as_ref().map(|(_, title)| title.as_str());
        state.streams.warm(
            StreamKey::Recording(recording.id),
            listen::wanted(recording, album),
        );
    }

    let ids: Vec<Uuid> = tracks
        .iter()
        .filter_map(|(_, _, album)| Some(album.as_ref()?.0))
        .collect();
    let in_catalog = store::albums_by_musicbrainz_id(&state.db, &ids).await?;
    let known: Vec<Known<'_>> = tracks
        .iter()
        .map(|(recording, artist, _)| Known {
            title: &recording.title,
            artist,
            duration_ms: recording
                .length
                .and_then(|length| i64::try_from(length).ok()),
        })
        .collect();
    let mut youtube_music = rows
        .map(|rows| music_search::offer(rows, text, &known))
        .unwrap_or_default();
    // What of YouTube Music's the catalog has, from playing or adding it.
    let sources: Vec<String> = youtube_music
        .iter()
        .map(|song| song.video_id.clone())
        .collect();
    let from_sources = store::tracks_by_source(&state.db, &sources).await?;
    for song in &mut youtube_music {
        if let Some((track, album)) = from_sources.get(&song.video_id) {
            song.track_id = Some(*track);
            song.catalog_album_id = *album;
        }
    }
    let recordings: Vec<Uuid> = tracks
        .iter()
        .map(|(recording, _, _)| recording.id)
        .collect();
    let track_ids = store::tracks_by_recording(&state.db, &recordings).await?;
    let items = tracks
        .into_iter()
        .map(|(recording, artist, album)| TrackResult {
            track_id: track_ids.get(&recording.id).copied(),
            musicbrainz_id: recording.id,
            artists: credits(&recording.artist_credit),
            title: recording.title,
            artist,
            duration_ms: recording.length,
            first_release_date: recording.first_release_date,
            album: album.map(|(musicbrainz_id, title)| TrackResultAlbum {
                musicbrainz_id,
                title,
                catalog_id: in_catalog.get(&musicbrainz_id).copied(),
            }),
        })
        .collect();
    Ok(Json(TrackSearch {
        results: SearchResults { items, partial },
        youtube_music,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::musicbrainz::model::{RecordingRelease, RecordingReleaseGroup};

    /// (title, artist, MusicBrainz score, popularity)
    type Result = (&'static str, &'static str, Option<u8>, usize);

    fn rank_results(matching: Matching, text: &str, items: Vec<Result>) -> Vec<Result> {
        let found = Found {
            items,
            matching,
            complete: true,
        };
        rank(found, text, |item| Standing {
            title: item.0,
            artist: item.1.to_owned(),
            score: item.2,
            popularity: item.3,
        })
    }

    /// The artists of the results in ranked order, for tests that keep them
    /// distinct.
    fn ranked(matching: Matching, text: &str, items: Vec<Result>) -> Vec<&'static str> {
        let results = rank_results(matching, text, items);
        results.into_iter().map(|item| item.1).collect()
    }

    #[test]
    fn names_are_compared_by_their_words() {
        let searched: HashSet<String> = words("Thriller, MICHAEL jackson").collect();

        assert_eq!(coverage(&searched, "Thriller"), 1.0);
        assert_eq!(coverage(&searched, "Michael Jackson: Thriller!"), 1.0);
        assert_eq!(coverage(&searched, "Thriller (remix)"), 0.5);
        assert_eq!(coverage(&searched, "Bad"), 0.0);
        assert_eq!(coverage(&searched, "( )"), 0.0);
    }

    #[test]
    fn the_better_known_of_equal_matches_comes_first() {
        let order = ranked(
            Matching::EveryWord,
            "thriller",
            vec![
                // MusicBrainz scores a band named like its record highest.
                ("Thriller", "Thriller", Some(100), 1),
                ("Techno Thriller", "Techno Thriller", Some(83), 1),
                ("Thriller", "Michael Jackson", Some(46), 87),
                ("Thriller", "Augustus Pablo", Some(46), 7),
            ],
        );

        assert_eq!(
            order,
            [
                "Michael Jackson",
                "Augustus Pablo",
                "Thriller",
                "Techno Thriller"
            ]
        );
    }

    #[test]
    fn a_well_known_near_match_passes_an_obscure_exact_one() {
        let order = ranked(
            Matching::EveryWord,
            "karma police",
            vec![
                ("Karma Police", "A Cover Band", None, 1),
                ("Karma Police (live)", "Radiohead", None, 150),
                ("Karma Police", "Another Cover Band", None, 2),
            ],
        );

        assert_eq!(order, ["Radiohead", "Another Cover Band", "A Cover Band"]);
    }

    #[test]
    fn searching_for_an_artist_puts_their_best_known_work_first() {
        let order = rank_results(
            Matching::EveryWord,
            "radiohead",
            vec![
                ("Radiohead", "Somebody Else", None, 1),
                ("A Tribute to Radiohead", "Various Artists", None, 30),
                ("Pablo Honey", "Radiohead", None, 20),
                ("OK Computer", "Radiohead", None, 39),
            ],
        );

        let titles: Vec<&str> = order.into_iter().map(|item| item.0).collect();
        assert_eq!(
            titles,
            [
                "OK Computer",
                "Pablo Honey",
                "Radiohead",
                "A Tribute to Radiohead"
            ]
        );
    }

    #[test]
    fn loose_matches_are_ranked_by_musicbrainz_score_and_popularity() {
        let order = ranked(
            Matching::Loose,
            "karma polise",
            vec![
                ("Karma Police", "obscure", Some(70), 1),
                ("Karma Police", "famous", Some(70), 150),
                ("Karma", "closer", Some(90), 1),
                ("Unscored", "unscored", None, 3),
            ],
        );

        assert_eq!(order, ["famous", "closer", "obscure", "unscored"]);
    }

    #[test]
    fn true_equals_keep_the_order_they_came_in() {
        let order = ranked(
            Matching::EveryWord,
            "x",
            vec![("a", "first", None, 2), ("a", "second", None, 2)],
        );

        assert_eq!(order, ["first", "second"]);
    }

    fn release(id: u128, kind: &str, secondary: &[&str], date: Option<&str>) -> RecordingRelease {
        RecordingRelease {
            title: format!("release {id}"),
            status: Some("Official".to_owned()),
            date: date.map(str::to_owned),
            release_group: Some(RecordingReleaseGroup {
                id: Uuid::from_u128(id),
                title: Some(format!("group {id}")),
                primary_type: Some(kind.to_owned()),
                secondary_types: Some(secondary.iter().map(|s| (*s).to_owned()).collect()),
            }),
        }
    }

    fn chosen(releases: &[RecordingRelease]) -> Option<u128> {
        best_album(releases).map(|(id, _)| id.as_u128())
    }

    #[test]
    fn a_track_is_offered_on_its_original_studio_album() {
        let releases = [
            release(1, "Album", &["Compilation"], Some("1990")),
            release(2, "Single", &[], Some("1996-05-01")),
            release(3, "Album", &[], Some("2009-03-24")),
            release(4, "Album", &[], Some("1997-05-21")),
            release(5, "Album", &["Live"], Some("1995")),
        ];

        assert_eq!(chosen(&releases), Some(4));
    }

    #[test]
    fn an_official_release_is_preferred_to_a_bootleg() {
        let mut bootleg = release(1, "Album", &[], Some("1990"));
        bootleg.status = Some("Bootleg".to_owned());
        let mut unknown = release(2, "Album", &[], Some("1991"));
        unknown.status = None;
        let single = release(3, "Single", &[], Some("1996"));

        assert_eq!(chosen(&[bootleg.clone(), unknown, single]), Some(3));
        assert_eq!(chosen(&[bootleg]), Some(1));
    }

    #[test]
    fn a_track_never_on_a_studio_album_falls_back_in_order() {
        let ep_and_single = [
            release(1, "Single", &[], Some("2001")),
            release(2, "EP", &[], Some("2002")),
        ];
        assert_eq!(chosen(&ep_and_single), Some(2));

        let compilation_only = [
            release(1, "Other", &[], Some("2001")),
            release(2, "Album", &["Compilation"], Some("2005")),
        ];
        assert_eq!(chosen(&compilation_only), Some(2));
    }

    #[test]
    fn a_track_with_no_usable_release_has_no_album() {
        assert_eq!(chosen(&[]), None);
        let no_group = RecordingRelease {
            title: "promo".to_owned(),
            status: None,
            date: None,
            release_group: None,
        };
        assert_eq!(chosen(&[no_group]), None);
    }
}
