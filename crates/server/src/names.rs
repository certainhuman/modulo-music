//! Making sense of the names YouTube and similar sites give songs: titles
//! dressed up as "Artist - Song (Official Video) [HD]", artists that are
//! channels called "Artist - Topic" or "ArtistVEVO". What is left is the
//! song's own title and artist, and a key to tell two uploads of the same
//! song by.

/// Words in brackets, or after a dash or bar, that say what an upload is
/// rather than what the song is called. Matched against the words alone,
/// lower-cased.
const DECORATIONS: &[&str] = &[
    "official video",
    "official music video",
    "official audio",
    "official lyric video",
    "official lyrics video",
    "official visualizer",
    "official visualiser",
    "official",
    "music video",
    "lyric video",
    "lyrics video",
    "lyrics",
    "with lyrics",
    "audio",
    "audio only",
    "visualizer",
    "visualiser",
    "video",
    "video oficial",
    "clip officiel",
    "hd",
    "hq",
    "4k",
    "mv",
    "m/v",
    "free download",
    "out now",
];

/// What makes a song another take of it, kept in its title and its key:
/// a live version is not the studio one.
const VERSIONS: &[&str] = &[
    "live",
    "remix",
    "mix",
    "acoustic",
    "instrumental",
    "demo",
    "edit",
    "version",
    "extended",
    "unplugged",
    "orchestral",
    "piano",
    "cover",
    "karaoke",
    "sped up",
    "slowed",
    "reverb",
    "nightcore",
    "8d",
    "bass boosted",
    "loop",
    "hour",
    "1 hour",
    "10 hours",
];

/// Takes that are rarely what a search means, unless it says so.
pub const UNWANTED: &[&str] = &[
    "sped up",
    "slowed",
    "reverb",
    "nightcore",
    "8d",
    "bass boosted",
    "karaoke",
    "reaction",
    "1 hour",
    "10 hours",
    "loop",
    "tutorial",
    "lesson",
];

/// Takes of a song without its voice, or with nothing but its voice, each
/// spelling with the take it names: the same length as the song and with
/// its title, so told apart by these words alone.
const STRIPPED: &[(&str, &str)] = &[
    ("instrumental", "instrumental"),
    ("instrumentals", "instrumental"),
    ("inst", "instrumental"),
    ("off vocal", "instrumental"),
    ("backing track", "instrumental"),
    ("no vocals", "instrumental"),
    ("without vocals", "instrumental"),
    ("acapella", "a cappella"),
    ("acapellas", "a cappella"),
    ("acappella", "a cappella"),
    ("a capella", "a cappella"),
    ("a cappella", "a cappella"),
    ("vocals only", "a cappella"),
    ("karaoke", "karaoke"),
];

/// The takes without the voice, or with only it, that `text` names
/// ("instrumental", "a cappella", "karaoke"), each once, in a fixed order.
pub fn stripped_takes(text: &str) -> Vec<&'static str> {
    let folded = format!(" {} ", key(text));
    let mut takes: Vec<&'static str> = STRIPPED
        .iter()
        .filter(|(spelling, _)| folded.contains(&format!(" {spelling} ")))
        .map(|(_, take)| *take)
        .collect();
    takes.sort_unstable();
    takes.dedup();
    takes
}

/// A song's title and artist, as an upload's name and channel give them.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Named {
    pub title: String,
    pub artist: String,
}

/// The artist behind a channel's name: "Radiohead - Topic", "RadioheadVEVO"
/// and "Radiohead Official" are all "Radiohead".
pub fn clean_artist(channel: &str) -> String {
    let mut name = channel.trim();
    for suffix in [" - Topic", " – Topic"] {
        if let Some(stripped) = name.strip_suffix(suffix) {
            name = stripped.trim();
        }
    }
    if let Some(stripped) = name
        .strip_suffix("VEVO")
        .or_else(|| name.strip_suffix("Vevo"))
        && !stripped.trim().is_empty()
    {
        name = stripped.trim();
    }
    for suffix in [" Official", " (Official)", " official"] {
        if let Some(stripped) = name.strip_suffix(suffix)
            && !stripped.trim().is_empty()
        {
            name = stripped.trim();
        }
    }
    name.to_owned()
}

