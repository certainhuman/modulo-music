//! Shared helpers: a fake MusicBrainz that serves responses recorded from the
//! real one, and an app wired to it with an in-memory database.

#![allow(dead_code)] // Each test binary uses a different subset.

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use modulo_server::admin::{Overview, Places};
use modulo_server::art::{Art, Services};
use modulo_server::artists::ArtistPages;
use modulo_server::auth::limit::SignInLimiter;
use modulo_server::contact::Contact;
use modulo_server::devices::Devices;
use modulo_server::listen::ListenCache;
use modulo_server::listenbrainz::ListenBrainzApi;
use modulo_server::loudness::{Analyzer, LoudnessWorker};
use modulo_server::lyrics::Lyrics;
use modulo_server::metadata_sources::{Clients, Defaults, Fallback, MetadataSources};
use modulo_server::musicbrainz::{MusicBrainz, Pacing};
use modulo_server::proxy::TrustedProxies;
use modulo_server::radio::Radio;
use modulo_server::sources::{Environment, SourceManager};
use modulo_server::storage::AudioStore;
use modulo_server::stream::StreamResolver;
use modulo_server::{AppState, auth, db};
use wiremock::matchers::{method, path, query_param};
use wiremock::{Mock, MockServer, ResponseTemplate};

/// Radiohead's "OK Computer" (release group), as recorded in the fixtures.
pub const ALBUM: &str = "b1392450-e666-3926-a536-22c65f834433";
/// The edition the importer should pick out of `releases_of_release_group.json`.
pub const ALBUM_EDITION: &str = "1834eae1-741b-3c03-9ca5-0df3decb43ea";
/// A cover of "Paranoid Android" credited to three artists.
pub const RECORDING: &str = "86f9b2ba-a847-4af2-9f72-9bb785b8fa62";
/// A well-formed ID that the fake MusicBrainz knows nothing about.
pub const UNKNOWN: &str = "00000000-0000-4000-8000-000000000000";

pub fn fixture(name: &str) -> String {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/musicbrainz")
        .join(name);
    std::fs::read_to_string(&path).unwrap_or_else(|error| panic!("{}: {error}", path.display()))
}

pub fn recorded(name: &str) -> ResponseTemplate {
    ResponseTemplate::new(200).set_body_raw(fixture(name), "application/json")
}

pub fn not_found() -> ResponseTemplate {
    ResponseTemplate::new(404).set_body_raw(fixture("not_found.json"), "application/json")
}

/// A client for the fake server that does not slow tests down.
/// The picture services, stood in for by `server` under `/caa/`,
/// `/wikidata/` and `/commons/`.
pub fn art_services(server: &MockServer) -> Services {
    let at = |path: &str| reqwest::Url::parse(&format!("{}/{path}/", server.uri())).unwrap();
    Services {
        cover_art: at("caa"),
        wikidata: at("wikidata"),
        commons: at("commons"),
        wikipedia: Some(at("wikipedia")),
    }
}

/// LRCLIB, as stood in for under `/lrclib/`.
pub fn lrclib_url(server: &MockServer) -> reqwest::Url {
    reqwest::Url::parse(&format!("{}/lrclib/", server.uri())).unwrap()
}

/// What the metadata services are, as set up for `server`, while the
/// Administration page has not changed them.
pub fn metadata_defaults(server: &MockServer) -> Defaults {
    let on = |path: &str| Fallback {
        address: format!("{}{path}", server.uri()),
        on: true,
    };
    Defaults {
        musicbrainz: server.uri(),
        musicbrainz_every: Duration::ZERO,
        cover_art_archive: format!("{}/caa/", server.uri()),
        listenbrainz_labs: on("/labs"),
        listenbrainz: on("/listenbrainz"),
        lrclib: on("/lrclib/"),
    }
}

