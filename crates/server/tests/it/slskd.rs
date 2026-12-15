//! Soulseek through slskd, against a stand-in for slskd's HTTP API.
//!
//! The answers below follow the shape of slskd's API (version 0). They were
//! written from its documentation, not recorded from a running slskd.

use std::collections::HashSet;
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use modulo_server::fetch::progress::{Report, Transfer};
use modulo_server::fetch::slskd::{self, Polling, Slskd};
use modulo_server::fetch::{Candidate, Lane, Source, Wanted};
use serde_json::json;
use wiremock::matchers::{body_json, body_partial_json, header, method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

const KEY: &str = "slskd-test-key";
const FLAC: &str = r"@@music\Radiohead\OK Computer\02 Paranoid Android.flac";
const MP3: &str = "Music/OK Computer/02 - Paranoid Android.mp3";

fn wanted() -> Wanted {
    Wanted {
        title: "Paranoid Android".into(),
        artist: "Radiohead".into(),
        duration_ms: Some(383_000),
        album: None,
    }
}

fn quick(slskd: Slskd) -> Slskd {
    slskd.with_polling(Polling {
        search: Duration::from_millis(1),
        download: Duration::from_millis(1),
        busy: Duration::from_millis(1),
        stop_after: Duration::from_millis(200),
        stopping: Duration::from_millis(200),
    })
}

async fn slskd(downloads: &Path, time_limit: Option<Duration>) -> (MockServer, Slskd) {
    let server = MockServer::start().await;
    let source = Slskd::new(&server.uri(), KEY, downloads.to_owned(), time_limit).unwrap();
    (server, quick(source))
}

async fn mount_search(server: &MockServer) {
    Mock::given(method("POST"))
        .and(path("/api/v0/searches"))
        .and(header("X-API-Key", KEY))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "id": "search-1", "searchText": "Radiohead Paranoid Android",
            "state": "InProgress", "isComplete": false
        })))
        .mount(server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v0/searches/search-1"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "id": "search-1", "state": "Completed, TimedOut", "isComplete": true,
            "endedAt": "2026-11-24T19:32:50Z"
        })))
        .mount(server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v0/searches/search-1/responses"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([
            {
                "username": "quick_mp3s", "hasFreeUploadSlot": true,
                "queueLength": 0, "uploadSpeed": 900000, "fileCount": 2,
                "files": [
                    { "filename": MP3, "size": 9_200_000, "bitRate": 320,
                      "length": 383, "extension": "mp3" },
                    { "filename": "Music/OK Computer/cover.jpg", "size": 80_000 }
                ]
            },
            {
                "username": "lossless_lover", "hasFreeUploadSlot": false,
                "queueLength": 3, "uploadSpeed": 400000, "fileCount": 2,
                "files": [
                    { "filename": FLAC, "size": 40_000, "sampleRate": 44100,
                      "bitDepth": 16, "length": 384 },
                    { "filename": r"@@music\Radiohead\OK Computer\album.cue", "size": 900 }
                ]
            }
        ])))
        .mount(server)
        .await;
    Mock::given(method("DELETE"))
        .and(path("/api/v0/searches/search-1"))
        .respond_with(ResponseTemplate::new(204))
        .mount(server)
        .await;
}

fn transfers(state: &str) -> ResponseTemplate {
    ResponseTemplate::new(200).set_body_json(json!({
        "username": "lossless_lover",
        "directories": [{
            "directory": r"@@music\Radiohead\OK Computer",
            "files": [{
                "id": "transfer-1", "username": "lossless_lover",
                "filename": FLAC, "size": 40_000, "state": state,
                "requestedAt": "2026-11-17T20:00:00"
            }]
        }]
    }))
}

async fn found_flac(source: &Slskd, server: &MockServer) -> Candidate {
    mount_search(server).await;
    source.find(&wanted()).await.unwrap().remove(0)
}

#[tokio::test]
async fn search_results_are_ranked_lossless_first_and_only_audio_counts() {
    let downloads = tempfile::tempdir().unwrap();
    let (server, source) = slskd(downloads.path(), None).await;
    mount_search(&server).await;

    let candidates = source.find(&wanted()).await.unwrap();

    assert_eq!(source.lane(), Lane::Upgrade);
    let titles: Vec<&str> = candidates.iter().map(|c| c.title.as_str()).collect();
    assert_eq!(titles, ["02 Paranoid Android", "02 - Paranoid Android"]);
    let flac = &candidates[0];
    let quality = flac.quality.as_ref().unwrap();
    assert_eq!((quality.codec.as_str(), quality.lossless), ("flac", true));
    assert_eq!(
        (quality.bit_depth, quality.sample_rate_hz),
        (Some(16), Some(44_100))
    );
    assert_eq!(flac.duration_ms, Some(384_000));
    assert_eq!(flac.size_bytes, Some(40_000));
    assert_eq!(flac.detail.as_deref(), Some("lossless_lover, 3 waiting"));
    assert_eq!(
        candidates[1].detail.as_deref(),
        Some("quick_mp3s, a free slot")
    );
    assert_eq!(
        candidates[1].quality.as_ref().unwrap().bitrate_kbps,
        Some(320)
    );
}

