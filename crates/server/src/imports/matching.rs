//! Telling whether something MusicBrainz, the catalog or YouTube Music has
//! is the song, or the album, that an export names.
//!
//! An export names a song as its service does: "Song - Remastered 2011",
//! "Song (feat. Someone)", by "Artist" or by "Artist - Topic". Nothing here
//! guesses: a song is taken for the one named only when its title, its
//! artist and whatever else is known of it agree, and otherwise the song
//! is left unfound.

use std::cmp::Reverse;

use uuid::Uuid;

use crate::fetch::{Candidate, Wanted, fits_well, lengths_match};
use crate::musicbrainz::model::{ArtistCredit, Recording, ReleaseGroup, display_credit};
use crate::names;

/// A song as an export names it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Named {
    pub title: String,
    pub artist: String,
    pub album: Option<String>,
    /// The song's own length, where the export says.
    pub duration_ms: Option<i64>,
}

impl Named {
    /// What `service`'s export means by these names. YouTube Music's
    /// history names uploads, "Artist - Song (Official Video)" by "Artist -
    /// Topic", which are read as searches read them.
    pub fn of(
        service: &str,
        title: &str,
        artist: &str,
        album: Option<&str>,
        duration_ms: Option<i64>,
    ) -> Self {
        let (title, artist) = if service == "youtube_music" {
            let named = names::clean(title, Some(artist).filter(|artist| !artist.is_empty()));
            (named.title, named.artist)
        } else {
            (title.trim().to_owned(), artist.trim().to_owned())
        };
        Self {
            title,
            artist,
            album: album
                .map(str::trim)
                .filter(|album| !album.is_empty())
                .map(str::to_owned),
            duration_ms: duration_ms.filter(|length| *length > 0),
        }
    }

    fn wanted(&self) -> Wanted {
        Wanted {
            title: self.title.clone(),
            artist: self.artist.clone(),
            duration_ms: self.duration_ms,
            album: self.album.clone(),
        }
    }
}

/// How sure a match must be.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Rule {
    /// For a song a list names, which will be put in a playlist or among
    /// the favorites, where a wrong song is heard: where the export names
    /// its album the recording must be on a release of that name, or be as
    /// long as the export says the song is.
    Strict,
    /// For a song only plays name, where a wrong song is a small error in a
    /// count: the title and the artist are enough, and a take named in
    /// other words ("Live at Wembley", "live, 1986") is the same take.
    Lenient,
}

/// Notes in a title that say which pressing it is and nothing of the song.
const PRESSINGS: &[&str] = &[
    "album version",
    "original version",
    "original",
    "original mix",
    "explicit",
    "explicit version",
    "clean",
    "clean version",
    "bonus track",
];

/// Words of a note on an album's name that say which edition it is.
const EDITIONS: &[&str] = &[
    "deluxe",
    "expanded",
    "edition",
    "anniversary",
    "bonus",
    "reissue",
    "special",
    "collector",
    "collectors",
    "explicit",
    "clean",
    "version",
];

fn is_pressing(note: &str) -> bool {
    let folded = names::key(note);
    PRESSINGS.contains(&folded.as_str())
        || folded.split(' ').any(|word| word.starts_with("remaster"))
}

fn is_edition(note: &str) -> bool {
    names::key(note)
        .split(' ')
        .any(|word| EDITIONS.contains(&word) || word.starts_with("remaster"))
}

