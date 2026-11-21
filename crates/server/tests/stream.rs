//! Streaming tracks the server has no audio for, straight from a source.

mod common;

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use axum::Router;
use axum::body::Body;
use axum::body::Bytes;
use axum::http::{HeaderMap, Request, StatusCode, header};
use common::{ALBUM, audio_fixture, mount_album, post, send_raw};
use modulo_core::levels::Levels;
use modulo_server::fetch::{
    BoxFuture, Candidate, Fetcher, Source, SourceError, StreamTarget, Wanted,
};
use modulo_server::source_levels::SourceLevels;
use modulo_server::storage::AudioStore;
use modulo_server::stream::StreamResolver;
use modulo_server::{AppState, api};
use serde_json::json;
use wiremock::matchers::{header as has_header, method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

/// The audio the made-up source streams.
fn audio() -> Vec<u8> {
    (0..5000u32).map(|n| (n % 251) as u8).collect()
}

/// A source that finds every track, streams it from `audio_server`, and
/// fetches it as a short Opus file.
struct Streaming {
    audio_server: String,
    searched: Mutex<Vec<String>>,
    streamed: Mutex<Vec<String>>,
    fetched: Mutex<Vec<String>>,
    /// The addresses it was told were refused.
    refused: Mutex<Vec<String>>,
    /// Whether anything it has matches what is looked for.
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
            self.searched.lock().unwrap().push(wanted.title.clone());
            if !self.matches.load(Ordering::SeqCst) {
                return Ok(Vec::new());
            }
            Ok(vec![Candidate {
                id: format!("video-{}", wanted.title.len()),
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
                url: format!("{}/videoplayback?id={}", self.audio_server, candidate.id),
                expires_at: None,
            })
        })
    }
    fn refused(&self, _candidate: &Candidate, target: &StreamTarget) {
        self.refused.lock().unwrap().push(target.url.clone());
    }
    fn fetch<'a>(
        &'a self,
        candidate: &'a Candidate,
        into: &'a Path,
    ) -> BoxFuture<'a, Result<PathBuf, SourceError>> {
        Box::pin(async move {
            self.fetched.lock().unwrap().push(candidate.id.clone());
            let file = into.join("audio.opus");
            std::fs::copy(audio_fixture("opus.opus"), &file).unwrap();
            Ok(file)
        })
    }
}

struct Setup {
    app: Router,
    state: AppState,
    fetcher: Arc<Fetcher>,
    source: Arc<Streaming>,
    audio_server: MockServer,
    airbag: String,
    _audio_folder: tempfile::TempDir,
    _musicbrainz: MockServer,
}