/// A search that finds Secret Knock four times: in a folder of the album's
/// instrumentals, named as its instrumental, as the song, and as the song
/// in the album's folder under a sharer's own folder of instrumentals.
async fn mount_secret_knock_search(server: &MockServer) {
    Mock::given(method("POST"))
        .and(path("/api/v0/searches"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "id": "search-2", "state": "InProgress", "isComplete": false
        })))
        .mount(server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v0/searches/search-2"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "id": "search-2", "state": "Completed", "isComplete": true,
            "endedAt": "2026-12-04T19:32:50Z"
        })))
        .mount(server)
        .await;
    let file = |name: &str, extension: &str| {
        json!({ "filename": name, "size": 30_000_000, "length": 213,
                "sampleRate": 44100, "bitDepth": 16, "bitRate": 320,
                "extension": extension })
    };
    let sharer = |name: &str, files: serde_json::Value| {
        json!({ "username": name, "hasFreeUploadSlot": true, "queueLength": 0,
                "uploadSpeed": 900000, "files": files })
    };
    Mock::given(method("GET"))
        .and(path("/api/v0/searches/search-2/responses"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([
            sharer(
                "beats",
                json!([file(
                    r"@@music\Aesop Rock\Black Hole Superette Instrumentals\01 Secret Knock.flac",
                    "flac"
                )])
            ),
            sharer(
                "loops",
                json!([file(
                    "Music/Aesop Rock - Black Hole Superette/01 Secret Knock (Instrumental).flac",
                    "flac"
                )])
            ),
            sharer(
                "fan",
                json!([file(
                    "Music/Aesop Rock - Black Hole Superette/01 Secret Knock.mp3",
                    "mp3"
                )])
            ),
            sharer(
                "shelf",
                json!([file(
                    "Instrumental Hip Hop/Aesop Rock - Black Hole Superette/01 Secret Knock.flac",
                    "flac"
                )])
            ),
        ])))
        .mount(server)
        .await;
    Mock::given(method("DELETE"))
        .and(path("/api/v0/searches/search-2"))
        .respond_with(ResponseTemplate::new(204))
        .mount(server)
        .await;
}

#[tokio::test]
async fn instrumentals_are_not_offered_for_the_song_nor_the_song_for_one() {
    let downloads = tempfile::tempdir().unwrap();
    let (server, source) = slskd(downloads.path(), None).await;
    mount_secret_knock_search(&server).await;
    let secret_knock = Wanted {
        title: "Secret Knock".into(),
        artist: "Aesop Rock".into(),
        duration_ms: Some(212_533),
        album: None,
    };
    let sharers = |candidates: Vec<Candidate>| -> Vec<String> {
        candidates
            .into_iter()
            .map(|candidate| {
                candidate
                    .detail
                    .unwrap()
                    .split(',')
                    .next()
                    .unwrap()
                    .to_owned()
            })
            .collect()
    };

    // The track's own search, and the album's, find the song alone: a
    // folder above the album's is the sharer's own sorting.
    let found = source.find(&secret_knock).await.unwrap();
    assert_eq!(sharers(found), ["shelf", "fan"]);
    let on_album = Wanted {
        album: Some("Black Hole Superette".into()),
        ..secret_knock.clone()
    };
    let found = source.find(&on_album).await.unwrap();
    assert_eq!(sharers(found), ["shelf", "fan"]);

    // And the instrumental, when that is the track, alone.
    let instrumental = Wanted {
        title: "Secret Knock (instrumental)".into(),
        ..secret_knock
    };
    let found = source.find(&instrumental).await.unwrap();
    assert_eq!(sharers(found), ["beats", "loops"]);
}

#[tokio::test]
async fn a_chosen_file_is_downloaded_and_copied_out_of_slskds_folder() {
    let downloads = tempfile::tempdir().unwrap();
    // Where slskd puts it: a folder named after the one it was in.
    std::fs::create_dir_all(downloads.path().join("OK Computer")).unwrap();
    std::fs::write(
        downloads
            .path()
            .join("OK Computer/02 Paranoid Android.flac"),
        vec![7u8; 40_000],
    )
    .unwrap();
    let (server, source) = slskd(downloads.path(), None).await;
    let candidate = found_flac(&source, &server).await;

    // Not asked for yet; asked for; then under way; then done.
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(ResponseTemplate::new(404))
        .up_to_n_times(1)
        .with_priority(1)
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .and(body_json(json!([{ "filename": FLAC, "size": 40_000 }])))
        .respond_with(ResponseTemplate::new(201))
        .expect(1)
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(transfers("InProgress"))
        .up_to_n_times(2)
        .with_priority(2)
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(transfers("Completed, Succeeded"))
        .with_priority(3)
        .mount(&server)
        .await;

    let work = tempfile::tempdir().unwrap();
    let file = source.fetch(&candidate, work.path()).await.unwrap();

    assert_eq!(file, work.path().join("02 Paranoid Android.flac"));
    assert_eq!(std::fs::read(&file).unwrap().len(), 40_000);
    // slskd keeps its own copy.
    assert!(
        downloads
            .path()
            .join("OK Computer/02 Paranoid Android.flac")
            .exists()
    );
}

