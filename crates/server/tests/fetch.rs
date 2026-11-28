//! Fetching audio for tracks that have none: the queue, the worker and the
//! HTTP API together, with a made-up source standing in for the outside
//! world and a real audio file standing in for what it sends.

mod common;

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use common::{
    ALBUM, MusicFolder, audio_fixture, get, mount_album, post, send, send_raw, send_raw_as_is,
};
use modulo_server::fetch::{
    BoxFuture, Candidate, Fetcher, Lane, Source, SourceError, Wanted, jobs,
};
use modulo_server::storage::AudioStore;
use modulo_server::{AppState, api, auth};
use serde_json::{Value, json};
use wiremock::MockServer;

/// What a made-up source does when asked.
#[derive(Clone, Copy, PartialEq)]
enum Behavior {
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
    behavior: Behavior,
    /// The titles searched for, in order.
    searched: Mutex<Vec<String>>,
}

impl FakeSource {
    fn new(behavior: Behavior) -> Arc<Self> {
        Self::named("fake", "The Fake Source", behavior)
    }

    fn named(key: &'static str, name: &'static str, behavior: Behavior) -> Arc<Self> {
        Arc::new(Self {
            key,
            name,
            behavior,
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
            let offset = match self.behavior {
                Behavior::Broken => return Err(SourceError("it is closed today".to_owned())),
                Behavior::HasOnlyOtherVersions => 60_000,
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
            match self.behavior {
                Behavior::CannotFetch => {
                    return Err(SourceError("the line dropped".to_owned()));
                }
                Behavior::SendsRubbish => std::fs::write(&file, b"not audio at all").unwrap(),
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
    setup_in(sources, None).await
}

/// As [`setup`], with a music folder that fetched audio is saved into.
async fn setup_saving(sources: Vec<Arc<dyn Source>>) -> (Setup, MusicFolder) {
    let music = MusicFolder::new();
    let setup = setup_in(sources, Some(&music)).await;
    (setup, music)
}

async fn setup_in(sources: Vec<Arc<dyn Source>>, music: Option<&MusicFolder>) -> Setup {
    let musicbrainz = MockServer::start().await;
    mount_album(&musicbrainz).await;
    let audio_folder = tempfile::tempdir().unwrap();

    let mut state = match music {
        Some(folder) => common::state_with_music(&musicbrainz, folder).await,
        None => common::state(&musicbrainz).await,
    };
    state.audio = Arc::new(AudioStore::new(audio_folder.path().to_owned()));
    let fetcher = Arc::new(
        Fetcher::new(state.db.clone(), Arc::clone(&state.audio), sources)
            .with_music_folder(state.local.clone(), music.is_some()),
    );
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
    let setup = setup(vec![FakeSource::new(Behavior::HasEverything)]).await;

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
    let source = FakeSource::new(Behavior::HasEverything);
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
    let setup = setup(vec![FakeSource::new(Behavior::HasEverything)]).await;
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
    let source = FakeSource::new(Behavior::HasEverything);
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
    let setup = setup(vec![FakeSource::new(Behavior::HasOnlyOtherVersions)]).await;
    setup.request().await;

    setup.fetcher.run_next().await.unwrap();

    let status = setup.status().await;
    assert_eq!(status["tracks"][0]["state"], "failed");
    assert_eq!(
        status["tracks"][0]["error"],
        "Nothing on The Fake Source matches this track."
    );
    // When it failed, for telling it from an upgrade of the track.
    assert!(
        status["tracks"][0]["finished_at"]
            .as_i64()
            .is_some_and(|at| at > 0)
    );
    assert_eq!(status["tracks"][1]["finished_at"], Value::Null);
    assert_eq!(states(&status)[1..], ["queued"; 11]);
    assert_eq!(setup.album().await["tracks"][0]["renditions"], json!([]));
    assert_eq!(setup.stored_files(), Vec::<String>::new());

    // Asking again puts the failed track back in the queue, behind the rest.
    let again = setup.request().await;
    assert_eq!(states(&again), ["queued"; 12]);
    assert_eq!(again["tracks"][0]["error"], Value::Null);
    assert_eq!(again["tracks"][0]["finished_at"], Value::Null);
}

#[tokio::test]
async fn a_source_that_cannot_be_reached_passes_on_its_reason() {
    let setup = setup(vec![FakeSource::new(Behavior::Broken)]).await;
    setup.request().await;

    setup.fetcher.run_next().await.unwrap();

    assert_eq!(
        setup.status().await["tracks"][0]["error"],
        "The Fake Source: it is closed today"
    );
}

#[tokio::test]
async fn a_fetch_that_breaks_off_leaves_nothing_behind() {
    let setup = setup(vec![FakeSource::new(Behavior::CannotFetch)]).await;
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
    let setup = setup(vec![FakeSource::new(Behavior::SendsRubbish)]).await;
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
    let first = FakeSource::named("first", "The First", Behavior::HasOnlyOtherVersions);
    let second = FakeSource::named("second", "The Second", Behavior::HasEverything);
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
    let setup = setup(vec![FakeSource::new(Behavior::HasEverything)]).await;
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
    let mut setup = setup(vec![FakeSource::new(Behavior::HasEverything)]).await;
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
    let setup = setup(vec![FakeSource::new(Behavior::HasEverything)]).await;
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

#[tokio::test]
async fn saved_into_the_music_folder_a_track_is_filed_and_tagged_as_the_catalog_has_it() {
    let (setup, music) = setup_saving(vec![FakeSource::new(Behavior::HasEverything)]).await;
    setup.request().await;

    assert!(setup.fetcher.run_next().await.unwrap());

    let album = setup.album().await;
    let airbag = &album["tracks"][0];
    let renditions = airbag["renditions"].as_array().unwrap();
    assert_eq!(renditions.len(), 1, "{renditions:?}");
    assert_eq!(renditions[0]["provider"], "local");
    assert_eq!(renditions[0]["codec"], "opus");
    // Nothing is left in the server's own folder.
    assert_eq!(setup.stored_files(), Vec::<String>::new());

    let file = music.path("Radiohead/OK Computer/01 Airbag.opus");
    let tags = modulo_core::tags::read_tags(&file).unwrap();
    assert_eq!(tags.title.as_deref(), Some("Airbag"));
    assert_eq!(tags.artist.as_deref(), Some("Radiohead"));
    assert_eq!(tags.album.as_deref(), Some("OK Computer"));
    assert_eq!(tags.album_artist.as_deref(), Some("Radiohead"));
    assert_eq!(tags.track_number, Some(1));
    assert_eq!(
        tags.musicbrainz.recording.map(|id| id.to_string()),
        airbag["musicbrainz_id"].as_str().map(str::to_owned)
    );
    assert_eq!(
        tags.musicbrainz.release_group.map(|id| id.to_string()),
        Some(ALBUM.to_owned())
    );

    // A scan finds the file as it was recorded, and leaves it be.
    let report = setup.state.local.as_ref().unwrap().scan().await.unwrap();
    assert_eq!(
        (report.files, report.unchanged, report.added, report.removed),
        (1, 1, 0, 0),
        "{report:?}"
    );
    assert_eq!(
        setup.album().await["tracks"][0]["renditions"],
        json!(renditions)
    );

    // It streams from the music folder.
    let stream = format!(
        "/api/v1/catalog/tracks/{}/stream",
        airbag["id"].as_str().unwrap()
    );
    let (status, _, bytes) = send_raw(
        &setup.app,
        Request::get(&stream).body(Body::empty()).unwrap(),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(bytes, std::fs::read(&file).unwrap());

    // Saved for whoever asked, it is not handed to every new account the
    // way the owner's own files are.
    let sam = modulo_server::auth::store::create_user(&setup.state.db, "sam", "!", false)
        .await
        .unwrap();
    modulo_server::library::welcome(&setup.state.db, sam.id)
        .await
        .unwrap();
    let sams: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM library_album WHERE account_id = ?")
        .bind(sam.id)
        .fetch_one(&setup.state.db)
        .await
        .unwrap();
    assert_eq!(sams, 0);
}

#[tokio::test]
async fn a_file_already_in_the_saved_track_s_place_is_left_alone() {
    let (setup, music) = setup_saving(vec![FakeSource::new(Behavior::HasEverything)]).await;
    music.write("Radiohead/OK Computer/01 Airbag.opus", b"the owner's own");
    setup.request().await;

    assert!(setup.fetcher.run_next().await.unwrap());

    let album = setup.album().await;
    assert_eq!(
        album["tracks"][0]["renditions"][0]["provider"], "local",
        "{album}"
    );
    assert_eq!(
        std::fs::read(music.path("Radiohead/OK Computer/01 Airbag.opus")).unwrap(),
        b"the owner's own"
    );
    assert!(
        music
            .path("Radiohead/OK Computer/01 Airbag (2).opus")
            .is_file()
    );
}

#[tokio::test]
async fn audio_the_music_folder_cannot_take_is_kept_by_the_server() {
    let (setup, music) = setup_saving(vec![FakeSource::new(Behavior::HasEverything)]).await;
    // A file where the artist's folder would go.
    music.write("Radiohead", b"not a folder");
    setup.request().await;

    assert!(setup.fetcher.run_next().await.unwrap());

    let album = setup.album().await;
    assert_eq!(album["tracks"][0]["renditions"][0]["provider"], "fake");
    assert_eq!(setup.stored_files().len(), 1);
}

#[tokio::test]
async fn audio_of_a_song_nobody_keeps_stays_out_of_the_music_folder() {
    let (setup, music) = setup_saving(vec![FakeSource::new(Behavior::HasEverything)]).await;
    setup.request().await;
    // Out of the library before its audio arrives: what comes is a cache,
    // which the server keeps where it can let it go (docs/persistence.md).
    let (status, _) = common::send(
        &setup.app,
        axum::http::Request::delete(format!("/api/v1/me/albums/{}", setup.album))
            .body(axum::body::Body::empty())
            .unwrap(),
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT);

    assert!(setup.fetcher.run_next().await.unwrap());

    let album = setup.album().await;
    assert_eq!(album["tracks"][0]["renditions"][0]["provider"], "fake");
    assert_eq!(setup.stored_files().len(), 1);
    assert!(!music.path("Radiohead").exists());
}

#[tokio::test]
async fn asking_for_a_playlist_queues_its_tracks_without_audio_for_those_who_may_see_it() {
    let setup = setup(vec![FakeSource::new(Behavior::HasEverything)]).await;
    let album = setup.album().await;
    let tracks: Vec<&str> = album["tracks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|track| track["id"].as_str().unwrap())
        .collect();
    let (_, mix) = post(&setup.app, "/api/v1/playlists", json!({ "name": "Mix" })).await;
    let mix = mix["id"].as_str().unwrap();
    // The third track, the first, and the third again.
    for track in [tracks[2], tracks[0], tracks[2]] {
        let (status, body) = post(
            &setup.app,
            &format!("/api/v1/playlists/{mix}/tracks"),
            json!({ "track_id": track }),
        )
        .await;
        assert!(status.is_success(), "{body}");
    }
    let path = format!("/api/v1/playlists/{mix}/fetch");

    let (status, before) = get(&setup.app, &path).await;
    assert_eq!(status, StatusCode::OK, "{before}");
    assert_eq!(before, json!({ "available": true, "tracks": [] }));

    let (status, asked) = post(&setup.app, &path, json!({})).await;
    assert_eq!(status, StatusCode::OK, "{asked}");
    // Each track once, in the playlist's order.
    assert_eq!(states(&asked), ["queued"; 2]);
    assert_eq!(asked["tracks"][0]["track_id"], tracks[2]);
    assert_eq!(asked["tracks"][1]["track_id"], tracks[0]);
    let (_, again) = post(&setup.app, &path, json!({})).await;
    assert_eq!(again, asked);
    let jobs: u32 = sqlx::query_scalar("SELECT COUNT(*) FROM fetch_job")
        .fetch_one(&setup.state.db)
        .await
        .unwrap();
    assert_eq!(jobs, 2);

    // Fetched, a track is no longer listed.
    assert!(setup.fetcher.run_next().await.unwrap());
    let (_, after) = get(&setup.app, &path).await;
    assert_eq!(states(&after), ["queued"]);
    assert_eq!(after["tracks"][0]["track_id"], tracks[0]);

    // Someone it is not shared with is told there is no such playlist, as
    // is anyone asking about one that does not exist.
    let sam = auth::store::create_user(&setup.state.db, "sam", "!", false)
        .await
        .unwrap();
    auth::store::create_session(&setup.state.db, sam.id, &auth::hash_token("sam"), "x")
        .await
        .unwrap();
    for method in ["GET", "POST"] {
        let request = Request::builder()
            .method(method)
            .uri(&path)
            .header(header::AUTHORIZATION, "Bearer sam")
            .body(Body::empty())
            .unwrap();
        let (status, body) = send(&setup.app, request).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{method} {body}");
    }
    let unknown = "/api/v1/playlists/00000000-0000-4000-8000-000000000000/fetch";
    let (status, _) = post(&setup.app, unknown, json!({})).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
}