/// `text` without its notes, in brackets or after a last dash, that
/// `is_note` says are only notes.
fn without(text: &str, is_note: impl Fn(&str) -> bool) -> String {
    let mut text = text.to_owned();
    for (open, close) in [('(', ')'), ('[', ']')] {
        let mut kept = String::with_capacity(text.len());
        let mut rest = text.as_str();
        while let Some(start) = rest.find(open) {
            let Some(length) = rest[start..].find(close) else {
                break;
            };
            let inside = &rest[start + 1..start + length];
            kept.push_str(&rest[..start]);
            if !is_note(inside) {
                kept.push_str(&rest[start..=start + length]);
            }
            rest = &rest[start + length + 1..];
        }
        kept.push_str(rest);
        text = kept;
    }
    for separator in [" - ", " – ", " — "] {
        if let Some((before, after)) = text.rsplit_once(separator)
            && is_note(after)
            && !before.trim().is_empty()
        {
            text = before.to_owned();
        }
    }
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// What a song's title is told by: folded, without what says only which
/// pressing it is. "Song - Remastered 2011" and "Song" are the same song;
/// "Song (Live)" is not.
pub fn told(title: &str) -> String {
    names::key(&without(title, is_pressing))
}

/// What an album's name is told by: folded, without what says only which
/// edition it is, as "(Deluxe Edition)" does.
pub fn told_album(album: &str) -> String {
    let told = names::key(&without(album, is_edition));
    if told.is_empty() {
        names::key(album)
    } else {
        told
    }
}

/// The part of a title before its first note in brackets or after a dash:
/// what MusicBrainz is asked for, so that the song is among what comes
/// back however its notes are written there.
pub fn base(title: &str) -> String {
    let title = title.trim();
    let cut = [" (", " [", " - ", " – ", " — "]
        .iter()
        .filter_map(|mark| title.find(mark))
        .min();
    match cut {
        Some(at) if title[..at].chars().any(char::is_alphanumeric) => title[..at].trim().to_owned(),
        _ => title.to_owned(),
    }
}

/// Whether two titles are of the same take of the same song.
pub fn titles_agree(ours: &str, theirs: &str, rule: Rule) -> bool {
    let (a, b) = (told(ours), told(theirs));
    if a.is_empty() || b.is_empty() {
        return false;
    }
    if names::stripped_takes(ours) != names::stripped_takes(theirs) {
        return false;
    }
    if a == b {
        return true;
    }
    // The same take, named in other words: "Live at Wembley", "live, 1986".
    let takes = names::versions(&without(ours, is_pressing));
    let base_ours = names::key(&base(ours));
    rule == Rule::Lenient
        && !takes.is_empty()
        && takes == names::versions(&without(theirs, is_pressing))
        && !base_ours.is_empty()
        && base_ours == names::key(&base(theirs))
}

/// Whether a name is one of several, as "A, B" or "A & B" is.
fn names_several(artist: &str) -> bool {
    let lower = artist.to_lowercase();
    [",", "&", ";", "/", " and ", " x ", " feat", " with "]
        .iter()
        .any(|mark| lower.contains(mark))
}

/// The first artist a name of several names, or the name itself: what
/// MusicBrainz and the catalog are asked for, since whoever else is named
/// may be credited there some other way.
pub fn first_named(artist: &str) -> &str {
    let cut = [
        ",", ";", " & ", " feat", " Feat", " FEAT", " ft.", " Ft.", " with ", " With ", " x ",
        " X ",
    ]
    .iter()
    .filter_map(|mark| artist.find(mark))
    .min();
    match cut {
        Some(at) if !artist[..at].trim().is_empty() => artist[..at].trim(),
        _ => artist.trim(),
    }
}

/// Whether two artists' names, as two places write them, are of the same
/// artist: the same folded, or one the first named of the other's several.
pub fn artists_agree(ours: &str, theirs: &str) -> bool {
    let (a, b) = (names::key(ours), names::key(theirs));
    if a.is_empty() || b.is_empty() {
        return false;
    }
    a == b
        || (names_several(ours) && a.starts_with(&format!("{b} ")))
        || (names_several(theirs) && b.starts_with(&format!("{a} ")))
}

/// The credited artist that `artist` names, if these credits are theirs.
pub fn credited(artist: &str, credits: &[ArtistCredit]) -> Option<Uuid> {
    let ours = names::key(artist);
    if ours.is_empty() {
        return None;
    }
    let named = |credit: &&ArtistCredit| {
        names::key(&credit.name) == ours || names::key(&credit.artist.name) == ours
    };
    if let Some(credit) = credits.iter().find(named) {
        return Some(credit.artist.id);
    }
    let first = credits.first()?;
    // All of them, as the export writes several: "A & B".
    if names::key(&display_credit(credits)) == ours {
        return Some(first.artist.id);
    }
    // The first of several the export names, where the rest are credited
    // some other way, or not at all.
    let theirs = names::key(&first.artist.name);
    (names_several(artist) && !theirs.is_empty() && ours.starts_with(&format!("{theirs} ")))
        .then_some(first.artist.id)
}

/// Whether the lengths agree, where both are known.
fn lengths_agree(ours: Option<i64>, theirs: Option<i64>) -> Option<bool> {
    Some(lengths_match(ours?, theirs?))
}

fn on_album(album: &str, recording: &Recording) -> bool {
    let ours = told_album(album);
    !ours.is_empty()
        && recording.releases.iter().any(|release| {
            told_album(&release.title) == ours
                || release
                    .release_group
                    .as_ref()
                    .and_then(|group| group.title.as_deref())
                    .is_some_and(|title| told_album(title) == ours)
        })
}

/// A recording taken for the song named, and the credited artist the
/// export's artist is.
#[derive(Debug, Clone, Copy)]
pub struct Chosen<'a> {
    pub recording: &'a Recording,
    pub artist: Uuid,
}

