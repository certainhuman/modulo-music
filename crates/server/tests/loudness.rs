//! Measuring how loud each rendition is, and working out its levels.

mod common;

use std::process::Command;
use std::sync::Arc;
use std::time::Duration;

use axum::Router;
use axum::body::{Body, Bytes};
use axum::http::{HeaderMap, Request, StatusCode, header};
use common::{
    MusicFolder, REFERENCE_AMPLITUDE, Song, get, remeasure_with, send_raw, state_with_music,
};
use modulo_core::levels::Levels;
use modulo_server::catalog::store;
use modulo_server::{AppState, api};
use serde_json::Value;
use wiremock::MockServer;

struct Library {
    app: Router,
    state: AppState,
    folder: MusicFolder,
    _musicbrainz: MockServer,
}

async fn library(fill: impl FnOnce(&MusicFolder)) -> Library {
    let musicbrainz = MockServer::start().await;
    let folder = MusicFolder::new();
    fill(&folder);
    let state = state_with_music(&musicbrainz, &folder).await;
    state.local.as_ref().unwrap().scan().await.unwrap();
    Library {
        app: api::router(state.clone()),
        state,
        folder,
        _musicbrainz: musicbrainz,
    }
}

impl Library {
    /// The rendition of the only track whose title is `title`.
    async fn rendition(&self, title: &str) -> Value {
        let (status, albums) = get(&self.app, "/api/v1/catalog/albums").await;
        assert_eq!(status, StatusCode::OK, "{albums}");
        let track_id: String =
            sqlx::query_scalar("SELECT lower(hex(id)) FROM track WHERE title = ?")
                .bind(title)
                .fetch_one(&self.state.db)
                .await
                .unwrap();
        let id = uuid::Uuid::parse_str(&track_id).unwrap();
        let (status, track) = get(&self.app, &format!("/api/v1/catalog/tracks/{id}")).await;
        assert_eq!(status, StatusCode::OK, "{track}");
        track["renditions"][0].clone()
    }

    /// The ID of the only track whose title is `title`.
    async fn track_id(&self, title: &str) -> uuid::Uuid {
        let id: String = sqlx::query_scalar("SELECT lower(hex(id)) FROM track WHERE title = ?")
            .bind(title)
            .fetch_one(&self.state.db)
            .await
            .unwrap();
        uuid::Uuid::parse_str(&id).unwrap()
    }

    /// Asks for the levels of the track titled `title`, after `query`.
    async fn levels(&self, title: &str, query: &str) -> (StatusCode, HeaderMap, Bytes) {
        let id = self.track_id(title).await;
        let uri = format!("/api/v1/catalog/tracks/{id}/levels{query}");
        send_raw(&self.app, Request::get(uri).body(Body::empty()).unwrap()).await
    }

    async fn status(&self) -> Value {
        let (status, body) = get(&self.app, "/api/v1/library/loudness").await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body
    }
}

fn close_to(value: &Value, expected: f64, tolerance: f64) -> bool {
    value
        .as_f64()
        .is_some_and(|value| (value - expected).abs() <= tolerance)
}

/// The error code of a JSON error answer.
fn code(body: &Bytes) -> String {
    let body: Value = serde_json::from_slice(body).unwrap();
    body["error"]["code"]
        .as_str()
        .unwrap_or_default()
        .to_owned()
}

fn ffmpeg_is_there() -> bool {
    let there = Command::new("ffmpeg").arg("-version").output().is_ok();
    if !there {
        eprintln!("ffmpeg is not on PATH, so this test checks nothing");
    }
    there
}

#[tokio::test]
async fn a_scanned_file_is_measured_in_the_background() {
    let library = library(|folder| {
        folder.write_tone("Loud.wav", REFERENCE_AMPLITUDE * 2.0, 3.0);
        folder.write_tone("Reference.wav", REFERENCE_AMPLITUDE, 3.0);
    })
    .await;

    // Recorded at once, measured later.
    let before = library.rendition("Reference").await;
    assert!(before["loudness_lufs"].is_null(), "{before}");
    assert_eq!(library.status().await["waiting"], 2);

    let report = library.state.loudness.run_pass().await.unwrap();
    assert_eq!(report.measured, 2);

    let reference = library.rendition("Reference").await;
    assert!(
        close_to(&reference["loudness_lufs"], -23.0, 0.5),
        "{reference}"
    );
    assert!(
        close_to(&reference["true_peak_dbtp"], -23.0, 0.5),
        "{reference}"
    );
    let loud = library.rendition("Loud").await;
    assert!(close_to(&loud["loudness_lufs"], -17.0, 0.5), "{loud}");

    let status = library.status().await;
    assert_eq!(status["measured"], 2, "{status}");
    assert_eq!(status["waiting"], 0, "{status}");
    assert_eq!(status["running"], false, "{status}");
}

