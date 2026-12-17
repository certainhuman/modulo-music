//! Tracks' lyrics: from the music folder, or else from LRCLIB, kept once
//! found. LRCLIB's answers here are its shape with invented words.

use std::time::Duration;

use crate::support::{ALBUM, MusicFolder, Song, UNKNOWN, get, mount_album, post};
use axum::Router;
use axum::http::StatusCode;
use lofty::config::WriteOptions;
use lofty::tag::{ItemKey, Tag, TagExt, TagType};
use modulo_server::AppState;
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
    state: AppState,
    server: MockServer,
    _folder: Option<MusicFolder>,
}

impl Setup {
    /// OK Computer in the catalog; LRCLIB as mounted afterwards.
    async fn new() -> Self {
        let server = MockServer::start().await;
        mount_album(&server).await;
        let state = crate::support::state(&server).await;
        let app = modulo_server::api::router(state.clone());
        let (status, _) = post(
            &app,
            "/api/v1/catalog/albums",
            json!({ "musicbrainz_id": ALBUM }),
        )
        .await;
        assert_eq!(status, StatusCode::OK);
        Self {
            app,
            state,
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

const THREE_LINES: &str = "An invented first line\nAn invented second line\nAn invented last line";

/// A record of [`THREE_LINES`], timed as if sped up.
fn timed_early() -> Value {
    record(
        284.0,
        Some(
            "[00:07.86]An invented first line\n[00:52.00]An invented second line\n\
             [02:26.25]An invented last line",
        ),
        Some(THREE_LINES),
    )
}

/// Two records of [`THREE_LINES`], timed as most copies are: near enough
/// alike.
fn timed_as_most() -> [Value; 2] {
    [
        record(
            283.0,
            Some(
                "[00:11.68]An invented first line\n[01:10.00]An invented second line\n\
                 [03:18.01]An invented last line",
            ),
            Some(THREE_LINES),
        ),
        record(
            284.0,
            Some(
                "[00:11.61]An invented first line\n[01:09.50]An invented second line\n\
                 [03:16.64]An invented last line",
            ),
            Some(THREE_LINES),
        ),
    ]
}

#[tokio::test]
async fn a_search_takes_the_timing_most_matches_share() {
    let setup = Setup::new().await;
    Mock::given(method("GET"))
        .and(path("/lrclib/api/get"))
        .respond_with(ResponseTemplate::new(404))
        .mount(&setup.server)
        .await;
    let [usual, near] = timed_as_most();
    Mock::given(method("GET"))
        .and(path("/lrclib/api/search"))
        // The length and the words, but badly timed, is found first.
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([timed_early(), usual, near])))
        .mount(&setup.server)
        .await;
    let airbag = setup.track("Airbag").await;

    let (status, lyrics) = setup.lyrics(&airbag).await;

    assert_eq!(status, StatusCode::OK, "{lyrics}");
    assert_eq!(lyrics["lines"][0]["time_ms"], 11_680, "{lyrics}");
    assert_eq!(lyrics["lines"][2]["time_ms"], 198_010, "{lyrics}");
}

#[tokio::test]
async fn a_song_on_no_album_is_asked_for_with_the_album_it_comes_from() {
    use modulo_server::catalog::import;
    use modulo_server::musicbrainz::model::{
        Artist, ArtistCredit, Recording, RecordingRelease, RecordingReleaseGroup,
    };
    use uuid::Uuid;

    let server = MockServer::start().await;
    let state = crate::support::state(&server).await;
    let app = modulo_server::api::router(state.clone());
    // As from a search or the radio: the song, without its album.
    let recording = Recording {
        id: Uuid::from_u128(1),
        title: "Night Swim".to_owned(),
        length: Some(210_904),
        artist_credit: vec![ArtistCredit {
            name: "The Placeholders".to_owned(),
            joinphrase: String::new(),
            artist: Artist {
                id: Uuid::from_u128(2),
                name: "The Placeholders".to_owned(),
                sort_name: "Placeholders, The".to_owned(),
                disambiguation: None,
                kind: Some("Group".to_owned()),
                country: None,
                score: None,
                provisional: false,
            },
        }],
        first_release_date: None,
        releases: vec![RecordingRelease {
            title: "Invented Album".to_owned(),
            status: Some("Official".to_owned()),
            date: Some("2024-04-26".to_owned()),
            release_group: Some(RecordingReleaseGroup {
                id: Uuid::from_u128(3),
                title: Some("Invented Album".to_owned()),
                primary_type: Some("Album".to_owned()),
                secondary_types: Some(Vec::new()),
            }),
        }],
        score: None,
    };
    let track = import::import_recording(&state.db, &recording)
        .await
        .unwrap();
    Mock::given(method("GET"))
        .and(path("/lrclib/api/get"))
        .and(query_param("track_name", "Night Swim"))
        .and(query_param("artist_name", "The Placeholders"))
        .and(query_param("album_name", "Invented Album"))
        .and(query_param("duration", "211"))
        .respond_with(ResponseTemplate::new(200).set_body_json(record(
            211.0,
            Some(SYNCED),
            Some("An invented first line\nAn invented second line"),
        )))
        .expect(1)
        .mount(&server)
        .await;

    let (status, lyrics) = get(&app, &format!("/api/v1/catalog/tracks/{track}/lyrics")).await;

    assert_eq!(status, StatusCode::OK, "{lyrics}");
    assert_eq!(lyrics["lines"][1]["time_ms"], 3500);
    let searched = server
        .received_requests()
        .await
        .unwrap()
        .iter()
        .filter(|request| request.url.path() == "/lrclib/api/search")
        .count();
    assert_eq!(searched, 0);
}

/// LRCLIB's Lyricsfile for [`SYNCED`], saying when the first line's words
/// are sung.
const LYRICSFILE: &str = "version: '1.0'\nlines:\n\
    - text: An invented first line\n  start_ms: 1000\n  words:\n\
    \x20 - text: 'An '\n    start_ms: 1000\n\
    \x20 - text: 'invented '\n    start_ms: 1400\n\
    \x20 - text: 'first '\n    start_ms: 2000\n\
    \x20 - text: line\n    start_ms: 2600\n\
    - text: An invented second line\n  start_ms: 3500\n";

/// LRCLIB's answer for a track whose words' times it has.
fn worded(duration: f64) -> Value {
    let mut record = record(
        duration,
        Some(SYNCED),
        Some("An invented first line\nAn invented second line"),
    );
    record["hasWordSync"] = json!(true);
    record["lyricsfile"] = json!(LYRICSFILE);
    record
}

/// The first line of [`LYRICSFILE`], as the API gives it.
fn first_line_worded() -> Value {
    json!({
        "time_ms": 1000,
        "text": "An invented first line",
        "words": [
            { "time_ms": 1000, "text": "An " },
            { "time_ms": 1400, "text": "invented " },
            { "time_ms": 2000, "text": "first " },
            { "time_ms": 2600, "text": "line" },
        ],
    })
}

#[tokio::test]
async fn lrclib_s_word_times_are_kept_and_given_with_each_line() {
    let setup = Setup::new().await;
    Mock::given(method("GET"))
        .and(path("/lrclib/api/get"))
        .respond_with(ResponseTemplate::new(200).set_body_json(worded(284.0)))
        .expect(1)
        .mount(&setup.server)
        .await;
    let airbag = setup.track("Airbag").await;

    let (status, lyrics) = setup.lyrics(&airbag).await;

    assert_eq!(status, StatusCode::OK, "{lyrics}");
    assert_eq!(
        lyrics["lines"],
        json!([
            first_line_worded(),
            // Without word times, a line is as it always was.
            { "time_ms": 3500, "text": "An invented second line" },
        ])
    );
    // Kept, word times and all.
    let (_, again) = setup.lyrics(&airbag).await;
    assert_eq!(again, lyrics);
}

#[tokio::test]
async fn a_search_takes_a_word_timed_match_first() {
    let setup = Setup::new().await;
    Mock::given(method("GET"))
        .and(path("/lrclib/api/get"))
        .respond_with(ResponseTemplate::new(404))
        .mount(&setup.server)
        .await;
    Mock::given(method("GET"))
        .and(path("/lrclib/api/search"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([
            record(283.0, Some(SYNCED), Some("Timed by line")),
            worded(285.0),
            record(284.0, Some(SYNCED), Some("Timed by line too")),
        ])))
        .mount(&setup.server)
        .await;
    let airbag = setup.track("Airbag").await;

    let (status, lyrics) = setup.lyrics(&airbag).await;

    assert_eq!(status, StatusCode::OK, "{lyrics}");
    assert_eq!(lyrics["lines"][0], first_line_worded());
}

#[tokio::test]
async fn lyrics_kept_are_asked_for_again_once() {
    let setup = Setup::new().await;
    Mock::given(method("GET"))
        .and(path("/lrclib/api/get"))
        .respond_with(ResponseTemplate::new(200).set_body_json(record(
            284.0,
            Some(SYNCED),
            Some("An invented first line\nAn invented second line"),
        )))
        .mount(&setup.server)
        .await;
    let airbag = setup.track("Airbag").await;
    let let_down = setup.track("Let Down").await;
    for track in [&airbag, &let_down] {
        let (status, _) = setup.lyrics(track).await;
        assert_eq!(status, StatusCode::OK);
    }
    // As a server kept them before the way lyrics are chosen last changed.
    sqlx::query("UPDATE lyrics SET asked_again = 0")
        .execute(&setup.state.db)
        .await
        .unwrap();
    setup.server.reset().await;

    // Out of reach: it stops, and leaves them to ask about next time.
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(500))
        .up_to_n_times(1)
        .mount(&setup.server)
        .await;
    assert!(setup.state.lyrics.ask_again(Duration::ZERO).await.is_err());

