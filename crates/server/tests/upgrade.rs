//! Finding better audio for tracks: the upgrade queue, end to end.

mod common;

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::Router;
use axum::http::StatusCode;
use common::{ALBUM, MusicFolder, audio_fixture, get, mount_album, post};
use modulo_server::fetch::jobs;
use modulo_server::fetch::{
    BoxFuture, Candidate, Fetcher, Lane, Quality, Source, SourceError, Wanted,
};
use modulo_server::storage::AudioStore;
use modulo_server::{AppState, api};
use serde_json::{Value, json};
use tokio::sync::Notify;
use wiremock::MockServer;

/// What a made-up source hands over for an offer.
#[derive(Clone, Copy)]
enum Delivers {
    /// Lossless audio exactly as long as the track.
    Lossless,
    /// Lossless audio, but a minute longer than the track.
    TooLong,
    /// The same lossy audio as the track already has.
    Lossy,
}

/// A source that fills in missing audio with a short lossy file.
struct Filler;

impl Source for Filler {
    fn key(&self) -> &'static str {
        "filler"
    }
    fn name(&self) -> &'static str {
        "Filler"
    }
    fn find<'a>(
        &'a self,
        wanted: &'a Wanted,
    ) -> BoxFuture<'a, Result<Vec<Candidate>, SourceError>> {
        Box::pin(async move {
            Ok(vec![Candidate {
                id: "lossy".into(),
                title: wanted.title.clone(),
                duration_ms: wanted.duration_ms,
                ..Candidate::default()
            }])
        })
    }
    fn fetch<'a>(
        &'a self,
        _: &'a Candidate,
        into: &'a Path,
    ) -> BoxFuture<'a, Result<PathBuf, SourceError>> {
        Box::pin(async move {
            let file = into.join("audio.opus");
            std::fs::copy(audio_fixture("opus.opus"), &file).unwrap();
            Ok(file)
        })
    }
}

/// An upgrade source offering what it is told to, and handing over what
/// each offer is said to deliver.
struct Offering {
    key: &'static str,
    offers: Vec<(Candidate, Delivers)>,
    /// The offers fetched, in order.
    fetched: Mutex<Vec<String>>,
    /// When set, fetching waits for it.
    gate: Option<Arc<Notify>>,
}

fn offer(id: &str, quality: Option<Quality>, delivers: Delivers) -> (Candidate, Delivers) {
    (
        Candidate {
            id: id.into(),
            title: format!("Airbag ({id})"),
            quality,
            detail: Some(format!("offered as {id}")),
            ..Candidate::default()
        },
        delivers,
    )
}

fn flac() -> Option<Quality> {
    Some(Quality {
        codec: "flac".into(),
        lossless: true,
        bit_depth: Some(16),
        sample_rate_hz: Some(44_100),
        bitrate_kbps: None,
    })
}

fn mp3(kbps: u32) -> Option<Quality> {
    Some(Quality {
        codec: "mp3".into(),
        lossless: false,
        bitrate_kbps: Some(kbps),
        ..Quality::default()
    })
}

impl Offering {
    fn new(offers: Vec<(Candidate, Delivers)>) -> Arc<Self> {
        Arc::new(Self {
            key: "offering",
            offers,
            fetched: Mutex::new(Vec::new()),
            gate: None,
        })
    }

    fn fetched(&self) -> Vec<String> {
        self.fetched.lock().unwrap().clone()
    }
}

/// Mono 8-bit 8 kHz silence of the given length, as WAV.
fn wav(milliseconds: i64) -> Vec<u8> {
    let data = vec![0x80u8; (milliseconds * 8) as usize];
    let mut wav = Vec::with_capacity(44 + data.len());
    wav.extend_from_slice(b"RIFF");
    wav.extend_from_slice(&(36 + data.len() as u32).to_le_bytes());
    wav.extend_from_slice(b"WAVEfmt ");
    wav.extend_from_slice(&16u32.to_le_bytes());
    wav.extend_from_slice(&1u16.to_le_bytes());
    wav.extend_from_slice(&1u16.to_le_bytes());
    wav.extend_from_slice(&8000u32.to_le_bytes());
    wav.extend_from_slice(&8000u32.to_le_bytes());
    wav.extend_from_slice(&1u16.to_le_bytes());
    wav.extend_from_slice(&8u16.to_le_bytes());
    wav.extend_from_slice(b"data");
    wav.extend_from_slice(&(data.len() as u32).to_le_bytes());
    wav.extend_from_slice(&data);
    wav
}