/// The artists of a song, each once, in the order given: sites repeat them.
pub fn unique_artists(names: &[String]) -> Vec<String> {
    let mut seen = Vec::<String>::new();
    let mut unique = Vec::new();
    for name in names {
        let name = clean_artist(name);
        let folded = key(&name);
        if !name.is_empty() && !seen.contains(&folded) {
            seen.push(folded);
            unique.push(name);
        }
    }
    unique
}

/// The song an upload is of, from its title and the artist it is credited
/// to, if any: decorations go, and "Artist - Song" gives up its artist.
pub fn clean(title: &str, artist: Option<&str>) -> Named {
    let artist = artist.map(clean_artist).filter(|artist| !artist.is_empty());
    let mut title = strip_decorations(title.trim());

    // "Artist - Song": the part before the dash is the artist, where it is
    // the artist credited, or nobody is.
    let mut found_artist = artist.clone();
    for dash in [" - ", " – ", " — ", " // "] {
        if let Some((before, after)) = title.split_once(dash) {
            let before = before.trim();
            let after = after.trim();
            if before.is_empty() || after.is_empty() {
                continue;
            }
            // "Game OST #01 - Song", "Song - Game (OST)": the game is not
            // the artist, and not the song.
            if is_soundtrack(before) {
                title = after.to_owned();
                break;
            }
            if is_soundtrack(after) {
                title = before.to_owned();
                break;
            }
            let credited = artist.as_deref().map(key);
            if credited.as_deref() == Some(key(before).as_str())
                || credited.is_none()
                || artist
                    .as_deref()
                    .is_some_and(|artist| key(before).contains(&key(artist)))
            {
                if found_artist.is_none() {
                    found_artist = Some(before.to_owned());
                }
                title = after.to_owned();
            }
            break;
        }
    }
    let title = strip_decorations(&title);
    Named {
        title: if title.is_empty() {
            "Untitled".to_owned()
        } else {
            title
        },
        artist: found_artist.unwrap_or_else(|| "Unknown Artist".to_owned()),
    }
}

/// Whether part of an upload's name names a soundtrack, as "Katawa Shoujo
/// OST", "Celeste Original Soundtrack #03" or "Katawa Shoujo (OST)" do.
fn is_soundtrack(part: &str) -> bool {
    let folded = key(part);
    let mut words: Vec<&str> = folded.split(' ').filter(|word| !word.is_empty()).collect();
    while words
        .last()
        .is_some_and(|word| word.chars().all(|c| c.is_ascii_digit()))
    {
        words.pop();
    }
    words.len() >= 2 && matches!(words.last(), Some(&("ost" | "soundtrack" | "bgm")))
}

/// The title without what says what the upload is: "(Official Video)",
/// "[HD]", "| Lyrics". Brackets that say anything else, such as "(Live)"
/// or "(feat. Someone)", stay.
fn strip_decorations(title: &str) -> String {
    let mut text = title.to_owned();
    loop {
        let before = text.clone();
        // Bracketed, anywhere.
        for (open, close) in [('(', ')'), ('[', ']'), ('【', '】')] {
            let mut kept = String::with_capacity(text.len());
            let mut rest = text.as_str();
            while let Some(start) = rest.find(open) {
                let Some(length) = rest[start..].find(close) else {
                    break;
                };
                let inside = &rest[start + open.len_utf8()..start + length];
                kept.push_str(&rest[..start]);
                if !is_decoration(inside) {
                    kept.push_str(&rest[start..start + length + close.len_utf8()]);
                }
                rest = &rest[start + length + close.len_utf8()..];
            }
            kept.push_str(rest);
            text = kept;
        }
        // After a bar or a dash, at the end.
        for separator in [" | ", " // ", " - ", " – "] {
            if let Some((before, after)) = text.rsplit_once(separator)
                && is_decoration(after)
            {
                text = before.to_owned();
            }
        }
        text = text.split_whitespace().collect::<Vec<_>>().join(" ");
        if text == before {
            return text;
        }
    }
}

