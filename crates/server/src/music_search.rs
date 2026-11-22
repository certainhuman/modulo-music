//! YouTube Music's answer to a search, made fit to show beside
//! MusicBrainz's: names cleaned, the same song found several times shown
//! once, what MusicBrainz found already left out, and the rest ranked by
//! what a person most likely means. Its albums are offered the same way,
//! and its playlists on their own.

use serde::Serialize;
use uuid::Uuid;

use crate::fetch::youtube_music::{ListKind, MusicList, MusicRow, RowKind};
use crate::names;

/// The most offered.
const OFFERED: usize = 8;
/// The most albums offered.
const ALBUMS_OFFERED: usize = 8;
/// The most playlists offered.
const PLAYLISTS_OFFERED: usize = 20;
/// What a playlist named with any of these is, rather than music: uploads
/// of a film, or talk about one.
const NOT_MUSIC: [&str; 6] = [
    "full movie",
    "dubbed",
    "explained",
    "trailer",
    "reaction",
    "episode",
];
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

/// An album, single or EP from YouTube Music, as offered in search results.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct OfferedAlbum {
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
}

/// A playlist from YouTube Music, as offered in search results.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct OfferedPlaylist {
    /// Its page: pass it to `POST /links/preview` to see its songs, and to
    /// `POST /links/playlist` to play or save it.
    pub link: String,
    pub title: String,
    /// Who made it: a person's channel, or YouTube Music.
    pub owner: String,
    /// Whether YouTube Music made it.
    pub featured: bool,
    /// How many songs it has, where YouTube Music says.
    pub songs: Option<u64>,
    /// How often it has been played, where YouTube Music says.
    pub views: Option<u64>,
    /// Its picture's address, for `GET /art/remote`.
    pub picture: Option<String>,
}

/// An album a search found elsewhere, to leave out of what is offered.
pub struct KnownAlbum<'a> {
    pub title: &'a str,
    pub artist: &'a str,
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

