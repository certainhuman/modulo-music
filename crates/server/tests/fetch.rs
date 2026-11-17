//! Fetching audio for tracks that have none: the queue, the worker and the
//! HTTP API together, with a made-up source standing in for the outside
//! world and a real audio file standing in for what it sends.

mod common;

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use common::{ALBUM, audio_fixture, get, mount_album, post, send_raw, send_raw_as_is};
use modulo_server::fetch::{
    BoxFuture, Candidate, Fetcher, Lane, Source, SourceError, Wanted, jobs,
};
use modulo_server::storage::AudioStore;
use modulo_server::{AppState, api};
use serde_json::{Value, json};
use wiremock::MockServer;

/// What a made-up source does when asked.
#[derive(Clone, Copy, PartialEq)]
enum Behaviour {
    /// Has every track, at exactly the wanted length.
    HasEverything,
    /// Has only other versions, much longer than wanted.
    HasOnlyOtherVersions,
    /// Cannot be searched at all.
    Broken,
    /// Finds the track, then cannot fetch it.
    CannotFetch,
    /// Hands over a file that is not audio.
    SendsRubbish,
}

struct FakeSource {
    key: &'static str,
    name: &'static str,
    behaviour: Behaviour,
    /// The titles searched for, in order.
    searched: Mutex<Vec<String>>,
}

impl FakeSource {
    fn new(behaviour: Behaviour) -> Arc<Self> {
        Self::named("fake", "The Fake Source", behaviour)
    }

    fn named(key: &'static str, name: &'static str, behaviour: Behaviour) -> Arc<Self> {
        Arc::new(Self {
            key,
            name,
            behaviour,
            searched: Mutex::new(Vec::new()),
        })
    }

    fn searched(&self) -> Vec<String> {
        self.searched.lock().unwrap().clone()
    }
}

impl Source for FakeSource {
    fn key(&self) -> &'static str {
        self.key
    }

    fn name(&self) -> &'static str {
        self.name
    }

    fn find<'a>(
        &'a self,
        wanted: &'a Wanted,
    ) -> BoxFuture<'a, Result<Vec<Candidate>, SourceError>> {
        Box::pin(async move {
            self.searched.lock().unwrap().push(wanted.title.clone());
            let offset = match self.behaviour {
                Behaviour::Broken => return Err(SourceError("it is closed today".to_owned())),
                Behaviour::HasOnlyOtherVersions => 60_000,
                _ => 0,
            };
            Ok(vec![Candidate {
                id: format!("id-of-{}", wanted.title),
                title: wanted.title.clone(),
                duration_ms: wanted.duration_ms.map(|wanted| wanted + offset),
                ..Candidate::default()
            }])
        })
    }

    fn fetch<'a>(
        &'a self,
        _candidate: &'a Candidate,
        into: &'a Path,
    ) -> BoxFuture<'a, Result<PathBuf, SourceError>> {
        Box::pin(async move {
            let file = into.join("audio.opus");
            match self.behaviour {
                Behaviour::CannotFetch => {
                    return Err(SourceError("the line dropped".to_owned()));
                }
                Behaviour::SendsRubbish => std::fs::write(&file, b"not audio at all").unwrap(),
                _ => {
                    std::fs::copy(audio_fixture("opus.opus"), &file).unwrap();
                }
            }
            Ok(file)
        })
    }
}

/// A server with OK Computer in its catalog, no audio, and `sources` to
/// fetch from. Nothing works through the queue unless the test says so.
struct Setup {
    app: Router,
    state: AppState,
    fetcher: Arc<Fetcher>,
    album: String,
    audio_folder: tempfile::TempDir,
    _musicbrainz: MockServer,
}

