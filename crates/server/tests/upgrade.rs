//! Finding better audio for tracks: the upgrade queue, end to end.

mod common;

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::Router;
use axum::body::Body;
use axum::http::{Method, Request, StatusCode, header};
use common::{ALBUM, MusicFolder, audio_fixture, get, mount_album, post, send, send_raw};
use modulo_server::fetch::jobs;
use modulo_server::fetch::progress::{Report, Transfer};
use modulo_server::fetch::prowlarr::{Polling, Prowlarr, Settings};
use modulo_server::fetch::upgrade::MOST_DOWNLOADS;
use modulo_server::fetch::{
    BoxFuture, Candidate, Fetcher, Lane, Quality, Source, SourceError, Wanted,
};
use modulo_server::storage::AudioStore;
use modulo_server::{AppState, api, auth};
use serde_json::{Value, json};
use tokio::sync::{Notify, Semaphore};
use wiremock::matchers::{body_string_contains, method, path, query_param};
use wiremock::{Mock, MockServer, ResponseTemplate};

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

    /// The ID people are given for the offer made as `offer(id, ..)`.
    async fn id_of(&self, id: &str) -> String {
        let status = self.status().await;
        status["offers"]
            .as_array()
            .unwrap()
            .iter()
            .find(|offer| offer["title"] == format!("Airbag ({id})"))
            .and_then(|offer| offer["id"].as_str())
            .unwrap()
            .to_owned()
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
    assert_eq!(offers[0]["title"], "Airbag (flac)");
    assert_eq!(offers[0]["chosen"], true);
    assert_eq!(offers[0]["source_name"], "offering");
    assert_eq!(offers[1]["title"], "Airbag (mp3-128)");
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
async fn an_instrumental_is_not_taken_for_the_song_however_good_it_is() {
    let source = Offering::new(vec![
        offer("Instrumental", flac(), Delivers::Lossless),
        offer("Karaoke Version", flac(), Delivers::Lossless),
        offer("a cappella", flac(), Delivers::Lossless),
        offer("flac", flac(), Delivers::Lossless),
    ]);
    let setup = setup(vec![source.clone()]).await;
    setup.request().await;

    setup.fetcher.run_next_upgrade().await.unwrap();

    assert_eq!(source.fetched(), ["flac"]);
    let status = setup.status().await;
    assert_eq!(status["state"], "done");
    // They are still offered, for a person to choose.
    assert_eq!(status["offers"].as_array().unwrap().len(), 4);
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
    let offered = setup.id_of("mp3-64").await;
    assert_ne!(offered, "mp3-64", "the source's own ID was given");
    let (status, body) = choose(&offered).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["state"], "queued");
    // Only once the server is done with a track.
    let (status, body) = choose(&offered).await;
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

    // Nor is an offer known by its source's own ID.
    for id in ["never-offered", "mp3-64"] {
        let (status, _) = choose(id).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{id}");
    }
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

#[tokio::test]
async fn an_offer_is_chosen_without_anyone_being_sent_what_is_secret_in_it() {
    const KEY: &str = "test-only-prowlarr-key";
    const PASSKEY: &str = "test-only-tracker-passkey";
    const PASSWORD: &str = "test-only-qbittorrent-password";
    const MEMBER: &str = "test-member-token";
    let magnet = |hash: char| {
        format!(
            "magnet:?xt=urn:btih:{}&tr=http://tracker.invalid/{PASSKEY}/announce",
            hash.to_string().repeat(40)
        )
    };

    // Prowlarr and qBittorrent, both.
    let programs = MockServer::start().await;
    let downloads = tempfile::tempdir().unwrap();
    let source = Prowlarr::new(Settings {
        prowlarr_url: &programs.uri(),
        prowlarr_api_key: KEY,
        qbittorrent_url: &programs.uri(),
        qbittorrent_username: "modulo",
        qbittorrent_password: PASSWORD,
        downloads: downloads.path().to_owned(),
        time_limit: Some(Duration::from_secs(5)),
    })
    .unwrap()
    .with_polling(Polling(Duration::from_millis(1)));
    let setup = setup(vec![Arc::new(source) as Arc<dyn Source>]).await;

    let audio = wav(AIRBAG_MS.with(|length| *length.lock().unwrap()));
    std::fs::create_dir_all(downloads.path().join("OK Computer")).unwrap();
    std::fs::write(downloads.path().join("OK Computer/01 Airbag.wav"), &audio).unwrap();
    // One release has the key in its link, the other a passkey in its magnet.
    Mock::given(path("/api/v1/search"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([
            {
                "guid": "1", "title": "Radiohead - OK Computer [FLAC]", "seeders": 5,
                "protocol": "torrent",
                "downloadUrl": format!("{}/1/download?apikey={KEY}&link=abc", programs.uri()),
            },
            {
                "guid": "2", "title": "Radiohead - OK Computer [MP3 320]", "seeders": 5,
                "protocol": "torrent",
                "magnetUrl": magnet('b'),
            },
        ])))
        .mount(&programs)
        .await;
    Mock::given(path("/1/download"))
        .and(query_param("apikey", KEY))
        .respond_with(ResponseTemplate::new(302).insert_header("location", magnet('a')))
        .expect(1)
        .mount(&programs)
        .await;
    Mock::given(path("/api/v2/auth/login"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("set-cookie", "SID=session-1; path=/")
                .set_body_string("Ok."),
        )
        .mount(&programs)
        .await;
    Mock::given(path("/api/v2/torrents/info"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([])))
        .mount(&programs)
        .await;
    for hash in ["aaaa", "bbbb"] {
        Mock::given(method("POST"))
            .and(path("/api/v2/torrents/add"))
            .and(body_string_contains(hash))
            .and(body_string_contains(PASSKEY))
            .respond_with(ResponseTemplate::new(200))
            .expect(1)
            .mount(&programs)
            .await;
    }
    Mock::given(path("/api/v2/torrents/files"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([{
            "index": 0, "name": "OK Computer/01 Airbag.wav", "size": audio.len(),
            "progress": 1.0, "priority": 1,
        }])))
        .mount(&programs)
        .await;
    for done in ["filePrio", "start"] {
        Mock::given(path(format!("/api/v2/torrents/{done}")))
            .respond_with(ResponseTemplate::new(200))
            .mount(&programs)
            .await;
    }

    let member = auth::store::create_user(&setup.state.db, "member", "!", false)
        .await
        .unwrap();
    auth::store::create_session(&setup.state.db, member.id, &auth::hash_token(MEMBER), "x")
        .await
        .unwrap();
    // Asks as the member, and looks through all that comes back.
    let ask = |method: Method, uri: String, body: Value| {
        let app = setup.app.clone();
        async move {
            let request = Request::builder()
                .method(method)
                .uri(&uri)
                .header(header::AUTHORIZATION, format!("Bearer {MEMBER}"))
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(body.to_string()))
                .unwrap();
            let (status, headers, bytes) = send_raw(&app, request).await;
            let sent = format!("{headers:?} {}", String::from_utf8_lossy(&bytes));
            for secret in [KEY, PASSKEY, PASSWORD, "apikey", "magnet:"] {
                assert!(!sent.contains(secret), "{uri} sent {secret}: {sent}");
            }
            let body: Value = serde_json::from_slice(&bytes).unwrap_or(Value::Null);
            (status, body)
        }
    };
    let track = format!("/api/v1/catalog/tracks/{}", setup.airbag);
    let album = format!("/api/v1/catalog/albums/{}", setup.album);
    let upgrade = format!("{track}/upgrade");
    let choose = format!("{upgrade}/choose");
    let offer = |status: &Value, named: &str| {
        status["offers"]
            .as_array()
            .unwrap()
            .iter()
            .find(|offer| offer["title"].as_str().unwrap().contains(named))
            .unwrap_or_else(|| panic!("no {named} in {status}"))
            .clone()
    };

    let (status, body) = ask(Method::POST, upgrade.clone(), json!({})).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert!(setup.fetcher.run_next_upgrade().await.unwrap());
    let (_, found) = ask(Method::GET, upgrade.clone(), json!({})).await;
    assert_eq!(found["state"], "done", "{found}");
    assert_eq!(offer(&found, "FLAC")["chosen"], true);

    let mp3 = offer(&found, "MP3");
    let body = json!({ "source": mp3["source"], "id": mp3["id"] });
    let (status, body) = ask(Method::POST, choose.clone(), body).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert!(setup.fetcher.run_next_upgrade().await.unwrap());
    let (_, fetched) = ask(Method::GET, upgrade.clone(), json!({})).await;
    assert_eq!(fetched["state"], "done", "{fetched}");
    assert_eq!(offer(&fetched, "MP3")["chosen"], true);
    assert_eq!(offer(&fetched, "FLAC")["chosen"], false);

    // Nor does anything else said of the track once it has that audio.
    for uri in [
        track.clone(),
        format!("{track}/levels"),
        album.clone(),
        format!("{album}/upgrade"),
        format!("{album}/fetch"),
    ] {
        ask(Method::GET, uri, json!({})).await;
    }

    // Nor does a failure say so.
    programs.verify().await;
    programs.reset().await;
    let flac = offer(&fetched, "FLAC");
    let body = json!({ "source": flac["source"], "id": flac["id"] });
    let (status, body) = ask(Method::POST, choose, body).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert!(setup.fetcher.run_next_upgrade().await.unwrap());
    let (_, failed) = ask(Method::GET, upgrade, json!({})).await;
    assert_eq!(failed["state"], "failed", "{failed}");
    ask(Method::GET, format!("{album}/upgrade"), json!({})).await;
}

// --- Where upgrades have got to ----------------------------------------------

/// An upgrade source with a lossless copy of every track, whose downloads
/// wait to be let through, saying meanwhile that they are 12th in line.
struct Slow {
    /// The batch each offer is fetched in, by its ID.
    batch: fn(&str) -> Option<String>,
    /// How many of its batches download at once.
    at_once: usize,
    let_through: Semaphore,
    under_way: AtomicUsize,
    most_at_once: AtomicUsize,
    canceled: Mutex<Vec<String>>,
}

impl Slow {
    fn new(batch: fn(&str) -> Option<String>) -> Arc<Self> {
        Arc::new(Self {
            batch,
            at_once: MOST_DOWNLOADS,
            let_through: Semaphore::new(0),
            under_way: AtomicUsize::new(0),
            most_at_once: AtomicUsize::new(0),
            canceled: Mutex::new(Vec::new()),
        })
    }

    fn let_through(&self, downloads: usize) {
        self.let_through.add_permits(downloads);
    }

    fn under_way(&self) -> usize {
        self.under_way.load(Ordering::SeqCst)
    }

    fn most_at_once(&self) -> usize {
        self.most_at_once.load(Ordering::SeqCst)
    }
}

impl Source for Slow {
    fn key(&self) -> &'static str {
        "slow"
    }
    fn name(&self) -> &'static str {
        "Slow"
    }
    fn lane(&self) -> Lane {
        Lane::Upgrade
    }
    fn find<'a>(
        &'a self,
        wanted: &'a Wanted,
    ) -> BoxFuture<'a, Result<Vec<Candidate>, SourceError>> {
        Box::pin(async move {
            Ok(vec![Candidate {
                // The length goes with it, for the file fetched.
                id: format!("{}|{}", wanted.title, wanted.duration_ms.unwrap_or(0)),
                title: format!("{} (flac)", wanted.title),
                duration_ms: wanted.duration_ms,
                quality: flac(),
                size_bytes: Some(30_000_000),
                detail: Some("shared by someone".into()),
            }])
        })
    }
    fn fetch<'a>(
        &'a self,
        candidate: &'a Candidate,
        into: &'a Path,
    ) -> BoxFuture<'a, Result<PathBuf, SourceError>> {
        Box::pin(async move { unreachable!("{candidate:?} {into:?} fetched without a report") })
    }
    fn fetch_reporting<'a>(
        &'a self,
        candidate: &'a Candidate,
        into: &'a Path,
        report: &'a Report,
    ) -> BoxFuture<'a, Result<PathBuf, SourceError>> {
        Box::pin(async move {
            report.say(Transfer::Queued {
                place: Some(12),
                remote: true,
            });
            let now = self.under_way.fetch_add(1, Ordering::SeqCst) + 1;
            self.most_at_once.fetch_max(now, Ordering::SeqCst);
            self.let_through.acquire().await.unwrap().forget();
            self.under_way.fetch_sub(1, Ordering::SeqCst);
            let length: i64 = candidate.id.rsplit('|').next().unwrap().parse().unwrap();
            let file = into.join("audio.wav");
            std::fs::write(&file, wav(length)).unwrap();
            Ok(file)
        })
    }
    fn batch_key(&self, candidate: &Candidate) -> Option<String> {
        (self.batch)(&candidate.id)
    }
    fn downloads_at_once(&self) -> usize {
        self.at_once
    }
    fn cancel<'a>(&'a self, candidate: &'a Candidate) -> BoxFuture<'a, ()> {
        Box::pin(async move { self.canceled.lock().unwrap().push(candidate.id.clone()) })
    }
    fn time_limit(&self) -> Option<Duration> {
        Some(Duration::from_secs(60 * 60))
    }
}