/// What to offer of YouTube Music's albums `lists` for the search `words`,
/// leaving out those in `known`. YouTube Music's order mostly stands, as
/// it knows what is listened to, but an album comes before a single that
/// shares its words.
pub fn offer_albums(
    lists: Vec<MusicList>,
    words: &str,
    known: &[KnownAlbum<'_>],
) -> Vec<OfferedAlbum> {
    let asked = names::key(words);
    let asked_words: Vec<&str> = asked.split(' ').filter(|word| !word.is_empty()).collect();
    if asked_words.is_empty() {
        return Vec::new();
    }
    let known: Vec<(String, String)> = known
        .iter()
        .map(|album| (names::key(album.title), names::key(album.artist)))
        .collect();
    let mut seen = Vec::new();
    let mut offered: Vec<(f64, OfferedAlbum)> = Vec::new();
    for (index, list) in lists.into_iter().enumerate() {
        // Nothing of it would play.
        if list.kind != ListKind::Album || list.premium {
            continue;
        }
        let artist = names::unique_artists(&list.by).join(", ");
        let key = (names::key(&list.title), names::key(&artist));
        if key.0.is_empty() || seen.contains(&key) {
            continue;
        }
        seen.push(key.clone());
        let already = known.iter().any(|(title, by)| {
            *title == key.0
                && (*by == key.1 || by.contains(&key.1) || key.1.contains(by.as_str()))
        });
        if already {
            continue;
        }
        let Some(share) = share_asked(&key.0, &key.1, &asked_words) else {
            continue;
        };
        let mut score = share * 60.0 + order_points(index);
        score += match list.label.as_str() {
            "Album" => 15.0,
            "EP" => 5.0,
            _ => 0.0,
        };
        if format!(" {asked} ").contains(&format!(" {} ", key.0)) {
            score += 5.0;
        }
        if names::unwanted_in(&list.title)
            .iter()
            .any(|word| !asked_words.contains(word))
        {
            score -= 40.0;
        }
        offered.push((
            score,
            OfferedAlbum {
                link: list.link(),
                title: list.title,
                artist,
                kind: list.label,
                year: list.year,
                picture: list.picture,
            },
        ));
    }
    // Stable, so equal points keep YouTube Music's order.
    offered.sort_by(|(a, _), (b, _)| b.total_cmp(a));
    offered
        .into_iter()
        .take(ALBUMS_OFFERED)
        .map(|(_, album)| album)
        .collect()
}

/// What to offer of YouTube Music's playlists `lists` for the search
/// `words`: those named for what was searched, best first, without
/// uploads of films and the like. Anyone may make a playlist, so how often
/// one has been played counts for much, and YouTube Music's own count for
/// more.
pub fn offer_playlists(lists: Vec<MusicList>, words: &str) -> Vec<OfferedPlaylist> {
    let asked = names::key(words);
    let asked_words: Vec<&str> = asked.split(' ').filter(|word| !word.is_empty()).collect();
    if asked_words.is_empty() {
        return Vec::new();
    }
    let mut seen: Vec<String> = Vec::new();
    let mut offered: Vec<(f64, OfferedPlaylist)> = Vec::new();
    // How many of YouTube Music's own, and of people's, came before.
    let mut before = (0, 0);
    for list in lists {
        if list.kind != ListKind::Playlist || list.premium || seen.contains(&list.id) {
            continue;
        }
        seen.push(list.id.clone());
        let counter = if list.featured {
            &mut before.0
        } else {
            &mut before.1
        };
        let index = *counter;
        *counter += 1;
        let title = names::key(&list.title);
        let owner = list.by.join(" ");
        let folded = format!(" {title} ");
        let not_music = NOT_MUSIC.iter().any(|phrase| {
            folded.contains(&format!(" {phrase} ")) && !format!(" {asked} ").contains(&format!(" {phrase} "))
        });
        if not_music {
            continue;
        }
        let Some(share) = share_asked(&title, &names::key(&owner), &asked_words) else {
            continue;
        };
        let mut score = share * 60.0 + order_points(index);
        if list.featured {
            score += 30.0;
        }
        if let Some(views) = list.views {
            score += ((views as f64 + 1.0).ln() * 2.0).min(30.0);
        }
        offered.push((
            score,
            OfferedPlaylist {
                link: list.link(),
                title: list.title,
                owner,
                featured: list.featured,
                songs: list.songs,
                views: list.views,
                picture: list.picture,
            },
        ));
    }
    offered.sort_by(|(a, _), (b, _)| b.total_cmp(a));
    offered
        .into_iter()
        .take(PLAYLISTS_OFFERED)
        .map(|(_, playlist)| playlist)
        .collect()
}

/// The share of the words searched for that a list's title, or `by` (its
/// artist or maker), has: `None` where it hardly answers the search, as
/// more than half must be there, one of them in the title.
fn share_asked(title: &str, by: &str, asked: &[&str]) -> Option<f64> {
    let about = format!(" {title} {by} ");
    let in_title = format!(" {title} ");
    let matched = asked
        .iter()
        .filter(|word| about.contains(&format!(" {word} ")))
        .count();
    let share = matched as f64 / asked.len() as f64;
    let any_in_title = asked
        .iter()
        .any(|word| in_title.contains(&format!(" {word} ")));
    (share > 0.5 && any_in_title).then_some(share)
}

/// Points for coming `index`th (from 0) in YouTube Music's answer: 20 for
/// the first, two fewer for each after, none from the eleventh.
fn order_points(index: usize) -> f64 {
    20.0 - 2.0 * (index.min(10) as f64)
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

    fn album(id: &str, title: &str, label: &str, by: &str) -> MusicList {
        MusicList {
            kind: ListKind::Album,
            id: id.to_owned(),
            title: title.to_owned(),
            label: label.to_owned(),
            by: vec![by.to_owned()],
            year: None,
            songs: None,
            views: None,
            featured: false,
            premium: false,
            picture: None,
        }
    }

    fn playlist(id: &str, title: &str, by: &str, views: Option<u64>, featured: bool) -> MusicList {
        MusicList {
            kind: ListKind::Playlist,
            id: id.to_owned(),
            title: title.to_owned(),
            label: "Playlist".to_owned(),
            by: vec![by.to_owned()],
            year: None,
            songs: None,
            views,
            featured,
            premium: false,
            picture: None,
        }
    }

    fn album_titles(offered: &[OfferedAlbum]) -> Vec<(&str, &str)> {
        offered
            .iter()
            .map(|album| (album.title.as_str(), album.artist.as_str()))
            .collect()
    }

    #[test]
    fn an_album_comes_before_singles_that_share_its_words() {
        let offered = offer_albums(
            vec![
                album("MPREb_soundtrack1", "The Wind Rises Soundtrack", "Album", "Joe Hisaishi"),
                album("MPREb_pianocover", "The Wind Rises", "Single", "Yara Liz"),
                album("MPREb_otherone01", "The Wind Rises", "Single", "Luna Grey"),
            ],
            "the wind rises",
            &[],
        );

        assert_eq!(
            album_titles(&offered),
            [
                ("The Wind Rises Soundtrack", "Joe Hisaishi"),
                ("The Wind Rises", "Yara Liz"),
                ("The Wind Rises", "Luna Grey"),
            ]
        );
        assert_eq!(offered[0].link, "https://music.youtube.com/browse/MPREb_soundtrack1");
    }

    #[test]
    fn albums_musicbrainz_found_or_that_hardly_answer_are_left_out() {
        let offered = offer_albums(
            vec![
                album("MPREb_okcomputer", "OK Computer", "Album", "Radiohead"),
                album("MPREb_okcompute2", "OK Computer", "Album", "Radiohead"),
                album("MPREb_kidaaaaaaa", "Kid A", "Album", "Radiohead"),
                album("MPREb_okcomputer3", "OK Computer (Nightcore)", "Single", "Someone"),
                album("MPREb_lemaitre00", "Ok Computer", "Single", "Lemaitre"),
            ],
            "ok computer",
            &[KnownAlbum {
                title: "OK Computer",
                artist: "Radiohead",
            }],
        );

        // Radiohead's is MusicBrainz's, Kid A is not what was asked, and
        // a nightcore take comes last.
        assert_eq!(
            album_titles(&offered),
            [
                ("Ok Computer", "Lemaitre"),
                ("OK Computer (Nightcore)", "Someone"),
            ]
        );
    }

    #[test]
    fn what_only_youtube_music_premium_plays_is_left_out() {
        let soundtrack = MusicList {
            premium: true,
            ..album("MPREb_soundtrack1", "The Wind Rises Soundtrack", "Album", "Joe Hisaishi")
        };
        let cover = album("MPREb_pianocover", "The Wind Rises", "Single", "Yara Liz");

        let offered = offer_albums(vec![soundtrack, cover], "the wind rises", &[]);

        assert_eq!(album_titles(&offered), [("The Wind Rises", "Yara Liz")]);
    }

    #[test]
    fn playlists_of_the_film_and_of_other_things_are_left_out() {
        let offered = offer_playlists(
            vec![
                playlist("RDCLAK5uy_hendrix", "Presenting Jimi Hendrix", "YouTube Music", None, true),
                playlist("PLfullmovie00001", "the wind rises full movie in hindi", "Someone", None, false),
                playlist("PLsoundtrack0001", "The Wind Rises Soundtrack", "Denver Pascua", Some(36_000), false),
                playlist("PLghibli00000001", "All Studio Ghibli Songs", "lúthien", Some(7_300), false),
            ],
            "the wind rises",
        );

        assert_eq!(offered.len(), 1, "{offered:#?}");
        assert_eq!(offered[0].title, "The Wind Rises Soundtrack");
        assert_eq!(offered[0].owner, "Denver Pascua");
        assert_eq!(
            offered[0].link,
            "https://music.youtube.com/playlist?list=PLsoundtrack0001"
        );
    }

    #[test]
    fn a_playlist_much_played_or_youtube_musics_own_comes_first() {
        let offered = offer_playlists(
            vec![
                playlist("RDCLAK5uy_ghibli01", "Studio Ghibli Essentials", "YouTube Music", None, true),
                playlist("PLfewviews000001", "studio ghibli", "Someone", Some(12), false),
                playlist("PLmanyviews00001", "Studio Ghibli Piano", "Someone else", Some(250_000), false),
                // The same playlist twice is offered once.
                playlist("PLfewviews000001", "studio ghibli", "Someone", Some(12), false),
            ],
            "studio ghibli",
        );

        let titles: Vec<&str> = offered.iter().map(|list| list.title.as_str()).collect();
        assert_eq!(
            titles,
            ["Studio Ghibli Essentials", "Studio Ghibli Piano", "studio ghibli"]
        );
        assert!(offered[0].featured);
    }

    #[test]
    fn a_film_asked_for_by_name_is_offered() {
        let offered = offer_playlists(
            vec![playlist("PLfullmovie00001", "The Wind Rises full movie", "Someone", None, false)],
            "the wind rises full movie",
        );

        assert_eq!(offered.len(), 1);
    }
}