async fn setup(sources: Vec<Arc<dyn Source>>) -> Setup {
    let musicbrainz = MockServer::start().await;
    mount_album(&musicbrainz).await;
    let audio_folder = tempfile::tempdir().unwrap();

    let mut state = common::state(&musicbrainz).await;
    state.audio = Arc::new(AudioStore::new(audio_folder.path().to_owned()));
    let fetcher = Arc::new(Fetcher::new(
        state.db.clone(),
        Arc::clone(&state.audio),
        sources,
    ));
    state.fetcher = Some(Arc::clone(&fetcher));
    common::remeasure_with(&mut state, "ffmpeg");

    let app = api::router(state.clone());
    let (status, album) = post(
        &app,
        "/api/v1/catalog/albums",
        json!({ "musicbrainz_id": ALBUM }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{album}");
    Setup {
        app,
        state,
        fetcher,
        album: album["id"].as_str().unwrap().to_owned(),
        audio_folder,
        _musicbrainz: musicbrainz,
    }
}

impl Setup {
    fn fetch_path(&self) -> String {
        format!("/api/v1/catalog/albums/{}/fetch", self.album)
    }

    async fn request(&self) -> Value {
        let (status, body) = post(&self.app, &self.fetch_path(), json!({})).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body
    }

    async fn status(&self) -> Value {
        let (status, body) = get(&self.app, &self.fetch_path()).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body
    }

    async fn album(&self) -> Value {
        let (status, body) =
            get(&self.app, &format!("/api/v1/catalog/albums/{}", self.album)).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body
    }

    /// The files in the audio folder, as paths relative to it with forward
    /// slashes. Empty folders do not count.
    fn stored_files(&self) -> Vec<String> {
        walkdir::WalkDir::new(self.audio_folder.path())
            .into_iter()
            .filter_map(Result::ok)
            .filter(|entry| entry.file_type().is_file())
            .map(|entry| {
                entry
                    .path()
                    .strip_prefix(self.audio_folder.path())
                    .unwrap()
                    .to_string_lossy()
                    .replace('\\', "/")
            })
            .collect()
    }
}

fn states(status: &Value) -> Vec<&str> {
    status["tracks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|track| track["state"].as_str().unwrap())
        .collect()
}

#[tokio::test]
async fn asking_for_an_album_queues_each_track_without_audio_once() {
    let setup = setup(vec![FakeSource::new(Behaviour::HasEverything)]).await;

    // Nobody has asked yet.
    let before = setup.status().await;
    assert_eq!(before, json!({ "available": true, "tracks": [] }));

    let asked = setup.request().await;

    assert_eq!(asked["available"], true);
    assert_eq!(states(&asked), ["queued"; 12]);
    let album = setup.album().await;
    assert_eq!(asked["tracks"][0]["track_id"], album["tracks"][0]["id"]);
    assert_eq!(asked["tracks"][11]["track_id"], album["tracks"][11]["id"]);
    assert_eq!(asked["tracks"][0]["error"], Value::Null);

    // Asking again changes nothing.
    let again = setup.request().await;
    assert_eq!(again, asked);
    let jobs: u32 = sqlx::query_scalar("SELECT COUNT(*) FROM fetch_job")
        .fetch_one(&setup.state.db)
        .await
        .unwrap();
    assert_eq!(jobs, 12);
}

#[tokio::test]
async fn a_fetched_track_gets_a_rendition_and_plays() {
    let source = FakeSource::new(Behaviour::HasEverything);
    let setup = setup(vec![source.clone()]).await;
    setup.request().await;

    assert!(setup.fetcher.run_next().await.unwrap());

    // The first track of the album was worked on first.
    assert_eq!(source.searched(), ["Airbag"]);
    let album = setup.album().await;
    let airbag = &album["tracks"][0];
    assert_eq!(airbag["title"], "Airbag");
    let rendition = &airbag["renditions"][0];
    assert_eq!(rendition["provider"], "fake");
    assert_eq!(rendition["codec"], "opus");
    assert_eq!(rendition["lossless"], false);
    assert_eq!(album["tracks"][1]["renditions"], json!([]));

    // It is no longer waiting, and the rest still are.
    let status = setup.status().await;
    assert_eq!(states(&status), ["queued"; 11]);
    assert_eq!(status["tracks"][0]["track_id"], album["tracks"][1]["id"]);

    // The file is in the audio folder, under a name of the server's own,
    // and nothing is left over from fetching it.
    let stored = setup.stored_files();
    assert_eq!(stored.len(), 1, "{stored:?}");
    assert!(
        stored[0].starts_with("fake/") && stored[0].ends_with(".opus"),
        "{stored:?}"
    );

    // And it streams, to people who are signed in.
    let stream = format!(
        "/api/v1/catalog/tracks/{}/stream",
        airbag["id"].as_str().unwrap()
    );
    let request = || Request::get(&stream).body(Body::empty()).unwrap();
    let (status, headers, bytes) = send_raw(&setup.app, request()).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(headers[header::CONTENT_TYPE], "audio/ogg");
    assert_eq!(bytes, std::fs::read(audio_fixture("opus.opus")).unwrap());
    let (status, _, _) = send_raw_as_is(&setup.app, request()).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn fetched_audio_wakes_loudness_measuring() {
    let setup = setup(vec![FakeSource::new(Behaviour::HasEverything)]).await;
    let waker = setup.state.loudness.waker();
    setup.fetcher.notify_fetched(Arc::clone(&waker));
    setup.request().await;

    setup.fetcher.run_next().await.unwrap();

    tokio::time::timeout(std::time::Duration::from_secs(1), waker.notified())
        .await
        .expect("fetching should have woken measuring");
    // The fake source's audio is silent, so it cannot be measured, but it
    // is found and tried.
    let report = setup.state.loudness.run_pass().await.unwrap();
    assert_eq!(report.failed, 1, "{report:?}");
}

#[tokio::test]
async fn the_whole_queue_is_worked_through_in_album_order() {
    let source = FakeSource::new(Behaviour::HasEverything);
    let setup = setup(vec![source.clone()]).await;
    setup.request().await;

    let mut worked = 0;
    while setup.fetcher.run_next().await.unwrap() {
        worked += 1;
    }

    assert_eq!(worked, 12);
    assert_eq!(
        source.searched()[..3],
        ["Airbag", "Paranoid Android", "Subterranean Homesick Alien"]
    );
    assert_eq!(setup.status().await["tracks"], json!([]));
    let album = setup.album().await;
    for track in album["tracks"].as_array().unwrap() {
        assert_eq!(track["renditions"].as_array().unwrap().len(), 1, "{track}");
    }
    assert_eq!(setup.stored_files().len(), 12);

    // With audio for everything, asking again queues nothing.
    assert_eq!(setup.request().await["tracks"], json!([]));
    assert!(!setup.fetcher.run_next().await.unwrap());
}

#[tokio::test]
async fn a_track_nothing_matches_fails_with_a_reason_and_can_be_asked_for_again() {
    let setup = setup(vec![FakeSource::new(Behaviour::HasOnlyOtherVersions)]).await;
    setup.request().await;

    setup.fetcher.run_next().await.unwrap();

    let status = setup.status().await;
    assert_eq!(status["tracks"][0]["state"], "failed");
    assert_eq!(
        status["tracks"][0]["error"],
        "Nothing on The Fake Source matches this track."
    );
    assert_eq!(states(&status)[1..], ["queued"; 11]);
    assert_eq!(setup.album().await["tracks"][0]["renditions"], json!([]));
    assert_eq!(setup.stored_files(), Vec::<String>::new());

    // Asking again puts the failed track back in the queue, behind the rest.
    let again = setup.request().await;
    assert_eq!(states(&again), ["queued"; 12]);
    assert_eq!(again["tracks"][0]["error"], Value::Null);
}

#[tokio::test]
async fn a_source_that_cannot_be_reached_passes_on_its_reason() {
    let setup = setup(vec![FakeSource::new(Behaviour::Broken)]).await;
    setup.request().await;

    setup.fetcher.run_next().await.unwrap();

    assert_eq!(
        setup.status().await["tracks"][0]["error"],
        "The Fake Source: it is closed today"
    );
}

#[tokio::test]
async fn a_fetch_that_breaks_off_leaves_nothing_behind() {
    let setup = setup(vec![FakeSource::new(Behaviour::CannotFetch)]).await;
    setup.request().await;

    setup.fetcher.run_next().await.unwrap();

    assert_eq!(
        setup.status().await["tracks"][0]["error"],
        "The Fake Source: the line dropped"
    );
    assert_eq!(setup.stored_files(), Vec::<String>::new());
}

#[tokio::test]
async fn a_file_that_is_not_audio_is_thrown_away() {
    let setup = setup(vec![FakeSource::new(Behaviour::SendsRubbish)]).await;
    setup.request().await;

    setup.fetcher.run_next().await.unwrap();

    let status = setup.status().await;
    assert_eq!(status["tracks"][0]["state"], "failed");
    // The details are in the server's log, not in what people are shown.
    assert_eq!(
        status["tracks"][0]["error"],
        "The server ran into a problem of its own."
    );
    assert_eq!(setup.album().await["tracks"][0]["renditions"], json!([]));
    assert_eq!(setup.stored_files(), Vec::<String>::new());
}

#[tokio::test]
async fn the_next_source_is_tried_when_one_has_nothing() {
    let first = FakeSource::named("first", "The First", Behaviour::HasOnlyOtherVersions);
    let second = FakeSource::named("second", "The Second", Behaviour::HasEverything);
    let setup = setup(vec![first.clone(), second.clone()]).await;
    setup.request().await;

    setup.fetcher.run_next().await.unwrap();

    assert_eq!(first.searched(), ["Airbag"]);
    assert_eq!(second.searched(), ["Airbag"]);
    let album = setup.album().await;
    assert_eq!(album["tracks"][0]["renditions"][0]["provider"], "second");
}

#[tokio::test]
async fn fetches_cut_short_by_a_restart_are_taken_up_again() {
    let setup = setup(vec![FakeSource::new(Behaviour::HasEverything)]).await;
    setup.request().await;
    // The server stops while working on the first track.
    let interrupted = jobs::claim_next(&setup.state.db, Lane::Fill)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(states(&setup.status().await)[0], "running");

    let requeued = jobs::requeue_interrupted(&setup.state.db).await.unwrap();

    assert_eq!(requeued, 1);
    assert_eq!(states(&setup.status().await), ["queued"; 12]);
    // It is still first in line.
    let next = jobs::claim_next(&setup.state.db, Lane::Fill)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(next, interrupted);
}

#[tokio::test]
async fn a_server_with_nowhere_to_fetch_from_says_so() {
    let mut setup = setup(vec![FakeSource::new(Behaviour::HasEverything)]).await;
    setup.state.fetcher = None;
    setup.app = api::router(setup.state.clone());

    let status = setup.status().await;
    assert_eq!(status, json!({ "available": false, "tracks": [] }));

    let (code, body) = post(&setup.app, &setup.fetch_path(), json!({})).await;
    assert_eq!(code, StatusCode::CONFLICT);
    assert_eq!(body["error"]["code"], "fetch_disabled");
}

#[tokio::test]
async fn an_unknown_album_is_not_found_and_strangers_are_turned_away() {
    let setup = setup(vec![FakeSource::new(Behaviour::HasEverything)]).await;
    let unknown = "/api/v1/catalog/albums/00000000-0000-4000-8000-000000000000/fetch";

    let (status, body) = get(&setup.app, unknown).await;
    assert_eq!(status, StatusCode::NOT_FOUND, "{body}");
    let (status, _) = post(&setup.app, unknown, json!({})).await;
    assert_eq!(status, StatusCode::NOT_FOUND);

    for method in ["GET", "POST"] {
        let request = Request::builder()
            .method(method)
            .uri(setup.fetch_path())
            .body(Body::empty())
            .unwrap();
        let (status, _, _) = send_raw_as_is(&setup.app, request).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{method}");
    }
}
