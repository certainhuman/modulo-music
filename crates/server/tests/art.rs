//! Pictures of albums and artists: fetched once from stand-ins for the
//! Cover Art Archive, MusicBrainz, Wikidata and Wikimedia Commons, kept,
//! and served from then on.

mod common;

use std::sync::Arc;

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use common::{ALBUM, ALBUM_EDITION, MusicFolder, Song, art_services, fixture, mount_album, post};
use modulo_server::art::Art;
use modulo_server::{AppState, api};
use serde_json::json;
use wiremock::matchers::{method, path, query_param};
use wiremock::{Mock, MockServer, ResponseTemplate};

const RADIOHEAD: &str = "a74b1b7f-71a5-4011-9441-d0b5e4122711";
/// Bytes that read as a JPEG.
const COVER: &[u8] = b"\xFF\xD8\xFF\xE0 a cover";
const PHOTO: &[u8] = b"\xFF\xD8\xFF\xE0 a photo";

struct Setup {
    app: Router,
    server: MockServer,
    art: tempfile::TempDir,
}

/// A server whose pictures are kept in a folder of their own.
async fn setup() -> Setup {
    let server = MockServer::start().await;
    let state = common::state(&server).await;
    with_art(state, server, None).await
}

async fn with_art(
    mut state: AppState,
    server: MockServer,
    local: Option<Arc<modulo_server::local::LocalLibrary>>,
) -> Setup {
    let folder = tempfile::tempdir().unwrap();
    state.art = Arc::new(Art::new(
        state.db.clone(),
        folder.path().to_owned(),
        "modulo-server tests",
        Arc::clone(&state.musicbrainz),
        local,
        art_services(&server),
    ));
    Setup {
        app: api::router(state),
        server,
        art: folder,
    }
}

impl Setup {
    async fn get(&self, uri: &str) -> (StatusCode, axum::http::HeaderMap, Vec<u8>) {
        let request = Request::get(uri)
            .header(
                header::AUTHORIZATION,
                format!("Bearer {}", common::ADMIN_TOKEN),
            )
            .body(Body::empty())
            .unwrap();
        let (status, headers, body) = common::send_raw_as_is(&self.app, request).await;
        (status, headers, body.to_vec())
    }

    async fn asked(&self, at: &str) -> usize {
        self.server
            .received_requests()
            .await
            .unwrap()
            .iter()
            .filter(|request| request.url.path() == at)
            .count()
    }

    /// The names of the files kept of albums' own pictures.
    fn kept_own(&self) -> Vec<String> {
        let Ok(entries) = std::fs::read_dir(self.art.path().join("album")) else {
            return Vec::new();
        };
        entries
            .map(|entry| entry.unwrap().file_name().to_string_lossy().into_owned())
            .collect()
    }
}

fn picture(bytes: &[u8]) -> ResponseTemplate {
    ResponseTemplate::new(200)
        .insert_header("content-type", "image/jpeg")
        .set_body_bytes(bytes.to_vec())
}

#[tokio::test]
async fn a_cover_is_fetched_once_and_kept() {
    let setup = setup().await;
    let at = format!("/caa/release-group/{ALBUM}/front-500");
    Mock::given(method("GET"))
        .and(path(at.as_str()))
        .respond_with(picture(COVER))
        .mount(&setup.server)
        .await;

    let (status, headers, body) = setup
        .get(&format!("/api/v1/art/release-groups/{ALBUM}?size=400"))
        .await;
    let (again, _, body_again) = setup
        .get(&format!("/api/v1/art/release-groups/{ALBUM}?size=400"))
        .await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(body, COVER);
    assert_eq!(headers[header::CONTENT_TYPE], "image/jpeg");
    assert!(
        headers[header::CACHE_CONTROL]
            .to_str()
            .unwrap()
            .contains("max-age")
    );
    assert_eq!((again, body_again), (StatusCode::OK, COVER.to_vec()));
    assert_eq!(setup.asked(&at).await, 1);
}

