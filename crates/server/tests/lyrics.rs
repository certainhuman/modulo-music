//! Tracks' lyrics: from the music folder, or else from LRCLIB, kept once
//! found. LRCLIB's answers here are its shape with invented words.

mod common;

use axum::Router;
use axum::http::StatusCode;
use common::{ALBUM, MusicFolder, Song, UNKNOWN, get, mount_album, post};
use lofty::config::WriteOptions;
use lofty::tag::{ItemKey, Tag, TagExt, TagType};
use serde_json::{Value, json};
use wiremock::matchers::{method, path, query_param};
use wiremock::{Mock, MockServer, ResponseTemplate};

const SYNCED: &str = "[00:01.00]An invented first line\n[00:03.50]An invented second line";

/// LRCLIB's answer for a track, with invented lyrics.
fn record(duration: f64, synced: Option<&str>, plain: Option<&str>) -> Value {
    json!({
        "id": 1,
        "trackName": "Airbag",
        "artistName": "Radiohead",
        "albumName": "OK Computer",
        "duration": duration,
        "instrumental": false,
        "plainLyrics": plain,
        "syncedLyrics": synced,
    })
}

struct Setup {
    app: Router,
    server: MockServer,
    _folder: Option<MusicFolder>,
}

impl Setup {
    /// OK Computer in the catalog; LRCLIB as mounted afterwards.
    async fn new() -> Self {
        let server = MockServer::start().await;
        mount_album(&server).await;
        let app = modulo_server::api::router(common::state(&server).await);
        let (status, _) = post(
            &app,
            "/api/v1/catalog/albums",
            json!({ "musicbrainz_id": ALBUM }),
        )
        .await;
        assert_eq!(status, StatusCode::OK);
        Self {
            app,
            server,
            _folder: None,
        }
    }

    async fn track(&self, title: &str) -> String {
        let (_, albums) = get(&self.app, "/api/v1/catalog/albums").await;
        for album in albums["items"].as_array().unwrap() {
            let id = album["id"].as_str().unwrap();
            let (_, detail) = get(&self.app, &format!("/api/v1/catalog/albums/{id}")).await;
            for track in detail["tracks"].as_array().unwrap() {
                if track["title"] == title {
                    return track["id"].as_str().unwrap().to_owned();
                }
            }
        }
        panic!("no track called {title}");
    }

    async fn lyrics(&self, track: &str) -> (StatusCode, Value) {
        get(&self.app, &format!("/api/v1/catalog/tracks/{track}/lyrics")).await
    }

    async fn asked(&self, path: &str) -> usize {
        self.server
            .received_requests()
            .await
            .unwrap()
            .iter()
            .filter(|request| request.url.path() == path)
            .count()
    }
}

#[tokio::test]
async fn lyrics_are_asked_for_by_title_artist_album_and_length_and_kept() {
    let setup = Setup::new().await;
    Mock::given(method("GET"))
        .and(path("/lrclib/api/get"))
        .and(query_param("track_name", "Airbag"))
        .and(query_param("artist_name", "Radiohead"))
        .and(query_param("album_name", "OK Computer"))
        .and(query_param("duration", "284"))
        .respond_with(ResponseTemplate::new(200).set_body_json(record(
            284.0,
            Some(SYNCED),
            Some("An invented first line\nAn invented second line"),
        )))
        .expect(1)
        .mount(&setup.server)
        .await;
    let airbag = setup.track("Airbag").await;

    let (status, lyrics) = setup.lyrics(&airbag).await;

    assert_eq!(status, StatusCode::OK, "{lyrics}");
    assert_eq!(
        lyrics["lines"],
        json!([
            { "time_ms": 1000, "text": "An invented first line" },
            { "time_ms": 3500, "text": "An invented second line" },
        ])
    );
    assert_eq!(
        lyrics["plain"],
        "An invented first line\nAn invented second line"
    );
    assert_eq!(lyrics["instrumental"], false);
    assert_eq!(lyrics["source"], "lrclib");

    // Kept: asked again, the same, without asking LRCLIB.
    let (_, again) = setup.lyrics(&airbag).await;
    assert_eq!(again, lyrics);
}

#[tokio::test]
async fn failing_that_a_search_finds_a_match_of_about_the_same_length() {
    let setup = Setup::new().await;
    Mock::given(method("GET"))
        .and(path("/lrclib/api/get"))
        .respond_with(ResponseTemplate::new(404).set_body_json(json!({
            "code": 404, "name": "TrackNotFound", "message": "Failed to find specified track"
        })))
        .mount(&setup.server)
        .await;
    Mock::given(method("GET"))
        .and(path("/lrclib/api/search"))
        .and(query_param("track_name", "Airbag"))
        .and(query_param("artist_name", "Radiohead"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([
            // A live version, much longer.
            record(330.0, Some("[00:01.00]Too long"), Some("Too long")),
            // About right, but only plain.
            record(285.0, None, Some("Plain, about right")),
            // About right, and timed: the one taken.
            record(283.0, Some(SYNCED), Some("Timed, about right")),
        ])))
        .mount(&setup.server)
        .await;
    let airbag = setup.track("Airbag").await;

    let (status, lyrics) = setup.lyrics(&airbag).await;

    assert_eq!(status, StatusCode::OK, "{lyrics}");
    assert_eq!(lyrics["lines"][0]["text"], "An invented first line");
    assert_eq!(lyrics["plain"], "Timed, about right");
}