impl Source for Offering {
    fn key(&self) -> &'static str {
        self.key
    }
    fn name(&self) -> &'static str {
        "Offering"
    }
    fn lane(&self) -> Lane {
        Lane::Upgrade
    }
    fn find<'a>(&'a self, _: &'a Wanted) -> BoxFuture<'a, Result<Vec<Candidate>, SourceError>> {
        Box::pin(async move { Ok(self.offers.iter().map(|(offer, _)| offer.clone()).collect()) })
    }
    fn fetch<'a>(
        &'a self,
        candidate: &'a Candidate,
        into: &'a Path,
    ) -> BoxFuture<'a, Result<PathBuf, SourceError>> {
        Box::pin(async move {
            self.fetched.lock().unwrap().push(candidate.id.clone());
            if let Some(gate) = &self.gate {
                gate.notified().await;
            }
            let delivers = self
                .offers
                .iter()
                .find(|(offer, _)| offer.id == candidate.id)
                .map(|(_, delivers)| *delivers)
                .unwrap();
            let length = AIRBAG_MS.with(|length| *length.lock().unwrap());
            Ok(match delivers {
                Delivers::Lossless | Delivers::TooLong => {
                    let extra = if matches!(delivers, Delivers::TooLong) {
                        60_000
                    } else {
                        0
                    };
                    let file = into.join("audio.wav");
                    std::fs::write(&file, wav(length + extra)).unwrap();
                    file
                }
                Delivers::Lossy => {
                    let file = into.join("audio.opus");
                    std::fs::copy(audio_fixture("opus.opus"), &file).unwrap();
                    file
                }
            })
        })
    }
}

thread_local! {
    /// Airbag's length, as the catalog has it, for the made-up sources.
    static AIRBAG_MS: Mutex<i64> = const { Mutex::new(0) };
}

struct Setup {
    app: Router,
    state: AppState,
    fetcher: Arc<Fetcher>,
    album: String,
    airbag: String,
    audio_folder: tempfile::TempDir,
    _musicbrainz: MockServer,
}

/// OK Computer in the catalog, with Airbag's audio fetched by [`Filler`],
/// and `upgrades` set up.
async fn setup(upgrades: Vec<Arc<dyn Source>>) -> Setup {
    setup_in(upgrades, None).await
}

/// As [`setup`], with a music folder that fetched audio is saved into.
async fn setup_in(upgrades: Vec<Arc<dyn Source>>, music: Option<&MusicFolder>) -> Setup {
    let musicbrainz = MockServer::start().await;
    mount_album(&musicbrainz).await;
    let audio_folder = tempfile::tempdir().unwrap();
    let mut state = match music {
        Some(folder) => common::state_with_music(&musicbrainz, folder).await,
        None => common::state(&musicbrainz).await,
    };
    state.audio = Arc::new(AudioStore::new(audio_folder.path().to_owned()));
    let mut sources: Vec<Arc<dyn Source>> = vec![Arc::new(Filler)];
    sources.extend(upgrades);
    let fetcher = Arc::new(
        Fetcher::new(state.db.clone(), Arc::clone(&state.audio), sources)
            .with_music_folder(state.local.clone(), music.is_some()),
    );
    state.fetcher = Some(Arc::clone(&fetcher));
    let app = api::router(state.clone());

    let (_, album) = post(
        &app,
        "/api/v1/catalog/albums",
        json!({ "musicbrainz_id": ALBUM }),
    )
    .await;
    let album_id = album["id"].as_str().unwrap().to_owned();
    let airbag = &album["tracks"][0];
    AIRBAG_MS.with(|length| *length.lock().unwrap() = airbag["duration_ms"].as_i64().unwrap());
    post(
        &app,
        &format!("/api/v1/catalog/albums/{album_id}/fetch"),
        json!({}),
    )
    .await;
    assert!(fetcher.run_next().await.unwrap());
    Setup {
        app,
        state,
        fetcher,
        album: album_id,
        airbag: airbag["id"].as_str().unwrap().to_owned(),
        audio_folder,
        _musicbrainz: musicbrainz,
    }
}

impl Setup {
    async fn request(&self) -> Value {
        let (status, body) = post(
            &self.app,
            &format!("/api/v1/catalog/tracks/{}/upgrade", self.airbag),
            json!({}),
        )
        .await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body
    }

    async fn status(&self) -> Value {
        get(
            &self.app,
            &format!("/api/v1/catalog/tracks/{}/upgrade", self.airbag),
        )
        .await
        .1
    }

    async fn renditions(&self) -> Vec<Value> {
        let (_, track) = get(
            &self.app,
            &format!("/api/v1/catalog/tracks/{}", self.airbag),
        )
        .await;
        track["renditions"].as_array().unwrap().clone()
    }

