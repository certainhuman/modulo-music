//! Soulseek through slskd, against a stand-in for slskd's HTTP API.
//!
//! The answers below follow the shape of slskd's API (version 0). They were
//! written from its documentation, not recorded from a running slskd.

use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use modulo_server::fetch::progress::{Report, Transfer};
use modulo_server::fetch::slskd::{self, Polling, Slskd};
use modulo_server::fetch::{Candidate, Lane, Source, Wanted};
use serde_json::json;
use wiremock::matchers::{body_json, header, method, path};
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
            "id": "search-1", "state": "Completed, TimedOut", "isComplete": true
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
async fn a_download_that_takes_too_long_is_stopped() {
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
        "The download from lossless_lover took too long and was stopped."
    );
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