#[tokio::test]
async fn a_silent_file_is_marked_and_not_tried_again() {
    let library = library(|folder| {
        folder.write_song(
            "Quiet.wav",
            Song {
                title: Some("Quiet"),
                ..Song::default()
            },
        );
    })
    .await;

    let report = library.state.loudness.run_pass().await.unwrap();
    assert_eq!(report.failed, 1);
    assert!(library.rendition("Quiet").await["loudness_lufs"].is_null());
    let status = library.status().await;
    assert_eq!(status["failed"], 1, "{status}");
    assert_eq!(status["waiting"], 0, "{status}");

    let again = library.state.loudness.run_pass().await.unwrap();
    assert_eq!(again, Default::default());
}

#[tokio::test]
async fn a_changed_file_is_measured_again() {
    let library = library(|folder| {
        folder.write_tone("Song.wav", REFERENCE_AMPLITUDE, 3.0);
    })
    .await;
    library.state.loudness.run_pass().await.unwrap();
    assert!(close_to(
        &library.rendition("Song").await["loudness_lufs"],
        -23.0,
        0.5
    ));

    // Twice as loud, and a different length so the scan sees the change
    // even within the same second.
    library
        .folder
        .write_tone("Song.wav", REFERENCE_AMPLITUDE * 2.0, 4.0);
    library.state.local.as_ref().unwrap().scan().await.unwrap();
    assert!(library.rendition("Song").await["loudness_lufs"].is_null());

    library.state.loudness.run_pass().await.unwrap();
    assert!(close_to(
        &library.rendition("Song").await["loudness_lufs"],
        -17.0,
        0.5
    ));
}

#[tokio::test]
async fn opus_is_measured_through_ffmpeg() {
    if !ffmpeg_is_there() {
        return;
    }
    let library = library(|folder| folder.copy_fixture("tone.opus", "Tone.opus")).await;

    let report = library.state.loudness.run_pass().await.unwrap();

    assert_eq!(report.measured, 1, "{report:?}");
    let rendition = library.rendition("Tone").await;
    assert_eq!(rendition["codec"], "opus");
    assert!(
        close_to(&rendition["loudness_lufs"], -23.0, 0.5),
        "{rendition}"
    );
}

#[tokio::test]
async fn without_ffmpeg_opus_waits_rather_than_failing() {
    let mut library = library(|folder| folder.copy_fixture("tone.opus", "Tone.opus")).await;
    remeasure_with(&mut library.state, "no-such-ffmpeg-program");

    let report = library.state.loudness.run_pass().await.unwrap();

    assert_eq!(report.skipped, 1, "{report:?}");
    let status = library.state.loudness.status().await.unwrap();
    assert_eq!((status.waiting, status.failed), (1, 0), "{status:?}");
}

#[tokio::test]
async fn a_scan_that_finds_something_wakes_measuring() {
    let musicbrainz = MockServer::start().await;
    let folder = MusicFolder::new();
    let state = state_with_music(&musicbrainz, &folder).await;
    let local = Arc::clone(state.local.as_ref().unwrap());
    let waker = state.loudness.waker();
    local.notify_changes(Arc::clone(&waker));

    // Nothing found, nothing to measure.
    local.scan().await.unwrap();
    assert!(
        tokio::time::timeout(Duration::from_millis(50), waker.notified())
            .await
            .is_err()
    );

    folder.write_tone("Song.wav", REFERENCE_AMPLITUDE, 1.0);
    local.scan().await.unwrap();
    tokio::time::timeout(Duration::from_secs(1), waker.notified())
        .await
        .expect("the scan should have woken measuring");
}