fn is_decoration(words: &str) -> bool {
    let words = words.trim().to_lowercase();
    DECORATIONS.contains(&words.as_str())
}

/// A name folded for comparing: lower case, letters and digits only, with
/// "feat." parts left out, so "Song (feat. X)" is "Song" by the same artist.
pub fn key(text: &str) -> String {
    let lower = text.to_lowercase();
    let without_featuring = cut_featuring(&lower);
    let mut folded = String::with_capacity(without_featuring.len());
    for c in without_featuring.chars() {
        if c.is_alphanumeric() {
            folded.extend(fold_accent(c));
        } else if !folded.ends_with(' ') && !folded.is_empty() {
            folded.push(' ');
        }
    }
    folded.trim().to_owned()
}

fn cut_featuring(text: &str) -> String {
    let mut text = text.to_owned();
    for marker in [
        "(feat.",
        "(ft.",
        "[feat.",
        "(featuring",
        " feat. ",
        " ft. ",
        " featuring ",
    ] {
        if let Some(at) = text.find(marker) {
            let end = match marker.chars().next() {
                Some('(') => text[at..].find(')').map(|end| at + end + 1),
                Some('[') => text[at..].find(']').map(|end| at + end + 1),
                _ => None,
            };
            text = match end {
                Some(end) => format!("{}{}", &text[..at], &text[end..]),
                None => text[..at].to_owned(),
            };
        }
    }
    text
}

/// A letter without its accent, for the accents names are most often
/// written with and without.
fn fold_accent(c: char) -> Option<char> {
    Some(match c {
        'à' | 'á' | 'â' | 'ã' | 'ä' | 'å' => 'a',
        'ç' => 'c',
        'è' | 'é' | 'ê' | 'ë' => 'e',
        'ì' | 'í' | 'î' | 'ï' => 'i',
        'ñ' => 'n',
        'ò' | 'ó' | 'ô' | 'õ' | 'ö' | 'ø' => 'o',
        'ù' | 'ú' | 'û' | 'ü' => 'u',
        'ý' | 'ÿ' => 'y',
        c => c,
    })
}

/// The takes a title names: "live", "remix", "sped up". A song's key keeps
/// them, so two takes stay apart.
pub fn versions(title: &str) -> Vec<&'static str> {
    let folded = format!(" {} ", key(title));
    VERSIONS
        .iter()
        .filter(|version| folded.contains(&format!(" {version} ")))
        .copied()
        .collect()
}

/// How many times `text` says "live", as a word of its own: once in "Song
/// (Live at Brixton)", twice in "Live Forever (Live)", never in "Alive".
pub fn live_count(text: &str) -> usize {
    key(text).split(' ').filter(|word| *word == "live").count()
}

/// Words that, anywhere in a release's name, say it was recorded at a
/// concert: "Live at Brixton Academy", "MTV Unplugged", "In Concert".
const CONCERT: &[&str] = &["live", "unplugged", "concert"];

/// Whether a release's name says it is a recording of a concert: by its
/// words, or by being named for a date, as "2010-09-26: Anoeta" is.
pub fn names_a_concert(release: &str) -> bool {
    let bytes = release.trim().as_bytes();
    let dated = bytes.len() >= 10
        && bytes[..4].iter().all(u8::is_ascii_digit)
        && bytes[4] == b'-'
        && bytes[7] == b'-';
    dated || key(release).split(' ').any(|word| CONCERT.contains(&word))
}