/// Asks `check` until it has an answer, for up to five seconds.
async fn eventually<T, F, Fut>(what: &str, mut check: F) -> T
where
    F: FnMut() -> Fut,
    Fut: std::future::Future<Output = Option<T>>,
{
    for _ in 0..500 {
        if let Some(answer) = check().await {
            return answer;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    panic!("waited too long for {what}");
}

impl Setup {
    async fn album_upgrades(&self) -> Vec<Value> {
        let (_, body) = get(
            &self.app,
            &format!("/api/v1/catalog/albums/{}/upgrade", self.album),
        )
        .await;
        body["tracks"].as_array().unwrap().clone()
    }

    async fn upgrade_album(&self) {
        let (status, body) = post(
            &self.app,
            &format!("/api/v1/catalog/albums/{}/upgrade", self.album),
            json!({}),
        )
        .await;
        assert_eq!(status, StatusCode::OK, "{body}");
    }

    /// Every track of the album with audio, as a fetch gives it.
    async fn fill_album(&self) {
        while self.fetcher.run_next().await.unwrap() {}
    }

    /// Someone else, who is no administrator; returns their token.
    async fn person(&self, username: &str) -> String {
        let user = auth::store::create_user(&self.state.db, username, "!", false)
            .await
            .unwrap();
        let token = format!("{username}-token");
        auth::store::create_session(
            &self.state.db,
            user.id,
            &auth::hash_token(&token),
            "test harness",
        )
        .await
        .unwrap();
        token
    }

    async fn track_id(&self, place: usize) -> String {
        let (_, album) = get(&self.app, &format!("/api/v1/catalog/albums/{}", self.album)).await;
        album["tracks"][place]["id"].as_str().unwrap().to_owned()
    }

    async fn stop(&self, token: Option<&str>) -> (StatusCode, Value) {
        let mut request = Request::post(format!(
            "/api/v1/catalog/tracks/{}/upgrade/stop",
            self.airbag
        ));
        if let Some(token) = token {
            request = request.header(header::AUTHORIZATION, format!("Bearer {token}"));
        }
        send(&self.app, request.body(Body::empty()).unwrap()).await
    }
}

async fn as_person(app: &Router, method: Method, uri: &str, token: &str) -> (StatusCode, Value) {
    send(
        app,
        Request::builder()
            .method(method)
            .uri(uri)
            .header(header::AUTHORIZATION, format!("Bearer {token}"))
            .header(header::CONTENT_TYPE, "application/json")
            .body(Body::from("{}"))
            .unwrap(),
    )
    .await
}

#[tokio::test]
async fn an_upgrade_says_where_it_waits_and_what_it_went_through() {
    let source = Offering::new(vec![
        offer("too-long", flac(), Delivers::TooLong),
        offer("says-flac", flac(), Delivers::Lossy),
        offer("real-flac", flac(), Delivers::Lossless),
    ]);
    let setup = setup(vec![source.clone()]).await;

    let asked = setup.request().await;

    assert_eq!(asked["stage"]["step"], "waiting", "{asked}");
    assert_eq!(asked["stage"]["ahead"], 0);
    assert_eq!(asked["can_stop"], true);
    assert!(asked["requested_at"].is_i64());
    assert!(asked["finished_at"].is_null());

    setup.fetcher.run_next_upgrade().await.unwrap();

    let status = setup.status().await;
    assert_eq!(status["state"], "done", "{status}");
    assert!(status["stage"].is_null());
    assert_eq!(status["can_stop"], false);
    assert!(status["finished_at"].is_i64());
    // The copies given up on, each with why, and never their source's ID.
    let tried = status["tried"].as_array().unwrap();
    assert_eq!(tried.len(), 2, "{tried:?}");
    assert_eq!(tried[0]["title"], "Airbag (too-long)");
    assert_eq!(tried[0]["source_name"], "offering");
    assert_eq!(
        tried[0]["reason"],
        "What arrived is not as long as the track."
    );
    // Said to be FLAC, it was the lossy file, a different length too.
    assert_eq!(tried[1]["title"], "Airbag (says-flac)");
    assert_eq!(
        tried[1]["reason"],
        "What arrived is not as long as the track."
    );
    assert!(tried.iter().all(|copy| copy.get("id").is_none()));
    // What the track had before.
    assert_eq!(status["replaced"]["codec"], "opus");
    assert_eq!(status["replaced"]["lossless"], false);
}

#[tokio::test]
async fn places_in_line_are_counted_among_those_at_the_same_step() {
    let source = Offering::new(vec![offer("flac", flac(), Delivers::Lossless)]);
    let setup = setup(vec![source.clone()]).await;
    setup.upgrade_album().await;

    let tracks = setup.album_upgrades().await;
    assert_eq!(tracks.len(), 12);
    for (place, track) in tracks.iter().enumerate() {
        assert_eq!(track["stage"]["step"], "waiting", "{track}");
        assert_eq!(track["stage"]["ahead"], place);
    }

    // As if the sources had been asked about the first two.
    for track in &tracks[..2] {
        let job = jobs::latest_upgrade(
            &setup.state.db,
            track["track_id"].as_str().unwrap().parse().unwrap(),
        )
        .await
        .unwrap()
        .unwrap();
        jobs::record_candidates(&setup.state.db, job.id, "[]")
            .await
            .unwrap();
    }

    let places: Vec<(String, i64)> = setup
        .album_upgrades()
        .await
        .iter()
        .take(4)
        .map(|track| {
            (
                track["stage"]["step"].as_str().unwrap().to_owned(),
                track["stage"]["ahead"].as_i64().unwrap(),
            )
        })
        .collect();
    assert_eq!(
        places,
        [
            ("found".to_owned(), 0),
            ("found".to_owned(), 1),
            ("waiting".to_owned(), 0),
            ("waiting".to_owned(), 1),
        ]
    );
}

#[tokio::test]
async fn upgrades_are_all_searched_at_once_and_a_few_download_side_by_side() {
    let source = Slow::new(|_| None);
    let setup = setup(vec![source.clone()]).await;
    setup.fill_album().await;
    setup.fetcher.start();

    setup.upgrade_album().await;

    let tracks = eventually("the album to be searched", || async {
        let tracks = setup.album_upgrades().await;
        let fetching = tracks
            .iter()
            .filter(|track| track["stage"]["transfer"]["state"] == "queued")
            .count();
        let found = tracks
            .iter()
            .filter(|track| track["stage"]["step"] == "found")
            .count();
        (fetching == MOST_DOWNLOADS && found == 12 - MOST_DOWNLOADS).then_some(tracks)
    })
    .await;
    assert_eq!(source.most_at_once(), MOST_DOWNLOADS);
    // A download says where it is, as its source said.
    let stage = &tracks
        .iter()
        .find(|track| track["stage"]["step"] == "fetching")
        .unwrap()["stage"];
    assert_eq!(
        stage["transfer"],
        json!({ "state": "queued", "place": 12, "remote": true })
    );
    assert_eq!(
        (stage["attempt"].as_i64(), stage["attempts"].as_i64()),
        (Some(1), Some(1))
    );
    assert_eq!(stage["copy"]["source_name"], "slow");
    assert_eq!(stage["copy"]["detail"], "shared by someone");
    assert!(stage["copy"].get("id").is_none());
    assert_eq!(
        stage["gives_up_at"].as_i64().unwrap() - stage["since"].as_i64().unwrap(),
        60 * 60
    );
    // The rest wait their turn to download, in order.
    let mut ahead: Vec<i64> = tracks
        .iter()
        .filter(|track| track["stage"]["step"] == "found")
        .map(|track| track["stage"]["ahead"].as_i64().unwrap())
        .collect();
    ahead.sort_unstable();
    assert_eq!(ahead, (0..9).collect::<Vec<i64>>());

    source.let_through(12);

    eventually("every upgrade to end", || async {
        setup.album_upgrades().await.is_empty().then_some(())
    })
    .await;
    let (_, album) = get(
        &setup.app,
        &format!("/api/v1/catalog/albums/{}", setup.album),
    )
    .await;
    for track in album["tracks"].as_array().unwrap() {
        assert_eq!(track["renditions"][0]["lossless"], true, "{track}");
    }
    assert_eq!(source.most_at_once(), MOST_DOWNLOADS);
}

#[tokio::test]
async fn downloads_a_source_does_together_run_together() {
    let source = Slow::new(|_| Some("one torrent".into()));
    let setup = setup(vec![source.clone()]).await;
    setup.fill_album().await;
    setup.fetcher.start();

    setup.upgrade_album().await;

    // The whole album at once, though no more than three batches are.
    eventually("the whole album to download at once", || async {
        (source.under_way() == 12).then_some(())
    })
    .await;
    source.let_through(12);
    eventually("every upgrade to end", || async {
        setup.album_upgrades().await.is_empty().then_some(())
    })
    .await;
}

#[tokio::test]
async fn stopping_an_upgrade_under_way_cancels_it_at_its_source() {
    let source = Slow::new(|_| None);
    let setup = setup(vec![source.clone()]).await;
    setup.fetcher.start();
    setup.request().await;
    eventually("the download to start", || async {
        (setup.status().await["stage"]["step"] == "fetching").then_some(())
    })
    .await;

    let (status, body) = setup.stop(None).await;

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["state"], "stopped");
    assert_eq!(body["error"], "Stopped.");
    assert_eq!(body["can_stop"], false);
    assert!(body["stage"].is_null());
    assert_eq!(source.canceled.lock().unwrap().len(), 1);
    assert_eq!(setup.renditions().await[0]["codec"], "opus");
    // Stopping is nobody's failure.
    let (_, failures) = get(&setup.app, "/api/v1/admin/failures").await;
    assert_eq!(failures["items"], json!([]), "{failures}");
    // Stopping again changes nothing.
    let (status, body) = setup.stop(None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["state"], "stopped");
}

#[tokio::test]
async fn stopping_a_waiting_upgrade_drops_it_and_it_can_be_asked_for_again() {
    let source = Offering::new(vec![offer("flac", flac(), Delivers::Lossless)]);
    let setup = setup(vec![source.clone()]).await;
    setup.request().await;

    let (status, body) = setup.stop(None).await;

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["state"], "stopped");
    assert!(!setup.fetcher.run_next_upgrade().await.unwrap());
    assert!(source.fetched().is_empty());
    assert_eq!(setup.request().await["state"], "queued");
}