/// The recording among `found` that is the song named, if one is: the one
/// on the album named before any other, then the one on the most official
/// releases, which is the one most people mean.
pub fn choose_recording<'a>(
    named: &Named,
    found: &'a [Recording],
    rule: Rule,
) -> Option<Chosen<'a>> {
    found
        .iter()
        .filter_map(|recording| {
            if !titles_agree(&named.title, &recording.title, rule) {
                return None;
            }
            let artist = credited(&named.artist, &recording.artist_credit)?;
            let theirs = recording
                .length
                .and_then(|length| i64::try_from(length).ok());
            let lengths = lengths_agree(named.duration_ms, theirs);
            if lengths == Some(false) {
                return None;
            }
            let on_it = named
                .album
                .as_deref()
                .is_some_and(|album| on_album(album, recording));
            if rule == Rule::Strict && named.album.is_some() && !on_it && lengths != Some(true) {
                return None;
            }
            Some((on_it, recording, artist))
        })
        .min_by_key(|(on_it, recording, _)| {
            let official = recording
                .releases
                .iter()
                .filter(|release| release.status.as_deref() == Some("Official"))
                .count();
            (
                Reverse(*on_it),
                Reverse(official),
                Reverse(recording.score.unwrap_or(0)),
                recording
                    .first_release_date
                    .clone()
                    .unwrap_or_else(|| "9999".to_owned()),
            )
        })
        .map(|(_, recording, artist)| Chosen { recording, artist })
}

/// The release group among `found` that is the album named, if one is: an
/// album before an EP before a single, a studio one before a live one or a
/// compilation, then the one with the most editions.
pub fn choose_album<'a>(
    title: &str,
    artist: &str,
    found: &'a [ReleaseGroup],
) -> Option<&'a ReleaseGroup> {
    let ours = told_album(title);
    if ours.is_empty() {
        return None;
    }
    found
        .iter()
        .filter(|group| told_album(&group.title) == ours)
        .filter(|group| credited(artist, &group.artist_credit).is_some())
        .min_by_key(|group| {
            let kind = match group.primary_type.as_deref() {
                Some("Album") => 0,
                Some("EP") => 1,
                Some("Single") => 2,
                _ => 3,
            };
            (
                !group.secondary_types.is_empty(),
                kind,
                Reverse(group.release_count.unwrap_or(0)),
            )
        })
}

/// The song among what YouTube Music found that is the song named, if one
/// is: with its title, by its artist, and as long where its length is
/// known. Asked only for a list's song that MusicBrainz does not have.
pub fn choose_video<'a>(named: &Named, candidates: &'a [Candidate]) -> Option<&'a Candidate> {
    let wanted = named.wanted();
    candidates.iter().find(|candidate| {
        fits_well(&wanted, candidate)
            && titles_agree(&named.title, &candidate.title, Rule::Strict)
            && candidate
                .detail
                .as_deref()
                .is_some_and(|by| artists_agree(&named.artist, &names::clean_artist(by)))
    })
}