pub fn client(server: &MockServer) -> MusicBrainz {
    let pacing = Pacing {
        min_interval: Duration::ZERO,
        busy_backoff: Duration::from_millis(1),
    };
    MusicBrainz::new(&server.uri(), "modulo-tests", pacing).unwrap()
}

/// The bearer token of the administrator that [`state`] signs in. The HTTP
/// helpers below send it unless a request brings its own.
pub const ADMIN_TOKEN: &str = "test-admin-token";
pub const ADMIN_USERNAME: &str = "admin";

/// A server with an empty catalog and one administrator, already signed in
/// under [`ADMIN_TOKEN`].
pub async fn state(server: &MockServer) -> AppState {
    let state = state_without_accounts(server).await;
    // These tests authenticate by token, so the account needs no real
    // password hash; this one matches no password.
    let admin = auth::store::create_user(&state.db, ADMIN_USERNAME, "!", true)
        .await
        .unwrap();
    auth::store::create_session(
        &state.db,
        admin.id,
        &auth::hash_token(ADMIN_TOKEN),
        "test harness",
    )
    .await
    .unwrap();
    state
}

/// A server as it is when first started: no accounts at all.
pub async fn state_without_accounts(server: &MockServer) -> AppState {
    let db = db::open_in_memory().await.unwrap();
    let audio = Arc::new(AudioStore::new(PathBuf::from("no audio folder")));
    let musicbrainz = Arc::new(client(server));
    let art = Arc::new(Art::new(
        db.clone(),
        PathBuf::from("no art folder"),
        "modulo-server tests",
        Arc::clone(&musicbrainz),
        None,
        art_services(server),
    ));
    // ListenBrainz's API for radio, under its own path on the mock.
    let radio = Arc::new(Radio::new(Some(
        ListenBrainzApi::new(
            &format!("{}/listenbrainz", server.uri()),
            "modulo-server tests",
        )
        .unwrap(),
    )));
    let lyrics = Arc::new(Lyrics::new(
        db.clone(),
        Some(lrclib_url(server)),
        "modulo-server tests",
        None,
    ));
    let metadata = Arc::new(MetadataSources::new(
        db.clone(),
        metadata_defaults(server),
        Clients {
            musicbrainz: Arc::clone(&musicbrainz),
            art: Arc::clone(&art),
            discovery: None,
            radio: Arc::clone(&radio),
            lyrics: Arc::clone(&lyrics),
            user_agent: "modulo-server tests".into(),
        },
    ));
    let devices_db = db.clone();
    let contact_db = db.clone();
    let shares = Arc::new(modulo_server::share::Shares::new(
        modulo_server::share::address::PublicAddress::load(db.clone(), None)
            .await
            .unwrap(),
    ));
    let limits = Arc::new(modulo_server::limits::Limits::with(
        db.clone(),
        modulo_server::limits::Settings::default(),
    ));
    let housekeeping = Arc::new(modulo_server::housekeeping::Housekeeping::new(
        db.clone(),
        Arc::clone(&audio),
        Arc::clone(&art),
        Arc::clone(&limits),
    ));
    let links = Arc::new(modulo_server::links::Links::with(None, None));
    let mut state = AppState {
        // Not started: a test has it work when it is to.
        imports: Arc::new(modulo_server::imports::Importer::new(
            db.clone(),
            Arc::clone(&musicbrainz),
            Arc::clone(&links),
        )),
        sources: Arc::new(SourceManager::new(db.clone(), Environment::default(), None)),
        metadata,
        streams: Arc::new(StreamResolver::new(None)),
        source_fetches: Arc::new(modulo_server::source_fetch::SourceFetches::new(
            std::env::temp_dir().join(format!("modulo-test-streams-{}", uuid::Uuid::now_v7())),
            "ffmpeg".into(),
        )),
        listening: Arc::new(ListenCache::new()),
        loudness: Arc::new(LoudnessWorker::new(
            db.clone(),
            None,
            Arc::clone(&audio),
            Analyzer::new("ffmpeg".into()),
        )),
        art,
        artists: Arc::new(ArtistPages::new()),
        radio,
        links,
        lyrics,
        db,
        musicbrainz,
        local: None,
        audio,
        fetcher: None,
        sign_in_limiter: Arc::new(SignInLimiter::new()),
        trusted_proxies: Arc::new(TrustedProxies::default()),
        devices: Arc::new(Devices::new(devices_db)),
        overview: Arc::new(Overview::new(Places::default(), None, "ffmpeg".into())),
        contact: Arc::new(Contact::load(contact_db, None).await.unwrap()),
        limits,
        housekeeping,
        shares,
        transcodes: Arc::new(modulo_server::transcode::Transcodes::new(
            std::env::temp_dir().join(format!("modulo-test-transcodes-{}", uuid::Uuid::now_v7())),
            "ffmpeg".into(),
        )),
    };
    remeasure_with(&mut state, "ffmpeg");
    state
}

