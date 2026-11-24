//! Each person's own library: albums saved, songs, artists followed, and
//! the music folder's albums, which everyone has.

mod common;

use std::io::Read;

use axum::Router;
use axum::body::Body;
use axum::http::{Method, Request, StatusCode, header};
use common::{ADMIN_TOKEN, ALBUM, MusicFolder, Song, UNKNOWN, mount_album, send_raw_as_is};
use modulo_server::{AppState, api, auth};
use serde_json::{Value, json};
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

/// The token of the second person, who is not an administrator.
const SAM: &str = "sams-token";
const RADIOHEAD: &str = "a74b1b7f-71a5-4011-9441-d0b5e4122711";

struct Setup {
    app: Router,
    state: AppState,
    musicbrainz: MockServer,
    _folder: Option<MusicFolder>,
}

impl Setup {
    async fn new() -> Self {
        let musicbrainz = MockServer::start().await;
        mount_album(&musicbrainz).await;
        let state = common::state(&musicbrainz).await;
        Self::with_state(state, musicbrainz, None).await
    }

    async fn with_music(folder: MusicFolder) -> Self {
        let musicbrainz = MockServer::start().await;
        mount_album(&musicbrainz).await;
        let state = common::state_with_music(&musicbrainz, &folder).await;
        Self::with_state(state, musicbrainz, Some(folder)).await
    }

    async fn with_state(
        state: AppState,
        musicbrainz: MockServer,
        folder: Option<MusicFolder>,
    ) -> Self {
        let sam = auth::store::create_user(&state.db, "sam", "!", false)
            .await
            .unwrap();
        auth::store::create_session(&state.db, sam.id, &auth::hash_token(SAM), "sam's phone")
            .await
            .unwrap();
        Self {
            app: api::router(state.clone()),
            state,
            musicbrainz,
            _folder: folder,
        }
    }

    /// Sends a request under `/api/v1` as whoever holds `token`.
    async fn call(
        &self,
        method: Method,
        path: &str,
        token: &str,
        body: Option<Value>,
    ) -> (StatusCode, Value) {
        let request = Request::builder()
            .method(method)
            .uri(format!("/api/v1{path}"))
            .header(header::AUTHORIZATION, format!("Bearer {token}"));
        let request = match body {
            Some(body) => request
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(body.to_string())),
            None => request.body(Body::empty()),
        }
        .unwrap();
        let (status, _, bytes) = send_raw_as_is(&self.app, request).await;
        let body = serde_json::from_slice(&bytes).unwrap_or(Value::Null);
        (status, body)
    }

    async fn get(&self, path: &str, token: &str) -> Value {
        let (status, body) = self.call(Method::GET, path, token, None).await;
        assert_eq!(status, StatusCode::OK, "{path}: {body}");
        body
    }

    /// Adds OK Computer from MusicBrainz as `token`'s holder, and returns it.
    async fn import(&self, token: &str) -> Value {
        let (status, album) = self
            .call(
                Method::POST,
                "/catalog/albums",
                token,
                Some(json!({ "musicbrainz_id": ALBUM })),
            )
            .await;
        assert_eq!(status, StatusCode::OK, "{album}");
        album
    }

    async fn album_titles(&self, token: &str) -> Vec<String> {
        self.get("/me/albums", token).await["items"]
            .as_array()
            .unwrap()
            .iter()
            .map(|album| album["title"].as_str().unwrap().to_owned())
            .collect()
    }

    async fn scan(&self) {
        self.state.local.as_ref().unwrap().scan().await.unwrap();
    }
}