/// slskd calls a download succeeded before it has moved the file out of its
/// incomplete folder: a copy, when the two are separate mounts.
#[tokio::test]
async fn a_file_slskd_is_still_moving_is_waited_for() {
    let downloads = tempfile::tempdir().unwrap();
    let server = MockServer::start().await;
    let source = Slskd::new(&server.uri(), KEY, downloads.path().to_owned(), None)
        .unwrap()
        .with_polling(Polling {
            search: Duration::from_millis(1),
            download: Duration::from_millis(10),
            busy: Duration::from_millis(1),
            stop_after: Duration::from_millis(200),
            stopping: Duration::from_millis(200),
        });
    let candidate = found_flac(&source, &server).await;
    // Said to have succeeded when a part of it has been moved.
    let file = downloads
        .path()
        .join("OK Computer/02 Paranoid Android.flac");
    let moving = PartlyMoved {
        file: file.clone(),
        said: Arc::new(AtomicBool::new(false)),
    };
    let said = Arc::clone(&moving.said);
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(moving)
        .mount(&server)
        .await;

    let work = tempfile::tempdir().unwrap();
    let fetch = source.fetch(&candidate, work.path());
    tokio::pin!(fetch);
    tokio::select! {
        fetched = &mut fetch => panic!("done before slskd said so: {fetched:?}"),
        () = crate::support::until("slskd to say the download succeeded", || async {
            said.load(Ordering::SeqCst)
        }) => {}
    }
    // What is there so far is neither taken nor given up on...
    let waited = tokio::time::timeout(Duration::from_millis(50), &mut fetch).await;
    assert!(waited.is_err(), "{waited:?}");
    // ...and the file is taken once it is whole.
    std::fs::write(&file, vec![7u8; 40_000]).unwrap();
    let fetched = fetch.await.unwrap();

    assert_eq!(std::fs::read(&fetched).unwrap().len(), 40_000);
}

/// slskd answering that the download succeeded, having moved only part of
/// `file` out of its incomplete folder by then.
struct PartlyMoved {
    file: std::path::PathBuf,
    said: Arc<AtomicBool>,
}

impl wiremock::Respond for PartlyMoved {
    fn respond(&self, _: &wiremock::Request) -> ResponseTemplate {
        if !self.said.swap(true, Ordering::SeqCst) {
            std::fs::create_dir_all(self.file.parent().unwrap()).unwrap();
            std::fs::write(&self.file, vec![7u8; 15_000]).unwrap();
        }
        transfers("Completed, Succeeded")
    }
}

