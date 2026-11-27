//! What a share link shows: its page, with a player; the small player other
//! sites put in a frame; the card Discord draws from the page; the oEmbed
//! answer other sites ask for; and the page of a link that has ended.
//!
//! Everything a page says comes from the catalog, so all of it is escaped:
//! as HTML in the page, as Discord's markdown in the card. A page says
//! nothing of whose link it is.

use std::fmt::Write as _;

use serde_json::{Value, json};
use uuid::Uuid;

use super::art::Colors;
use super::{Kind, Shared, SharedTrack};

/// The stylesheet, script, typeface and spacer every page uses, served at
/// `/s/_/`.
pub const STYLESHEET: &str = include_str!("assets/share.css");
pub const SCRIPT: &str = include_str!("assets/share.js");
/// The app's own typeface, so a page looks like the app.
pub const TYPEFACE: &[u8] = include_bytes!("../../../../app/assets/fonts/Figtree-Variable.ttf");
/// A clear picture as wide as a card should be: see [`card`].
pub const SPACER: &[u8] = include_bytes!("assets/spacer.png");

/// Discord reads no more of a card than this, in bytes.
const MOST_CARD_BYTES: usize = 3000;
/// Songs a card lists before "and N more".
const MOST_CARD_ROWS: usize = 8;

const PLAY: &str = "M8 5v14l11-7z";
const DOWNLOAD: &str = "M5 20h14v-2H5v2zM19 9h-4V3H9v6H5l7 7 7-7z";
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
    /// For a song, the rendition its video was made from, once it is made.
    pub video: Option<Uuid>,
    /// For the page's own `<style>`, which its policy lets run.
    pub nonce: &'a str,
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
            })
        })
        .collect();
    // Inside a <script>, no "<" may start a tag.
    // The page's player plays songs at High where the browser plays Opus.
    json!({ "tracks": tracks, "high_kbps": crate::transcode::HIGH_KBPS })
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
    format!(
        r#"<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>{title}</title>
{tags}<link rel="stylesheet" href="/s/_/share.css">
<style nonce="{nonce}">:root{{--tint:{tint};--accent:{accent}}}{extra_style}</style>
</head>
"#,
        title = escape(&document_title(ctx.shared)),
        tags = head_tags(ctx),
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
    format!(
        r#"<script type="application/json" id="share-data">{}</script>
<script src="/s/_/share.js"></script>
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
            r#"<a class="icon-btn dl" href="{}" download aria-label="Download {}" title="Download">{}</a>"#,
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
        r#"<a class="pill" href="{}" download>{}Download</a>"#,
        ctx.under(&format!("tracks/{}/audio?download=1", track.id)),
        icon(DOWNLOAD)
    );
    format!(
        r#"{head}<body>
<div class="solo">
<div class="backdrop"></div>
{top}
<main class="card">
{cover}
<div class="side">
<div class="kind">Song</div>
<h1 class="title">{title}</h1>
<div class="byline"><b>{artist}</b></div>
<div class="from">{album}</div>
<div class="seek"><span class="time now">0:00</span><input type="range" min="0" max="1000" value="0" aria-label="Position"><span class="time all">{length}</span></div>
<div class="actions"><button class="play-big" id="play-big" aria-label="Play">{play}</button>{download}</div>
</div>
</main>
</div>
<audio id="audio" preload="metadata"></audio>
{script}"#,
        head = head(ctx, &backdrop(ctx, ".solo .backdrop")),
        top = top_row(ctx, "top-mark"),
        cover = cover_image(ctx, 320, &track.title),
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
{cover}
<div class="text">
<div class="kind">{kind}</div>
<h1 class="title">{title}</h1>
<div class="byline">{byline}</div>
<div class="actions"><span class="spacer"></span><button class="play-big" id="play-big" aria-label="Play">{play}</button></div>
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
<link rel="stylesheet" href="/s/_/share.css">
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
    r#"<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex, nofollow">
<title>Link ended</title>
<link rel="stylesheet" href="/s/_/share.css">
</head>
<body><div class="ended"><div><div class="wordmark">modulo</div><h1>This link has ended.</h1><p>Ask whoever sent it for a new one.</p></div></div></body>
</html>
"#
}

/// Discord's card for the link, as the JSON its page carries.
///
/// One layout for each kind. A song: its name as a link to the page, who and
/// from where, then its video (once made), then Open player and Download.
/// An album or a playlist: the same header with the cover beside it and how
/// many songs and how long, a line, then a row a song with its length on a
/// button at the right that opens the page at that song. Last, when the link
/// ends. A clear picture at the very end makes every card as wide as a song's
/// video, as a card is otherwise as wide as what is in it.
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
            parts.push(json!({ "type": 10, "content": format!("{title}\n{}", markdown(&summary(shared))) }));
            if let Some(rendition) = ctx.video {
                parts.push(json!({ "type": 12, "items": [{
                    "media": { "url": ctx.absolute(&format!("tracks/{}/video.mp4?r={rendition}", track.id)) },
                    "description": clip(&format!("{} by {}", track.title, track.artist), 200),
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::share::Cover;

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
            video: None,
            nonce: "abc",
        }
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
        let data: Value = serde_json::from_str(data).unwrap();
        // Played at High where the browser can.
        assert_eq!(data["high_kbps"], crate::transcode::HIGH_KBPS);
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
        assert!(rows >= 1 && rows <= MOST_CARD_ROWS);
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
