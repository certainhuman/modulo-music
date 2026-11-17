//! Recording what people listen to.

mod common;

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use common::{ALBUM, UNKNOWN, get, mount_album, post, send};
use modulo_server::{AppState, api, auth};
use serde_json::{Value, json};
use wiremock::MockServer;

struct Setup {
    app: Router,
    state: AppState,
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
        tracks,
        _musicbrainz: musicbrainz,
    }
}

fn play(track: &str, played_at: i64) -> Value {
    json!({ "track_id": track, "played_at": played_at, "listened_ms": 120_000 })
}

/// 2026-11-17, in Unix milliseconds.
const NOV_17: i64 = 1_794_873_600_000;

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
    assert_eq!(again["recorded"], 0);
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
async fn impossible_plays_are_refused() {
    let setup = setup().await;
    let track = &setup.tracks[0];
    let next_year = NOV_17 + 365 * 24 * 60 * 60 * 1000;
    let backwards = json!({ "track_id": track, "played_at": NOV_17, "listened_ms": -1 });

    for plays in [json!([play(track, next_year)]), json!([backwards])] {
        let (status, body) = post(&setup.app, "/api/v1/plays", json!({ "plays": plays })).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    }
    let too_many: Vec<Value> = (0..501).map(|n| play(track, NOV_17 + n)).collect();
    let (status, _) = post(&setup.app, "/api/v1/plays", json!({ "plays": too_many })).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    let (_, recent) = get(&setup.app, "/api/v1/plays/recent").await;
    assert_eq!(recent["items"], json!([]));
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
