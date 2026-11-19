//! YouTube Music's answer to a search, made fit to show beside
//! MusicBrainz's: names cleaned, the same song found several times shown
//! once, what MusicBrainz found already left out, and the rest ranked by
//! what a person most likely means.

use serde::Serialize;
use uuid::Uuid;

use crate::fetch::youtube_music::{MusicRow, RowKind};
use crate::names;

/// The most offered.
const OFFERED: usize = 8;
/// Two songs as long as each other to within this are the same length.
const SAME_LENGTH_MS: i64 = 10_000;
/// Longer than this, an upload is likely a whole album or a mix.
const LONG_MS: i64 = 15 * 60 * 1000;
/// Shorter than this, likely a snippet.
const SHORT_MS: i64 = 30 * 1000;

/// A song from YouTube Music, as offered in search results.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Offered {
    /// Pass `https://music.youtube.com/watch?v=<video_id>` to `POST /links`
    /// to play or add it.
    pub video_id: String,
    pub title: String,
    pub artist: String,
    pub album: Option<String>,
    /// Its album on YouTube Music, to play or add the whole of by
    /// `POST /links`.
    pub album_link: Option<String>,
    /// The catalog's track for it, if it has been played or added before.
    pub track_id: Option<Uuid>,
    /// The album of the catalog that track is on: the fullest, if several.
    pub catalog_album_id: Option<Uuid>,
    pub duration_ms: Option<i64>,
    /// Whether it is a song as released, rather than a video as uploaded.
    pub official: bool,
    /// Its picture's address, for `GET /art/remote`.
    pub picture: Option<String>,
}

/// A song a search found elsewhere, to leave out of what is offered.
pub struct Known<'a> {
    pub title: &'a str,
    pub artist: &'a str,
    pub duration_ms: Option<i64>,
}

struct Scored {
    offered: Offered,
    key: (String, String),
    score: f64,
}