#[tokio::test]
async fn only_whoever_asked_or_an_administrator_can_stop_an_upgrade() {
    let source = Offering::new(vec![offer("flac", flac(), Delivers::Lossless)]);
    let setup = setup(vec![source.clone()]).await;
    let sam = setup.person("sam").await;
    setup.request().await;
    let airbag = format!("/api/v1/catalog/tracks/{}/upgrade", setup.airbag);

    let (status, body) = setup.stop(Some(&sam)).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");
    assert_eq!(body["error"]["code"], "not_allowed");
    let (_, seen) = as_person(&setup.app, Method::GET, &airbag, &sam).await;
    assert_eq!(seen["can_stop"], false);
    assert_eq!(seen["state"], "queued");

    // What Sam asks for, Sam and an administrator can stop.
    let second = format!("/api/v1/catalog/tracks/{}/upgrade", setup.track_id(1).await);
    let (_, asked) = as_person(&setup.app, Method::POST, &second, &sam).await;
    assert_eq!(asked["can_stop"], true, "{asked}");
    let (status, stopped) = post(&setup.app, &format!("{second}/stop"), json!({})).await;
    assert_eq!(status, StatusCode::OK, "{stopped}");
    assert_eq!(stopped["state"], "stopped");
}

#[tokio::test]
async fn someone_s_upgrades_are_listed_with_their_tracks() {
    let source = Offering::new(vec![offer("flac", flac(), Delivers::Lossless)]);
    let setup = setup(vec![source.clone()]).await;
    let sam = setup.person("sam").await;
    setup.request().await;
    let second = format!("/api/v1/catalog/tracks/{}/upgrade", setup.track_id(1).await);
    as_person(&setup.app, Method::POST, &second, &sam).await;

    let (status, mine) = get(&setup.app, "/api/v1/upgrades").await;

    assert_eq!(status, StatusCode::OK, "{mine}");
    assert_eq!(mine["available"], true);
    let items = mine["items"].as_array().unwrap();
    assert_eq!(items.len(), 1, "{items:?}");
    assert_eq!(items[0]["title"], "Airbag");
    assert_eq!(items[0]["album"]["title"], "OK Computer");
    assert_eq!(items[0]["renditions"][0]["codec"], "opus");
    assert_eq!(items[0]["upgrade"]["state"], "queued");
    assert_eq!(items[0]["upgrade"]["stage"]["step"], "waiting");
    assert_eq!(items[0]["upgrade"]["can_stop"], true);
    // Sam's is behind it in line, and only in Sam's list.
    let (_, sams) = as_person(&setup.app, Method::GET, "/api/v1/upgrades", &sam).await;
    let items = sams["items"].as_array().unwrap();
    assert_eq!(items.len(), 1);
    assert_eq!(items[0]["title"], "Paranoid Android");
    assert_eq!(items[0]["upgrade"]["stage"]["ahead"], 1);

    setup.fetcher.run_next_upgrade().await.unwrap();

    let (_, mine) = get(&setup.app, "/api/v1/upgrades").await;
    let upgrade = &mine["items"][0]["upgrade"];
    assert_eq!(upgrade["state"], "done", "{mine}");
    assert_eq!(upgrade["replaced"]["codec"], "opus");
    assert_eq!(mine["items"][0]["renditions"][0]["lossless"], true);
}

