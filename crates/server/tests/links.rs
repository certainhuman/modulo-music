//! Adding music from a link, and YouTube Music in song searches: what
//! MusicBrainz does not have.

mod common;

use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::http::StatusCode;
use common::{get, post};
use modulo_server::fetch::BoxFuture;
use modulo_server::fetch::youtube_music::Direct;
use modulo_server::fetch::ytdlp::{Output, RunError, Runner};
use modulo_server::links::Links;
use modulo_server::{AppState, api};
use serde_json::{Value, json};
use wiremock::matchers::{body_partial_json, method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

fn fixture(folder: &str, name: &str) -> String {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures")
        .join(folder)
        .join(name);
    std::fs::read_to_string(path).unwrap()
}

/// yt-dlp, answering every page with `answer`, or a YouTube Music album's
/// with `album` if given, and keeping what it was asked.
struct FakeYtDlp {
    answer: String,
    album: Option<String>,
    asked: Arc<Mutex<Vec<Vec<String>>>>,
}

impl Runner for FakeYtDlp {
    fn run<'a>(
        &'a self,
        arguments: &'a [String],
        _limit: Duration,
    ) -> BoxFuture<'a, Result<Output, RunError>> {
        Box::pin(async move {
            self.asked.lock().unwrap().push(arguments.to_vec());
            let address = arguments.last().map(String::as_str).unwrap_or_default();
            let answer = match &self.album {
                Some(album) if address.contains("/browse/") || address.contains("list=") => album,
                _ => &self.answer,
            };
            Ok(Output {
                success: true,
                stdout: answer.clone(),
                stderr: String::new(),
            })
        })
    }
}

struct Setup {
    app: axum::Router,
    state: AppState,
    asked: Arc<Mutex<Vec<Vec<String>>>>,
    _server: MockServer,
}

async fn setup(page: &str, youtube_music: bool) -> Setup {
    setup_with_album(page, None, youtube_music).await
}

async fn setup_with_album(page: &str, album: Option<String>, youtube_music: bool) -> Setup {
    let server = MockServer::start().await;
    let mut state = common::state(&server).await;
    let asked = Arc::new(Mutex::new(Vec::new()));
    let direct = youtube_music.then(|| {
        let url = reqwest::Url::parse(&server.uri()).unwrap();
        Direct::with_hosts(url.clone(), url)
    });
    state.links = Arc::new(Links::with(
        Some(Box::new(FakeYtDlp {
            answer: fixture("ytdlp", page),
            album,
            asked: Arc::clone(&asked),
        })),
        direct,
    ));
    Setup {
        app: api::router(state.clone()),
        state,
        asked,
        _server: server,
    }
}

