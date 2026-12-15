//! The HTTP API end to end: router, handlers, importer and database, with
//! only MusicBrainz itself replaced by recorded responses.

use crate::support::{
    ALBUM, ALBUM_EDITION, RECORDING, UNKNOWN, get, mount_album, mount_recording, not_found, post,
    recorded,
};
use axum::Router;
use axum::http::StatusCode;
use modulo_server::api;
use serde_json::{Value, json};
use wiremock::matchers::{path, query_param};
use wiremock::{Mock, MockServer, ResponseTemplate};

async fn app(server: &MockServer) -> Router {
    api::router(crate::support::state(server).await)
}

async fn import_album(app: &Router) -> Value {
    let (status, album) = post(
        app,
        "/api/v1/catalog/albums",
        json!({ "musicbrainz_id": ALBUM }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{album}");
    album
}

#[tokio::test]
async fn health_reports_ok_and_versions() {
    let server = MockServer::start().await;
    let app = app(&server).await;

    let (status, body) = get(&app, "/health").await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["status"], "ok");
    assert_eq!(body["core_version"], modulo_core::version());
}

/// MusicBrainz answering an album search with the recorded results: a
/// one-release single by Lemaitre first, then Radiohead's album with its 39
/// editions, both called "OK Computer" and both scored 100.
async fn mount_album_search(server: &MockServer) {
    Mock::given(path("/ws/2/release-group"))
        .and(query_param(
            "query",
            "(releasegroup:ok OR artist:ok) AND (releasegroup:computer OR artist:computer) AND status:official",
        ))
        // Always as many as MusicBrainz gives, to have enough to rank.
        .and(query_param("limit", "100"))
        .respond_with(recorded("search_albums.json"))
        .mount(server)
        .await;
}

#[tokio::test]
async fn album_search_returns_importable_results_with_the_best_known_first() {
    let server = MockServer::start().await;
    mount_album_search(&server).await;
    let app = app(&server).await;

    let (status, body) = get(&app, "/api/v1/metadata/albums?q=OK%20Computer").await;

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(
        body["items"][0],
        json!({
            "musicbrainz_id": ALBUM,
            "title": "OK Computer",
            "artist": "Radiohead",
            "artists": [{
                "musicbrainz_id": "a74b1b7f-71a5-4011-9441-d0b5e4122711",
                "name": "Radiohead",
                "join_phrase": "",
            }],
            "kind": "Album",
            "first_release_date": "1997-05-21",
            "catalog_id": null,
        })
    );
    assert_eq!(body["items"][1]["artist"], "Lemaitre & RebMoe");
    // The recording says thousands matched, and only a page was looked at.
    assert_eq!(body["partial"], true);
}

#[tokio::test]
async fn a_search_limit_is_applied_after_ranking() {
    let server = MockServer::start().await;
    mount_album_search(&server).await;
    let app = app(&server).await;

    let (status, body) = get(&app, "/api/v1/metadata/albums?q=OK%20Computer&limit=1").await;

    assert_eq!(status, StatusCode::OK, "{body}");
    let items = body["items"].as_array().unwrap();
    assert_eq!(items.len(), 1);
    assert_eq!(items[0]["artist"], "Radiohead");
}

#[tokio::test]
async fn album_search_says_which_results_are_already_in_the_catalog() {
    let server = MockServer::start().await;
    mount_album_search(&server).await;
    mount_album(&server).await;
    let app = app(&server).await;
    let imported = import_album(&app).await;

    let (status, body) = get(&app, "/api/v1/metadata/albums?q=OK%20Computer").await;

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["items"][0]["catalog_id"], imported["id"]);
    assert_eq!(body["items"][1]["catalog_id"], Value::Null);
}

