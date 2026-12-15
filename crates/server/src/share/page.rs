//! What a share link shows: its page, with a player; the small player other
//! sites put in a frame; the card Discord draws from the page; the oEmbed
//! answer other sites ask for; and the page of a link that has ended.
//!
//! Everything a page says comes from the catalog, so all of it is escaped:
//! as HTML in the page, as Discord's markdown in the card. A page says
//! nothing of whose link it is.

use std::fmt::Write as _;
use std::sync::LazyLock;

use serde_json::{Value, json};
use sha2::{Digest, Sha256};

use super::art::Colors;
use super::download::Format;
use super::{Kind, Shared, SharedTrack};

/// The stylesheet, script, typeface and spacer every page uses, served at
/// `/s/_/`.
pub const STYLESHEET: &str = include_str!("assets/share.css");
pub const SCRIPT: &str = include_str!("assets/share.js");
/// A listen party's page's script: it follows what the host plays.
pub const PARTY_SCRIPT: &str = include_str!("assets/party.js");
/// Lyrics in place of the cover, for both pages' scripts.
pub const LYRICS_SCRIPT: &str = include_str!("assets/lyrics.js");
/// The app's own icon, as a browser's tab shows it and a phone keeps it.
pub const ICON_SVG: &[u8] = include_bytes!("../../../../app/web/favicon.svg");
pub const ICON_PNG: &[u8] = include_bytes!("../../../../app/web/favicon.png");
pub const TOUCH_ICON: &[u8] = include_bytes!("../../../../app/web/icons/apple-touch-icon.png");

/// The stylesheet and scripts, as a few hex digits of their hash, asked
/// for with them: they are kept for an hour, and a browser holding older
/// ones fetches them again once the server has new ones.
static ASSETS: LazyLock<String> = LazyLock::new(|| {
    let hash = Sha256::new()
        .chain_update(STYLESHEET)
        .chain_update(SCRIPT)
        .chain_update(PARTY_SCRIPT)
        .chain_update(LYRICS_SCRIPT)
        .finalize();
    hash[..6].iter().map(|byte| format!("{byte:02x}")).collect()
});
/// The app's own typeface, so a page looks like the app.
pub const TYPEFACE: &[u8] = include_bytes!("../../../../app/assets/fonts/Figtree-Variable.ttf");
/// A clear picture as wide as a card should be: see [`card`].
pub const SPACER: &[u8] = include_bytes!("assets/spacer.png");
/// How wide a card is, in pixels: its clear picture's width, and a song's
/// cover's in it.
pub const CARD_WIDTH: u32 = 352;

/// Discord reads no more of a card than this, in bytes.
const MOST_CARD_BYTES: usize = 3000;
/// Songs a card lists before "and N more".
const MOST_CARD_ROWS: usize = 8;

const PLAY: &str = "M8 5v14l11-7z";
/// Lines of text: Lyrics.
const LYRICS: &str = "M14 17H4v2h10v-2zm6-8H4v2h16V9zM4 15h16v-2H4v2zM4 5v2h16V5H4z";

/// The icon every page asks for, under `/s/_/` as all a link needs is.
const ICONS: &str = r#"<link rel="icon" type="image/svg+xml" href="/s/_/icon.svg"><link rel="icon" type="image/png" href="/s/_/icon.png"><link rel="apple-touch-icon" href="/s/_/touch-icon.png">"#;

/// Where the lyrics of what plays take the cover's place, its size, once
/// Lyrics is pressed. The box keeps still; the lines scroll inside it.
const LYRICS_BOX: &str =
    r#"<div class="cover lyrics" id="lyrics" aria-label="Lyrics"><div class="lines"></div></div>"#;

/// Lyrics, shown once the song playing is found to have them.
fn lyrics_button() -> String {
    format!(
        r#"<button class="pill lyrics-btn" id="lyrics-btn" aria-pressed="false" hidden>{}Lyrics</button>"#,
        icon(LYRICS)
    )
}
/// A party's Listen.
const HEADPHONES: &str = "M12 3a9 9 0 0 0-9 9v7a2 2 0 0 0 2 2h3v-8H5v-1a7 7 0 0 1 14 0v1h-3v8h3a2 2 0 0 0 2-2v-7a9 9 0 0 0-9-9z";
const DOWNLOAD: &str = "M5 20h14v-2H5v2zM19 9h-4V3H9v6H5l7 7 7-7z";
/// Download's menu, opening under it.
const CHEVRON: &str = "M7 10l5 5 5-5z";
const VOLUME: &str = "M3 9v6h4l5 5V4L7 9H3zm13.5 3A4.5 4.5 0 0 0 14 8v8a4.47 4.47 0 0 0 2.5-4zM14 3.23v2.06a7 7 0 0 1 0 13.42v2.06A9 9 0 0 0 14 3.23z";

/// What every rendering of a link needs.
pub struct Context<'a> {
    /// Where the world reaches the server, without a trailing slash.
    pub base: &'a str,
    pub token: &'a str,
    pub shared: &'a Shared,
    pub colors: &'a Colors,
    /// Whether there is a picture of what is shared.
    pub cover: bool,
    /// When the link ends, in Unix seconds; `None` if it does not.
    pub expires_at: Option<i64>,
    /// For the page's own `<style>`, which its policy lets run.
    pub nonce: &'a str,
    /// The smaller files its songs may be downloaded as, besides their own.
    pub downloads: &'a [Format],
}

impl Context<'_> {
    fn page(&self) -> String {
        format!("{}/s/{}", self.base, self.token)
    }

    /// The address of a thing under the link, from the page.
    fn under(&self, rest: &str) -> String {
        format!("/s/{}/{rest}", self.token)
    }

    fn absolute(&self, rest: &str) -> String {
        format!("{}/s/{}/{rest}", self.base, self.token)
    }
}

/// `text` safe in HTML, as text or in a quoted attribute.
pub fn escape(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            c => out.push(c),
        }
    }
    out
}

/// `text` as itself in Discord's markdown.
pub fn markdown(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        if matches!(
            c,
            '\\' | '*'
                | '_'
                | '~'
                | '`'
                | '|'
                | '>'
                | '#'
                | '['
                | ']'
                | '('
                | ')'
                | '<'
                | '-'
                | ':'
                | '@'
        ) {
            out.push('\\');
        }
        // Line breaks in a name would start new lines of the card.
        out.push(if c.is_control() { ' ' } else { c });
    }
    out
}