/// Gives `state` fresh housekeeping over its current audio store, pictures
/// and limits. Call it after changing any of them.
pub fn rehouse(state: &mut AppState) {
    state.housekeeping = Arc::new(modulo_server::housekeeping::Housekeeping::new(
        state.db.clone(),
        Arc::clone(&state.audio),
        Arc::clone(&state.art),
        Arc::clone(&state.limits),
    ));
}

/// Gives `state` a fresh loudness worker that reads from its current music
/// and audio folders, decoding what the server cannot with `ffmpeg`. Call it
/// after changing either folder.
pub fn remeasure_with(state: &mut AppState, ffmpeg: &str) {
    state.loudness = Arc::new(LoudnessWorker::new(
        state.db.clone(),
        state.local.clone(),
        Arc::clone(&state.audio),
        Analyzer::new(ffmpeg.into()),
    ));
}

/// Serves the album's editions and the track list of [`ALBUM_EDITION`] only,
/// so an import that picks any other edition fails.
pub async fn mount_album(server: &MockServer) {
    Mock::given(method("GET"))
        .and(path("/ws/2/release"))
        .and(query_param("release-group", ALBUM))
        .and(query_param("inc", "media"))
        .respond_with(recorded("releases_of_release_group.json"))
        .mount(server)
        .await;
    Mock::given(method("GET"))
        .and(path(format!("/ws/2/release/{ALBUM_EDITION}")))
        .and(query_param(
            "inc",
            "recordings artist-credits release-groups",
        ))
        .respond_with(recorded("release.json"))
        .mount(server)
        .await;
}

pub async fn mount_recording(server: &MockServer) {
    Mock::given(method("GET"))
        .and(path(format!("/ws/2/recording/{RECORDING}")))
        .and(query_param("inc", "artist-credits releases release-groups"))
        .respond_with(recorded("recording.json"))
        .mount(server)
        .await;
}

// --- HTTP helpers -----------------------------------------------------------

use axum::Router;
use axum::body::{Body, Bytes};
use axum::http::{HeaderMap, Request, StatusCode, header};
use http_body_util::BodyExt;
use serde_json::Value;
use tower::ServiceExt;

/// Sends a request as the administrator from [`state`], unless the request
/// already says who it is from.
pub async fn send_raw(app: &Router, mut request: Request<Body>) -> (StatusCode, HeaderMap, Bytes) {
    if !request.headers().contains_key(header::AUTHORIZATION) {
        let value = format!("Bearer {ADMIN_TOKEN}").parse().unwrap();
        request.headers_mut().insert(header::AUTHORIZATION, value);
    }
    send_raw_as_is(app, request).await
}

/// Sends a request exactly as given, without signing it in as anyone.
pub async fn send_raw_as_is(
    app: &Router,
    request: Request<Body>,
) -> (StatusCode, HeaderMap, Bytes) {
    let response = app.clone().oneshot(request).await.unwrap();
    let status = response.status();
    let headers = response.headers().clone();
    let bytes = response.into_body().collect().await.unwrap().to_bytes();
    (status, headers, bytes)
}

