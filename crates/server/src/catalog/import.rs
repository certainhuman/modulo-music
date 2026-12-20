//! Bringing MusicBrainz entities into the catalog.

use std::cmp::Reverse;
use std::collections::BTreeMap;

use sqlx::{SqliteConnection, SqlitePool};
use uuid::Uuid;

use super::store::{self, AlbumInput, AlbumTrackInput, ArtistInput, CreditInput, TrackInput};
use crate::musicbrainz::model::{
    ArtistCredit, Recording, RecordingRelease, RecordingReleaseGroup, Release, ReleaseSummary,
};
use crate::musicbrainz::{self, MusicBrainz};
use crate::names;

#[derive(Debug, thiserror::Error)]
pub enum ImportError {
    #[error(transparent)]
    MusicBrainz(#[from] musicbrainz::Error),
    #[error("MusicBrainz lists no edition of this album with a track list")]
    NoTrackList,
    #[error(transparent)]
    Database(#[from] sqlx::Error),
}

/// Imports an album (a MusicBrainz release group) with its artists and
/// tracks, and returns its catalog ID. Importing it again refreshes it.
///
/// A release group has many editions with different track lists; see
/// [`choose_release`] for which one is used.
pub async fn import_album(
    db: &SqlitePool,
    musicbrainz: &MusicBrainz,
    release_group_id: Uuid,
) -> Result<Uuid, ImportError> {
    let release = chosen_release(musicbrainz, release_group_id).await?;

    let mut tx = db.begin().await?;
    let album_id = store_release(&mut tx, &release).await?;
    tx.commit().await?;
    Ok(album_id)
}

/// Imports a single track (a MusicBrainz recording) with its artists, without
/// attaching it to an album, and returns its catalog ID.
pub async fn import_track(
    db: &SqlitePool,
    musicbrainz: &MusicBrainz,
    recording_id: Uuid,
) -> Result<Uuid, ImportError> {
    let recording = musicbrainz.recording(recording_id).await?;

    let mut tx = db.begin().await?;
    let track_id = store_recording(&mut tx, &recording, None).await?;
    keep_its_album(&mut tx, track_id, &recording).await?;
    tx.commit().await?;
    Ok(track_id)
}

/// Adds a recording already fetched from MusicBrainz, such as one a search
/// found, as a song on its own, and returns its catalog ID.
pub async fn import_recording(db: &SqlitePool, recording: &Recording) -> sqlx::Result<Uuid> {
    let mut tx = db.begin().await?;
    let track_id = store_recording(&mut tx, recording, None).await?;
    keep_its_album(&mut tx, track_id, recording).await?;
    tx.commit().await?;
    Ok(track_id)
}

/// Remembers the album a song added on its own comes from, as the releases
/// MusicBrainz gave with it say, for its rows to show until the album is
/// added.
async fn keep_its_album(
    conn: &mut SqliteConnection,
    track_id: Uuid,
    recording: &Recording,
) -> sqlx::Result<()> {
    match best_album(&recording.releases) {
        Some((release_group, title)) => {
            store::set_lone_album(conn, track_id, release_group, &title).await
        }
        None => Ok(()),
    }
}

/// Finds the albums of songs added on their own before their albums were
/// remembered, asking MusicBrainz about each in turn. Returns how many it
/// found. Run in the background: MusicBrainz is asked at its own pace.
pub async fn fill_in_lone_albums(
    db: &SqlitePool,
    musicbrainz: &MusicBrainz,
) -> Result<usize, ImportError> {
    let mut found = 0;
    for (track_id, recording_id) in store::lone_tracks(db).await? {
        let recording = match musicbrainz.recording(recording_id).await {
            Ok(recording) => recording,
            Err(musicbrainz::Error::NotFound) => continue,
            Err(error) => return Err(error.into()),
        };
        if let Some((release_group, title)) = best_album(&recording.releases) {
            let mut connection = db.acquire().await?;
            store::set_lone_album(&mut connection, track_id, release_group, &title).await?;
            found += 1;
        }
    }
    Ok(found)
}

/// Of the releases a recording appears on, picks the album a listener would
/// expect it to come from, as a release group's ID and title.
///
/// Official releases come before bootlegs and promos. Then a plain studio
/// album is preferred to an EP, an EP to a single, and all of those to
/// anything with a secondary type (compilation, live, soundtrack). Among
/// equals the earliest wins, which favors the original album over reissues.
pub(crate) fn best_album(releases: &[RecordingRelease]) -> Option<(Uuid, String)> {
    releases
        .iter()
        .filter_map(|release| Some((release, release.release_group.as_ref()?)))
        .min_by_key(|(release, group)| {
            let unofficial = release.status.as_deref() != Some("Official");
            let plain = group.secondary_types.as_ref().is_none_or(Vec::is_empty);
            let kind = match (group.primary_type.as_deref(), plain) {
                (Some("Album"), true) => 0,
                (Some("EP"), true) => 1,
                (Some("Single"), true) => 2,
                (Some("Album"), false) => 3,
                _ => 4,
            };
            (unofficial, kind, date_sort_key(release.date.as_deref()))
        })
        .map(|(release, group)| {
            let title = group.title.clone().unwrap_or_else(|| release.title.clone());
            (group.id, title)
        })
}

/// The edition of an album that adding it brings in, the album as most
/// people know it (see [`choose_release`]), with its track list.
pub async fn chosen_release(
    musicbrainz: &MusicBrainz,
    release_group_id: Uuid,
) -> Result<Release, ImportError> {
    let editions = musicbrainz
        .releases_of_release_group(release_group_id)
        .await?;
    let chosen = choose_release(&editions).ok_or(ImportError::NoTrackList)?;
    Ok(musicbrainz.release(chosen.id).await?)
}

/// The recordings of an edition, in order. Each has the length it has on
/// the edition when MusicBrainz gives none of its own, and the edition
/// among its releases, so that one played before the album is added knows
/// the album it comes from.
pub fn recordings_of(release: &Release) -> Vec<Recording> {
    let group = &release.release_group;
    let on_this = RecordingRelease {
        title: group.title.clone(),
        status: Some("Official".to_owned()),
        date: group.first_release_date.clone(),
        release_group: Some(RecordingReleaseGroup {
            id: group.id,
            title: Some(group.title.clone()),
            primary_type: group.primary_type.clone(),
            secondary_types: None,
        }),
    };
    release
        .media
        .iter()
        .flat_map(|medium| &medium.tracks)
        .map(|track| {
            let mut recording = track.recording.clone();
            recording.length = recording.length.or(track.length);
            if recording.releases.is_empty() {
                recording.releases = vec![on_this.clone()];
            }
            recording
        })
        .collect()
}

/// Words in an edition's title or disambiguation that make it a censored
/// one, besides the takes [`names::stripped_takes`] knows.
const CENSORED: &[&str] = &["clean", "edited", "censored"];

/// What makes an edition another take of the album than the one most
/// people know, as its title or disambiguation says: "instrumental",
/// "a cappella", "karaoke", "clean".
fn edition_marks(edition: &ReleaseSummary) -> Vec<&'static str> {
    let text = format!(
        "{} {}",
        edition.title,
        edition.disambiguation.as_deref().unwrap_or_default()
    );
    let folded = format!(" {} ", names::key(&text));
    let mut marks = names::stripped_takes(&text);
    marks.extend(
        CENSORED
            .iter()
            .filter(|word| folded.contains(&format!(" {word} ")))
            .copied(),
    );
    marks
}

/// Picks the edition that best stands for the album as most people know it.
///
/// Official editions are preferred, and of those the album itself over an
/// instrumental, a cappella, karaoke or clean edition: MusicBrainz often
/// files those with it. A word every edition has does not count, being the
/// album's own, as with an album of instrumentals. Among what is left, the
/// most common track count identifies the standard edition (rather than a
/// deluxe reissue or a box set), with ties going to the shorter one. Of the
/// editions with that track count, one credited as the album is comes
/// first: a reissue under the artist's later name has other recordings,
/// credited by that name, and often the original's date. Then the earliest
/// wins, and an exact date beats a vaguer one.
fn choose_release(editions: &[ReleaseSummary]) -> Option<&ReleaseSummary> {
    let with_tracks = || editions.iter().filter(|edition| edition.track_count() > 0);
    let official = || with_tracks().filter(|edition| edition.status.as_deref() == Some("Official"));
    let candidates: Vec<&ReleaseSummary> = if official().next().is_some() {
        official().collect()
    } else {
        with_tracks().collect()
    };

    // An edition is plain if every mark it has, every edition has.
    let marks: Vec<Vec<&str>> = candidates
        .iter()
        .map(|edition| edition_marks(edition))
        .collect();
    let plain: Vec<&ReleaseSummary> = candidates
        .iter()
        .zip(&marks)
        .filter(|(_, own)| {
            own.iter()
                .all(|mark| marks.iter().all(|other| other.contains(mark)))
        })
        .map(|(edition, _)| *edition)
        .collect();
    let candidates = if plain.is_empty() { candidates } else { plain };

    let mut editions_by_track_count: BTreeMap<u32, usize> = BTreeMap::new();
    for edition in &candidates {
        *editions_by_track_count
            .entry(edition.track_count())
            .or_default() += 1;
    }
    let (&typical_track_count, _) = editions_by_track_count
        .iter()
        .max_by_key(|&(&track_count, &editions)| (editions, Reverse(track_count)))?;

    let album_credit = editions
        .iter()
        .filter_map(|edition| edition.release_group.as_ref())
        .map(|group| group.artist_credit.as_slice())
        .find(|credit| !credit.is_empty());
    let credited_otherwise = |edition: &ReleaseSummary| {
        album_credit.is_some_and(|album| {
            !edition.artist_credit.is_empty() && !same_credit(&edition.artist_credit, album)
        })
    };
    candidates
        .into_iter()
        .filter(|edition| edition.track_count() == typical_track_count)
        .min_by_key(|edition| {
            (
                credited_otherwise(edition),
                date_sort_key(edition.date.as_deref()),
            )
        })
}

/// Whether two credits name the same artists by the same names, whatever
/// joins them or the case they are written in.
fn same_credit(one: &[ArtistCredit], other: &[ArtistCredit]) -> bool {
    one.len() == other.len()
        && one.iter().zip(other).all(|(one, other)| {
            one.artist.id == other.artist.id && one.name.to_lowercase() == other.name.to_lowercase()
        })
}

/// Orders MusicBrainz dates (`YYYY`, `YYYY-MM`, `YYYY-MM-DD` or none) so that
/// earlier sorts first, a partial date sorts after every exact date it could
/// stand for, and a missing date sorts last.
pub(crate) fn date_sort_key(date: Option<&str>) -> String {
    const LATEST: &str = "9999-99-99";
    match date {
        Some(date) if date.len() < LATEST.len() => format!("{date}{}", &LATEST[date.len()..]),
        Some(date) => date.to_owned(),
        None => LATEST.to_owned(),
    }
}

async fn store_release(conn: &mut SqliteConnection, release: &Release) -> sqlx::Result<Uuid> {
    let group = &release.release_group;
    let album_id = store::upsert_album(
        conn,
        &AlbumInput {
            musicbrainz_release_group_id: group.id,
            musicbrainz_release_id: release.id,
            title: &group.title,
            kind: group.primary_type.as_deref(),
            first_release_date: group.first_release_date.as_deref(),
        },
    )
    .await?;

    // The credit on the release group is the album's; an edition can be
    // credited differently, so it is only the fallback.
    let credits = if group.artist_credit.is_empty() {
        &release.artist_credit
    } else {
        &group.artist_credit
    };
    let credits = store_credits(conn, credits).await?;
    store::replace_album_artists(conn, album_id, &credits).await?;

    let mut tracks = Vec::new();
    for medium in &release.media {
        for track in &medium.tracks {
            let track_id = store_recording(conn, &track.recording, track.length).await?;
            tracks.push(AlbumTrackInput {
                disc: medium.position,
                position: track.position,
                track_id,
            });
        }
    }
    store::replace_album_tracks(conn, album_id, &tracks).await?;
    Ok(album_id)
}

/// `fallback_length` is the track's length on the edition being imported,
/// used when MusicBrainz has no length for the recording itself.
async fn store_recording(
    conn: &mut SqliteConnection,
    recording: &Recording,
    fallback_length: Option<u64>,
) -> sqlx::Result<Uuid> {
    let duration_ms = recording
        .length
        .or(fallback_length)
        .and_then(|length| i64::try_from(length).ok());
    let track_id = store::upsert_track(
        conn,
        &TrackInput {
            musicbrainz_id: recording.id,
            title: &recording.title,
            duration_ms,
        },
    )
    .await?;

    let credits = store_credits(conn, &recording.artist_credit).await?;
    store::replace_track_artists(conn, track_id, &credits).await?;
    Ok(track_id)
}

/// Upserts every credited artist and returns the credit list in catalog terms.
async fn store_credits<'a>(
    conn: &mut SqliteConnection,
    credits: &'a [ArtistCredit],
) -> sqlx::Result<Vec<CreditInput<'a>>> {
    let mut stored = Vec::with_capacity(credits.len());
    for credit in credits {
        let artist = &credit.artist;
        let input = ArtistInput {
            musicbrainz_id: artist.id,
            name: &artist.name,
            sort_name: &artist.sort_name,
            disambiguation: artist.disambiguation.as_deref(),
        };
        let artist_id = if artist.provisional {
            store::ensure_artist(conn, &input).await?
        } else {
            store::upsert_artist(conn, &input).await?
        };
        stored.push(CreditInput {
            artist_id,
            credited_name: &credit.name,
            join_phrase: &credit.joinphrase,
        });
    }
    Ok(stored)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::musicbrainz::model::MediumSummary;

    fn edition(id: u128, status: Option<&str>, date: Option<&str>, tracks: u32) -> ReleaseSummary {
        named(id, "Album", None, status, date, tracks)
    }

    fn named(
        id: u128,
        title: &str,
        disambiguation: Option<&str>,
        status: Option<&str>,
        date: Option<&str>,
        tracks: u32,
    ) -> ReleaseSummary {
        ReleaseSummary {
            id: Uuid::from_u128(id),
            title: title.to_owned(),
            disambiguation: disambiguation.map(str::to_owned),
            status: status.map(str::to_owned),
            date: date.map(str::to_owned),
            media: vec![MediumSummary {
                track_count: tracks,
            }],
            artist_credit: Vec::new(),
            release_group: None,
        }
    }

    fn chosen(editions: &[ReleaseSummary]) -> Option<u128> {
        choose_release(editions).map(|edition| edition.id.as_u128())
    }

    /// `artist` credited as `name`.
    fn credit(artist: u128, name: &str) -> Vec<ArtistCredit> {
        vec![ArtistCredit {
            name: name.to_owned(),
            joinphrase: String::new(),
            artist: musicbrainz::model::Artist {
                id: Uuid::from_u128(artist),
                name: "Lost Sky".to_owned(),
                sort_name: "Lost Sky".to_owned(),
                disambiguation: None,
                kind: None,
                country: None,
                score: None,
                provisional: false,
            },
        }]
    }

    /// An edition credited as `name`, of an album credited as `album`.
    fn credited(id: u128, date: &str, name: &str, album: &str) -> ReleaseSummary {
        let mut edition = edition(id, Some("Official"), Some(date), 1);
        edition.artist_credit = credit(7, name);
        edition.release_group = Some(musicbrainz::model::ReleaseGroup {
            id: Uuid::from_u128(99),
            title: "Lost".to_owned(),
            primary_type: Some("Single".to_owned()),
            first_release_date: Some("2017-10-26".to_owned()),
            artist_credit: credit(7, album),
            score: None,
            release_count: None,
            secondary_types: Vec::new(),
        });
        edition
    }

    /// Tule's "Lost": MusicBrainz lists first a reissue credited by the
    /// artist's later name, Lost Sky, with the original's date and its own
    /// recording.
    #[test]
    fn the_edition_credited_as_the_album_beats_a_reissue_under_a_later_name() {
        let editions = [
            credited(1, "2017-10-26", "Lost Sky", "Tule"),
            credited(2, "2017-10-26", "Tule", "Tule"),
        ];
        assert_eq!(chosen(&editions), Some(2));
    }

    #[test]
    fn a_credit_differing_only_in_case_is_the_albums() {
        let editions = [
            credited(1, "2017-10-26", "Lost Sky", "Tule"),
            credited(2, "2017-10-27", "TULE", "Tule"),
        ];
        assert_eq!(chosen(&editions), Some(2));
    }

    #[test]
    fn prefers_the_most_common_track_count_over_the_earliest_edition() {
        let editions = [
            edition(1, Some("Official"), Some("1990-01-01"), 15),
            edition(2, Some("Official"), Some("1997-06-16"), 12),
            edition(3, Some("Official"), Some("1997-05-21"), 12),
            edition(4, Some("Official"), Some("2017-06-23"), 23),
        ];
        assert_eq!(chosen(&editions), Some(3));
    }

    #[test]
    fn an_exact_date_beats_a_vaguer_one_from_the_same_period() {
        let editions = [
            edition(1, Some("Official"), Some("1997"), 12),
            edition(2, Some("Official"), None, 12),
            edition(3, Some("Official"), Some("1997-05"), 12),
            edition(4, Some("Official"), Some("1997-05-21"), 12),
        ];
        assert_eq!(chosen(&editions), Some(4));
    }

    #[test]
    fn a_tie_in_track_counts_goes_to_the_shorter_edition() {
        let editions = [
            edition(1, Some("Official"), Some("2001-01-01"), 14),
            edition(2, Some("Official"), Some("2002-01-01"), 10),
        ];
        assert_eq!(chosen(&editions), Some(2));
    }

    #[test]
    fn unofficial_editions_are_only_used_when_nothing_else_exists() {
        let mixed = [
            edition(1, Some("Bootleg"), Some("1990-01-01"), 9),
            edition(2, Some("Bootleg"), Some("1991-01-01"), 9),
            edition(3, Some("Official"), Some("1995-01-01"), 11),
        ];
        assert_eq!(chosen(&mixed), Some(3));

        let bootlegs_only = [
            edition(1, Some("Bootleg"), Some("1991-01-01"), 9),
            edition(2, None, Some("1990-01-01"), 9),
        ];
        assert_eq!(chosen(&bootlegs_only), Some(2));
    }

    #[test]
    fn the_album_itself_is_chosen_over_an_earlier_instrumental_edition() {
        // Black Hole Superette, as MusicBrainz files it: the instrumentals
        // came out a day before the album, with as many tracks.
        let editions = [
            named(
                1,
                "Black Hole Superette Instrumentals",
                None,
                Some("Official"),
                Some("2025-05-29"),
                18,
            ),
            named(
                2,
                "Black Hole Superette",
                None,
                Some("Official"),
                Some("2025-05-30"),
                18,
            ),
            named(
                3,
                "Black Hole Superette",
                None,
                Some("Official"),
                Some("2025-05-30"),
                18,
            ),
        ];
        assert_eq!(chosen(&editions), Some(2));
    }

    #[test]
    fn a_cappella_karaoke_and_clean_editions_give_way_to_the_album() {
        for (title, disambiguation) in [
            ("Album (A Cappella)", None),
            ("Album (Acapellas)", None),
            ("Album (Karaoke Version)", None),
            ("Album", Some("clean")),
            ("Album", Some("edited version")),
            ("Album (Clean)", None),
            ("Album", Some("instrumental")),
        ] {
            let editions = [
                named(
                    1,
                    title,
                    disambiguation,
                    Some("Official"),
                    Some("2001-01-01"),
                    10,
                ),
                named(2, "Album", None, Some("Official"), Some("2001-01-02"), 10),
                named(
                    3,
                    "Album",
                    Some("explicit"),
                    Some("Official"),
                    Some("2001-02-01"),
                    10,
                ),
            ];
            assert_eq!(chosen(&editions), Some(2), "{title} {disambiguation:?}");
        }
    }

    #[test]
    fn the_standard_track_count_is_found_among_the_albums_own_editions() {
        // Three instrumental editions of 13 tracks would outnumber the
        // album's two of 12.
        let editions = [
            named(
                1,
                "Album Instrumentals",
                None,
                Some("Official"),
                Some("2001"),
                13,
            ),
            named(
                2,
                "Album Instrumentals",
                None,
                Some("Official"),
                Some("2002"),
                13,
            ),
            named(
                3,
                "Album Instrumentals",
                None,
                Some("Official"),
                Some("2003"),
                13,
            ),
            named(4, "Album", None, Some("Official"), Some("2004"), 12),
            named(5, "Album", None, Some("Official"), Some("2005"), 12),
        ];
        assert_eq!(chosen(&editions), Some(4));
    }

    #[test]
    fn an_album_of_instrumentals_keeps_its_own_editions() {
        // What every edition is called is the album's own name, even
        // "instrumentals" or "clean"; only an edition that adds to it is
        // another take.
        let instrumentals = [
            named(
                1,
                "Beats Instrumentals",
                None,
                Some("Official"),
                Some("2010-01-02"),
                12,
            ),
            named(
                2,
                "Beats Instrumentals",
                Some("clean"),
                Some("Official"),
                Some("2010-01-01"),
                12,
            ),
        ];
        assert_eq!(chosen(&instrumentals), Some(1));
        let called_clean = [
            named(1, "Clean", None, Some("Official"), Some("2018-03-02"), 11),
            named(2, "Clean", None, Some("Official"), Some("2018-03-01"), 11),
        ];
        assert_eq!(chosen(&called_clean), Some(2));
        // An album with nothing but another take of itself still has one.
        let only_instrumental = [named(
            1,
            "Album (Instrumental)",
            None,
            Some("Official"),
            Some("2001"),
            9,
        )];
        assert_eq!(chosen(&only_instrumental), Some(1));
    }

    #[test]
    fn an_official_instrumental_edition_beats_a_bootleg_of_the_album() {
        let editions = [
            named(1, "Album", None, Some("Bootleg"), Some("2000"), 10),
            named(
                2,
                "Album (Instrumental)",
                None,
                Some("Official"),
                Some("2001"),
                10,
            ),
        ];
        assert_eq!(chosen(&editions), Some(2));
    }

    #[test]
    fn editions_without_tracks_cannot_be_chosen() {
        assert_eq!(chosen(&[]), None);
        assert_eq!(
            chosen(&[edition(1, Some("Official"), Some("2000"), 0)]),
            None
        );
    }

    #[test]
    fn date_keys_sort_partial_dates_after_exact_ones() {
        let mut dates = [
            None,
            Some("1997"),
            Some("1997-05-21"),
            Some("1997-05"),
            Some("1996"),
        ];
        dates.sort_by_key(|date| date_sort_key(*date));
        assert_eq!(
            dates,
            [
                Some("1996"),
                Some("1997-05-21"),
                Some("1997-05"),
                Some("1997"),
                None
            ]
        );
    }
}