/// `text` cut to `most` characters, with "…" where it was cut.
pub fn clip(text: &str, most: usize) -> String {
    if text.chars().count() <= most {
        return text.to_owned();
    }
    let kept: String = text.chars().take(most - 1).collect();
    format!("{}…", kept.trim_end())
}

/// A length as `m:ss`, or nothing when it is not known.
pub fn minutes(ms: Option<i64>) -> String {
    match ms {
        Some(ms) if ms > 0 => {
            let seconds = (ms + 500) / 1000;
            format!("{}:{:02}", seconds / 60, seconds % 60)
        }
        _ => String::new(),
    }
}

/// A list's whole length in words: "12 min", "1 h 4 min".
fn length_in_words(ms: i64) -> String {
    let minutes = (ms + 30_000) / 60_000;
    if minutes < 60 {
        format!("{minutes} min")
    } else {
        format!("{} h {} min", minutes / 60, minutes % 60)
    }
}

fn songs(count: usize) -> String {
    if count == 1 {
        "1 song".to_owned()
    } else {
        format!("{count} songs")
    }
}

/// "3 Dec", in UTC, for Unix seconds.
pub fn day_and_month(unix: i64) -> String {
    const MONTHS: [&str; 12] = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ];
    // Howard Hinnant's days-to-civil.
    let days = unix.div_euclid(86_400) + 719_468;
    let era = days.div_euclid(146_097);
    let doe = days - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    format!("{day} {}", MONTHS[(month - 1) as usize])
}

fn ends_words(expires_at: Option<i64>) -> Option<String> {
    expires_at.map(|at| format!("Link ends {}", day_and_month(at)))
}