#[tokio::test]
async fn an_album_from_musicbrainz_is_refreshed_from_it() {
    let server = MockServer::start().await;
    mount_album(&server).await;
    let app = app(&server).await;
    let imported = import_album(&app).await;
    let id = imported["id"].as_str().unwrap();

    let (status, refreshed) = post(
        &app,
        &format!("/api/v1/catalog/albums/{id}/refresh"),
        json!({}),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{refreshed}");
    assert_eq!(refreshed["refreshed"], json!(["musicbrainz"]));
    assert_eq!(refreshed["added"], 0);
    assert_eq!(refreshed["album"]["id"], imported["id"]);
    assert_eq!(refreshed["album"]["tracks"], imported["tracks"]);
}

#[tokio::test]
async fn an_album_from_nowhere_or_nothing_cannot_be_refreshed() {
    let server = MockServer::start().await;
    let app = app(&server).await;

    let missing = "01a1e33e-1a88-7148-9dac-000000000000";
    let (status, body) = post(
        &app,
        &format!("/api/v1/catalog/albums/{missing}/refresh"),
        json!({}),
    )
    .await;
    assert_eq!(status, StatusCode::NOT_FOUND, "{body}");
}

#[tokio::test]
async fn track_search_names_an_album_the_track_is_on() {
    let server = MockServer::start().await;
    Mock::given(path("/ws/2/recording"))
        .respond_with(recorded("search_tracks.json"))
        .mount(&server)
        .await;
    let app = app(&server).await;

    let (status, body) = get(&app, "/api/v1/metadata/tracks?q=paranoid%20android&limit=2").await;

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(
        body["items"][0],
        json!({
            "musicbrainz_id": RECORDING,
            "title": "Paranoid Android",
            "artist": "Valcke, Van Laethem & Wampers",
            // Each artist, to open their page by.
            "artists": [
                {
                    "musicbrainz_id": "059ec46a-4cf4-4bd8-83dd-d694aea33a2d",
                    "name": "Valcke",
                    "join_phrase": ", ",
                },
                {
                    "musicbrainz_id": "ee164ea8-72ca-4bfd-a13d-8e22322bac18",
                    "name": "Van Laethem",
                    "join_phrase": " & ",
                },
                {
                    "musicbrainz_id": "bbc37401-b12c-4cd2-8c63-4f717870f74f",
                    "name": "Wampers",
                    "join_phrase": "",
                },
            ],
            "duration_ms": null,
            "first_release_date": "2001",
            "album": {
                "musicbrainz_id": "c04a6717-c069-3a51-bb98-2c11c166b17f",
                "title": "Psychoasis",
                "catalog_id": null,
            },
            // Not played or added here yet.
            "track_id": null,
        })
    );
    assert_eq!(body["items"][1]["duration_ms"], 364_720);
}

#[tokio::test]
async fn track_search_puts_the_well_known_recording_first_on_its_studio_album() {
    // Recorded from MusicBrainz and trimmed: two covers with one release
    // each, then Radiohead's recording, whose releases here are compilations,
    // singles, an EP, a soundtrack, a live album and, last, OK Computer.
    let server = MockServer::start().await;
    Mock::given(path("/ws/2/recording"))
        .and(query_param(
            "query",
            "(recording:karma OR artist:karma) AND (recording:police OR artist:police) AND status:official",
        ))
        .and(query_param("limit", "100"))
        .respond_with(recorded("search_tracks_karma_police.json"))
        .mount(&server)
        .await;
    mount_album(&server).await;
    let app = app(&server).await;

    let (status, body) = get(&app, "/api/v1/metadata/tracks?q=karma%20police").await;

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["items"][0]["artist"], "Radiohead");
    assert_eq!(
        body["items"][0]["album"],
        json!({ "musicbrainz_id": ALBUM, "title": "OK Computer", "catalog_id": null })
    );
    assert_eq!(body["items"][1]["artist"], "Rivera");

    // Once that album is in the catalog, the result says so.
    let imported = import_album(&app).await;
    let (_, body) = get(&app, "/api/v1/metadata/tracks?q=karma%20police").await;
    assert_eq!(body["items"][0]["album"]["catalog_id"], imported["id"]);
    assert_eq!(body["items"][1]["album"]["catalog_id"], Value::Null);
}

#[tokio::test]
async fn artist_search_returns_results() {
    let server = MockServer::start().await;
    Mock::given(path("/ws/2/artist"))
        .respond_with(recorded("search_artists.json"))
        .mount(&server)
        .await;
    let app = app(&server).await;

    let (status, body) = get(&app, "/api/v1/metadata/artists?q=radiohead").await;

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["items"][0]["name"], "Radiohead");
    assert_eq!(body["items"][0]["kind"], "Group");
    assert_eq!(body["items"][0]["disambiguation"], Value::Null);
}