#[tokio::test]
async fn sizes_are_the_smallest_big_enough() {
    let setup = setup().await;
    for size in [250, 1200] {
        Mock::given(method("GET"))
            .and(path(format!("/caa/release-group/{ALBUM}/front-{size}")))
            .respond_with(picture(COVER))
            .expect(1)
            .mount(&setup.server)
            .await;
    }

    let (small, _, _) = setup
        .get(&format!("/api/v1/art/release-groups/{ALBUM}?size=64"))
        .await;
    let (large, _, _) = setup
        .get(&format!("/api/v1/art/release-groups/{ALBUM}?size=900"))
        .await;

    assert_eq!((small, large), (StatusCode::OK, StatusCode::OK));
}

#[tokio::test]
async fn an_album_without_a_cover_is_remembered() {
    let setup = setup().await;
    let at = format!("/caa/release-group/{ALBUM}/front-500");

    let (status, _, body) = setup
        .get(&format!("/api/v1/art/release-groups/{ALBUM}"))
        .await;
    let (again, _, _) = setup
        .get(&format!("/api/v1/art/release-groups/{ALBUM}"))
        .await;

    assert_eq!(status, StatusCode::NOT_FOUND);
    let body: serde_json::Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(body["error"]["code"], "no_art");
    assert_eq!(again, StatusCode::NOT_FOUND);
    assert_eq!(setup.asked(&at).await, 1);
}

#[tokio::test]
async fn a_service_that_fails_is_not_asked_again_at_once() {
    let setup = setup().await;
    let at = format!("/caa/release-group/{ALBUM}/front-500");
    Mock::given(method("GET"))
        .and(path(at.as_str()))
        .respond_with(ResponseTemplate::new(500))
        .mount(&setup.server)
        .await;

    let (status, _, body) = setup
        .get(&format!("/api/v1/art/release-groups/{ALBUM}"))
        .await;
    let (again, _, _) = setup
        .get(&format!("/api/v1/art/release-groups/{ALBUM}"))
        .await;

    assert_eq!(status, StatusCode::SERVICE_UNAVAILABLE);
    let body: serde_json::Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(body["error"]["code"], "art_unavailable");
    assert_eq!(again, StatusCode::SERVICE_UNAVAILABLE);
    assert_eq!(setup.asked(&at).await, 1);
}

#[tokio::test]
async fn an_album_without_a_group_cover_has_its_editions() {
    let setup = setup().await;
    mount_album(&setup.server).await;
    Mock::given(method("GET"))
        .and(path(format!("/caa/release/{ALBUM_EDITION}/front-500")))
        .respond_with(picture(COVER))
        .mount(&setup.server)
        .await;
    let (_, album) = post(
        &setup.app,
        "/api/v1/catalog/albums",
        json!({ "musicbrainz_id": ALBUM }),
    )
    .await;
    let id = album["id"].as_str().unwrap();

    let (status, _, body) = setup.get(&format!("/api/v1/catalog/albums/{id}/art")).await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(body, COVER);
    assert_eq!(
        setup
            .asked(&format!("/caa/release-group/{ALBUM}/front-500"))
            .await,
        1
    );
}

/// A server with one album, from the music folder, whose folder has
/// `cover` in it as `name`; and the album's ID.
async fn album_with_folder_cover(name: &str, cover: &[u8]) -> (Setup, MusicFolder, String) {
    let server = MockServer::start().await;
    let folder = MusicFolder::new();
    folder.write_song(
        "Fixtures/01 Night Drive.wav",
        Song {
            title: Some("Night Drive"),
            artist: Some("The Placeholders"),
            album: Some("Fixtures"),
            track: Some(1),
            ..Song::default()
        },
    );
    folder.write(&format!("Fixtures/{name}"), cover);
    let state = common::state_with_music(&server, &folder).await;
    state.local.as_ref().unwrap().scan().await.unwrap();
    let local = state.local.clone();
    let setup = with_art(state, server, local).await;
    let (_, albums) = common::get(&setup.app, "/api/v1/catalog/albums").await;
    let id = albums["items"][0]["id"].as_str().unwrap().to_owned();
    (setup, folder, id)
}