#[tokio::test]
async fn a_download_slskd_already_has_is_waited_for_not_asked_for_again() {
    let downloads = tempfile::tempdir().unwrap();
    std::fs::write(
        downloads.path().join("02 Paranoid Android.flac"),
        vec![1u8; 40_000],
    )
    .unwrap();
    let (server, source) = slskd(downloads.path(), None).await;
    let candidate = found_flac(&source, &server).await;
    Mock::given(method("POST"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(ResponseTemplate::new(201))
        .expect(0)
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(transfers("Completed, Succeeded"))
        .mount(&server)
        .await;

    let work = tempfile::tempdir().unwrap();
    assert!(source.fetch(&candidate, work.path()).await.is_ok());
}

#[tokio::test]
async fn a_refused_download_says_so() {
    let downloads = tempfile::tempdir().unwrap();
    let (server, source) = slskd(downloads.path(), None).await;
    let candidate = found_flac(&source, &server).await;
    Mock::given(method("POST"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(ResponseTemplate::new(201))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(ResponseTemplate::new(404))
        .up_to_n_times(1)
        .with_priority(1)
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(transfers("Completed, Rejected"))
        .with_priority(2)
        .mount(&server)
        .await;

    let work = tempfile::tempdir().unwrap();
    let error = source.fetch(&candidate, work.path()).await.unwrap_err();

    assert_eq!(
        error.0,
        "The download from lossless_lover did not finish: completed, rejected."
    );
}

#[tokio::test]
async fn a_download_nothing_arrives_for_is_stopped() {
    let downloads = tempfile::tempdir().unwrap();
    let (server, source) = slskd(downloads.path(), Some(Duration::from_millis(30))).await;
    let candidate = found_flac(&source, &server).await;
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(transfers("Queued, Remotely"))
        .mount(&server)
        .await;
    Mock::given(method("DELETE"))
        .and(path(
            "/api/v0/transfers/downloads/lossless_lover/transfer-1",
        ))
        .respond_with(ResponseTemplate::new(204))
        .expect(1)
        .mount(&server)
        .await;

    let work = tempfile::tempdir().unwrap();
    let error = source.fetch(&candidate, work.path()).await.unwrap_err();

    assert_eq!(
        error.0,
        "Nothing arrived from lossless_lover for too long, so the download was stopped."
    );
}

#[tokio::test]
async fn a_download_waiting_behind_another_from_the_same_person_is_not_given_up_on() {
    let downloads = tempfile::tempdir().unwrap();
    std::fs::create_dir_all(downloads.path().join("OK Computer")).unwrap();
    std::fs::write(
        downloads
            .path()
            .join("OK Computer/02 Paranoid Android.flac"),
        vec![7u8; 40_000],
    )
    .unwrap();
    let limit = Duration::from_millis(150);
    let (server, source) = slskd(downloads.path(), Some(limit)).await;
    let candidate = found_flac(&source, &server).await;
    // They send another file of ours for a while, longer than the limit,
    // and then this one.
    let started = std::time::Instant::now();
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(move |_: &wiremock::Request| {
            let elapsed = started.elapsed();
            let ours = if elapsed < limit * 4 {
                "Queued, Remotely"
            } else {
                "Completed, Succeeded"
            };
            ResponseTemplate::new(200).set_body_json(json!({
                "username": "lossless_lover",
                "directories": [{
                    "directory": r"@@music\Radiohead\OK Computer",
                    "files": [
                        {
                            "id": "transfer-0", "username": "lossless_lover",
                            "filename": r"@@music\Radiohead\OK Computer\01 Airbag.flac",
                            "size": 50_000_000, "state": "InProgress",
                            "bytesTransferred": elapsed.as_micros() as u64,
                            "requestedAt": "2026-11-17T19:59:00"
                        },
                        {
                            "id": "transfer-1", "username": "lossless_lover",
                            "filename": FLAC, "size": 40_000, "state": ours,
                            "requestedAt": "2026-11-17T20:00:00"
                        }
                    ]
                }]
            }))
        })
        .mount(&server)
        .await;
    let said = Arc::new(Mutex::new(Vec::new()));
    let report = Report::none().and_gives_up({
        let said = Arc::clone(&said);
        move |at| said.lock().unwrap().push(at)
    });

    let work = tempfile::tempdir().unwrap();
    let file = source
        .fetch_reporting(&candidate, work.path(), &report)
        .await
        .unwrap();

    assert_eq!(std::fs::read(&file).unwrap().len(), 40_000);
    // When it would give up was said as the other file arrived.
    assert!(said.lock().unwrap().len() > 1);
}

#[tokio::test]
async fn several_people_are_downloaded_from_at_once() {
    let downloads = tempfile::tempdir().unwrap();
    let (_server, source) = slskd(downloads.path(), None).await;
    assert!(source.spreads());
    assert_eq!(source.downloads_at_once(), slskd::DEFAULT_DOWNLOADS_AT_ONCE);
    let source = source.downloading_at_once(2);
    assert_eq!(source.downloads_at_once(), 2);
    let source = source.downloading_at_once(100);
    assert_eq!(source.downloads_at_once(), slskd::MOST_DOWNLOADS_AT_ONCE);
}

#[tokio::test]
async fn a_finished_file_that_cannot_be_found_is_not_taken_from_elsewhere() {
    let downloads = tempfile::tempdir().unwrap();
    let (server, source) = slskd(&downloads.path().join("slskd"), None).await;
    std::fs::create_dir_all(downloads.path().join("slskd")).unwrap();
    // The same name and size, but outside slskd's folder.
    std::fs::write(
        downloads.path().join("02 Paranoid Android.flac"),
        vec![1u8; 40_000],
    )
    .unwrap();
    let candidate = found_flac(&source, &server).await;
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(transfers("Completed, Succeeded"))
        .mount(&server)
        .await;

    let work = tempfile::tempdir().unwrap();
    let error = source.fetch(&candidate, work.path()).await.unwrap_err();

    assert!(error.0.contains("not in its downloads folder"), "{error}");
}

/// Checked against slskd's `application` state, which any key may read; the
/// answer is shaped like slskd 0.26.2's State record. Its `server` endpoint
/// is for Administrator keys only, so here it refuses, as it did a real
/// ReadWrite key.
#[tokio::test]
async fn checking_slskd_says_whether_it_is_signed_in() {
    let downloads = tempfile::tempdir().unwrap();
    let (server, source) = slskd(downloads.path(), None).await;
    let state = |logged_in: bool| {
        ResponseTemplate::new(200).set_body_json(json!({
            "version": { "full": "0.26.2", "current": "0.26.2" },
            "pendingReconnect": false, "pendingRestart": false,
            "server": {
                "address": "server.slsknet.org", "state": "Connected, LoggedIn",
                "isConnected": true, "isLoggedIn": logged_in, "isTransitioning": false
            },
            "user": { "username": "modulo" },
            "shares": {}, "rooms": [], "users": []
        }))
    };
    Mock::given(method("GET"))
        .and(path("/api/v0/server"))
        .respond_with(ResponseTemplate::new(403))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v0/application"))
        .respond_with(state(true))
        .up_to_n_times(1)
        .with_priority(1)
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v0/application"))
        .respond_with(state(false))
        .up_to_n_times(1)
        .with_priority(2)
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v0/application"))
        .respond_with(ResponseTemplate::new(401))
        .with_priority(3)
        .mount(&server)
        .await;

    assert_eq!(
        source.check().await.unwrap(),
        "slskd is signed in to Soulseek as modulo."
    );
    assert_eq!(
        source.check().await.unwrap_err().0,
        "slskd answers, but is not signed in to Soulseek."
    );
    assert_eq!(
        source.check().await.unwrap_err().0,
        "slskd turned the server away: check the API key."
    );
}

#[tokio::test]
async fn slskd_that_cannot_be_reached_says_so() {
    let downloads = tempfile::tempdir().unwrap();
    let source =
        quick(Slskd::new("http://127.0.0.1:9", KEY, downloads.path().to_owned(), None).unwrap());
    let error = source.find(&wanted()).await.unwrap_err();
    assert_eq!(error.0, "slskd could not be reached.");
    // Nothing about the key leaks into what people are told.
    assert!(!format!("{error:?}").contains(KEY));
}

/// What slskd says of a download, with more about it than [`transfers`].
fn transfer_with(state: &str, more: serde_json::Value) -> ResponseTemplate {
    let mut file = json!({
        "id": "transfer-1", "username": "lossless_lover",
        "filename": FLAC, "size": 40_000, "state": state,
        "requestedAt": "2026-11-17T20:00:00"
    });
    for (key, value) in more.as_object().unwrap() {
        file[key] = value.clone();
    }
    ResponseTemplate::new(200).set_body_json(json!({
        "username": "lossless_lover",
        "directories": [{ "directory": r"@@music\Radiohead\OK Computer", "files": [file] }]
    }))
}

/// A report that keeps what it is told, each change once.
fn listening() -> (Report, Arc<Mutex<Vec<Transfer>>>) {
    let heard = Arc::new(Mutex::new(Vec::new()));
    let report = Report::new({
        let heard = Arc::clone(&heard);
        move |transfer| {
            let mut heard = heard.lock().unwrap();
            if heard.last() != Some(&transfer) {
                heard.push(transfer);
            }
        }
    });
    (report, heard)
}

#[tokio::test]
async fn a_download_says_its_place_in_line_and_how_far_it_has_got() {
    let downloads = tempfile::tempdir().unwrap();
    std::fs::create_dir_all(downloads.path().join("OK Computer")).unwrap();
    std::fs::write(
        downloads
            .path()
            .join("OK Computer/02 Paranoid Android.flac"),
        vec![7u8; 40_000],
    )
    .unwrap();
    let (server, source) = slskd(downloads.path(), None).await;
    let candidate = found_flac(&source, &server).await;
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(ResponseTemplate::new(404))
        .up_to_n_times(1)
        .with_priority(1)
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(ResponseTemplate::new(201))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(transfer_with("Requested", json!({})))
        .up_to_n_times(1)
        .with_priority(2)
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(transfer_with(
            "Queued, Remotely",
            json!({ "placeInQueue": 12 }),
        ))
        .up_to_n_times(2)
        .with_priority(3)
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(transfer_with(
            "InProgress",
            json!({ "bytesTransferred": 10_000, "averageSpeed": 2500.7, "placeInQueue": null }),
        ))
        .up_to_n_times(1)
        .with_priority(4)
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(transfer_with(
            "Completed, Succeeded",
            json!({ "bytesTransferred": 40_000 }),
        ))
        .with_priority(5)
        .mount(&server)
        .await;
    let (report, heard) = listening();

    let work = tempfile::tempdir().unwrap();
    source
        .fetch_reporting(&candidate, work.path(), &report)
        .await
        .unwrap();

    assert_eq!(
        *heard.lock().unwrap(),
        [
            Transfer::Starting,
            Transfer::Queued {
                place: Some(12),
                remote: true
            },
            Transfer::Downloading {
                done_bytes: 10_000,
                total_bytes: Some(40_000),
                bytes_per_second: Some(2500),
                peers: None
            },
        ]
    );
}

#[tokio::test]
async fn files_one_person_shares_are_fetched_together_and_a_stop_drops_them() {
    let downloads = tempfile::tempdir().unwrap();
    let (server, source) = slskd(downloads.path(), None).await;
    let candidate = found_flac(&source, &server).await;
    assert_eq!(
        source.batch_key(&candidate).as_deref(),
        Some("lossless_lover")
    );
    assert_eq!(source.time_limit(), Some(slskd::DEFAULT_TIME_LIMIT));
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(transfers("Queued, Remotely"))
        .mount(&server)
        .await;
    Mock::given(method("DELETE"))
        .and(path(
            "/api/v0/transfers/downloads/lossless_lover/transfer-1",
        ))
        .respond_with(ResponseTemplate::new(204))
        .expect(1)
        .mount(&server)
        .await;

    source.cancel(&candidate).await;
}

#[tokio::test]
async fn a_finished_download_is_not_dropped_when_stopped() {
    let downloads = tempfile::tempdir().unwrap();
    let (server, source) = slskd(downloads.path(), None).await;
    let candidate = found_flac(&source, &server).await;
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(transfers("Completed, Succeeded"))
        .mount(&server)
        .await;
    Mock::given(method("DELETE"))
        .respond_with(ResponseTemplate::new(204))
        .expect(0)
        .mount(&server)
        .await;

    source.cancel(&candidate).await;
}

#[tokio::test]
async fn slskd_too_busy_to_queue_a_download_is_asked_again() {
    let downloads = tempfile::tempdir().unwrap();
    std::fs::write(
        downloads.path().join("02 Paranoid Android.flac"),
        vec![7u8; 40_000],
    )
    .unwrap();
    let (server, source) = slskd(downloads.path(), None).await;
    let candidate = found_flac(&source, &server).await;
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(ResponseTemplate::new(404))
        .up_to_n_times(1)
        .with_priority(1)
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(transfers("Completed, Succeeded"))
        .with_priority(2)
        .mount(&server)
        .await;
    // slskd queues two downloads at a time, for everyone using it.
    Mock::given(method("POST"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(ResponseTemplate::new(429))
        .up_to_n_times(2)
        .with_priority(1)
        .expect(2)
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(ResponseTemplate::new(201))
        .with_priority(2)
        .expect(1)
        .mount(&server)
        .await;

    let work = tempfile::tempdir().unwrap();
    assert!(source.fetch(&candidate, work.path()).await.is_ok());
}

#[tokio::test]
async fn slskd_that_stays_too_busy_says_so() {
    let downloads = tempfile::tempdir().unwrap();
    let (server, source) = slskd(downloads.path(), None).await;
    let candidate = found_flac(&source, &server).await;
    Mock::given(method("GET"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(ResponseTemplate::new(404))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/v0/transfers/downloads/lossless_lover"))
        .respond_with(ResponseTemplate::new(429))
        .expect(20)
        .mount(&server)
        .await;

    let work = tempfile::tempdir().unwrap();
    let error = source.fetch(&candidate, work.path()).await.unwrap_err();

    assert_eq!(
        error.0,
        "slskd was too busy with other requests to take this one for a minute."
    );
}

#[tokio::test]
async fn a_search_slskd_is_too_busy_to_start_is_asked_again() {
    let downloads = tempfile::tempdir().unwrap();
    let (server, source) = slskd(downloads.path(), None).await;
    // slskd starts one search at a time, for everyone using it.
    Mock::given(method("POST"))
        .and(path("/api/v0/searches"))
        .respond_with(ResponseTemplate::new(429))
        .up_to_n_times(1)
        .with_priority(1)
        .expect(1)
        .mount(&server)
        .await;
    mount_search(&server).await;

    assert_eq!(source.find(&wanted()).await.unwrap().len(), 2);
}

/// Requests of one kind under way at once at a stand-in for slskd, and the
/// most there ever were.
#[derive(Default)]
struct Crowd {
    now: AtomicUsize,
    most: AtomicUsize,
    seen: AtomicUsize,
}

impl Crowd {
    async fn through(&self) {
        let now = self.now.fetch_add(1, Ordering::SeqCst) + 1;
        self.most.fetch_max(now, Ordering::SeqCst);
        self.seen.fetch_add(1, Ordering::SeqCst);
        // Long enough for every other request sent at once to arrive.
        tokio::time::sleep(Duration::from_millis(60)).await;
        self.now.fetch_sub(1, Ordering::SeqCst);
    }
}

#[derive(Default)]
struct Busy {
    searching: Crowd,
    queuing: Crowd,
    queued: Mutex<HashSet<String>>,
}

/// A stand-in for slskd that takes its time starting searches and queuing
/// downloads, and counts how many it is asked for at once. Where it
/// answers.
async fn busy_slskd(busy: Arc<Busy>) -> String {
    use axum::extract::{Path, State};
    use axum::http::StatusCode;
    use axum::response::IntoResponse;
    use axum::routing::{delete, get, post};
    use axum::{Json, Router};

    let app = Router::new()
        .route(
            "/api/v0/searches",
            post(|State(busy): State<Arc<Busy>>| async move {
                busy.searching.through().await;
                Json(json!({ "id": "search", "isComplete": true, "endedAt": "2026-11-24T19:32:50Z" }))
            }),
        )
        .route(
            "/api/v0/searches/{id}/responses",
            get(|| async { Json(json!([])) }),
        )
        .route(
            "/api/v0/searches/{id}",
            delete(|| async { StatusCode::NO_CONTENT }),
        )
        .route(
            "/api/v0/transfers/downloads/{user}",
            post(
                |State(busy): State<Arc<Busy>>, Path(user): Path<String>| async move {
                    busy.queuing.through().await;
                    busy.queued.lock().unwrap().insert(user);
                    StatusCode::CREATED
                },
            )
            .get(
                |State(busy): State<Arc<Busy>>, Path(user): Path<String>| async move {
                    if !busy.queued.lock().unwrap().contains(&user) {
                        return StatusCode::NOT_FOUND.into_response();
                    }
                    Json(json!({
                        "username": user,
                        "directories": [{ "directory": "Music", "files": [{
                            "id": "transfer", "username": user,
                            "filename": format!(r"Music\{user}.flac"), "size": 5,
                            "state": "Completed, Succeeded",
                            "requestedAt": "2026-11-23T20:00:00"
                        }] }]
                    }))
                    .into_response()
                },
            ),
        )
        .with_state(busy);
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    format!("http://{address}")
}

/// Three searches and three downloads from three people, all at once, with
/// `at_once` downloads queued at a time if given: the most searches, then
/// the most downloads, slskd was asked to start at once.
async fn all_at_once(at_once: Option<usize>) -> (usize, usize) {
    let busy = Arc::new(Busy::default());
    let base = busy_slskd(Arc::clone(&busy)).await;
    let downloads = tempfile::tempdir().unwrap();
    std::fs::create_dir_all(downloads.path().join("Music")).unwrap();
    let people = ["ann", "bo", "cy"];
    for person in people {
        std::fs::write(
            downloads.path().join(format!("Music/{person}.flac")),
            b"12345",
        )
        .unwrap();
    }
    let source = quick(Slskd::new(&base, KEY, downloads.path().to_owned(), None).unwrap());
    let source = match at_once {
        Some(at_once) => source.queuing_at_once(at_once),
        None => source,
    };
    let offers: Vec<Candidate> = people
        .iter()
        .map(|person| Candidate {
            id: json!({ "user": person, "file": format!(r"Music\{person}.flac"), "size": 5 })
                .to_string(),
            title: (*person).to_owned(),
            duration_ms: None,
            quality: None,
            size_bytes: Some(5),
            detail: None,
        })
        .collect();
    let work = tempfile::tempdir().unwrap();

    let wanted = wanted();
    let (searched, fetched) = tokio::join!(
        futures_util::future::join_all(people.iter().map(|_| source.find(&wanted))),
        futures_util::future::join_all(offers.iter().map(|offer| source.fetch(offer, work.path()))),
    );

    assert!(searched.iter().all(Result::is_ok));
    assert!(fetched.iter().all(Result::is_ok), "{fetched:?}");
    assert_eq!(busy.searching.seen.load(Ordering::SeqCst), 3);
    assert_eq!(busy.queuing.seen.load(Ordering::SeqCst), 3);
    (
        busy.searching.most.load(Ordering::SeqCst),
        busy.queuing.most.load(Ordering::SeqCst),
    )
}

#[tokio::test]
async fn searches_start_one_at_a_time_and_downloads_queue_one_at_a_time_by_default() {
    assert_eq!(all_at_once(None).await, (1, 1));
}

#[tokio::test]
async fn two_downloads_queue_at_once_when_the_administrator_says_so() {
    assert_eq!(all_at_once(Some(2)).await, (1, 2));
    // Never more than slskd takes.
    assert_eq!(all_at_once(Some(5)).await, (1, 2));
}

/// slskd's answer about search-1: under way until it was asked to stop, if
/// it ends then at all, and ended after.
struct UntilStopped {
    stopped: Arc<std::sync::atomic::AtomicBool>,
    ends: bool,
}

impl wiremock::Respond for UntilStopped {
    fn respond(&self, _request: &wiremock::Request) -> ResponseTemplate {
        let ended = self.ends && self.stopped.load(Ordering::SeqCst);
        ResponseTemplate::new(200).set_body_json(if ended {
            json!({
                "id": "search-1", "state": "Completed, Cancelled", "isComplete": true,
                "endedAt": "2026-11-24T19:32:50Z"
            })
        } else {
            // Complete a moment before its answers are saved.
            json!({ "id": "search-1", "state": "InProgress", "isComplete": false })
        })
    }
}

struct Stop(Arc<std::sync::atomic::AtomicBool>);

impl wiremock::Respond for Stop {
    fn respond(&self, _request: &wiremock::Request) -> ResponseTemplate {
        self.0.store(true, Ordering::SeqCst);
        ResponseTemplate::new(204)
    }
}

/// A search that peers keep answering, so that slskd does not end it.
async fn mount_long_search(server: &MockServer, ends: bool) {
    mount_search(server).await;
    let stopped = Arc::new(std::sync::atomic::AtomicBool::new(false));
    Mock::given(method("GET"))
        .and(path("/api/v0/searches/search-1"))
        .respond_with(UntilStopped {
            stopped: Arc::clone(&stopped),
            ends,
        })
        .with_priority(1)
        .mount(server)
        .await;
    Mock::given(method("PUT"))
        .and(path("/api/v0/searches/search-1"))
        .respond_with(Stop(stopped))
        .expect(1)
        .mount(server)
        .await;
}

#[tokio::test]
async fn a_search_peers_keep_answering_is_stopped_and_read_once_saved() {
    let downloads = tempfile::tempdir().unwrap();
    let (server, source) = slskd(downloads.path(), None).await;
    mount_long_search(&server, true).await;

    let candidates = source.find(&wanted()).await.unwrap();

    assert_eq!(candidates.len(), 2);
}

#[tokio::test]
async fn a_search_slskd_does_not_end_when_asked_is_said_so_and_left() {
    let downloads = tempfile::tempdir().unwrap();
    let (server, source) = slskd(downloads.path(), None).await;
    mount_long_search(&server, false).await;
    // Deleting it then would keep slskd from saving it.
    Mock::given(method("DELETE"))
        .and(path("/api/v0/searches/search-1"))
        .respond_with(ResponseTemplate::new(204))
        .with_priority(1)
        .expect(0)
        .mount(&server)
        .await;

    let error = source.find(&wanted()).await.unwrap_err();

    assert_eq!(error.0, "slskd did not end the search when asked.");
}

/// A track of OK Computer, as an upgrade of the album looks for it.
fn on_ok_computer(title: &str) -> Wanted {
    Wanted {
        title: title.into(),
        artist: "Radiohead".into(),
        duration_ms: None,
        album: Some("OK Computer".into()),
    }
}

/// slskd searching for `text` as search `id`, which ends at once with
/// `responses`. The search is started `starts` times.
async fn mount_search_for(
    server: &MockServer,
    id: &str,
    text: &str,
    responses: serde_json::Value,
    starts: u64,
) {
    Mock::given(method("POST"))
        .and(path("/api/v0/searches"))
        .and(body_partial_json(json!({ "searchText": text })))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "id": id, "searchText": text, "state": "InProgress", "isComplete": false
        })))
        .expect(starts)
        .mount(server)
        .await;
    Mock::given(method("GET"))
        .and(path(format!("/api/v0/searches/{id}")))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "id": id, "state": "Completed, TimedOut", "isComplete": true,
            "endedAt": "2026-11-25T01:00:00Z"
        })))
        .mount(server)
        .await;
    Mock::given(method("GET"))
        .and(path(format!("/api/v0/searches/{id}/responses")))
        .respond_with(ResponseTemplate::new(200).set_body_json(responses))
        .mount(server)
        .await;
    Mock::given(method("DELETE"))
        .and(path(format!("/api/v0/searches/{id}")))
        .respond_with(ResponseTemplate::new(204))
        .mount(server)
        .await;
}