#[tokio::test]
async fn an_album_added_is_in_the_adders_library_only() {
    let setup = Setup::new().await;

    let album = setup.import(ADMIN_TOKEN).await;

    let mine = setup.get("/me/albums", ADMIN_TOKEN).await;
    assert_eq!(mine["items"][0]["id"], album["id"]);
    assert_eq!(mine["items"][0]["title"], "OK Computer");
    assert_eq!(mine["items"][0]["artists"][0]["musicbrainz_id"], RADIOHEAD);
    assert!(mine["items"][0]["added_at"].as_i64().unwrap() > 0);
    assert_eq!(setup.album_titles(SAM).await, Vec::<String>::new());
    // The catalog has it for everyone.
    let id = album["id"].as_str().unwrap();
    let (status, _) = setup
        .call(Method::GET, &format!("/catalog/albums/{id}"), SAM, None)
        .await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn an_album_in_the_catalog_is_added_and_removed_at_once() {
    let setup = Setup::new().await;
    let album = setup.import(ADMIN_TOKEN).await;
    let path = format!("/me/albums/{}", album["id"].as_str().unwrap());

    let (status, _) = setup.call(Method::PUT, &path, SAM, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let (status, _) = setup.call(Method::PUT, &path, SAM, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(setup.album_titles(SAM).await, ["OK Computer"]);

    let (status, _) = setup.call(Method::DELETE, &path, SAM, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(setup.album_titles(SAM).await, Vec::<String>::new());
    // Nobody else's library, and not the catalog, changes.
    assert_eq!(setup.album_titles(ADMIN_TOKEN).await, ["OK Computer"]);
    let (status, _) = setup.call(Method::DELETE, &path, SAM, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    // MusicBrainz was asked only for the first import.
    let imports = setup
        .musicbrainz
        .received_requests()
        .await
        .unwrap()
        .iter()
        .filter(|request| request.url.path().starts_with("/ws/2/release/"))
        .count();
    assert_eq!(imports, 1);
}

#[tokio::test]
async fn an_album_the_catalog_has_not_got_is_not_found() {
    let setup = Setup::new().await;

    let (status, body) = setup
        .call(Method::PUT, &format!("/me/albums/{UNKNOWN}"), SAM, None)
        .await;

    assert_eq!(status, StatusCode::NOT_FOUND, "{body}");
}

#[tokio::test]
async fn songs_are_those_of_the_albums_in_order() {
    let setup = Setup::new().await;
    let album = setup.import(ADMIN_TOKEN).await;

    let songs = setup.get("/me/songs", ADMIN_TOKEN).await;

    let songs = songs["items"].as_array().unwrap();
    let expected: Vec<&Value> = album["tracks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|track| &track["id"])
        .collect();
    let got: Vec<&Value> = songs.iter().map(|song| &song["id"]).collect();
    assert_eq!(got, expected);
    assert_eq!(songs[0]["album"]["title"], "OK Computer");
    assert!(songs[0]["added_at"].as_i64().unwrap() > 0);
    assert_eq!(setup.get("/me/songs", SAM).await["items"], json!([]));
}

#[tokio::test]
async fn songs_are_sent_compressed_to_clients_that_accept_it() {
    let setup = Setup::new().await;
    setup.import(ADMIN_TOKEN).await;
    let plain = setup.get("/me/songs", ADMIN_TOKEN).await;

    let request = Request::get("/api/v1/me/songs")
        .header(header::AUTHORIZATION, format!("Bearer {ADMIN_TOKEN}"))
        .header(header::ACCEPT_ENCODING, "gzip")
        .body(Body::empty())
        .unwrap();
    let (status, headers, body) = send_raw_as_is(&setup.app, request).await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(headers[header::CONTENT_ENCODING], "gzip");
    let mut json = Vec::new();
    flate2::read::GzDecoder::new(&body[..])
        .read_to_end(&mut json)
        .unwrap();
    assert!(
        body.len() < json.len() / 3,
        "{} of {}",
        body.len(),
        json.len()
    );
    assert_eq!(serde_json::from_slice::<Value>(&json).unwrap(), plain);
}

#[tokio::test]
async fn artists_are_those_of_the_albums_and_those_followed() {
    let setup = Setup::new().await;
    setup.import(ADMIN_TOKEN).await;

    let artists = setup.get("/me/artists", ADMIN_TOKEN).await;
    assert_eq!(artists["items"].as_array().unwrap().len(), 1);
    assert_eq!(artists["items"][0]["name"], "Radiohead");
    assert_eq!(artists["items"][0]["albums"], 1);
    assert_eq!(artists["items"][0]["following"], false);
    let radiohead = artists["items"][0]["id"].as_str().unwrap().to_owned();

    // Sam has no albums of theirs, but follows them.
    assert_eq!(setup.get("/me/artists", SAM).await["items"], json!([]));
    let (status, _) = setup
        .call(Method::PUT, &format!("/me/artists/{radiohead}"), SAM, None)
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let theirs = setup.get("/me/artists", SAM).await;
    assert_eq!(theirs["items"][0]["name"], "Radiohead");
    assert_eq!(theirs["items"][0]["albums"], 0);
    assert_eq!(theirs["items"][0]["following"], true);

    let (status, _) = setup
        .call(
            Method::DELETE,
            &format!("/me/artists/{radiohead}"),
            SAM,
            None,
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(setup.get("/me/artists", SAM).await["items"], json!([]));
}

#[tokio::test]
async fn an_artist_the_catalog_has_not_got_is_followed_from_musicbrainz() {
    let setup = Setup::new().await;
    Mock::given(method("GET"))
        .and(path(format!("/ws/2/artist/{RADIOHEAD}")))
        .respond_with(
            ResponseTemplate::new(200).set_body_raw(
                std::fs::read_to_string(
                    std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                        .join("tests/fixtures/art/artist_radiohead.json"),
                )
                .unwrap(),
                "application/json",
            ),
        )
        .mount(&setup.musicbrainz)
        .await;

    let (status, followed) = setup
        .call(
            Method::POST,
            "/me/artists",
            SAM,
            Some(json!({ "musicbrainz_id": RADIOHEAD })),
        )
        .await;

    assert_eq!(status, StatusCode::OK, "{followed}");
    let artists = setup.get("/me/artists", SAM).await;
    assert_eq!(artists["items"][0]["id"], followed["id"]);
    assert_eq!(artists["items"][0]["name"], "Radiohead");
    assert_eq!(artists["items"][0]["musicbrainz_id"], RADIOHEAD);
    assert_eq!(artists["items"][0]["following"], true);
    // Adding their album later finds the same artist.
    setup.import(SAM).await;
    let artists = setup.get("/me/artists", SAM).await;
    assert_eq!(artists["items"].as_array().unwrap().len(), 1);
    assert_eq!(artists["items"][0]["albums"], 1);
}

#[tokio::test]
async fn an_artists_page_says_whether_they_are_followed() {
    let setup = Setup::new().await;
    Mock::given(method("GET"))
        .and(path(format!("/ws/2/artist/{RADIOHEAD}")))
        .respond_with(
            ResponseTemplate::new(200).set_body_raw(
                std::fs::read_to_string(
                    std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                        .join("tests/fixtures/art/artist_radiohead.json"),
                )
                .unwrap(),
                "application/json",
            ),
        )
        .mount(&setup.musicbrainz)
        .await;
    Mock::given(method("GET"))
        .and(path("/ws/2/release-group"))
        .respond_with(common::recorded("release_groups_radiohead.json"))
        .mount(&setup.musicbrainz)
        .await;
    setup
        .call(
            Method::POST,
            "/me/artists",
            SAM,
            Some(json!({ "musicbrainz_id": RADIOHEAD })),
        )
        .await;

    let page = format!("/metadata/artists/{RADIOHEAD}");
    assert_eq!(setup.get(&page, SAM).await["following"], true);
    assert_eq!(setup.get(&page, ADMIN_TOKEN).await["following"], false);
}

#[tokio::test]
async fn the_music_folders_albums_are_in_everyones_library() {
    let folder = MusicFolder::new();
    folder.write_song(
        "Placeholders/Fixtures/01.wav",
        Song {
            title: Some("Night Drive"),
            artist: Some("The Placeholders"),
            album: Some("Fixtures"),
            track: Some(1),
            ..Song::default()
        },
    );
    let setup = Setup::with_music(folder).await;

    setup.scan().await;

    assert_eq!(setup.album_titles(ADMIN_TOKEN).await, ["Fixtures"]);
    assert_eq!(setup.album_titles(SAM).await, ["Fixtures"]);

    // Taken out, it stays out when the folder is scanned again.
    let id = setup.get("/me/albums", SAM).await["items"][0]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    setup
        .call(Method::DELETE, &format!("/me/albums/{id}"), SAM, None)
        .await;
    setup.scan().await;
    assert_eq!(setup.album_titles(SAM).await, Vec::<String>::new());

    // Someone new starts with it.
    let (status, _) = setup
        .call(
            Method::POST,
            "/users",
            ADMIN_TOKEN,
            Some(json!({ "username": "kim", "password": "a long password", "is_admin": false })),
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    let kim: (Vec<u8>,) = sqlx::query_as("SELECT id FROM account WHERE username = 'kim'")
        .fetch_one(&setup.state.db)
        .await
        .unwrap();
    let saved: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM library_album WHERE account_id = ?")
        .bind(kim.0)
        .fetch_one(&setup.state.db)
        .await
        .unwrap();
    assert_eq!(saved, 1);
}

#[tokio::test]
async fn upgrading_leaves_everyone_every_album_they_had() {
    // A database as it was before libraries: everyone saw every album.
    let dir = tempfile::tempdir().unwrap();
    let migrations = dir.path().join("migrations");
    std::fs::create_dir(&migrations).unwrap();
    let source = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("migrations");
    for entry in std::fs::read_dir(&source).unwrap() {
        let entry = entry.unwrap();
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.as_str() < "0012" {
            std::fs::copy(entry.path(), migrations.join(&name)).unwrap();
        }
    }
    let path = dir.path().join("modulo.db");
    let options = sqlx::sqlite::SqliteConnectOptions::new()
        .filename(&path)
        .create_if_missing(true)
        .foreign_keys(true);
    let pool = sqlx::sqlite::SqlitePoolOptions::new()
        .connect_with(options)
        .await
        .unwrap();
    sqlx::migrate::Migrator::new(migrations.as_path())
        .await
        .unwrap()
        .run(&pool)
        .await
        .unwrap();
    for (id, name) in [(1u8, "alex"), (2, "sam")] {
        sqlx::query(
            "INSERT INTO account (id, username, password_hash, is_admin, created_at)
             VALUES (?, ?, '!', 0, 0)",
        )
        .bind(vec![id; 16])
        .bind(name)
        .execute(&pool)
        .await
        .unwrap();
    }
    for (id, title) in [(10u8, "One"), (11, "Two")] {
        sqlx::query("INSERT INTO album (id, title) VALUES (?, ?)")
            .bind(vec![id; 16])
            .bind(title)
            .execute(&pool)
            .await
            .unwrap();
    }
    pool.close().await;

    let pool = modulo_server::db::open(&path).await.unwrap();

    let saved: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM library_album")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(saved, 4);
}

#[tokio::test]
async fn the_library_says_how_much_of_each_album_the_server_has_audio_for() {
    let setup = Setup::new().await;
    let album = setup.import(ADMIN_TOKEN).await;

    let listed = &setup.get("/me/albums", ADMIN_TOKEN).await["items"][0];
    assert_eq!(listed["track_count"], 12);
    assert_eq!(listed["tracks_with_audio"], 0);

    // The server comes to have audio for the first track.
    let first: uuid::Uuid = album["tracks"][0]["id"].as_str().unwrap().parse().unwrap();
    sqlx::query(
        "INSERT INTO rendition (id, track_id, provider, provider_ref, codec, lossless)
         VALUES (?, ?, 'youtube', 'youtube/first.opus', 'opus', 0)",
    )
    .bind(uuid::Uuid::now_v7())
    .bind(first)
    .execute(&setup.state.db)
    .await
    .unwrap();

    let listed = &setup.get("/me/albums", ADMIN_TOKEN).await["items"][0];
    assert_eq!(listed["track_count"], 12);
    assert_eq!(listed["tracks_with_audio"], 1);
}