/// A square picture of one colour, `side` pixels wide, as a PNG.
fn square_png(side: u32, colour: [u8; 3]) -> Vec<u8> {
    let mut data = std::io::Cursor::new(Vec::new());
    image::RgbImage::from_pixel(side, side, image::Rgb(colour))
        .write_to(&mut data, image::ImageFormat::Png)
        .unwrap();
    data.into_inner()
}

#[tokio::test]
async fn an_album_from_the_music_folder_has_its_folders_cover() {
    let (setup, _folder, id) = album_with_folder_cover("Cover.JPG", COVER).await;

    let (status, headers, body) = setup.get(&format!("/api/v1/catalog/albums/{id}/art")).await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(body, COVER);
    assert_eq!(headers[header::CONTENT_TYPE], "image/jpeg");
}

#[tokio::test]
async fn a_large_own_cover_comes_in_the_size_asked_for_and_is_kept() {
    let cover = square_png(1000, [200, 30, 40]);
    let (setup, folder, id) = album_with_folder_cover("cover.png", &cover).await;
    let small = format!("/api/v1/catalog/albums/{id}/art?size=250");

    let (status, headers, body) = setup.get(&small).await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(headers[header::CONTENT_TYPE], "image/jpeg");
    let picture = image::load_from_memory(&body).unwrap();
    assert_eq!((picture.width(), picture.height()), (250, 250));

    // Asked for again, it is what was kept at that size: neither the
    // folder's cover nor the copy of it kept as found is needed.
    folder.remove("Fixtures/cover.png");
    std::fs::remove_file(setup.art.path().join(format!("album/{id}-0.png"))).unwrap();
    let (again, _, body_again) = setup.get(&small).await;

    assert_eq!(again, StatusCode::OK);
    assert!(body_again == body, "made again");
}

#[tokio::test]
async fn an_own_cover_that_fits_the_size_asked_for_is_sent_as_it_is() {
    let cover = square_png(1000, [200, 30, 40]);
    let (setup, _folder, id) = album_with_folder_cover("cover.png", &cover).await;
    let large = format!("/api/v1/catalog/albums/{id}/art?size=1200");

    let (status, headers, body) = setup.get(&large).await;
    let (again, _, body_again) = setup.get(&large).await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(headers[header::CONTENT_TYPE], "image/png");
    assert!(body == cover && body_again == cover, "not the cover itself");
    assert_eq!(again, StatusCode::OK);
    // Kept once, not copied for the size.
    assert_eq!(setup.kept_own(), [format!("{id}-0.png")]);
}