async fn mount_audio(server: &MockServer) {
    let audio = audio();
    Mock::given(method("GET"))
        .and(path("/videoplayback"))
        .and(has_header("range", "bytes=1000-"))
        .respond_with(
            ResponseTemplate::new(206)
                .insert_header("content-type", "audio/webm")
                .insert_header("content-range", "bytes 1000-4999/5000")
                .insert_header("accept-ranges", "bytes")
                .set_body_bytes(audio[1000..].to_vec()),
        )
        .with_priority(2)
        .mount(server)
        .await;
    Mock::given(method("GET"))
        .and(path("/videoplayback"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("content-type", "audio/webm")
                .insert_header("accept-ranges", "bytes")
                .set_body_bytes(audio),
        )
        .with_priority(5)
        .mount(server)
        .await;
}

/// OK Computer in the catalog, with no audio, and a source that streams.
async fn setup() -> Setup {
    let musicbrainz = MockServer::start().await;
    mount_album(&musicbrainz).await;
    let audio_server = MockServer::start().await;
    let audio_folder = tempfile::tempdir().unwrap();
    let mut state = common::state(&musicbrainz).await;
    state.audio = Arc::new(AudioStore::new(audio_folder.path().to_owned()));
    let source = Arc::new(Streaming {
        audio_server: audio_server.uri(),
        searched: Mutex::new(Vec::new()),
        streamed: Mutex::new(Vec::new()),
        fetched: Mutex::new(Vec::new()),
        refused: Mutex::new(Vec::new()),
        matches: AtomicBool::new(true),
    });
    let fetcher = Arc::new(Fetcher::new(
        state.db.clone(),
        Arc::clone(&state.audio),
        vec![source.clone()],
    ));
    state.fetcher = Some(Arc::clone(&fetcher));
    state.streams = Arc::new(StreamResolver::new(Some(Arc::clone(&fetcher))));
    let app = api::router(state.clone());
    let (_, album) = post(
        &app,
        "/api/v1/catalog/albums",
        json!({ "musicbrainz_id": ALBUM }),
    )
    .await;
    Setup {
        airbag: album["tracks"][0]["id"].as_str().unwrap().to_owned(),
        app,
        state,
        fetcher,
        source,
        audio_server,
        _audio_folder: audio_folder,
        _musicbrainz: musicbrainz,
    }
}

impl Setup {
    async fn levels(&self) -> (StatusCode, HeaderMap, Bytes) {
        let request = Request::get(format!("/api/v1/catalog/tracks/{}/levels", self.airbag));
        send_raw(&self.app, request.body(Body::empty()).unwrap()).await
    }

    /// Asks for the levels until they come, for up to ten seconds.
    async fn levels_once_ready(&self) -> (StatusCode, HeaderMap, Bytes) {
        for _ in 0..100 {
            let answer = self.levels().await;
            if answer.0 != StatusCode::NOT_FOUND {
                return answer;
            }
            tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        }
        self.levels().await
    }

    async fn stream(&self, range: Option<&str>) -> (StatusCode, HeaderMap, Bytes) {
        let mut request = Request::get(format!("/api/v1/catalog/tracks/{}/stream", self.airbag));
        if let Some(range) = range {
            request = request.header(header::RANGE, range);
        }
        send_raw(&self.app, request.body(Body::empty()).unwrap()).await
    }
}

#[tokio::test]
async fn a_track_without_audio_streams_from_the_source() {
    let setup = setup().await;
    mount_audio(&setup.audio_server).await;

    let (status, headers, body) = setup.stream(None).await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(body, audio());
    assert_eq!(headers["x-modulo-streamed"], "true");
    assert_eq!(headers[header::CONTENT_TYPE], "audio/webm");
    assert_eq!(headers[header::ACCEPT_RANGES], "bytes");
}

#[tokio::test]
async fn seeking_asks_the_source_for_part_of_it() {
    let setup = setup().await;
    mount_audio(&setup.audio_server).await;

    let (status, headers, body) = setup.stream(Some("bytes=1000-")).await;

    assert_eq!(status, StatusCode::PARTIAL_CONTENT);
    assert_eq!(headers[header::CONTENT_RANGE], "bytes 1000-4999/5000");
    assert_eq!(body, audio()[1000..]);
}

#[tokio::test]
async fn what_was_found_is_kept_and_looked_up_once() {
    let setup = setup().await;
    mount_audio(&setup.audio_server).await;

    // Several asking at once, as a player opening and then seeking does.
    let (a, b, c) = tokio::join!(
        setup.stream(None),
        setup.stream(Some("bytes=1000-")),
        setup.stream(None),
    );
    assert_eq!(
        (a.0, b.0, c.0),
        (StatusCode::OK, StatusCode::PARTIAL_CONTENT, StatusCode::OK)
    );
    setup.stream(None).await;

    assert_eq!(setup.source.searched.lock().unwrap().len(), 1);
    assert_eq!(setup.source.streamed.lock().unwrap().len(), 1);
}

#[tokio::test]
async fn an_address_that_stopped_working_is_looked_up_again() {
    let setup = setup().await;
    Mock::given(method("GET"))
        .and(path("/videoplayback"))
        .respond_with(ResponseTemplate::new(403))
        .up_to_n_times(1)
        .with_priority(1)
        .mount(&setup.audio_server)
        .await;
    mount_audio(&setup.audio_server).await;

    let (status, _, body) = setup.stream(None).await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(body, audio());
    assert_eq!(setup.source.streamed.lock().unwrap().len(), 2);
    // The source hears of it, as it may have to look another way.
    let refused = setup.source.refused.lock().unwrap();
    assert_eq!(refused.len(), 1);
    assert!(refused[0].contains("/videoplayback?id="), "{refused:?}");
}

#[tokio::test]
async fn a_track_nothing_matches_fails_at_once_when_asked_again() {
    let setup = setup().await;
    setup.source.matches.store(false, Ordering::SeqCst);

    let (first, _, body) = setup.stream(None).await;
    // As a player opening it early, then on reaching it.
    let (second, _, _) = setup.stream(None).await;
    let (third, _, _) = setup.stream(Some("bytes=1000-")).await;

    assert_eq!(first, StatusCode::SERVICE_UNAVAILABLE);
    let body: serde_json::Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(
        body["error"]["message"],
        "Nothing on YouTube Music matches this track."
    );
    assert_eq!(
        (second, third),
        (
            StatusCode::SERVICE_UNAVAILABLE,
            StatusCode::SERVICE_UNAVAILABLE
        )
    );
    assert_eq!(setup.source.searched.lock().unwrap().len(), 1);
}

#[tokio::test]
async fn the_source_is_always_asked_for_a_range() {
    // YouTube sends a file asked for without a range at a crawl.
    let setup = setup().await;
    let audio = audio();
    Mock::given(method("GET"))
        .and(path("/videoplayback"))
        .and(has_header("range", "bytes=0-"))
        .respond_with(
            ResponseTemplate::new(206)
                .insert_header("content-type", "audio/webm")
                .insert_header("content-range", "bytes 0-4999/5000")
                .insert_header("accept-ranges", "bytes")
                .set_body_bytes(audio.clone()),
        )
        .expect(1)
        .mount(&setup.audio_server)
        .await;

    // Asked for all of it, the app gets all of it, as all of it.
    let (status, headers, body) = setup.stream(None).await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(body, audio);
    assert!(!headers.contains_key(header::CONTENT_RANGE), "{headers:?}");
    assert_eq!(headers[header::CONTENT_LENGTH], "5000");
}

#[tokio::test]
async fn a_source_that_fails_says_so() {
    let setup = setup().await;
    Mock::given(method("GET"))
        .and(path("/videoplayback"))
        .respond_with(ResponseTemplate::new(500))
        .mount(&setup.audio_server)
        .await;

    let (status, _, body) = setup.stream(None).await;

    assert_eq!(status, StatusCode::SERVICE_UNAVAILABLE);
    let body: serde_json::Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(body["error"]["code"], "stream_failed");
}

#[tokio::test]
async fn a_streamed_track_is_kept_the_same_match_that_played() {
    let setup = setup().await;
    mount_audio(&setup.audio_server).await;
    setup.stream(None).await;
    setup.stream(Some("bytes=1000-")).await;

    // One copy asked for, however often it streamed.
    let queued: u32 = sqlx::query_scalar("SELECT COUNT(*) FROM fetch_job WHERE state = 'queued'")
        .fetch_one(&setup.state.db)
        .await
        .unwrap();
    assert_eq!(queued, 1);
    assert!(setup.fetcher.run_next().await.unwrap());

    // Fetched without searching again: the very video that streamed.
    let streamed = setup.source.streamed.lock().unwrap().clone();
    assert_eq!(*setup.source.fetched.lock().unwrap(), streamed);
    assert_eq!(setup.source.searched.lock().unwrap().len(), 1);
    let (status, headers, _) = setup.stream(None).await;
    assert_eq!(status, StatusCode::OK);
    assert!(
        headers.get("x-modulo-streamed").is_none(),
        "now from the server's own copy"
    );
}

#[tokio::test]
async fn without_a_source_that_streams_there_is_no_audio() {
    let setup = setup().await;
    let mut state = setup.state.clone();
    state.streams = Arc::new(StreamResolver::new(None));
    let app = api::router(state);

    let request = Request::get(format!("/api/v1/catalog/tracks/{}/stream", setup.airbag))
        .body(Body::empty())
        .unwrap();
    let (status, _, _) = send_raw(&app, request).await;

    assert_eq!(status, StatusCode::NOT_FOUND);
}

fn ffmpeg_is_there() -> bool {
    let there = std::process::Command::new("ffmpeg")
        .arg("-version")
        .output()
        .is_ok();
    if !there {
        eprintln!("ffmpeg is not on PATH, so this test checks nothing");
    }
    there
}

/// [`setup`], working out the levels of what streams, from a source that
/// streams a three-second 1 kHz tone.
async fn setup_with_levels() -> Setup {
    let mut setup = setup().await;
    setup.state.source_levels = Arc::new(SourceLevels::new("ffmpeg".into()));
    setup.app = api::router(setup.state.clone());
    let tone = std::fs::read(audio_fixture("tone.opus")).unwrap();
    let length = tone.len();
    Mock::given(method("GET"))
        .and(path("/videoplayback"))
        .respond_with(
            ResponseTemplate::new(206)
                .insert_header("content-type", "audio/ogg")
                .insert_header("content-range", format!("bytes 0-{}/{length}", length - 1))
                .insert_header("accept-ranges", "bytes")
                .set_body_bytes(tone),
        )
        .mount(&setup.audio_server)
        .await;
    setup
}

#[tokio::test]
async fn a_streamed_track_has_levels_once_worked_out() {
    if !ffmpeg_is_there() {
        return;
    }
    let setup = setup_with_levels().await;

    let (status, _, _) = setup.stream(Some("bytes=0-")).await;
    assert_eq!(status, StatusCode::PARTIAL_CONTENT);

    let (status, headers, body) = setup.levels_once_ready().await;
    assert_eq!(status, StatusCode::OK, "{}", String::from_utf8_lossy(&body));
    let source = headers["x-modulo-levels-source"].to_str().unwrap();
    assert!(source.starts_with("youtube:video-"), "{source}");
    let levels = Levels::from_bytes(&body).unwrap();
    assert!((59..=61).contains(&levels.frames()), "{}", levels.frames());
    assert!(levels.frame(30)[8] >= 250, "{:?}", levels.frame(30));
}

#[tokio::test]
async fn levels_of_a_track_not_streaming_yet_wait_without_a_lookup() {
    let setup = setup_with_levels().await;

    let (status, _, body) = setup.levels().await;

    let body: serde_json::Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(status, StatusCode::NOT_FOUND);
    assert_eq!(body["error"]["code"], "levels_pending");
    assert!(setup.source.searched.lock().unwrap().is_empty());
}

#[tokio::test]
async fn a_kept_stream_has_the_streams_levels_until_its_own() {
    if !ffmpeg_is_there() {
        return;
    }
    let setup = setup_with_levels().await;
    setup.stream(Some("bytes=0-")).await;
    let (_, headers, _) = setup.levels_once_ready().await;
    let source = headers["x-modulo-levels-source"]
        .to_str()
        .unwrap()
        .to_owned();

    // The server keeps the stream, in its own folder: a rendition from the
    // stream's source, with the source's name for it as its origin, not
    // measured yet.
    let (provider, video) = source.split_once(':').unwrap();
    let track = uuid::Uuid::parse_str(&setup.airbag).unwrap();
    let mut connection = setup.state.db.acquire().await.unwrap();
    modulo_server::catalog::store::upsert_rendition(
        &mut connection,
        &modulo_server::catalog::store::RenditionInput {
            track_id: track,
            provider,
            provider_ref: "kept.opus",
            origin: Some(video),
            codec: "opus",
            lossless: false,
            bitrate_kbps: Some(128),
            sample_rate_hz: Some(48_000),
            bit_depth: None,
            channels: Some(2),
            duration_ms: Some(3_000),
            size_bytes: Some(1),
            modified_at: Some(1),
        },
    )
    .await
    .unwrap();
    drop(connection);

    let (status, headers, _) = setup.levels().await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(headers["x-modulo-levels-source"], source.as_str());
}