    // LRCLIB now has Airbag's word times, and Let Down's lyrics as before.
    Mock::given(method("GET"))
        .and(path("/lrclib/api/get"))
        .and(query_param("track_name", "Airbag"))
        .respond_with(ResponseTemplate::new(200).set_body_json(worded(284.0)))
        .mount(&setup.server)
        .await;
    Mock::given(method("GET"))
        .and(path("/lrclib/api/get"))
        .and(query_param("track_name", "Let Down"))
        .respond_with(ResponseTemplate::new(200).set_body_json(record(
            299.0,
            Some(SYNCED),
            Some("An invented first line\nAn invented second line"),
        )))
        .mount(&setup.server)
        .await;
    let changed = setup.state.lyrics.ask_again(Duration::ZERO).await;
    assert_eq!(changed, Ok(1));

    let (_, lyrics) = setup.lyrics(&airbag).await;
    assert_eq!(lyrics["lines"][0], first_line_worded());
    // What was kept for Let Down stays as it was.
    let (_, lyrics) = setup.lyrics(&let_down).await;
    assert_eq!(lyrics["lines"][0]["text"], "An invented first line");
    assert_eq!(lyrics["lines"][0].get("words"), None);

    // Each is asked about once.
    let asked = setup.asked("/lrclib/api/get").await;
    assert_eq!(setup.state.lyrics.ask_again(Duration::ZERO).await, Ok(0));
    assert_eq!(setup.asked("/lrclib/api/get").await, asked);
}