// --- How many download at once -----------------------------------------------

/// A source on which several people share a lossless copy of every track,
/// and one an MP3, each sending one file at a time, as on Soulseek. Its
/// downloads wait to be let through.
struct Sharers {
    at_once: usize,
    let_through: Semaphore,
    /// Who each download asked for is from, in order.
    from: Mutex<Vec<String>>,
}

impl Sharers {
    const LOSSLESS: [&'static str; 3] = ["alice", "bob", "carol"];

    fn new(at_once: usize) -> Arc<Self> {
        Arc::new(Self {
            at_once,
            let_through: Semaphore::new(0),
            from: Mutex::new(Vec::new()),
        })
    }

    /// How many downloads were asked of each person.
    fn asked_of(&self) -> Vec<(String, usize)> {
        let mut counts = std::collections::BTreeMap::new();
        for who in self.from.lock().unwrap().iter() {
            *counts.entry(who.clone()).or_default() += 1;
        }
        counts.into_iter().collect()
    }
}

impl Source for Sharers {
    fn key(&self) -> &'static str {
        "sharers"
    }
    fn name(&self) -> &'static str {
        "Sharers"
    }
    fn lane(&self) -> Lane {
        Lane::Upgrade
    }
    fn find<'a>(
        &'a self,
        wanted: &'a Wanted,
    ) -> BoxFuture<'a, Result<Vec<Candidate>, SourceError>> {
        Box::pin(async move {
            let length = wanted.duration_ms.unwrap_or(0);
            let copy = |who: &str, quality| Candidate {
                id: format!("{who}|{}|{length}", wanted.title),
                title: wanted.title.clone(),
                duration_ms: wanted.duration_ms,
                quality,
                size_bytes: Some(30_000_000),
                detail: Some(who.to_owned()),
            };
            // The MP3 first, as a source may list them: it is worse all
            // the same.
            let mut found = vec![copy("dave", mp3(320))];
            found.extend(Self::LOSSLESS.iter().map(|who| copy(who, flac())));
            Ok(found)
        })
    }
    fn fetch<'a>(
        &'a self,
        candidate: &'a Candidate,
        into: &'a Path,
    ) -> BoxFuture<'a, Result<PathBuf, SourceError>> {
        Box::pin(async move {
            let who = candidate.id.split('|').next().unwrap().to_owned();
            self.from.lock().unwrap().push(who);
            self.let_through.acquire().await.unwrap().forget();
            let length: i64 = candidate.id.rsplit('|').next().unwrap().parse().unwrap();
            let file = into.join("audio.wav");
            std::fs::write(&file, wav(length)).unwrap();
            Ok(file)
        })
    }
    fn batch_key(&self, candidate: &Candidate) -> Option<String> {
        candidate.id.split('|').next().map(str::to_owned)
    }
    fn spreads(&self) -> bool {
        true
    }
    fn downloads_at_once(&self) -> usize {
        self.at_once
    }
}

