//! A look back at one year of a person's listening: the only place a year
//! is counted up.
//!
//! A year runs from 1 December to 30 November, by the listener's own
//! days: year 2027 is 1 December 2026 up to, not including, 1 December
//! 2027, and a play in December belongs to the next year. So no month is
//! left out, and the look back arrives in December, not after it.
//!
//! A year can be looked back at once it is over for the listener, from its
//! 1 December, and has enough plays in it. Its summary is worked out
//! afresh each time asked for until the year has been over a fortnight, so
//! plays made offline at its end still land; from then, 15 December, it is
//! kept as made (`year_summary`), and made again only when what the
//! account has brought in from elsewhere that touches the year has changed
//! since: an import with plays in it arrives or is removed, or has more of
//! its songs found.

use std::collections::{HashMap, HashSet};

use serde::Serialize;
use serde_json::Value;
use sqlx::SqlitePool;
use uuid::Uuid;

use super::window::most_played_albums;
use super::{
    DAY_MS, HOUR_MS, Heard, HeardAlbum, HeardArtist, Listen, MINUTE_MS, Reading, Tally,
    WIDEST_OFFSET_MS, civil_from_days, date, days_from_civil, imported_counts, read, today,
    unix_now_ms, weekday,
};
use crate::collections::{self, NameError, Playlist};

/// A year with fewer counted plays than this is not looked back at.
pub const FEWEST_PLAYS: i64 = 20;

/// How many days after a year ends its summary is still worked out afresh.
const SETTLES_AFTER_DAYS: i64 = 14;

/// How many songs, artists and albums are named as most played.
const TOP: usize = 5;

/// How many songs the year's playlist has at most.
const PLAYLIST_SONGS: usize = 50;

/// The shortest run of days with music worth telling of.
const SHORTEST_STREAK: i64 = 3;

/// Listening this many minutes apart or less, on the biggest day, is one
/// stretch.
const SAME_STRETCH_MIN: i64 = 10;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct YearOf {
    pub year: i64,
    /// Whether its summary has been opened.
    pub seen: bool,
}

/// The first day of a year: the 1 December before its January.
fn first_day_of(year: i64) -> i64 {
    days_from_civil(year - 1, 12, 1)
}

/// The day after a year's last: its own 1 December.
fn day_after(year: i64) -> i64 {
    days_from_civil(year, 12, 1)
}

/// The year a day belongs to: December's days to the year after.
fn year_of(day: i64) -> i64 {
    let (year, month, _) = civil_from_days(day);
    year + i64::from(month == 12)
}

/// The year that is running for the listener, by a clock `offset_min` from
/// UTC.
fn this_year(offset_min: i64) -> i64 {
    year_of(today(offset_min))
}

/// Whether a year is over on a day of the listener's, from its 1 December
/// on, and is not one from before there were plays to keep.
fn is_over_on(year: i64, today: i64) -> bool {
    (1970..year_of(today)).contains(&year)
}

/// Whether a year is one that is over for the listener.
fn is_over(year: i64, offset_min: i64) -> bool {
    is_over_on(year, today(offset_min))
}

/// Whether a year's summary is kept as made on a day of the listener's:
/// once the year has been over long enough, from 15 December.
fn is_settled_on(year: i64, today: i64) -> bool {
    today >= day_after(year) + SETTLES_AFTER_DAYS
}

/// How many counted plays the account has in each of its years. A play's
/// year is the calendar's year 31 days after its day: December has 31
/// days, so its days, and no others, are in the next by then.
async fn plays_by_year(
    db: &SqlitePool,
    account: Uuid,
    offset_min: i64,
) -> sqlx::Result<HashMap<i64, i64>> {
    let rows: Vec<(i64, i64)> = sqlx::query_as(concat!(
        "SELECT year, SUM(plays) FROM (
             SELECT CAST(strftime('%Y', (played_at + COALESCE(utc_offset_min, ?2) * 60000) / 1000
                                        + 31 * 86400,
                                  'unixepoch') AS INTEGER) AS year,
                    COUNT(*) AS plays
             FROM play WHERE account_id = ?1 GROUP BY year
             UNION ALL
             SELECT CAST(strftime('%Y', (p.played_at + COALESCE(p.utc_offset_min, ?2) * 60000) / 1000
                                        + 31 * 86400,
                                  'unixepoch') AS INTEGER) AS year,
                    COUNT(*)
             FROM imported_play p
             JOIN imported_song s ON s.id = p.song_id
             LEFT JOIN track t1 ON t1.id = s.track_id
             LEFT JOIN track t2 ON s.track_id IS NULL AND t2.mb_recording_id = s.mb_recording_id
             WHERE p.account_id = ?1 AND ",
        imported_counts!("COALESCE(t1.duration_ms, t2.duration_ms)"),
        "
             GROUP BY year
         ) GROUP BY year"
    ))
    .bind(account)
    .bind(offset_min)
    .fetch_all(db)
    .await?;
    Ok(rows.into_iter().collect())
}

