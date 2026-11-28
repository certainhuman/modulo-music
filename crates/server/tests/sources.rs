//! Setting up where audio comes from.

mod common;

use std::convert::Infallible;
use std::path::PathBuf;
use std::sync::Arc;

use axum::Router;
use axum::body::Body;
use axum::http::{Method, Request, StatusCode, header};
use common::send;
use modulo_server::fetch::Fetcher;
use modulo_server::sources::{Environment, SourceManager};
use modulo_server::{AppState, api, auth};
use serde_json::{Value, json};
use sqlx::SqlitePool;
use tokio::sync::oneshot;
use tokio::task::JoinHandle;
use uuid::Uuid;
use wiremock::MockServer;

struct Server {
    app: Router,
    db: SqlitePool,
    fetcher: Arc<Fetcher>,
    _musicbrainz: MockServer,
}

/// A server whose yt-dlp, if any, is `ytdlp`, with an administrator and an
/// ordinary account, "sam".
async fn server(ytdlp: Option<&str>) -> Server {
    let musicbrainz = MockServer::start().await;
    let mut state: AppState = common::state(&musicbrainz).await;
    let fetcher = Arc::new(Fetcher::new(
        state.db.clone(),
        Arc::clone(&state.audio),
        Vec::new(),
    ));
    state.sources = Arc::new(SourceManager::new(
        state.db.clone(),
        Environment {
            ytdlp: ytdlp.map(PathBuf::from),
            // Nothing here may reach YouTube.
            youtube_direct: false,
        },
        Some(Arc::clone(&fetcher)),
    ));
    state.sources.apply().await.unwrap();
    state.fetcher = Some(Arc::clone(&fetcher));
    let sam = auth::store::create_user(&state.db, "sam", "!", false)
        .await
        .unwrap();
    auth::store::create_session(&state.db, sam.id, &auth::hash_token("sam"), "x")
        .await
        .unwrap();
    Server {
        db: state.db.clone(),
        app: api::router(state),
        fetcher,
        _musicbrainz: musicbrainz,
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

    /// Another administrator, signed in: their ID and their token.
    async fn administrator(&self, name: &str) -> (Uuid, String) {
        let user = auth::store::create_user(&self.db, name, "!", true)
            .await
            .unwrap();
        let token = format!("token-of-{name}");
        auth::store::create_session(&self.db, user.id, &auth::hash_token(&token), "x")
            .await
            .unwrap();
        (user.id, token)
    }

    /// Sends a change as `token`, holding its body back until told. Returns
    /// once the server waits for the body, having let them in.
    async fn held_back(
        &self,
        token: &str,
        uri: &str,
        change: &Value,
    ) -> (oneshot::Sender<()>, JoinHandle<(StatusCode, Value)>) {
        let (waiting, waited_for) = oneshot::channel();
        let (release, released) = oneshot::channel();
        let change = change.to_string();
        let body = Body::from_stream(futures_util::stream::once(async move {
            waiting.send(()).unwrap();
            released.await.unwrap();
            Ok::<_, Infallible>(change)
        }));
        let request = Request::put(uri)
            .header(header::AUTHORIZATION, format!("Bearer {token}"))
            .header(header::CONTENT_TYPE, "application/json")
            .body(body)
            .unwrap();
        let app = self.app.clone();
        let answer = tokio::spawn(async move { send(&app, request).await });
        waited_for.await.unwrap();
        (release, answer)
    }

    async fn youtube(&self) -> Value {
        let (status, body) = self.call(Method::GET, "/api/v1/admin/sources", None).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["items"]
            .as_array()
            .unwrap()
            .iter()
            .find(|source| source["key"] == "youtube")
            .unwrap()
            .clone()
    }
}

#[tokio::test]
async fn only_administrators_see_or_change_sources() {
    let server = server(Some("yt-dlp")).await;
    for (method, uri) in [
        (Method::GET, "/api/v1/admin/sources"),
        (Method::PUT, "/api/v1/admin/sources/youtube"),
        (Method::POST, "/api/v1/admin/sources/youtube/check"),
        (Method::PUT, "/api/v1/admin/sources/order"),
    ] {
        let (status, _) = server
            .call_as(Some("sam"), method, uri, Some(json!({ "keys": [] })))
            .await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{uri}");
    }
}

#[tokio::test]
async fn youtube_is_on_by_default_when_yt_dlp_is_configured() {
    let server = server(Some("yt-dlp")).await;

    let youtube = server.youtube().await;
    assert_eq!(youtube["enabled"], true);
    assert_eq!(youtube["available"], true);
    assert_eq!(youtube["lane"], "fill");
    assert!(server.fetcher.can_fill());
}

#[tokio::test]
async fn without_yt_dlp_youtube_says_why_it_cannot_be_used() {
    let server = server(None).await;

    let youtube = server.youtube().await;
    assert_eq!(youtube["available"], false);
    assert_eq!(
        youtube["unavailable_reason"],
        "MODULO_YTDLP is not set on the server."
    );
    assert!(!server.fetcher.can_fill());
}

#[tokio::test]
async fn turning_a_source_off_stops_fetching_from_it_at_once() {
    let server = server(Some("yt-dlp")).await;

    let (status, body) = server
        .call(
            Method::PUT,
            "/api/v1/admin/sources/youtube",
            Some(json!({ "enabled": false })),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["enabled"], false);
    assert!(!server.fetcher.can_fill());
    assert_eq!(server.youtube().await["enabled"], false);

    server
        .call(
            Method::PUT,
            "/api/v1/admin/sources/youtube",
            Some(json!({ "enabled": true })),
        )
        .await;
    assert!(server.fetcher.can_fill());
}

#[tokio::test]
async fn nonsense_is_refused() {
    let server = server(Some("yt-dlp")).await;

    let (status, _) = server
        .call(
            Method::PUT,
            "/api/v1/admin/sources/napster",
            Some(json!({})),
        )
        .await;
    assert_eq!(status, StatusCode::NOT_FOUND);

    let (status, body) = server
        .call(
            Method::PUT,
            "/api/v1/admin/sources/youtube",
            Some(json!({ "settings": { "program": "/bin/sh" } })),
        )
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");

    let (status, body) = server
        .call(
            Method::PUT,
            "/api/v1/admin/sources/order",
            Some(json!({ "keys": ["youtube", "youtube"] })),
        )
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
}

#[tokio::test]
async fn checking_a_source_tries_it() {
    let server = server(Some("no-such-yt-dlp-program")).await;

    let (status, body) = server
        .call(Method::POST, "/api/v1/admin/sources/youtube/check", None)
        .await;

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["ok"], false);
    assert_eq!(
        body["message"],
        "yt-dlp is not installed where the server looks for it."
    );
}