#[tokio::test]
async fn a_link_is_previewed_without_adding_anything() {
    let setup = setup("link_album_a_new_beginning.json", false).await;

    let (status, preview) = post(
        &setup.app,
        "/api/v1/links/preview",
        json!({ "url": "https://music.youtube.com/playlist?list=OLAK5uy_nduU49_B1xdFffl9Odyq2UB414HRAoatE" }),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{preview}");
    assert_eq!(preview["title"], "A New Beginning");
    assert_eq!(preview["artist"], "bookworm");
    assert_eq!(preview["tracks"].as_array().unwrap().len(), 8);
    let albums: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM album")
        .fetch_one(&setup.state.db)
        .await
        .unwrap();
    assert_eq!(albums, 0);
    // yt-dlp only read the page, the address last, after "--".
    let asked = setup.asked.lock().unwrap().clone();
    assert_eq!(asked.len(), 1);
    assert!(asked[0].contains(&"--skip-download".to_owned()));
    assert_eq!(asked[0][asked[0].len() - 2], "--");
}

#[tokio::test]
async fn an_album_from_a_link_joins_the_library_with_its_sources() {
    let setup = setup("link_album_a_new_beginning.json", false).await;
    let link = json!({ "url": "https://music.youtube.com/playlist?list=OLAK5uy_nduU49_B1xdFffl9Odyq2UB414HRAoatE" });

    let (status, added) = post(&setup.app, "/api/v1/links", link.clone()).await;
    let (again, added_again) = post(&setup.app, "/api/v1/links", link).await;

    assert_eq!(status, StatusCode::OK, "{added}");
    assert_eq!(again, StatusCode::OK, "{added_again}");
    // The same album both times.
    assert_eq!(added["album_id"], added_again["album_id"]);
    let tracks = added["tracks"].as_array().unwrap();
    assert_eq!(tracks.len(), 8);
    assert_eq!(tracks[0]["title"], "DEMISE");
    assert_eq!(tracks[0]["album"]["title"], "A New Beginning");
    let (_, library) = get(&setup.app, "/api/v1/me/albums").await;
    let titles: Vec<&str> = library["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|album| album["title"].as_str().unwrap())
        .collect();
    assert_eq!(titles, ["A New Beginning"]);
    let source: String = sqlx::query_scalar(
        "SELECT ts.source FROM track_source ts JOIN track t ON t.id = ts.track_id
         WHERE t.title = 'DEMISE'",
    )
    .fetch_one(&setup.state.db)
    .await
    .unwrap();
    assert_eq!(source, "qj9kRCH6VY0");
    let cover: String = sqlx::query_scalar("SELECT url FROM album_cover_source")
        .fetch_one(&setup.state.db)
        .await
        .unwrap();
    assert!(cover.starts_with("https://i9.ytimg.com/"), "{cover}");
}

#[tokio::test]
async fn a_song_only_to_play_stays_out_of_the_library() {
    let setup = setup("link_song_demise.json", false).await;

    let (status, added) = post(
        &setup.app,
        "/api/v1/links",
        json!({ "url": "https://music.youtube.com/watch?v=qj9kRCH6VY0", "library": false }),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{added}");
    assert_eq!(added["tracks"][0]["title"], "DEMISE");
    let (_, library) = get(&setup.app, "/api/v1/me/albums").await;
    assert_eq!(library["items"], json!([]));
}

/// "A New Beginning" as its album page lists it, with DEMISE moved from
/// first to third, as a song that is not an album's first would be.
fn album_with_demise_third() -> String {
    let mut album: Value =
        serde_json::from_str(&fixture("ytdlp", "link_album_a_new_beginning.json")).unwrap();
    album["entries"].as_array_mut().unwrap().swap(0, 2);
    album.to_string()
}

async fn album_tracks(setup: &Setup, album: &Value) -> Vec<(i64, String, String)> {
    sqlx::query_as(
        "SELECT at.position, t.title, lower(hex(t.id)) FROM album_track at
         JOIN track t ON t.id = at.track_id
         JOIN album a ON a.id = at.album_id
         WHERE lower(hex(a.id)) = replace(?, '-', '')
         ORDER BY at.position",
    )
    .bind(album.as_str().unwrap())
    .fetch_all(&setup.state.db)
    .await
    .unwrap()
}

#[tokio::test]
async fn a_song_added_on_its_own_takes_its_place_when_its_album_is_added() {
    let setup = setup_with_album(
        "link_song_demise.json",
        Some(album_with_demise_third()),
        false,
    )
    .await;

    // Played from a search: DEMISE alone, first on an album of one.
    let (status, alone) = post(
        &setup.app,
        "/api/v1/links",
        json!({ "url": "https://music.youtube.com/watch?v=qj9kRCH6VY0", "library": false }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{alone}");
    let demise = alone["tracks"][0]["id"].as_str().unwrap().replace('-', "");
    // Then its whole album, added.
    let (status, added) = post(
        &setup.app,
        "/api/v1/links",
        json!({ "url": "https://music.youtube.com/browse/MPREb_ZLw7oUkRWXD" }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{added}");

    // The same album, now whole, with DEMISE once, third.
    assert_eq!(added["album_id"], alone["album_id"]);
    let tracks = album_tracks(&setup, &added["album_id"]).await;
    let titles: Vec<(i64, &str)> = tracks
        .iter()
        .map(|(position, title, _)| (*position, title.as_str()))
        .collect();
    assert_eq!(titles.len(), 8, "{titles:?}");
    assert_eq!(titles[2], (3, "DEMISE"), "{titles:?}");
    assert_eq!(tracks[2].2, demise);
    let positions: Vec<i64> = titles.iter().map(|(position, _)| *position).collect();
    assert_eq!(positions, (1..=8).collect::<Vec<_>>());
    let named: i64 = sqlx::query_scalar("SELECT count(*) FROM track WHERE title = 'DEMISE'")
        .fetch_one(&setup.state.db)
        .await
        .unwrap();
    assert_eq!(named, 1);
    // Each song says the page it came from, to tell which is which.
    let sources: Vec<&str> = added["tracks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|track| track["source"].as_str().unwrap())
        .collect();
    assert_eq!(sources[2], "qj9kRCH6VY0");
    assert_eq!(added["tracks"][2]["title"], "DEMISE");
}

#[tokio::test]
async fn an_album_begun_as_one_song_is_refreshed_into_the_whole_album() {
    let setup = setup_with_album(
        "link_song_demise.json",
        Some(fixture("ytdlp", "link_album_a_new_beginning.json")),
        true,
    )
    .await;
    // YouTube Music says which album the song is on.
    Mock::given(method("POST"))
        .and(path("/youtubei/v1/search"))
        .and(body_partial_json(json!({
            "query": "bookworm DEMISE",
            "params": "EgWKAQIIAWoMEA4QChADEAQQCRAF",
        })))
        .respond_with(ResponseTemplate::new(200).set_body_raw(
            fixture("youtube_music", "search_bookworm_songs.json"),
            "application/json",
        ))
        .expect(1)
        .mount(&setup._server)
        .await;
    let (status, alone) = post(
        &setup.app,
        "/api/v1/links",
        json!({ "url": "https://music.youtube.com/watch?v=qj9kRCH6VY0" }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{alone}");
    let album = alone["album_id"].as_str().unwrap();

    let (status, refreshed) = post(
        &setup.app,
        &format!("/api/v1/catalog/albums/{album}/refresh"),
        json!({}),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{refreshed}");
    assert_eq!(refreshed["refreshed"], json!(["link"]));
    assert_eq!(refreshed["problems"], json!([]));
    assert_eq!(refreshed["added"], 7);
    assert_eq!(refreshed["album"]["id"], album);
    assert_eq!(refreshed["album"]["tracks"].as_array().unwrap().len(), 8);
    // Read from the album's page, which is remembered for next time.
    let asked = setup.asked.lock().unwrap().clone();
    assert!(
        asked
            .last()
            .unwrap()
            .last()
            .unwrap()
            .ends_with("/browse/MPREb_ZLw7oUkRWXD"),
        "{asked:?}"
    );
    let page: String = sqlx::query_scalar("SELECT url FROM album_page")
        .fetch_one(&setup.state.db)
        .await
        .unwrap();
    assert!(page.contains("list=OLAK5uy_"), "{page}");

    // Again: from the page remembered, without asking YouTube Music (the
    // search above is expected once), and with nothing more to add.
    let (status, again) = post(
        &setup.app,
        &format!("/api/v1/catalog/albums/{album}/refresh"),
        json!({}),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{again}");
    assert_eq!(again["added"], 0);
    assert_eq!(again["album"]["tracks"].as_array().unwrap().len(), 8);
}

#[tokio::test]
async fn links_elsewhere_are_refused_before_yt_dlp_is_asked() {
    let setup = setup("link_song_demise.json", false).await;

    for url in [
        "http://10.77.3.103:4650/",
        "https://example.com/song",
        "file:///etc/passwd",
    ] {
        let (status, body) = post(&setup.app, "/api/v1/links/preview", json!({ "url": url })).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{url}: {body}");
    }
    assert!(setup.asked.lock().unwrap().is_empty());
}

#[tokio::test]
async fn a_song_search_offers_what_youtube_music_has_and_musicbrainz_lacks() {
    let setup = setup("link_song_demise.json", true).await;
    let server = &setup._server;
    Mock::given(method("GET"))
        .and(path("/ws/2/recording"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "created": "2026-11-19T00:00:00Z", "count": 0, "offset": 0, "recordings": []
        })))
        .mount(server)
        .await;
    for (filter, answer) in [
        ("EgWKAQIIAWoMEA4QChADEAQQCRAF", "search_bookworm_songs.json"),
        (
            "EgWKAQIQAWoMEA4QChADEAQQCRAF",
            "search_bookworm_videos.json",
        ),
    ] {
        Mock::given(method("POST"))
            .and(path("/youtubei/v1/search"))
            .and(body_partial_json(json!({ "params": filter })))
            .respond_with(
                ResponseTemplate::new(200)
                    .set_body_raw(fixture("youtube_music", answer), "application/json"),
            )
            .mount(server)
            .await;
    }

    let (status, found) = get(&setup.app, "/api/v1/metadata/tracks?q=bookworm%20DEMISE").await;

    assert_eq!(status, StatusCode::OK, "{found}");
    assert_eq!(found["items"], json!([]));
    let offered = found["youtube_music"].as_array().unwrap();
    assert_eq!(offered[0]["title"], "DEMISE");
    assert_eq!(offered[0]["artist"], "bookworm");
    assert_eq!(offered[0]["album"], "A New Beginning");
    assert_eq!(offered[0]["official"], true);
    assert_eq!(offered[0]["video_id"], "qj9kRCH6VY0");
    // Once, though YouTube Music has it as a video too.
    let demise = offered
        .iter()
        .filter(|song| song["title"] == "DEMISE")
        .count();
    assert_eq!(demise, 1, "{offered:#?}");
    // Nothing that is only "bookworm" by someone else.
    assert!(
        offered.iter().all(|song: &Value| song["title"]
            .as_str()
            .unwrap()
            .to_lowercase()
            .contains("demise")),
        "{offered:#?}"
    );
    // Its album, to play or add whole; not in the catalog yet.
    assert_eq!(
        offered[0]["album_link"],
        "https://music.youtube.com/browse/MPREb_ZLw7oUkRWXD"
    );
    assert_eq!(offered[0]["track_id"], Value::Null);

    // Once played, the song says which of the catalog's tracks it is.
    let (status, added) = post(
        &setup.app,
        "/api/v1/links",
        json!({ "url": "https://music.youtube.com/watch?v=qj9kRCH6VY0", "library": false }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{added}");
    let (_, found) = get(&setup.app, "/api/v1/metadata/tracks?q=bookworm%20DEMISE").await;
    assert_eq!(
        found["youtube_music"][0]["track_id"],
        added["tracks"][0]["id"]
    );
    assert_eq!(
        found["youtube_music"][0]["catalog_album_id"],
        added["album_id"]
    );
}