#[tokio::test]
async fn refreshing_an_album_drops_its_own_cover_in_every_size() {
    let (setup, folder, id) =
        album_with_folder_cover("cover.png", &square_png(1000, [200, 30, 40])).await;
    let small = format!("/api/v1/catalog/albums/{id}/art?size=250");
    let (status, _, _) = setup.get(&small).await;
    assert_eq!(status, StatusCode::OK);
    assert!(setup.kept_own().contains(&format!("{id}-250.jpg")));

    // Its cover changed since for one that needs no making smaller.
    let changed = square_png(200, [20, 40, 220]);
    folder.write("Fixtures/cover.png", &changed);
    let (status, refreshed) = post(
        &setup.app,
        &format!("/api/v1/catalog/albums/{id}/refresh"),
        json!({}),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{refreshed}");
    let (status, _, body) = setup.get(&small).await;

    assert_eq!(status, StatusCode::OK);
    assert!(body == changed, "not the changed cover");
    assert!(
        !setup.kept_own().contains(&format!("{id}-250.jpg")),
        "the smaller copy of the old cover is left: {:?}",
        setup.kept_own()
    );
}

/// MusicBrainz, Wikidata and Commons as they answered about Radiohead,
/// with the photo's address moved to the stand-in.
async fn mount_radiohead(server: &MockServer) {
    Mock::given(method("GET"))
        .and(path(format!("/ws/2/artist/{RADIOHEAD}")))
        .and(query_param("inc", "url-rels"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_raw(fixture_art("artist_radiohead.json"), "application/json"),
        )
        .mount(server)
        .await;
    Mock::given(method("GET"))
        .and(path("/wikidata/w/api.php"))
        .and(query_param("action", "wbgetclaims"))
        .and(query_param("entity", "Q44190"))
        .respond_with(ResponseTemplate::new(200).set_body_raw(
            fixture_art("wikidata_claims_radiohead.json"),
            "application/json",
        ))
        .mount(server)
        .await;
    mount_commons_photo(server).await;
}

/// Commons as it answered about Radiohead's photo, and the photo itself,
/// at the stand-in's address.
async fn mount_commons_photo(server: &MockServer) {
    let info = fixture_art("commons_imageinfo_radiohead.json").replace(
        "https://thumb.wikimedia.org/",
        &format!("{}/", server.uri()),
    );
    Mock::given(method("GET"))
        .and(path("/commons/w/api.php"))
        .and(query_param(
            "titles",
            "File:RadioheadO2211125 composite.jpg",
        ))
        .and(query_param("iiurlwidth", "500"))
        .respond_with(ResponseTemplate::new(200).set_body_raw(info, "application/json"))
        .mount(server)
        .await;
    Mock::given(method("GET"))
        .and(path(
            "/wikipedia/commons/thumb/a/a1/RadioheadO2211125_composite.jpg/500px-RadioheadO2211125_composite.jpg",
        ))
        .respond_with(picture(PHOTO))
        .mount(server)
        .await;
}

fn fixture_art(name: &str) -> String {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/art")
        .join(name);
    std::fs::read_to_string(path).unwrap()
}

#[tokio::test]
async fn an_artists_photo_comes_with_its_credit() {
    let setup = setup().await;
    mount_radiohead(&setup.server).await;

    let (status, headers, body) = setup
        .get(&format!("/api/v1/art/artists/{RADIOHEAD}?size=500"))
        .await;
    let (again, headers_again, _) = setup
        .get(&format!("/api/v1/art/artists/{RADIOHEAD}?size=500"))
        .await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(body, PHOTO);
    assert_eq!(
        headers["x-modulo-credit"],
        "Photo: Raph_PH, CC BY 4.0, via Wikimedia Commons"
    );
    assert_eq!(again, StatusCode::OK);
    assert_eq!(headers_again["x-modulo-credit"], headers["x-modulo-credit"]);
    assert_eq!(setup.asked(&format!("/ws/2/artist/{RADIOHEAD}")).await, 1);
}

#[tokio::test]
async fn an_artist_without_a_wikidata_entry_has_no_photo() {
    let setup = setup().await;
    let mut artist: serde_json::Value =
        serde_json::from_str(&fixture_art("artist_radiohead.json")).unwrap();
    artist["relations"] = json!([]);
    Mock::given(method("GET"))
        .and(path(format!("/ws/2/artist/{RADIOHEAD}")))
        .respond_with(ResponseTemplate::new(200).set_body_json(artist))
        .mount(&setup.server)
        .await;

    let (status, _, _) = setup.get(&format!("/api/v1/art/artists/{RADIOHEAD}")).await;

    assert_eq!(status, StatusCode::NOT_FOUND);
    assert_eq!(setup.asked("/wikidata/w/api.php").await, 0);
}

#[tokio::test]
async fn an_artist_musicbrainz_does_not_know_has_no_photo() {
    let setup = setup().await;
    Mock::given(method("GET"))
        .and(path(format!("/ws/2/artist/{RADIOHEAD}")))
        .respond_with(
            ResponseTemplate::new(404).set_body_raw(fixture("not_found.json"), "application/json"),
        )
        .mount(&setup.server)
        .await;

    let (status, _, _) = setup.get(&format!("/api/v1/art/artists/{RADIOHEAD}")).await;

    assert_eq!(status, StatusCode::NOT_FOUND);
}

/// Radiohead as MusicBrainz knows them, with only the links given.
async fn mount_artist_linking(server: &MockServer, relations: serde_json::Value) {
    let mut artist: serde_json::Value =
        serde_json::from_str(&fixture_art("artist_radiohead.json")).unwrap();
    artist["relations"] = relations;
    Mock::given(method("GET"))
        .and(path(format!("/ws/2/artist/{RADIOHEAD}")))
        .respond_with(ResponseTemplate::new(200).set_body_json(artist))
        .mount(server)
        .await;
}

/// Wikipedia's article on Radiohead, led by their photo on Commons, named
/// as Wikipedia names files, with underscores.
async fn mount_wikipedia_article(server: &MockServer) {
    Mock::given(method("GET"))
        .and(path("/wikipedia/w/api.php"))
        .and(query_param("prop", "pageimages"))
        .and(query_param("pilicense", "free"))
        .and(query_param("titles", "Radiohead"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "query": { "pages": [
                { "title": "Radiohead", "pageimage": "RadioheadO2211125_composite.jpg" }
            ] }
        })))
        .mount(server)
        .await;
}

