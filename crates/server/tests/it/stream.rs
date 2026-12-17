//! Streaming tracks the server has no audio for, straight from a source.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use crate::support::{ALBUM, TestApp, audio_fixture, mount_album, post, send_raw};
use axum::Router;
use axum::body::Body;
use axum::body::Bytes;
use axum::http::{HeaderMap, Request, StatusCode, header};
use modulo_core::levels::Levels;
use modulo_server::AppState;
use modulo_server::catalog::store;
use modulo_server::fetch::{
    BoxFuture, Candidate, Fetcher, Source, SourceError, StreamTarget, Wanted,
};
use modulo_server::source_fetch::SourceFetches;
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
    audio_server: Mutex<String>,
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
                url: format!(
                    "{}/videoplayback?id={}",
                    self.audio_server.lock().unwrap(),
                    candidate.id
                ),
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
    /// The server's data folder.
    data: tempfile::TempDir,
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
    setup_with(None).await
}

/// As [`setup`], taking the source to have stalled after `read_idle`
/// without a byte, if given, rather than after half a minute.
async fn setup_with(read_idle: Option<std::time::Duration>) -> Setup {
    let musicbrainz = MockServer::start().await;
    mount_album(&musicbrainz).await;
    let audio_server = MockServer::start().await;
    let data = tempfile::tempdir().unwrap();
    std::fs::create_dir(data.path().join("audio")).unwrap();
    let source = Arc::new(Streaming {
        audio_server: Mutex::new(audio_server.uri()),
        searched: Mutex::new(Vec::new()),
        streamed: Mutex::new(Vec::new()),
        fetched: Mutex::new(Vec::new()),
        refused: Mutex::new(Vec::new()),
        matches: AtomicBool::new(true),
    });
    // As the server has it, a copy of what streamed is kept from its
    // download.
    let mut app = TestApp::on(&musicbrainz)
        .admin()
        .data_in(data.path())
        .fetch_from(vec![source.clone()]);
    if let Some(idle) = read_idle {
        app = app.read_idle(idle);
    }
    let TestApp {
        state, router: app, ..
    } = app.build().await;
    let fetcher = Arc::clone(&state.fetcher);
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
        data,
        _musicbrainz: musicbrainz,
    }
}