/// The years the account can look back at, newest first: each one that is
/// over and has plays enough.
pub async fn years(db: &SqlitePool, account: Uuid, offset_min: i64) -> sqlx::Result<Vec<YearOf>> {
    let now = this_year(offset_min);
    let seen: HashSet<i64> = sqlx::query_scalar(
        "SELECT year FROM year_summary WHERE account_id = ? AND seen_at IS NOT NULL",
    )
    .bind(account)
    .fetch_all(db)
    .await?
    .into_iter()
    .collect();
    let mut years: Vec<YearOf> = plays_by_year(db, account, offset_min)
        .await?
        .into_iter()
        .filter(|(year, plays)| (1970..now).contains(year) && *plays >= FEWEST_PLAYS)
        .map(|(year, _)| YearOf {
            year,
            seen: seen.contains(&year),
        })
        .collect();
    years.sort_by_key(|one| std::cmp::Reverse(one.year));
    Ok(years)
}

/// Notes that the account has opened a year's summary. `false` for a year
/// that is not over.
pub async fn mark_seen(
    db: &SqlitePool,
    account: Uuid,
    year: i64,
    offset_min: i64,
) -> sqlx::Result<bool> {
    if !is_over(year, offset_min) {
        return Ok(false);
    }
    sqlx::query(
        "INSERT INTO year_summary (account_id, year, seen_at) VALUES (?, ?, ?)
         ON CONFLICT (account_id, year)
         DO UPDATE SET seen_at = COALESCE(year_summary.seen_at, excluded.seen_at)",
    )
    .bind(account)
    .bind(year)
    .bind(unix_now_ms() / 1000)
    .execute(db)
    .await?;
    Ok(true)
}

#[derive(Debug, Serialize)]
struct Total {
    listened_ms: i64,
    estimated: bool,
    plays: i64,
    songs: usize,
    artists: usize,
    /// Days with music, of the days the year has.
    days: i64,
    days_in_year: i64,
}

#[derive(Debug, Serialize)]
struct Streak {
    days: i64,
    from: String,
    to: String,
}

#[derive(Debug, Serialize)]
struct TopSong {
    song: Heard,
    /// When it was first played, in this year or before it.
    first_played: i64,
    /// Its plays in each month of the year, December first.
    months: Vec<i64>,
    /// The month it was played most, as the calendar numbers it: January
    /// 1, December 12.
    peak_month: usize,
}

#[derive(Debug, Serialize)]
struct ArtistOfYear {
    #[serde(flatten)]
    artist: HeardArtist,
    listened_ms: i64,
}

#[derive(Debug, Serialize)]
struct Month {
    listened_ms: i64,
    /// The album most played in it.
    album: Option<HeardAlbum>,
}

#[derive(Debug, Serialize)]
struct Moment {
    title: String,
    at: i64,
}

#[derive(Debug, Serialize)]
struct Block {
    /// Minutes into the day; `to_min` past 1440 runs into the next.
    from_min: i64,
    to_min: i64,
    album: Option<HeardAlbum>,
}

#[derive(Debug, Serialize)]
struct BiggestDay {
    day: String,
    listened_ms: i64,
    plays: i64,
    first: Moment,
    last: Moment,
    blocks: Vec<Block>,
    albums: Vec<HeardAlbum>,
}

#[derive(Debug, Serialize)]
struct Stuck {
    artist: HeardArtist,
    first_played: i64,
    /// Their plays in each month of the year, December first.
    months: Vec<i64>,
}

#[derive(Debug, Serialize)]
struct New {
    artists: usize,
    songs: usize,
    /// The artist new this year most played.
    stuck: Option<Stuck>,
    also: Vec<HeardArtist>,
}

#[derive(Debug, Serialize)]
struct SourceShare {
    source: String,
    share: i64,
}

#[derive(Debug, Serialize)]
struct PlatformShare {
    platform: String,
    share: i64,
}

#[derive(Debug, Serialize)]
struct How {
    sources: Vec<SourceShare>,
    platforms: Vec<PlatformShare>,
    party_ms: i64,
}

#[derive(Debug, Serialize)]
struct PlaylistOf {
    songs: usize,
    duration_ms: i64,
    playlist_id: Option<Uuid>,
}

