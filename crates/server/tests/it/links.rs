//! Adding music from a link, and YouTube Music in searches: what
//! MusicBrainz does not have.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use crate::support::{TestApp, get, post};
use axum::http::StatusCode;
use modulo_server::AppState;
use modulo_server::fetch::BoxFuture;
use modulo_server::fetch::youtube_music::Direct;
use modulo_server::fetch::ytdlp::{Output, RunError, Runner};
use modulo_server::links::Links;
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
    let asked = Arc::new(Mutex::new(Vec::new()));
    let direct = youtube_music.then(|| {
        let url = reqwest::Url::parse(&server.uri()).unwrap();
        Direct::with_hosts(url.clone(), url)
    });
    let app = TestApp::on(&server)
        .admin()
        .links(Links::with(
            Some(Box::new(FakeYtDlp {
                answer: fixture("ytdlp", page),
                album,
                asked: Arc::clone(&asked),
            })),
            direct,
        ))
        .build()
        .await;
    Setup {
        app: app.router,
        state: app.state,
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

const PLAYLIST: &str = "https://music.youtube.com/playlist?list=PLhOoH-JuJwpYbUXFOK55PsIYGDrrkhr2C";

/// The playlist people made of The Wind Rises, as yt-dlp reads it, with
/// its second song made DEMISE, which the other fixtures add on its own.
fn playlist_with_demise() -> String {
    let mut page: Value =
        serde_json::from_str(&fixture("ytdlp", "link_playlist_wind_rises.json")).unwrap();
    let entry = &mut page["entries"][1];
    entry["id"] = json!("qj9kRCH6VY0");
    entry["url"] = json!("https://www.youtube.com/watch?v=qj9kRCH6VY0");
    entry["title"] = json!("DEMISE");
    entry["channel"] = json!("bookworm");
    page.to_string()
}

#[tokio::test]
async fn a_playlist_is_saved_as_a_playlist_of_its_songs_each_as_itself() {
    let setup =
        setup_with_album("link_song_demise.json", Some(playlist_with_demise()), false).await;
    // DEMISE, added on its own before, is on its album.
    let (_, demise) = post(
        &setup.app,
        "/api/v1/links",
        json!({ "url": "https://music.youtube.com/watch?v=qj9kRCH6VY0" }),
    )
    .await;

    let (status, saved) = post(
        &setup.app,
        "/api/v1/links/playlist",
        json!({ "url": PLAYLIST }),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{saved}");
    let playlist = &saved["playlist"];
    assert_eq!(playlist["name"], "The Wind Rises Soundtrack");
    // One song is gone from YouTube, and is left out.
    assert_eq!(playlist["track_count"], 15);
    let tracks = saved["tracks"].as_array().unwrap();
    assert_eq!(tracks.len(), 15);
    // DEMISE is the very track added before, and stays on its album.
    assert_eq!(tracks[1]["id"], demise["tracks"][0]["id"]);
    assert_eq!(tracks[1]["album"]["title"], "A New Beginning");
    // A song listed three times is one track, three times.
    assert_eq!(tracks[0]["source"], "FqDPGik7eg0");
    assert_eq!(tracks[0]["id"], tracks[2]["id"]);
    assert_eq!(tracks[0]["id"], tracks[5]["id"]);
    // The rest came in each on its own, not as an album of the playlist.
    assert_eq!(tracks[3]["source"], "nad7DQhscc0");
    assert_eq!(tracks[3]["album"]["title"], tracks[3]["title"]);
    let playlist_albums: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM album WHERE title = 'The Wind Rises Soundtrack'")
            .fetch_one(&setup.state.db)
            .await
            .unwrap();
    assert_eq!(playlist_albums, 0);
    // None of them joined the library: the playlist is what was saved.
    let (_, library) = get(&setup.app, "/api/v1/me/albums").await;
    assert_eq!(library["items"].as_array().unwrap().len(), 1, "{library}");
    // The playlist has them in the page's order.
    let id = playlist["id"].as_str().unwrap();
    let (status, opened) = get(&setup.app, &format!("/api/v1/playlists/{id}")).await;
    assert_eq!(status, StatusCode::OK, "{opened}");
    let entries: Vec<&Value> = opened["tracks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|entry| &entry["id"])
        .collect();
    let added: Vec<&Value> = tracks.iter().map(|track| &track["id"]).collect();
    assert_eq!(entries, added, "{opened}");
}

#[tokio::test]
async fn a_playlist_saved_again_is_named_apart_with_the_same_songs() {
    let setup = setup_with_album(
        "link_song_demise.json",
        Some(fixture("ytdlp", "link_playlist_wind_rises.json")),
        false,
    )
    .await;

    let (_, first) = post(
        &setup.app,
        "/api/v1/links/playlist",
        json!({ "url": PLAYLIST }),
    )
    .await;
    let (status, second) = post(
        &setup.app,
        "/api/v1/links/playlist",
        json!({ "url": PLAYLIST }),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{second}");
    assert_eq!(second["playlist"]["name"], "The Wind Rises Soundtrack (2)");
    assert_ne!(second["playlist"]["id"], first["playlist"]["id"]);
    assert_eq!(second["tracks"], first["tracks"]);
}

#[tokio::test]
async fn a_playlist_only_to_play_is_not_saved() {
    let setup = setup_with_album(
        "link_song_demise.json",
        Some(fixture("ytdlp", "link_playlist_wind_rises.json")),
        false,
    )
    .await;

    let (status, played) = post(
        &setup.app,
        "/api/v1/links/playlist",
        json!({ "url": PLAYLIST, "save": false }),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{played}");
    assert_eq!(played["playlist"], Value::Null);
    assert_eq!(played["tracks"].as_array().unwrap().len(), 15);
    let (_, playlists) = get(&setup.app, "/api/v1/playlists").await;
    assert_eq!(playlists["items"], json!([]), "{playlists}");
}

#[tokio::test]
async fn a_page_looked_at_is_played_without_reading_it_again() {
    let setup = setup_with_album(
        "link_song_demise.json",
        Some(fixture("ytdlp", "link_playlist_wind_rises.json")),
        false,
    )
    .await;

    let (_, preview) = post(
        &setup.app,
        "/api/v1/links/preview",
        json!({ "url": PLAYLIST }),
    )
    .await;
    let (status, _) = post(
        &setup.app,
        "/api/v1/links/playlist",
        json!({ "url": PLAYLIST, "save": false }),
    )
    .await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(setup.asked.lock().unwrap().len(), 1);
    // A playlist's songs each have their own picture, as they have no
    // album's cover.
    assert!(
        preview["tracks"][0]["picture"]
            .as_str()
            .unwrap()
            .starts_with("https://i.ytimg.com/vi/FqDPGik7eg0/"),
        "{preview}"
    );
}

/// MusicBrainz answering an album search with the soundtrack under its
/// Japanese name, and a single YouTube Music has too.
async fn mount_album_search(server: &MockServer) {
    Mock::given(method("GET"))
        .and(path("/ws/2/release-group"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "created": "2026-11-21T00:00:00Z", "count": 2, "offset": 0,
            "release-groups": [
                {
                    "id": "0a5e3b2c-8a5e-4c39-9b0b-9b1d64c0a001", "score": 100, "count": 2,
                    "title": "風立ちぬ サウンドトラック", "primary-type": "Album",
                    "first-release-date": "2013-07-16",
                    "artist-credit": [{ "name": "久石譲", "artist": {
                        "id": "0a5e3b2c-8a5e-4c39-9b0b-9b1d64c0a002", "name": "久石譲", "sort-name": "Hisaishi, Joe"
                    } }]
                },
                {
                    "id": "0a5e3b2c-8a5e-4c39-9b0b-9b1d64c0a003", "score": 90, "count": 1,
                    "title": "The Wind Rises", "primary-type": "Single",
                    "first-release-date": "2026-01-01",
                    "artist-credit": [{ "name": "Yara Liz", "artist": {
                        "id": "0a5e3b2c-8a5e-4c39-9b0b-9b1d64c0a004", "name": "Yara Liz", "sort-name": "Liz, Yara"
                    } }]
                }
            ]
        })))
        .mount(server)
        .await;
}

async fn mount_youtube_music(server: &MockServer, answers: &[(&str, &str)]) {
    for (filter, answer) in answers {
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
}

#[tokio::test]
async fn an_album_search_offers_what_youtube_music_has_and_musicbrainz_lacks() {
    let setup = setup("link_song_demise.json", true).await;
    mount_album_search(&setup._server).await;
    mount_youtube_music(
        &setup._server,
        &[(
            "EgWKAQIYAWoMEA4QChADEAQQCRAF",
            "search_wind_rises_albums.json",
        )],
    )
    .await;

    let (status, found) = get(&setup.app, "/api/v1/metadata/albums?q=The%20Wind%20Rises").await;

    assert_eq!(status, StatusCode::OK, "{found}");
    // MusicBrainz has the soundtrack, but by its Japanese name.
    let titles: Vec<&Value> = found["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|album| &album["title"])
        .collect();
    assert!(
        titles.contains(&&json!("風立ちぬ サウンドトラック")),
        "{titles:?}"
    );
    let offered = found["youtube_music_albums"].as_array().unwrap();
    assert_eq!(
        offered[0],
        json!({
            "link": "https://music.youtube.com/browse/MPREb_pqy3qD2Qi57",
            "title": "The Wind Rises [From \"The Wind Rises\"] (Piano Version)",
            "artist": "URE Relaxing",
            "kind": "Single",
            "year": "2022",
            "picture": offered[0]["picture"],
        })
    );
    // YouTube Music's own soundtrack plays only for its Premium members, so
    // the server could neither stream it nor keep it.
    assert!(
        offered
            .iter()
            .all(|album| album["title"] != "The Wind Rises Soundtrack"),
        "{offered:#?}"
    );
    // The single MusicBrainz found is not offered again.
    assert!(
        offered.iter().all(|album| album["artist"] != "Yara Liz"),
        "{offered:#?}"
    );
    assert_eq!(offered.len(), 8);
}

#[tokio::test]
async fn an_album_search_without_youtube_music_is_musicbrainz_alone() {
    let setup = setup("link_song_demise.json", false).await;
    mount_album_search(&setup._server).await;

    let (status, found) = get(&setup.app, "/api/v1/metadata/albums?q=The%20Wind%20Rises").await;

    assert_eq!(status, StatusCode::OK, "{found}");
    assert_eq!(found["items"].as_array().unwrap().len(), 2);
    assert_eq!(found["youtube_music_albums"], json!([]));
}

#[tokio::test]
async fn a_playlist_search_offers_youtube_musics_playlists_named_for_it() {
    let setup = setup("link_song_demise.json", true).await;
    mount_youtube_music(
        &setup._server,
        &[
            (
                "EgeKAQQoADgBagwQDhAKEAMQBBAJEAU=",
                "search_wind_rises_featured_playlists.json",
            ),
            (
                "EgeKAQQoAEABagwQDhAKEAMQBBAJEAU=",
                "search_wind_rises_community_playlists.json",
            ),
        ],
    )
    .await;

    let (status, found) = get(
        &setup.app,
        "/api/v1/metadata/playlists?q=The%20Wind%20Rises",
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{found}");
    let offered = found["items"].as_array().unwrap();
    assert_eq!(
        offered[0]["link"],
        "https://music.youtube.com/playlist?list=PLefCP1-8Equ8vVCJcbSM0KxNzIE47Zy--"
    );
    assert_eq!(offered[0]["owner"], "RTAF Channel");
    assert_eq!(offered[0]["views"], 1300);
    assert_eq!(offered[0]["featured"], false);
    let titles: Vec<String> = offered
        .iter()
        .map(|playlist| playlist["title"].as_str().unwrap().to_lowercase())
        .collect();
    // Uploads of the film, and YouTube Music's own playlists of other
    // things, are not offered.
    assert!(
        titles.iter().all(|title| !title.contains("full movie")),
        "{titles:#?}"
    );
    assert!(
        titles.iter().all(|title| !title.contains("hendrix")),
        "{titles:#?}"
    );
    assert!(
        titles.iter().all(|title| title.contains("wind")),
        "{titles:#?}"
    );
}

#[tokio::test]
async fn a_playlist_search_says_when_the_server_does_not_ask_youtube_music() {
    let setup = setup("link_song_demise.json", false).await;

    let (status, body) = get(
        &setup.app,
        "/api/v1/metadata/playlists?q=The%20Wind%20Rises",
    )
    .await;

    assert_eq!(status, StatusCode::CONFLICT, "{body}");
    assert_eq!(body["error"]["code"], "youtube_music_off");
}

/// YouTube Music's page of the artist `channel`, as `answer` has it, asked
/// for once only.
async fn mount_artist_page(server: &MockServer, channel: &str, answer: &str) {
    Mock::given(method("POST"))
        .and(path("/youtubei/v1/browse"))
        .and(body_partial_json(json!({ "browseId": channel })))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_raw(fixture("youtube_music", answer), "application/json"),
        )
        .expect(1)
        .mount(server)
        .await;
}

/// The catalog ID of the first artist of the first song `added` has.
fn first_artist(added: &Value) -> String {
    added["tracks"][0]["artists"][0]["artist_id"]
        .as_str()
        .unwrap()
        .to_owned()
}

#[tokio::test]
async fn an_artist_from_youtube_music_has_their_page_from_there() {
    let setup = setup("link_album_a_new_beginning.json", true).await;
    let (status, added) = post(
        &setup.app,
        "/api/v1/links",
        json!({ "url": "https://music.youtube.com/playlist?list=OLAK5uy_nduU49_B1xdFffl9Odyq2UB414HRAoatE" }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{added}");
    // Their song DEMISE says which of the artists called bookworm they are.
    mount_youtube_music(
        &setup._server,
        &[("EgWKAQIIAWoMEA4QChADEAQQCRAF", "search_bookworm_songs.json")],
    )
    .await;
    mount_artist_page(
        &setup._server,
        "UCwq4KnUVZ3SR2NHaZ8GShDA",
        "browse_bookworm_artist.json",
    )
    .await;
    let artist = first_artist(&added);
    let uri = format!("/api/v1/catalog/artists/{artist}/youtube-music");

    let (status, found) = get(&setup.app, &uri).await;

    assert_eq!(status, StatusCode::OK, "{found}");
    assert_eq!(found["catalog_id"], artist.as_str());
    assert_eq!(found["name"], "bookworm");
    assert_eq!(
        found["page"],
        "https://music.youtube.com/channel/UCwq4KnUVZ3SR2NHaZ8GShDA"
    );
    // The wide picture at the top of their page.
    assert!(found["picture"].as_str().unwrap().contains("w1440-h600"));
    assert_eq!(found["following"], false);
    assert_eq!(found["popular"], json!([]));
    let albums = found["releases"].as_array().unwrap();
    assert_eq!(albums.len(), 10);
    // The album already added, by the playlist it was added from.
    assert_eq!(albums[0]["title"], "A New Beginning");
    assert_eq!(albums[0]["kind"], "Album");
    assert_eq!(albums[0]["artist"], "bookworm");
    assert_eq!(albums[0]["year"], "2026");
    assert_eq!(
        albums[0]["link"],
        "https://music.youtube.com/browse/MPREb_ZLw7oUkRWXD"
    );
    assert_eq!(albums[0]["catalog_id"], added["album_id"]);
    assert_eq!(albums[1]["title"], "Detachment");
    assert_eq!(albums[1]["kind"], "Single");
    assert_eq!(albums[1]["catalog_id"], Value::Null);
    assert!(
        albums[1]["picture"]
            .as_str()
            .unwrap()
            .starts_with("https://")
    );

    // Asked again, it answers from what it kept: the page was asked for once.
    let (again, kept) = get(&setup.app, &uri).await;
    assert_eq!(again, StatusCode::OK);
    assert_eq!(kept, found);
}

#[tokio::test]
async fn an_artist_with_no_songs_from_youtube_music_has_nothing_there() {
    let setup = setup("link_album_a_new_beginning.json", true).await;
    let artist: uuid::Uuid = uuid::Uuid::now_v7();
    sqlx::query(
        "INSERT INTO artist (id, name, sort_name) VALUES (?, 'Nobody Online', 'Nobody Online')",
    )
    .bind(artist)
    .execute(&setup.state.db)
    .await
    .unwrap();

    let (status, found) = get(
        &setup.app,
        &format!("/api/v1/catalog/artists/{artist}/youtube-music"),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{found}");
    assert_eq!(
        found,
        json!({
            "catalog_id": artist,
            "name": "Nobody Online",
            "page": null,
            "picture": null,
            "following": false,
            "releases": [],
            "popular": [],
        })
    );
    let (missing, _) = get(
        &setup.app,
        &format!(
            "/api/v1/catalog/artists/{}/youtube-music",
            uuid::Uuid::now_v7()
        ),
    )
    .await;
    assert_eq!(missing, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn an_artists_releases_on_youtube_music_need_youtube_music_asked_directly() {
    let setup = setup("link_album_a_new_beginning.json", false).await;
    let (_, added) = post(
        &setup.app,
        "/api/v1/links",
        json!({ "url": "https://music.youtube.com/playlist?list=OLAK5uy_nduU49_B1xdFffl9Odyq2UB414HRAoatE" }),
    )
    .await;

    let (status, body) = get(
        &setup.app,
        &format!(
            "/api/v1/catalog/artists/{}/youtube-music",
            first_artist(&added)
        ),
    )
    .await;

    assert_eq!(status, StatusCode::SERVICE_UNAVAILABLE, "{body}");
    assert_eq!(body["error"]["code"], "youtube_music_unavailable");
}

#[tokio::test]
async fn following_an_artist_from_youtube_music_shows_on_their_page() {
    let setup = setup("link_album_a_new_beginning.json", true).await;
    let (_, added) = post(
        &setup.app,
        "/api/v1/links",
        json!({ "url": "https://music.youtube.com/playlist?list=OLAK5uy_nduU49_B1xdFffl9Odyq2UB414HRAoatE" }),
    )
    .await;
    mount_youtube_music(
        &setup._server,
        &[("EgWKAQIIAWoMEA4QChADEAQQCRAF", "search_bookworm_songs.json")],
    )
    .await;
    mount_artist_page(
        &setup._server,
        "UCwq4KnUVZ3SR2NHaZ8GShDA",
        "browse_bookworm_artist.json",
    )
    .await;
    let artist = first_artist(&added);
    let uri = format!("/api/v1/catalog/artists/{artist}/youtube-music");
    let (_, before) = get(&setup.app, &uri).await;
    assert_eq!(before["following"], false);

    let (status, _) = crate::support::send(
        &setup.app,
        axum::http::Request::put(format!("/api/v1/me/artists/{artist}"))
            .body(axum::body::Body::empty())
            .unwrap(),
    )
    .await;
    let (_, after) = get(&setup.app, &uri).await;

    assert!(status.is_success(), "{status}");
    // Kept, YouTube Music is not asked again; who follows is.
    assert_eq!(after["following"], true);
    assert_eq!(after["releases"], before["releases"]);
}

const NEW_BEGINNING: &str =
    "https://music.youtube.com/playlist?list=OLAK5uy_nduU49_B1xdFffl9Odyq2UB414HRAoatE";

async fn count(setup: &Setup, sql: &'static str) -> i64 {
    sqlx::query_scalar(sql)
        .fetch_one(&setup.state.db)
        .await
        .unwrap()
}

#[tokio::test]
async fn a_song_of_an_album_played_comes_in_alone_and_the_rest_stay_out() {
    let setup = setup("link_album_a_new_beginning.json", false).await;
    let (_, preview) = post(
        &setup.app,
        "/api/v1/links/preview",
        json!({ "url": NEW_BEGINNING }),
    )
    .await;
    let third = preview["tracks"][2].clone();
    let song = json!({ "page": NEW_BEGINNING, "source": third["source"] });

    // As the song starts to play.
    let (status, track) = post(&setup.app, "/api/v1/listen/link", song.clone()).await;
    let (again, same) = post(&setup.app, "/api/v1/listen/link", song).await;

    assert_eq!(status, StatusCode::OK, "{track}");
    assert_eq!(again, StatusCode::OK, "{same}");
    assert_eq!(track["id"], same["id"]);
    assert_eq!(track["title"], third["title"]);
    // That song alone, on an album of its own with the album's cover; none
    // of the others, and nothing in the library. The page was read once.
    assert_eq!(count(&setup, "SELECT COUNT(*) FROM track").await, 1);
    assert_eq!(count(&setup, "SELECT COUNT(*) FROM album").await, 1);
    // Named after the song, as a song added on its own is.
    assert_eq!(
        count(
            &setup,
            "SELECT COUNT(*) FROM album a JOIN track t ON t.title = a.title"
        )
        .await,
        1
    );
    assert_eq!(
        count(
            &setup,
            "SELECT COUNT(*) FROM album_cover_source WHERE url LIKE 'https://i9.ytimg.com/%'"
        )
        .await,
        1
    );
    let (_, library) = get(&setup.app, "/api/v1/me/albums").await;
    assert_eq!(library["items"], json!([]));
    assert_eq!(setup.asked.lock().unwrap().len(), 1);

    // Saved later, the album takes the song into its place.
    let (status, added) = post(&setup.app, "/api/v1/links", json!({ "url": NEW_BEGINNING })).await;
    assert_eq!(status, StatusCode::OK, "{added}");
    assert_eq!(added["tracks"][2]["id"], track["id"]);
    assert_eq!(count(&setup, "SELECT COUNT(*) FROM track").await, 8);
}

#[tokio::test]
async fn a_song_streamed_from_a_page_comes_in_as_it_starts() {
    let setup = setup("link_album_a_new_beginning.json", false).await;
    let (_, preview) = post(
        &setup.app,
        "/api/v1/links/preview",
        json!({ "url": NEW_BEGINNING }),
    )
    .await;
    let source = preview["tracks"][0]["source"].as_str().unwrap().to_owned();
    let uri = format!(
        "/api/v1/listen/link/stream?page={}&source={source}&radio=true",
        NEW_BEGINNING
            .replace(':', "%3A")
            .replace('/', "%2F")
            .replace('?', "%3F")
            .replace('=', "%3D")
    );

    // This server cannot stream, so the stream fails; the song came in
    // first, as playing it would bring it.
    let (status, body) = get(&setup.app, &uri).await;

    assert_ne!(status, StatusCode::BAD_REQUEST, "{body}");
    assert_eq!(count(&setup, "SELECT COUNT(*) FROM track").await, 1);
}

#[tokio::test]
async fn a_song_that_is_not_on_the_page_is_refused() {
    let setup = setup("link_album_a_new_beginning.json", false).await;

    let (status, body) = post(
        &setup.app,
        "/api/v1/listen/link",
        json!({ "page": NEW_BEGINNING, "source": "notOnThePage" }),
    )
    .await;

    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    assert_eq!(count(&setup, "SELECT COUNT(*) FROM track").await, 0);
}