#[tokio::test]
async fn an_empty_search_is_rejected_without_calling_musicbrainz() {
    let server = MockServer::start().await;
    let app = app(&server).await;

    let (status, body) = get(&app, "/api/v1/metadata/albums?q=%20%20").await;

    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["error"]["code"], "bad_request");
    assert!(server.received_requests().await.unwrap().is_empty());
}

#[tokio::test]
async fn importing_an_album_stores_its_standard_edition() {
    let server = MockServer::start().await;
    mount_album(&server).await;
    let app = app(&server).await;

    let album = import_album(&app).await;

    assert_eq!(album["title"], "OK Computer");
    assert_eq!(album["kind"], "Album");
    assert_eq!(album["first_release_date"], "1997-05-21");
    assert_eq!(album["musicbrainz_id"], ALBUM);
    assert_eq!(album["musicbrainz_release_id"], ALBUM_EDITION);
    assert_eq!(album["artists"][0]["name"], "Radiohead");
    assert_eq!(album["artists"].as_array().unwrap().len(), 1);

    let tracks = album["tracks"].as_array().unwrap();
    let titles: Vec<&str> = tracks
        .iter()
        .map(|t| t["title"].as_str().unwrap())
        .collect();
    assert_eq!(
        titles,
        [
            "Airbag",
            "Paranoid Android",
            "Subterranean Homesick Alien",
            "Exit Music (for a Film)",
            "Let Down",
            "Karma Police",
            "Fitter Happier",
            "Electioneering",
            "Climbing Up the Walls",
            "No Surprises",
            "Lucky",
            "The Tourist",
        ]
    );
    assert_eq!(tracks[1]["disc"], 1);
    assert_eq!(tracks[1]["position"], 2);
    // The recording's own length, not this edition's slightly different one.
    assert_eq!(tracks[1]["duration_ms"], 384_000);
    assert_eq!(tracks[1]["artists"][0]["name"], "Radiohead");
    assert_eq!(
        tracks[1]["artists"][0]["artist_id"],
        album["artists"][0]["artist_id"]
    );
}

#[tokio::test]
async fn an_imported_album_can_be_browsed() {
    let server = MockServer::start().await;
    mount_album(&server).await;
    let app = app(&server).await;
    let album = import_album(&app).await;
    let album_id = album["id"].as_str().unwrap();
    let artist_id = album["artists"][0]["artist_id"].as_str().unwrap();
    let track_id = album["tracks"][5]["id"].as_str().unwrap();

    let (_, albums) = get(&app, "/api/v1/catalog/albums").await;
    assert_eq!(albums["items"].as_array().unwrap().len(), 1);
    assert_eq!(albums["items"][0]["id"], album_id);
    assert_eq!(albums["items"][0]["artists"][0]["name"], "Radiohead");
    assert!(albums["items"][0].get("tracks").is_none());

    let (status, fetched) = get(&app, &format!("/api/v1/catalog/albums/{album_id}")).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(fetched, album);

    let (_, artists) = get(&app, "/api/v1/catalog/artists").await;
    assert_eq!(artists["items"].as_array().unwrap().len(), 1);
    assert_eq!(artists["items"][0]["id"], artist_id);
    assert_eq!(
        artists["items"][0]["musicbrainz_id"],
        "a74b1b7f-71a5-4011-9441-d0b5e4122711"
    );

    let (status, artist) = get(&app, &format!("/api/v1/catalog/artists/{artist_id}")).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(artist["name"], "Radiohead");
    assert_eq!(artist["albums"][0]["id"], album_id);

    let (status, track) = get(&app, &format!("/api/v1/catalog/tracks/{track_id}")).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(track["title"], "Karma Police");
    assert_eq!(track["duration_ms"], 262_426);
    assert!(track.get("disc").is_none());
}

#[tokio::test]
async fn importing_the_same_album_twice_changes_nothing() {
    let server = MockServer::start().await;
    mount_album(&server).await;
    let app = app(&server).await;

    let first = import_album(&app).await;
    let second = import_album(&app).await;

    assert_eq!(first, second);
    let (_, albums) = get(&app, "/api/v1/catalog/albums").await;
    assert_eq!(albums["items"].as_array().unwrap().len(), 1);
    let (_, artists) = get(&app, "/api/v1/catalog/artists").await;
    assert_eq!(artists["items"].as_array().unwrap().len(), 1);
}

