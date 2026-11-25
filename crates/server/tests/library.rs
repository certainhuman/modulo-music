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

/// A library of two albums from the music folder: Another, added last and
/// released first, with Bridge and Éclair by Ava, and Fixtures, with night
/// Drive and Apple by The Placeholders and the Zebra by Brook. Apple is on
/// Another too, so it is listed once, there, and with Another, as the
/// earlier album.
async fn two_albums() -> Setup {
    let folder = MusicFolder::new();
    let songs = [
        (
            "Fixtures",
            "The Placeholders",
            1,
            "night Drive",
            "The Placeholders",
        ),
        (
            "Fixtures",
            "The Placeholders",
            2,
            "Apple",
            "The Placeholders",
        ),
        ("Fixtures", "The Placeholders", 3, "the Zebra", "Brook"),
        ("Another", "Ava", 1, "Bridge", "Ava"),
        ("Another", "Ava", 2, "Éclair", "Ava"),
    ];
    for (album, album_artist, track, title, artist) in songs {
        folder.write_song(
            &format!("{album}/{track:02}.wav"),
            Song {
                title: Some(title),
                artist: Some(artist),
                album: Some(album),
                album_artist: Some(album_artist),
                track: Some(track),
                ..Song::default()
            },
        );
    }
    let setup = Setup::with_music(folder).await;
    setup.scan().await;
    for (album, added_at, released) in [("Fixtures", 100, "2000"), ("Another", 200, "1990")] {
        sqlx::query("UPDATE album SET first_release_date = ? WHERE title = ?")
            .bind(released)
            .bind(album)
            .execute(&setup.state.db)
            .await
            .unwrap();
        sqlx::query(
            "UPDATE library_album SET added_at = ?
             WHERE album_id = (SELECT id FROM album WHERE title = ?)",
        )
        .bind(added_at)
        .bind(album)
        .execute(&setup.state.db)
        .await
        .unwrap();
    }
    sqlx::query(
        "INSERT INTO album_track (album_id, disc, position, track_id)
         SELECT (SELECT id FROM album WHERE title = 'Another'), 1, 3, id
         FROM track WHERE title = 'Apple'",
    )
    .execute(&setup.state.db)
    .await
    .unwrap();
    setup
}

