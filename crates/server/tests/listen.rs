//! Playing songs straight from a search.

mod common;

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode};
use common::{
    ALBUM, RECORDING, UNKNOWN, get, mount_album, mount_recording, not_found, post, recorded,
    send_raw,
};
use modulo_server::fetch::{
    BoxFuture, Candidate, Fetcher, Source, SourceError, StreamTarget, Wanted,
};
use modulo_server::stream::StreamResolver;
use modulo_server::{AppState, api};
use serde_json::{Value, json};
use wiremock::matchers::{method, path, path_regex};
use wiremock::{Mock, MockServer, ResponseTemplate};

/// "Paranoid Android" on OK Computer, as the album fixtures list it.
const PARANOID_ANDROID: &str = "9f9cf187-d6f9-437f-9d98-d59cdbd52757";

/// A source that finds everything, unless told otherwise, and streams it
/// from `audio`.
struct Streaming {
    audio: String,
    streamed: Mutex<Vec<String>>,
    matches: AtomicBool,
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
            if !self.matches.load(Ordering::SeqCst) {
                return Ok(Vec::new());
            }
            Ok(vec![Candidate {
                id: wanted.title.clone(),
                title: wanted.title.clone(),
                duration_ms: wanted.duration_ms,
                ..Candidate::default()
            }])
        })
    }
    fn stream<'a>(
        &'a self,
        candidate: &'a Candidate,
    ) -> BoxFuture<'a, Result<StreamTarget, SourceError>> {
        Box::pin(async move {
            self.streamed.lock().unwrap().push(candidate.id.clone());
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
    musicbrainz: MockServer,
    source: Arc<Streaming>,
    _audio: MockServer,
}

/// A server that can stream, with a stand-in MusicBrainz that serves the
/// track search and the OK Computer fixtures.
async fn setup() -> Setup {
    let musicbrainz = MockServer::start().await;
    mount_album(&musicbrainz).await;
    Mock::given(path("/ws/2/recording"))
        .respond_with(recorded("search_tracks.json"))
        .mount(&musicbrainz)
        .await;
    let audio = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/videoplayback"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(vec![7u8; 100]))
        .mount(&audio)
        .await;
    let mut state = common::state(&musicbrainz).await;
    let source = Arc::new(Streaming {
        audio: audio.uri(),
        streamed: Mutex::new(Vec::new()),
        matches: AtomicBool::new(true),
    });
    let fetcher = Arc::new(Fetcher::new(
        state.db.clone(),
        Arc::clone(&state.audio),
        vec![source.clone()],
    ));
    state.fetcher = Some(Arc::clone(&fetcher));
    state.streams = Arc::new(StreamResolver::new(Some(fetcher)));
    Setup {
        app: api::router(state.clone()),
        state,
        musicbrainz,
        source,
        _audio: audio,
    }
}

impl Setup {
    async fn search(&self) -> Vec<Value> {
        let (status, body) = get(&self.app, "/api/v1/metadata/tracks?q=paranoid%20android").await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["items"].as_array().unwrap().clone()
    }

    fn streamed(&self) -> usize {
        self.source.streamed.lock().unwrap().len()
    }

    async fn wait_for_streamed(&self, count: usize) {
        for _ in 0..200 {
            if self.streamed() >= count {
                return;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        panic!("only {} of {count} got ready", self.streamed());
    }
}

#[tokio::test]
async fn the_top_songs_of_a_search_are_got_ready_to_stream() {
    let setup = setup().await;

    let found = setup.search().await;

    // Up to three: the recorded search has fewer songs once versions from
    // the same album are folded together.
    let ready = found.len().min(3);
    assert!(ready >= 2, "{found:?}");
    setup.wait_for_streamed(ready).await;
    tokio::time::sleep(Duration::from_millis(50)).await;
    assert_eq!(setup.streamed(), ready);
}

#[tokio::test]
async fn a_song_from_a_search_is_added_and_plays_without_asking_musicbrainz_again() {
    let setup = setup().await;
    let found = setup.search().await;
    let ready = found.len().min(3);
    setup.wait_for_streamed(ready).await;
    let first = found[0]["musicbrainz_id"].as_str().unwrap();
    // Asking MusicBrainz about the recording would be a wasted second.
    Mock::given(path_regex("^/ws/2/recording/.+"))
        .respond_with(ResponseTemplate::new(500))
        .expect(0)
        .mount(&setup.musicbrainz)
        .await;

    let (status, track) = post(
        &setup.app,
        "/api/v1/listen",
        json!({ "musicbrainz_id": first }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{track}");
    assert_eq!(track["musicbrainz_id"], first);
    assert_eq!(track["title"], found[0]["title"]);
    assert_eq!(track["renditions"], json!([]));

    // A song on its own: no album was added.
    let (_, albums) = get(&setup.app, "/api/v1/catalog/albums").await;
    assert_eq!(albums["items"], json!([]));

    // It streams with what was got ready, without looking it up again.
    let request = Request::get(format!("/api/v1/listen/{first}/stream"))
        .body(Body::empty())
        .unwrap();
    let (status, headers, body) = send_raw(&setup.app, request).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(headers["x-modulo-streamed"], "true");
    assert_eq!(body.len(), 100);
    assert_eq!(setup.streamed(), ready);

    // Asking again finds the same track.
    let (_, again) = post(
        &setup.app,
        "/api/v1/listen",
        json!({ "musicbrainz_id": first }),
    )
    .await;
    assert_eq!(again["id"], track["id"]);
}

#[tokio::test]
async fn a_song_not_from_a_search_is_looked_up_first() {
    let setup = setup().await;
    mount_recording(&setup.musicbrainz).await;

    let (status, track) = post(
        &setup.app,
        "/api/v1/listen",
        json!({ "musicbrainz_id": RECORDING }),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{track}");
    assert_eq!(track["musicbrainz_id"], RECORDING);
}

#[tokio::test]
async fn the_rest_of_the_album_comes_next() {
    let setup = setup().await;

    let (status, body) = get(
        &setup.app,
        &format!("/api/v1/listen/{PARANOID_ANDROID}/next?album={ALBUM}"),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{body}");
    let items = body["items"].as_array().unwrap();
    assert_eq!(items.len(), 10);
    assert_eq!(items[0]["title"], "Subterranean Homesick Alien");
    assert_eq!(items[0]["artist"], "Radiohead");
    assert_eq!(
        items[0]["artists"][0]["musicbrainz_id"],
        "a74b1b7f-71a5-4011-9441-d0b5e4122711"
    );
    assert!(items[0]["duration_ms"].as_u64().unwrap() > 0);
    // The next song is got ready, and nothing was added to the catalog.
    setup.wait_for_streamed(1).await;
    let (_, albums) = get(&setup.app, "/api/v1/catalog/albums").await;
    assert_eq!(albums["items"], json!([]));

    // Each is added as a song once it plays, from what the album list said.
    let next = items[0]["musicbrainz_id"].as_str().unwrap();
    let request = Request::get(format!("/api/v1/listen/{next}/stream"))
        .body(Body::empty())
        .unwrap();
    let (status, _, _) = send_raw(&setup.app, request).await;
    assert_eq!(status, StatusCode::OK);
    let added: u32 = sqlx::query_scalar("SELECT COUNT(*) FROM track")
        .fetch_one(&setup.state.db)
        .await
        .unwrap();
    assert_eq!(added, 1);
}

async fn track_count(setup: &Setup) -> u32 {
    sqlx::query_scalar("SELECT COUNT(*) FROM track")
        .fetch_one(&setup.state.db)
        .await
        .unwrap()
}

/// Requests MusicBrainz has had for album editions and track lists.
async fn release_requests(setup: &Setup) -> usize {
    setup
        .musicbrainz
        .received_requests()
        .await
        .unwrap()
        .iter()
        .filter(|request| request.url.path().starts_with("/ws/2/release"))
        .count()
}

#[tokio::test]
async fn an_album_can_be_looked_at_without_adding_it() {
    let setup = setup().await;

    let (status, album) = get(&setup.app, &format!("/api/v1/metadata/albums/{ALBUM}")).await;

    assert_eq!(status, StatusCode::OK, "{album}");
    assert_eq!(album["musicbrainz_id"], ALBUM);
    assert_eq!(album["title"], "OK Computer");
    assert_eq!(album["artist"], "Radiohead");
    assert_eq!(album["kind"], "Album");
    assert_eq!(album["first_release_date"], "1997-05-21");
    assert_eq!(album["catalog_id"], Value::Null);
    let tracks = album["tracks"].as_array().unwrap();
    assert_eq!(tracks.len(), 12);
    assert_eq!(tracks[0]["title"], "Airbag");
    assert_eq!(tracks[1]["musicbrainz_id"], PARANOID_ANDROID);
    assert_eq!(tracks[1]["artist"], "Radiohead");
    assert_eq!(
        (&tracks[1]["disc"], &tracks[1]["position"]),
        (&json!(1), &json!(2))
    );
    assert!(tracks[1]["duration_ms"].as_u64().unwrap() > 0);
    // Nothing was added, and the first track is got ready to stream.
    let (_, albums) = get(&setup.app, "/api/v1/catalog/albums").await;
    assert_eq!(albums["items"], json!([]));
    assert_eq!(track_count(&setup).await, 0);
    setup.wait_for_streamed(1).await;
}

#[tokio::test]
async fn a_track_of_an_album_looked_at_plays_without_asking_musicbrainz_again() {
    let setup = setup().await;
    get(&setup.app, &format!("/api/v1/metadata/albums/{ALBUM}")).await;
    let asked = release_requests(&setup).await;
    Mock::given(path_regex("^/ws/2/recording/.+"))
        .respond_with(ResponseTemplate::new(500))
        .expect(0)
        .mount(&setup.musicbrainz)
        .await;

    let request = Request::get(format!("/api/v1/listen/{PARANOID_ANDROID}/stream"))
        .body(Body::empty())
        .unwrap();
    let (status, _, _) = send_raw(&setup.app, request).await;
    let (_, again) = get(&setup.app, &format!("/api/v1/metadata/albums/{ALBUM}")).await;
    let (_, next) = get(
        &setup.app,
        &format!("/api/v1/listen/{PARANOID_ANDROID}/next?album={ALBUM}"),
    )
    .await;

    assert_eq!(status, StatusCode::OK);
    // Added as a song on its own, not with its album.
    assert_eq!(track_count(&setup).await, 1);
    assert_eq!(again["catalog_id"], Value::Null);
    // Looking again, and what comes next, use the edition already found.
    assert_eq!(again["tracks"].as_array().unwrap().len(), 12);
    assert_eq!(next["items"].as_array().unwrap().len(), 10);
    assert_eq!(release_requests(&setup).await, asked);
}

#[tokio::test]
async fn an_album_already_added_says_where_it_is() {
    let setup = setup().await;
    let (status, added) = post(
        &setup.app,
        "/api/v1/catalog/albums",
        json!({ "musicbrainz_id": ALBUM }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{added}");

    let (_, album) = get(&setup.app, &format!("/api/v1/metadata/albums/{ALBUM}")).await;

    assert_eq!(album["catalog_id"], added["id"]);
}

#[tokio::test]
async fn an_album_musicbrainz_does_not_have_is_not_found() {
    let setup = setup().await;
    Mock::given(path("/ws/2/release"))
        .respond_with(not_found())
        .with_priority(1)
        .mount(&setup.musicbrainz)
        .await;

    let (status, body) = get(&setup.app, &format!("/api/v1/metadata/albums/{UNKNOWN}")).await;

    assert_eq!(status, StatusCode::NOT_FOUND, "{body}");
    assert_eq!(body["error"]["code"], "musicbrainz_not_found");
}

#[tokio::test]
async fn a_song_is_checked_before_it_plays_without_adding_it() {
    let setup = setup().await;
    let found = setup.search().await;
    let first = found[0]["musicbrainz_id"].as_str().unwrap();
    setup.wait_for_streamed(found.len().min(3)).await;
    let looked_up = setup.streamed();

    let request = Request::get(format!("/api/v1/listen/{first}/ready"))
        .body(Body::empty())
        .unwrap();
    let (status, _, _) = send_raw(&setup.app, request).await;

    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(track_count(&setup).await, 0);
    // What the check found is what plays: no second lookup.
    let request = Request::get(format!("/api/v1/listen/{first}/stream"))
        .body(Body::empty())
        .unwrap();
    let (status, _, _) = send_raw(&setup.app, request).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(setup.streamed(), looked_up);
}

#[tokio::test]
async fn a_song_nothing_matches_says_why_before_it_plays() {
    let setup = setup().await;
    setup.source.matches.store(false, Ordering::SeqCst);
    let found = setup.search().await;
    let first = found[0]["musicbrainz_id"].as_str().unwrap();

    let (status, body) = get(&setup.app, &format!("/api/v1/listen/{first}/ready")).await;

    assert_eq!(status, StatusCode::SERVICE_UNAVAILABLE, "{body}");
    assert_eq!(body["error"]["code"], "stream_failed");
    assert_eq!(
        body["error"]["message"],
        "Nothing on YouTube Music matches this track."
    );
    assert_eq!(track_count(&setup).await, 0);
}

#[tokio::test]
async fn without_streaming_a_song_without_audio_is_not_ready() {
    let musicbrainz = MockServer::start().await;
    let plain = api::router(common::state(&musicbrainz).await);

    let (status, body) = get(&plain, &format!("/api/v1/listen/{RECORDING}/ready")).await;

    assert_eq!(status, StatusCode::NOT_FOUND, "{body}");
    assert_eq!(body["error"]["code"], "no_audio");
}

#[tokio::test]
async fn the_server_says_whether_it_can_stream() {
    let setup = setup().await;
    let (_, can) = get(&setup.app, "/api/v1/capabilities").await;
    assert_eq!(
        can,
        json!({
            "streaming": true,
            "upgrades": false,
            "song_pages": true,
            "top_songs": true,
            "play_details": true,
            "imports": true,
            "listening": true,
            "years": true,
        })
    );

    let musicbrainz = MockServer::start().await;
    let plain = api::router(common::state(&musicbrainz).await);
    let (_, cannot) = get(&plain, "/api/v1/capabilities").await;
    assert_eq!(
        cannot,
        json!({
            "streaming": false,
            "upgrades": false,
            "song_pages": true,
            "top_songs": true,
            "play_details": true,
            "imports": true,
            "listening": true,
            "years": true,
        })
    );
}