fn icon(path: &str) -> String {
    format!(r#"<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="{path}"/></svg>"#)
}

/// The line under a page's name, and the card's: who, from where, how long.
pub fn summary(shared: &Shared) -> String {
    let count = format!(
        "{}, {}",
        songs(shared.tracks.len()),
        length_in_words(shared.total_ms())
    );
    match shared.kind {
        Kind::Song => {
            let track = &shared.tracks[0];
            [
                Some(track.artist.clone()),
                track.album.clone(),
                Some(minutes(track.duration_ms)),
            ]
            .into_iter()
            .flatten()
            .filter(|part| !part.is_empty())
            .collect::<Vec<_>>()
            .join(" · ")
        }
        Kind::Album => [shared.artist.clone(), shared.year.clone(), Some(count)]
            .into_iter()
            .flatten()
            .filter(|part| !part.is_empty())
            .collect::<Vec<_>>()
            .join(" · "),
        Kind::Playlist => format!("Playlist · {count}"),
    }
}

/// What a page is called in a browser's tab and elsewhere.
fn document_title(shared: &Shared) -> String {
    match &shared.artist {
        Some(artist) if !artist.is_empty() => format!("{} by {artist}", shared.title),
        _ => shared.title.clone(),
    }
}

/// The songs as the page's script takes them.
fn track_data(ctx: &Context<'_>) -> String {
    let tracks: Vec<Value> = ctx
        .shared
        .tracks
        .iter()
        .map(|track| {
            json!({
                "title": track.title,
                "artist": track.artist,
                "album": track.album,
                "seconds": track.duration_ms.map_or(0, |ms| (ms + 500) / 1000),
                "src": ctx.under(&format!("tracks/{}/audio", track.id)),
                "cover": ctx.under(&format!("tracks/{}/cover.jpg", track.id)),
                "thumb": ctx.under(&format!("tracks/{}/cover.jpg?size=small", track.id)),
                "lyrics": ctx.under(&format!("tracks/{}/lyrics", track.id)),
                "file": ctx.under(&format!("tracks/{}/audio?download=1", track.id)),
                "download": ctx.under(&format!("tracks/{}/download", track.id)),
            })
        })
        .collect();
    let formats: Vec<Value> = ctx
        .downloads
        .iter()
        .map(|format| json!({ "format": format.name(), "label": format.label(), "kbps": format.kbps() }))
        .collect();
    // Inside a <script>, no "<" may start a tag.
    json!({ "tracks": tracks, "formats": formats })
        .to_string()
        .replace('<', "\\u003c")
}

/// What other sites read to show the link: Open Graph and Twitter's tags,
/// the browser's color, oEmbed's address, and Discord's card.
fn head_tags(ctx: &Context<'_>) -> String {
    let shared = ctx.shared;
    let page = ctx.page();
    let line = summary(shared);
    let oembed = format!(
        "{}/oembed?url={}&format=json",
        ctx.base,
        percent_encode(&page)
    );
    let og_type = match shared.kind {
        Kind::Song => "music.song",
        Kind::Album => "music.album",
        Kind::Playlist => "music.playlist",
    };
    let mut tags = String::new();
    let mut tag = |text: String| {
        tags.push_str(&text);
        tags.push('\n');
    };
    tag(format!(
        r#"<meta name="description" content="{}">"#,
        escape(&line)
    ));
    tag(r#"<meta name="robots" content="noindex, nofollow">"#.to_owned());
    tag(r#"<meta property="og:site_name" content="modulo">"#.to_owned());
    tag(format!(r#"<meta property="og:type" content="{og_type}">"#));
    tag(format!(
        r#"<meta property="og:title" content="{}">"#,
        escape(&shared.title)
    ));
    tag(format!(
        r#"<meta property="og:description" content="{}">"#,
        escape(&line)
    ));
    tag(format!(
        r#"<meta property="og:url" content="{}">"#,
        escape(&page)
    ));
    if ctx.cover {
        tag(format!(
            r#"<meta property="og:image" content="{}">"#,
            escape(&ctx.absolute("cover.jpg"))
        ));
        tag(r#"<meta property="og:image:width" content="1200">"#.to_owned());
        tag(r#"<meta property="og:image:height" content="1200">"#.to_owned());
        tag(format!(
            r#"<meta property="og:image:alt" content="Cover of {}">"#,
            escape(&shared.title)
        ));
    }
    tag(r#"<meta name="twitter:card" content="summary_large_image">"#.to_owned());
    tag(format!(
        r#"<meta name="theme-color" content="{}">"#,
        ctx.colors.card
    ));
    tag(format!(
        r#"<link rel="alternate" type="application/json+oembed" href="{}" title="{}">"#,
        escape(&oembed),
        escape(&shared.title)
    ));
    tag(format!(
        r#"<script id="discord:component-embed" type="application/json">{}</script>"#,
        card(ctx)
    ));
    tags
}

/// `text` with everything but unreserved characters percent-encoded, for a
/// query parameter.
fn percent_encode(text: &str) -> String {
    let mut out = String::with_capacity(text.len() * 3);
    for byte in text.bytes() {
        if byte.is_ascii_alphanumeric() || b"-_.~".contains(&byte) {
            out.push(char::from(byte));
        } else {
            let _ = write!(out, "%{byte:02X}");
        }
    }
    out
}

fn head(ctx: &Context<'_>, extra_style: &str) -> String {
    let assets = &*ASSETS;
    format!(
        r#"<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>{title}</title>
{tags}{icons}<link rel="stylesheet" href="/s/_/share.css?v={assets}">
<style nonce="{nonce}">:root{{--tint:{tint};--accent:{accent}}}{extra_style}</style>
</head>
"#,
        title = escape(&document_title(ctx.shared)),
        tags = head_tags(ctx),
        icons = ICONS,
        nonce = ctx.nonce,
        tint = ctx.colors.tint,
        accent = ctx.colors.accent,
    )
}

fn top_row(ctx: &Context<'_>, class: &str) -> String {
    format!(
        r#"<div class="{class}"><span class="wordmark">modulo</span><span>{}</span></div>"#,
        ends_words(ctx.expires_at).unwrap_or_default()
    )
}

fn script(ctx: &Context<'_>) -> String {
    let assets = &*ASSETS;
    format!(
        r#"<script type="application/json" id="share-data">{}</script>
<script src="/s/_/lyrics.js?v={assets}"></script>
<script src="/s/_/share.js?v={assets}"></script>
</body>
</html>
"#,
        track_data(ctx)
    )
}

fn row(ctx: &Context<'_>, n: usize, track: &SharedTrack, download: bool) -> String {
    let who = match (&ctx.shared.kind, &ctx.shared.artist) {
        (Kind::Album, Some(artist)) if &track.artist == artist => "",
        _ => track.artist.as_str(),
    };
    let who = if who.is_empty() {
        String::new()
    } else {
        format!(r#"<div class="a">{}</div>"#, escape(who))
    };
    let download = if download {
        format!(
            r#"<a class="icon-btn dl" href="{}" download aria-haspopup="menu" aria-label="Download {}" title="Download">{}</a>"#,
            ctx.under(&format!("tracks/{}/audio?download=1", track.id)),
            escape(&track.title),
            icon(DOWNLOAD)
        )
    } else {
        String::new()
    };
    format!(
        r#"<li class="row" data-i="{i}"><span class="num"><span class="n">{n}</span><span class="play-on-hover">{play}</span></span><span class="name"><div class="t">{title}</div>{who}</span><span class="dur">{length}</span>{download}</li>"#,
        i = n - 1,
        play = icon(PLAY),
        title = escape(&track.title),
        length = minutes(track.duration_ms),
    )
}

/// A link's page: a song's is its player; an album's or a playlist's lists
/// its songs above a player bar.
pub fn page(ctx: &Context<'_>) -> String {
    match ctx.shared.kind {
        Kind::Song => song_page(ctx),
        Kind::Album | Kind::Playlist => list_page(ctx),
    }
}

fn backdrop(ctx: &Context<'_>, selector: &str) -> String {
    if !ctx.cover {
        return String::new();
    }
    format!(
        r#"{selector}{{background-image:url("{}")}}"#,
        ctx.under("cover.jpg")
    )
}

/// The picture at the top of a page, or a plain square without one.
fn cover_image(ctx: &Context<'_>, size: u32, title: &str) -> String {
    if ctx.cover {
        format!(
            r#"<img class="cover" src="{}" width="{size}" height="{size}" alt="Cover of {}">"#,
            ctx.under("cover.jpg"),
            escape(title)
        )
    } else {
        r#"<div class="cover placeholder" role="img" aria-label="No cover"></div>"#.to_owned()
    }
}

fn song_page(ctx: &Context<'_>) -> String {
    let track = &ctx.shared.tracks[0];
    let download = format!(
        r#"<a class="pill dl-pill" href="{}" download aria-haspopup="menu">{}Download{}</a>"#,
        ctx.under(&format!("tracks/{}/audio?download=1", track.id)),
        icon(DOWNLOAD),
        icon(CHEVRON)
    );
    format!(
        r#"{head}<body>
<div class="solo">
<div class="backdrop"></div>
{top}
<main class="card">
{cover}{lyrics_box}
<div class="side">
<div class="kind">Song</div>
<h1 class="title">{title}</h1>
<div class="byline"><b>{artist}</b></div>
<div class="from">{album}</div>
<div class="seek"><span class="time now">0:00</span><input type="range" min="0" max="1000" value="0" aria-label="Position"><span class="time all">{length}</span></div>
<div class="actions"><button class="play-big" id="play-big" aria-label="Play">{play}</button><span class="pills">{download}{lyrics}</span></div>
</div>
</main>
</div>
<audio id="audio" preload="metadata"></audio>
{script}"#,
        head = head(ctx, &backdrop(ctx, ".solo .backdrop")),
        top = top_row(ctx, "top-mark"),
        cover = cover_image(ctx, 320, &track.title),
        lyrics_box = LYRICS_BOX,
        lyrics = lyrics_button(),
        title = escape(&track.title),
        artist = escape(&track.artist),
        album = escape(track.album.as_deref().unwrap_or_default()),
        length = minutes(track.duration_ms),
        play = icon(PLAY),
        script = script(ctx),
    )
}

fn list_page(ctx: &Context<'_>) -> String {
    let shared = ctx.shared;
    let count = format!(
        "{}, {}",
        songs(shared.tracks.len()),
        length_in_words(shared.total_ms())
    );
    let byline = match (shared.kind, &shared.artist) {
        (Kind::Album, Some(artist)) => {
            let mut parts = vec![format!("<b>{}</b>", escape(artist))];
            parts.extend(shared.year.as_deref().map(escape));
            parts.push(count);
            parts.join(" · ")
        }
        _ => count,
    };
    let kind = if shared.kind == Kind::Album {
        "Album"
    } else {
        "Playlist"
    };
    let rows: String = shared
        .tracks
        .iter()
        .enumerate()
        .map(|(i, track)| row(ctx, i + 1, track, true))
        .collect();
    let first = shared.tracks.first();
    format!(
        r#"{head}<body>
<div class="page"><div class="backdrop"></div><div class="wrap">
{top}
<header class="hero">
{cover}{lyrics_box}
<div class="text">
<div class="kind">{kind}</div>
<h1 class="title">{title}</h1>
<div class="byline">{byline}</div>
<div class="actions">{lyrics}<span class="spacer"></span><button class="play-big" id="play-big" aria-label="Play">{play}</button></div>
</div>
</header>
<ol class="tracks">{rows}</ol>
</div></div>
<div class="bar" id="bar">
<div class="np"><img id="bar-cover" src="{thumb}" alt=""><div><div class="t" id="bar-title">{first_title}</div><div class="a" id="bar-artist">{first_artist}</div></div></div>
<div class="center">
<div class="controls">
<button class="icon-btn" id="prev" aria-label="Previous"><svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="M6 6h2v12H6zm3.5 6 8.5 6V6z"/></svg></button>
<button class="play-small" id="toggle" aria-label="Play">{play}</button>
<button class="icon-btn" id="next" aria-label="Next"><svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="M6 18l8.5-6L6 6v12zM16 6v12h2V6h-2z"/></svg></button>
</div>
<div class="seek"><span class="time now">0:00</span><input type="range" min="0" max="1000" value="0" aria-label="Position"><span class="time all">{first_length}</span></div>
</div>
<div class="right"><button class="icon-btn" id="mute" aria-label="Mute"><svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path id="mute-path" d="{volume}"/></svg></button><input type="range" class="vol" id="vol" min="0" max="100" value="80" aria-label="Volume"></div>
</div>
<audio id="audio" preload="none"></audio>
{script}"#,
        head = head(ctx, &backdrop(ctx, ".page > .backdrop")),
        top = top_row(ctx, "topbar"),
        cover = cover_image(ctx, 232, &shared.title),
        lyrics_box = LYRICS_BOX,
        lyrics = lyrics_button(),
        title = escape(&shared.title),
        play = icon(PLAY),
        thumb = first.map_or_else(String::new, |track| ctx
            .under(&format!("tracks/{}/cover.jpg?size=small", track.id))),
        first_title = first.map_or_else(String::new, |track| escape(&track.title)),
        first_artist = first.map_or_else(String::new, |track| escape(&track.artist)),
        first_length = minutes(first.and_then(|track| track.duration_ms)),
        volume = VOLUME,
        script = script(ctx),
    )
}

/// The small player other sites frame: 152 pixels tall for a song, 352
/// for a list.
pub fn embed(ctx: &Context<'_>) -> String {
    let assets = &*ASSETS;
    let shared = ctx.shared;
    let sub = match (shared.kind, &shared.artist) {
        (Kind::Song, Some(artist)) => artist.clone(),
        (Kind::Album, Some(artist)) => format!("{artist} · {}", songs(shared.tracks.len())),
        _ => format!("Playlist · {}", songs(shared.tracks.len())),
    };
    let rows = if shared.kind == Kind::Song {
        String::new()
    } else {
        let rows: String = shared
            .tracks
            .iter()
            .enumerate()
            .map(|(i, track)| row(ctx, i + 1, track, false))
            .collect();
        format!(r#"<ol class="list">{rows}</ol>"#)
    };
    format!(
        r#"<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex, nofollow">
<title>{title}</title>
<link rel="stylesheet" href="/s/_/share.css?v={assets}">
<style nonce="{nonce}">.embed{{--etint:{tint};--eaccent:{accent}}}</style>
</head>
<body class="embed-page">
<div class="embed">
<div class="top">
{thumb}
<div class="info">
<div class="head"><div class="names"><a class="et" id="embed-title" href="{page}" target="_blank" rel="noopener">{title}</a><div class="ea">{sub}</div></div>
<a class="wordmark" href="{page}" target="_blank" rel="noopener" title="Open in modulo">modulo</a></div>
<div class="eplay"><button class="play-small" id="embed-play" aria-label="Play">{play}</button>
<div class="seek"><span class="time now">0:00</span><input type="range" min="0" max="1000" value="0" aria-label="Position"><span class="time all">{length}</span></div></div>
</div>
</div>
{rows}
</div>
<audio id="audio" preload="none"></audio>
{script}"#,
        title = escape(&shared.title),
        nonce = ctx.nonce,
        tint = ctx.colors.tint,
        accent = ctx.colors.accent,
        thumb = if ctx.cover {
            format!(
                r#"<img src="{}" alt="Cover of {}">"#,
                ctx.under("cover.jpg?size=small"),
                escape(&shared.title)
            )
        } else {
            r#"<div class="cover placeholder"></div>"#.to_owned()
        },
        page = escape(&ctx.page()),
        sub = escape(&sub),
        play = icon(PLAY),
        length = minutes(shared.tracks.first().and_then(|track| track.duration_ms)),
        script = script(ctx),
    )
}

/// What every link that does not work shows, whatever the reason.
pub fn ended() -> &'static str {
    static PAGE: LazyLock<String> = LazyLock::new(|| {
        format!(
            r#"<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex, nofollow">
<title>Link ended</title>
{}<link rel="stylesheet" href="/s/_/share.css?v={}">
</head>
<body><div class="ended"><div><div class="wordmark">modulo</div><h1>This link has ended.</h1><p>Ask whoever sent it for a new one.</p></div></div></body>
</html>
"#,
            ICONS, *ASSETS
        )
    });
    &PAGE
}

/// Discord's card for the link, as the JSON its page carries.
///
/// One layout for each kind. A song: its name as a link to the page, who and
/// from where, then its cover, then Open player and Download.
/// An album or a playlist: the same header with the cover beside it and how
/// many songs and how long, a line, then a row a song with its length on a
/// button at the right that opens the page at that song. Last, when the link
/// ends. A clear picture at the very end makes every card [`CARD_WIDTH`]
/// wide, as a card is otherwise as wide as what is in it. Discord shows a
/// picture at its own size from the card's left, so a song's cover is made
/// that wide, to fill the card, and the words kept from widening it.
pub fn card(ctx: &Context<'_>) -> String {
    let mut rows = MOST_CARD_ROWS;
    loop {
        let json = card_with(ctx, rows).to_string().replace('<', "\\u003c");
        if json.len() <= MOST_CARD_BYTES || rows == 0 {
            return json;
        }
        rows -= 1;
    }
}

fn card_with(ctx: &Context<'_>, most_rows: usize) -> Value {
    let shared = ctx.shared;
    let page = ctx.page();
    let title = format!("### [{}]({page})", markdown(&clip(&shared.title, 30)));
    let mut parts = Vec::new();
    match shared.kind {
        Kind::Song => {
            let track = &shared.tracks[0];
            // Who and from where, short enough not to widen the card, then
            // how long.
            let from = [Some(track.artist.clone()), track.album.clone()]
                .into_iter()
                .flatten()
                .filter(|part| !part.is_empty())
                .collect::<Vec<_>>()
                .join(" · ");
            let line = [clip(&from, 40), minutes(track.duration_ms)]
                .into_iter()
                .filter(|part| !part.is_empty())
                .collect::<Vec<_>>()
                .join(" · ");
            parts.push(json!({ "type": 10, "content": format!("{title}\n{}", markdown(&line)) }));
            if ctx.cover {
                parts.push(json!({ "type": 12, "items": [{
                    "media": { "url": ctx.absolute("cover.jpg?size=card") },
                    "description": clip(&format!("Cover of {} by {}", track.title, track.artist), 200),
                }]}));
            }
            parts.push(json!({ "type": 1, "components": [
                { "type": 2, "style": 5, "label": "Open player", "url": page },
                { "type": 2, "style": 5, "label": "Download",
                  "url": ctx.absolute(&format!("tracks/{}/audio?download=1", track.id)) },
            ]}));
        }
        Kind::Album | Kind::Playlist => {
            let what = match (shared.kind, &shared.artist) {
                (Kind::Album, Some(artist)) => [Some(artist.clone()), shared.year.clone()]
                    .into_iter()
                    .flatten()
                    .collect::<Vec<_>>()
                    .join(" · "),
                _ => "Playlist".to_owned(),
            };
            let count = format!(
                "{} · {}",
                songs(shared.tracks.len()),
                length_in_words(shared.total_ms())
            );
            let header = json!({ "type": 10, "content": format!("{title}\n{}\n-# {count}", markdown(&what)) });
            parts.push(if !ctx.cover {
                header
            } else {
                json!({ "type": 9, "components": [header], "accessory": {
                    "type": 11,
                    "media": { "url": ctx.absolute("cover.jpg") },
                    "description": clip(&format!("Cover of {}", shared.title), 200),
                }})
            });
            parts.push(json!({ "type": 14, "divider": true, "spacing": 1 }));
            let shown = if shared.tracks.len() <= most_rows + 1 {
                shared.tracks.len()
            } else {
                most_rows
            };
            for (i, track) in shared.tracks.iter().take(shown).enumerate() {
                let name = match shared.kind {
                    Kind::Album => track.title.clone(),
                    _ => format!("{} · {}", track.title, track.artist),
                };
                let text = json!({ "type": 10, "content": format!("{}. {}", i + 1, markdown(&clip(&name, 38))) });
                let length = minutes(track.duration_ms);
                parts.push(if length.is_empty() {
                    text
                } else {
                    json!({ "type": 9, "components": [text], "accessory": {
                        "type": 2, "style": 5, "label": length, "url": format!("{page}?play={}", i + 1),
                    }})
                });
            }
            if shown < shared.tracks.len() {
                parts.push(json!({ "type": 10, "content": format!("-# and {} more", shared.tracks.len() - shown) }));
            }
        }
    }
    let ends = match ctx.expires_at {
        Some(at) => format!("-# modulo · link ends {}", day_and_month(at)),
        None => "-# modulo".to_owned(),
    };
    parts.push(json!({ "type": 10, "content": ends }));
    parts.push(json!({ "type": 12, "items": [{ "media": { "url": format!("{}/s/_/spacer.png", ctx.base) } }] }));
    json!({ "component": {
        "type": 17,
        "accent_color": ctx.colors.card_number(),
        "components": parts,
    }})
}

/// The oEmbed answer for the link: the small player in a frame, no wider
/// than `max_width` nor taller than `max_height` when asked.
pub fn oembed(
    ctx: &Context<'_>,
    max_width: Option<u32>,
    max_height: Option<u32>,
    cache_age: i64,
) -> Value {
    let shared = ctx.shared;
    let mut width = 560u32;
    let mut height = if shared.kind == Kind::Song {
        152u32
    } else {
        352
    };
    if let Some(max) = max_width {
        width = width.min(max.max(200));
    }
    if let Some(max) = max_height {
        height = height.min(max.max(120));
    }
    let html = format!(
        r#"<iframe src="{}" width="{width}" height="{height}" style="border:0;border-radius:12px" allow="autoplay; encrypted-media" loading="lazy" title="{}"></iframe>"#,
        escape(&ctx.absolute("embed")),
        escape(&shared.title),
    );
    let mut answer = json!({
        "version": "1.0",
        "type": "rich",
        "provider_name": "modulo",
        "provider_url": format!("{}/", ctx.base),
        "title": document_title(shared),
        "html": html,
        "width": width,
        "height": height,
        "cache_age": cache_age,
    });
    if let Some(artist) = shared.artist.as_ref().filter(|artist| !artist.is_empty()) {
        answer["author_name"] = json!(artist);
    }
    if ctx.cover {
        answer["thumbnail_url"] = json!(ctx.absolute("cover.jpg"));
        answer["thumbnail_width"] = json!(1200);
        answer["thumbnail_height"] = json!(1200);
    }
    answer
}

/// A song a listen party plays now or next, as someone with its link is
/// told of it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PartySong {
    /// Its track ID in the host's queue: what its audio and cover are asked
    /// for by.
    pub id: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_ms: Option<i64>,
}

/// What a listen party's page needs.
pub struct PartyContext<'a> {
    pub base: &'a str,
    pub token: &'a str,
    pub colors: &'a Colors,
    /// Whether the song playing has a picture.
    pub cover: bool,
    /// The song playing, then the next few.
    pub songs: &'a [PartySong],
    pub nonce: &'a str,
}

impl PartyContext<'_> {
    fn page(&self) -> String {
        format!("{}/s/{}", self.base, self.token)
    }

    fn under(&self, rest: &str) -> String {
        format!("/s/{}/{rest}", self.token)
    }
}

/// A listen party's oEmbed answer: a link, with the cover of what plays,
/// soon stale; who hosts it is not said.
pub fn party_oembed(ctx: &PartyContext<'_>) -> Value {
    let mut answer = json!({
        "version": "1.0",
        "type": "link",
        "provider_name": "modulo",
        "provider_url": format!("{}/", ctx.base),
        "title": "Listen party",
        "cache_age": 60,
    });
    if ctx.cover {
        answer["thumbnail_url"] = json!(format!("{}/cover.jpg", ctx.page()));
        answer["thumbnail_width"] = json!(1200);
        answer["thumbnail_height"] = json!(1200);
    }
    answer
}

/// "Title · Artist" of what plays, or that nothing does yet.
fn now_line(songs: &[PartySong]) -> String {
    let line = songs.first().map_or_else(Vec::new, |song| {
        [song.title.as_str(), song.artist.as_str()]
            .into_iter()
            .filter(|part| !part.is_empty())
            .collect()
    });
    if line.is_empty() {
        "Nothing playing yet".to_owned()
    } else {
        line.join(" · ")
    }
}

/// A listen party's page: what plays now, large, then what plays next.
/// Its script listens along once Join is pressed, and keeps it all up to
/// date; nothing on it says who is in the party.
pub fn party_page(ctx: &PartyContext<'_>) -> String {
    let now = ctx.songs.first();
    let line = now_line(ctx.songs);
    let mut tags = String::new();
    let mut tag = |text: String| {
        tags.push_str(&text);
        tags.push('\n');
    };
    tag(format!(
        r#"<meta name="description" content="{}">"#,
        escape(&line)
    ));
    tag(r#"<meta name="robots" content="noindex, nofollow">"#.to_owned());
    tag(r#"<meta property="og:site_name" content="modulo">"#.to_owned());
    tag(r#"<meta property="og:type" content="website">"#.to_owned());
    tag(r#"<meta property="og:title" content="Listen party">"#.to_owned());
    tag(format!(
        r#"<meta property="og:description" content="{}">"#,
        escape(&line)
    ));
    tag(format!(
        r#"<meta property="og:url" content="{}">"#,
        escape(&ctx.page())
    ));
    if ctx.cover {
        tag(format!(
            r#"<meta property="og:image" content="{}/s/{}/cover.jpg">"#,
            ctx.base, ctx.token
        ));
        tag(r#"<meta property="og:image:width" content="1200">"#.to_owned());
        tag(r#"<meta property="og:image:height" content="1200">"#.to_owned());
    }
    tag(r#"<meta name="twitter:card" content="summary">"#.to_owned());
    tag(format!(
        r#"<meta name="theme-color" content="{}">"#,
        ctx.colors.card
    ));
    tag(format!(
        r#"<link rel="alternate" type="application/json+oembed" href="{}" title="Listen party">"#,
        escape(&format!(
            "{}/oembed?url={}&format=json",
            ctx.base,
            percent_encode(&ctx.page())
        ))
    ));
    tag(format!(
        r#"<script id="discord:component-embed" type="application/json">{}</script>"#,
        party_card(ctx)
    ));
    let cover = if ctx.cover {
        let query = now.map_or_else(String::new, |song| {
            format!("?id={}", percent_encode(&song.id))
        });
        format!(
            r#"<img class="cover" id="party-cover" src="{}" data-id="{}" width="320" height="320" alt="">"#,
            ctx.under(&format!("now/cover.jpg{query}")),
            escape(now.map_or("", |song| song.id.as_str()))
        )
    } else {
        r#"<img class="cover" id="party-cover" width="320" height="320" alt="" hidden><div class="cover placeholder" id="party-placeholder"></div>"#.to_owned()
    };
    let next: String = ctx
        .songs
        .iter()
        .skip(1)
        .map(|song| party_row(ctx, song))
        .collect();
    let ids = ctx
        .songs
        .iter()
        .skip(1)
        .map(|song| song.id.as_str())
        .collect::<Vec<_>>()
        .join(",");
    let backdrop = if ctx.cover {
        format!(
            r#".solo .backdrop{{background-image:url("{}")}}"#,
            ctx.under("cover.jpg")
        )
    } else {
        String::new()
    };
    let data = json!({
        "live": ctx.under("live"),
        "audio": ctx.under("now/audio"),
        "cover": ctx.under("now/cover.jpg"),
        "lyrics": ctx.under("now/lyrics"),
    })
    .to_string()
    .replace('<', "\\u003c");
    let assets = &*ASSETS;
    format!(
        r#"<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>Listen party</title>
{tags}{icons}<link rel="stylesheet" href="/s/_/share.css?v={assets}">
<style nonce="{nonce}">:root{{--tint:{tint};--accent:{accent}}}{backdrop}</style>
</head>
<body>
<div class="solo party">
<div class="backdrop"></div>
<div class="top-mark"><span class="wordmark">modulo</span><span>Listen party</span></div>
<main class="card">
{cover}{lyrics_box}
<div class="side">
<h1 class="title" id="party-title">{title}</h1>
<div class="byline"><b id="party-artist">{artist}</b><span class="from" id="party-album">{album}</span></div>
<div class="seek"><span class="time now">0:00</span><div class="progress" role="progressbar" aria-label="Position"><div class="fill"></div></div><span class="time all">{length}</span></div>
<div class="actions"><button class="listen" id="join" disabled>{listen}<span class="label">Listen</span></button>{lyrics}<span class="status" id="party-status">Connecting…</span>{volume}</div>
</div>
</main>
<section class="upnext"{hide_next}><div class="label">Up next</div><ol class="tracks" id="upnext" data-ids="{ids}">{next}</ol></section>
</div>
<audio id="audio" preload="none"></audio>
<script type="application/json" id="party-data">{data}</script>
<script src="/s/_/lyrics.js?v={assets}"></script>
<script src="/s/_/party.js?v={assets}"></script>
</body>
</html>
"#,
        nonce = ctx.nonce,
        tint = ctx.colors.tint,
        accent = ctx.colors.accent,
        title = escape(now.map_or("Nothing playing yet", |song| song.title.as_str())),
        artist = escape(now.map_or("", |song| song.artist.as_str())),
        album = escape(now.map_or("", |song| song.album.as_str())),
        length = minutes(now.and_then(|song| song.duration_ms)),
        listen = icon(HEADPHONES),
        lyrics_box = LYRICS_BOX,
        lyrics = lyrics_button(),
        volume = party_volume(),
        icons = ICONS,
        hide_next = if ctx.songs.len() > 1 { "" } else { " hidden" },
        ids = escape(&ids),
    )
}

/// A party page's volume: mute, and a slider, shown by its script where
/// the browser lets a page set it (an iPhone does not).
fn party_volume() -> String {
    format!(
        r#"<span class="volume" id="volume" hidden><button class="icon-btn" id="mute" aria-label="Mute">{}</button><input type="range" class="vol" id="vol" min="0" max="100" value="100" aria-label="Volume"></span>"#,
        icon(VOLUME)
    )
}

fn party_row(ctx: &PartyContext<'_>, song: &PartySong) -> String {
    let who = if song.artist.is_empty() {
        String::new()
    } else {
        format!(r#"<div class="a">{}</div>"#, escape(&song.artist))
    };
    format!(
        r#"<li class="row"><img class="thumb" src="{}" width="44" height="44" alt=""><span class="name"><div class="t">{}</div>{who}</span><span class="dur">{}</span></li>"#,
        escape(&ctx.under(&format!(
            "now/cover.jpg?size=small&id={}",
            percent_encode(&song.id)
        ))),
        escape(&song.title),
        minutes(song.duration_ms)
    )
}

/// Discord's card for a listen party's link: that it is one and live, what
/// played when Discord read the page, its cover, and Join. Discord keeps a
/// card a while, so it says no more of what plays than that.
pub fn party_card(ctx: &PartyContext<'_>) -> String {
    let page = ctx.page();
    let header = json!({
        "type": 10,
        "content": format!("### [Listen party]({page})\n{}", markdown(&clip(&now_line(ctx.songs), 60))),
    });
    let mut parts = vec![if ctx.cover {
        json!({ "type": 9, "components": [header], "accessory": {
            "type": 11,
            "media": { "url": format!("{}/s/{}/cover.jpg", ctx.base, ctx.token) },
        }})
    } else {
        header
    }];
    parts.push(json!({ "type": 10, "content": "-# modulo" }));
    parts.push(json!({ "type": 12, "items": [{ "media": { "url": format!("{}/s/_/spacer.png", ctx.base) } }] }));
    json!({ "component": {
        "type": 17,
        "accent_color": ctx.colors.card_number(),
        "components": parts,
    }})
    .to_string()
    .replace('<', "\\u003c")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::share::Cover;
    use uuid::Uuid;

    fn track(n: usize, title: &str, artist: &str) -> SharedTrack {
        SharedTrack {
            id: Uuid::from_u128(n as u128),
            title: title.to_owned(),
            artist: artist.to_owned(),
            album: Some("Low Orbit".to_owned()),
            duration_ms: Some(94_000),
            cover: Cover::Album(Uuid::from_u128(99)),
        }
    }

    fn playlist(tracks: Vec<SharedTrack>) -> Shared {
        Shared {
            kind: Kind::Playlist,
            title: "Late drive".to_owned(),
            artist: None,
            year: None,
            album: None,
            tracks,
            cover: Cover::Album(Uuid::from_u128(99)),
        }
    }

    fn context<'a>(shared: &'a Shared, colors: &'a Colors) -> Context<'a> {
        Context {
            base: "https://music.example.org",
            token: "q3XbV9fLk2RmT8wZpA4sNe7J",
            shared,
            colors,
            cover: true,
            expires_at: Some(1_764_720_000), // 3 Dec 2025
            nonce: "abc",
            downloads: &[Format::Mp3, Format::Opus],
        }
    }

    #[test]
    fn a_party_page_says_what_plays_and_nothing_of_who_is_there() {
        let colors = Colors::plain();
        let songs = vec![
            PartySong {
                id: "01a1e33e-1a88-7148-9dac-88ec77e87e56".to_owned(),
                title: "Halflight <live>".to_owned(),
                artist: "Mara Vell".to_owned(),
                album: "Low Orbit".to_owned(),
                duration_ms: Some(94_000),
            },
            PartySong {
                id: "link:abc".to_owned(),
                title: "Undertow".to_owned(),
                artist: "Ines Okafor".to_owned(),
                album: String::new(),
                duration_ms: None,
            },
        ];
        let ctx = PartyContext {
            base: "https://music.example.org",
            token: "q3XbV9fLk2RmT8wZpA4sNe7J",
            colors: &colors,
            cover: true,
            songs: &songs,
            nonce: "abc",
        };
        let html = party_page(&ctx);
        assert!(html.contains("Halflight &lt;live&gt;"));
        assert!(html.contains(
            r#"<div class="top-mark"><span class="wordmark">modulo</span><span>Listen party</span></div>"#
        ));
        assert!(!html.contains("Live"));
        assert!(html.contains(r#"<span class="label">Listen</span></button>"#));
        assert!(html.contains("<div class=\"t\">Undertow</div>"));
        assert!(html.contains(
            r#"<img class="thumb" src="/s/q3XbV9fLk2RmT8wZpA4sNe7J/now/cover.jpg?size=small&amp;id=link%3Aabc""#
        ));
        assert!(html.contains(r#"data-ids="link:abc""#));
        assert!(html.contains(
            r#"<b id="party-artist">Mara Vell</b><span class="from" id="party-album">Low Orbit</span>"#
        ));
        assert!(html.contains("/s/q3XbV9fLk2RmT8wZpA4sNe7J/now/cover.jpg?id=01a1e33e"));
        let card: Value = serde_json::from_str(&party_card(&ctx)).unwrap();
        let header = card["component"]["components"][0]["components"][0]["content"]
            .as_str()
            .unwrap();
        assert_eq!(
            header,
            "### [Listen party](https://music.example.org/s/q3XbV9fLk2RmT8wZpA4sNe7J)\nHalflight \\<live\\> · Mara Vell"
        );
        // The header, its footer and the spacer: no buttons, no end.
        let parts = card["component"]["components"].as_array().unwrap();
        assert_eq!(parts.len(), 3);
        assert_eq!(parts[1]["content"], "-# modulo");
        assert!(!html.contains("Ends with the party"));
        assert!(html.contains(&format!("/s/_/party.js?v={}", *ASSETS)));
        assert!(html.contains(&format!("/s/_/lyrics.js?v={}", *ASSETS)));
        assert!(html.contains(r#"id="lyrics-btn""#) && html.contains(r#"id="lyrics""#));
        assert!(html.contains(r#""lyrics":"/s/q3XbV9fLk2RmT8wZpA4sNe7J/now/lyrics""#));
        // Its volume, at the end of the Listen row, for the script to show.
        assert!(html.contains(
            r#"id="party-status">Connecting…</span><span class="volume" id="volume" hidden>"#
        ));
        assert!(html.contains(r#"id="vol" min="0" max="100""#) && html.contains(r#"id="mute""#));
        assert!(html.contains(r#"href="/s/_/icon.svg""#));
    }

    #[test]
    fn pages_ask_for_the_style_and_scripts_they_were_made_with() {
        assert_eq!(ASSETS.len(), 12);
        assert!(ASSETS.bytes().all(|byte| byte.is_ascii_hexdigit()));
        assert!(ended().contains(&format!("/s/_/share.css?v={}", *ASSETS)));
        assert!(ended().contains(r#"<link rel="icon" type="image/png" href="/s/_/icon.png">"#));
    }

    #[test]
    fn dates_are_day_and_month() {
        assert_eq!(day_and_month(0), "1 Jan");
        assert_eq!(day_and_month(1_764_720_000), "3 Dec");
        assert_eq!(day_and_month(951_782_400), "29 Feb");
    }

    #[test]
    fn markdown_and_html_are_escaped() {
        assert_eq!(
            escape(r#"<a href="x">&'"#),
            "&lt;a href=&quot;x&quot;&gt;&amp;&#39;"
        );
        assert_eq!(
            markdown("*hi* [x](y) @everyone\nnext"),
            r"\*hi\* \[x\]\(y\) \@everyone next"
        );
        assert_eq!(clip("Mara Vell feat. Juno Park", 10), "Mara Vell…");
        assert_eq!(clip("short", 10), "short");
    }

    #[test]
    fn a_page_shows_names_as_text_never_as_markup() {
        let colors = Colors::plain();
        let shared = playlist(vec![track(
            1,
            "</script><script>alert(1)</script>",
            "<b>x</b>",
        )]);
        let html = page(&context(&shared, &colors));
        assert!(!html.contains("<script>alert"));
        assert!(!html.contains("<b>x</b>"));
        assert!(html.contains("&lt;/script&gt;&lt;script&gt;alert(1)"));
        // And the script's data cannot end its <script>.
        let data = html.split(r#"id="share-data">"#).nth(1).unwrap();
        let data = data.split("</script>").next().unwrap();
        assert!(!data.contains('<'));
        assert!(serde_json::from_str::<Value>(data).is_ok());
    }

    #[test]
    fn a_card_fits_what_discord_reads_and_shows_fewer_rows_when_it_must() {
        let colors = Colors::plain();
        let long = "A very long song title that goes on and on and on";
        let shared = playlist(
            (1..=40)
                .map(|n| track(n, long, "Someone With A Long Name feat. Another"))
                .collect(),
        );
        let json = card(&context(&shared, &colors));
        assert!(json.len() <= MOST_CARD_BYTES, "{} bytes", json.len());
        let card: Value = serde_json::from_str(&json).unwrap();
        let parts = card["component"]["components"].as_array().unwrap();
        let rows = parts
            .iter()
            .filter(|part| part["accessory"]["type"] == 2)
            .count();
        assert!((1..=MOST_CARD_ROWS).contains(&rows));
        let more = parts
            .iter()
            .find_map(|part| {
                part["content"]
                    .as_str()
                    .filter(|text| text.starts_with("-# and"))
            })
            .unwrap();
        assert_eq!(more, format!("-# and {} more", 40 - rows));
        // Every count Discord sets is kept.
        fn count(c: &Value) -> usize {
            1 + c["components"]
                .as_array()
                .map_or(0, |cs| cs.iter().map(count).sum())
                + if c.get("accessory").is_some() { 1 } else { 0 }
        }
        assert!(count(&card["component"]) <= 40);
    }

    #[test]
    fn a_songs_card_shows_its_cover_across_the_card_and_keeps_its_words_short() {
        let colors = Colors::plain();
        let mut shared = playlist(vec![track(
            1,
            "Halflight",
            "Someone With A Very Long Name feat. Another",
        )]);
        shared.kind = Kind::Song;
        shared.title = "Halflight".to_owned();
        let shown: Value = serde_json::from_str(&card(&context(&shared, &colors))).unwrap();
        let parts = shown["component"]["components"].as_array().unwrap();
        // Who and from where cut short, so the card is no wider; how long kept.
        let line = parts[0]["content"]
            .as_str()
            .unwrap()
            .lines()
            .nth(1)
            .unwrap();
        assert_eq!(line, r"Someone With A Very Long Name feat. Ano… · 1\:34");
        // The cover, made as wide as the card, then the buttons; no video.
        assert_eq!(
            parts[1]["items"][0]["media"]["url"],
            "https://music.example.org/s/q3XbV9fLk2RmT8wZpA4sNe7J/cover.jpg?size=card"
        );
        assert_eq!(parts[2]["components"][0]["label"], "Open player");
        assert!(!shown.to_string().contains("video"));
        // The clear picture that sets the card's width is as wide.
        let width = u32::from_be_bytes(SPACER[16..20].try_into().unwrap());
        assert_eq!(width, CARD_WIDTH);

        // Without a cover, no picture but that one.
        let bare = Context {
            cover: false,
            ..context(&shared, &colors)
        };
        let shown: Value = serde_json::from_str(&card(&bare)).unwrap();
        let pictures = shown["component"]["components"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|part| part["type"] == 12)
            .count();
        assert_eq!(pictures, 1);
    }

    #[test]
    fn a_short_list_is_shown_whole_with_lengths_that_open_the_page_at_a_song() {
        let colors = Colors::plain();
        let shared = playlist(vec![
            track(1, "Halflight", "Mara Vell"),
            track(2, "Undertow", "Ines Okafor"),
        ]);
        let card: Value = serde_json::from_str(&card(&context(&shared, &colors))).unwrap();
        let parts = card["component"]["components"].as_array().unwrap();
        assert_eq!(parts[0]["accessory"]["type"], 11);
        assert!(
            parts[0]["components"][0]["content"]
                .as_str()
                .unwrap()
                .ends_with("-# 2 songs · 3 min")
        );
        assert_eq!(
            parts[2]["components"][0]["content"],
            "1. Halflight · Mara Vell"
        );
        assert_eq!(parts[2]["accessory"]["label"], "1:34");
        assert_eq!(
            parts[3]["accessory"]["url"],
            "https://music.example.org/s/q3XbV9fLk2RmT8wZpA4sNe7J?play=2"
        );
        assert_eq!(parts[4]["content"], "-# modulo · link ends 3 Dec");
    }

    #[test]
    fn oembed_says_what_the_spec_asks() {
        let colors = Colors::plain();
        let shared = playlist(vec![track(1, "Halflight", "Mara Vell")]);
        let answer = oembed(&context(&shared, &colors), Some(400), None, 600);
        assert_eq!(answer["version"], "1.0");
        assert_eq!(answer["type"], "rich");
        assert_eq!(answer["width"], 400);
        assert_eq!(answer["height"], 352);
        assert!(answer["html"].as_str().unwrap().starts_with(
            "<iframe src=\"https://music.example.org/s/q3XbV9fLk2RmT8wZpA4sNe7J/embed\""
        ));
        assert_eq!(answer["thumbnail_width"], 1200);
    }
}