/// What to offer of YouTube Music's `rows` for the search `words`, best
/// first, leaving out the songs in `known`.
pub fn offer(rows: Vec<MusicRow>, words: &str, known: &[Known<'_>]) -> Vec<Offered> {
    let asked = names::key(words);
    let asked_words: Vec<&str> = asked.split(' ').filter(|word| !word.is_empty()).collect();
    if asked_words.is_empty() {
        return Vec::new();
    }
    let known: Vec<(String, String, Option<i64>)> = known
        .iter()
        .map(|song| {
            (
                names::key(song.title),
                names::key(song.artist),
                song.duration_ms,
            )
        })
        .collect();

    let mut best: Vec<Scored> = Vec::new();
    for row in rows {
        let credited = names::unique_artists(&row.artists);
        let named = names::clean(&row.title, credited.first().map(String::as_str));
        let artist = if credited.len() > 1 && row.kind == RowKind::Song {
            credited.join(", ")
        } else {
            named.artist.clone()
        };
        let key = (names::key(&named.artist), names::key(&named.title));
        if key.1.is_empty() {
            continue;
        }
        let video = row.kind == RowKind::Video;
        // MusicBrainz has it already, with its album and all. Anyone may
        // upload a video, so its channel need not be the artist: one of the
        // same title and length is the same song.
        let already = known.iter().any(|(title, by, length)| {
            let same_length = same_length(*length, row.duration_ms);
            *title == key.1
                && ((same_length != Some(false)
                    && (*by == key.0 || by.contains(&key.0) || key.0.contains(by.as_str())))
                    || (video && same_length == Some(true)))
        });
        if already {
            continue;
        }

        let score = score(&row, &named.title, &artist, &asked, &asked_words);
        let Some(score) = score else {
            continue;
        };
        let offered = Offered {
            video_id: row.video_id,
            title: named.title,
            artist,
            album: row.album,
            album_link: row
                .album_id
                .map(|id| format!("https://music.youtube.com/browse/{id}")),
            track_id: None,
            catalog_album_id: None,
            duration_ms: row.duration_ms,
            official: row.kind == RowKind::Song,
            picture: row.picture,
        };
        // The same song again, by the same artist, or, where either is a
        // video, of the same title and length: the song as released wins
        // over a video of it, and either over a worse-scored copy.
        let same = best.iter().position(|kept| {
            kept.key == key
                || ((video || !kept.offered.official)
                    && kept.key.1 == key.1
                    && same_length(kept.offered.duration_ms, offered.duration_ms) == Some(true))
        });
        let scored = Scored {
            offered,
            key,
            score,
        };
        match same {
            Some(index) => {
                let kept = &best[index];
                let better = (scored.offered.official && !kept.offered.official)
                    || (scored.offered.official == kept.offered.official
                        && scored.score > kept.score);
                if better {
                    best[index] = scored;
                }
            }
            None => best.push(scored),
        }
    }

    let mut offered = best;
    offered.sort_by(|a, b| b.score.total_cmp(&a.score).then_with(|| a.key.cmp(&b.key)));
    offered
        .into_iter()
        .take(OFFERED)
        .map(|scored| scored.offered)
        .collect()
}

/// Whether two lengths are the same, to within [`SAME_LENGTH_MS`], or
/// `None` where either is not known.
fn same_length(a: Option<i64>, b: Option<i64>) -> Option<bool> {
    Some((a? - b?).abs() <= SAME_LENGTH_MS)
}

/// How well a row answers the search, or `None` for one that hardly does:
/// most of the words asked for must be in its title, artist or album.
fn score(row: &MusicRow, title: &str, artist: &str, asked: &str, words: &[&str]) -> Option<f64> {
    let title_key = names::key(title);
    let about = format!(
        " {} {} {} ",
        title_key,
        names::key(artist),
        row.album.as_deref().map(names::key).unwrap_or_default()
    );
    let matched = words
        .iter()
        .filter(|word| about.contains(&format!(" {word} ")))
        .count();
    let share = matched as f64 / words.len() as f64;
    let in_title = words
        .iter()
        .any(|word| format!(" {title_key} ").contains(&format!(" {word} ")));
    if share <= 0.5 || !in_title {
        return None;
    }

    let mut score = share * 60.0;
    // The title is what was asked for, give or take the artist's name.
    if !title_key.is_empty() && format!(" {asked} ").contains(&format!(" {title_key} ")) {
        score += 15.0;
    }
    if row.kind == RowKind::Song {
        score += 20.0;
    }
    if let Some(plays) = row.plays {
        score += ((plays as f64 + 1.0).ln() * 2.0).min(40.0);
    }
    // Sped up, nightcore, karaoke and the like, unless asked for.
    for word in names::unwanted_in(title) {
        if !format!(" {asked} ").contains(&format!(" {word} ")) {
            score -= 40.0;
        }
    }
    let wants_long = ["full", "album", "ost", "soundtrack", "mix", "hour", "hours"]
        .iter()
        .any(|word| words.contains(word));
    match row.duration_ms {
        Some(length) if length > LONG_MS && !wants_long => score -= 25.0,
        Some(length) if length < SHORT_MS => score -= 15.0,
        _ => {}
    }
    Some(score)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn row(
        kind: RowKind,
        id: &str,
        title: &str,
        artist: &str,
        seconds: i64,
        plays: u64,
    ) -> MusicRow {
        MusicRow {
            kind,
            video_id: id.to_owned(),
            title: title.to_owned(),
            artists: vec![artist.to_owned()],
            album: None,
            album_id: None,
            duration_ms: Some(seconds * 1000),
            plays: Some(plays),
            picture: None,
        }
    }

    fn titles(offered: &[Offered]) -> Vec<(&str, &str, bool)> {
        offered
            .iter()
            .map(|song| (song.title.as_str(), song.artist.as_str(), song.official))
            .collect()
    }

    #[test]
    fn uploads_of_a_soundtrack_are_one_song_and_none_if_musicbrainz_has_it() {
        let rows = vec![
            row(
                RowKind::Video,
                "pRzpTZnzXWc",
                "Katawa Shoujo OST - Lullaby of Open Eyes",
                "Ravenholme",
                190,
                90_000,
            ),
            row(
                RowKind::Video,
                "-iSGn_VRH3w",
                "Katawa Shoujo OST #01 - Lullaby of Open Eyes",
                "ThePixelatedHero",
                190,
                40_000,
            ),
            row(
                RowKind::Video,
                "diT-a8foll8",
                "NicolArmarfi & CplCrud // Lullaby of Open Eyes",
                "NicolArmarfi",
                189,
                10_000,
            ),
            row(
                RowKind::Video,
                "4xT-FTgLHqU",
                "KATAWA SHOUJO ~ Lullaby Of Open Eyes (Piano Cover) + Sheet Music",
                "Michael Tai",
                199,
                5_000,
            ),
        ];
        let offered = offer(rows.clone(), "lullaby of open eyes", &[]);
        assert_eq!(offered[0].video_id, "pRzpTZnzXWc");
        assert_eq!(
            offered
                .iter()
                .filter(|song| song.title == "Lullaby of Open Eyes")
                .count(),
            1,
            "{offered:?}"
        );

        // MusicBrainz has it, by its composers: only the cover is left.
        let known = [Known {
            title: "Lullaby of Open Eyes",
            artist: "NicolArmarfi & CplCrud",
            duration_ms: Some(189_000),
        }];
        let offered = offer(rows, "lullaby of open eyes", &known);
        assert_eq!(
            offered
                .iter()
                .map(|song| song.video_id.as_str())
                .collect::<Vec<_>>(),
            ["4xT-FTgLHqU"]
        );
    }

    #[test]
    fn the_song_as_released_stands_for_its_videos() {
        let offered = offer(
            vec![
                row(
                    RowKind::Video,
                    "rc5zZYwzwaQ",
                    "DEMISE",
                    "bookworm",
                    124,
                    130_000,
                ),
                row(
                    RowKind::Song,
                    "qj9kRCH6VY0",
                    "DEMISE",
                    "bookworm",
                    124,
                    19_000,
                ),
                row(
                    RowKind::Video,
                    "v2",
                    "DEMISE (Official Video)",
                    "bookwormVEVO",
                    125,
                    4_000,
                ),
            ],
            "bookworm DEMISE",
            &[],
        );
        assert_eq!(titles(&offered), [("DEMISE", "bookworm", true)]);
        assert_eq!(offered[0].video_id, "qj9kRCH6VY0");
    }

    #[test]
    fn what_hardly_matches_is_left_out_and_the_rest_ranked() {
        let offered = offer(
            vec![
                row(
                    RowKind::Video,
                    "a",
                    "Bookworm Effects Diving Belles Demo",
                    "Get Offset",
                    643,
                    645,
                ),
                row(
                    RowKind::Song,
                    "b",
                    "Do Tha Bookworm",
                    "Darick Dds Spears",
                    308,
                    3,
                ),
                row(RowKind::Song, "c", "DEMISE", "bookworm", 124, 19_000),
                row(
                    RowKind::Video,
                    "d",
                    "Our Great Demise - Bookworm UHC",
                    "GeorgiaIsDad",
                    251,
                    900,
                ),
            ],
            "bookworm DEMISE",
            &[],
        );
        assert_eq!(offered[0].video_id, "c");
        // Half the words, or only in the artist, is not enough.
        assert!(
            !offered
                .iter()
                .any(|song| song.video_id == "a" || song.video_id == "b")
        );
    }

    #[test]
    fn takes_nobody_asked_for_sink() {
        let offered = offer(
            vec![
                row(
                    RowKind::Video,
                    "fast",
                    "Megalovania (Sped Up)",
                    "Somebody",
                    140,
                    9_000_000,
                ),
                row(
                    RowKind::Song,
                    "song",
                    "Megalovania",
                    "Toby Fox",
                    156,
                    2_000_000,
                ),
                row(
                    RowKind::Video,
                    "hour",
                    "Megalovania 10 Hours",
                    "Loops",
                    36_000,
                    5_000_000,
                ),
            ],
            "megalovania",
            &[],
        );
        assert_eq!(offered[0].video_id, "song");
        assert_eq!(offered.last().unwrap().video_id, "hour");
        // Asked for, it is not held against it.
        let asked = offer(
            vec![row(
                RowKind::Video,
                "fast",
                "Megalovania (Sped Up)",
                "Somebody",
                140,
                9_000,
            )],
            "megalovania sped up",
            &[],
        );
        assert_eq!(asked.len(), 1);
    }

    #[test]
    fn songs_musicbrainz_found_are_not_offered_again() {
        let offered = offer(
            vec![
                row(
                    RowKind::Song,
                    "a",
                    "Karma Police",
                    "Radiohead",
                    264,
                    100_000_000,
                ),
                row(
                    RowKind::Song,
                    "b",
                    "Karma Police (Live)",
                    "Radiohead",
                    300,
                    1_000_000,
                ),
            ],
            "radiohead karma police",
            &[Known {
                title: "Karma Police",
                artist: "Radiohead",
                duration_ms: Some(262_000),
            }],
        );
        assert_eq!(
            titles(&offered),
            [("Karma Police (Live)", "Radiohead", true)]
        );
    }
}
