//! Radio: songs like a song, an album, an artist or a playlist.

mod common;

use std::path::{Path, PathBuf};
use std::sync::Arc;

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode};
use common::{get, post, send_raw};
use modulo_server::fetch::{
    BoxFuture, Candidate, Fetcher, Source, SourceError, StreamTarget, Wanted,
};
use modulo_server::listenbrainz::ListenBrainzApi;
use modulo_server::radio::Radio;
use modulo_server::stream::StreamResolver;
use modulo_server::{AppState, api, auth, collections};
use serde_json::{Value, json};
use sqlx::SqlitePool;
use uuid::Uuid;
use wiremock::matchers::{method, path, path_regex};
use wiremock::{Mock, MockServer, ResponseTemplate};

const RADIOHEAD: &str = "a74b1b7f-71a5-4011-9441-d0b5e4122711";
const BLUR: &str = "ba853904-ae25-4ebb-89d6-c44cfbd71bd2";
const PIXIES: &str = "b6b2bb8d-54a9-491f-9607-7b546023b433";
const VARIOUS_ARTISTS: &str = "89ad4ac3-39f7-470e-963a-56509c546377";
/// Songs in the ListenBrainz fixtures.
const HIGH_AND_DRY: &str = "1e8aad32-49a9-42de-a1df-339eb6d99806";
const ONE_FOR_THE_ROAD: &str = "42f81b9d-4b96-4480-ab22-31ab3d602d42";
const SUNDAY_SUNDAY: &str = "51b1fd9a-4ef1-4421-8b46-3799f4dff3dc";

/// A source that streams everything from `audio`, and fetches nothing.
struct Streaming {
    audio: String,
}

impl Source for Streaming {
    fn key(&self) -> &'static str {
        "youtube"
    }
    fn name(&self) -> &'static str {
        "YouTube Music"
    }
    fn can_stream(&self) -> bool {
        true
    }
    fn find<'a>(
        &'a self,
        wanted: &'a Wanted,
    ) -> BoxFuture<'a, Result<Vec<Candidate>, SourceError>> {
        Box::pin(async move {
            Ok(vec![Candidate {
                id: wanted.title.clone(),
                title: wanted.title.clone(),
                duration_ms: wanted.duration_ms,
                ..Candidate::default()
            }])
        })
    }
    fn stream<'a>(&'a self, _: &'a Candidate) -> BoxFuture<'a, Result<StreamTarget, SourceError>> {
        Box::pin(async move {
            Ok(StreamTarget {
                url: format!("{}/videoplayback", self.audio),
                expires_at: None,
            })
        })
    }
    fn fetch<'a>(
        &'a self,
        _: &'a Candidate,
        _: &'a Path,
    ) -> BoxFuture<'a, Result<PathBuf, SourceError>> {
        Box::pin(async { Err(SourceError("not in these tests".into())) })
    }
}

struct Setup {
    app: Router,
    state: AppState,
    /// MusicBrainz, with ListenBrainz under `/listenbrainz`.
    server: MockServer,
    _audio: MockServer,
    admin: Uuid,
    radiohead: Uuid,
    /// "High and Dry", on an album in the administrator's library.
    high_and_dry: Uuid,
    /// "Song 2" by Blur, on an album in the administrator's library.
    song_2: Uuid,
}

fn listenbrainz_fixture(name: &str) -> String {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/listenbrainz")
        .join(name);
    std::fs::read_to_string(&path).unwrap_or_else(|error| panic!("{}: {error}", path.display()))
}

/// ListenBrainz answering for Radiohead, as recorded.
async fn mount_listenbrainz(server: &MockServer) {
    Mock::given(method("GET"))
        .and(path(format!("/listenbrainz/1/lb-radio/artist/{RADIOHEAD}")))
        .respond_with(ResponseTemplate::new(200).set_body_raw(
            listenbrainz_fixture("lb_radio_radiohead.json"),
            "application/json",
        ))
        .mount(server)
        .await;
    Mock::given(method("GET"))
        .and(path("/listenbrainz/1/metadata/recording/"))
        .respond_with(ResponseTemplate::new(200).set_body_raw(
            listenbrainz_fixture("recording_metadata_radiohead.json"),
            "application/json",
        ))
        .mount(server)
        .await;
}

