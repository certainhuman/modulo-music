//! Songs added on their own, as from a search or the radio before their
//! album is: they keep the album MusicBrainz says they come from, to show
//! its cover and name.

use crate::support::{get, send};
use axum::body::Body;
use axum::http::{Request, StatusCode};
use modulo_server::catalog::import;
use modulo_server::musicbrainz::model::{Recording, RecordingRelease, RecordingReleaseGroup};
use modulo_server::{AppState, api};
use serde_json::{Value, json};
use uuid::Uuid;
use wiremock::matchers::{method, path, query_param};
use wiremock::{Mock, MockServer, ResponseTemplate};

fn release(
    group: u128,
    title: &str,
    kind: &str,
    secondary: &[&str],
    date: &str,
) -> RecordingRelease {
    RecordingRelease {
        title: title.to_owned(),
        status: Some("Official".to_owned()),
        date: Some(date.to_owned()),
        release_group: Some(RecordingReleaseGroup {
            id: Uuid::from_u128(group),
            title: Some(title.to_owned()),
            primary_type: Some(kind.to_owned()),
            secondary_types: Some(secondary.iter().map(|s| (*s).to_owned()).collect()),
        }),
    }
}

fn song(id: Uuid, releases: Vec<RecordingRelease>) -> Recording {
    Recording {
        id,
        title: "Grow Back".to_owned(),
        length: Some(201_000),
        artist_credit: Vec::new(),
        first_release_date: None,
        releases,
        score: None,
    }
}

/// The favorites of the administrator, after making `track` one.
async fn as_a_favorite(state: &AppState, track: Uuid) -> Value {
    let app = api::router(state.clone());
    let (status, body) = send(
        &app,
        Request::put(format!("/api/v1/favorites/{track}"))
            .body(Body::empty())
            .unwrap(),
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
    let (status, favorites) = get(&app, "/api/v1/favorites").await;
    assert_eq!(status, StatusCode::OK, "{favorites}");
    favorites["items"][0].clone()
}

#[tokio::test]
async fn a_song_added_on_its_own_shows_the_album_it_comes_from() {
    let server = MockServer::start().await;
    let state = crate::support::state(&server).await;
    // On a single, a compilation, and its studio album: the album wins.
    let recording = song(
        Uuid::from_u128(1),
        vec![
            release(10, "Grow Back", "Single", &[], "2023-02-01"),
            release(11, "Summer Hits", "Album", &["Compilation"], "2023-06-01"),
            release(12, "Under the Shade", "Album", &[], "2023-05-12"),
        ],
    );

    let track = import::import_recording(&state.db, &recording)
        .await
        .unwrap();

    let listed = as_a_favorite(&state, track).await;
    assert_eq!(listed["title"], "Grow Back");
    assert_eq!(listed["album"], Value::Null);
    assert_eq!(
        listed["release_group"],
        json!({
            "musicbrainz_id": Uuid::from_u128(12).to_string(),
            "title": "Under the Shade",
        })
    );
}

#[tokio::test]
async fn songs_added_before_learn_their_album_from_musicbrainz() {
    let server = MockServer::start().await;
    let state = crate::support::state(&server).await;
    let id = Uuid::from_u128(2);
    // Added on its own when nothing was kept of its releases.
    let track = import::import_recording(&state.db, &song(id, Vec::new()))
        .await
        .unwrap();
    Mock::given(method("GET"))
        .and(path(format!("/ws/2/recording/{id}")))
        .and(query_param("inc", "artist-credits releases release-groups"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "id": id,
            "title": "Grow Back",
            "releases": [{
                "title": "Under the Shade",
                "status": "Official",
                "date": "2023-05-12",
                "release-group": {
                    "id": Uuid::from_u128(12),
                    "title": "Under the Shade",
                    "primary-type": "Album",
                    "secondary-types": []
                }
            }]
        })))
        .expect(1)
        .mount(&server)
        .await;

    let found = import::fill_in_lone_albums(&state.db, &state.musicbrainz)
        .await
        .unwrap();
    // Nothing is left to ask about.
    let again = import::fill_in_lone_albums(&state.db, &state.musicbrainz)
        .await
        .unwrap();

    assert_eq!((found, again), (1, 0));
    let listed = as_a_favorite(&state, track).await;
    assert_eq!(listed["release_group"]["title"], "Under the Shade");
}

#[tokio::test]
async fn a_song_on_an_album_of_the_catalog_shows_that_album_only() {
    let server = MockServer::start().await;
    crate::support::mount_album(&server).await;
    let state = crate::support::state(&server).await;
    let app = api::router(state.clone());
    let (status, album) = crate::support::post(
        &app,
        "/api/v1/catalog/albums",
        json!({ "musicbrainz_id": crate::support::ALBUM }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{album}");
    let track: Uuid = album["tracks"][0]["id"].as_str().unwrap().parse().unwrap();

    let listed = as_a_favorite(&state, track).await;

    assert_eq!(listed["album"]["title"], "OK Computer");
    assert!(listed.get("release_group").is_none(), "{listed}");
}