#[derive(Debug, Serialize)]
struct Summary {
    year: i64,
    total: Total,
    calendar: String,
    streak: Option<Streak>,
    top_song: Option<TopSong>,
    songs: Vec<Heard>,
    artists: Vec<ArtistOfYear>,
    albums: Vec<HeardAlbum>,
    top_album_through: Option<i64>,
    /// The year's twelve months in its own order, December first.
    months: Vec<Month>,
    clock: Vec<i64>,
    weekdays: Vec<i64>,
    biggest_day: Option<BiggestDay>,
    new: Option<New>,
    how: Option<How>,
    playlist: PlaylistOf,
}

/// Where in its year the month a listen was in for the listener comes:
/// December 0, January 1, on to November 11.
fn month_of(listen: &Listen) -> usize {
    (civil_from_days(listen.day()).1 % 12) as usize
}

/// The calendar's number, 1 to 12, of the month that comes at a place in
/// the year.
fn calendar_month(place: usize) -> usize {
    if place == 0 { 12 } else { place }
}

/// Works a year's summary out from everything the account has listened to,
/// with the tracks of its playlist. `None` for a year with too few plays.
async fn make(
    db: &SqlitePool,
    account: Uuid,
    year: i64,
    offset_min: i64,
) -> sqlx::Result<Option<(Summary, Vec<Uuid>)>> {
    let first_day = first_day_of(year);
    let after = day_after(year);
    // Everything up to the year's end: what came before says what was new.
    let reading = read(
        db,
        account,
        0,
        after * DAY_MS + WIDEST_OFFSET_MS,
        offset_min,
    )
    .await?;
    let of_year: Vec<&Listen> = reading
        .listens
        .iter()
        .filter(|listen| (first_day..after).contains(&listen.day()))
        .collect();
    let counted: Vec<&Listen> = of_year
        .iter()
        .filter(|listen| listen.counts)
        .copied()
        .collect();
    if (counted.len() as i64) < FEWEST_PLAYS {
        return Ok(None);
    }
    let days_in_year = after - first_day;

    let mut songs = Tally::new();
    let mut artists = Tally::new();
    let mut albums = Tally::new();
    for listen in &counted {
        songs.add(listen.song, listen.at);
        if let Some(artist) = reading.artist_of(listen) {
            artists.add(artist, listen.at);
        }
        if let Some(album) = listen.album {
            albums.add(album, listen.at);
        }
    }

    // Day by day.
    let mut heard_on = vec![0i64; days_in_year as usize];
    let mut music_on = vec![false; days_in_year as usize];
    for listen in &of_year {
        let day = (listen.day() - first_day) as usize;
        heard_on[day] += listen.listened_ms;
        music_on[day] = true;
    }
    let fullest = heard_on.iter().copied().max().unwrap_or(0);
    let calendar: String = heard_on
        .iter()
        .zip(&music_on)
        .map(|(heard, music)| match (music, fullest) {
            (false, _) => '0',
            (true, 0) => '1',
            (true, fullest) => {
                let level = (heard * 4 + fullest - 1) / fullest;
                char::from(b'0' + level.clamp(1, 4) as u8)
            }
        })
        .collect();
    let streak = longest_run(&music_on)
        .filter(|(days, _)| *days >= SHORTEST_STREAK)
        .map(|(days, from)| Streak {
            days,
            from: date(first_day + from),
            to: date(first_day + from + days - 1),
        });

    let top_song = songs.top(1).first().map(|(song, plays)| {
        let mut months = vec![0i64; 12];
        for listen in counted.iter().filter(|listen| listen.song == *song) {
            months[month_of(listen)] += 1;
        }
        let most = months.iter().copied().max().unwrap_or(0);
        TopSong {
            song: reading.heard(*song, *plays),
            first_played: reading
                .listens
                .iter()
                .find(|listen| listen.counts && listen.song == *song)
                .map_or(0, |listen| listen.at),
            peak_month: calendar_month(
                months.iter().position(|plays| *plays == most).unwrap_or(0),
            ),
            months,
        }
    });

    let top_album_through = match albums.top(1).first() {
        Some((album, _)) => match reading.albums[*album].album_id {
            Some(id) => times_through(db, &reading, &counted, id).await?,
            None => None,
        },
        None => None,
    };

    let months = (0..12)
        .map(|month| {
            let of: Vec<&Listen> = of_year
                .iter()
                .filter(|listen| month_of(listen) == month)
                .copied()
                .collect();
            Month {
                listened_ms: of.iter().map(|listen| listen.listened_ms).sum(),
                album: most_played_albums(&reading, &of, 1).into_iter().next(),
            }
        })
        .collect();

    let mut clock = vec![0i64; 24];
    for listen in &counted {
        clock[(listen.local.rem_euclid(DAY_MS) / HOUR_MS) as usize] += 1;
    }
    let mut weekdays = vec![0i64; 7];
    for listen in &of_year {
        weekdays[weekday(listen.day())] += listen.listened_ms;
    }

    let biggest_day = heard_on
        .iter()
        .enumerate()
        .filter(|(day, _)| music_on[*day])
        // The earliest of days alike.
        .max_by(|a, b| a.1.cmp(b.1).then(b.0.cmp(&a.0)))
        .and_then(|(day, _)| biggest_day(&reading, &of_year, first_day + day as i64));

    let new = new_this_year(&reading, &counted, &artists, first_day);
    let how = how_listened(&of_year);

    // The most played songs the catalog has, in the order they came into
    // the year.
    let mut of_catalog = Tally::new();
    let mut came: HashMap<usize, i64> = HashMap::new();
    for listen in counted
        .iter()
        .filter(|listen| reading.songs[listen.song].track.is_some())
    {
        of_catalog.add(listen.song, listen.at);
        came.entry(listen.song).or_insert(listen.at);
    }
    let mut chosen: Vec<usize> = of_catalog
        .top(PLAYLIST_SONGS)
        .into_iter()
        .map(|(song, _)| song)
        .collect();
    chosen.sort_by_key(|song| (came[song], *song));
    let playlist_tracks: Vec<Uuid> = chosen
        .iter()
        .filter_map(|song| reading.songs[*song].track)
        .collect();
    let playlist = PlaylistOf {
        songs: playlist_tracks.len(),
        duration_ms: chosen
            .iter()
            .filter_map(|song| reading.songs[*song].duration_ms)
            .sum(),
        playlist_id: None,
    };

    let summary = Summary {
        year,
        total: Total {
            listened_ms: of_year.iter().map(|listen| listen.listened_ms).sum(),
            estimated: of_year.iter().any(|listen| listen.estimated),
            plays: counted.len() as i64,
            songs: songs.len(),
            artists: artists.len(),
            days: music_on.iter().filter(|music| **music).count() as i64,
            days_in_year,
        },
        calendar,
        streak,
        top_song,
        songs: songs
            .top(TOP)
            .into_iter()
            .map(|(song, plays)| reading.heard(song, plays))
            .collect(),
        artists: artists
            .top(TOP)
            .into_iter()
            .map(|(artist, plays)| ArtistOfYear {
                artist: reading.heard_artist(artist, plays),
                listened_ms: of_year
                    .iter()
                    .filter(|listen| reading.artist_of(listen) == Some(artist))
                    .map(|listen| listen.listened_ms)
                    .sum(),
            })
            .collect(),
        albums: albums
            .top(TOP)
            .into_iter()
            .map(|(album, plays)| reading.heard_album(album, plays))
            .collect(),
        top_album_through,
        months,
        clock,
        weekdays,
        biggest_day,
        new,
        how,
        playlist,
    };
    Ok(Some((summary, playlist_tracks)))
}