pub async fn send(app: &Router, request: Request<Body>) -> (StatusCode, Value) {
    let (status, _, bytes) = send_raw(app, request).await;
    let body = serde_json::from_slice(&bytes)
        .unwrap_or_else(|_| Value::String(String::from_utf8_lossy(&bytes).into_owned()));
    (status, body)
}

pub async fn get(app: &Router, uri: &str) -> (StatusCode, Value) {
    send(app, Request::get(uri).body(Body::empty()).unwrap()).await
}

pub async fn post(app: &Router, uri: &str, body: Value) -> (StatusCode, Value) {
    let request = Request::post(uri)
        .header(header::CONTENT_TYPE, "application/json")
        .body(Body::from(body.to_string()))
        .unwrap();
    send(app, request).await
}

// --- Music folders ----------------------------------------------------------

use lofty::config::WriteOptions;
use lofty::tag::{Accessor, ItemKey, Tag, TagExt, TagType};
use modulo_server::local::LocalLibrary;

/// A real audio file from `fixtures/audio` at the workspace root.
pub fn audio_fixture(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/audio")
        .join(name)
}

/// The tags to write into a generated test file. Unset fields are left out.
#[derive(Debug, Clone, Copy, Default)]
pub struct Song<'a> {
    pub title: Option<&'a str>,
    pub artist: Option<&'a str>,
    pub album: Option<&'a str>,
    pub album_artist: Option<&'a str>,
    pub track: Option<u32>,
    pub disc: Option<u32>,
    pub recording_mbid: Option<&'a str>,
    pub release_group_mbid: Option<&'a str>,
    pub artist_mbid: Option<&'a str>,
}

/// A temporary music folder.
pub struct MusicFolder {
    dir: tempfile::TempDir,
}

impl MusicFolder {
    pub fn new() -> Self {
        Self {
            dir: tempfile::tempdir().unwrap(),
        }
    }

    pub fn root(&self) -> &Path {
        self.dir.path()
    }

    pub fn path(&self, relative: &str) -> PathBuf {
        self.dir.path().join(relative)
    }