/// Whether a catalog track, by its title, an artist credited on it and its
/// length, is the song named.
pub fn is_track(named: &Named, title: &str, artist: &str, duration_ms: Option<i64>) -> bool {
    titles_agree(&named.title, title, Rule::Strict)
        && artists_agree(&named.artist, artist)
        && lengths_agree(named.duration_ms, duration_ms) != Some(false)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::musicbrainz::model::{Artist, RecordingRelease, RecordingReleaseGroup};

    /// An ID that stands for `name`, the same each time.
    fn id_of(name: &str) -> Uuid {
        let hash = name.bytes().fold(0xcbf2_9ce4_8422_2325_u128, |hash, byte| {
            (hash ^ u128::from(byte)).wrapping_mul(0x0100_0000_01b3)
        });
        Uuid::from_u128(hash)
    }

    fn credit(name: &str) -> ArtistCredit {
        ArtistCredit {
            name: name.to_owned(),
            joinphrase: String::new(),
            artist: Artist {
                id: id_of(name),
                name: name.to_owned(),
                sort_name: name.to_owned(),
                disambiguation: None,
                kind: None,
                country: None,
                score: None,
                provisional: false,
            },
        }
    }

    fn recording(title: &str, artist: &str, album: &str, length: Option<u64>) -> Recording {
        Recording {
            id: id_of(&format!("{title}{album}")),
            title: title.to_owned(),
            length,
            artist_credit: vec![credit(artist)],
            first_release_date: None,
            releases: vec![RecordingRelease {
                title: album.to_owned(),
                status: Some("Official".to_owned()),
                date: None,
                release_group: Some(RecordingReleaseGroup {
                    id: id_of(album),
                    title: Some(album.to_owned()),
                    primary_type: Some("Album".to_owned()),
                    secondary_types: None,
                }),
            }],
            score: Some(100),
        }
    }

    fn named(title: &str, artist: &str, album: Option<&str>, length: Option<i64>) -> Named {
        Named::of("spotify", title, artist, album, length)
    }

    #[test]
    fn a_pressing_note_does_not_make_another_song() {
        assert_eq!(told("Karma Police - Remastered 2011"), "karma police");
        assert_eq!(told("Karma Police (2009 Remaster)"), "karma police");
        assert_eq!(told("Karma Police [Explicit]"), "karma police");
        assert_eq!(told("Karma Police (feat. Someone)"), "karma police");
        assert_eq!(told("Karma Police (Live)"), "karma police live");
        assert_eq!(told_album("OK Computer (Deluxe Edition)"), "ok computer");
        assert_eq!(
            told_album("OK Computer OKNOTOK 1997 2017"),
            "ok computer oknotok 1997 2017"
        );
    }

    #[test]
    fn the_part_before_a_titles_notes_is_asked_for() {
        assert_eq!(base("Karma Police - Remastered 2011"), "Karma Police");
        assert_eq!(base("Karma Police (Live)"), "Karma Police");
        assert_eq!(base("Weird Fishes / Arpeggi"), "Weird Fishes / Arpeggi");
        assert_eq!(base("(Don't Fear) The Reaper"), "(Don't Fear) The Reaper");
    }

    #[test]
    fn another_take_is_another_song() {
        assert!(titles_agree(
            "Karma Police - Remastered",
            "Karma Police",
            Rule::Strict
        ));
        assert!(!titles_agree(
            "Karma Police",
            "Karma Police (live)",
            Rule::Strict
        ));
        assert!(!titles_agree(
            "Karma Police",
            "Karma Police (live)",
            Rule::Lenient
        ));
        assert!(!titles_agree(
            "Karma Police",
            "Karma Police (instrumental)",
            Rule::Lenient
        ));
        assert!(!titles_agree("Karma Police", "Karma", Rule::Lenient));
        // The same take in other words, for plays only.
        assert!(titles_agree(
            "Karma Police - Live at Glastonbury",
            "Karma Police (live, 1997-06-28: Glastonbury)",
            Rule::Lenient
        ));
        assert!(!titles_agree(
            "Karma Police - Live at Glastonbury",
            "Karma Police (live, 1997-06-28: Glastonbury)",
            Rule::Strict
        ));
        // A part is not a take.
        assert!(!titles_agree(
            "Shine On - Part 2",
            "Shine On",
            Rule::Lenient
        ));
    }

    #[test]
    fn the_artist_must_be_the_one_credited() {
        let credits = [credit("Radiohead")];
        assert!(credited("Radiohead", &credits).is_some());
        assert!(credited("radiohead", &credits).is_some());
        assert!(credited("Radiohead, Someone Else", &credits).is_some());
        assert!(credited("Radio", &credits).is_none());
        assert!(credited("Easy Star All-Stars", &credits).is_none());
        let two = [credit("Simon"), credit("Garfunkel")];
        assert!(credited("Garfunkel", &two).is_some());
    }

    #[test]
    fn the_first_of_several_artists_is_asked_for() {
        assert_eq!(first_named("JAY-Z, Kanye West"), "JAY-Z");
        assert_eq!(first_named("Simon & Garfunkel"), "Simon");
        assert_eq!(first_named("Radiohead"), "Radiohead");
        assert_eq!(first_named("AC/DC"), "AC/DC");
        assert_eq!(first_named(", Nobody"), ", Nobody");
    }

    #[test]
    fn a_lists_song_must_be_on_the_album_named_or_as_long() {
        let found = [
            recording("Karma Police", "Radiohead", "OK Computer", Some(264_000)),
            recording(
                "Karma Police",
                "Easy Star All-Stars",
                "Radiodread",
                Some(290_000),
            ),
            recording(
                "Karma Police (live)",
                "Radiohead",
                "Live in Berlin",
                Some(270_000),
            ),
        ];
        let on_album = named("Karma Police", "Radiohead", Some("OK Computer"), None);
        let chosen = choose_recording(&on_album, &found, Rule::Strict).unwrap();
        assert_eq!(chosen.recording.id, found[0].id);

        // An album MusicBrainz does not list it on: not for a list, unless
        // its length says it is the one.
        let elsewhere = named("Karma Police", "Radiohead", Some("The Best Of"), None);
        assert!(choose_recording(&elsewhere, &found, Rule::Strict).is_none());
        assert!(choose_recording(&elsewhere, &found, Rule::Lenient).is_some());
        let as_long = named(
            "Karma Police",
            "Radiohead",
            Some("The Best Of"),
            Some(263_000),
        );
        assert!(choose_recording(&as_long, &found, Rule::Strict).is_some());

        // Too long to be it, whatever its name.
        let too_long = named(
            "Karma Police",
            "Radiohead",
            Some("OK Computer"),
            Some(400_000),
        );
        assert!(choose_recording(&too_long, &found, Rule::Strict).is_none());
        assert!(choose_recording(&too_long, &found, Rule::Lenient).is_none());

        // Somebody else's, or another take: never.
        let cover = named("Karma Police", "Pete Rivera", None, None);
        assert!(choose_recording(&cover, &found, Rule::Lenient).is_none());
        let live = named("Karma Police - Live", "Radiohead", None, None);
        let chosen = choose_recording(&live, &found, Rule::Strict).unwrap();
        assert_eq!(chosen.recording.id, found[2].id);
    }

    #[test]
    fn an_album_is_chosen_before_a_single_of_its_name() {
        let group = |kind: &str, secondary: &[&str], count: u32| ReleaseGroup {
            id: id_of(&format!("{kind}{count}")),
            title: "In Rainbows".to_owned(),
            primary_type: Some(kind.to_owned()),
            first_release_date: None,
            artist_credit: vec![credit("Radiohead")],
            score: Some(100),
            release_count: Some(count),
            secondary_types: secondary.iter().map(|kind| (*kind).to_owned()).collect(),
        };
        let found = [
            group("Single", &[], 9),
            group("Album", &["Live"], 3),
            group("Album", &[], 2),
        ];
        let chosen = choose_album("In Rainbows (Deluxe Edition)", "Radiohead", &found).unwrap();
        assert_eq!(chosen.id, found[2].id);
        assert!(choose_album("In Rainbows", "Someone Else", &found).is_none());
        assert!(choose_album("In Rainbows Disk 2", "Radiohead", &found).is_none());
    }

    #[test]
    fn youtube_musics_names_are_read_as_uploads() {
        let named = Named::of(
            "youtube_music",
            "Radiohead - Karma Police (Official Video)",
            "Radiohead - Topic",
            None,
            None,
        );
        assert_eq!(named.title, "Karma Police");
        assert_eq!(named.artist, "Radiohead");
    }
}