#[tokio::test]
async fn without_wikidata_the_free_picture_leading_the_wikipedia_article_is_used() {
    let setup = setup().await;
    mount_artist_linking(
        &setup.server,
        json!([{
            "type": "wikipedia",
            "url": { "resource": "https://en.wikipedia.org/wiki/Radiohead" }
        }]),
    )
    .await;
    mount_wikipedia_article(&setup.server).await;
    mount_commons_photo(&setup.server).await;

    let (status, headers, body) = setup
        .get(&format!("/api/v1/art/artists/{RADIOHEAD}?size=500"))
        .await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(body, PHOTO);
    assert_eq!(
        headers["x-modulo-credit"],
        "Photo: Raph_PH, CC BY 4.0, via Wikimedia Commons"
    );
    assert_eq!(setup.asked("/wikidata/w/api.php").await, 0);
}

#[tokio::test]
async fn a_wikidata_entry_without_an_image_leads_to_its_wikipedia_article() {
    let setup = setup().await;
    mount_artist_linking(
        &setup.server,
        json!([{
            "type": "wikidata",
            "url": { "resource": "https://www.wikidata.org/wiki/Q44190" }
        }]),
    )
    .await;
    Mock::given(method("GET"))
        .and(path("/wikidata/w/api.php"))
        .and(query_param("action", "wbgetclaims"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({ "claims": {} })))
        .mount(&setup.server)
        .await;
    Mock::given(method("GET"))
        .and(path("/wikidata/w/api.php"))
        .and(query_param("action", "wbgetentities"))
        .and(query_param("ids", "Q44190"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "entities": { "Q44190": { "sitelinks": { "enwiki": {
                "site": "enwiki",
                "title": "Radiohead",
                "url": "https://en.wikipedia.org/wiki/Radiohead"
            } } } }
        })))
        .mount(&setup.server)
        .await;
    mount_wikipedia_article(&setup.server).await;
    mount_commons_photo(&setup.server).await;

    let (status, _, body) = setup
        .get(&format!("/api/v1/art/artists/{RADIOHEAD}?size=500"))
        .await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(body, PHOTO);
}

#[tokio::test]
async fn an_article_led_by_no_free_picture_gives_no_photo() {
    let setup = setup().await;
    mount_artist_linking(
        &setup.server,
        json!([{
            "type": "wikipedia",
            "url": { "resource": "https://en.wikipedia.org/wiki/Radiohead" }
        }]),
    )
    .await;
    Mock::given(method("GET"))
        .and(path("/wikipedia/w/api.php"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "query": { "pages": [ { "title": "Radiohead" } ] }
        })))
        .mount(&setup.server)
        .await;

    let (status, _, _) = setup.get(&format!("/api/v1/art/artists/{RADIOHEAD}")).await;

    assert_eq!(status, StatusCode::NOT_FOUND);
    assert_eq!(setup.asked("/commons/w/api.php").await, 0);
}
