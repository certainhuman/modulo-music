//! Torrents through Prowlarr and qBittorrent, against stand-ins for both
//! programs' HTTP APIs.
//!
//! The answers follow the shape of Prowlarr's API (v1) and qBittorrent's
//! Web API (v2). They were written from their documentation, not recorded
//! from running programs.

use std::path::Path;
use std::time::Duration;

use modulo_server::fetch::prowlarr::{Polling, Prowlarr, Settings};
use modulo_server::fetch::{Candidate, Lane, Source, Wanted};
use serde_json::json;
use wiremock::matchers::{body_string_contains, header, method, path, query_param};
use wiremock::{Mock, MockServer, ResponseTemplate};

const PROWLARR_KEY: &str = "prowlarr-test-key";
/// A magnet link to the FLAC release below.
const HASH: &str = "c12fe1c06bba254a9dc9f519b335aa7c1367a88a";
const MAGNET: &str = "magnet:?xt=urn:btih:C12FE1C06BBA254A9DC9F519B335AA7C1367A88A&dn=OK+Computer";

fn wanted() -> Wanted {
    Wanted {
        title: "Paranoid Android".into(),
        artist: "Radiohead".into(),
        duration_ms: Some(383_000),
        album: Some("OK Computer".into()),
    }
}

struct Programs {
    prowlarr: MockServer,
    qbittorrent: MockServer,
    source: Prowlarr,
}