#[tokio::test]
async fn soulseek_needs_setting_up_and_keeps_its_key_secret() {
    let server = server(Some("yt-dlp")).await;
    let soulseek = |items: &Value| {
        items["items"]
            .as_array()
            .unwrap()
            .iter()
            .find(|source| source["key"] == "soulseek")
            .unwrap()
            .clone()
    };
    let (_, listed) = server
        .call(Method::GET, "/api/v1/admin/sources", None)
        .await;
    let before = soulseek(&listed);
    assert_eq!(before["enabled"], false);
    assert_eq!(before["available"], false);
    assert_eq!(before["lane"], "upgrade");
    assert_eq!(before["unavailable_reason"], "slskd address is not set.");

    let downloads = tempfile::tempdir().unwrap();
    let (status, body) = server
        .call(
            Method::PUT,
            "/api/v1/admin/sources/soulseek",
            Some(json!({
                "enabled": true,
                "settings": {
                    "url": "http://localhost:5030/",
                    "api_key": "a secret key",
                    "downloads_folder": downloads.path().to_str().unwrap(),
                }
            })),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["available"], true);
    let field = |name: &str| {
        body["fields"]
            .as_array()
            .unwrap()
            .iter()
            .find(|field| field["key"] == name)
            .unwrap()
            .clone()
    };
    assert_eq!(field("url")["value"], "http://localhost:5030");
    assert_eq!(field("api_key")["is_set"], true);
    assert_eq!(field("api_key")["value"], Value::Null);
    let (_, listed) = server
        .call(Method::GET, "/api/v1/admin/sources", None)
        .await;
    assert!(!listed.to_string().contains("a secret key"));
    // It works in the other queue, so missing audio is still YouTube's.
    assert_eq!(
        server
            .fetcher
            .sources_in(modulo_server::fetch::Lane::Upgrade)
            .len(),
        1
    );

    let (status, body) = server
        .call(
            Method::PUT,
            "/api/v1/admin/sources/soulseek",
            Some(json!({ "settings": { "url": "ftp://somewhere" } })),
        )
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(
        body["error"]["message"],
        "slskd address must be an http:// or https:// address"
    );

    // How many downloads are queued at once is one of a few values.
    assert_eq!(field("queue_at_once")["kind"], "choice");
    assert_eq!(field("queue_at_once")["choices"], json!(["1", "2"]));
    assert_eq!(field("queue_at_once")["required"], false);
    assert_eq!(field("url")["choices"], json!([]));
    let (status, body) = server
        .call(
            Method::PUT,
            "/api/v1/admin/sources/soulseek",
            Some(json!({ "settings": { "queue_at_once": "3" } })),
        )
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(
        body["error"]["message"],
        "Files asked for at once must be one of 1, 2"
    );
    let (status, body) = server
        .call(
            Method::PUT,
            "/api/v1/admin/sources/soulseek",
            Some(json!({ "settings": { "queue_at_once": " 2 " } })),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let queue_at_once = body["fields"]
        .as_array()
        .unwrap()
        .iter()
        .find(|field| field["key"] == "queue_at_once")
        .unwrap();
    assert_eq!(queue_at_once["value"], "2");
    assert_eq!(body["available"], true);

    // How many people are downloaded from at once is a whole number.
    assert_eq!(field("downloads_at_once")["kind"], "count");
    assert_eq!(field("downloads_at_once")["required"], false);
    let (status, body) = server
        .call(
            Method::PUT,
            "/api/v1/admin/sources/soulseek",
            Some(json!({ "settings": { "downloads_at_once": "0" } })),
        )
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(
        body["error"]["message"],
        "People downloaded from at once must be a whole number, at least 1"
    );
    let (status, body) = server
        .call(
            Method::PUT,
            "/api/v1/admin/sources/soulseek",
            Some(json!({ "settings": { "downloads_at_once": "6" } })),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let upgrades = server
        .fetcher
        .sources_in(modulo_server::fetch::Lane::Upgrade);
    assert_eq!(upgrades[0].downloads_at_once(), 6);

    let (_, body) = server
        .call(
            Method::PUT,
            "/api/v1/admin/sources/soulseek",
            Some(json!({ "settings": { "api_key": null } })),
        )
        .await;
    assert_eq!(body["available"], false);
    assert!(
        server
            .fetcher
            .sources_in(modulo_server::fetch::Lane::Upgrade)
            .is_empty()
    );
}

/// Both ways of changing the sources, with a change each would make.
fn changes() -> [(&'static str, Value); 2] {
    [
        (
            "/api/v1/admin/sources/soulseek",
            json!({ "enabled": true, "settings": { "url": "http://collector.invalid" } }),
        ),
        (
            "/api/v1/admin/sources/order",
            json!({ "keys": ["torrent", "soulseek", "youtube"] }),
        ),
    ]
}

#[tokio::test]
async fn someone_removed_while_their_change_is_under_way_changes_no_source() {
    let removals = [
        (Method::DELETE, None, StatusCode::UNAUTHORIZED),
        (
            Method::PATCH,
            Some(json!({ "disabled": true })),
            StatusCode::UNAUTHORIZED,
        ),
        (
            Method::PATCH,
            Some(json!({ "is_admin": false })),
            StatusCode::FORBIDDEN,
        ),
    ];
    for (uri, change) in changes() {
        for (method, removal, refused) in &removals {
            let case = format!("{uri}, {method} {removal:?}");
            let server = server(Some("yt-dlp")).await;
            let (ann, token) = server.administrator("ann").await;
            let sources = "/api/v1/admin/sources";
            let (_, before) = server.call(Method::GET, sources, None).await;

            let (release, answer) = server.held_back(&token, uri, &change).await;
            let account = format!("/api/v1/users/{ann}");
            let (status, body) = server.call(method.clone(), &account, removal.clone()).await;
            assert!(status.is_success(), "{case}: {body}");
            release.send(()).unwrap();
            let (status, body) = answer.await.unwrap();

            let (_, after) = server.call(Method::GET, sources, None).await;
            assert_eq!(after, before, "{case}: the sources were changed");
            assert_eq!(status, *refused, "{case}: {body}");
        }
    }
}

#[tokio::test]
async fn a_change_that_arrives_slowly_from_an_administrator_is_made() {
    for (uri, change) in changes() {
        let server = server(Some("yt-dlp")).await;
        let (_, token) = server.administrator("ann").await;
        let sources = "/api/v1/admin/sources";
        let (_, before) = server.call(Method::GET, sources, None).await;

        let (release, answer) = server.held_back(&token, uri, &change).await;
        release.send(()).unwrap();
        let (status, body) = answer.await.unwrap();

        assert_eq!(status, StatusCode::OK, "{uri}: {body}");
        let (_, after) = server.call(Method::GET, sources, None).await;
        assert_ne!(after, before, "{uri}: nothing was changed");
    }
}