#[tokio::test]
async fn lyrics_kept_timed_unlike_most_matches_are_put_right() {
    let setup = Setup::new().await;
    Mock::given(method("GET"))
        .and(path("/lrclib/api/get"))
        .respond_with(ResponseTemplate::new(404))
        .mount(&setup.server)
        .await;
    // What a search found before: for Airbag, only the badly timed copy.
    Mock::given(method("GET"))
        .and(path("/lrclib/api/search"))
        .and(query_param("track_name", "Airbag"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([timed_early()])))
        .mount(&setup.server)
        .await;
    Mock::given(method("GET"))
        .and(path("/lrclib/api/search"))
        .and(query_param("track_name", "Let Down"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([record(
            299.0,
            Some(SYNCED),
            Some("An invented first line\nAn invented second line"),
        )])))
        .mount(&setup.server)
        .await;
    let airbag = setup.track("Airbag").await;
    let let_down = setup.track("Let Down").await;
    let (_, lyrics) = setup.lyrics(&airbag).await;
    assert_eq!(lyrics["lines"][0]["time_ms"], 7_860, "{lyrics}");
    let (status, _) = setup.lyrics(&let_down).await;
    assert_eq!(status, StatusCode::OK);
    // Kept, as before this server; then asked again as it starts.
    sqlx::query("UPDATE lyrics SET asked_again = 0")
        .execute(&setup.state.db)
        .await
        .unwrap();
    setup.server.reset().await;
    Mock::given(method("GET"))
        .and(path("/lrclib/api/get"))
        .respond_with(ResponseTemplate::new(404))
        .mount(&setup.server)
        .await;
    let [usual, near] = timed_as_most();
    Mock::given(method("GET"))
        .and(path("/lrclib/api/search"))
        .and(query_param("track_name", "Airbag"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([timed_early(), usual, near])))
        .mount(&setup.server)
        .await;
    // LRCLIB no longer has Let Down's.
    Mock::given(method("GET"))
        .and(path("/lrclib/api/search"))
        .and(query_param("track_name", "Let Down"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([])))
        .mount(&setup.server)
        .await;

    assert_eq!(setup.state.lyrics.ask_again(Duration::ZERO).await, Ok(1));

    let (_, lyrics) = setup.lyrics(&airbag).await;
    assert_eq!(lyrics["lines"][0]["time_ms"], 11_680, "{lyrics}");
    // What was kept stays where LRCLIB now has nothing.
    let (status, lyrics) = setup.lyrics(&let_down).await;
    assert_eq!(status, StatusCode::OK, "{lyrics}");
    assert_eq!(lyrics["lines"][1]["time_ms"], 3_500, "{lyrics}");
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
    let state = crate::support::TestApp::on(&server)
        .admin()
        .music(&folder)
        .state()
        .await;
    state.local.as_ref().unwrap().scan().await.unwrap();
    Setup {
        app: modulo_server::api::router(state.clone()),
        state,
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
async fn an_lrc_file_s_word_times_are_given_with_its_lines() {
    let setup = with_music(|folder| {
        folder.write(
            "Placeholders/Fixtures/03 Night Drive.lrc",
            b"[00:01.00]<00:01.00>Driving <00:01.60>at <00:02.05>night\n[00:04.00]Then home\n",
        );
    })
    .await;
    let night = setup.track("Night Drive").await;

    let (status, lyrics) = setup.lyrics(&night).await;

    assert_eq!(status, StatusCode::OK, "{lyrics}");
    assert_eq!(
        lyrics["lines"],
        json!([
            {
                "time_ms": 1000,
                "text": "Driving at night",
                "words": [
                    { "time_ms": 1000, "text": "Driving " },
                    { "time_ms": 1600, "text": "at " },
                    { "time_ms": 2050, "text": "night" },
                ],
            },
            { "time_ms": 4000, "text": "Then home" },
        ])
    );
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