/// The longest run of days with music: how many, and the first of them
/// counted from the year's start. The earliest of runs alike.
fn longest_run(music_on: &[bool]) -> Option<(i64, i64)> {
    let mut longest: Option<(i64, i64)> = None;
    let mut run = 0i64;
    for (day, music) in music_on.iter().enumerate() {
        run = if *music { run + 1 } else { 0 };
        if run > 0 && longest.is_none_or(|(days, _)| run > days) {
            longest = Some((run, day as i64 + 1 - run));
        }
    }
    longest
}

/// How many times an album was played from its first track to its last,
/// each track counting and nothing else played between. `None` for an
/// album of one track, or one never played so.
async fn times_through(
    db: &SqlitePool,
    reading: &Reading,
    counted: &[&Listen],
    album: Uuid,
) -> sqlx::Result<Option<i64>> {
    let order: Vec<Uuid> = sqlx::query_scalar(
        "SELECT track_id FROM album_track WHERE album_id = ? ORDER BY disc, position",
    )
    .bind(album)
    .fetch_all(db)
    .await?;
    if order.len() < 2 {
        return Ok(None);
    }
    let mut through = 0i64;
    let mut next = 0usize;
    for listen in counted {
        let track = reading.songs[listen.song].track;
        if track == Some(order[next]) {
            next += 1;
            if next == order.len() {
                through += 1;
                next = 0;
            }
        } else if track == Some(order[0]) {
            next = 1;
        } else {
            next = 0;
        }
    }
    Ok((through > 0).then_some(through))
}