/// Two people's folders of OK Computer, one of them without Paranoid
/// Android unless `with_paranoid_android`.
fn ok_computer_folders(with_paranoid_android: bool) -> serde_json::Value {
    let mut lossless = vec![
        json!({ "filename": r"Music\Radiohead\OK Computer\01 Airbag.flac", "size": 30_000_000,
                "sampleRate": 44100, "bitDepth": 16, "length": 284 }),
        json!({ "filename": r"Music\Radiohead\OK Computer\cover.jpg", "size": 80_000 }),
    ];
    if with_paranoid_android {
        lossless.extend([
            json!({ "filename": r"Music\Radiohead\OK Computer\02 Paranoid Android.flac",
                    "size": 40_000_000, "sampleRate": 44100, "bitDepth": 16, "length": 384 }),
            // A longer name with the same words, in the same folder.
            json!({ "filename": r"Music\Radiohead\OK Computer\02 Paranoid Android (Live).flac",
                    "size": 42_000_000, "sampleRate": 44100, "bitDepth": 16, "length": 410 }),
        ]);
    }
    json!([
        {
            "username": "whole_albums", "hasFreeUploadSlot": true,
            "queueLength": 0, "uploadSpeed": 900000, "files": lossless
        },
        {
            "username": "mp3_albums", "hasFreeUploadSlot": true,
            "queueLength": 0, "uploadSpeed": 500000,
            "files": if with_paranoid_android {
                json!([
                    { "filename": "Albums/OK Computer/01 - Airbag.mp3", "size": 7_000_000,
                      "bitRate": 320, "length": 284 },
                    { "filename": "Albums/OK Computer/02 - Paranoid Android.mp3",
                      "size": 9_200_000, "bitRate": 320, "length": 383 }
                ])
            } else {
                json!([
                    { "filename": "Albums/OK Computer/01 - Airbag.mp3", "size": 7_000_000,
                      "bitRate": 320, "length": 284 }
                ])
            }
        }
    ])
}