#[tokio::test]
async fn levels_are_worked_out_with_loudness() {
    let library = library(|folder| {
        folder.write_tone("Reference.wav", REFERENCE_AMPLITUDE, 3.0);
    })
    .await;

    // Recorded at once, worked out later.
    let (status, _, body) = library.levels("Reference", "").await;
    assert_eq!(
        (status, code(&body)),
        (StatusCode::NOT_FOUND, "levels_pending".into())
    );
    assert_eq!(library.rendition("Reference").await["levels"], false);

    library.state.loudness.run_pass().await.unwrap();

    let rendition = library.rendition("Reference").await;
    assert_eq!(rendition["levels"], true, "{rendition}");
    let (status, headers, body) = library.levels("Reference", "").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(headers[header::CONTENT_TYPE], "application/octet-stream");
    assert_eq!(
        headers["x-modulo-rendition"],
        rendition["id"].as_str().unwrap()
    );
    let levels = Levels::from_bytes(&body).unwrap();
    assert_eq!(
        (levels.bands, levels.frame_ms, levels.frames()),
        (16, 50, 60)
    );
    // A 1 kHz tone, in the ninth band.
    assert!(levels.frame(30)[8] >= 250, "{:?}", levels.frame(30));
    let status = library.status().await;
    assert_eq!(status["levels"]["measured"], 1, "{status}");
    assert_eq!(status["levels"]["waiting"], 0, "{status}");
}

#[tokio::test]
async fn renditions_measured_before_levels_get_them() {
    let library = library(|folder| {
        folder.write_tone("Song.wav", REFERENCE_AMPLITUDE, 2.0);
    })
    .await;
    library.state.loudness.run_pass().await.unwrap();
    let loudness = library.rendition("Song").await["loudness_lufs"].clone();
    // As a server measured before levels existed.
    sqlx::query("DELETE FROM rendition_levels")
        .execute(&library.state.db)
        .await
        .unwrap();
    assert_eq!(library.status().await["levels"]["waiting"], 1);

    let report = library.state.loudness.run_pass().await.unwrap();

    assert_eq!(report.measured, 1, "{report:?}");
    assert_eq!(library.levels("Song", "").await.0, StatusCode::OK);
    assert_eq!(library.rendition("Song").await["loudness_lufs"], loudness);
    let again = library.state.loudness.run_pass().await.unwrap();
    assert_eq!(again, Default::default());
}

#[tokio::test]
async fn a_changed_file_gets_its_levels_again() {
    let library = library(|folder| {
        folder.write_tone("Song.wav", REFERENCE_AMPLITUDE, 3.0);
    })
    .await;
    library.state.loudness.run_pass().await.unwrap();
    assert_eq!(library.rendition("Song").await["levels"], true);

    library
        .folder
        .write_tone("Song.wav", REFERENCE_AMPLITUDE, 4.0);
    library.state.local.as_ref().unwrap().scan().await.unwrap();

    // A rescan records the changed file afresh, without levels.
    let changed = library.rendition("Song").await;
    assert_eq!(changed["levels"], false, "{changed}");
    let (status, _, body) = library.levels("Song", "").await;
    assert_eq!(
        (status, code(&body)),
        (StatusCode::NOT_FOUND, "levels_pending".into())
    );

    library.state.loudness.run_pass().await.unwrap();
    let (status, _, body) = library.levels("Song", "").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(Levels::from_bytes(&body).unwrap().frames(), 80);
}

#[tokio::test]
async fn levels_of_a_chosen_rendition() {
    let library = library(|folder| {
        folder.write_tone("Song.wav", REFERENCE_AMPLITUDE, 1.0);
    })
    .await;
    library.state.loudness.run_pass().await.unwrap();
    let rendition = library.rendition("Song").await;
    let id = rendition["id"].as_str().unwrap();

    let (status, headers, _) = library.levels("Song", &format!("?rendition={id}")).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(headers["x-modulo-rendition"], id);

    let other = uuid::Uuid::now_v7();
    let (status, _, body) = library.levels("Song", &format!("?rendition={other}")).await;
    assert_eq!(
        (status, code(&body)),
        (StatusCode::NOT_FOUND, "not_found".into())
    );
    let uri = format!("/api/v1/catalog/tracks/{other}/levels");
    let (status, _, body) =
        send_raw(&library.app, Request::get(uri).body(Body::empty()).unwrap()).await;
    assert_eq!(
        (status, code(&body)),
        (StatusCode::NOT_FOUND, "not_found".into())
    );
}

