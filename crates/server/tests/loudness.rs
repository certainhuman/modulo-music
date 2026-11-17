//! Measuring how loud each rendition is.

mod common;

use std::process::Command;
use std::sync::Arc;
use std::time::Duration;

use axum::Router;
use axum::http::StatusCode;
use common::{MusicFolder, REFERENCE_AMPLITUDE, Song, get, remeasure_with, state_with_music};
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