async fn setup(streaming: bool) -> Setup {
    let server = MockServer::start().await;
    let audio = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/videoplayback"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(vec![7u8; 100]))
        .mount(&audio)
        .await;
    let mut state = common::state(&server).await;
    if streaming {
        let source = Arc::new(Streaming { audio: audio.uri() });
        let fetcher = Arc::new(Fetcher::new(
            state.db.clone(),
            Arc::clone(&state.audio),
            vec![source],
        ));
        state.fetcher = Some(Arc::clone(&fetcher));
        state.streams = Arc::new(StreamResolver::new(Some(fetcher)));
    }
    let db = &state.db;
    let admin: Uuid = sqlx::query_scalar("SELECT id FROM account WHERE username = 'admin'")
        .fetch_one(db)
        .await
        .unwrap();
    let someone = auth::store::create_user(db, "sam", "!", false)
        .await
        .unwrap()
        .id;

    let radiohead = artist(db, "Radiohead", Some(RADIOHEAD), "Radiohead").await;
    let blur = artist(db, "Blur", Some(BLUR), "Blur").await;
    let pixies = artist(db, "Pixies", Some(PIXIES), "Pixies").await;
    let high_and_dry = song(db, radiohead, "High and Dry", Some(HIGH_AND_DRY), true).await;
    let song_2 = song(db, blur, "Song 2", None, true).await;
    // A Pixies song on an album only someone else has.
    let someone_elses = song(db, pixies, "Here Comes Your Man", None, true).await;
    on_album(db, admin, high_and_dry, "The Bends").await;
    on_album(db, admin, song_2, "Blur").await;
    on_album(db, someone, someone_elses, "Doolittle").await;

    Setup {
        app: api::router(state.clone()),
        state,
        server,
        _audio: audio,
        admin,
        radiohead,
        high_and_dry,
        song_2,
    }
}

async fn artist(db: &SqlitePool, name: &str, mbid: Option<&str>, sort_name: &str) -> Uuid {
    let id = Uuid::now_v7();
    sqlx::query(
        "INSERT INTO artist (id, mb_artist_id, name, sort_name, disambiguation)
         VALUES (?, ?, ?, ?, 'as the tests know them')",
    )
    .bind(id)
    .bind(mbid.map(|mbid| Uuid::parse_str(mbid).unwrap()))
    .bind(name)
    .bind(sort_name)
    .execute(db)
    .await
    .unwrap();
    id
}

/// A track by `artist`, with audio of its own if `audio`.
async fn song(
    db: &SqlitePool,
    artist: Uuid,
    title: &str,
    recording: Option<&str>,
    audio: bool,
) -> Uuid {
    let track = Uuid::now_v7();
    sqlx::query(
        "INSERT INTO track (id, mb_recording_id, title, duration_ms) VALUES (?, ?, ?, 200000)",
    )
    .bind(track)
    .bind(recording.map(|id| Uuid::parse_str(id).unwrap()))
    .bind(title)
    .execute(db)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO track_artist (track_id, position, artist_id, credited_name, join_phrase)
         SELECT ?, 0, id, name, '' FROM artist WHERE id = ?",
    )
    .bind(track)
    .bind(artist)
    .execute(db)
    .await
    .unwrap();
    if audio {
        sqlx::query(
            "INSERT INTO rendition (id, track_id, provider, provider_ref, codec, lossless)
             VALUES (?, ?, 'local', ?, 'flac', 1)",
        )
        .bind(Uuid::now_v7())
        .bind(track)
        .bind(format!("{title}.flac"))
        .execute(db)
        .await
        .unwrap();
    }
    track
}