#[tokio::test]
async fn an_album_is_spread_over_as_many_people_as_the_source_takes_at_once() {
    let source = Sharers::new(2);
    let setup = setup(vec![source.clone()]).await;
    setup.fill_album().await;
    setup.fetcher.start();

    setup.upgrade_album().await;

    // Every track is asked of one of two of the people with a lossless
    // copy, half of each; the rest wait in line there.
    eventually("every track to be asked for", || async {
        (source.from.lock().unwrap().len() == 12).then_some(())
    })
    .await;
    assert_eq!(
        source.asked_of(),
        [("alice".to_owned(), 6), ("bob".to_owned(), 6)]
    );

    source.let_through.add_permits(12);
    eventually("every upgrade to end", || async {
        setup.album_upgrades().await.is_empty().then_some(())
    })
    .await;
    let (_, album) = get(
        &setup.app,
        &format!("/api/v1/catalog/albums/{}", setup.album),
    )
    .await;
    for track in album["tracks"].as_array().unwrap() {
        assert_eq!(track["renditions"][0]["lossless"], true, "{track}");
    }
}

#[tokio::test]
async fn with_room_an_album_is_spread_over_everyone_with_a_copy_as_good() {
    let source = Sharers::new(5);
    let setup = setup(vec![source.clone()]).await;
    setup.fill_album().await;
    setup.fetcher.start();

    setup.upgrade_album().await;

    eventually("every track to be asked for", || async {
        (source.from.lock().unwrap().len() == 12).then_some(())
    })
    .await;
    // Not the one with only an MP3.
    assert_eq!(
        source.asked_of(),
        [
            ("alice".to_owned(), 4),
            ("bob".to_owned(), 4),
            ("carol".to_owned(), 4)
        ]
    );
    source.let_through.add_permits(12);
    eventually("every upgrade to end", || async {
        setup.album_upgrades().await.is_empty().then_some(())
    })
    .await;
}

#[tokio::test]
async fn a_source_says_how_many_of_its_downloads_run_at_once() {
    let source = Slow::new(|_| None);
    let source = Arc::new(Slow {
        at_once: 5,
        ..Arc::into_inner(source).unwrap()
    });
    let setup = setup(vec![source.clone()]).await;
    setup.fill_album().await;
    setup.fetcher.start();

    setup.upgrade_album().await;

    eventually("five to download at once", || async {
        (source.under_way() == 5).then_some(())
    })
    .await;
    source.let_through(12);
    eventually("every upgrade to end", || async {
        setup.album_upgrades().await.is_empty().then_some(())
    })
    .await;
    assert_eq!(source.most_at_once(), 5);
}
