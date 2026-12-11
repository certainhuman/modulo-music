//! Recording what people listen to.

mod common;

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use common::{ALBUM, UNKNOWN, get, mount_album, post, send};
use modulo_server::{AppState, api, auth};
use serde_json::{Value, json};
use uuid::Uuid;
use wiremock::MockServer;

struct Setup {
    app: Router,
    state: AppState,
    album: String,
    tracks: Vec<String>,
    _musicbrainz: MockServer,
}

/// A server with OK Computer in its catalog.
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
    let tracks = album["tracks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|track| track["id"].as_str().unwrap().to_owned())
        .collect();
    Setup {
        app,
        state,
        album: album["id"].as_str().unwrap().to_owned(),
        tracks,
        _musicbrainz: musicbrainz,
    }
}

fn play(track: &str, played_at: i64) -> Value {
    json!({ "track_id": track, "played_at": played_at, "listened_ms": 120_000 })
}

/// 2026-11-17, in Unix milliseconds.
const NOV_17: i64 = 1_794_873_600_000;

/// A year after [`NOV_17`]: further ahead than any clock is wrong by.
const NEXT_YEAR: i64 = NOV_17 + 365 * 24 * 60 * 60 * 1000;

/// What is kept of a play beyond its track and time: how much was heard,
/// the offset from UTC, how it ended, its source and which one, its album,
/// the party, and the device's name and kind.
type Details = (
    i64,
    Option<i64>,
    Option<String>,
    Option<String>,
    Option<String>,
    Option<Uuid>,
    Option<String>,
    Option<String>,
    Option<String>,
);

/// Every play recorded, oldest first.
async fn details(state: &AppState) -> Vec<Details> {
    sqlx::query_as(
        "SELECT listened_ms, utc_offset_min, ended, source, source_id, album_id, party,
                device_name, platform
         FROM play ORDER BY played_at",
    )
    .fetch_all(&state.db)
    .await
    .unwrap()
}

fn text(text: &str) -> Option<String> {
    Some(text.to_owned())
}

#[tokio::test]
async fn plays_are_recorded_and_listed_newest_first() {
    let setup = setup().await;
    let (airbag, paranoid) = (&setup.tracks[0], &setup.tracks[1]);

    let (status, body) = post(
        &setup.app,
        "/api/v1/plays",
        json!({ "plays": [play(airbag, NOV_17), play(paranoid, NOV_17 + 300_000)] }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["recorded"], 2);

    let (status, recent) = get(&setup.app, "/api/v1/plays/recent").await;
    assert_eq!(status, StatusCode::OK, "{recent}");
    let items = recent["items"].as_array().unwrap();
    assert_eq!(items.len(), 2);
    assert_eq!(items[0]["title"], "Paranoid Android");
    assert_eq!(items[0]["played_at"], NOV_17 + 300_000);
    assert_eq!(items[0]["album"]["title"], "OK Computer");
    assert_eq!(items[1]["title"], "Airbag");
}

#[tokio::test]
async fn the_same_play_sent_twice_counts_once() {
    let setup = setup().await;
    let body = json!({ "plays": [play(&setup.tracks[0], NOV_17)] });

    post(&setup.app, "/api/v1/plays", body.clone()).await;
    let (status, again) = post(&setup.app, "/api/v1/plays", body).await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(again, json!({ "recorded": 0, "updated": 0, "skips": 0 }));
    let (_, recent) = get(&setup.app, "/api/v1/plays/recent").await;
    assert_eq!(recent["items"].as_array().unwrap().len(), 1);
}

#[tokio::test]
async fn plays_of_tracks_that_are_gone_are_left_out() {
    let setup = setup().await;

    let (status, body) = post(
        &setup.app,
        "/api/v1/plays",
        json!({ "plays": [play(UNKNOWN, NOV_17), play(&setup.tracks[0], NOV_17)] }),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["recorded"], 1);
}

#[tokio::test]
async fn a_play_that_cannot_be_is_left_out_and_the_rest_are_recorded() {
    let setup = setup().await;
    let tracks = &setup.tracks;
    let backwards = json!({ "track_id": tracks[2], "played_at": NOV_17, "listened_ms": -1 });
    let before_time = json!({ "track_id": tracks[3], "played_at": -1, "listened_ms": 1 });

    // As from a phone whose clock was wrong for one song of many.
    let plays = json!([
        play(&tracks[0], NOV_17),
        play(&tracks[1], NEXT_YEAR),
        backwards,
        before_time,
        play(&tracks[4], NOV_17 + 1),
    ]);
    let (status, body) = post(&setup.app, "/api/v1/plays", json!({ "plays": plays })).await;

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["recorded"], 2);
    let (_, recent) = get(&setup.app, "/api/v1/plays/recent").await;
    let titles: Vec<&str> = recent["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|item| item["title"].as_str().unwrap())
        .collect();
    assert_eq!(titles, ["Let Down", "Airbag"]);
}

#[tokio::test]
async fn more_than_five_hundred_at_once_are_refused() {
    let setup = setup().await;
    let track = &setup.tracks[0];

    let plays: Vec<Value> = (0..501).map(|n| play(track, NOV_17 + n)).collect();
    let (status, _) = post(&setup.app, "/api/v1/plays", json!({ "plays": plays })).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    let skips: Vec<Value> = (0..501).map(|n| skip(track, NOV_17 + n)).collect();
    let (status, _) = post(&setup.app, "/api/v1/plays", json!({ "skips": skips })).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);

    let (_, recent) = get(&setup.app, "/api/v1/plays/recent").await;
    assert_eq!(recent["items"], json!([]));
    assert_eq!(skips_of(&setup.state).await, []);
}