/// Puts `track` on an album of its own, in `account`'s library.
async fn on_album(db: &SqlitePool, account: Uuid, track: Uuid, title: &str) -> Uuid {
    let album = Uuid::now_v7();
    sqlx::query("INSERT INTO album (id, title, kind) VALUES (?, ?, 'Album')")
        .bind(album)
        .bind(title)
        .execute(db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO album_track (album_id, disc, position, track_id) VALUES (?, 1, 1, ?)")
        .bind(album)
        .bind(track)
        .execute(db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO library_album (account_id, album_id, added_at) VALUES (?, ?, 0)")
        .bind(account)
        .bind(album)
        .execute(db)
        .await
        .unwrap();
    album
}

impl Setup {
    async fn station(&self, body: Value) -> Vec<Value> {
        let (status, answer) = post(&self.app, "/api/v1/radio", body).await;
        assert_eq!(status, StatusCode::OK, "{answer}");
        answer["items"].as_array().unwrap().clone()
    }

    async fn of_radiohead(&self) -> Vec<Value> {
        self.station(json!({"seed": {"kind": "artist", "id": self.radiohead}}))
            .await
    }

    async fn fetch_jobs(&self, track: Uuid) -> i64 {
        sqlx::query_scalar("SELECT COUNT(*) FROM fetch_job WHERE track_id = ?")
            .bind(track)
            .fetch_one(&self.state.db)
            .await
            .unwrap()
    }

    async fn stream(&self, uri: &str) -> StatusCode {
        let request = Request::get(uri).body(Body::empty()).unwrap();
        send_raw(&self.app, request).await.0
    }
}

fn titles(items: &[Value]) -> Vec<String> {
    items
        .iter()
        .map(|item| match item["kind"].as_str().unwrap() {
            "track" => item["track"]["title"].as_str().unwrap().to_owned(),
            _ => item["title"].as_str().unwrap().to_owned(),
        })
        .collect()
}

fn artist_of(item: &Value) -> String {
    match item["kind"].as_str().unwrap() {
        "track" => item["track"]["artists"][0]["name"]
            .as_str()
            .unwrap()
            .to_owned(),
        _ => item["artist"].as_str().unwrap().to_owned(),
    }
}

#[tokio::test]
async fn an_artist_station_mixes_listenbrainz_and_the_library() {
    let setup = setup(true).await;
    mount_listenbrainz(&setup.server).await;

    let items = setup.of_radiohead().await;
    let titles = titles(&items);

    // From ListenBrainz: the songs as known, not other takes of them.
    for wanted in [
        "High and Dry",
        "One for the Road",
        "Sunday Sunday",
        "Another Toe in the Ocean",
    ] {
        assert!(
            titles.contains(&wanted.to_owned()),
            "{wanted} in {titles:?}"
        );
    }
    for unwanted in [
        "Pyramid Song (Zeds Dead remix)",
        "Jubilee (live)",
        "Choo Choo (live at the Forum)",
    ] {
        assert!(
            !titles.contains(&unwanted.to_owned()),
            "{unwanted} in {titles:?}"
        );
    }
    // From the library: Blur is like Radiohead, as ListenBrainz said.
    assert!(titles.contains(&"Song 2".to_owned()), "{titles:?}");
    // But never what only someone else has.
    assert!(
        !titles.contains(&"Here Comes Your Man".to_owned()),
        "{titles:?}"
    );

    // A song the catalog has comes as it is there; the rest to stream,
    // with their albums.
    let high_and_dry = items
        .iter()
        .find(|item| item["kind"] == "track" && item["track"]["title"] == "High and Dry")
        .unwrap();
    assert_eq!(high_and_dry["track"]["id"], json!(setup.high_and_dry));
    let road = items
        .iter()
        .find(|item| item["title"] == "One for the Road")
        .unwrap();
    assert_eq!(road["kind"], "upcoming");
    assert_eq!(road["musicbrainz_id"], ONE_FOR_THE_ROAD);
    assert_eq!(road["artist"], "Arctic Monkeys");
    assert_eq!(road["album"]["title"], "AM");
    assert_eq!(road["album"]["catalog_id"], Value::Null);

    // Never the same artist twice running.
    let artists: Vec<String> = items.iter().map(artist_of).collect();
    assert!(
        artists.windows(2).all(|pair| pair[0] != pair[1]),
        "{artists:?}"
    );

    // Only IDs went to ListenBrainz.
    for request in setup.server.received_requests().await.unwrap() {
        if !request.url.path().starts_with("/listenbrainz") {
            continue;
        }
        let names: Vec<String> = request
            .url
            .query_pairs()
            .map(|(name, _)| name.into_owned())
            .collect();
        for name in names {
            assert!(
                [
                    "mode",
                    "max_similar_artists",
                    "max_recordings_per_artist",
                    "pop_begin",
                    "pop_end",
                    "recording_mbids",
                    "inc"
                ]
                .contains(&name.as_str()),
                "{name}"
            );
        }
    }
}

#[tokio::test]
async fn songs_queued_or_played_already_are_left_out() {
    let setup = setup(true).await;
    mount_listenbrainz(&setup.server).await;
    let items = setup
        .station(json!({
            "seed": {"kind": "artist", "musicbrainz_id": RADIOHEAD},
            "exclude": [setup.high_and_dry, ONE_FOR_THE_ROAD],
        }))
        .await;
    let first = titles(&items);
    assert!(!first.contains(&"High and Dry".to_owned()), "{first:?}");
    assert!(!first.contains(&"One for the Road".to_owned()), "{first:?}");

    // Played in the last few hours, by this account.
    modulo_server::plays::record(
        &setup.state.db,
        setup.admin,
        &[modulo_server::plays::Play {
            track_id: setup.song_2,
            played_at: now_ms() - 60_000,
            listened_ms: 120_000,
            ..Default::default()
        }],
    )
    .await
    .unwrap();
    let later = titles(&setup.of_radiohead().await);
    assert!(!later.contains(&"Song 2".to_owned()), "{later:?}");
}

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64
}

#[tokio::test]
async fn without_streaming_only_songs_with_audio_play() {
    let setup = setup(false).await;
    mount_listenbrainz(&setup.server).await;
    let items = setup.of_radiohead().await;
    assert!(!items.is_empty());
    assert!(
        items.iter().all(|item| item["kind"] == "track"),
        "{items:?}"
    );
    let titles = titles(&items);
    assert!(titles.contains(&"High and Dry".to_owned()), "{titles:?}");
}

#[tokio::test]
async fn without_listenbrainz_the_library_still_plays() {
    let setup = setup(true).await;
    Mock::given(path_regex("^/listenbrainz/"))
        .respond_with(ResponseTemplate::new(500))
        .mount(&setup.server)
        .await;
    let items = setup.of_radiohead().await;
    assert_eq!(titles(&items), ["High and Dry"]);
}

#[tokio::test]
async fn with_nothing_at_all_radio_says_why() {
    let setup = setup(true).await;
    Mock::given(path_regex("^/listenbrainz/"))
        .respond_with(ResponseTemplate::new(429).insert_header("X-RateLimit-Reset-In", "30"))
        .mount(&setup.server)
        .await;
    let (status, body) = post(
        &setup.app,
        "/api/v1/radio",
        json!({"seed": {"kind": "artist", "musicbrainz_id": PIXIES}}),
    )
    .await;
    assert_eq!(status, StatusCode::SERVICE_UNAVAILABLE, "{body}");
    assert_eq!(body["error"]["code"], "radio_unavailable");
}

#[tokio::test]
async fn a_playlist_station_is_for_those_who_can_see_it() {
    let setup = setup(true).await;
    mount_listenbrainz(&setup.server).await;
    let db = &setup.state.db;
    let owner = auth::store::create_user(db, "kim", "!", false)
        .await
        .unwrap()
        .id;
    let playlist = collections::create_playlist(db, owner, "Nineties")
        .await
        .unwrap()
        .id;
    collections::add_to_playlist(db, owner, playlist, setup.high_and_dry)
        .await
        .unwrap();

    let (status, _) = post(
        &setup.app,
        "/api/v1/radio",
        json!({"seed": {"kind": "playlist", "id": playlist}}),
    )
    .await;
    assert_eq!(status, StatusCode::NOT_FOUND);

    // Shared to listen to: enough.
    collections::share(db, owner, playlist, setup.admin, false)
        .await
        .unwrap();
    let items = setup
        .station(json!({"seed": {"kind": "playlist", "id": playlist}}))
        .await;
    assert!(titles(&items).contains(&"One for the Road".to_owned()));
}

#[tokio::test]
async fn various_artists_is_like_nothing() {
    let setup = setup(true).await;
    Mock::given(path_regex("^/listenbrainz/"))
        .respond_with(ResponseTemplate::new(500))
        .expect(0)
        .mount(&setup.server)
        .await;
    let items = setup
        .station(json!({"seed": {"kind": "artist", "musicbrainz_id": VARIOUS_ARTISTS}}))
        .await;
    assert!(items.is_empty());
}

#[tokio::test]
async fn asking_for_too_much_is_refused() {
    let setup = setup(true).await;
    for body in [
        json!({"seed": {"kind": "artist", "musicbrainz_id": RADIOHEAD}, "count": 0}),
        json!({"seed": {"kind": "artist", "musicbrainz_id": RADIOHEAD}, "count": 51}),
        json!({"seed": {"kind": "artist", "musicbrainz_id": RADIOHEAD},
               "exclude": vec![Uuid::nil(); 501]}),
    ] {
        let (status, _) = post(&setup.app, "/api/v1/radio", body).await;
        assert_eq!(status, StatusCode::BAD_REQUEST);
    }
}

#[tokio::test]
async fn a_radio_song_plays_without_musicbrainz_and_joins_no_library() {
    let setup = setup(true).await;
    mount_listenbrainz(&setup.server).await;
    Mock::given(path_regex("^/ws/2/"))
        .respond_with(ResponseTemplate::new(500))
        .expect(0)
        .mount(&setup.server)
        .await;
    let libraries_before: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM library_album")
        .fetch_one(&setup.state.db)
        .await
        .unwrap();
    setup.of_radiohead().await;

    let status = setup
        .stream(&format!("/api/v1/listen/{SUNDAY_SUNDAY}/stream?radio=true"))
        .await;
    assert_eq!(status, StatusCode::OK);
    let (_, track): (StatusCode, Value) = post(
        &setup.app,
        "/api/v1/listen",
        json!({"musicbrainz_id": SUNDAY_SUNDAY}),
    )
    .await;
    assert_eq!(track["title"], "Sunday Sunday");
    assert_eq!(track["artists"][0]["name"], "Blur");
    let track_id: Uuid = serde_json::from_value(track["id"].clone()).unwrap();

    // Blur, already in the catalog, is as the catalog knew them.
    let (sort_name, disambiguation): (String, Option<String>) =
        sqlx::query_as("SELECT sort_name, disambiguation FROM artist WHERE mb_artist_id = ?")
            .bind(Uuid::parse_str(BLUR).unwrap())
            .fetch_one(&setup.state.db)
            .await
            .unwrap();
    assert_eq!(sort_name, "Blur");
    assert_eq!(disambiguation.as_deref(), Some("as the tests know them"));

    // In no one's library, and no copy kept of a song heard on radio...
    let libraries_after: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM library_album")
        .fetch_one(&setup.state.db)
        .await
        .unwrap();
    assert_eq!(libraries_after, libraries_before);
    let (_, songs) = get(&setup.app, "/api/v1/me/songs").await;
    assert!(!titles_of_songs(&songs).contains(&"Sunday Sunday".to_owned()));
    assert_eq!(setup.fetch_jobs(track_id).await, 0);

    // ...until it is hearted.
    let request = Request::put(format!("/api/v1/favorites/{track_id}"))
        .body(Body::empty())
        .unwrap();
    let (status, _, _) = send_raw(&setup.app, request).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(setup.fetch_jobs(track_id).await, 1);
}

fn titles_of_songs(songs: &Value) -> Vec<String> {
    songs["items"]
        .as_array()
        .map(|items| {
            items
                .iter()
                .filter_map(|item| item["title"].as_str().map(str::to_owned))
                .collect()
        })
        .unwrap_or_default()
}

#[tokio::test]
async fn radio_keeps_a_copy_of_what_is_on_an_album_someone_has() {
    let setup = setup(true).await;
    let db = &setup.state.db;
    let radiohead = setup.radiohead;
    let on_no_album = song(
        db,
        radiohead,
        "Lift",
        Some("11111111-1111-4111-8111-111111111111"),
        false,
    )
    .await;
    let on_an_album = song(
        db,
        radiohead,
        "Nude",
        Some("22222222-2222-4222-8222-222222222222"),
        false,
    )
    .await;
    on_album(db, setup.admin, on_an_album, "In Rainbows").await;

    for (track, kept) in [(on_no_album, 0), (on_an_album, 1)] {
        let status = setup
            .stream(&format!("/api/v1/catalog/tracks/{track}/stream?radio=true"))
            .await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(setup.fetch_jobs(track).await, kept);
    }
    // Played other than by radio, a song is kept as ever.
    let status = setup
        .stream(&format!("/api/v1/catalog/tracks/{on_no_album}/stream"))
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(setup.fetch_jobs(on_no_album).await, 1);
}

impl Setup {
    /// Radio that asks ListenBrainz anew for every batch.
    fn asking_every_time(&mut self) {
        let api = ListenBrainzApi::new(
            &format!("{}/listenbrainz", self.server.uri()),
            "modulo-server tests",
        )
        .unwrap();
        self.state.radio =
            Arc::new(Radio::new(Some(api)).answers_fresh_for(std::time::Duration::ZERO));
        self.app = api::router(self.state.clone());
    }

    async fn asked_of_listenbrainz(&self) -> Vec<String> {
        self.server
            .received_requests()
            .await
            .unwrap()
            .into_iter()
            .filter(|request| request.url.path().contains("/lb-radio/"))
            .map(|request| request.url.query().unwrap_or_default().to_owned())
            .collect()
    }
}

#[tokio::test]
async fn each_batch_asks_listenbrainz_again_for_other_songs() {
    let mut setup = setup(true).await;
    setup.asking_every_time();
    mount_listenbrainz(&setup.server).await;
    setup.of_radiohead().await;
    setup.of_radiohead().await;
    assert_eq!(setup.asked_of_listenbrainz().await.len(), 2);
}

#[tokio::test]
async fn without_listenbrainz_the_last_answer_still_serves() {
    let mut setup = setup(true).await;
    setup.asking_every_time();
    Mock::given(method("GET"))
        .and(path(format!("/listenbrainz/1/lb-radio/artist/{RADIOHEAD}")))
        .respond_with(ResponseTemplate::new(200).set_body_raw(
            listenbrainz_fixture("lb_radio_radiohead.json"),
            "application/json",
        ))
        .up_to_n_times(1)
        .with_priority(1)
        .mount(&setup.server)
        .await;
    mount_listenbrainz(&setup.server).await;
    Mock::given(path_regex("^/listenbrainz/1/lb-radio/"))
        .respond_with(ResponseTemplate::new(503))
        .with_priority(2)
        .mount(&setup.server)
        .await;
    setup.of_radiohead().await;

    // ListenBrainz is gone; what it said last serves.
    let titles = titles(&setup.of_radiohead().await);
    assert!(titles.contains(&"Sunday Sunday".to_owned()), "{titles:?}");
}

#[tokio::test]
async fn a_long_running_station_reaches_further() {
    let setup = setup(true).await;
    mount_listenbrainz(&setup.server).await;
    setup.of_radiohead().await;
    let played: Vec<Uuid> = (0..60).map(|_| Uuid::now_v7()).collect();
    setup
        .station(json!({
            "seed": {"kind": "artist", "musicbrainz_id": BLUR},
            "exclude": played,
        }))
        .await;
    let asked = setup.asked_of_listenbrainz().await;
    assert!(asked[0].contains("mode=medium"), "{asked:?}");
    assert!(asked[1].contains("mode=hard"), "{asked:?}");
}

#[tokio::test]
async fn a_station_skipped_through_asks_again_for_other_songs() {
    let setup = setup(true).await;
    mount_listenbrainz(&setup.server).await;
    let first = setup.of_radiohead().await;
    // Everything it gave is queued now, minutes later: what ListenBrainz
    // said is used up, so it is asked again rather than kept to.
    let queued: Vec<Value> = first
        .iter()
        .flat_map(|item| {
            [
                item["musicbrainz_id"].clone(),
                item["track"]["id"].clone(),
                item["track"]["musicbrainz_id"].clone(),
            ]
        })
        .filter(|id| !id.is_null())
        .collect();
    setup
        .station(json!({
            "seed": {"kind": "artist", "id": setup.radiohead},
            "exclude": queued,
        }))
        .await;
    assert_eq!(setup.asked_of_listenbrainz().await.len(), 2);

    // But a batch asked for with most of it still to come is not.
    setup.of_radiohead().await;
    assert_eq!(setup.asked_of_listenbrainz().await.len(), 2);
}
