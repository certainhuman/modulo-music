//! Artists' pages, and the credits that lead to them.

use crate::support::{ALBUM, fixture, get, mount_album, not_found, post, recorded};
use axum::Router;
use serde_json::{Value, json};
use wiremock::matchers::{method, path, query_param};
use wiremock::{Mock, MockServer, ResponseTemplate};

const RADIOHEAD: &str = "a74b1b7f-71a5-4011-9441-d0b5e4122711";

fn art_fixture(name: &str) -> String {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/art")
        .join(name);
    std::fs::read_to_string(path).unwrap()
}

/// MusicBrainz as it answered about Radiohead, cut down.
async fn mount_radiohead(server: &MockServer) {
    Mock::given(method("GET"))
        .and(path(format!("/ws/2/artist/{RADIOHEAD}")))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_raw(art_fixture("artist_radiohead.json"), "application/json"),
        )
        .mount(server)
        .await;
    Mock::given(method("GET"))
        .and(path("/ws/2/release-group"))
        .and(query_param("artist", RADIOHEAD))
        .respond_with(recorded("release_groups_radiohead.json"))
        .mount(server)
        .await;
}

async fn setup() -> (Router, MockServer) {
    let server = MockServer::start().await;
    mount_album(&server).await;
    mount_radiohead(&server).await;
    let app = modulo_server::api::router(crate::support::state(&server).await);
    (app, server)
}

async fn page(app: &Router) -> Value {
    let (status, body) = get(app, &format!("/api/v1/metadata/artists/{RADIOHEAD}")).await;
    assert_eq!(status, axum::http::StatusCode::OK, "{body}");
    body
}

#[tokio::test]
async fn an_artists_page_lists_everything_newest_first() {
    let (app, _server) = setup().await;

    let page = page(&app).await;

    assert_eq!(page["name"], "Radiohead");
    assert_eq!(page["kind"], "Group");
    assert_eq!(page["country"], "GB");
    assert_eq!(page["begin"], "1991");
    assert_eq!(page["end"], Value::Null);
    assert_eq!(page["catalog_id"], Value::Null);
    let releases = page["releases"].as_array().unwrap();
    assert_eq!(releases.len(), 11);
    assert_eq!(releases[0]["title"], "Man of War");
    assert_eq!(releases[0]["kind"], "Single");
    let dates: Vec<&str> = releases
        .iter()
        .map(|release| release["first_release_date"].as_str().unwrap())
        .collect();
    let mut newest_first = dates.clone();
    newest_first.sort_by(|a, b| b.cmp(a));
    assert_eq!(dates, newest_first);
    let live = releases
        .iter()
        .find(|release| release["secondary_kinds"] == json!(["Live"]))
        .unwrap();
    assert_eq!(live["kind"], "Album");
    assert_eq!(page["popular"], json!([]));
}

#[tokio::test]
async fn what_the_catalog_has_is_marked_and_played_songs_lead() {
    let (app, _server) = setup().await;
    let (_, album) = post(
        &app,
        "/api/v1/catalog/albums",
        json!({ "musicbrainz_id": ALBUM }),
    )
    .await;
    let paranoid = album["tracks"]
        .as_array()
        .unwrap()
        .iter()
        .find(|track| track["title"] == "Paranoid Android")
        .unwrap()["id"]
        .clone();
    let karma = album["tracks"]
        .as_array()
        .unwrap()
        .iter()
        .find(|track| track["title"] == "Karma Police")
        .unwrap()["id"]
        .clone();
    let plays = json!({ "plays": [
        { "track_id": karma, "played_at": 1_000, "listened_ms": 200_000 },
        { "track_id": paranoid, "played_at": 2_000, "listened_ms": 200_000 },
        { "track_id": paranoid, "played_at": 3_000, "listened_ms": 200_000 },
    ] });
    let (status, _) = post(&app, "/api/v1/plays", plays).await;
    assert_eq!(status, axum::http::StatusCode::OK);

    let page = page(&app).await;

    assert_eq!(page["catalog_id"], album["artists"][0]["artist_id"]);
    let ok_computer = page["releases"]
        .as_array()
        .unwrap()
        .iter()
        .find(|release| release["musicbrainz_id"] == ALBUM)
        .unwrap();
    assert_eq!(ok_computer["catalog_id"], album["id"]);
    let popular: Vec<&Value> = page["popular"]
        .as_array()
        .unwrap()
        .iter()
        .map(|track| &track["title"])
        .collect();
    assert_eq!(
        popular,
        [&json!("Paranoid Android"), &json!("Karma Police")]
    );
    assert_eq!(page["popular"][0]["album"]["title"], "OK Computer");
}