    pub fn write(&self, relative: &str, bytes: &[u8]) {
        let path = self.path(relative);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, bytes).unwrap();
    }

    pub fn copy_fixture(&self, fixture: &str, relative: &str) {
        self.write(relative, &std::fs::read(audio_fixture(fixture)).unwrap());
    }

    /// Writes a tenth of a second of silence as a WAV file carrying `song`'s
    /// tags. With no tags set, the file is left untagged.
    pub fn write_song(&self, relative: &str, song: Song<'_>) {
        self.write(relative, &silent_wav());

        let mut tag = Tag::new(TagType::Id3v2);
        if let Some(title) = song.title {
            tag.set_title(title.to_owned());
        }
        if let Some(artist) = song.artist {
            tag.set_artist(artist.to_owned());
        }
        if let Some(album) = song.album {
            tag.set_album(album.to_owned());
        }
        if let Some(track) = song.track {
            tag.set_track(track);
        }
        if let Some(disc) = song.disc {
            tag.set_disk(disc);
        }
        let extra = [
            (ItemKey::AlbumArtist, song.album_artist),
            (ItemKey::MusicBrainzRecordingId, song.recording_mbid),
            (ItemKey::MusicBrainzReleaseGroupId, song.release_group_mbid),
            (ItemKey::MusicBrainzArtistId, song.artist_mbid),
        ];
        for (key, value) in extra {
            if let Some(value) = value {
                tag.insert_text(key, value.to_owned());
            }
        }
        if !tag.is_empty() {
            tag.save_to_path(self.path(relative), WriteOptions::default())
                .unwrap();
        }
    }

    /// Writes `seconds` of a 1 kHz stereo tone peaking at `amplitude` (1.0
    /// is full scale) as an untagged 48 kHz, 16-bit WAV file. A peak of
    /// [`REFERENCE_AMPLITUDE`] measures -23 LUFS.
    pub fn write_tone(&self, relative: &str, amplitude: f64, seconds: f64) {
        const RATE: u32 = 48_000;
        let frames = (f64::from(RATE) * seconds) as usize;
        let mut data = Vec::with_capacity(frames * 4);
        for frame in 0..frames {
            let value =
                amplitude * (std::f64::consts::TAU * 1000.0 * frame as f64 / f64::from(RATE)).sin();
            let sample = (value * f64::from(i16::MAX)) as i16;
            data.extend_from_slice(&sample.to_le_bytes());
            data.extend_from_slice(&sample.to_le_bytes());
        }
        let mut wav = Vec::with_capacity(44 + data.len());
        wav.extend_from_slice(b"RIFF");
        wav.extend_from_slice(&(36 + data.len() as u32).to_le_bytes());
        wav.extend_from_slice(b"WAVEfmt ");
        wav.extend_from_slice(&16u32.to_le_bytes());
        wav.extend_from_slice(&1u16.to_le_bytes()); // PCM
        wav.extend_from_slice(&2u16.to_le_bytes()); // channels
        wav.extend_from_slice(&RATE.to_le_bytes());
        wav.extend_from_slice(&(RATE * 4).to_le_bytes()); // byte rate
        wav.extend_from_slice(&4u16.to_le_bytes()); // block align
        wav.extend_from_slice(&16u16.to_le_bytes()); // bits per sample
        wav.extend_from_slice(b"data");
        wav.extend_from_slice(&(data.len() as u32).to_le_bytes());
        wav.extend_from_slice(&data);
        self.write(relative, &wav);
    }

    pub fn remove(&self, relative: &str) {
        std::fs::remove_file(self.path(relative)).unwrap();
    }
}

/// The peak level of a tone that measures -23 LUFS: -23 dBFS.
pub const REFERENCE_AMPLITUDE: f64 = 0.070_794_578;

/// A tenth of a second of 8 kHz, 8-bit, mono PCM silence in a WAV container.
fn silent_wav() -> Vec<u8> {
    const SAMPLE_RATE: u32 = 8_000;
    let data = vec![0x80u8; SAMPLE_RATE as usize / 10];

    let mut wav = Vec::new();
    wav.extend_from_slice(b"RIFF");
    wav.extend_from_slice(&(36 + data.len() as u32).to_le_bytes());
    wav.extend_from_slice(b"WAVE");
    wav.extend_from_slice(b"fmt ");
    wav.extend_from_slice(&16u32.to_le_bytes()); // fmt chunk size
    wav.extend_from_slice(&1u16.to_le_bytes()); // PCM
    wav.extend_from_slice(&1u16.to_le_bytes()); // channels
    wav.extend_from_slice(&SAMPLE_RATE.to_le_bytes());
    wav.extend_from_slice(&SAMPLE_RATE.to_le_bytes()); // byte rate
    wav.extend_from_slice(&1u16.to_le_bytes()); // block align
    wav.extend_from_slice(&8u16.to_le_bytes()); // bits per sample
    wav.extend_from_slice(b"data");
    wav.extend_from_slice(&(data.len() as u32).to_le_bytes());
    wav.extend_from_slice(&data);
    wav
}

/// An app whose local-files provider scans `folder`.
pub async fn state_with_music(server: &MockServer, folder: &MusicFolder) -> AppState {
    let mut state = state(server).await;
    let library = Arc::new(LocalLibrary::new(
        folder.root().to_owned(),
        state.db.clone(),
    ));
    state.local = Some(Arc::clone(&library));
    state.lyrics = Arc::new(Lyrics::new(
        state.db.clone(),
        Some(lrclib_url(server)),
        "modulo-server tests",
        Some(library),
    ));
    remeasure_with(&mut state, "ffmpeg");
    state
}