#[tokio::test]
async fn unchanged_levels_answer_304() {
    let library = library(|folder| {
        folder.write_tone("Song.wav", REFERENCE_AMPLITUDE, 1.0);
    })
    .await;
    library.state.loudness.run_pass().await.unwrap();
    let (_, headers, _) = library.levels("Song", "").await;
    let tag = headers[header::ETAG].to_str().unwrap().to_owned();
    assert_eq!(headers[header::CACHE_CONTROL], "private, no-cache");

    let id = library.track_id("Song").await;
    let request = Request::get(format!("/api/v1/catalog/tracks/{id}/levels"))
        .header(header::IF_NONE_MATCH, &tag)
        .body(Body::empty())
        .unwrap();
    let (status, headers, body) = send_raw(&library.app, request).await;

    assert_eq!(status, StatusCode::NOT_MODIFIED);
    assert_eq!(headers[header::ETAG], tag.as_str());
    assert!(body.is_empty());
}

#[tokio::test]
async fn a_silent_file_has_levels_at_the_floor() {
    let library = library(|folder| {
        folder.write_song(
            "Quiet.wav",
            Song {
                title: Some("Quiet"),
                ..Song::default()
            },
        );
    })
    .await;

    library.state.loudness.run_pass().await.unwrap();

    let (status, _, body) = library.levels("Quiet", "").await;
    assert_eq!(status, StatusCode::OK);
    let levels = Levels::from_bytes(&body).unwrap();
    assert!(levels.frames() > 0);
    assert!(levels.values.iter().all(|&value| value == 0));
}

#[tokio::test]
async fn a_rendition_that_cannot_be_measured_is_not_tried_again() {
    let library = library(|folder| {
        folder.write_tone("Song.wav", REFERENCE_AMPLITUDE, 1.0);
    })
    .await;
    let waiting = store::unmeasured_renditions(&library.state.db, None, 10)
        .await
        .unwrap();
    assert_eq!(waiting.len(), 1);

    // As when nothing here can decode it.
    store::record_loudness(&library.state.db, &waiting[0], Err("cannot decode it"))
        .await
        .unwrap();
    store::record_levels(&library.state.db, &waiting[0], Err("cannot decode it"))
        .await
        .unwrap();

    let after = store::unmeasured_renditions(&library.state.db, None, 10)
        .await
        .unwrap();
    assert!(after.is_empty());
    let (status, _, body) = library.levels("Song", "").await;
    assert_eq!(
        (status, code(&body)),
        (StatusCode::NOT_FOUND, "no_levels".into())
    );
    assert_eq!(library.status().await["levels"]["failed"], 1);
}

#[tokio::test]
async fn levels_are_not_recorded_for_a_file_that_changed_meanwhile() {
    let library = library(|folder| {
        folder.write_tone("Song.wav", REFERENCE_AMPLITUDE, 1.0);
    })
    .await;
    let waiting = store::unmeasured_renditions(&library.state.db, None, 10)
        .await
        .unwrap();

    library
        .folder
        .write_tone("Song.wav", REFERENCE_AMPLITUDE, 2.0);
    library.state.local.as_ref().unwrap().scan().await.unwrap();
    let stale = Levels {
        frame_ms: 50,
        bands: 16,
        values: vec![0; 16 * 20],
    };
    let recorded = store::record_levels(&library.state.db, &waiting[0], Ok(&stale))
        .await
        .unwrap();

    assert!(!recorded);
}

#[tokio::test]
async fn opus_gets_its_levels_through_ffmpeg() {
    if !ffmpeg_is_there() {
        return;
    }
    let library = library(|folder| folder.copy_fixture("tone.opus", "Tone.opus")).await;

    library.state.loudness.run_pass().await.unwrap();

    let (status, _, body) = library.levels("Tone", "").await;
    assert_eq!(status, StatusCode::OK);
    let levels = Levels::from_bytes(&body).unwrap();
    // Three seconds.
    assert!((59..=61).contains(&levels.frames()), "{}", levels.frames());
    assert!(levels.frame(30)[8] >= 250, "{:?}", levels.frame(30));
}

#[tokio::test]
async fn without_ffmpeg_opus_levels_wait_too() {
    let mut library = library(|folder| folder.copy_fixture("tone.opus", "Tone.opus")).await;
    remeasure_with(&mut library.state, "no-such-ffmpeg-program");

    library.state.loudness.run_pass().await.unwrap();

    let status = library.state.loudness.status().await.unwrap();
    assert_eq!(
        (status.levels.waiting, status.levels.failed),
        (1, 0),
        "{status:?}"
    );
}