async fn programs(downloads: &Path) -> Programs {
    let prowlarr = MockServer::start().await;
    let qbittorrent = MockServer::start().await;
    let source = Prowlarr::new(Settings {
        prowlarr_url: &prowlarr.uri(),
        prowlarr_api_key: PROWLARR_KEY,
        qbittorrent_url: &qbittorrent.uri(),
        qbittorrent_username: "modulo",
        qbittorrent_password: "qbittorrent password",
        downloads: downloads.to_owned(),
        time_limit: Some(Duration::from_secs(5)),
    })
    .unwrap()
    .with_polling(Polling(Duration::from_millis(1)));

    Mock::given(method("POST"))
        .and(path("/api/v2/auth/login"))
        .and(body_string_contains("username=modulo"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("set-cookie", "SID=session-1; HttpOnly; path=/")
                .set_body_string("Ok."),
        )
        .mount(&qbittorrent)
        .await;
    Programs {
        prowlarr,
        qbittorrent,
        source,
    }
}

async fn mount_search(prowlarr: &MockServer, download_url: Option<String>) {
    Mock::given(method("GET"))
        .and(path("/api/v1/search"))
        .and(header("X-Api-Key", PROWLARR_KEY))
        .and(query_param("query", "Radiohead OK Computer"))
        .and(query_param("categories", "3000"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([
            {
                "guid": "1", "title": "Radiohead - OK Computer (1997) [MP3 320]",
                "size": 120_000_000, "indexer": "Indexer A", "seeders": 50,
                "protocol": "torrent", "magnetUrl": MAGNET.replace("C12F", "D12F")
            },
            {
                "guid": "2", "title": "Radiohead - OK Computer (1997) [FLAC 24-96]",
                "size": 900_000_000, "indexer": "Indexer B", "seeders": 5,
                "protocol": "torrent",
                "magnetUrl": if download_url.is_some() { serde_json::Value::Null } else { json!(MAGNET) },
                "downloadUrl": download_url
            },
            {
                "guid": "3", "title": "Radiohead - OK Computer [FLAC]",
                "size": 400_000_000, "indexer": "Indexer C", "seeders": 0,
                "protocol": "torrent", "magnetUrl": MAGNET
            },
            {
                "guid": "4", "title": "Radiohead - OK Computer [FLAC]",
                "size": 400_000_000, "indexer": "Usenet D", "protocol": "usenet",
                "downloadUrl": "http://example.invalid/nzb"
            },
            {
                "guid": "5", "title": "Radiohead - OK Computer Live (Blu-ray)",
                "size": 9_000_000_000_u64, "indexer": "Indexer A", "seeders": 9,
                "protocol": "torrent", "magnetUrl": MAGNET
            }
        ])))
        .mount(prowlarr)
        .await;
}

fn files(progress: f64, priority_of_wanted: u8) -> ResponseTemplate {
    ResponseTemplate::new(200).set_body_json(json!([
        { "index": 0, "name": "OK Computer/01 Airbag.flac", "size": 30, "progress": 0.0, "priority": 0 },
        { "index": 1, "name": "OK Computer/02 Paranoid Android.flac", "size": 40, "progress": progress, "priority": priority_of_wanted },
        { "index": 2, "name": "OK Computer/cover.jpg", "size": 5, "progress": 0.0, "priority": 0 }
    ]))
}

async fn found_flac(programs: &Programs) -> Candidate {
    mount_search(&programs.prowlarr, None).await;
    programs.source.find(&wanted()).await.unwrap().remove(0)
}

/// The file qBittorrent will have saved.
fn saved(downloads: &Path) {
    std::fs::create_dir_all(downloads.join("OK Computer")).unwrap();
    std::fs::write(
        downloads.join("OK Computer/02 Paranoid Android.flac"),
        [9u8; 40],
    )
    .unwrap();
}

#[tokio::test]
async fn albums_are_searched_for_and_ranked_lossless_first() {
    let downloads = tempfile::tempdir().unwrap();
    let programs = programs(downloads.path()).await;
    mount_search(&programs.prowlarr, None).await;

    let candidates = programs.source.find(&wanted()).await.unwrap();

    assert_eq!(programs.source.lane(), Lane::Upgrade);
    // No seeders, Usenet and a video are all left out.
    let titles: Vec<&str> = candidates.iter().map(|c| c.title.as_str()).collect();
    assert_eq!(
        titles,
        [
            "Radiohead - OK Computer (1997) [FLAC 24-96]",
            "Radiohead - OK Computer (1997) [MP3 320]"
        ]
    );
    let quality = candidates[0].quality.as_ref().unwrap();
    assert_eq!(
        (quality.bit_depth, quality.sample_rate_hz),
        (Some(24), Some(96_000))
    );
    assert_eq!(
        candidates[0].detail.as_deref(),
        Some("Indexer B, 5 seeding")
    );
    assert_eq!(candidates[0].duration_ms, None);
}

#[tokio::test]
async fn only_the_tracks_file_of_a_new_torrent_is_downloaded() {
    let downloads = tempfile::tempdir().unwrap();
    saved(downloads.path());
    let programs = programs(downloads.path()).await;
    let candidate = found_flac(&programs).await;
    let qb = &programs.qbittorrent;

    Mock::given(method("GET"))
        .and(path("/api/v2/torrents/info"))
        .and(query_param("hashes", HASH))
        .and(header("cookie", "SID=session-1"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([])))
        .mount(qb)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/v2/torrents/add"))
        .and(body_string_contains("category=modulo"))
        .and(body_string_contains("urls=magnet"))
        .respond_with(ResponseTemplate::new(200).set_body_string("Ok."))
        .expect(1)
        .mount(qb)
        .await;
    // No file list until the magnet's metadata has arrived.
    Mock::given(method("GET"))
        .and(path("/api/v2/torrents/files"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([])))
        .up_to_n_times(1)
        .with_priority(1)
        .mount(qb)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v2/torrents/files"))
        .respond_with(files(0.4, 1))
        .up_to_n_times(2)
        .with_priority(2)
        .mount(qb)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v2/torrents/files"))
        .respond_with(files(1.0, 1))
        .with_priority(3)
        .mount(qb)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/v2/torrents/filePrio"))
        .and(body_string_contains("id=0%7C2"))
        .and(body_string_contains("priority=0"))
        .respond_with(ResponseTemplate::new(200))
        .expect(1)
        .mount(qb)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/v2/torrents/filePrio"))
        .and(body_string_contains("id=1&"))
        .and(body_string_contains("priority=1"))
        .respond_with(ResponseTemplate::new(200))
        .expect(1)
        .mount(qb)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/v2/torrents/start"))
        .respond_with(ResponseTemplate::new(200))
        .expect(1)
        .mount(qb)
        .await;

    let work = tempfile::tempdir().unwrap();
    let file = programs
        .source
        .fetch(&candidate, work.path())
        .await
        .unwrap();

    assert_eq!(file, work.path().join("02 Paranoid Android.flac"));
    assert_eq!(std::fs::read(&file).unwrap(), [9u8; 40]);
    // qBittorrent keeps its copy, to seed.
    assert!(
        downloads
            .path()
            .join("OK Computer/02 Paranoid Android.flac")
            .exists()
    );
}

#[tokio::test]
async fn a_torrent_already_there_has_the_tracks_file_turned_on() {
    let downloads = tempfile::tempdir().unwrap();
    saved(downloads.path());
    let programs = programs(downloads.path()).await;
    let candidate = found_flac(&programs).await;
    let qb = &programs.qbittorrent;
    Mock::given(method("GET"))
        .and(path("/api/v2/torrents/info"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([
            { "hash": HASH, "name": "OK Computer", "state": "stalledUP" }
        ])))
        .mount(qb)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/v2/torrents/add"))
        .respond_with(ResponseTemplate::new(200))
        .expect(0)
        .mount(qb)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v2/torrents/files"))
        .respond_with(files(0.0, 0))
        .up_to_n_times(1)
        .with_priority(1)
        .mount(qb)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v2/torrents/files"))
        .respond_with(files(1.0, 1))
        .with_priority(2)
        .mount(qb)
        .await;
    // Only this file is turned on; the others are left as they were.
    Mock::given(method("POST"))
        .and(path("/api/v2/torrents/filePrio"))
        .and(body_string_contains("id=1&"))
        .respond_with(ResponseTemplate::new(200))
        .expect(1)
        .mount(qb)
        .await;
    // qBittorrent 4 calls starting "resume".
    Mock::given(method("POST"))
        .and(path("/api/v2/torrents/start"))
        .respond_with(ResponseTemplate::new(404))
        .mount(qb)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/v2/torrents/resume"))
        .respond_with(ResponseTemplate::new(200))
        .expect(1)
        .mount(qb)
        .await;

    let work = tempfile::tempdir().unwrap();
    assert!(programs.source.fetch(&candidate, work.path()).await.is_ok());
}

/// A minimal `.torrent` file, and its info hash.
fn torrent_file() -> (Vec<u8>, String) {
    let info = b"d5:filesld6:lengthi40e4:pathl24:02 Paranoid Android.flaceee4:name11:OK Computer12:piece lengthi16384e6:pieces0:e";
    let mut torrent = b"d8:announce20:http://tracker.local4:info".to_vec();
    torrent.extend_from_slice(info);
    torrent.push(b'e');
    let hash = modulo_server::fetch::torrent::info_hash(&torrent).unwrap();
    (torrent, hash)
}

#[tokio::test]
async fn a_torrent_file_from_prowlarr_is_handed_to_qbittorrent() {
    let downloads = tempfile::tempdir().unwrap();
    saved(downloads.path());
    let programs = programs(downloads.path()).await;
    let (torrent, hash) = torrent_file();
    let url = format!("{}/1/download?apikey=x", programs.prowlarr.uri());
    mount_search(&programs.prowlarr, Some(url)).await;
    Mock::given(method("GET"))
        .and(path("/1/download"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("content-type", "application/x-bittorrent")
                .set_body_bytes(torrent),
        )
        .mount(&programs.prowlarr)
        .await;
    let candidate = programs.source.find(&wanted()).await.unwrap().remove(0);
    let qb = &programs.qbittorrent;
    Mock::given(method("GET"))
        .and(path("/api/v2/torrents/info"))
        .and(query_param("hashes", hash.as_str()))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([])))
        .expect(1)
        .mount(qb)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/v2/torrents/add"))
        .and(body_string_contains("filename=\"release.torrent\""))
        .respond_with(ResponseTemplate::new(200))
        .expect(1)
        .mount(qb)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v2/torrents/files"))
        .respond_with(files(1.0, 1))
        .mount(qb)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/v2/torrents/filePrio"))
        .respond_with(ResponseTemplate::new(200))
        .mount(qb)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/v2/torrents/start"))
        .respond_with(ResponseTemplate::new(200))
        .mount(qb)
        .await;

    let work = tempfile::tempdir().unwrap();
    assert!(programs.source.fetch(&candidate, work.path()).await.is_ok());
}

