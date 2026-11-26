//! Setting up where metadata, pictures and lyrics come from.

mod common;

use std::sync::Arc;
use std::time::Duration;

use axum::Router;
use axum::body::Body;
use axum::http::{Method, Request, StatusCode, header};
use common::{ALBUM, art_services, metadata_defaults, send, send_raw};
use modulo_server::art::Art;
use modulo_server::metadata_sources::{Clients, Defaults, Fallback, MetadataSources};
use modulo_server::{AppState, api, auth};
use serde_json::{Value, json};
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

const COVER: &[u8] = b"\xFF\xD8\xFF\xE0 a cover";

struct Server {
    app: Router,
    state: AppState,
    mock: MockServer,
    _art: tempfile::TempDir,
}

fn clients(state: &AppState) -> Clients {
    Clients {
        musicbrainz: Arc::clone(&state.musicbrainz),
        art: Arc::clone(&state.art),
        discovery: None,
        radio: Arc::clone(&state.radio),
        lyrics: Arc::clone(&state.lyrics),
        user_agent: "modulo-server tests".into(),
    }
}

/// A server whose pictures are kept in a folder of their own, with an
/// administrator and an ordinary account, "sam".
async fn server() -> Server {
    let mock = MockServer::start().await;
    server_with(metadata_defaults(&mock), mock).await
}

async fn server_with(defaults: Defaults, mock: MockServer) -> Server {
    let mut state = common::state(&mock).await;
    let folder = tempfile::tempdir().unwrap();
    state.art = Arc::new(Art::new(
        state.db.clone(),
        folder.path().to_owned(),
        "modulo-server tests",
        Arc::clone(&state.musicbrainz),
        None,
        art_services(&mock),
    ));
    state.metadata = Arc::new(MetadataSources::new(
        state.db.clone(),
        defaults,
        clients(&state),
    ));
    state.metadata.apply().await.unwrap();
    let sam = auth::store::create_user(&state.db, "sam", "!", false)
        .await
        .unwrap();
    auth::store::create_session(&state.db, sam.id, &auth::hash_token("sam"), "x")
        .await
        .unwrap();
    Server {
        app: api::router(state.clone()),
        state,
        mock,
        _art: folder,
    }
}

impl Server {
    async fn call(&self, method: Method, uri: &str, body: Option<Value>) -> (StatusCode, Value) {
        self.call_as(None, method, uri, body).await
    }

    async fn call_as(
        &self,
        token: Option<&str>,
        method: Method,
        uri: &str,
        body: Option<Value>,
    ) -> (StatusCode, Value) {
        let mut request = Request::builder().method(method).uri(uri);
        if let Some(token) = token {
            request = request.header(header::AUTHORIZATION, format!("Bearer {token}"));
        }
        let request = match body {
            Some(body) => request
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(body.to_string())),
            None => request.body(Body::empty()),
        }
        .unwrap();
        send(&self.app, request).await
    }

    async fn change(&self, key: &str, change: Value) -> (StatusCode, Value) {
        self.call(
            Method::PUT,
            &format!("/api/v1/admin/metadata/{key}"),
            Some(change),
        )
        .await
    }

    async fn check(&self, key: &str) -> Value {
        let (status, body) = self
            .call(
                Method::POST,
                &format!("/api/v1/admin/metadata/{key}/check"),
                None,
            )
            .await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body
    }

    async fn service(&self, key: &str) -> Value {
        let (status, body) = self.call(Method::GET, "/api/v1/admin/metadata", None).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["items"]
            .as_array()
            .unwrap()
            .iter()
            .find(|service| service["key"] == key)
            .cloned()
            .unwrap()
    }

    async fn cover(&self, size: u32) -> StatusCode {
        let request = Request::get(format!("/api/v1/art/release-groups/{ALBUM}?size={size}"))
            .body(Body::empty())
            .unwrap();
        send_raw(&self.app, request).await.0
    }
}