#[tokio::test]
async fn what_the_app_says_of_a_play_is_kept_with_the_device_that_sent_it() {
    let setup = setup().await;
    // The device has said what kind it is, as one does when it connects.
    sqlx::query(
        "INSERT INTO playback_state (session_id, platform, state, updated_at)
         SELECT id, 'windows/laptop', '{}', 1 FROM session",
    )
    .execute(&setup.state.db)
    .await
    .unwrap();

    let told = json!({
        "track_id": setup.tracks[1],
        "played_at": NOV_17,
        "listened_ms": 384_000,
        "utc_offset_min": -480,
        "ended": "finished",
        "source": "playlist",
        "source_id": "0198a6c2-1f6e-7a50-9c0e-5d2b8f3a4e11",
        "album_id": setup.album,
        "party": "host",
    });
    let (status, body) = post(&setup.app, "/api/v1/plays", json!({ "plays": [told] })).await;

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body, json!({ "recorded": 1, "updated": 0, "skips": 0 }));
    assert_eq!(
        details(&setup.state).await,
        [(
            384_000,
            Some(-480),
            text("finished"),
            text("playlist"),
            text("0198a6c2-1f6e-7a50-9c0e-5d2b8f3a4e11"),
            Some(Uuid::parse_str(&setup.album).unwrap()),
            text("host"),
            text("test harness"),
            text("windows/laptop"),
        )]
    );
}

#[tokio::test]
async fn a_play_sent_again_says_more_of_it_and_never_less() {
    let setup = setup().await;
    let track = &setup.tracks[0];
    // When it counted, half way through.
    let counted = json!({
        "track_id": track,
        "played_at": NOV_17,
        "listened_ms": 142_000,
        "utc_offset_min": 60,
        "source": "album",
    });
    post(&setup.app, "/api/v1/plays", json!({ "plays": [counted] })).await;

    // When it was over.
    let over = json!({
        "track_id": track,
        "played_at": NOV_17,
        "listened_ms": 284_000,
        "utc_offset_min": 120,
        "ended": "finished",
        "source": "radio",
        "album_id": setup.album,
    });
    let (status, body) = post(&setup.app, "/api/v1/plays", json!({ "plays": [over] })).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body, json!({ "recorded": 0, "updated": 1, "skips": 0 }));

    // The first report arriving again, late, takes nothing back.
    let late = json!({ "track_id": track, "played_at": NOV_17, "listened_ms": 142_000 });
    let (_, body) = post(&setup.app, "/api/v1/plays", json!({ "plays": [late] })).await;
    assert_eq!(body, json!({ "recorded": 0, "updated": 0, "skips": 0 }));

    // What the first said stands; the second added the rest.
    assert_eq!(
        details(&setup.state).await,
        [(
            284_000,
            Some(60),
            text("finished"),
            text("album"),
            None,
            Some(Uuid::parse_str(&setup.album).unwrap()),
            None,
            text("test harness"),
            None,
        )]
    );
    let (_, recent) = get(&setup.app, "/api/v1/plays/recent").await;
    assert_eq!(recent["items"].as_array().unwrap().len(), 1);
}