impl Setup {
    async fn levels(&self) -> (StatusCode, HeaderMap, Bytes) {
        let request = Request::get(format!(
            "/api/v1/catalog/tracks/{}/levels?format=2",
            self.airbag
        ));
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
    // YouTube sends a file asked for without a range at a crawl, so it is
    // downloaded a bounded part at a time.
    let setup = setup().await;
    let audio = audio();
    Mock::given(method("GET"))
        .and(path("/videoplayback"))
        .and(has_header("range", "bytes=0-4194303"))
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
    // What this source streams is not audio ffmpeg can copy, so it is
    // fetched again rather than kept from the download.
    assert!(setup.fetcher.run_next().await.unwrap());

    // Fetched without searching again: the very video that streamed.
    let streamed = setup.source.streamed.lock().unwrap().clone();
    assert_eq!(*setup.source.fetched.lock().unwrap(), streamed);
    assert_eq!(setup.source.searched.lock().unwrap().len(), 1);
    // Once nobody reads the download any more, the server's own copy.
    setup.state.source_fetches.sweep(std::time::Duration::ZERO);
    let (status, headers, _) = setup.stream(None).await;
    assert_eq!(status, StatusCode::OK);
    assert!(
        headers.get("x-modulo-streamed").is_none(),
        "now from the server's own copy"
    );
}

#[tokio::test]
async fn a_player_still_reading_when_the_copy_is_kept_reads_the_same_file_on() {
    let setup = setup().await;
    mount_audio(&setup.audio_server).await;
    // A player fetches a song a part at a time, and has the first of it...
    let (status, headers, first) = setup.stream(Some("bytes=0-999")).await;
    assert_eq!(status, StatusCode::PARTIAL_CONTENT);
    assert_eq!(headers[header::CONTENT_RANGE], "bytes 0-999/5000");

    // ...when the server keeps its copy, which is another file: here, a
    // short Opus one.
    assert!(setup.fetcher.run_next().await.unwrap());
    let track = uuid::Uuid::parse_str(&setup.airbag).unwrap();
    let (rendition, _) = store::best_rendition(&setup.state.db, track)
        .await
        .unwrap()
        .expect("a copy was kept");
    let kept = std::fs::read(audio_fixture("opus.opus")).unwrap();

    // The parts it goes on to ask for are of the file it began with: none
    // of the copy's bytes follow the download's, which a player could not
    // read and would take for the end of the song.
    let (status, headers, rest) = setup.stream(Some("bytes=1000-")).await;
    assert_eq!(status, StatusCode::PARTIAL_CONTENT);
    assert_eq!(headers[header::CONTENT_RANGE], "bytes 1000-4999/5000");
    assert_eq!(headers["x-modulo-streamed"], "true");
    assert_eq!([first.as_ref(), rest.as_ref()].concat(), audio());
    // So is a player that starts now, while the download lasts.
    let (_, headers, whole) = setup.stream(None).await;
    assert_eq!(headers["x-modulo-streamed"], "true");
    assert_eq!(whole, audio());

    // The copy itself is there for whoever asks for it by name, as a
    // download to a device does.
    let request = Request::get(format!(
        "/api/v1/catalog/tracks/{}/stream?rendition={}",
        setup.airbag, rendition.id
    ));
    let (status, headers, body) = send_raw(&setup.app, request.body(Body::empty()).unwrap()).await;
    assert_eq!(status, StatusCode::OK);
    assert!(!headers.contains_key("x-modulo-streamed"), "{headers:?}");
    assert_eq!(body, kept);

    // And it is what plays once nobody has read the download for a while.
    setup.state.source_fetches.sweep(std::time::Duration::ZERO);
    let (status, headers, body) = setup.stream(None).await;
    assert_eq!(status, StatusCode::OK);
    assert!(!headers.contains_key("x-modulo-streamed"), "{headers:?}");
    assert_eq!(body, kept);
}

/// A source with ten megabytes of audio that sends the first thousand bytes
/// of whatever is asked for and then nothing more, keeping the connection
/// open. Returns its address.
async fn stalling_source() -> String {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    tokio::spawn(async move {
        while let Ok((mut connection, _)) = listener.accept().await {
            tokio::spawn(async move {
                use tokio::io::{AsyncReadExt, AsyncWriteExt};
                let mut request = [0; 4096];
                let _ = connection.read(&mut request).await;
                let head = concat!(
                    "HTTP/1.1 206 Partial Content\r\n",
                    "Content-Type: audio/webm\r\n",
                    "Content-Range: bytes 0-9999999/10000000\r\n",
                    "Content-Length: 10000000\r\n",
                    "Accept-Ranges: bytes\r\n",
                    "\r\n",
                );
                let _ = connection.write_all(head.as_bytes()).await;
                let _ = connection.write_all(&audio()[..1000]).await;
                tokio::time::sleep(std::time::Duration::from_secs(600)).await;
            });
        }
    });
    format!("http://{address}")
}

#[tokio::test]
async fn a_source_that_stops_sending_holds_up_nothing() {
    let setup = setup_with(Some(std::time::Duration::from_millis(300))).await;
    *setup.source.audio_server.lock().unwrap() = stalling_source().await;
    let within = std::time::Duration::from_secs(10);

    // A player jumping far ahead is answered straight from the source,
    // and the answer ends.
    let request = Request::get(format!("/api/v1/catalog/tracks/{}/stream", setup.airbag))
        .header(header::RANGE, "bytes=5000000-")
        .header(
            header::AUTHORIZATION,
            format!("Bearer {}", crate::support::ADMIN_TOKEN),
        );
    let response = tokio::time::timeout(
        within,
        tower::ServiceExt::oneshot(setup.app.clone(), request.body(Body::empty()).unwrap()),
    )
    .await
    .unwrap()
    .unwrap();
    assert_eq!(response.headers()["x-modulo-streamed"], "true");
    let body = tokio::time::timeout(
        within,
        http_body_util::BodyExt::collect(response.into_body()),
    )
    .await
    .expect("the answer ended");
    assert!(body.is_err(), "it ends as broken off");

    // The start of it came before the source stalled.
    let (status, _, first) = tokio::time::timeout(within, setup.stream(Some("bytes=0-999")))
        .await
        .expect("the start of the song came");
    assert_eq!(status, StatusCode::PARTIAL_CONTENT);
    assert_eq!(first, audio()[..1000]);

    // The copy to keep is not waited for for ever: the download fails, and
    // the track is fetched instead, so the fetch queue goes on.
    let ran = tokio::time::timeout(within, setup.fetcher.run_next())
        .await
        .expect("the fetch queue went on");
    assert!(ran.unwrap());
    let track = uuid::Uuid::parse_str(&setup.airbag).unwrap();
    assert!(
        store::best_rendition(&setup.state.db, track)
            .await
            .unwrap()
            .is_some()
    );
}

#[tokio::test]
async fn without_a_source_that_streams_there_is_no_audio() {
    let setup = setup().await;
    setup.fetcher.set_sources(Vec::new());

    let request = Request::get(format!("/api/v1/catalog/tracks/{}/stream", setup.airbag))
        .body(Body::empty())
        .unwrap();
    let (status, _, _) = send_raw(&setup.app, request).await;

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

/// [`setup`], with a source that streams a three-second 1 kHz tone.
async fn setup_with_levels() -> Setup {
    let setup = setup().await;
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
    assert!(
        (149..=151).contains(&levels.frames()),
        "{}",
        levels.frames()
    );
    let frame = levels.frame(75);
    assert_eq!(frame.iter().max(), Some(&frame[17]), "{frame:?}");
}

#[tokio::test]
async fn a_player_that_asks_draws_from_what_has_arrived_while_the_rest_comes() {
    if !ffmpeg_is_there() {
        return;
    }
    let setup = setup().await;
    // The source sends the first half of the song at once, and the rest a
    // while later.
    let tone = std::fs::read(audio_fixture("tone.opus")).unwrap();
    let (length, half) = (tone.len(), tone.len() / 2);
    let part = 4 * 1024 * 1024;
    Mock::given(method("GET"))
        .and(path("/videoplayback"))
        .and(has_header(
            "range",
            format!("bytes=0-{}", part - 1).as_str(),
        ))
        .respond_with(
            ResponseTemplate::new(206)
                .insert_header("content-type", "audio/ogg")
                .insert_header("content-range", format!("bytes 0-{}/{length}", half - 1))
                .set_body_bytes(tone[..half].to_vec()),
        )
        .mount(&setup.audio_server)
        .await;
    Mock::given(method("GET"))
        .and(path("/videoplayback"))
        .and(has_header(
            "range",
            format!("bytes={half}-{}", half + part - 1).as_str(),
        ))
        .respond_with(
            ResponseTemplate::new(206)
                .insert_header("content-type", "audio/ogg")
                .insert_header(
                    "content-range",
                    format!("bytes {half}-{}/{length}", length - 1),
                )
                .set_body_bytes(tone[half..].to_vec())
                .set_delay(std::time::Duration::from_secs(3)),
        )
        .mount(&setup.audio_server)
        .await;
    let app = setup.app.clone();
    let uri = format!("/api/v1/catalog/tracks/{}/stream", setup.airbag);
    let playing = tokio::spawn(async move {
        send_raw(&app, Request::get(uri).body(Body::empty()).unwrap()).await
    });
    let so_far = || async {
        let request = Request::get(format!(
            "/api/v1/catalog/tracks/{}/levels?format=2&partial=true",
            setup.airbag
        ));
        send_raw(&setup.app, request.body(Body::empty()).unwrap()).await
    };

    // While the rest is on its way: the levels of the first half, for a
    // player that asks for them, and no more than that for others.
    let mut answer = so_far().await;
    for _ in 0..20 {
        if answer.0 == StatusCode::OK {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        answer = so_far().await;
    }
    let (status, headers, body) = answer;
    assert_eq!(status, StatusCode::OK, "{}", String::from_utf8_lossy(&body));
    assert_eq!(headers["x-modulo-levels-partial"], "true");
    assert_eq!(headers["cache-control"], "no-store");
    assert!(!headers.contains_key("etag"));
    let first = Levels::from_bytes(&body).unwrap();
    assert!((20..140).contains(&first.frames()), "{}", first.frames());
    let (status, _, body) = setup.levels().await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    let body: serde_json::Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(body["error"]["code"], "levels_pending");

    // Once all of it has come: all its levels, as for anyone.
    playing.await.unwrap();
    let (status, headers, body) = setup.levels_once_ready().await;
    assert_eq!(status, StatusCode::OK);
    assert!(!headers.contains_key("x-modulo-levels-partial"));
    let all = Levels::from_bytes(&body).unwrap();
    assert!((149..=151).contains(&all.frames()), "{}", all.frames());
    let (_, headers, _) = so_far().await;
    assert!(!headers.contains_key("x-modulo-levels-partial"));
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

/// How many times the source was asked for audio.
async fn requests_for_audio(setup: &Setup) -> usize {
    setup
        .audio_server
        .received_requests()
        .await
        .unwrap()
        .iter()
        .filter(|request| request.url.path() == "/videoplayback")
        .count()
}

#[tokio::test]
async fn a_song_is_downloaded_once_however_many_listen() {
    let setup = setup().await;
    mount_audio(&setup.audio_server).await;

    // A phone, a browser and a computer, one starting part way in.
    let (phone, browser, computer) = tokio::join!(
        setup.stream(None),
        setup.stream(Some("bytes=1000-")),
        setup.stream(Some("bytes=-500")),
    );

    assert_eq!(
        (phone.0, browser.0, computer.0),
        (
            StatusCode::OK,
            StatusCode::PARTIAL_CONTENT,
            StatusCode::PARTIAL_CONTENT
        )
    );
    assert_eq!(phone.2, audio());
    assert_eq!(browser.2, audio()[1000..]);
    assert_eq!(computer.2, audio()[4500..]);
    assert_eq!(computer.1[header::CONTENT_RANGE], "bytes 4500-4999/5000");
    assert_eq!(requests_for_audio(&setup).await, 1);
}

#[tokio::test]
async fn levels_come_from_the_same_download() {
    if !ffmpeg_is_there() {
        return;
    }
    let setup = setup_with_levels().await;

    setup.stream(Some("bytes=0-")).await;
    let (status, _, _) = setup.levels_once_ready().await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(requests_for_audio(&setup).await, 1);
}

#[tokio::test]
async fn the_copy_kept_is_the_download_with_what_was_measured_of_it() {
    if !ffmpeg_is_there() {
        return;
    }
    let setup = setup_with_levels().await;
    setup.stream(Some("bytes=0-")).await;
    setup.levels_once_ready().await;

    assert!(setup.fetcher.run_next().await.unwrap());

    // Not fetched again: the stream's own download was kept.
    assert!(setup.source.fetched.lock().unwrap().is_empty());
    assert_eq!(requests_for_audio(&setup).await, 1);
    // And not decoded again: its loudness and levels are recorded.
    let waiting = store::unmeasured_renditions(&setup.state.db, None, 10)
        .await
        .unwrap();
    assert!(waiting.is_empty(), "{waiting:?}");
    let (status, headers, _) = setup.levels().await;
    assert_eq!(status, StatusCode::OK);
    assert!(headers.contains_key("x-modulo-rendition"), "{headers:?}");
    // Played from the server's own copy once the download has gone, as it
    // came: Opus.
    setup.state.source_fetches.sweep(std::time::Duration::ZERO);
    let (status, headers, _) = setup.stream(None).await;
    assert_eq!(status, StatusCode::OK);
    assert!(!headers.contains_key("x-modulo-streamed"), "{headers:?}");
    let track = uuid::Uuid::parse_str(&setup.airbag).unwrap();
    let codec: String = sqlx::query_scalar("SELECT codec FROM rendition WHERE track_id = ?")
        .bind(track)
        .fetch_one(&setup.state.db)
        .await
        .unwrap();
    assert_eq!(codec, "opus");
}

/// A source of `song` that answers any range of it at once, except its
/// start, which it holds back until `release` says.
struct HoldingTheStart {
    address: String,
    release: tokio::sync::watch::Sender<bool>,
    asked_for_the_start: Arc<AtomicBool>,
}

impl HoldingTheStart {
    async fn start(song: Vec<u8>) -> Self {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = format!("http://{}", listener.local_addr().unwrap());
        let (release, released) = tokio::sync::watch::channel(false);
        let asked_for_the_start = Arc::new(AtomicBool::new(false));
        let asked = Arc::clone(&asked_for_the_start);
        let song = Arc::new(song);
        tokio::spawn(async move {
            while let Ok((mut connection, _)) = listener.accept().await {
                let (song, asked, mut released) =
                    (Arc::clone(&song), Arc::clone(&asked), released.clone());
                tokio::spawn(async move {
                    let mut head = Vec::new();
                    let mut buffer = [0; 4096];
                    while !head.windows(4).any(|end| end == b"\r\n\r\n") {
                        match connection.read(&mut buffer).await {
                            Ok(0) | Err(_) => return,
                            Ok(read) => head.extend_from_slice(&buffer[..read]),
                        }
                    }
                    let head = String::from_utf8_lossy(&head).to_lowercase();
                    let range = head
                        .lines()
                        .find_map(|line| line.strip_prefix("range: bytes="))
                        .map(|range| {
                            let (from, to) = range.trim().split_once('-').unwrap();
                            let last = to.parse().unwrap_or(song.len() - 1);
                            (from.parse::<usize>().unwrap(), last.min(song.len() - 1))
                        });
                    let (from, last) = range.unwrap_or((0, song.len() - 1));
                    if from == 0 {
                        asked.store(true, Ordering::SeqCst);
                        let _ = released.wait_for(|released| *released).await;
                    }
                    let answer = format!(
                        "HTTP/1.1 206 Partial Content\r\n\
                         Content-Type: audio/webm\r\n\
                         Content-Range: bytes {from}-{last}/{}\r\n\
                         Content-Length: {}\r\n\
                         Accept-Ranges: bytes\r\n\
                         Connection: close\r\n\r\n",
                        song.len(),
                        last + 1 - from,
                    );
                    let _ = connection.write_all(answer.as_bytes()).await;
                    let _ = connection.write_all(&song[from..=last]).await;
                    let _ = connection.shutdown().await;
                });
            }
        });
        Self {
            address,
            release,
            asked_for_the_start,
        }
    }
}

#[tokio::test]
async fn a_jump_far_ahead_is_answered_straight_from_the_source() {
    let setup = setup().await;
    let song: Vec<u8> = (0..6_000_000u32).map(|n| (n % 253) as u8).collect();
    // The download's first part is held back until the test says...
    let source = HoldingTheStart::start(song.clone()).await;
    *setup.source.audio_server.lock().unwrap() = source.address.clone();
    // Started, as a player starting the song would.
    let starting = {
        let request = Request::get(format!("/api/v1/catalog/tracks/{}/stream", setup.airbag))
            .header(header::RANGE, "bytes=0-")
            .body(Body::empty())
            .unwrap();
        let app = setup.app.clone();
        tokio::spawn(async move { send_raw(&app, request).await })
    };
    crate::support::until("the download to ask for the start", || async {
        source.asked_for_the_start.load(Ordering::SeqCst)
    })
    .await;

    // ...while a jump near the end is answered meanwhile.
    let (status, headers, body) = tokio::time::timeout(
        crate::support::PATIENCE,
        setup.stream(Some("bytes=5000000-")),
    )
    .await
    .expect("the jump was answered without waiting for the start");

    assert_eq!(status, StatusCode::PARTIAL_CONTENT);
    assert_eq!(
        headers[header::CONTENT_RANGE],
        "bytes 5000000-5999999/6000000"
    );
    assert_eq!(body, song[5_000_000..]);
    assert!(!starting.is_finished(), "the start was held back");
    // The start, meanwhile, comes from the download.
    source.release.send(true).unwrap();
    let (status, _, body) = starting.await.unwrap();
    assert_eq!(status, StatusCode::PARTIAL_CONTENT);
    assert_eq!(body, song);
}

#[tokio::test]
async fn a_download_nobody_uses_is_let_go_of() {
    let setup = setup().await;
    let folder = setup.data.path().join("streaming");
    mount_audio(&setup.audio_server).await;
    let files = || std::fs::read_dir(&folder).unwrap().count();

    setup.stream(None).await;
    assert_eq!(files(), 1);

    // Once nothing reads it: the client's answer is sent, and its decode,
    // which fails on what this source streams, is over.
    let mut let_go = 0;
    for _ in 0..100 {
        let_go = setup.state.source_fetches.sweep(std::time::Duration::ZERO);
        if let_go > 0 {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    assert_eq!(let_go, 1);
    assert_eq!(files(), 0);

    // Played again, it is downloaded again.
    let (status, _, body) = setup.stream(None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body, audio());
    assert_eq!(requests_for_audio(&setup).await, 2);
}

#[test]
fn what_an_interrupted_server_left_is_cleared_away() {
    let folder = tempfile::tempdir().unwrap();
    std::fs::write(folder.path().join("youtube_x-1.download"), b"half a song").unwrap();
    let fetches = SourceFetches::new(folder.path().to_owned(), "ffmpeg".into());

    assert_eq!(fetches.clear_leftovers(), 1);
    assert_eq!(std::fs::read_dir(folder.path()).unwrap().count(), 0);
}

#[tokio::test]
async fn a_far_jump_to_the_end_is_asked_of_the_source_by_where_it_starts() {
    let setup = setup().await;
    let song: Vec<u8> = (0..10_000_000u32).map(|n| (n % 251) as u8).collect();
    // The download's first part comes at once, the second slowly...
    Mock::given(method("GET"))
        .and(path("/videoplayback"))
        .and(has_header("range", "bytes=0-4194303"))
        .respond_with(
            ResponseTemplate::new(206)
                .insert_header("content-type", "audio/webm")
                .insert_header("content-range", "bytes 0-4194303/10000000")
                .set_body_bytes(song[..4_194_304].to_vec()),
        )
        .mount(&setup.audio_server)
        .await;
    Mock::given(method("GET"))
        .and(path("/videoplayback"))
        .and(has_header("range", "bytes=4194304-8388607"))
        .respond_with(
            ResponseTemplate::new(206)
                .insert_header("content-type", "audio/webm")
                .insert_header("content-range", "bytes 4194304-8388607/10000000")
                .set_body_bytes(song[4_194_304..8_388_608].to_vec())
                .set_delay(std::time::Duration::from_secs(3)),
        )
        .mount(&setup.audio_server)
        .await;
    // ...and, like YouTube, the source takes no range given by its size.
    Mock::given(method("GET"))
        .and(path("/videoplayback"))
        .and(has_header("range", "bytes=-1000000"))
        .respond_with(ResponseTemplate::new(416))
        .mount(&setup.audio_server)
        .await;
    Mock::given(method("GET"))
        .and(path("/videoplayback"))
        .and(has_header("range", "bytes=9000000-9999999"))
        .respond_with(
            ResponseTemplate::new(206)
                .insert_header("content-type", "audio/webm")
                .insert_header("content-range", "bytes 9000000-9999999/10000000")
                .set_body_bytes(song[9_000_000..].to_vec()),
        )
        .mount(&setup.audio_server)
        .await;
    // Started, and the first part in.
    let starting = {
        let request = Request::get(format!("/api/v1/catalog/tracks/{}/stream", setup.airbag))
            .header(header::RANGE, "bytes=0-1023")
            .body(Body::empty())
            .unwrap();
        send_raw(&setup.app, request).await
    };
    assert_eq!(starting.0, StatusCode::PARTIAL_CONTENT);

    // The end, as a player asks for it: the last megabyte.
    let (status, headers, body) = setup.stream(Some("bytes=-1000000")).await;

    assert_eq!(status, StatusCode::PARTIAL_CONTENT);
    assert_eq!(
        headers[header::CONTENT_RANGE],
        "bytes 9000000-9999999/10000000"
    );
    assert_eq!(body, song[9_000_000..]);
}

/// A source that lists the same songs for every search, in its order, as
/// YouTube Music lists them, and streams the one chosen.
struct Listing {
    songs: Vec<Candidate>,
    audio_server: String,
    streamed: Mutex<Vec<String>>,
}

impl Source for Listing {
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
        _wanted: &'a Wanted,
    ) -> BoxFuture<'a, Result<Vec<Candidate>, SourceError>> {
        Box::pin(async move { Ok(self.songs.clone()) })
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
    fn fetch<'a>(
        &'a self,
        _candidate: &'a Candidate,
        _into: &'a Path,
    ) -> BoxFuture<'a, Result<PathBuf, SourceError>> {
        Box::pin(async { Err(SourceError("not in these tests".to_owned())) })
    }
}

/// A song of The Placeholders as YouTube Music lists it.
fn listed(id: &str, title: &str, length_ms: i64) -> Candidate {
    Candidate {
        id: id.to_owned(),
        title: title.to_owned(),
        duration_ms: Some(length_ms),
        detail: Some("The Placeholders".to_owned()),
        ..Candidate::default()
    }
}

/// Streams a song as the radio adds it, on no album of the catalog's but
/// from `album`, a release group of the kinds given, with a source that
/// lists `songs` for it. Returns the IDs of those streamed.
async fn stream_lone_song(
    title: &str,
    length_ms: u64,
    album: (&str, &[&str]),
    songs: Vec<Candidate>,
) -> Vec<String> {
    use modulo_server::catalog::import;
    use modulo_server::musicbrainz::model::{
        Artist, ArtistCredit, Recording, RecordingRelease, RecordingReleaseGroup,
    };
    use uuid::Uuid;

    let musicbrainz = MockServer::start().await;
    let audio_server = MockServer::start().await;
    mount_audio(&audio_server).await;
    let data = tempfile::tempdir().unwrap();
    std::fs::create_dir(data.path().join("audio")).unwrap();
    let source = Arc::new(Listing {
        songs,
        audio_server: audio_server.uri(),
        streamed: Mutex::new(Vec::new()),
    });
    let TestApp { state, router, .. } = TestApp::on(&musicbrainz)
        .admin()
        .data_in(data.path())
        .fetch_from(vec![source.clone()])
        .build()
        .await;
    let (album, kinds) = album;
    let recording = Recording {
        id: Uuid::from_u128(1),
        title: title.to_owned(),
        length: Some(length_ms),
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
            title: album.to_owned(),
            status: Some("Official".to_owned()),
            date: Some("2012-06-01".to_owned()),
            release_group: Some(RecordingReleaseGroup {
                id: Uuid::from_u128(3),
                title: Some(album.to_owned()),
                primary_type: Some("Album".to_owned()),
                secondary_types: Some(kinds.iter().map(|kind| (*kind).to_owned()).collect()),
            }),
        }],
        score: None,
    };
    let track = import::import_recording(&state.db, &recording)
        .await
        .unwrap();

    let request = Request::get(format!("/api/v1/catalog/tracks/{track}/stream"));
    let (status, _, _) = send_raw(&router, request.body(Body::empty()).unwrap()).await;

    assert_eq!(status, StatusCode::OK);
    source.streamed.lock().unwrap().clone()
}

#[tokio::test]
async fn a_live_take_listed_first_is_not_streamed_for_the_studio_song() {
    // The concert is as long as MusicBrainz says the song is; the album's
    // own song is seven seconds shorter, and listed after it.
    let streamed = stream_lone_song(
        "Night Swim",
        239_007,
        ("Invented Album", &[]),
        vec![
            listed(
                "live",
                "Night Swim (Live at the Invented Hall, London, 2012)",
                239_000,
            ),
            listed("studio", "Night Swim", 232_000),
        ],
    )
    .await;

    assert_eq!(streamed, ["studio"]);
}

#[tokio::test]
async fn a_song_of_a_live_album_streams_its_live_take() {
    let streamed = stream_lone_song(
        "Night Swim",
        276_000,
        ("Live at the Invented Hall", &["Live"]),
        vec![
            listed("studio", "Night Swim", 232_000),
            listed("live", "Night Swim (Live at the Invented Hall)", 276_000),
        ],
    )
    .await;

    assert_eq!(streamed, ["live"]);
}

#[tokio::test]
async fn a_studio_song_named_live_streams_itself_not_its_live_take() {
    // Both as long: the word in the song's own name is no take.
    let streamed = stream_lone_song(
        "Live Wire",
        239_007,
        ("Invented Album", &[]),
        vec![
            listed("live", "Live Wire (Live at the Invented Hall)", 239_000),
            listed("studio", "Live Wire", 239_000),
        ],
    )
    .await;

    assert_eq!(streamed, ["studio"]);
}