async fn asked(server: &MockServer, at: &str) -> usize {
    server
        .received_requests()
        .await
        .unwrap()
        .iter()
        .filter(|request| request.url.path() == at)
        .count()
}

#[tokio::test]
async fn every_service_is_listed_as_the_server_was_started() {
    let s = server().await;
    let (status, body) = s.call(Method::GET, "/api/v1/admin/metadata", None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let keys: Vec<&str> = body["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|service| service["key"].as_str().unwrap())
        .collect();
    assert_eq!(
        keys,
        [
            "musicbrainz",
            "cover_art_archive",
            "wikimedia",
            "listenbrainz_labs",
            "listenbrainz",
            "lrclib"
        ]
    );

    let musicbrainz = &body["items"][0];
    assert_eq!(musicbrainz["optional"], false);
    assert_eq!(musicbrainz["enabled"], true);
    assert_eq!(musicbrainz["address"], s.mock.uri());
    assert_eq!(musicbrainz["fields"][0]["key"], "url");
    assert_eq!(musicbrainz["fields"][0]["value"], Value::Null);
    assert_eq!(musicbrainz["fields"][0]["fallback"], s.mock.uri());
    assert_eq!(musicbrainz["fields"][1]["key"], "per_second");
    assert_eq!(musicbrainz["fields"][1]["kind"], "count");

    let wikimedia = &body["items"][2];
    assert_eq!(wikimedia["optional"], true);
    assert_eq!(wikimedia["enabled"], true);
    assert_eq!(wikimedia["address"], Value::Null);
    assert_eq!(wikimedia["fields"], json!([]));

    assert_eq!(
        body["items"][5]["address"],
        format!("{}/lrclib/", s.mock.uri())
    );
}

#[tokio::test]
async fn musicbrainz_can_be_pointed_at_a_mirror_at_once() {
    let s = server().await;
    let mirror = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/ws/2/artist"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"artists": []})))
        .mount(&mirror)
        .await;

    let (status, body) = s
        .change(
            "musicbrainz",
            json!({"settings": {"url": format!("{}/", mirror.uri()), "per_second": "50"}}),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["address"], mirror.uri());
    assert_eq!(body["fields"][1]["value"], "50");
    assert_eq!(
        s.state.musicbrainz.min_interval(),
        Duration::from_millis(20)
    );

    let checked = s.check("musicbrainz").await;
    assert_eq!(checked["ok"], true, "{checked}");
    assert!(
        checked["message"]
            .as_str()
            .unwrap()
            .starts_with("MusicBrainz answered in")
    );
    assert_eq!(asked(&mirror, "/ws/2/artist").await, 1);
    assert_eq!(asked(&s.mock, "/ws/2/artist").await, 0);

    // Cleared, it is as the server was started.
    let (status, body) = s
        .change(
            "musicbrainz",
            json!({"settings": {"url": null, "per_second": ""}}),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["address"], s.mock.uri());
    assert_eq!(body["fields"][1]["value"], Value::Null);
    assert_eq!(s.state.musicbrainz.min_interval(), Duration::ZERO);
}

#[tokio::test]
async fn musicbrainz_cannot_be_turned_off_nor_set_up_wrongly() {
    let s = server().await;
    for change in [
        json!({"enabled": false}),
        json!({"settings": {"per_second": "0"}}),
        json!({"settings": {"per_second": "fast"}}),
        json!({"settings": {"url": "ftp://mb.lan"}}),
        json!({"settings": {"url": 5}}),
        json!({"settings": {"api_key": "x"}}),
    ] {
        let (status, body) = s.change("musicbrainz", change.clone()).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{change}: {body}");
    }
    assert_eq!(s.service("musicbrainz").await["address"], s.mock.uri());

    let (status, _) = s.change("spotify", json!({"enabled": true})).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn with_the_cover_art_archive_off_only_covers_kept_are_shown() {
    let s = server().await;
    for px in [500, 1200] {
        Mock::given(method("GET"))
            .and(path(format!("/caa/release-group/{ALBUM}/front-{px}")))
            .respond_with(
                ResponseTemplate::new(200)
                    .insert_header("content-type", "image/jpeg")
                    .set_body_bytes(COVER.to_vec()),
            )
            .mount(&s.mock)
            .await;
    }
    assert_eq!(s.cover(400).await, StatusCode::OK);

    let (status, body) = s
        .change("cover_art_archive", json!({"enabled": false}))
        .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["enabled"], false);
    assert_eq!(s.cover(400).await, StatusCode::OK);
    assert_eq!(s.cover(900).await, StatusCode::NOT_FOUND);
    let large = format!("/caa/release-group/{ALBUM}/front-1200");
    assert_eq!(asked(&s.mock, &large).await, 0);

    // On again, what was not looked for while it was off is.
    s.change("cover_art_archive", json!({"enabled": true}))
        .await;
    assert_eq!(s.cover(900).await, StatusCode::OK);
    assert_eq!(asked(&s.mock, &large).await, 1);
}

#[tokio::test]
async fn a_service_is_checked_where_it_is_set_to_answer() {
    let s = server().await;
    Mock::given(method("GET"))
        .and(path("/lrclib/api/search"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!([])))
        .mount(&s.mock)
        .await;
    let checked = s.check("lrclib").await;
    assert_eq!(checked["ok"], true, "{checked}");

    s.change(
        "lrclib",
        json!({"settings": {"url": format!("{}/elsewhere", s.mock.uri())}}),
    )
    .await;
    let checked = s.check("lrclib").await;
    assert_eq!(
        checked,
        json!({"ok": false, "message": "It answered with HTTP 404."})
    );
}

#[tokio::test]
async fn only_administrators_see_or_change_where_metadata_comes_from() {
    let s = server().await;
    let (status, _) = s
        .call_as(Some("sam"), Method::GET, "/api/v1/admin/metadata", None)
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let (status, _) = s
        .call_as(
            Some("sam"),
            Method::PUT,
            "/api/v1/admin/metadata/lrclib",
            Some(json!({"enabled": false})),
        )
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let (status, _) = s
        .call_as(
            Some("sam"),
            Method::POST,
            "/api/v1/admin/metadata/lrclib/check",
            None,
        )
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(s.service("lrclib").await["enabled"], true);
}

#[tokio::test]
async fn what_is_set_here_outlasts_a_restart() {
    let s = server().await;
    let elsewhere = format!("{}/lyrics", s.mock.uri());
    let (status, body) = s
        .change(
            "lrclib",
            json!({"enabled": false, "settings": {"url": elsewhere}}),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{body}");

    let restarted = MetadataSources::new(
        s.state.db.clone(),
        metadata_defaults(&s.mock),
        clients(&s.state),
    );
    restarted.apply().await.unwrap();
    let lrclib = restarted
        .list()
        .await
        .unwrap()
        .into_iter()
        .find(|service| service.key == "lrclib")
        .unwrap();
    assert!(!lrclib.enabled);
    assert_eq!(lrclib.address.as_deref(), Some(elsewhere.as_str()));
}

#[tokio::test]
async fn a_service_the_environment_turned_off_can_be_turned_on_here() {
    let mock = MockServer::start().await;
    let defaults = Defaults {
        lrclib: Fallback {
            address: format!("{}/lrclib/", mock.uri()),
            on: false,
        },
        ..metadata_defaults(&mock)
    };
    let s = server_with(defaults, mock).await;
    let lrclib = s.service("lrclib").await;
    assert_eq!(lrclib["enabled"], false);
    assert_eq!(lrclib["address"], format!("{}/lrclib/", s.mock.uri()));

    let (status, body) = s.change("lrclib", json!({"enabled": true})).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["enabled"], true);
}