#[tokio::test]
async fn what_this_server_does_not_know_is_dropped_from_the_play_not_the_play() {
    let setup = setup().await;
    // As a newer app might send, or a broken one.
    let strange = json!({
        "track_id": setup.tracks[0],
        "played_at": NOV_17,
        "listened_ms": 120_000,
        "utc_offset_min": 100_000,
        "ended": "paused",
        "source": "somewhere new with a long name",
        "source_id": "  ",
        "album_id": UNKNOWN,
        "party": "dj",
        "mood": "calm",
    });
    let no_album = json!({
        "track_id": setup.tracks[1],
        "played_at": NOV_17 + 1,
        "listened_ms": 120_000,
        "album_id": "not an ID",
    });

    let (status, body) = post(
        &setup.app,
        "/api/v1/plays",
        json!({ "plays": [strange, no_album], "moods": [] }),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["recorded"], 2);
    let harness = text("test harness");
    assert_eq!(
        details(&setup.state).await,
        [
            (
                120_000,
                None,
                None,
                text("somewhere new with a"),
                None,
                None,
                None,
                harness.clone(),
                None
            ),
            (120_000, None, None, None, None, None, None, harness, None),
        ]
    );
}

fn skip(track: &str, started_at: i64) -> Value {
    json!({ "track_id": track, "started_at": started_at, "listened_ms": 9_000 })
}

/// Every skip recorded, oldest first: how much was heard, the offset from
/// UTC, its source and which one.
async fn skips_of(state: &AppState) -> Vec<(i64, Option<i64>, Option<String>, Option<String>)> {
    sqlx::query_as(
        "SELECT listened_ms, utc_offset_min, source, source_id FROM skip ORDER BY started_at",
    )
    .fetch_all(&state.db)
    .await
    .unwrap()
}

#[tokio::test]
async fn skips_are_kept_once_apart_from_plays_and_go_with_the_song() {
    let setup = setup().await;
    let track = &setup.tracks[0];
    let told = json!({
        "track_id": track,
        "started_at": NOV_17,
        "listened_ms": 9_000,
        "utc_offset_min": -300,
        "source": "radio",
    });
    // A song that is gone, one from next year and one heard for less than
    // nothing are left out, each on its own.
    let backwards = json!({ "track_id": track, "started_at": NOV_17 + 2, "listened_ms": -1 });
    let skips = json!([
        told,
        skip(UNKNOWN, NOV_17),
        skip(track, NEXT_YEAR),
        backwards,
        skip(&setup.tracks[1], NOV_17 + 1),
    ]);

    // With no plays at all.
    let body = json!({ "skips": skips });
    let (status, first) = post(&setup.app, "/api/v1/plays", body.clone()).await;
    assert_eq!(status, StatusCode::OK, "{first}");
    assert_eq!(first, json!({ "recorded": 0, "updated": 0, "skips": 2 }));
    let (_, again) = post(&setup.app, "/api/v1/plays", body).await;
    assert_eq!(again, json!({ "recorded": 0, "updated": 0, "skips": 0 }));

    assert_eq!(
        skips_of(&setup.state).await,
        [
            (9_000, Some(-300), text("radio"), None),
            (9_000, None, None, None)
        ]
    );
    // Not plays, to anything that counts them.
    let (_, recent) = get(&setup.app, "/api/v1/plays/recent").await;
    assert_eq!(recent["items"], json!([]));

    // The song goes, as when nothing holds it: off its album, then itself.
    for gone in [
        "DELETE FROM album_track WHERE track_id = ?",
        "DELETE FROM track WHERE id = ?",
    ] {
        sqlx::query(gone)
            .bind(Uuid::parse_str(track).unwrap())
            .execute(&setup.state.db)
            .await
            .unwrap();
    }
    assert_eq!(skips_of(&setup.state).await, [(9_000, None, None, None)]);
}

#[tokio::test]
async fn nobody_sees_anybody_elses_plays() {
    let setup = setup().await;
    post(
        &setup.app,
        "/api/v1/plays",
        json!({ "plays": [play(&setup.tracks[0], NOV_17)] }),
    )
    .await;
    let other = auth::store::create_user(&setup.state.db, "sam", "!", false)
        .await
        .unwrap();
    auth::store::create_session(&setup.state.db, other.id, &auth::hash_token("sam"), "x")
        .await
        .unwrap();

    let request = Request::get("/api/v1/plays/recent")
        .header(header::AUTHORIZATION, "Bearer sam")
        .body(Body::empty())
        .unwrap();
    let (status, recent) = send(&setup.app, request).await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(recent["items"], json!([]));
}