    fn stored_files(&self) -> Vec<String> {
        let mut files = Vec::new();
        for folder in std::fs::read_dir(self.audio_folder.path())
            .unwrap()
            .flatten()
        {
            if folder.file_name() == ".incoming" {
                continue;
            }
            for file in std::fs::read_dir(folder.path()).unwrap().flatten() {
                files.push(format!(
                    "{}/{}",
                    folder.file_name().to_string_lossy(),
                    file.file_name().to_string_lossy()
                ));
            }
        }
        files
    }
}

#[tokio::test]
async fn the_best_better_offer_replaces_what_was_fetched_before() {
    let source = Offering::new(vec![
        offer("mp3-128", mp3(128), Delivers::Lossy),
        offer("flac", flac(), Delivers::Lossless),
    ]);
    let setup = setup(vec![source.clone()]).await;
    assert_eq!(setup.stored_files().len(), 1);

    let asked = setup.request().await;
    assert_eq!(asked["state"], "queued");
    assert_eq!(asked["available"], true);
    assert!(setup.fetcher.run_next_upgrade().await.unwrap());

    assert_eq!(source.fetched(), ["flac"]);
    let renditions = setup.renditions().await;
    assert_eq!(renditions.len(), 1, "{renditions:?}");
    assert_eq!(renditions[0]["codec"], "wav");
    assert_eq!(renditions[0]["lossless"], true);
    assert_eq!(renditions[0]["provider"], "offering");
    // The lossy file fetched before is gone with its rendition.
    let files = setup.stored_files();
    assert_eq!(files.len(), 1, "{files:?}");
    assert!(files[0].starts_with("offering/"), "{files:?}");

    let status = setup.status().await;
    assert_eq!(status["state"], "done");
    let offers = status["offers"].as_array().unwrap();
    assert_eq!(offers[0]["id"], "flac");
    assert_eq!(offers[0]["chosen"], true);
    assert_eq!(offers[0]["source_name"], "offering");
    assert_eq!(offers[1]["id"], "mp3-128");
    assert_eq!(offers[1]["chosen"], false);
}

#[tokio::test]
async fn copies_that_are_not_as_long_or_not_better_are_thrown_away() {
    let source = Offering::new(vec![
        offer("too-long", flac(), Delivers::TooLong),
        offer("says-flac", flac(), Delivers::Lossy),
        offer("real-flac", flac(), Delivers::Lossless),
    ]);
    let setup = setup(vec![source.clone()]).await;
    setup.request().await;

    setup.fetcher.run_next_upgrade().await.unwrap();

    assert_eq!(source.fetched(), ["too-long", "says-flac", "real-flac"]);
    assert_eq!(setup.renditions().await[0]["lossless"], true);
}

#[tokio::test]
async fn when_nothing_is_better_the_request_fails_and_says_so() {
    let source = Offering::new(vec![offer("mp3-64", mp3(1), Delivers::Lossy)]);
    let setup = setup(vec![source.clone()]).await;
    setup.request().await;

    setup.fetcher.run_next_upgrade().await.unwrap();

    assert!(source.fetched().is_empty());
    let status = setup.status().await;
    assert_eq!(status["state"], "failed");
    assert_eq!(
        status["error"],
        "Nothing found is better than the audio the track has."
    );
    assert_eq!(status["offers"].as_array().unwrap().len(), 1);
    assert_eq!(setup.renditions().await[0]["codec"], "opus");
}

