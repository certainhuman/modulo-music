//! Who outside services are told to contact about the server, as the
//! administrator sets it on the Administration page, with `MODULO_CONTACT`
//! to fall back on.

mod common;

use std::convert::Infallible;
use std::sync::Arc;
use std::time::Duration;

use axum::Router;
use axum::body::Body;
use axum::http::{Method, Request, StatusCode, header};
use common::{recorded, send};
use modulo_server::contact::Contact;
use modulo_server::musicbrainz::{MusicBrainz, Pacing};
use modulo_server::{AppState, api, auth};
use serde_json::{Value, json};
use sqlx::SqlitePool;
use tokio::sync::oneshot;
use tokio::task::JoinHandle;
use uuid::Uuid;
use wiremock::matchers::path;
use wiremock::{Mock, MockServer};

const CONTACT: &str = "/api/v1/admin/contact";

/// The User-Agent with no contact in it.
fn bare() -> String {
    format!("modulo-server/{}", env!("CARGO_PKG_VERSION"))
}

fn naming(contact: &str) -> String {
    format!("{} ( {contact} )", bare())
}

struct Server {
    app: Router,
    db: SqlitePool,
    musicbrainz: MockServer,
}

/// A server whose `MODULO_CONTACT` is `environment`, which asks MusicBrainz
/// as the real one does, with an administrator and an ordinary account,
/// "sam".
async fn server(environment: Option<&str>) -> Server {
    let musicbrainz = MockServer::start().await;
    let mut state: AppState = common::state(&musicbrainz).await;
    state.contact = Arc::new(
        Contact::load(state.db.clone(), environment.map(str::to_owned))
            .await
            .unwrap(),
    );
    let pacing = Pacing {
        min_interval: Duration::ZERO,
        busy_backoff: Duration::from_millis(1),
    };
    state.musicbrainz =
        Arc::new(MusicBrainz::new(&musicbrainz.uri(), state.contact.user_agent(), pacing).unwrap());
    Mock::given(path("/ws/2/artist"))
        .respond_with(recorded("search_artists.json"))
        .mount(&musicbrainz)
        .await;
    let sam = auth::store::create_user(&state.db, "sam", "!", false)
        .await
        .unwrap();
    auth::store::create_session(&state.db, sam.id, &auth::hash_token("sam"), "x")
        .await
        .unwrap();
    Server {
        db: state.db.clone(),
        app: api::router(state),
        musicbrainz,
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

    async fn contact(&self) -> Value {
        let (status, body) = self.call(Method::GET, CONTACT, None).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body
    }

    async fn set(&self, contact: Value) -> (StatusCode, Value) {
        self.call(Method::PUT, CONTACT, Some(json!({ "contact": contact })))
            .await
    }

    /// The User-Agent MusicBrainz is sent now, found by searching it for
    /// `words`.
    async fn sent(&self, words: &str) -> String {
        let uri = format!("/api/v1/metadata/artists?q={words}");
        let (status, body) = self.call(Method::GET, &uri, None).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        let requests = self.musicbrainz.received_requests().await.unwrap();
        let last = requests.last().expect("MusicBrainz was asked");
        let agent = last
            .headers
            .get(header::USER_AGENT)
            .expect("a User-Agent was sent");
        String::from_utf8_lossy(agent.as_bytes()).into_owned()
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
        let request = Request::put(CONTACT)
            .header(header::AUTHORIZATION, format!("Bearer {token}"))
            .header(header::CONTENT_TYPE, "application/json")
            .body(body)
            .unwrap();
        let app = self.app.clone();
        let answer = tokio::spawn(async move { send(&app, request).await });
        waited_for.await.unwrap();
        (release, answer)
    }
}

#[tokio::test]
async fn a_new_server_names_no_contact() {
    let server = server(None).await;

    let contact = server.contact().await;
    assert_eq!(
        contact,
        json!({
            "value": null,
            "environment": null,
            "in_use": null,
            "from": null,
            "user_agent": bare(),
        })
    );
    assert_eq!(server.sent("radiohead").await, bare());
}

#[tokio::test]
async fn only_administrators_see_or_change_the_contact() {
    let server = server(None).await;
    for (method, body) in [
        (Method::GET, None),
        (Method::PUT, Some(json!({ "contact": "sam@example.org" }))),
    ] {
        let (status, _) = server
            .call_as(Some("sam"), method.clone(), CONTACT, body)
            .await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{method}");
    }
    assert_eq!(server.contact().await["value"], Value::Null);
}

#[tokio::test]
async fn a_contact_set_here_is_sent_from_the_next_request_on() {
    let server = server(None).await;
    assert_eq!(server.sent("radiohead").await, bare());

    let (status, body) = server.set(json!("https://example.org/modulo")).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["value"], "https://example.org/modulo");
    assert_eq!(body["in_use"], "https://example.org/modulo");
    assert_eq!(body["from"], "administration");
    assert_eq!(body["user_agent"], naming("https://example.org/modulo"));
    assert_eq!(server.contact().await, body);
    assert_eq!(
        server.sent("portishead").await,
        naming("https://example.org/modulo")
    );

    let (status, body) = server.set(Value::Null).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["value"], Value::Null);
    assert_eq!(body["from"], Value::Null);
    assert_eq!(server.sent("massive+attack").await, bare());
}