/// Whether `text` names a take that is rarely what a search means.
pub fn unwanted_in(text: &str) -> Vec<&'static str> {
    let folded = format!(" {} ", key(text));
    UNWANTED
        .iter()
        .filter(|word| folded.contains(&format!(" {word} ")))
        .copied()
        .collect()
}

/// A count as YouTube writes it, "19K plays", "1.2M views", "530 views".
pub fn count(text: &str) -> Option<u64> {
    let number = text.split_whitespace().next()?;
    let (digits, scale) = match number.chars().last()? {
        'K' | 'k' => (&number[..number.len() - 1], 1_000.0),
        'M' | 'm' => (&number[..number.len() - 1], 1_000_000.0),
        'B' | 'b' => (&number[..number.len() - 1], 1_000_000_000.0),
        _ => (number, 1.0),
    };
    let value: f64 = digits.replace(',', "").parse().ok()?;
    Some((value * scale).round() as u64)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn named(title: &str, artist: &str) -> Named {
        Named {
            title: title.to_owned(),
            artist: artist.to_owned(),
        }
    }

    #[test]
    fn channels_give_their_artists() {
        assert_eq!(clean_artist("Radiohead - Topic"), "Radiohead");
        assert_eq!(clean_artist("RadioheadVEVO"), "Radiohead");
        assert_eq!(clean_artist("Radiohead Official"), "Radiohead");
        assert_eq!(clean_artist("bookworm"), "bookworm");
        assert_eq!(clean_artist("VEVO"), "VEVO");
    }

    #[test]
    fn repeated_artists_are_named_once() {
        let names = ["bookworm", "bookworm", "Bookworm - Topic", "En3my"].map(str::to_owned);
        assert_eq!(unique_artists(&names), ["bookworm", "En3my"]);
    }

    #[test]
    fn a_soundtrack_is_neither_the_artist_nor_the_song() {
        for upload in [
            "Katawa Shoujo OST - Lullaby of Open Eyes",
            "Katawa Shoujo OST #01 - Lullaby of Open Eyes",
            "Lullaby of Open Eyes - Katawa Shoujo (OST)",
            "Lullaby of Open Eyes - Katawa Shoujo OST",
        ] {
            assert_eq!(
                clean(upload, Some("Ravenholme")),
                named("Lullaby of Open Eyes", "Ravenholme"),
                "{upload}"
            );
        }
        // A song called "OST" stays one.
        assert_eq!(clean("OST", Some("Someone")), named("OST", "Someone"));
    }

    #[test]
    fn a_double_slash_parts_artist_and_song() {
        assert_eq!(
            clean("NicolArmarfi & CplCrud // Lullaby of Open Eyes", None),
            named("Lullaby of Open Eyes", "NicolArmarfi & CplCrud")
        );
    }

    #[test]
    fn decorations_go_and_takes_stay() {
        assert_eq!(
            clean("DEMISE (Official Video)", Some("bookworm")),
            named("DEMISE", "bookworm")
        );
        assert_eq!(
            clean(
                "Karma Police [Official Music Video] [HD]",
                Some("RadioheadVEVO")
            ),
            named("Karma Police", "Radiohead")
        );
        assert_eq!(
            clean("Song Name | Lyrics", Some("Someone")),
            named("Song Name", "Someone")
        );
        assert_eq!(
            clean("Creep (Live at Glastonbury)", Some("Radiohead")),
            named("Creep (Live at Glastonbury)", "Radiohead")
        );
        assert_eq!(
            clean("Caligari (feat. En3my)", Some("bookworm.")),
            named("Caligari (feat. En3my)", "bookworm.")
        );
    }

    #[test]
    fn artist_dash_song_gives_up_its_artist() {
        assert_eq!(
            clean("Radiohead - Creep (Official Audio)", Some("Some Uploader")),
            named("Radiohead - Creep", "Some Uploader")
        );
        assert_eq!(
            clean("Radiohead - Creep (Official Audio)", Some("RadioheadVEVO")),
            named("Creep", "Radiohead")
        );
        assert_eq!(
            clean("Toby Fox - Megalovania", None),
            named("Megalovania", "Toby Fox")
        );
        // A dash that is part of the title, with the artist credited, stays.
        assert_eq!(
            clean("Radiohead - Creep", Some("Thom Yorke")),
            named("Radiohead - Creep", "Thom Yorke")
        );
        // But a soundtrack before it is not the song's name.
        assert_eq!(
            clean(
                "Love and Death: Bitten OST - Castle High Intensity",
                Some("Roamer Tummy")
            ),
            named("Castle High Intensity", "Roamer Tummy")
        );
    }

    #[test]
    fn keys_tell_the_same_song_apart_from_another_take() {
        assert_eq!(key("Caligari (feat. En3my)"), key("caligari"));
        assert_eq!(key("Beyoncé"), key("Beyonce"));
        assert_eq!(key("DEMISE!"), key("demise"));
        assert_ne!(key("Creep (Live)"), key("Creep"));
        assert_eq!(
            versions("Creep (Acoustic Version)"),
            ["acoustic", "version"]
        );
        assert!(versions("Creep").is_empty());
        assert_eq!(unwanted_in("Song (Sped Up)"), ["sped up"]);
        assert_eq!(unwanted_in("Song (slowed + reverb)"), ["slowed", "reverb"]);
    }

    #[test]
    fn takes_without_the_voice_are_named_however_they_are_spelled() {
        for title in [
            "Secret Knock (Instrumental)",
            "Secret Knock - instrumental",
            "Black Hole Superette Instrumentals",
            "Secret Knock (Inst.)",
            "Secret Knock (Off Vocal)",
        ] {
            assert_eq!(stripped_takes(title), ["instrumental"], "{title}");
        }
        assert_eq!(stripped_takes("Song (Acapella)"), ["a cappella"]);
        assert_eq!(stripped_takes("Song [A Cappella]"), ["a cappella"]);
        assert_eq!(stripped_takes("Song (Karaoke Version)"), ["karaoke"]);
        assert_eq!(
            stripped_takes("Song (Instrumental) (Karaoke)"),
            ["instrumental", "karaoke"]
        );
        // Words that merely contain one are not it.
        assert!(stripped_takes("Instrumentalist").is_empty());
        assert!(stripped_takes("Institution").is_empty());
        assert!(stripped_takes("Secret Knock").is_empty());
    }

    #[test]
    fn live_is_counted_as_a_word_of_its_own() {
        assert_eq!(
            live_count("Settle (Live at Brixton Academy, London, 2012)"),
            1
        );
        assert_eq!(live_count("Song - LIVE"), 1);
        assert_eq!(live_count("Live Forever (Live at Knebworth)"), 2);
        assert_eq!(live_count("Alive"), 0);
        assert_eq!(live_count("Delivered"), 0);
        assert_eq!(live_count("Settle"), 0);
    }

    #[test]
    fn concerts_are_told_by_their_releases_names() {
        for release in [
            "Live at Brixton Academy",
            "Beacon (Live)",
            "MTV Unplugged in New York",
            "In Concert",
            "Live/Dead",
            "2010-09-26: Anoeta, San Sebastián",
        ] {
            assert!(names_a_concert(release), "{release}");
        }
        for release in ["Beacon", "Alive", "1999", "Black Hole Superette"] {
            assert!(!names_a_concert(release), "{release}");
        }
    }

    #[test]
    fn counts_are_read_as_youtube_writes_them() {
        assert_eq!(count("19K plays"), Some(19_000));
        assert_eq!(count("1.2M views"), Some(1_200_000));
        assert_eq!(count("530 views"), Some(530));
        assert_eq!(count("1,234 views"), Some(1_234));
        assert_eq!(count("views"), None);
    }
}