#[tokio::test]
async fn bootlegs_are_left_out_as_on_musicbrainz() {
    let (app, server) = setup().await;

    page(&app).await;

    let browses: Vec<String> = server
        .received_requests()
        .await
        .unwrap()
        .iter()
        .filter(|request| request.url.path() == "/ws/2/release-group")
        .map(|request| request.url.query().unwrap_or_default().to_owned())
        .collect();
    assert_eq!(browses.len(), 1);
    assert!(
        browses[0].contains("release-group-status=website-default"),
        "{browses:?}"
    );
}

#[tokio::test]
async fn an_artist_with_only_bootlegs_has_those() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path(format!("/ws/2/artist/{RADIOHEAD}")))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_raw(art_fixture("artist_radiohead.json"), "application/json"),
        )
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/ws/2/release-group"))
        .and(query_param("release-group-status", "website-default"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "release-group-count": 0,
            "release-groups": [],
        })))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/ws/2/release-group"))
        .and(query_param("release-group-status", "all"))
        .respond_with(recorded("release_groups_radiohead.json"))
        .mount(&server)
        .await;
    let app = modulo_server::api::router(crate::support::state(&server).await);

    let page = page(&app).await;

    assert_eq!(page["releases"].as_array().unwrap().len(), 11);
}

#[tokio::test]
async fn an_artist_looked_up_for_their_photo_is_not_asked_about_again() {
    let (app, server) = setup().await;

    // Wikidata is not there to say what the photo is; what matters is that
    // MusicBrainz was asked who the artist is.
    get(&app, &format!("/api/v1/art/artists/{RADIOHEAD}?size=250")).await;
    page(&app).await;

    let lookups = server
        .received_requests()
        .await
        .unwrap()
        .iter()
        .filter(|request| request.url.path() == format!("/ws/2/artist/{RADIOHEAD}"))
        .count();
    assert_eq!(lookups, 1);
}

#[tokio::test]
async fn musicbrainz_is_asked_once_for_a_while() {
    let (app, server) = setup().await;

    page(&app).await;
    page(&app).await;

    let asked = server
        .received_requests()
        .await
        .unwrap()
        .iter()
        .filter(|request| request.url.path().starts_with("/ws/2/"))
        .count();
    assert_eq!(asked, 2);
}

#[tokio::test]
async fn a_long_discography_is_read_a_page_at_a_time() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path(format!("/ws/2/artist/{RADIOHEAD}")))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_raw(art_fixture("artist_radiohead.json"), "application/json"),
        )
        .mount(&server)
        .await;
    let all: Value = serde_json::from_str(&fixture("release_groups_radiohead.json")).unwrap();
    let groups = all["release-groups"].as_array().unwrap();
    for (offset, slice) in [(0, &groups[..6]), (6, &groups[6..])] {
        Mock::given(method("GET"))
            .and(path("/ws/2/release-group"))
            .and(query_param("offset", offset.to_string()))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({
                "release-group-count": groups.len(),
                "release-groups": slice,
            })))
            .expect(1)
            .mount(&server)
            .await;
    }
    let app = modulo_server::api::router(crate::support::state(&server).await);

    let page = page(&app).await;

    assert_eq!(page["releases"].as_array().unwrap().len(), groups.len());
}

#[tokio::test]
async fn an_artist_musicbrainz_does_not_know_is_not_found() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path(format!("/ws/2/artist/{RADIOHEAD}")))
        .respond_with(not_found())
        .mount(&server)
        .await;
    let app = modulo_server::api::router(crate::support::state(&server).await);

    let (status, body) = get(&app, &format!("/api/v1/metadata/artists/{RADIOHEAD}")).await;

    assert_eq!(status, axum::http::StatusCode::NOT_FOUND, "{body}");
    assert_eq!(body["error"]["code"], "musicbrainz_not_found");
}

#[tokio::test]
async fn credits_say_whose_page_to_open() {
    let (app, _server) = setup().await;
    let (_, album) = post(
        &app,
        "/api/v1/catalog/albums",
        json!({ "musicbrainz_id": ALBUM }),
    )
    .await;

    let (_, catalog) = get(
        &app,
        &format!("/api/v1/catalog/albums/{}", album["id"].as_str().unwrap()),
    )
    .await;
    let (_, preview) = get(&app, &format!("/api/v1/metadata/albums/{ALBUM}")).await;

    assert_eq!(catalog["artists"][0]["musicbrainz_id"], RADIOHEAD);
    assert_eq!(
        catalog["tracks"][0]["artists"][0]["musicbrainz_id"],
        RADIOHEAD
    );
    assert_eq!(
        preview["artists"],
        json!([{ "musicbrainz_id": RADIOHEAD, "name": "Radiohead", "join_phrase": "" }])
    );
    assert_eq!(
        preview["tracks"][0]["artists"][0]["musicbrainz_id"],
        RADIOHEAD
    );
}