fn titles(candidates: &[Candidate]) -> Vec<&str> {
    candidates.iter().map(|c| c.title.as_str()).collect()
}

#[tokio::test]
async fn an_album_s_tracks_are_found_in_its_folders_with_one_search() {
    let downloads = tempfile::tempdir().unwrap();
    let (server, source) = slskd(downloads.path(), None).await;
    mount_search_for(
        &server,
        "album-1",
        "Radiohead OK Computer",
        ok_computer_folders(true),
        1,
    )
    .await;

    let paranoid = source
        .find(&on_ok_computer("Paranoid Android"))
        .await
        .unwrap();
    let airbag = source.find(&on_ok_computer("Airbag")).await.unwrap();

    // Each folder's file of the track, lossless first; not the live one.
    assert_eq!(
        titles(&paranoid),
        ["02 Paranoid Android", "02 - Paranoid Android"]
    );
    assert_eq!(paranoid[0].duration_ms, Some(384_000));
    assert_eq!(titles(&airbag), ["01 Airbag", "01 - Airbag"]);
}

#[tokio::test]
async fn tracks_of_one_album_looked_for_together_share_its_search() {
    let downloads = tempfile::tempdir().unwrap();
    let (server, source) = slskd(downloads.path(), None).await;
    mount_search_for(
        &server,
        "album-1",
        "Radiohead OK Computer",
        ok_computer_folders(true),
        1,
    )
    .await;

    let (paranoid, airbag) = (on_ok_computer("Paranoid Android"), on_ok_computer("Airbag"));
    let (paranoid, airbag) = tokio::join!(source.find(&paranoid), source.find(&airbag));

    assert_eq!(paranoid.unwrap().len(), 2);
    assert_eq!(airbag.unwrap().len(), 2);
}

#[tokio::test]
async fn a_track_no_folder_of_its_album_has_is_searched_for_by_its_title() {
    let downloads = tempfile::tempdir().unwrap();
    let (server, source) = slskd(downloads.path(), None).await;
    mount_search_for(
        &server,
        "album-1",
        "Radiohead OK Computer",
        ok_computer_folders(false),
        1,
    )
    .await;
    mount_search_for(
        &server,
        "track-1",
        "Radiohead Paranoid Android",
        json!([{
            "username": "lossless_lover", "hasFreeUploadSlot": false,
            "queueLength": 3, "uploadSpeed": 400000,
            "files": [{ "filename": FLAC, "size": 40_000, "sampleRate": 44100,
                        "bitDepth": 16, "length": 384 }]
        }]),
        1,
    )
    .await;

    let candidates = source
        .find(&on_ok_computer("Paranoid Android"))
        .await
        .unwrap();

    assert_eq!(titles(&candidates), ["02 Paranoid Android"]);
    assert_eq!(
        candidates[0].detail.as_deref(),
        Some("lossless_lover, 3 waiting")
    );
}