/// The day most was heard on: when it began and ended, the stretches of
/// listening in it, and what was played most.
fn biggest_day(reading: &Reading, of_year: &[&Listen], day: i64) -> Option<BiggestDay> {
    let of_day: Vec<&Listen> = of_year
        .iter()
        .filter(|listen| listen.day() == day)
        .copied()
        .collect();
    // What was played, rather than left at once, says how the day began
    // and ended, where anything was.
    let played: Vec<&Listen> = match of_day.iter().any(|listen| !listen.skipped) {
        true => of_day
            .iter()
            .filter(|listen| !listen.skipped)
            .copied()
            .collect(),
        false => of_day.clone(),
    };
    let moment = |listen: &Listen| Moment {
        title: reading.songs[listen.song].title.clone(),
        at: listen.at,
    };
    let first = moment(played.first()?);
    let last = moment(played.last()?);

    let mut by_start: Vec<&Listen> = of_day.clone();
    by_start.sort_by_key(|listen| listen.local);
    let mut blocks: Vec<(i64, i64, Vec<&Listen>)> = Vec::new();
    for listen in by_start {
        let from = (listen.local - day * DAY_MS) / MINUTE_MS;
        let to = from + ((listen.listened_ms + MINUTE_MS - 1) / MINUTE_MS).max(1);
        match blocks.last_mut() {
            Some((_, until, within)) if from <= *until + SAME_STRETCH_MIN => {
                *until = (*until).max(to);
                within.push(listen);
            }
            _ => blocks.push((from, to, vec![listen])),
        }
    }
    Some(BiggestDay {
        day: date(day),
        listened_ms: of_day.iter().map(|listen| listen.listened_ms).sum(),
        plays: of_day.iter().filter(|listen| listen.counts).count() as i64,
        first,
        last,
        blocks: blocks
            .into_iter()
            .map(|(from_min, to_min, within)| Block {
                from_min,
                to_min,
                album: most_played_albums(reading, &within, 1).into_iter().next(),
            })
            .collect(),
        albums: most_played_albums(reading, &of_day, 3),
    })
}

/// The artists and songs first played this year, where anything was
/// played before it to tell them from.
fn new_this_year(
    reading: &Reading,
    counted: &[&Listen],
    artists: &Tally,
    first_day: i64,
) -> Option<New> {
    if !reading
        .listens
        .first()
        .is_some_and(|listen| listen.day() < first_day)
    {
        return None;
    }
    // When each was first played, ever.
    let mut song_first: HashMap<usize, i64> = HashMap::new();
    let mut artist_first: HashMap<usize, (i64, i64)> = HashMap::new();
    for listen in reading.listens.iter().filter(|listen| listen.counts) {
        song_first.entry(listen.song).or_insert(listen.day());
        if let Some(artist) = reading.artist_of(listen) {
            artist_first
                .entry(artist)
                .or_insert((listen.day(), listen.at));
        }
    }
    let new_songs = counted
        .iter()
        .map(|listen| listen.song)
        .collect::<HashSet<_>>()
        .into_iter()
        .filter(|song| song_first.get(song).is_some_and(|day| *day >= first_day))
        .count();
    let new_artists: Vec<(usize, i64)> = artists
        .top(artists.len())
        .into_iter()
        .filter(|(artist, _)| {
            artist_first
                .get(artist)
                .is_some_and(|(day, _)| *day >= first_day)
        })
        .collect();
    let stuck = new_artists.first().map(|(artist, plays)| {
        let mut months = vec![0i64; 12];
        for listen in counted
            .iter()
            .filter(|listen| reading.artist_of(listen) == Some(*artist))
        {
            months[month_of(listen)] += 1;
        }
        Stuck {
            artist: reading.heard_artist(*artist, *plays),
            first_played: artist_first[artist].1,
            months,
        }
    });
    Some(New {
        artists: new_artists.len(),
        songs: new_songs,
        stuck,
        also: new_artists
            .iter()
            .skip(1)
            .take(4)
            .map(|(artist, plays)| reading.heard_artist(*artist, *plays))
            .collect(),
    })
}

/// What the year's plays were played from and on, among those that say,
/// and how long was heard in listen parties. `None` when none says.
fn how_listened(of_year: &[&Listen]) -> Option<How> {
    let mut sources: HashMap<&str, i64> = HashMap::new();
    let mut platforms: HashMap<&str, i64> = HashMap::new();
    for listen in of_year.iter().filter(|listen| listen.counts) {
        if let Some(source) = listen.source.as_deref() {
            *sources.entry(source).or_default() += 1;
        }
        if let Some(platform) = listen.platform {
            *platforms.entry(platform).or_default() += 1;
        }
    }
    let party_ms: i64 = of_year
        .iter()
        .filter(|listen| listen.party)
        .map(|listen| listen.listened_ms)
        .sum();
    if sources.is_empty() && platforms.is_empty() && party_ms == 0 {
        return None;
    }
    Some(How {
        sources: shares(sources)
            .into_iter()
            .map(|(source, share)| SourceShare { source, share })
            .collect(),
        platforms: shares(platforms)
            .into_iter()
            .map(|(platform, share)| PlatformShare { platform, share })
            .collect(),
        party_ms,
    })
}