#[tokio::test]
async fn importing_a_track_keeps_its_full_artist_credit() {
    let server = MockServer::start().await;
    mount_recording(&server).await;
    let app = app(&server).await;

    let (status, track) = post(
        &app,
        "/api/v1/catalog/tracks",
        json!({ "musicbrainz_id": RECORDING }),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{track}");
    assert_eq!(track["title"], "Paranoid Android");
    assert_eq!(track["musicbrainz_id"], RECORDING);
    assert_eq!(track["duration_ms"], Value::Null);
    let credits: Vec<(&str, &str)> = track["artists"]
        .as_array()
        .unwrap()
        .iter()
        .map(|c| {
            (
                c["name"].as_str().unwrap(),
                c["join_phrase"].as_str().unwrap(),
            )
        })
        .collect();
    assert_eq!(
        credits,
        [("Valcke", ", "), ("Van Laethem", " & "), ("Wampers", "")]
    );

    // The artists are stored under their own names, not as credited.
    let (_, artists) = get(&app, "/api/v1/catalog/artists").await;
    let names: Vec<&str> = artists["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|a| a["name"].as_str().unwrap())
        .collect();
    assert_eq!(
        names,
        ["Els Van Laethem", "Martin Valcke", "Marleen Wampers"]
    );
}

#[tokio::test]
async fn lists_are_paged() {
    let server = MockServer::start().await;
    mount_recording(&server).await;
    let app = app(&server).await;
    post(
        &app,
        "/api/v1/catalog/tracks",
        json!({ "musicbrainz_id": RECORDING }),
    )
    .await;

    let (_, page) = get(&app, "/api/v1/catalog/artists?limit=1&offset=1").await;

    let items = page["items"].as_array().unwrap();
    assert_eq!(items.len(), 1);
    assert_eq!(items[0]["name"], "Martin Valcke");
}

#[tokio::test]
async fn importing_something_musicbrainz_does_not_have_is_a_404() {
    let server = MockServer::start().await;
    Mock::given(path("/ws/2/release"))
        .respond_with(not_found())
        .mount(&server)
        .await;
    let app = app(&server).await;

    let (status, body) = post(
        &app,
        "/api/v1/catalog/albums",
        json!({ "musicbrainz_id": UNKNOWN }),
    )
    .await;

    assert_eq!(status, StatusCode::NOT_FOUND);
    assert_eq!(body["error"]["code"], "musicbrainz_not_found");
}

#[tokio::test]
async fn an_album_with_no_editions_cannot_be_imported() {
    let server = MockServer::start().await;
    Mock::given(path("/ws/2/release"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "release-count": 0,
            "release-offset": 0,
            "releases": [],
        })))
        .mount(&server)
        .await;
    let app = app(&server).await;

    let (status, body) = post(
        &app,
        "/api/v1/catalog/albums",
        json!({ "musicbrainz_id": UNKNOWN }),
    )
    .await;

    assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(body["error"]["code"], "no_track_list");
    let (_, albums) = get(&app, "/api/v1/catalog/albums").await;
    assert_eq!(albums["items"], json!([]));
}

#[tokio::test]
async fn a_failing_musicbrainz_is_reported_as_a_gateway_error() {
    let server = MockServer::start().await;
    Mock::given(path("/ws/2/artist"))
        .respond_with(ResponseTemplate::new(500))
        .mount(&server)
        .await;
    Mock::given(path("/ws/2/recording"))
        .respond_with(ResponseTemplate::new(503))
        .mount(&server)
        .await;
    let app = app(&server).await;

    let (status, body) = get(&app, "/api/v1/metadata/artists?q=x").await;
    assert_eq!(status, StatusCode::SERVICE_UNAVAILABLE);
    assert_eq!(body["error"]["code"], "musicbrainz_unavailable");

    let (status, body) = get(&app, "/api/v1/metadata/tracks?q=x").await;
    assert_eq!(status, StatusCode::SERVICE_UNAVAILABLE);
    assert_eq!(body["error"]["code"], "musicbrainz_busy");
}

#[tokio::test]
async fn unknown_catalog_ids_are_404s() {
    let server = MockServer::start().await;
    let app = app(&server).await;

    for kind in ["artists", "albums", "tracks"] {
        let (status, body) = get(&app, &format!("/api/v1/catalog/{kind}/{UNKNOWN}")).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{kind}");
        assert_eq!(body["error"]["code"], "not_found", "{kind}");
    }
}