#[tokio::test]
async fn none_found_is_not_found_and_not_asked_about_again_for_a_while() {
    let setup = Setup::new().await;
    Mock::given(method("GET"))
        .and(path("/lrclib/api/get"))
        .respond_with(ResponseTemplate::new(404))
        .mount(&setup.server)
        .await;
    Mock::given(method("GET"))
        .and(path("/lrclib/api/search"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([])))
        .mount(&setup.server)
        .await;
    let airbag = setup.track("Airbag").await;

    let (status, body) = setup.lyrics(&airbag).await;
    assert_eq!(status, StatusCode::NOT_FOUND, "{body}");
    assert_eq!(body["error"]["code"], "no_lyrics");

    let (status, _) = setup.lyrics(&airbag).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    assert_eq!(setup.asked("/lrclib/api/get").await, 1);
    assert_eq!(setup.asked("/lrclib/api/search").await, 1);
}

#[tokio::test]
async fn an_instrumental_says_so() {
    let setup = Setup::new().await;
    Mock::given(method("GET"))
        .and(path("/lrclib/api/get"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "duration": 117.0, "instrumental": true,
            "plainLyrics": null, "syncedLyrics": null,
        })))
        .mount(&setup.server)
        .await;
    let fitter = setup.track("Fitter Happier").await;

    let (status, lyrics) = setup.lyrics(&fitter).await;

    assert_eq!(status, StatusCode::OK, "{lyrics}");
    assert_eq!(lyrics["instrumental"], true);
    assert_eq!(lyrics["lines"], Value::Null);
    assert_eq!(lyrics["plain"], Value::Null);
}

#[tokio::test]
async fn lrclib_out_of_reach_says_why_and_is_not_asked_again_at_once() {
    let setup = Setup::new().await;
    Mock::given(method("GET"))
        .and(path("/lrclib/api/get"))
        .respond_with(ResponseTemplate::new(503))
        .mount(&setup.server)
        .await;
    let airbag = setup.track("Airbag").await;

    let (status, body) = setup.lyrics(&airbag).await;
    assert_eq!(status, StatusCode::SERVICE_UNAVAILABLE, "{body}");
    assert_eq!(body["error"]["code"], "lyrics_unavailable");
    assert!(
        body["error"]["message"]
            .as_str()
            .unwrap()
            .contains("LRCLIB answered 503"),
        "{body}"
    );

    let (status, _) = setup.lyrics(&airbag).await;
    assert_eq!(status, StatusCode::SERVICE_UNAVAILABLE);
    assert_eq!(setup.asked("/lrclib/api/get").await, 1);
}

#[tokio::test]
async fn a_track_the_catalog_has_not_got_is_not_found() {
    let setup = Setup::new().await;

    let (status, body) = setup.lyrics(UNKNOWN).await;

    assert_eq!(status, StatusCode::NOT_FOUND, "{body}");
    assert_eq!(body["error"]["code"], "not_found");
}

/// A music folder with one song, "Night Drive", and a server over it.
async fn with_music(prepare: impl FnOnce(&MusicFolder)) -> Setup {
    let folder = MusicFolder::new();
    folder.write_song(
        "Placeholders/Fixtures/03 Night Drive.wav",
        Song {
            title: Some("Night Drive"),
            artist: Some("The Placeholders"),
            album: Some("Fixtures"),
            track: Some(3),
            ..Song::default()
        },
    );
    prepare(&folder);
    let server = MockServer::start().await;
    let state = common::state_with_music(&server, &folder).await;
    state.local.as_ref().unwrap().scan().await.unwrap();
    Setup {
        app: modulo_server::api::router(state),
        server,
        _folder: Some(folder),
    }
}

#[tokio::test]
async fn an_lrc_file_beside_a_song_comes_first() {
    let setup = with_music(|folder| {
        folder.write(
            "Placeholders/Fixtures/03 Night Drive.lrc",
            format!("[ar:The Placeholders]\n{SYNCED}\n").as_bytes(),
        );
    })
    .await;
    let night = setup.track("Night Drive").await;

    let (status, lyrics) = setup.lyrics(&night).await;

    assert_eq!(status, StatusCode::OK, "{lyrics}");
    assert_eq!(lyrics["source"], "file");
    assert_eq!(lyrics["lines"][1]["time_ms"], 3500);
    assert_eq!(setup.asked("/lrclib/api/get").await, 0);
    assert_eq!(setup.asked("/lrclib/api/search").await, 0);
}

#[tokio::test]
async fn lyrics_in_a_songs_tags_come_next() {
    let setup = with_music(|folder| {
        let path = folder.path("Placeholders/Fixtures/03 Night Drive.wav");
        let mut tag = Tag::new(TagType::Id3v2);
        tag.insert_text(ItemKey::TrackTitle, "Night Drive".to_owned());
        tag.insert_text(ItemKey::TrackArtist, "The Placeholders".to_owned());
        tag.insert_text(ItemKey::AlbumTitle, "Fixtures".to_owned());
        tag.insert_text(ItemKey::TrackNumber, "3".to_owned());
        tag.insert_text(
            ItemKey::UnsyncLyrics,
            "Words written into the file\nAnd more of them".to_owned(),
        );
        tag.save_to_path(&path, WriteOptions::default()).unwrap();
    })
    .await;
    let night = setup.track("Night Drive").await;

    let (status, lyrics) = setup.lyrics(&night).await;

    assert_eq!(status, StatusCode::OK, "{lyrics}");
    assert_eq!(lyrics["source"], "tags");
    assert_eq!(lyrics["lines"], Value::Null);
    assert_eq!(
        lyrics["plain"],
        "Words written into the file\nAnd more of them"
    );
    assert_eq!(setup.asked("/lrclib/api/get").await, 0);
}