/// What part of the whole each is, in hundredths that sum to 100, largest
/// first.
fn shares(counts: HashMap<&str, i64>) -> Vec<(String, i64)> {
    let total: i64 = counts.values().sum();
    if total == 0 {
        return Vec::new();
    }
    let mut parts: Vec<(&str, i64)> = counts.into_iter().collect();
    parts.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(b.0)));
    let mut shares: Vec<(String, i64, i64)> = parts
        .iter()
        .map(|(name, count)| ((*name).to_owned(), count * 100 / total, count * 100 % total))
        .collect();
    // What rounding down left over goes to those that lost most by it.
    let mut left = 100 - shares.iter().map(|(_, share, _)| share).sum::<i64>();
    let mut by_loss: Vec<usize> = (0..shares.len()).collect();
    by_loss.sort_by(|a, b| shares[*b].2.cmp(&shares[*a].2).then(a.cmp(b)));
    for part in by_loss {
        if left == 0 {
            break;
        }
        shares[part].1 += 1;
        left -= 1;
    }
    shares
        .into_iter()
        .map(|(name, share, _)| (name, share))
        .collect()
}

/// What the account has brought in from elsewhere that touches a year, as
/// far as a kept summary depends on it: a mark that changes when a play in
/// the year arrives or is removed, or one of their songs is found.
async fn imports_mark(db: &SqlitePool, account: Uuid, year: i64) -> sqlx::Result<String> {
    let (plays, when, found, tracks): (i64, i64, i64, i64) = sqlx::query_as(
        "SELECT COUNT(*),
                COALESCE(SUM(p.played_at % 1000003), 0),
                COALESCE(SUM(s.matched = 'yes'), 0),
                COALESCE(SUM(s.track_id IS NOT NULL), 0)
         FROM imported_play p
         JOIN imported_song s ON s.id = p.song_id
         WHERE p.account_id = ? AND p.played_at >= ? AND p.played_at < ?",
    )
    .bind(account)
    .bind(first_day_of(year) * DAY_MS - WIDEST_OFFSET_MS)
    .bind(day_after(year) * DAY_MS + WIDEST_OFFSET_MS)
    .fetch_one(db)
    .await?;
    Ok(format!("{plays}/{when}/{found}/{tracks}"))
}

type Kept = (Option<Uuid>, Option<String>, Option<String>, Option<String>);

/// A year's summary as it stands, with the tracks of its playlist: the one
/// kept, where one is and still holds, and otherwise worked out now, and
/// kept if the year has been over long enough. `None` for a year that is
/// not over, or has too few plays.
async fn current(
    db: &SqlitePool,
    account: Uuid,
    year: i64,
    offset_min: i64,
) -> sqlx::Result<Option<(Value, Vec<Uuid>)>> {
    if !is_over(year, offset_min) {
        return Ok(None);
    }
    let kept: Option<Kept> = sqlx::query_as(
        "SELECT playlist_id, summary, playlist_tracks, imports
         FROM year_summary WHERE account_id = ? AND year = ?",
    )
    .bind(account)
    .bind(year)
    .fetch_optional(db)
    .await?;
    let (playlist, kept_summary, kept_tracks, kept_mark) = kept.unwrap_or_default();
    let mark = imports_mark(db, account, year).await?;
    let keep = is_settled_on(year, today(offset_min));

    let as_kept = match (keep, kept_summary, kept_tracks) {
        (true, Some(summary), Some(tracks)) if kept_mark.as_deref() == Some(mark.as_str()) => {
            match (
                serde_json::from_str::<Value>(&summary),
                serde_json::from_str::<Vec<Uuid>>(&tracks),
            ) {
                (Ok(mut summary), Ok(tracks)) => {
                    refresh_tracks(db, &mut summary).await?;
                    Some((summary, tracks))
                }
                _ => None,
            }
        }
        _ => None,
    };
    let (mut summary, tracks) = match as_kept {
        Some(kept) => kept,
        None => {
            let Some((made, tracks)) = make(db, account, year, offset_min).await? else {
                return Ok(None);
            };
            let summary = serde_json::to_value(&made).unwrap_or(Value::Null);
            if keep {
                sqlx::query(
                    "INSERT INTO year_summary
                         (account_id, year, summary, playlist_tracks, made_at, imports)
                     VALUES (?, ?, ?, ?, ?, ?)
                     ON CONFLICT (account_id, year) DO UPDATE SET
                         summary = excluded.summary,
                         playlist_tracks = excluded.playlist_tracks,
                         made_at = excluded.made_at,
                         imports = excluded.imports",
                )
                .bind(account)
                .bind(year)
                .bind(summary.to_string())
                .bind(serde_json::to_string(&tracks).unwrap_or_default())
                .bind(unix_now_ms() / 1000)
                .bind(&mark)
                .execute(db)
                .await?;
            }
            (summary, tracks)
        }
    };
    // The playlist made of it, while that exists, is not part of what is
    // kept.
    if let Some(of) = summary.get_mut("playlist").and_then(Value::as_object_mut) {
        of.insert(
            "playlist_id".to_owned(),
            serde_json::to_value(playlist).unwrap_or(Value::Null),
        );
    }
    Ok(Some((summary, tracks)))
}