/// The titles of the songs on a page, or in the whole list.
fn titles(songs: &Value) -> Vec<&str> {
    songs["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|song| song["title"].as_str().unwrap())
        .collect()
}

#[tokio::test]
async fn a_page_of_songs_is_in_the_order_of_the_whole_list() {
    let setup = two_albums().await;

    let all = setup.get("/me/songs", ADMIN_TOKEN).await;
    let page = setup.get("/me/songs/page", ADMIN_TOKEN).await;

    assert_eq!(
        titles(&all),
        ["Bridge", "Éclair", "Apple", "night Drive", "the Zebra"]
    );
    assert_eq!(page["items"], all["items"]);
    assert_eq!(page["offset"], 0);
    assert_eq!(page["total"], 5);
    assert_eq!(page["library_total"], 5);
    assert_eq!(page["items"][2]["album"]["title"], "Another");
    // The same library, so the same version.
    assert_eq!(page["version"], all["version"]);
    assert_eq!(page["version"].as_str().unwrap().len(), 16);
}

#[tokio::test]
async fn songs_are_ordered_by_text_as_the_app_orders_them() {
    let setup = two_albums().await;
    let order = |order: &'static str| {
        let setup = &setup;
        async move {
            let page = setup
                .get(&format!("/me/songs/page?order={order}"), ADMIN_TOKEN)
                .await;
            titles(&page)
                .into_iter()
                .map(str::to_owned)
                .collect::<Vec<_>>()
        }
    };

    // In any case, without "The " in front, and as UTF-16 compares them:
    // É after the letters without accents.
    assert_eq!(
        order("title").await,
        ["Apple", "Bridge", "night Drive", "the Zebra", "Éclair"]
    );
    // Songs ordered alike stay in the order they were added.
    assert_eq!(
        order("artist").await,
        ["Bridge", "Éclair", "the Zebra", "Apple", "night Drive"]
    );
    assert_eq!(
        order("album").await,
        ["Bridge", "Éclair", "Apple", "night Drive", "the Zebra"]
    );
    assert_eq!(
        order("added").await,
        ["Bridge", "Éclair", "Apple", "night Drive", "the Zebra"]
    );
    let (status, _) = setup
        .call(
            Method::GET,
            "/me/songs/page?order=loudest",
            ADMIN_TOKEN,
            None,
        )
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn songs_are_ordered_by_how_often_each_person_played_them() {
    let setup = two_albums().await;
    let all = setup.get("/me/songs", ADMIN_TOKEN).await;
    let id = |title: &str| {
        all["items"]
            .as_array()
            .unwrap()
            .iter()
            .find(|song| song["title"] == title)
            .unwrap()["id"]
            .clone()
    };
    let play = |track: Value, at: i64| json!({ "track_id": track, "played_at": at, "listened_ms": 120_000 });
    let (apple, zebra, eclair) = (id("Apple"), id("the Zebra"), id("Éclair"));
    // The Zebra and Éclair twice each, Éclair last; Apple once.
    let plays = json!({ "plays": [
        play(zebra.clone(), 1_000),
        play(eclair.clone(), 2_000),
        play(apple, 3_000),
        play(zebra.clone(), 4_000),
        play(eclair.clone(), 5_000),
    ]});
    let (status, body) = setup
        .call(Method::POST, "/plays", ADMIN_TOKEN, Some(plays))
        .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    // Someone else's count for nothing here.
    let (status, body) = setup
        .call(
            Method::POST,
            "/plays",
            SAM,
            Some(json!({ "plays": [play(zebra, 6_000), play(id("Bridge"), 7_000)] })),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{body}");

    let page = setup.get("/me/songs/page?order=plays", ADMIN_TOKEN).await;
    assert_eq!(
        titles(&page),
        ["Éclair", "the Zebra", "Apple", "Bridge", "night Drive"]
    );
    let found = setup
        .get("/me/songs/page?order=plays&q=fix", ADMIN_TOKEN)
        .await;
    assert_eq!(titles(&found), ["the Zebra", "night Drive"]);
    let capabilities = setup.get("/capabilities", ADMIN_TOKEN).await;
    assert_eq!(capabilities["top_songs"], true);
}

#[tokio::test]
async fn songs_are_found_by_every_word_in_their_title_artist_or_album() {
    let setup = two_albums().await;
    let find = |words: &'static str| {
        let setup = &setup;
        async move {
            let url = reqwest::Url::parse_with_params(
                "http://modulo/me/songs/page?order=title",
                [("q", words)],
            )
            .unwrap();
            let path = format!("{}?{}", url.path(), url.query().unwrap());
            setup.get(&path, ADMIN_TOKEN).await
        }
    };

    assert_eq!(titles(&find("placeholders NIGHT").await), ["night Drive"]);
    // Letters with accents in any case too.
    assert_eq!(titles(&find("ÉCLAIR").await), ["Éclair"]);
    // Apple is listed with Another, the album it is shown with.
    assert_eq!(titles(&find("  fix ").await), ["night Drive", "the Zebra"]);
    assert_eq!(
        titles(&find("another").await),
        ["Apple", "Bridge", "Éclair"]
    );

    let nothing = find("fix ava").await;
    assert_eq!(nothing["items"], json!([]));
    assert_eq!(nothing["total"], 0);
    assert_eq!(nothing["library_total"], 5);
    // What is found does not change the library's version.
    let all = setup.get("/me/songs/page", ADMIN_TOKEN).await;
    assert_eq!(nothing["version"], all["version"]);
}

#[tokio::test]
async fn songs_come_a_page_at_a_time() {
    let setup = two_albums().await;

    let page = setup
        .get("/me/songs/page?order=title&offset=1&limit=2", ADMIN_TOKEN)
        .await;
    assert_eq!(titles(&page), ["Bridge", "night Drive"]);
    assert_eq!(page["offset"], 1);
    assert_eq!(page["total"], 5);

    let last = setup
        .get("/me/songs/page?order=title&offset=4&limit=2", ADMIN_TOKEN)
        .await;
    assert_eq!(titles(&last), ["Éclair"]);
    let past = setup.get("/me/songs/page?offset=9", ADMIN_TOKEN).await;
    assert_eq!(past["items"], json!([]));
    assert_eq!(past["total"], 5);
    // At least one song a page.
    let least = setup.get("/me/songs/page?limit=0", ADMIN_TOKEN).await;
    assert_eq!(titles(&least), ["Bridge"]);
}

#[tokio::test]
async fn the_library_version_changes_with_its_songs() {
    let setup = two_albums().await;
    let before = setup.get("/me/songs/page", ADMIN_TOKEN).await;
    assert_eq!(
        setup.get("/me/songs/page", ADMIN_TOKEN).await["version"],
        before["version"]
    );

    // Only which songs it has, in its order, counts, not what they are
    // called.
    sqlx::query("UPDATE track SET title = 'Bridges' WHERE title = 'Bridge'")
        .execute(&setup.state.db)
        .await
        .unwrap();
    let retitled = setup.get("/me/songs/page?order=title", ADMIN_TOKEN).await;
    assert_eq!(retitled["version"], before["version"]);

    let another = setup.get("/me/albums", ADMIN_TOKEN).await["items"][0]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    setup
        .call(
            Method::DELETE,
            &format!("/me/albums/{another}"),
            ADMIN_TOKEN,
            None,
        )
        .await;
    let fewer = setup.get("/me/songs/page", ADMIN_TOKEN).await;
    assert_ne!(fewer["version"], retitled["version"]);
    assert_eq!(fewer["library_total"], 3);
    assert_eq!(
        fewer["version"],
        setup.get("/me/songs", ADMIN_TOKEN).await["version"]
    );
    // Someone else's library is their own.
    assert_eq!(setup.get("/me/songs/page", SAM).await["library_total"], 5);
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
