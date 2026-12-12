//! What a person has listened to, told back to them: how often a song, an
//! album or an artist, what the last weeks held, and a look back at a
//! year. Plays brought in from another service count with those made here.

mod common;

use std::time::{SystemTime, UNIX_EPOCH};

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use common::{ALBUM, UNKNOWN, get, mount_album, post, send};
use modulo_server::{AppState, api, auth};
use serde_json::{Value, json};
use uuid::Uuid;
use wiremock::MockServer;

/// Radiohead, as the album's fixture credits them.
const RADIOHEAD: &str = "a74b1b7f-71a5-4011-9441-d0b5e4122711";

const MINUTE: i64 = 60_000;
const HOUR: i64 = 60 * MINUTE;
const DAY: i64 = 24 * HOUR;

struct Setup {
    app: Router,
    state: AppState,
    album: String,
    /// The album's tracks, in its order, with their titles and lengths.
    tracks: Vec<String>,
    titles: Vec<String>,
    lengths: Vec<i64>,
    _musicbrainz: MockServer,
}

/// A server with OK Computer in its catalog: twelve songs by Radiohead,
/// "Airbag" first and "Karma Police" sixth.
async fn setup() -> Setup {
    let musicbrainz = MockServer::start().await;
    mount_album(&musicbrainz).await;
    let state = common::state(&musicbrainz).await;
    let app = api::router(state.clone());
    let (status, album) = post(
        &app,
        "/api/v1/catalog/albums",
        json!({ "musicbrainz_id": ALBUM }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{album}");
    let tracks = album["tracks"].as_array().unwrap();
    Setup {
        app,
        state,
        album: album["id"].as_str().unwrap().to_owned(),
        tracks: tracks
            .iter()
            .map(|track| track["id"].as_str().unwrap().to_owned())
            .collect(),
        titles: tracks
            .iter()
            .map(|track| track["title"].as_str().unwrap().to_owned())
            .collect(),
        lengths: tracks
            .iter()
            .map(|track| track["duration_ms"].as_i64().unwrap())
            .collect(),
        _musicbrainz: musicbrainz,
    }
}

/// Days since 1970 of a date.
fn day(year: i64, month: i64, day: i64) -> i64 {
    let year = if month <= 2 { year - 1 } else { year };
    let era = year.div_euclid(400);
    let of_era = year.rem_euclid(400);
    let of_year = (153 * (month + if month > 2 { -3 } else { 9 }) + 2) / 5 + day - 1;
    era * 146_097 + of_era * 365 + of_era / 4 - of_era / 100 + of_year - 719_468
}

/// A day counted from 1970, as `YYYY-MM-DD`.
fn date(days: i64) -> String {
    // Found by looking: near enough the day that nothing else is tried.
    let mut year = 1970 + days / 366;
    while day(year + 1, 1, 1) <= days {
        year += 1;
    }
    let mut month = 1;
    while month < 12 && day(year, month + 1, 1) <= days {
        month += 1;
    }
    format!("{year:04}-{month:02}-{:02}", days - day(year, month, 1) + 1)
}

/// A time on the UTC clock, in Unix milliseconds.
fn utc(year: i64, month: i64, of_month: i64, hour: i64, minute: i64) -> i64 {
    day(year, month, of_month) * DAY + hour * HOUR + minute * MINUTE
}

/// The day it is now, by UTC.
fn today() -> i64 {
    let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap();
    now.as_millis() as i64 / DAY
}

/// `more` written over `value`.
fn with(mut value: Value, more: Value) -> Value {
    for (name, field) in more.as_object().unwrap() {
        value[name] = field.clone();
    }
    value
}

/// A play here, of a minute and forty seconds.
fn play(track: &str, played_at: i64) -> Value {
    json!({ "track_id": track, "played_at": played_at, "listened_ms": 100_000 })
}

async fn record(app: &Router, plays: Vec<Value>) {
    let sent = plays.len();
    let (status, recorded) = post(app, "/api/v1/plays", json!({ "plays": plays })).await;
    assert_eq!(status, StatusCode::OK, "{recorded}");
    assert_eq!(recorded["recorded"], sent, "{recorded}");
}

async fn start(app: &Router, service: &str) -> String {
    let (status, made) = post(app, "/api/v1/me/imports", json!({ "service": service })).await;
    assert_eq!(status, StatusCode::OK, "{made}");
    made["id"].as_str().unwrap().to_owned()
}

/// A play somewhere else, as the app sends one from an export.
fn elsewhere(title: &str, artist: &str, at: i64, listened_ms: Option<i64>) -> Value {
    json!({ "at": at, "listened_ms": listened_ms, "title": title, "artist": artist })
}

async fn bring_in(app: &Router, import: &str, plays: Vec<Value>) {
    let (status, taken) = post(
        app,
        &format!("/api/v1/me/imports/{import}/plays"),
        json!({ "plays": plays }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{taken}");
}

/// Has the songs an import names by this title be the catalog's track,
/// as when they are found.
async fn found_as(state: &AppState, title: &str, track: &str) {
    sqlx::query("UPDATE imported_song SET track_id = ?, matched = 'yes' WHERE title = ?")
        .bind(Uuid::parse_str(track).unwrap())
        .bind(title)
        .execute(&state.db)
        .await
        .unwrap();
}

async fn put(app: &Router, uri: &str) -> StatusCode {
    send(app, Request::put(uri).body(Body::empty()).unwrap())
        .await
        .0
}

async fn get_as(app: &Router, uri: &str, token: &str) -> (StatusCode, Value) {
    let request = Request::get(uri)
        .header(header::AUTHORIZATION, format!("Bearer {token}"))
        .body(Body::empty())
        .unwrap();
    send(app, request).await
}

/// Someone else on the server, signed in under the token `sam`.
async fn sign_in_sam(state: &AppState) {
    let sam = auth::store::create_user(&state.db, "sam", "!", false)
        .await
        .unwrap();
    auth::store::create_session(&state.db, sam.id, &auth::hash_token("sam"), "x")
        .await
        .unwrap();
}

/// OK Computer as an album that was played, so many times.
fn ok_computer(s: &Setup, plays: i64) -> Value {
    json!({
        "plays": plays,
        "title": "OK Computer",
        "artist": "Radiohead",
        "album_id": s.album,
        "release_group": ALBUM,
    })
}

async fn radiohead(state: &AppState) -> Uuid {
    sqlx::query_scalar("SELECT id FROM artist WHERE name = 'Radiohead'")
        .fetch_one(&state.db)
        .await
        .unwrap()
}

#[tokio::test]
async fn a_songs_plays_include_those_elsewhere_that_were_long_enough() {
    let s = setup().await;
    let airbag = &s.tracks[0];
    let noon = utc(2026, 3, 10, 12, 0);
    let heard = format!("/api/v1/catalog/tracks/{airbag}/heard");

    let (status, never) = get(&s.app, &heard).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        never,
        json!({ "plays": 0, "first_played": null, "last_played": null })
    );

    record(&s.app, vec![play(airbag, noon), play(airbag, noon + HOUR)]).await;
    let import = start(&s.app, "spotify").await;
    bring_in(
        &s.app,
        &import,
        vec![
            // Most of the song, and before any play here.
            elsewhere("Airbag", "Radiohead", noon - DAY, Some(200_000)),
            // Under half of its 4:44, and under four minutes: not a play.
            elsewhere("Airbag", "Radiohead", noon + 2 * HOUR, Some(140_000)),
            // An export that does not say how long is taken at its word.
            elsewhere("Airbag", "Radiohead", noon + 3 * HOUR, None),
            // Some other song.
            elsewhere("Lullaby", "Low", noon + 4 * HOUR, Some(200_000)),
        ],
    )
    .await;

    // Until the song is found to be this one, its plays are not this one's.
    let (_, here) = get(&s.app, &heard).await;
    assert_eq!(here["plays"], 2);

    // Found by its recording alone, as a song only plays name is.
    sqlx::query(
        "UPDATE imported_song
         SET matched = 'yes',
             mb_recording_id = (SELECT mb_recording_id FROM track WHERE id = ?)
         WHERE title = 'Airbag'",
    )
    .bind(Uuid::parse_str(airbag).unwrap())
    .execute(&s.state.db)
    .await
    .unwrap();

    let (_, all) = get(&s.app, &heard).await;
    assert_eq!(
        all,
        json!({
            "plays": 4,
            "first_played": noon - DAY,
            "last_played": noon + 3 * HOUR,
        })
    );

    let (status, missing) = get(&s.app, &format!("/api/v1/catalog/tracks/{UNKNOWN}/heard")).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    assert_eq!(missing["error"]["code"], "not_found");
}

#[tokio::test]
async fn an_albums_plays_are_its_songs_together_and_each() {
    let s = setup().await;
    let noon = utc(2026, 3, 10, 12, 0);
    record(
        &s.app,
        vec![
            play(&s.tracks[2], noon),
            play(&s.tracks[0], noon + HOUR),
            play(&s.tracks[0], noon + 2 * HOUR),
        ],
    )
    .await;
    let import = start(&s.app, "spotify").await;
    bring_in(
        &s.app,
        &import,
        vec![
            elsewhere("Airbag", "Radiohead", noon + DAY, Some(200_000)),
            elsewhere("Airbag", "Radiohead", noon + 2 * DAY, Some(20_000)),
        ],
    )
    .await;
    found_as(&s.state, "Airbag", &s.tracks[0]).await;

    let (status, heard) = get(&s.app, &format!("/api/v1/catalog/albums/{}/heard", s.album)).await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        heard,
        json!({
            "plays": 4,
            "first_played": noon,
            "last_played": noon + DAY,
            "tracks": [
                { "track_id": s.tracks[0], "plays": 3 },
                { "track_id": s.tracks[2], "plays": 1 },
            ],
        })
    );
    let (status, _) = get(&s.app, &format!("/api/v1/catalog/albums/{UNKNOWN}/heard")).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn an_artists_most_played_are_told_once_five_songs_have_been_played() {
    let s = setup().await;
    let artist = radiohead(&s.state).await;
    let heard = format!("/api/v1/catalog/artists/{artist}/heard");
    let noon = utc(2026, 3, 10, 12, 0);
    record(
        &s.app,
        vec![
            play(&s.tracks[0], noon),
            play(&s.tracks[1], noon + HOUR),
            play(&s.tracks[2], noon + 2 * HOUR),
            play(&s.tracks[3], noon + 3 * HOUR),
            play(&s.tracks[2], noon + 4 * HOUR),
            play(&s.tracks[2], noon + 5 * HOUR),
        ],
    )
    .await;
    // A song of theirs the catalog does not have, played elsewhere and
    // found to be theirs.
    let import = start(&s.app, "spotify").await;
    bring_in(
        &s.app,
        &import,
        vec![elsewhere(
            "True Love Waits",
            "Radiohead",
            noon + 6 * HOUR,
            Some(200_000),
        )],
    )
    .await;
    sqlx::query("UPDATE imported_song SET matched = 'yes', mb_recording_id = ?, mb_artist_id = ?")
        .bind(Uuid::from_u128(77))
        .bind(Uuid::parse_str(RADIOHEAD).unwrap())
        .execute(&s.state.db)
        .await
        .unwrap();

    let (status, four) = get(&s.app, &heard).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        four,
        json!({
            "plays": 7,
            "first_played": noon,
            "last_played": noon + 6 * HOUR,
            "top": [],
        })
    );

    record(&s.app, vec![play(&s.tracks[4], noon + 7 * HOUR)]).await;

    let (_, five) = get(&s.app, &heard).await;
    assert_eq!(five["plays"], 8);
    let top = five["top"].as_array().unwrap();
    // The most played, then the rest by which was played latest.
    let order: Vec<(&str, i64)> = top
        .iter()
        .map(|song| {
            (
                song["id"].as_str().unwrap(),
                song["plays"].as_i64().unwrap(),
            )
        })
        .collect();
    assert_eq!(
        order,
        [
            (s.tracks[2].as_str(), 3),
            (s.tracks[4].as_str(), 1),
            (s.tracks[3].as_str(), 1),
            (s.tracks[1].as_str(), 1),
            (s.tracks[0].as_str(), 1),
        ]
    );
    // Each as a song is listed anywhere, to be played from there.
    assert_eq!(top[0]["title"], s.titles[2]);
    assert_eq!(top[0]["album"]["id"], s.album);

    let (status, _) = get(&s.app, &format!("/api/v1/catalog/artists/{UNKNOWN}/heard")).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn the_librarys_songs_are_ordered_by_plays_here_and_elsewhere() {
    let s = setup().await;
    assert_eq!(
        put(&s.app, &format!("/api/v1/me/albums/{}", s.album)).await,
        StatusCode::NO_CONTENT
    );
    let noon = utc(2026, 3, 10, 12, 0);
    record(
        &s.app,
        vec![
            play(&s.tracks[1], noon),
            play(&s.tracks[1], noon + HOUR),
            play(&s.tracks[3], noon + 2 * HOUR),
        ],
    )
    .await;
    let import = start(&s.app, "apple_music").await;
    let exit_music = "Exit Music (for a Film)";
    bring_in(
        &s.app,
        &import,
        vec![
            elsewhere(exit_music, "Radiohead", noon - DAY, Some(200_000)),
            elsewhere(exit_music, "Radiohead", noon - 2 * DAY, Some(200_000)),
            // Too little of its 4:24 to count.
            elsewhere(exit_music, "Radiohead", noon - 3 * DAY, Some(100_000)),
        ],
    )
    .await;
    found_as(&s.state, exit_music, &s.tracks[3]).await;

    let (status, page) = get(&s.app, "/api/v1/me/songs/page?order=plays&limit=3").await;

    assert_eq!(status, StatusCode::OK, "{page}");
    let items: Vec<(&str, i64)> = page["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|song| {
            (
                song["id"].as_str().unwrap(),
                song["plays"].as_i64().unwrap(),
            )
        })
        .collect();
    assert_eq!(
        items,
        [
            (s.tracks[3].as_str(), 3),
            (s.tracks[1].as_str(), 2),
            (s.tracks[0].as_str(), 0),
        ]
    );
    // A page in another order says nothing of plays.
    let (_, by_title) = get(&s.app, "/api/v1/me/songs/page?order=title&limit=1").await;
    assert!(by_title["items"][0].get("plays").is_none(), "{by_title}");
}

#[tokio::test]
async fn a_play_near_midnight_is_on_the_listeners_own_day() {
    let s = setup().await;
    record(
        &s.app,
        vec![
            // Half past midnight on the 11th, an hour east of UTC.
            with(
                play(&s.tracks[0], utc(2026, 3, 10, 23, 30)),
                json!({ "utc_offset_min": 60 }),
            ),
            // No word of where: on whatever day the asker's clock makes it.
            play(&s.tracks[1], utc(2026, 3, 10, 23, 40)),
            // Ten past seven in the evening of the 10th, five hours west.
            with(
                play(&s.tracks[2], utc(2026, 3, 11, 0, 10)),
                json!({ "utc_offset_min": -300 }),
            ),
        ],
    )
    .await;
    let import = start(&s.app, "spotify").await;
    bring_in(
        &s.app,
        &import,
        vec![
            with(
                elsewhere("Lullaby", "Low", utc(2026, 3, 10, 23, 50), Some(200_000)),
                json!({ "utc_offset_min": 120 }),
            ),
            elsewhere("Lullaby", "Low", utc(2026, 3, 10, 23, 55), Some(200_000)),
        ],
    )
    .await;
    let plays_on = async |day: &str, clock: &str| {
        let (status, of) = get(&s.app, &format!("/api/v1/me/listening/days/{day}{clock}")).await;
        assert_eq!(status, StatusCode::OK, "{of}");
        assert_eq!(of["from"], day);
        of["plays"].as_i64().unwrap()
    };

    // Asked from a clock on UTC: the two that do not say are on the 10th.
    assert_eq!(plays_on("2026-03-10", "").await, 3);
    assert_eq!(plays_on("2026-03-11", "").await, 2);
    // Asked from an hour east: they are past midnight, and those that say
    // where they were made are where they were.
    assert_eq!(plays_on("2026-03-10", "?utc_offset_min=60").await, 1);
    assert_eq!(plays_on("2026-03-11", "?utc_offset_min=60").await, 4);
}

#[tokio::test]
async fn the_last_four_weeks_are_a_bar_a_day() {
    let s = setup().await;
    let today = today();
    let noon = |days_ago: i64| (today - days_ago) * DAY + 12 * HOUR;
    record(
        &s.app,
        vec![
            play(&s.tracks[0], noon(0)),
            play(&s.tracks[0], noon(0) + 5 * MINUTE),
            play(&s.tracks[2], noon(27)),
            // A day too long ago.
            play(&s.tracks[3], noon(28)),
        ],
    )
    .await;
    // A song left early is time listened, and no play.
    let (status, _) = post(
        &s.app,
        "/api/v1/plays",
        json!({
            "plays": [],
            "skips": [{
                "track_id": s.tracks[1],
                "started_at": noon(0) + 10 * MINUTE,
                "listened_ms": 10_000,
            }],
        }),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    // Songs the catalog does not have, of no length anyone knows: half a
    // minute of one is a play.
    let import = start(&s.app, "youtube_music").await;
    let on_album = |play: Value| with(play, json!({ "album": "Album X" }));
    bring_in(
        &s.app,
        &import,
        vec![
            on_album(elsewhere("Song X", "Artist X", noon(3), Some(200_000))),
            on_album(elsewhere(
                "Song X",
                "Artist X",
                noon(3) + 5 * MINUTE,
                Some(10_000),
            )),
            // Does not say how long: until the next one began, 90 seconds on.
            on_album(elsewhere("Song Y", "Artist X", noon(3) + 10 * MINUTE, None)),
            on_album(elsewhere(
                "Song Y",
                "Artist X",
                noon(3) + 10 * MINUTE + 90_000,
                Some(40_000),
            )),
        ],
    )
    .await;

    let (status, listening) = get(&s.app, "/api/v1/me/listening?window=4w").await;

    assert_eq!(status, StatusCode::OK, "{listening}");
    assert_eq!(listening["window"], "4w");
    assert_eq!(listening["from"], date(today - 27));
    assert_eq!(listening["to"], date(today));
    // Today's two plays and the song left early, the play four weeks ago,
    // and everything heard elsewhere, counted or not.
    assert_eq!(listening["listened_ms"], 210_000 + 100_000 + 340_000);
    assert_eq!(listening["estimated"], true);
    assert_eq!(listening["songs"], 4);
    assert_eq!(listening["artists"], 2);

    let album_x = |plays: i64| {
        json!({
            "plays": plays,
            "title": "Album X",
            "artist": "Artist X",
            "album_id": null,
            "release_group": null,
        })
    };
    let bars = listening["bars"].as_array().unwrap();
    assert_eq!(bars.len(), 28);
    assert_eq!(
        bars[27],
        json!({
            "from": date(today),
            "days": 1,
            "listened_ms": 210_000,
            "plays": 2,
            "album": ok_computer(&s, 2),
        })
    );
    assert_eq!(
        bars[24],
        json!({
            "from": date(today - 3),
            "days": 1,
            "listened_ms": 340_000,
            "plays": 3,
            "album": album_x(3),
        })
    );
    assert_eq!(
        bars[0],
        json!({
            "from": date(today - 27),
            "days": 1,
            "listened_ms": 100_000,
            "plays": 1,
            "album": ok_computer(&s, 1),
        })
    );
    assert_eq!(
        bars[1],
        json!({
            "from": date(today - 26),
            "days": 1,
            "listened_ms": 0,
            "plays": 0,
            "album": null,
        })
    );

    // Most played first, and of those played alike, the latest.
    let songs: Vec<(&str, i64)> = listening["songs_top"]
        .as_array()
        .unwrap()
        .iter()
        .map(|song| {
            (
                song["title"].as_str().unwrap(),
                song["plays"].as_i64().unwrap(),
            )
        })
        .collect();
    assert_eq!(
        songs,
        [
            ("Airbag", 2),
            ("Song Y", 2),
            ("Song X", 1),
            (s.titles[2].as_str(), 1)
        ]
    );
    let airbag = &listening["songs_top"][0];
    assert_eq!(airbag["artist"], "Radiohead");
    assert_eq!(airbag["track"]["id"], s.tracks[0]);
    assert_eq!(airbag["track"]["album"]["id"], s.album);
    assert_eq!(
        listening["songs_top"][1],
        json!({
            "plays": 2,
            "title": "Song Y",
            "artist": "Artist X",
            "track": null,
            "recording": null,
        })
    );
    assert_eq!(
        listening["artists_top"],
        json!([
            {
                "plays": 3,
                "name": "Radiohead",
                "artist_id": radiohead(&s.state).await,
                "musicbrainz_id": RADIOHEAD,
            },
            { "plays": 3, "name": "Artist X", "artist_id": null, "musicbrainz_id": null },
        ])
    );
    assert_eq!(
        listening["albums_top"],
        json!([ok_computer(&s, 3), album_x(3)])
    );

    let (status, refused) = get(&s.app, "/api/v1/me/listening?window=1y").await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{refused}");
}

#[tokio::test]
async fn the_last_six_months_are_a_bar_a_week_ending_today() {
    let s = setup().await;
    let today = today();
    let noon = |days_ago: i64| (today - days_ago) * DAY + 12 * HOUR;
    record(
        &s.app,
        vec![
            play(&s.tracks[0], noon(0)),
            play(&s.tracks[1], noon(6)),
            play(&s.tracks[2], noon(7)),
            play(&s.tracks[3], noon(181)),
            // A day too long ago.
            play(&s.tracks[4], noon(182)),
        ],
    )
    .await;

    let (status, listening) = get(&s.app, "/api/v1/me/listening?window=6m").await;

    assert_eq!(status, StatusCode::OK, "{listening}");
    assert_eq!(listening["window"], "6m");
    assert_eq!(listening["from"], date(today - 181));
    assert_eq!(listening["to"], date(today));
    assert_eq!(listening["listened_ms"], 400_000);
    assert_eq!(listening["estimated"], false);
    assert_eq!(listening["songs"], 4);
    assert_eq!(listening["artists"], 1);
    let bars: Vec<(String, i64, i64)> = listening["bars"]
        .as_array()
        .unwrap()
        .iter()
        .map(|bar| {
            (
                bar["from"].as_str().unwrap().to_owned(),
                bar["days"].as_i64().unwrap(),
                bar["plays"].as_i64().unwrap(),
            )
        })
        .collect();
    assert_eq!(bars.len(), 26);
    assert_eq!(bars[25], (date(today - 6), 7, 2));
    assert_eq!(bars[24], (date(today - 13), 7, 1));
    assert_eq!(bars[23], (date(today - 20), 7, 0));
    assert_eq!(bars[0], (date(today - 181), 7, 1));
    assert_eq!(listening["bars"][25]["album"], ok_computer(&s, 2));
    assert_eq!(listening["bars"][23]["album"], Value::Null);
}

#[tokio::test]
async fn a_day_or_a_week_is_told_by_its_albums() {
    let s = setup().await;
    let noon = utc(2026, 6, 10, 12, 0);
    record(
        &s.app,
        vec![
            // The album it was played as part of, as the app says.
            with(play(&s.tracks[0], noon), json!({ "album_id": s.album })),
            // And one that does not say: the album the song is on.
            play(&s.tracks[1], noon + 5 * MINUTE),
            play(&s.tracks[2], noon + DAY),
        ],
    )
    .await;
    let import = start(&s.app, "spotify").await;
    bring_in(
        &s.app,
        &import,
        vec![
            // The catalog's song: on the catalog's album, whatever the
            // export calls it.
            with(
                elsewhere("Airbag", "Radiohead", noon + HOUR, Some(200_000)),
                json!({ "album": "OK Computer OKNOTOK 1997 2017" }),
            ),
            // Nothing the catalog has: on the album its export names.
            with(
                elsewhere("Lullaby", "Low", noon + 2 * HOUR, Some(200_000)),
                json!({ "album": "I Could Live in Hope" }),
            ),
        ],
    )
    .await;
    found_as(&s.state, "Airbag", &s.tracks[0]).await;

    let (status, one) = get(&s.app, "/api/v1/me/listening/days/2026-06-10").await;

    assert_eq!(status, StatusCode::OK, "{one}");
    assert_eq!(
        one,
        json!({
            "from": "2026-06-10",
            "days": 1,
            "listened_ms": 600_000,
            "estimated": false,
            "plays": 4,
            "albums": [
                ok_computer(&s, 3),
                {
                    "plays": 1,
                    "title": "I Could Live in Hope",
                    "artist": "Low",
                    "album_id": null,
                    "release_group": null,
                },
            ],
        })
    );

    let (_, week) = get(&s.app, "/api/v1/me/listening/days/2026-06-10?days=7").await;
    assert_eq!(week["days"], 7);
    assert_eq!(week["plays"], 5);
    assert_eq!(week["albums"][0], ok_computer(&s, 4));
    // The week before has nothing of it.
    let (_, before) = get(&s.app, "/api/v1/me/listening/days/2026-06-03?days=7").await;
    assert_eq!(before["plays"], 0);
    assert_eq!(before["albums"], json!([]));

    for refused in ["2026-06-31", "june", "2026-06-10?days=3"] {
        let (status, _) = get(&s.app, &format!("/api/v1/me/listening/days/{refused}")).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{refused}");
    }
}

/// The year 2025, 1 December 2024 to 30 November 2025, with something for
/// every part of its summary, listened to ten hours east of UTC: Airbag
/// from the year before and again in its December, Karma Police most of
/// all, the album through on its biggest day, and Low found in September
/// on another service.
async fn fill_2025(s: &Setup) {
    // A time on the listener's own clock.
    let local =
        |month, of_month, hour, minute| utc(2025, month, of_month, hour, minute) - 600 * MINUTE;
    let here = |track: usize, at: i64, more: Value| {
        with(
            with(play(&s.tracks[track], at), json!({ "utc_offset_min": 600 })),
            more,
        )
    };
    let from_playlist = json!({ "source": "playlist", "source_id": "p" });
    let mut plays = vec![
        // The last evening of the year before.
        here(
            0,
            utc(2024, 11, 30, 20, 0) - 600 * MINUTE,
            from_playlist.clone(),
        ),
        // December is the year's first month.
        here(
            0,
            utc(2024, 12, 20, 8, 0) - 600 * MINUTE,
            from_playlist.clone(),
        ),
        here(0, local(1, 10, 8, 0), from_playlist.clone()),
        here(0, local(1, 12, 8, 0), from_playlist.clone()),
        here(0, local(1, 20, 8, 0), from_playlist.clone()),
    ];
    for of_month in 3..=6 {
        plays.push(here(5, local(3, of_month, 18, 30), from_playlist.clone()));
    }
    for track in 0..12 {
        plays.push(here(
            track,
            local(7, 17, 9, 10) + track as i64 * 4 * MINUTE,
            json!({ "source": "album", "source_id": s.album, "album_id": s.album }),
        ));
    }
    plays.push(here(5, local(7, 17, 21, 0), from_playlist.clone()));
    plays.push(here(
        5,
        local(7, 17, 21, 5),
        with(from_playlist, json!({ "party": "host" })),
    ));
    record(&s.app, plays).await;
    // What the app's device says of itself is written on each play.
    sqlx::query("UPDATE play SET platform = 'windows/laptop'")
        .execute(&s.state.db)
        .await
        .unwrap();

    let import = start(&s.app, "spotify").await;
    let lullaby = |at: i64| {
        with(
            elsewhere("Lullaby", "Low", at, Some(150_000)),
            json!({
                "album": "I Could Live in Hope",
                "utc_offset_min": 600,
                "platform": "Android OS",
            }),
        )
    };
    bring_in(
        &s.app,
        &import,
        vec![
            lullaby(local(9, 5, 10, 0)),
            lullaby(local(9, 5, 10, 5)),
            lullaby(local(9, 20, 10, 0)),
        ],
    )
    .await;
}

#[tokio::test]
async fn a_year_is_looked_back_at_in_every_part() {
    let s = setup().await;
    fill_2025(&s).await;
    let local =
        |month, of_month, hour, minute| utc(2025, month, of_month, hour, minute) - 600 * MINUTE;
    let low = |plays: i64| json!({ "plays": plays, "name": "Low", "artist_id": null, "musicbrainz_id": null });
    let hope = json!({
        "plays": 3,
        "title": "I Could Live in Hope",
        "artist": "Low",
        "album_id": null,
        "release_group": null,
    });

    // The year before has one play: nothing to look back at.
    let (status, years) = get(&s.app, "/api/v1/me/years").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(years, json!({ "items": [{ "year": 2025, "seen": false }] }));

    let (status, year) = get(&s.app, "/api/v1/me/years/2025").await;

    assert_eq!(status, StatusCode::OK, "{year}");
    assert_eq!(year["year"], 2025);
    assert_eq!(
        year["total"],
        json!({
            "listened_ms": 22 * 100_000 + 3 * 150_000,
            "estimated": false,
            "plays": 25,
            "songs": 13,
            "artists": 2,
            "days": 11,
            "days_in_year": 365,
        })
    );

    // A digit a day from 1 December: the fullest day 4, and a day of one
    // song 1.
    let calendar = year["calendar"].as_str().unwrap();
    assert_eq!(calendar.len(), 365);
    assert_eq!(calendar.chars().filter(|level| *level != '0').count(), 11);
    let july_17 = (day(2025, 7, 17) - day(2024, 12, 1)) as usize;
    assert_eq!(&calendar[july_17..=july_17], "4");
    // 20 December is the twentieth day, 10 January the forty-first.
    assert_eq!(&calendar[..19], "0".repeat(19));
    assert_eq!(&calendar[19..20], "1");
    assert_eq!(&calendar[20..40], "0".repeat(20));
    assert_eq!(&calendar[40..41], "1");

    assert_eq!(
        year["streak"],
        json!({ "days": 4, "from": "2025-03-03", "to": "2025-03-06" })
    );

    let top = &year["top_song"];
    assert_eq!(top["song"]["title"], "Karma Police");
    assert_eq!(top["song"]["plays"], 7);
    assert_eq!(top["song"]["track"]["id"], s.tracks[5]);
    assert_eq!(top["first_played"], local(3, 3, 18, 30));
    // December first: March is the fourth, July the eighth. The month it
    // was played most is still the calendar's number.
    assert_eq!(top["months"], json!([0, 0, 0, 4, 0, 0, 0, 3, 0, 0, 0, 0]));
    assert_eq!(top["peak_month"], 3);

    let songs: Vec<(&str, i64)> = year["songs"]
        .as_array()
        .unwrap()
        .iter()
        .map(|song| {
            (
                song["title"].as_str().unwrap(),
                song["plays"].as_i64().unwrap(),
            )
        })
        .collect();
    assert_eq!(
        songs,
        [
            ("Karma Police", 7),
            ("Airbag", 5),
            ("Lullaby", 3),
            (s.titles[11].as_str(), 1),
            (s.titles[10].as_str(), 1),
        ]
    );
    assert_eq!(
        year["artists"],
        json!([
            {
                "plays": 22,
                "name": "Radiohead",
                "artist_id": radiohead(&s.state).await,
                "musicbrainz_id": RADIOHEAD,
                "listened_ms": 2_200_000,
            },
            with(low(3), json!({ "listened_ms": 450_000 })),
        ])
    );
    assert_eq!(year["albums"], json!([ok_computer(&s, 22), hope]));
    assert_eq!(year["top_album_through"], 1);

    // The December before, then January to November.
    let months = year["months"].as_array().unwrap();
    assert_eq!(months.len(), 12);
    assert_eq!(
        months[0],
        json!({ "listened_ms": 100_000, "album": ok_computer(&s, 1) })
    );
    assert_eq!(
        months[1],
        json!({ "listened_ms": 300_000, "album": ok_computer(&s, 3) })
    );
    assert_eq!(months[2], json!({ "listened_ms": 0, "album": null }));
    assert_eq!(
        months[7],
        json!({ "listened_ms": 1_400_000, "album": ok_computer(&s, 14) })
    );
    assert_eq!(months[9], json!({ "listened_ms": 450_000, "album": hope }));
    assert_eq!(months[11], json!({ "listened_ms": 0, "album": null }));

    // By the listener's clock: eight in the morning, not ten at night.
    let mut clock = [0; 24];
    clock[8] = 4;
    clock[9] = 12;
    clock[10] = 3;
    clock[18] = 4;
    clock[21] = 2;
    assert_eq!(year["clock"], json!(clock));
    // Monday first. 17 July 2025 was a Thursday.
    assert_eq!(
        year["weekdays"],
        json!([
            200_000, 100_000, 100_000, 1_500_000, 500_000, 150_000, 100_000
        ])
    );

    assert_eq!(
        year["biggest_day"],
        json!({
            "day": "2025-07-17",
            "listened_ms": 1_400_000,
            "plays": 14,
            "first": { "title": "Airbag", "at": local(7, 17, 9, 10) },
            "last": { "title": "Karma Police", "at": local(7, 17, 21, 5) },
            "blocks": [
                { "from_min": 550, "to_min": 596, "album": ok_computer(&s, 12) },
                { "from_min": 1260, "to_min": 1267, "album": ok_computer(&s, 2) },
            ],
            "albums": [ok_computer(&s, 14)],
        })
    );

    // Airbag was played the year before, on the eve of its 1 December;
    // everything else is new.
    assert_eq!(
        year["new"],
        json!({
            "artists": 1,
            "songs": 12,
            "stuck": {
                "artist": low(3),
                "first_played": local(9, 5, 10, 0),
                "months": [0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0],
            },
            "also": [],
        })
    );
    assert_eq!(
        year["how"],
        json!({
            "sources": [
                { "source": "album", "share": 55 },
                { "source": "playlist", "share": 45 },
            ],
            "platforms": [
                { "platform": "computer", "share": 88 },
                { "platform": "phone", "share": 12 },
            ],
            "party_ms": 100_000,
        })
    );
    assert_eq!(
        year["playlist"],
        json!({
            "songs": 12,
            "duration_ms": s.lengths.iter().sum::<i64>(),
            "playlist_id": null,
        })
    );
}

#[tokio::test]
async fn a_years_playlist_is_made_once_and_its_summary_marked_seen() {
    let s = setup().await;
    fill_2025(&s).await;

    assert_eq!(
        put(&s.app, "/api/v1/me/years/2025/seen").await,
        StatusCode::NO_CONTENT
    );
    let (_, years) = get(&s.app, "/api/v1/me/years").await;
    assert_eq!(years, json!({ "items": [{ "year": 2025, "seen": true }] }));

    let (status, made) = post(&s.app, "/api/v1/me/years/2025/playlist", json!({})).await;
    assert_eq!(status, StatusCode::OK, "{made}");
    let playlist = &made["playlist"];
    assert_eq!(playlist["name"], "Your 2025");
    assert_eq!(playlist["track_count"], 12);
    assert_eq!(playlist["is_owner"], true);
    let id = playlist["id"].as_str().unwrap();

    // The catalog's songs of the year, in the order they came into it:
    // Airbag in December, Karma Police in March, the rest in July.
    let (_, detail) = get(&s.app, &format!("/api/v1/playlists/{id}")).await;
    let titles: Vec<&str> = detail["tracks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|track| track["title"].as_str().unwrap())
        .collect();
    let mut expected = vec![s.titles[0].as_str(), s.titles[5].as_str()];
    expected.extend(
        (1..12)
            .filter(|track| *track != 5)
            .map(|track| s.titles[track].as_str()),
    );
    assert_eq!(titles, expected);

    // Asked for again, it is the one already made.
    let (status, again) = post(&s.app, "/api/v1/me/years/2025/playlist", json!({})).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(again["playlist"]["id"], id);
    let (_, all) = get(&s.app, "/api/v1/playlists").await;
    assert_eq!(all["items"].as_array().unwrap().len(), 1);
    let (_, year) = get(&s.app, "/api/v1/me/years/2025").await;
    assert_eq!(year["playlist"]["playlist_id"], id);

    // Once it is deleted there is none, and another can be made.
    let request = Request::delete(format!("/api/v1/playlists/{id}"))
        .body(Body::empty())
        .unwrap();
    assert_eq!(send(&s.app, request).await.0, StatusCode::NO_CONTENT);
    let (_, year) = get(&s.app, "/api/v1/me/years/2025").await;
    assert_eq!(year["playlist"]["playlist_id"], Value::Null);
    let (_, anew) = post(&s.app, "/api/v1/me/years/2025/playlist", json!({})).await;
    assert_eq!(anew["playlist"]["name"], "Your 2025");
    assert_ne!(anew["playlist"]["id"], id);
    // Still seen, through all of it.
    let (_, years) = get(&s.app, "/api/v1/me/years").await;
    assert_eq!(years["items"][0]["seen"], true);
}

#[tokio::test]
async fn a_thin_year_tells_only_what_it_can() {
    let s = setup().await;
    // Twenty plays of one song on two days a week apart, from an export
    // that says neither how long, nor where, nor on what.
    let import = start(&s.app, "youtube_music").await;
    let first_day = utc(2025, 5, 2, 12, 0);
    let mut plays: Vec<Value> = [first_day, first_day + 7 * DAY]
        .into_iter()
        .flat_map(|noon| (0..10).map(move |nth| noon + nth * 3 * MINUTE))
        .map(|at| elsewhere("Weightless", "Marconi Union", at, None))
        .collect();
    let last = plays.pop().unwrap();
    bring_in(&s.app, &import, plays).await;

    // Nineteen plays are too few to look back at.
    let (_, years) = get(&s.app, "/api/v1/me/years").await;
    assert_eq!(years, json!({ "items": [] }));
    let (status, none) = get(&s.app, "/api/v1/me/years/2025").await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    assert_eq!(none["error"]["code"], "not_found");

    bring_in(&s.app, &import, vec![last]).await;

    let (_, years) = get(&s.app, "/api/v1/me/years").await;
    assert_eq!(years, json!({ "items": [{ "year": 2025, "seen": false }] }));
    let (status, year) = get(&s.app, "/api/v1/me/years/2025").await;
    assert_eq!(status, StatusCode::OK, "{year}");
    // Each taken to have lasted the three minutes until the next, and the
    // last of a day, four.
    let a_day = 9 * 180_000 + 240_000;
    assert_eq!(
        year["total"],
        json!({
            "listened_ms": 2 * a_day,
            "estimated": true,
            "plays": 20,
            "songs": 1,
            "artists": 1,
            "days": 2,
            "days_in_year": 365,
        })
    );
    let weightless = json!({
        "plays": 20,
        "title": "Weightless",
        "artist": "Marconi Union",
        "track": null,
        "recording": null,
    });
    assert_eq!(year["songs"], json!([weightless]));
    assert_eq!(year["top_song"]["song"], weightless);
    assert_eq!(year["top_song"]["peak_month"], 5);
    assert_eq!(year["albums"], json!([]));
    // May is the year's sixth month.
    assert_eq!(
        year["months"][5],
        json!({ "listened_ms": 2 * a_day, "album": null })
    );
    assert_eq!(
        year["biggest_day"],
        json!({
            // The earlier of two days alike.
            "day": "2025-05-02",
            "listened_ms": a_day,
            "plays": 10,
            "first": { "title": "Weightless", "at": first_day },
            "last": { "title": "Weightless", "at": first_day + 27 * MINUTE },
            "blocks": [{ "from_min": 720, "to_min": 751, "album": null }],
            "albums": [],
        })
    );
    // What the plays cannot tell is not told.
    assert_eq!(year["streak"], Value::Null);
    assert_eq!(year["top_album_through"], Value::Null);
    assert_eq!(year["new"], Value::Null);
    assert_eq!(year["how"], Value::Null);
    assert_eq!(
        year["playlist"],
        json!({ "songs": 0, "duration_ms": 0, "playlist_id": null })
    );
}

#[tokio::test]
async fn a_year_that_is_not_over_is_not_looked_back_at() {
    let s = setup().await;
    let midnight = today() * DAY;
    record(
        &s.app,
        (0..20)
            .map(|nth| play(&s.tracks[0], midnight + nth * MINUTE))
            .collect(),
    )
    .await;
    // The year that is running: from December on, the next one.
    let now = date(today());
    let this_year =
        now[..4].parse::<i64>().unwrap() + i64::from(now[5..7].parse::<i64>().unwrap() == 12);

    let (status, years) = get(&s.app, "/api/v1/me/years").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(years, json!({ "items": [] }));
    for year in [this_year, this_year + 1] {
        let (status, none) = get(&s.app, &format!("/api/v1/me/years/{year}")).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{none}");
        assert_eq!(none["error"]["code"], "not_found");
        assert_eq!(
            put(&s.app, &format!("/api/v1/me/years/{year}/seen")).await,
            StatusCode::NOT_FOUND
        );
        let (status, _) = post(
            &s.app,
            &format!("/api/v1/me/years/{year}/playlist"),
            json!({}),
        )
        .await;
        assert_eq!(status, StatusCode::NOT_FOUND);
    }
    let (_, all) = get(&s.app, "/api/v1/playlists").await;
    assert_eq!(all["items"], json!([]));
}

#[tokio::test]
async fn a_year_runs_from_december_to_november() {
    let s = setup().await;
    let noon = |year, month, of_month| utc(year, month, of_month, 12, 0);
    let on = |track: usize, noon: i64, plays: i64| -> Vec<Value> {
        (0..plays)
            .map(|nth| play(&s.tracks[track], noon + nth * 4 * MINUTE))
            .collect()
    };
    let mut plays = Vec::new();
    // The day before the year 2024 begins, and the day after it ends.
    plays.extend(on(2, noon(2023, 11, 30), 1));
    plays.extend(on(3, noon(2024, 12, 1), 1));
    // Its first day and its last, with a 29 February between them.
    plays.extend(on(0, noon(2023, 12, 1), 12));
    plays.extend(on(1, noon(2024, 11, 30), 8));
    record(&s.app, plays).await;

    // A play in December is of the next year and not its own: 2023 and
    // 2025 have one play each.
    let (_, years) = get(&s.app, "/api/v1/me/years").await;
    assert_eq!(years, json!({ "items": [{ "year": 2024, "seen": false }] }));
    for thin in [2023, 2025] {
        let (status, _) = get(&s.app, &format!("/api/v1/me/years/{thin}")).await;
        assert_eq!(status, StatusCode::NOT_FOUND);
    }

    let (status, year) = get(&s.app, "/api/v1/me/years/2024").await;
    assert_eq!(status, StatusCode::OK, "{year}");
    assert_eq!(year["total"]["plays"], 20);
    assert_eq!(year["total"]["days"], 2);
    // The year holds 29 February 2024.
    assert_eq!(year["total"]["days_in_year"], 366);

    // The calendar's first digit is 1 December's, its last 30 November's.
    let calendar = year["calendar"].as_str().unwrap();
    assert_eq!(calendar.len(), 366);
    assert_eq!(&calendar[..1], "4");
    assert_eq!(&calendar[1..365], "0".repeat(364));
    assert_eq!(&calendar[365..], "3");
    assert_eq!(
        year["biggest_day"]["day"],
        json!("2023-12-01"),
        "{}",
        year["biggest_day"]
    );

    // Twelve months, the December before first and November last.
    let heard: Vec<i64> = year["months"]
        .as_array()
        .unwrap()
        .iter()
        .map(|month| month["listened_ms"].as_i64().unwrap())
        .collect();
    assert_eq!(
        heard,
        [1_200_000, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 800_000]
    );
    let top = &year["top_song"];
    assert_eq!(top["song"]["title"], s.titles[0]);
    assert_eq!(top["months"], json!([12, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]));
    // December by the calendar's number, though the year's first.
    assert_eq!(top["peak_month"], 12);

    // What is new is new since the year's 1 December: both its songs,
    // and not their artist, played the day before.
    assert_eq!(year["new"]["songs"], 2);
    assert_eq!(year["new"]["artists"], 0);
    assert_eq!(year["new"]["stuck"], Value::Null);

    // The year after holds no 29 February.
    record(&s.app, on(3, noon(2025, 3, 1), 19)).await;
    let (_, next) = get(&s.app, "/api/v1/me/years/2025").await;
    assert_eq!(next["total"]["plays"], 20);
    assert_eq!(next["total"]["days_in_year"], 365);
    assert_eq!(next["calendar"].as_str().unwrap().len(), 365);
    // Its December play is its first day's.
    assert_ne!(&next["calendar"].as_str().unwrap()[..1], "0");
    assert_eq!(next["top_song"]["months"][0], 1);
    assert_eq!(next["top_song"]["months"][3], 19);
    assert_eq!(next["top_song"]["peak_month"], 3);
}

#[tokio::test]
async fn the_years_edge_is_where_the_listeners_own_day_turns() {
    let s = setup().await;
    // Twenty plays from a time on, a minute apart.
    let twenty = |track: usize, from: i64, more: Value| -> Vec<Value> {
        (0..20)
            .map(|nth| with(play(&s.tracks[track], from + nth * MINUTE), more.clone()))
            .collect()
    };
    let years = async |uri: &str| {
        let (status, years) = get(&s.app, uri).await;
        assert_eq!(status, StatusCode::OK, "{years}");
        years["items"]
            .as_array()
            .unwrap()
            .iter()
            .map(|year| year["year"].as_i64().unwrap())
            .collect::<Vec<_>>()
    };
    let status = async |uri: &str| get(&s.app, uri).await.0;

    // Half past eleven at night on 30 November by UTC, in 2024 and in
    // 2022, by plays that do not say what their clock was: the asker's
    // clock says.
    record(&s.app, twenty(0, utc(2024, 11, 30, 23, 30), json!({}))).await;
    record(&s.app, twenty(1, utc(2022, 11, 30, 23, 30), json!({}))).await;

    // By UTC it is still November: the last day of each year.
    assert_eq!(years("/api/v1/me/years").await, [2024, 2022]);
    let (_, year) = get(&s.app, "/api/v1/me/years/2024").await;
    assert_eq!(year["total"]["plays"], 20, "{year}");
    assert_eq!(&year["calendar"].as_str().unwrap()[365..], "4");
    assert_eq!(year["months"][11]["listened_ms"], 2_000_000);
    assert_eq!(year["top_song"]["peak_month"], 11);
    assert_eq!(
        status("/api/v1/me/years/2025").await,
        StatusCode::NOT_FOUND
    );

    // An hour east it is half past midnight on 1 December: the first day
    // of the next.
    assert_eq!(
        years("/api/v1/me/years?utc_offset_min=60").await,
        [2025, 2023]
    );
    assert_eq!(
        status("/api/v1/me/years/2022?utc_offset_min=60").await,
        StatusCode::NOT_FOUND
    );
    let (_, year) = get(&s.app, "/api/v1/me/years/2023?utc_offset_min=60").await;
    assert_eq!(year["total"]["plays"], 20, "{year}");
    assert_eq!(&year["calendar"].as_str().unwrap()[..1], "4");
    assert_eq!(year["months"][0]["listened_ms"], 2_000_000);
    assert_eq!(year["top_song"]["peak_month"], 12);
    assert_eq!(year["biggest_day"]["day"], "2022-12-01");

    // A play that says what its clock was is of its own day, whoever
    // asks: half past midnight on 1 December 2020 by UTC was 30 November
    // an hour west, the last day of 2020.
    record(
        &s.app,
        twenty(
            2,
            utc(2020, 12, 1, 0, 30),
            json!({ "utc_offset_min": -60 }),
        ),
    )
    .await;
    assert_eq!(years("/api/v1/me/years").await, [2024, 2022, 2020]);
    assert_eq!(
        years("/api/v1/me/years?utc_offset_min=600").await,
        [2025, 2023, 2020]
    );
    assert_eq!(
        status("/api/v1/me/years/2021?utc_offset_min=600").await,
        StatusCode::NOT_FOUND
    );
    let (_, year) = get(&s.app, "/api/v1/me/years/2020?utc_offset_min=600").await;
    assert_eq!(year["total"]["plays"], 20, "{year}");
    assert_eq!(year["biggest_day"]["day"], "2020-11-30");
    assert_eq!(year["months"][11]["listened_ms"], 2_000_000);
}

#[tokio::test]
async fn a_kept_year_is_made_again_only_when_an_import_touches_it() {
    let s = setup().await;
    let noon = utc(2025, 6, 1, 12, 0);
    record(
        &s.app,
        (0..20)
            .map(|nth| play(&s.tracks[0], noon + nth * 10 * MINUTE))
            .collect(),
    )
    .await;
    let plays = async || {
        let (status, year) = get(&s.app, "/api/v1/me/years/2025").await;
        assert_eq!(status, StatusCode::OK, "{year}");
        year["total"]["plays"].as_i64().unwrap()
    };
    assert_eq!(
        put(&s.app, "/api/v1/me/years/2025/seen").await,
        StatusCode::NO_CONTENT
    );

    // Long over: kept as first made.
    assert_eq!(plays().await, 20);
    let kept: bool = sqlx::query_scalar("SELECT summary IS NOT NULL FROM year_summary")
        .fetch_one(&s.state.db)
        .await
        .unwrap();
    assert!(kept);

    // A play that turns up late does not change what the year was.
    record(&s.app, vec![play(&s.tracks[1], noon + DAY)]).await;
    assert_eq!(plays().await, 20);

    // Nor does an import of another year's plays.
    let before = start(&s.app, "spotify").await;
    bring_in(
        &s.app,
        &before,
        vec![elsewhere(
            "Lullaby",
            "Low",
            utc(2024, 6, 1, 12, 0),
            Some(200_000),
        )],
    )
    .await;
    assert_eq!(plays().await, 20);

    // One with plays in the year has it made again, the late play and
    // all: with what counts of the import, and not what is too short.
    let within = start(&s.app, "apple_music").await;
    bring_in(
        &s.app,
        &within,
        vec![
            elsewhere("Lullaby", "Low", noon + 2 * DAY, Some(200_000)),
            elsewhere("Lullaby", "Low", noon + 3 * DAY, Some(5_000)),
        ],
    )
    .await;
    assert_eq!(plays().await, 22);
    let (_, year) = get(&s.app, "/api/v1/me/years/2025").await;
    assert_eq!(year["total"]["listened_ms"], 21 * 100_000 + 205_000);
    // What came before the year now says what was new in it: not Low.
    assert_eq!(year["new"]["artists"], 1);
    assert_eq!(year["new"]["stuck"]["artist"]["name"], "Radiohead");

    // And so does removing it.
    let request = Request::delete(format!("/api/v1/me/imports/{within}"))
        .body(Body::empty())
        .unwrap();
    assert_eq!(send(&s.app, request).await.0, StatusCode::NO_CONTENT);
    assert_eq!(plays().await, 21);

    // Seen stays seen however often it is made.
    let (_, years) = get(&s.app, "/api/v1/me/years").await;
    assert_eq!(years, json!({ "items": [{ "year": 2025, "seen": true }] }));
}

#[tokio::test]
async fn nobody_sees_anybody_elses_listening() {
    let s = setup().await;
    fill_2025(&s).await;
    let today = today();
    record(&s.app, vec![play(&s.tracks[0], today * DAY)]).await;
    put(&s.app, "/api/v1/me/years/2025/seen").await;
    sign_in_sam(&s.state).await;
    let nothing = json!({ "plays": 0, "first_played": null, "last_played": null });

    let (status, track) = get_as(
        &s.app,
        &format!("/api/v1/catalog/tracks/{}/heard", s.tracks[0]),
        "sam",
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(track, nothing);
    let (_, album) = get_as(
        &s.app,
        &format!("/api/v1/catalog/albums/{}/heard", s.album),
        "sam",
    )
    .await;
    assert_eq!(album, with(nothing.clone(), json!({ "tracks": [] })));
    let artist = radiohead(&s.state).await;
    let (_, artist) = get_as(
        &s.app,
        &format!("/api/v1/catalog/artists/{artist}/heard"),
        "sam",
    )
    .await;
    assert_eq!(artist, with(nothing, json!({ "top": [] })));

    let (_, listening) = get_as(&s.app, "/api/v1/me/listening?window=4w", "sam").await;
    assert_eq!(listening["listened_ms"], 0);
    assert_eq!(listening["songs"], 0);
    assert_eq!(listening["songs_top"], json!([]));
    assert_eq!(listening["bars"][27]["plays"], 0);
    let (_, of_day) = get_as(
        &s.app,
        &format!("/api/v1/me/listening/days/{}", date(today)),
        "sam",
    )
    .await;
    assert_eq!(of_day["plays"], 0);

    let (_, years) = get_as(&s.app, "/api/v1/me/years", "sam").await;
    assert_eq!(years, json!({ "items": [] }));
    let (status, _) = get_as(&s.app, "/api/v1/me/years/2025", "sam").await;
    assert_eq!(status, StatusCode::NOT_FOUND);

    // And the one whose listening it is still sees all of it.
    let (_, years) = get(&s.app, "/api/v1/me/years").await;
    assert_eq!(years, json!({ "items": [{ "year": 2025, "seen": true }] }));
}

#[tokio::test]
async fn the_server_says_it_tells_of_listening_and_of_years() {
    let s = setup().await;
    let (_, can) = get(&s.app, "/api/v1/capabilities").await;
    assert_eq!(can["listening"], true);
    assert_eq!(can["years"], true);
}