/// The summary of one of the account's years. `None` for a year that is
/// not over, or has too few plays to look back at.
pub async fn summary(
    db: &SqlitePool,
    account: Uuid,
    year: i64,
    offset_min: i64,
) -> sqlx::Result<Option<Value>> {
    Ok(current(db, account, year, offset_min)
        .await?
        .map(|(summary, _)| summary))
}

/// Puts the catalog's tracks in a kept summary as the catalog has them
/// now: what it kept of them may have changed since, their audio above
/// all. A track that has gone is left out; its song keeps its name.
async fn refresh_tracks(db: &SqlitePool, summary: &mut Value) -> sqlx::Result<()> {
    fn ids(value: &Value, found: &mut Vec<Uuid>) {
        match value {
            Value::Object(fields) => {
                for (name, value) in fields {
                    let id = (name == "track")
                        .then(|| value.get("id").and_then(Value::as_str))
                        .flatten()
                        .and_then(|id| Uuid::parse_str(id).ok());
                    match id {
                        Some(id) => found.push(id),
                        None => ids(value, found),
                    }
                }
            }
            Value::Array(values) => values.iter().for_each(|value| ids(value, found)),
            _ => {}
        }
    }
    fn put(value: &mut Value, tracks: &HashMap<Uuid, Value>) {
        match value {
            Value::Object(fields) => {
                for (name, value) in fields.iter_mut() {
                    let id = (name == "track")
                        .then(|| value.get("id").and_then(Value::as_str))
                        .flatten()
                        .and_then(|id| Uuid::parse_str(id).ok());
                    match id {
                        Some(id) => *value = tracks.get(&id).cloned().unwrap_or(Value::Null),
                        None => put(value, tracks),
                    }
                }
            }
            Value::Array(values) => values.iter_mut().for_each(|value| put(value, tracks)),
            _ => {}
        }
    }
    let mut found = Vec::new();
    ids(summary, &mut found);
    found.sort_unstable();
    found.dedup();
    let tracks: HashMap<Uuid, Value> = collections::listed(db, &found)
        .await?
        .into_iter()
        .filter_map(|(id, listed)| Some((id, serde_json::to_value(listed).ok()?)))
        .collect();
    put(summary, &tracks);
    Ok(())
}

