//! Which edition of an album is brought in, when MusicBrainz files other
//! takes of it, such as its instrumentals, with it.

use crate::support::{get, post, recorded};
use axum::http::StatusCode;
use modulo_server::api;
use serde_json::json;
use wiremock::matchers::{method, path, query_param};
use wiremock::{Mock, MockServer};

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
        .and(query_param("inc", "media"))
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