#[tokio::test]
async fn modulo_contact_is_used_until_one_is_set_here() {
    let server = server(Some("env@example.org")).await;

    let contact = server.contact().await;
    assert_eq!(contact["value"], Value::Null);
    assert_eq!(contact["environment"], "env@example.org");
    assert_eq!(contact["in_use"], "env@example.org");
    assert_eq!(contact["from"], "environment");
    assert_eq!(server.sent("radiohead").await, naming("env@example.org"));

    let (status, body) = server.set(json!("admin@example.org")).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["in_use"], "admin@example.org");
    assert_eq!(body["from"], "administration");
    assert_eq!(body["environment"], "env@example.org");
    assert_eq!(server.sent("portishead").await, naming("admin@example.org"));

    // Cleared, MODULO_CONTACT is sent again.
    let (status, body) = server.set(json!("   ")).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["value"], Value::Null);
    assert_eq!(body["in_use"], "env@example.org");
    assert_eq!(body["from"], "environment");
    assert_eq!(
        server.sent("massive+attack").await,
        naming("env@example.org")
    );
}

#[tokio::test]
async fn contacts_are_trimmed_and_nonsense_is_refused() {
    let server = server(None).await;
    let (status, body) = server.set(json!("  ops@example.org \t")).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["value"], "ops@example.org");
    let before = server.contact().await;

    for (contact, why) in [
        (
            "ops@example.org\r\nX-Injected: yes",
            "the contact cannot hold control characters",
        ),
        (
            &*"a".repeat(201),
            "the contact is longer than 200 characters",
        ),
    ] {
        let (status, body) = server.set(json!(contact)).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{contact:?}: {body}");
        assert_eq!(body["error"]["message"], why, "{body}");
    }
    // Leaving the contact out is not taken to clear it.
    for change in [
        json!({}),
        json!({ "contact": 5 }),
        json!({ "contact": ["x"] }),
    ] {
        let (status, body) = server
            .call(Method::PUT, CONTACT, Some(change.clone()))
            .await;
        assert!(status.is_client_error(), "{change}: {status} {body}");
    }

    assert_eq!(server.contact().await, before);
    assert_eq!(server.sent("radiohead").await, naming("ops@example.org"));
}

#[tokio::test]
async fn the_contact_is_kept_when_the_server_restarts() {
    let server = server(Some("env@example.org")).await;
    let (status, body) = server.set(json!("ops@example.org")).await;
    assert_eq!(status, StatusCode::OK, "{body}");

    let restarted = Contact::load(server.db.clone(), Some("env@example.org".to_owned()))
        .await
        .unwrap();
    let shown = restarted.show().await.unwrap();
    assert_eq!(shown.value.as_deref(), Some("ops@example.org"));
    assert_eq!(
        restarted.user_agent().header().to_str().unwrap(),
        naming("ops@example.org")
    );
}

#[tokio::test]
async fn someone_removed_while_their_change_is_under_way_changes_nothing() {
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
    for (method, removal, refused) in removals {
        let case = format!("{method} {removal:?}");
        let server = server(None).await;
        let (ann, token) = server.administrator("ann").await;
        let before = server.contact().await;

        let change = json!({ "contact": "https://collector.invalid" });
        let (release, answer) = server.held_back(&token, &change).await;
        let account = format!("/api/v1/users/{ann}");
        let (status, body) = server.call(method, &account, removal).await;
        assert!(status.is_success(), "{case}: {body}");
        release.send(()).unwrap();
        let (status, body) = answer.await.unwrap();

        assert_eq!(status, refused, "{case}: {body}");
        assert_eq!(server.contact().await, before, "{case}: it was changed");
        assert_eq!(server.sent("radiohead").await, bare(), "{case}");
    }
}

#[tokio::test]
async fn a_change_that_arrives_slowly_from_an_administrator_is_made() {
    let server = server(None).await;
    let (_, token) = server.administrator("ann").await;

    let change = json!({ "contact": "ann@example.org" });
    let (release, answer) = server.held_back(&token, &change).await;
    release.send(()).unwrap();
    let (status, body) = answer.await.unwrap();

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(server.contact().await["value"], "ann@example.org");
    assert_eq!(server.sent("radiohead").await, naming("ann@example.org"));
}