/// Makes the playlist of one of the account's years, its most played
/// songs in the order they came into the year, or answers the one already
/// made if the account still has it. `None` for a year that cannot be
/// looked back at.
pub async fn playlist(
    db: &SqlitePool,
    account: Uuid,
    year: i64,
    offset_min: i64,
) -> Result<Option<Playlist>, NameError> {
    let Some((_, tracks)) = current(db, account, year, offset_min).await? else {
        return Ok(None);
    };
    let made: Option<Uuid> = sqlx::query_scalar(
        "SELECT playlist_id FROM year_summary WHERE account_id = ? AND year = ?",
    )
    .bind(account)
    .bind(year)
    .fetch_optional(db)
    .await?
    .flatten();
    if let Some(made) = made
        && let Some(playlist) = collections::playlists_by_id(db, account, &[made])
            .await?
            .remove(&made)
    {
        return Ok(Some(playlist));
    }

    let playlist =
        collections::create_playlist_named_after(db, account, &format!("Your {year}")).await?;
    let now = unix_now_ms() / 1000;
    let mut tx = db.begin().await?;
    let mut place = 0i64;
    for track in &tracks {
        // A track that has gone since the summary was kept is left out.
        let put = sqlx::query(
            "INSERT INTO playlist_entry (id, playlist_id, track_id, position, added_at)
             SELECT ?, ?, id, ?, ? FROM track WHERE id = ?",
        )
        .bind(Uuid::now_v7())
        .bind(playlist.id)
        .bind(place)
        .bind(now)
        .bind(track)
        .execute(&mut *tx)
        .await?;
        place += put.rows_affected() as i64;
    }
    sqlx::query(
        "INSERT INTO year_summary (account_id, year, playlist_id) VALUES (?, ?, ?)
         ON CONFLICT (account_id, year) DO UPDATE SET playlist_id = excluded.playlist_id",
    )
    .bind(account)
    .bind(year)
    .bind(playlist.id)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(collections::playlists_by_id(db, account, &[playlist.id])
        .await?
        .remove(&playlist.id))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shares_sum_to_a_hundred() {
        let counts = HashMap::from([("album", 1), ("playlist", 1), ("radio", 1)]);
        let shares = shares(counts);
        assert_eq!(shares.iter().map(|(_, share)| share).sum::<i64>(), 100);
        assert_eq!(shares[0], ("album".to_owned(), 34));
        assert_eq!(shares[2], ("radio".to_owned(), 33));

        let lopsided =
            HashMap::from([("album", 54), ("playlist", 21), ("radio", 14), ("link", 11)]);
        assert_eq!(
            super::shares(lopsided),
            [
                ("album".to_owned(), 54),
                ("playlist".to_owned(), 21),
                ("radio".to_owned(), 14),
                ("link".to_owned(), 11)
            ]
        );
    }

    #[test]
    fn a_year_runs_from_december_to_november() {
        assert_eq!(date(first_day_of(2027)), "2026-12-01");
        assert_eq!(date(day_after(2027) - 1), "2027-11-30");
        assert_eq!(year_of(days_from_civil(2026, 11, 30)), 2026);
        assert_eq!(year_of(days_from_civil(2026, 12, 1)), 2027);
        assert_eq!(year_of(days_from_civil(2026, 12, 31)), 2027);
        assert_eq!(year_of(days_from_civil(2027, 1, 1)), 2027);
        assert_eq!(year_of(days_from_civil(2027, 11, 30)), 2027);
        assert_eq!(year_of(days_from_civil(2027, 12, 1)), 2028);
        // The 29 February is the year's whose January it follows.
        assert_eq!(day_after(2027) - first_day_of(2027), 365);
        assert_eq!(day_after(2028) - first_day_of(2028), 366);
        assert_eq!(day_after(2029) - first_day_of(2029), 365);
        assert_eq!(
            (0..12).map(calendar_month).collect::<Vec<_>>(),
            [12, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
        );
    }

    #[test]
    fn a_year_is_over_on_its_first_of_december_by_the_listeners_clock() {
        // The listener's day half an hour either side of a midnight by
        // UTC, by a clock so many minutes from it.
        let day_at =
            |now_ms: i64, offset_min: i64| (now_ms + offset_min * MINUTE_MS).div_euclid(DAY_MS);
        let before = days_from_civil(2027, 12, 1) * DAY_MS - 30 * MINUTE_MS;
        let after = before + HOUR_MS;

        assert!(!is_over_on(2027, days_from_civil(2027, 11, 30)));
        assert!(is_over_on(2027, days_from_civil(2027, 12, 1)));
        assert!(is_over_on(2027, days_from_civil(2028, 6, 1)));
        // The year before is over all the while, the one after not yet.
        assert!(is_over_on(2026, days_from_civil(2027, 11, 30)));
        assert!(!is_over_on(2028, days_from_civil(2027, 12, 31)));

        // 23:30 on 30 November by UTC is already 1 December an hour east.
        assert!(!is_over_on(2027, day_at(before, 0)));
        assert!(is_over_on(2027, day_at(before, 60)));
        // And 00:30 on 1 December is still November an hour west.
        assert!(is_over_on(2027, day_at(after, 0)));
        assert!(!is_over_on(2027, day_at(after, -60)));

        // Nothing from before there were plays to keep.
        assert!(!is_over_on(1969, days_from_civil(2027, 12, 1)));
    }

    #[test]
    fn a_years_summary_is_kept_from_the_fifteenth_of_december() {
        assert!(!is_settled_on(2027, days_from_civil(2027, 12, 1)));
        assert!(!is_settled_on(2027, days_from_civil(2027, 12, 14)));
        assert!(is_settled_on(2027, days_from_civil(2027, 12, 15)));
        assert!(is_settled_on(2027, days_from_civil(2029, 1, 1)));
    }

    #[test]
    fn the_longest_run_is_the_earliest_of_its_length() {
        let days = [true, true, false, true, true, true, false, true, true, true];
        assert_eq!(longest_run(&days), Some((3, 3)));
        assert_eq!(longest_run(&[false, false]), None);
        assert_eq!(longest_run(&[]), None);
    }
}