#[tokio::test]
async fn a_person_can_choose_an_offer_the_server_would_not() {
    let source = Offering::new(vec![
        offer("mp3-64", mp3(1), Delivers::Lossy),
        offer("too-long", flac(), Delivers::TooLong),
    ]);
    let setup = setup(vec![source.clone()]).await;
    setup.request().await;
    setup.fetcher.run_next_upgrade().await.unwrap();
    assert_eq!(setup.status().await["state"], "failed");

    let choose = |id: &str| {
        let uri = format!("/api/v1/catalog/tracks/{}/upgrade/choose", setup.airbag);
        let body = json!({ "source": "offering", "id": id });
        let app = setup.app.clone();
        async move { post(&app, &uri, body).await }
    };
    let (status, body) = choose("mp3-64").await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["state"], "queued");
    // Only once the server is done with a track.
    let (status, body) = choose("mp3-64").await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(body["error"]["code"], "upgrade_in_progress");

    setup.fetcher.run_next_upgrade().await.unwrap();

    // The server tried the longer one itself, the first time round; the
    // person's choice was fetched alone, and kept although it is shorter.
    assert_eq!(source.fetched(), ["too-long", "mp3-64"]);
    let status = setup.status().await;
    assert_eq!(status["state"], "done", "{status}");
    let renditions = setup.renditions().await;
    assert_eq!(renditions.len(), 1);
    assert_eq!(renditions[0]["provider"], "offering");

    let (status, _) = choose("never-offered").await;
    assert_eq!(status, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn an_upgrade_cut_short_by_a_restart_takes_up_the_same_copy_first() {
    let source = Offering::new(vec![
        offer("flac-a", flac(), Delivers::Lossless),
        offer("flac-b", flac(), Delivers::Lossless),
    ]);
    let setup = setup(vec![source.clone()]).await;
    setup.request().await;
    // As if the server had asked the sources, picked flac-b, and stopped
    // while it downloaded.
    let job = jobs::latest_upgrade(&setup.state.db, setup.airbag.parse().unwrap())
        .await
        .unwrap()
        .unwrap();
    let offers = json!([
        { "source": "offering", "candidate": source.offers[0].0 },
        { "source": "offering", "candidate": source.offers[1].0 },
    ]);
    jobs::record_candidates(&setup.state.db, job.id, &offers.to_string())
        .await
        .unwrap();
    jobs::record_chosen(
        &setup.state.db,
        job.id,
        &json!({ "source": "offering", "id": "flac-b" }).to_string(),
    )
    .await
    .unwrap();
    sqlx::query("UPDATE fetch_job SET state = 'running' WHERE id = ?")
        .bind(job.id)
        .execute(&setup.state.db)
        .await
        .unwrap();
    jobs::requeue_interrupted(&setup.state.db).await.unwrap();

    setup.fetcher.run_next_upgrade().await.unwrap();

    assert_eq!(source.fetched(), ["flac-b"]);
}

#[tokio::test]
async fn a_slow_upgrade_does_not_hold_up_filling_in_missing_audio() {
    let gate = Arc::new(Notify::new());
    let source = Arc::new(Offering {
        key: "offering",
        offers: vec![offer("flac", flac(), Delivers::Lossless)],
        fetched: Mutex::new(Vec::new()),
        gate: Some(Arc::clone(&gate)),
    });
    let setup = setup(vec![source.clone()]).await;
    setup.request().await;
    let fetcher = Arc::clone(&setup.fetcher);
    let upgrading = tokio::spawn(async move { fetcher.run_next_upgrade().await.unwrap() });
    while source.fetched().is_empty() {
        tokio::time::sleep(Duration::from_millis(5)).await;
    }

    // Meanwhile, the rest of the album's audio is filled in.
    assert!(setup.fetcher.run_next().await.unwrap());
    let (_, album) = get(
        &setup.app,
        &format!("/api/v1/catalog/albums/{}", setup.album),
    )
    .await;
    assert_eq!(
        album["tracks"][1]["renditions"].as_array().unwrap().len(),
        1
    );
    assert!(!upgrading.is_finished());

    gate.notify_one();
    assert!(upgrading.await.unwrap());
}

#[tokio::test]
async fn a_whole_album_can_be_upgraded_and_its_progress_seen() {
    let source = Offering::new(vec![offer("flac", flac(), Delivers::Lossless)]);
    let setup = setup(vec![source.clone()]).await;

    let (status, body) = post(
        &setup.app,
        &format!("/api/v1/catalog/albums/{}/upgrade", setup.album),
        json!({}),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{body}");
    let tracks = body["tracks"].as_array().unwrap();
    assert_eq!(tracks.len(), 12);
    assert!(tracks.iter().all(|track| track["state"] == "queued"));
}

#[tokio::test]
async fn without_an_upgrade_source_asking_is_refused() {
    let setup = setup(Vec::new()).await;

    let (status, body) = post(
        &setup.app,
        &format!("/api/v1/catalog/tracks/{}/upgrade", setup.airbag),
        json!({}),
    )
    .await;

    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(body["error"]["code"], "upgrades_disabled");
    assert_eq!(setup.status().await["available"], false);
}

#[tokio::test]
async fn better_audio_replaces_a_copy_saved_into_the_music_folder_but_not_the_owner_s_files() {
    let music = MusicFolder::new();
    let source = Offering::new(vec![offer("flac", flac(), Delivers::Lossless)]);
    let setup = setup_in(vec![source.clone()], Some(&music)).await;
    let saved = music.path("Radiohead/OK Computer/01 Airbag.opus");
    assert!(saved.is_file());
    // The owner's own file of another track, beside it.
    music.write("Radiohead/OK Computer/cover.jpg", b"a picture");

    setup.request().await;
    assert!(setup.fetcher.run_next_upgrade().await.unwrap());

    let renditions = setup.renditions().await;
    assert_eq!(renditions.len(), 1, "{renditions:?}");
    assert_eq!(renditions[0]["provider"], "local");
    assert_eq!(renditions[0]["codec"], "wav");
    assert!(!saved.exists());
    assert!(music.path("Radiohead/OK Computer/01 Airbag.wav").is_file());
    assert!(music.path("Radiohead/OK Computer/cover.jpg").is_file());
    assert!(setup.stored_files().is_empty());
}
