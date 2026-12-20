//! Stand-ins for the services the server asks: MusicBrainz answering with
//! responses recorded from the real one, and the picture, lyrics and
//! ListenBrainz services under paths of their own on the same server.

use std::path::Path;
use std::time::Duration;

use modulo_server::art::Services;
use modulo_server::metadata_sources::{Defaults, Fallback};
use modulo_server::musicbrainz::{MusicBrainz, Pacing};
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

/// MusicBrainz's pace, in tests: no waiting between requests, and next to
/// none after a busy answer.
pub fn quick() -> Pacing {
    Pacing {
        min_interval: Duration::ZERO,
        busy_backoff: Duration::from_millis(1),
    }
}

/// A client for the fake server that does not slow tests down.
pub fn client(server: &MockServer) -> MusicBrainz {
    MusicBrainz::new(&server.uri(), "modulo-tests", quick()).unwrap()
}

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

/// Serves the album's editions and the track list of [`ALBUM_EDITION`] only,
/// so an import that picks any other edition fails.
pub async fn mount_album(server: &MockServer) {
    Mock::given(method("GET"))
        .and(path("/ws/2/release"))
        .and(query_param("release-group", ALBUM))
        .and(query_param("inc", "media artist-credits release-groups"))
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