#[tokio::test]
async fn wrong_qbittorrent_credentials_are_explained() {
    let downloads = tempfile::tempdir().unwrap();
    let prowlarr = MockServer::start().await;
    let qbittorrent = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/api/v2/auth/login"))
        .respond_with(ResponseTemplate::new(200).set_body_string("Fails."))
        .mount(&qbittorrent)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v1/system/status"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({ "version": "2.0.5" })))
        .mount(&prowlarr)
        .await;
    let source = Prowlarr::new(Settings {
        prowlarr_url: &prowlarr.uri(),
        prowlarr_api_key: PROWLARR_KEY,
        qbittorrent_url: &qbittorrent.uri(),
        qbittorrent_username: "modulo",
        qbittorrent_password: "wrong",
        downloads: downloads.path().to_owned(),
        time_limit: None,
    })
    .unwrap();

    assert_eq!(
        source.check().await.unwrap_err().0,
        "qBittorrent turned the server away: check the username and password."
    );
}

/// qBittorrent 5.3 names its session cookie `QBT_SID_` and more, not `SID`.
/// Seen on a real one: it logged every sign-in as a success while the
/// server called them refused. Here signing in also answers with no text.
#[tokio::test]
async fn qbittorrent_5_session_cookie_is_kept_and_sent_back() {
    let downloads = tempfile::tempdir().unwrap();
    let prowlarr = MockServer::start().await;
    let qbittorrent = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/api/v2/auth/login"))
        .respond_with(
            ResponseTemplate::new(204)
                .insert_header(
                    "set-cookie",
                    "QBT_SID_30084=session-5; HttpOnly; SameSite=Strict; path=/",
                ),
        )
        .mount(&qbittorrent)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v2/app/version"))
        .and(header("cookie", "QBT_SID_30084=session-5"))
        .respond_with(ResponseTemplate::new(200).set_body_string("v5.3.0"))
        .mount(&qbittorrent)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v2/app/version"))
        .respond_with(ResponseTemplate::new(403))
        .mount(&qbittorrent)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v1/system/status"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({ "version": "2.0.5" })))
        .mount(&prowlarr)
        .await;
    let source = Prowlarr::new(Settings {
        prowlarr_url: &prowlarr.uri(),
        prowlarr_api_key: PROWLARR_KEY,
        qbittorrent_url: &qbittorrent.uri(),
        qbittorrent_username: "modulo",
        qbittorrent_password: "qbittorrent password",
        downloads: downloads.path().to_owned(),
        time_limit: None,
    })
    .unwrap();

    assert_eq!(
        source.check().await.unwrap(),
        "Prowlarr 2.0.5 and qBittorrent v5.3.0 answer."
    );
}

#[tokio::test]
async fn checking_says_both_programs_answer() {
    let downloads = tempfile::tempdir().unwrap();
    let programs = programs(downloads.path()).await;
    Mock::given(method("GET"))
        .and(path("/api/v1/system/status"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({ "version": "2.0.5" })))
        .mount(&programs.prowlarr)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v2/app/version"))
        .respond_with(ResponseTemplate::new(200).set_body_string("v5.1.2"))
        .mount(&programs.qbittorrent)
        .await;

    assert_eq!(
        programs.source.check().await.unwrap(),
        "Prowlarr 2.0.5 and qBittorrent v5.1.2 answer."
    );
}
