//! Which edition of an album is brought in, when MusicBrainz files other
//! takes of it, such as its instrumentals, or reissues under the artist's
//! later name, with it.

use crate::support::{fixture, get, post, recorded};
use axum::http::StatusCode;
use modulo_server::api;
use serde_json::{Value, json};
use wiremock::matchers::{method, path, query_param};
use wiremock::{Mock, MockServer, ResponseTemplate};

/// Aesop Rock's "Black Hole Superette" (release group), whose editions
/// include "Black Hole Superette Instrumentals", out a day before the
/// album with as many tracks.
const BLACK_HOLE_SUPERETTE: &str = "c34d3356-a0f8-4d42-8b37-053629a18cae";
/// Its CD, the album itself, listed before its digital edition of the
/// same day.
const THE_ALBUM: &str = "2d1c5498-7cc2-4e87-aafe-5760868c4a10";
/// "Secret Knock", the album's first song, not its instrumental.
const SECRET_KNOCK: &str = "2a7d1106-a3d5-4bf5-a795-faf4d3936a28";

/// Serves the album's editions, as recorded from MusicBrainz, and the track
/// list of [`THE_ALBUM`] only, so that picking any other edition fails.
async fn musicbrainz() -> MockServer {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/ws/2/release"))
        .and(query_param("release-group", BLACK_HOLE_SUPERETTE))
        .and(query_param("inc", "media artist-credits release-groups"))
        .respond_with(recorded("releases_of_black_hole_superette.json"))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path(format!("/ws/2/release/{THE_ALBUM}")))
        .respond_with(recorded("release_black_hole_superette.json"))
        .mount(&server)
        .await;
    server
}

#[tokio::test]
async fn an_album_looked_at_is_the_album_not_its_earlier_instrumentals() {
    let server = musicbrainz().await;
    let app = api::router(crate::support::state(&server).await);

    let (status, album) = get(
        &app,
        &format!("/api/v1/metadata/albums/{BLACK_HOLE_SUPERETTE}"),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{album}");
    assert_eq!(album["title"], "Black Hole Superette");
    let tracks = album["tracks"].as_array().unwrap();
    assert_eq!(tracks.len(), 18);
    assert_eq!(tracks[0]["musicbrainz_id"], SECRET_KNOCK);
    for track in tracks {
        let title = track["title"].as_str().unwrap();
        assert!(!title.to_lowercase().contains("instrumental"), "{title}");
    }
}

#[tokio::test]
async fn an_album_added_brings_in_its_songs_not_their_instrumentals() {
    let server = musicbrainz().await;
    let app = api::router(crate::support::state(&server).await);

    let (status, album) = post(
        &app,
        "/api/v1/catalog/albums",
        json!({ "musicbrainz_id": BLACK_HOLE_SUPERETTE }),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{album}");
    let tracks = album["tracks"].as_array().unwrap();
    assert_eq!(tracks.len(), 18);
    assert_eq!(tracks[0]["title"], "Secret Knock");
    assert_eq!(tracks[0]["musicbrainz_id"], SECRET_KNOCK);
}

/// Tule's single "Lost" (release group), credited to Tule. Tule is an
/// earlier name of Lost Sky, one artist in MusicBrainz.
const LOST: &str = "99c2815c-fa71-4511-b01e-4987058f670c";
/// Its original edition, credited to Tule, listed second.
const LOST_ORIGINAL: &str = "9357694d-3c24-4a87-a883-1059c3351354";
/// Its reissue credited to Lost Sky, of the same day and listed first.
const LOST_REISSUE: &str = "46e6374f-97c3-4860-924d-2c50f07f7df5";
/// The song on the original, credited to Tule.
const LOST_BY_TULE: &str = "d042981b-0a0e-4f11-a3bf-ae3c8f6f743d";
/// The song on the reissue, another recording, credited to Lost Sky.
const LOST_BY_LOST_SKY: &str = "5b5beda4-ed08-46ef-9e4f-1a47c4d1bce5";

/// Serves the single's editions, as recorded from MusicBrainz, less any
/// `left_out`, and the track lists of `editions`.
async fn mount_lost(server: &MockServer, left_out: &[&str], editions: &[(&str, &str)]) {
    let mut listed: Value = serde_json::from_str(&fixture("releases_of_lost.json")).unwrap();
    listed["releases"]
        .as_array_mut()
        .unwrap()
        .retain(|edition| !left_out.contains(&edition["id"].as_str().unwrap()));
    Mock::given(method("GET"))
        .and(path("/ws/2/release"))
        .and(query_param("release-group", LOST))
        .and(query_param("inc", "media artist-credits release-groups"))
        .respond_with(ResponseTemplate::new(200).set_body_json(listed))
        .mount(server)
        .await;
    for (edition, recorded_as) in editions {
        Mock::given(method("GET"))
            .and(path(format!("/ws/2/release/{edition}")))
            .respond_with(recorded(recorded_as))
            .mount(server)
            .await;
    }
}

#[tokio::test]
async fn a_single_reissued_under_a_later_name_comes_in_as_first_credited() {
    let server = MockServer::start().await;
    mount_lost(&server, &[], &[(LOST_ORIGINAL, "release_lost.json")]).await;
    let app = api::router(crate::support::state(&server).await);

    let (status, album) = post(
        &app,
        "/api/v1/catalog/albums",
        json!({ "musicbrainz_id": LOST }),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{album}");
    assert_eq!(album["musicbrainz_release_id"], LOST_ORIGINAL);
    assert_eq!(album["artists"][0]["name"], "Tule");
    let tracks = album["tracks"].as_array().unwrap();
    assert_eq!(tracks.len(), 1);
    assert_eq!(tracks[0]["musicbrainz_id"], LOST_BY_TULE);
    assert_eq!(tracks[0]["artists"][0]["name"], "Tule");
}

/// An album brought in as its reissue before is put right by refreshing it.
#[tokio::test]
async fn refreshing_a_single_brought_in_as_its_reissue_brings_in_the_original() {
    let server = MockServer::start().await;
    mount_lost(
        &server,
        &[LOST_ORIGINAL],
        &[(LOST_REISSUE, "release_lost_reissue.json")],
    )
    .await;
    let app = api::router(crate::support::state(&server).await);
    let (status, album) = post(
        &app,
        "/api/v1/catalog/albums",
        json!({ "musicbrainz_id": LOST }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{album}");
    assert_eq!(album["tracks"][0]["musicbrainz_id"], LOST_BY_LOST_SKY);
    assert_eq!(album["tracks"][0]["artists"][0]["name"], "Lost Sky");
    let id = album["id"].as_str().unwrap();

    server.reset().await;
    mount_lost(
        &server,
        &[],
        &[
            (LOST_ORIGINAL, "release_lost.json"),
            (LOST_REISSUE, "release_lost_reissue.json"),
        ],
    )
    .await;
    let (status, refreshed) = post(
        &app,
        &format!("/api/v1/catalog/albums/{id}/refresh"),
        json!({}),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{refreshed}");
    assert_eq!(refreshed["refreshed"], json!(["musicbrainz"]));
    let album = &refreshed["album"];
    assert_eq!(album["id"], id);
    assert_eq!(album["musicbrainz_release_id"], LOST_ORIGINAL);
    let tracks = album["tracks"].as_array().unwrap();
    assert_eq!(tracks.len(), 1);
    assert_eq!(tracks[0]["musicbrainz_id"], LOST_BY_TULE);
    assert_eq!(tracks[0]["artists"][0]["name"], "Tule");
}
