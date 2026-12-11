//! What the last four weeks, or the last six months, held: the Listening
//! page. Only ever a stretch ending today, never a calendar year, which is
//! the year summary's alone (see [`super::year`]).

use serde::{Deserialize, Serialize};
use sqlx::SqlitePool;
use uuid::Uuid;

use super::{
    DAY_MS, Heard, HeardAlbum, HeardArtist, Listen, Reading, Tally, WIDEST_OFFSET_MS, date, read,
    today,
};

/// The stretch of time the page looks back over.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Deserialize, Serialize)]
pub enum Window {
    /// The last 28 days, a bar a day.
    #[default]
    #[serde(rename = "4w")]
    FourWeeks,
    /// The last 26 weeks, a bar a week.
    #[serde(rename = "6m")]
    SixMonths,
}

impl Window {
    /// How many bars it has, and how many days each is.
    fn bars(self) -> (i64, i64) {
        match self {
            Self::FourWeeks => (28, 1),
            Self::SixMonths => (26, 7),
        }
    }
}

/// How many of each are listed as most played.
const TOP: usize = 10;

/// How many albums a day or a week is told by.
const ALBUMS_OF_A_BAR: usize = 6;

/// One day of the last four weeks, or one week of the last six months.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Bar {
    /// Its first day.
    pub from: String,
    pub days: i64,
    pub listened_ms: i64,
    pub plays: i64,
    /// The album most played in it.
    pub album: Option<HeardAlbum>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Listening {
    pub window: Window,
    /// The listener's days it covers, both included; `to` is today.
    pub from: String,
    pub to: String,
    pub listened_ms: i64,
    /// Whether any of that is a guess, of plays that do not say how long.
    pub estimated: bool,
    /// How many different songs, and artists, were played.
    pub songs: usize,
    pub artists: usize,
    pub bars: Vec<Bar>,
    pub songs_top: Vec<Heard>,
    pub artists_top: Vec<HeardArtist>,
    pub albums_top: Vec<HeardAlbum>,
}

/// What the account listened to in the window ending today, today being
/// the day it is `offset_min` from UTC.
pub async fn listening(
    db: &SqlitePool,
    account: Uuid,
    window: Window,
    offset_min: i64,
) -> sqlx::Result<Listening> {
    let (bars, days_each) = window.bars();
    let to = today(offset_min);
    let from = to - bars * days_each + 1;
    let reading = between(db, account, from, to, offset_min).await?;
    let within: Vec<&Listen> = reading.listens.iter().collect();

    let mut songs = Tally::new();
    let mut artists = Tally::new();
    let mut albums = Tally::new();
    for listen in within.iter().filter(|listen| listen.counts) {
        songs.add(listen.song, listen.at);
        if let Some(artist) = reading.artist_of(listen) {
            artists.add(artist, listen.at);
        }
        if let Some(album) = listen.album {
            albums.add(album, listen.at);
        }
    }
    let bars = (0..bars)
        .map(|bar| {
            let first = from + bar * days_each;
            let of: Vec<&Listen> = within
                .iter()
                .filter(|listen| (first..first + days_each).contains(&listen.day()))
                .copied()
                .collect();
            Bar {
                from: date(first),
                days: days_each,
                listened_ms: of.iter().map(|listen| listen.listened_ms).sum(),
                plays: of.iter().filter(|listen| listen.counts).count() as i64,
                album: most_played_albums(&reading, &of, 1).into_iter().next(),
            }
        })
        .collect();
    Ok(Listening {
        window,
        from: date(from),
        to: date(to),
        listened_ms: within.iter().map(|listen| listen.listened_ms).sum(),
        estimated: within.iter().any(|listen| listen.estimated),
        songs: songs.len(),
        artists: artists.len(),
        bars,
        songs_top: songs
            .top(TOP)
            .into_iter()
            .map(|(song, plays)| reading.heard(song, plays))
            .collect(),
        artists_top: artists
            .top(TOP)
            .into_iter()
            .map(|(artist, plays)| reading.heard_artist(artist, plays))
            .collect(),
        albums_top: albums
            .top(TOP)
            .into_iter()
            .map(|(album, plays)| reading.heard_album(album, plays))
            .collect(),
    })
}

/// What one bar holds: a day, or a week from a day.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Days {
    pub from: String,
    pub days: i64,
    pub listened_ms: i64,
    pub estimated: bool,
    pub plays: i64,
    /// The albums most played in it.
    pub albums: Vec<HeardAlbum>,
}

/// What the account listened to on `days` of its days from `from` on.
pub async fn days(
    db: &SqlitePool,
    account: Uuid,
    from: i64,
    days: i64,
    offset_min: i64,
) -> sqlx::Result<Days> {
    let reading = between(db, account, from, from + days - 1, offset_min).await?;
    let within: Vec<&Listen> = reading.listens.iter().collect();
    Ok(Days {
        from: date(from),
        days,
        listened_ms: within.iter().map(|listen| listen.listened_ms).sum(),
        estimated: within.iter().any(|listen| listen.estimated),
        plays: within.iter().filter(|listen| listen.counts).count() as i64,
        albums: most_played_albums(&reading, &within, ALBUMS_OF_A_BAR),
    })
}

/// Everything listened to on the listener's days `from` to `to`, both
/// included: read a little wider, since each play has its own offset, and
/// kept by the day it was for the listener.
async fn between(
    db: &SqlitePool,
    account: Uuid,
    from: i64,
    to: i64,
    offset_min: i64,
) -> sqlx::Result<Reading> {
    let mut reading = read(
        db,
        account,
        from * DAY_MS - WIDEST_OFFSET_MS,
        (to + 1) * DAY_MS + WIDEST_OFFSET_MS,
        offset_min,
    )
    .await?;
    reading
        .listens
        .retain(|listen| (from..=to).contains(&listen.day()));
    Ok(reading)
}

/// The albums most played among `listens`, most first.
pub(crate) fn most_played_albums(
    reading: &Reading,
    listens: &[&Listen],
    most: usize,
) -> Vec<HeardAlbum> {
    let mut albums = Tally::new();
    for listen in listens.iter().filter(|listen| listen.counts) {
        if let Some(album) = listen.album {
            albums.add(album, listen.at);
        }
    }
    albums
        .top(most)
        .into_iter()
        .map(|(album, plays)| reading.heard_album(album, plays))
        .collect()
}
