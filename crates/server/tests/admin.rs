//! What administrators alone may do and see: changing accounts, and the
//! Administration page's view of the server.

mod common;

use std::sync::Arc;

use axum::Router;
use axum::body::Body;
use axum::http::{Method, Request, StatusCode, header};
use common::{MusicFolder, send_raw_as_is};
use modulo_server::admin::{Overview, Places};
use modulo_server::devices::Outgoing;
use modulo_server::fetch::youtube_music::{Direct, DirectState};
use modulo_server::fetch::ytdlp::{Program, YtDlp};
use modulo_server::fetch::{BoxFuture, Candidate, Fetcher, Source, SourceError, Wanted};
use modulo_server::links::Links;
use modulo_server::stream::StreamResolver;
use modulo_server::{AppState, api, auth, db};
use serde_json::{Value, json};
use uuid::Uuid;
use wiremock::matchers::method;
use wiremock::{Mock, MockServer, ResponseTemplate};

const PASSWORD: &str = "correct horse battery";

struct Harness {
    app: Router,
    state: AppState,
    _server: MockServer,
}

impl Harness {
    async fn new() -> Self {
        let server = MockServer::start().await;
        let state = common::state_without_accounts(&server).await;
        Self::serving(state, server)
    }

    fn serving(state: AppState, server: MockServer) -> Self {
        Self {
            app: api::router(state.clone()),
            state,
            _server: server,
        }
    }

    /// An account signed in on one device: its ID and its token.
    async fn account(&self, username: &str, is_admin: bool) -> (Uuid, String) {
        // These tests sign in by token, so the hash need match no password.
        let user = auth::store::create_user(&self.state.db, username, "!", is_admin)
            .await
            .unwrap();
        let token = format!("token-of-{username}");
        auth::store::create_session(
            &self.state.db,
            user.id,
            &auth::hash_token(&token),
            "test device",
        )
        .await
        .unwrap();
        (user.id, token)
    }

    async fn call(
        &self,
        method: Method,
        uri: &str,
        token: &str,
        body: Option<Value>,
    ) -> (StatusCode, Value) {
        let request = Request::builder()
            .method(method)
            .uri(uri)
            .header(header::AUTHORIZATION, format!("Bearer {token}"));
        let request = match body {
            Some(body) => request
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(body.to_string())),
            None => request.body(Body::empty()),
        }
        .unwrap();
        let (status, _, bytes) = send_raw_as_is(&self.app, request).await;
        (
            status,
            serde_json::from_slice(&bytes).unwrap_or(Value::Null),
        )
    }

    async fn count(&self, sql: &'static str) -> i64 {
        sqlx::query_scalar(sql)
            .fetch_one(&self.state.db)
            .await
            .unwrap()
    }

    async fn get(&self, uri: &str, token: &str) -> (StatusCode, Value) {
        self.call(Method::GET, uri, token, None).await
    }

    async fn change(&self, target: Uuid, token: &str, body: Value) -> (StatusCode, Value) {
        let uri = format!("/api/v1/users/{target}");
        self.call(Method::PATCH, &uri, token, Some(body)).await
    }

    async fn rename(&self, target: Uuid, token: &str, username: &str) -> (StatusCode, Value) {
        let uri = format!("/api/v1/users/{target}/username");
        let body = json!({ "username": username });
        self.call(Method::PUT, &uri, token, Some(body)).await
    }

    async fn reset(&self, target: Uuid, token: &str, password: &str) -> (StatusCode, Value) {
        let uri = format!("/api/v1/users/{target}/password");
        let body = json!({ "new_password": password });
        self.call(Method::POST, &uri, token, Some(body)).await
    }

    async fn sign_in(&self, username: &str, password: &str) -> (StatusCode, Value) {
        let body = json!({ "username": username, "password": password });
        let request = Request::post("/api/v1/auth/sign-in")
            .header(header::CONTENT_TYPE, "application/json")
            .body(Body::from(body.to_string()))
            .unwrap();
        let (status, _, bytes) = send_raw_as_is(&self.app, request).await;
        (status, serde_json::from_slice(&bytes).unwrap())
    }

    async fn track(&self, title: &str) -> Uuid {
        let id = Uuid::now_v7();
        sqlx::query("INSERT INTO track (id, title) VALUES (?, ?)")
            .bind(id)
            .bind(title)
            .execute(&self.state.db)
            .await
            .unwrap();
        id
    }

    async fn rendition(&self, track: Uuid, reference: &str, bytes: i64) -> Uuid {
        let id = Uuid::now_v7();
        sqlx::query(
            "INSERT INTO rendition (id, track_id, provider, provider_ref, codec, lossless, size_bytes)
             VALUES (?, ?, 'local', ?, 'flac', 1, ?)",
        )
        .bind(id)
        .bind(track)
        .bind(reference)
        .bind(bytes)
        .execute(&self.state.db)
        .await
        .unwrap();
        id
    }

    async fn job(&self, job: Job<'_>) {
        sqlx::query(
            "INSERT INTO fetch_job
                 (id, track_id, kind, state, error, requested_by, created_at, finished_at, chosen)
             VALUES (?, ?, ?, ?, ?, ?, 1, ?, ?)",
        )
        .bind(Uuid::now_v7())
        .bind(job.track)
        .bind(job.kind)
        .bind(job.state)
        .bind(job.error)
        .bind(job.asked_by)
        .bind(job.finished_at)
        .bind(job.chosen)
        .execute(&self.state.db)
        .await
        .unwrap();
    }
}

/// A request to fetch audio, as a test puts it straight into the queue.
#[derive(Clone, Copy)]
struct Job<'a> {
    track: Uuid,
    kind: &'a str,
    state: &'a str,
    error: Option<&'a str>,
    asked_by: Option<Uuid>,
    finished_at: Option<i64>,
    chosen: Option<&'a str>,
}

impl Job<'_> {
    fn waiting(track: Uuid) -> Self {
        Self {
            track,
            kind: "fill",
            state: "queued",
            error: None,
            asked_by: None,
            finished_at: None,
            chosen: None,
        }
    }
}

fn code(body: &Value) -> &str {
    body["error"]["code"].as_str().unwrap_or("<none>")
}

#[tokio::test]
async fn two_administrators_deleting_each_other_at_once_leave_one() {
    let h = Harness::new().await;
    let (a, a_token) = h.account("ann", true).await;
    let (b, b_token) = h.account("ben", true).await;

    // With one connection to the database the two take turns at each
    // statement, so both are let in before either deletes.
    let (a_deletes, b_deletes) = (format!("/api/v1/users/{b}"), format!("/api/v1/users/{a}"));
    let (first, second) = tokio::join!(
        h.call(Method::DELETE, &a_deletes, &a_token, None),
        h.call(Method::DELETE, &b_deletes, &b_token, None),
    );

    assert_eq!(h.count("SELECT COUNT(*) FROM account").await, 1);
    let mut statuses = [first.0, second.0];
    statuses.sort();
    assert_eq!(statuses, [StatusCode::NO_CONTENT, StatusCode::UNAUTHORIZED]);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn the_last_administrator_survives_a_race_over_a_real_database() {
    let folder = tempfile::tempdir().unwrap();
    let server = MockServer::start().await;
    let mut state = common::state_without_accounts(&server).await;
    state.db = db::open(&folder.path().join("modulo.db")).await.unwrap();
    let h = Arc::new(Harness::serving(state, server));

    for round in 0..40 {
        sqlx::query("DELETE FROM account")
            .execute(&h.state.db)
            .await
            .unwrap();
        let (a, a_token) = h.account(&format!("ann{round}"), true).await;
        let (b, b_token) = h.account(&format!("ben{round}"), true).await;
        let delete = |target: Uuid, token: String| {
            let h = Arc::clone(&h);
            tokio::spawn(async move {
                let uri = format!("/api/v1/users/{target}");
                h.call(Method::DELETE, &uri, &token, None).await
            })
        };
        let (first, second) = tokio::join!(delete(b, a_token), delete(a, b_token));
        let statuses = (first.unwrap().0, second.unwrap().0);
        let left = h.count("SELECT COUNT(*) FROM account WHERE is_admin").await;
        assert_eq!(left, 1, "round {round}: {statuses:?}");
    }
}

#[tokio::test]
async fn two_administrators_demoting_or_disabling_each_other_at_once_leave_one() {
    for change in [json!({ "is_admin": false }), json!({ "disabled": true })] {
        let h = Harness::new().await;
        let (a, a_token) = h.account("ann", true).await;
        let (b, b_token) = h.account("ben", true).await;

        let (first, second) = tokio::join!(
            h.change(b, &a_token, change.clone()),
            h.change(a, &b_token, change.clone()),
        );

        let left = h
            .count("SELECT COUNT(*) FROM account WHERE is_admin AND NOT disabled")
            .await;
        assert_eq!(left, 1, "{change}: {first:?} {second:?}");
        let mut statuses = [first.0, second.0];
        statuses.sort();
        let refused = if change["disabled"] == true {
            StatusCode::UNAUTHORIZED
        } else {
            StatusCode::FORBIDDEN
        };
        assert_eq!(statuses, [StatusCode::OK, refused], "{change}");
    }
}

/// The ways an administrator is removed, and what their own request that
/// was already under way is then answered.
fn removals() -> [(Method, Option<Value>, StatusCode); 3] {
    [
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
    ]
}

#[tokio::test]
async fn an_account_created_by_someone_removed_while_it_is_under_way_is_not_made() {
    for (method, body, refused) in removals() {
        let h = Harness::new().await;
        let (ann, ann_token) = h.account("ann", true).await;
        let (_, ben_token) = h.account("ben", true).await;

        // Ann is let in and the password is being hashed, which takes far
        // longer than Ben removing her does.
        let way_back = json!({ "username": "way-back", "password": PASSWORD, "is_admin": true });
        let uri = format!("/api/v1/users/{ann}");
        let (created, removed) = tokio::join!(
            h.call(Method::POST, "/api/v1/users", &ann_token, Some(way_back)),
            h.call(method.clone(), &uri, &ben_token, body.clone()),
        );

        assert!(removed.0.is_success(), "{method} {body:?}: {removed:?}");
        let made = h
            .count("SELECT COUNT(*) FROM account WHERE username = 'way-back'")
            .await;
        assert_eq!(made, 0, "{method} {body:?}: the way back was made");
        assert_eq!(created.0, refused, "{method} {body:?}: {created:?}");
    }
}

#[tokio::test]
async fn someone_removed_is_not_told_whether_a_username_is_taken() {
    let h = Harness::new().await;
    let (ann, ann_token) = h.account("ann", true).await;
    let (_, ben_token) = h.account("ben", true).await;

    let taken = json!({ "username": "ben", "password": PASSWORD });
    let uri = format!("/api/v1/users/{ann}");
    let (created, removed) = tokio::join!(
        h.call(Method::POST, "/api/v1/users", &ann_token, Some(taken)),
        h.call(Method::DELETE, &uri, &ben_token, None),
    );

    assert!(removed.0.is_success(), "{removed:?}");
    assert_eq!(created.0, StatusCode::UNAUTHORIZED, "{created:?}");
}

#[tokio::test]
async fn a_reset_by_someone_removed_while_it_is_under_way_changes_nothing() {
    for (method, body, refused) in removals() {
        let h = Harness::new().await;
        let (ann, ann_token) = h.account("ann", true).await;
        let (ben, ben_token) = h.account("ben", true).await;

        let uri = format!("/api/v1/users/{ann}");
        let (reset, removed) = tokio::join!(
            h.reset(ben, &ann_token, "ann takes ben over"),
            h.call(method.clone(), &uri, &ben_token, body.clone()),
        );

        assert!(removed.0.is_success(), "{method} {body:?}: {removed:?}");
        assert_eq!(reset.0, refused, "{method} {body:?}: {reset:?}");
        let untouched = h
            .count("SELECT COUNT(*) FROM account WHERE username = 'ben' AND password_hash = '!'")
            .await;
        assert_eq!(untouched, 1, "{method} {body:?}: the password was changed");
        let (status, _) = h.get("/api/v1/auth/me", &ben_token).await;
        assert_eq!(status, StatusCode::OK, "{method} {body:?}: signed out");
    }
}

#[tokio::test]
async fn only_administrators_reset_passwords() {
    let h = Harness::new().await;
    let (ann, ann_token) = h.account("ann", true).await;
    let (_, sam_token) = h.account("sam", false).await;

    let (status, refused) = h.reset(ann, &sam_token, "sam takes ann over").await;

    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(code(&refused), "forbidden");
    let untouched = h
        .count("SELECT COUNT(*) FROM account WHERE username = 'ann' AND password_hash = '!'")
        .await;
    assert_eq!(untouched, 1);
    let (status, _) = h.get("/api/v1/auth/me", &ann_token).await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn someone_no_longer_an_administrator_changes_nobody() {
    let h = Harness::new().await;
    let (caller, _) = h.account("ann", false).await;
    let (target, _) = h.account("ben", true).await;
    let db = &h.state.db;

    // As if demoted after the request was let in.
    for outcome in [
        auth::store::delete_user(db, caller, target).await.unwrap(),
        auth::store::change_account(db, caller, target, Some(false), None)
            .await
            .unwrap(),
        auth::store::reset_password(db, caller, target, "a new hash")
            .await
            .unwrap(),
    ] {
        assert_eq!(outcome, auth::store::Outcome::CallerNotAdmin);
    }
    let untouched = h
        .count(
            "SELECT COUNT(*) FROM account
             WHERE username = 'ben' AND is_admin AND password_hash = '!'",
        )
        .await;
    assert_eq!(untouched, 1);
}

#[tokio::test]
async fn an_account_is_renamed_and_stays_signed_in() {
    let h = Harness::new().await;
    let (ann, admin) = h.account("ann", true).await;
    let (sam, sam_token) = h.account("sam", false).await;
    h.account("kim", false).await;

    let (status, body) = h.rename(sam, &admin, "  samuel ").await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["id"], sam.to_string());
    assert_eq!(body["username"], "samuel");
    let (status, me) = h.get("/api/v1/auth/me", &sam_token).await;
    assert_eq!(status, StatusCode::OK, "{me}");
    assert_eq!(me["username"], "samuel");

    // An administrator's own, if only its case.
    let (status, body) = h.rename(ann, &admin, "Ann").await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let (_, me) = h.get("/api/v1/auth/me", &admin).await;
    assert_eq!(me["username"], "Ann");

    // Not to another's, whatever its case, nor to nothing, nor nobody's.
    let (status, body) = h.rename(sam, &admin, "KIM").await;
    assert_eq!(status, StatusCode::CONFLICT, "{body}");
    assert_eq!(code(&body), "username_taken");
    let (status, _) = h.rename(sam, &admin, "   ").await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    let (status, body) = h.rename(Uuid::now_v7(), &admin, "nobody").await;
    assert_eq!(status, StatusCode::NOT_FOUND, "{body}");
    let names = h
        .count("SELECT COUNT(*) FROM account WHERE username IN ('Ann', 'samuel', 'kim')")
        .await;
    assert_eq!(names, 3);
}

#[tokio::test]
async fn every_administration_route_refuses_everyone_else() {
    let h = Harness::new().await;
    let (_, admin) = h.account("ann", true).await;
    let (sam, sam_token) = h.account("sam", false).await;
    let user = format!("/api/v1/users/{sam}");
    let password = format!("{user}/password");
    let username = format!("{user}/username");
    let routes = [
        (Method::GET, "/api/v1/admin/status", None),
        (Method::GET, "/api/v1/admin/tools", None),
        (Method::GET, "/api/v1/admin/tools?refresh=true", None),
        (Method::GET, "/api/v1/admin/storage", None),
        (Method::GET, "/api/v1/admin/storage?refresh=true", None),
        (Method::GET, "/api/v1/admin/failures", None),
        (Method::GET, "/api/v1/admin/sources", None),
        (
            Method::PUT,
            "/api/v1/admin/sources/youtube",
            Some(json!({ "enabled": false })),
        ),
        (
            Method::PUT,
            "/api/v1/admin/sources/order",
            Some(json!({ "keys": [] })),
        ),
        (Method::POST, "/api/v1/admin/sources/youtube/check", None),
        (Method::GET, "/api/v1/library/scan", None),
        (Method::POST, "/api/v1/library/scan", None),
        (Method::GET, "/api/v1/users", None),
        (
            Method::POST,
            "/api/v1/users",
            Some(json!({ "username": "eve", "password": "long enough", "is_admin": true })),
        ),
        (Method::PATCH, &user, Some(json!({ "is_admin": true }))),
        (
            Method::POST,
            &password,
            Some(json!({ "new_password": "long enough" })),
        ),
        // Not even one's own.
        (Method::PUT, &username, Some(json!({ "username": "eve" }))),
        (Method::DELETE, &user, None),
        // Refused before what is asked is even read.
        (Method::PATCH, &user, None),
        (Method::PATCH, "/api/v1/users/not-an-id", None),
        (Method::GET, "/api/v1/admin/storage?refresh=perhaps", None),
    ];

    for (method, uri, body) in routes {
        let (status, refused) = h.call(method.clone(), uri, &sam_token, body.clone()).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{method} {uri}");
        assert_eq!(code(&refused), "forbidden", "{method} {uri}");

        let (status, refused) = h.call(method.clone(), uri, "no such token", body).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{method} {uri}");
        assert_eq!(code(&refused), "unauthorized", "{method} {uri}");
    }
    let unchanged = h
        .count("SELECT COUNT(*) FROM account WHERE username = 'sam' AND NOT is_admin")
        .await;
    assert_eq!(unchanged, 1);
    for uri in ["status", "tools", "storage", "failures"] {
        let (status, body) = h.get(&format!("/api/v1/admin/{uri}"), &admin).await;
        assert_eq!(status, StatusCode::OK, "{uri}: {body}");
    }
}

#[tokio::test]
async fn a_change_by_cookie_must_come_from_the_web_app() {
    let h = Harness::new().await;
    let (_, admin) = h.account("ann", true).await;
    let (sam, _) = h.account("sam", false).await;
    let request = Request::patch(format!("/api/v1/users/{sam}"))
        .header(header::COOKIE, format!("modulo_session={admin}"))
        .header(header::CONTENT_TYPE, "application/json")
        .body(Body::from(r#"{"is_admin":true}"#))
        .unwrap();

    let (status, _, bytes) = send_raw_as_is(&h.app, request).await;

    assert_eq!(status, StatusCode::FORBIDDEN);
    let body: Value = serde_json::from_slice(&bytes).unwrap();
    assert_eq!(code(&body), "client_header_required");
}

#[tokio::test]
async fn accounts_are_listed_with_their_role_and_use() {
    let h = Harness::new().await;
    let (ann, admin) = h.account("ann", true).await;
    let (sam, _) = h.account("sam", false).await;
    auth::store::create_session(&h.state.db, sam, &auth::hash_token("sam's phone"), "phone")
        .await
        .unwrap();
    sqlx::query("UPDATE session SET last_used_at = 1000 WHERE account_id = ?")
        .bind(sam)
        .execute(&h.state.db)
        .await
        .unwrap();
    let nobody = auth::store::create_user(&h.state.db, "zed", "!", false)
        .await
        .unwrap();

    let (status, body) = h.get("/api/v1/users", &admin).await;

    assert_eq!(status, StatusCode::OK, "{body}");
    let items = body["items"].as_array().unwrap();
    assert_eq!(items.len(), 3);
    assert_eq!(items[0]["id"], ann.to_string());
    assert_eq!(items[0]["is_admin"], true);
    assert_eq!(items[0]["devices"], 1);
    assert_eq!(items[1]["username"], "sam");
    assert_eq!(items[1]["is_admin"], false);
    assert_eq!(items[1]["disabled"], false);
    assert_eq!(items[1]["devices"], 2);
    assert_eq!(items[1]["last_seen_at"], 1000);
    assert!(items[1]["created_at"].as_i64().unwrap() > 0);
    // Never signed in.
    assert_eq!(items[2]["id"], nobody.id.to_string());
    assert_eq!(items[2]["devices"], 0);
    assert_eq!(items[2]["last_seen_at"], Value::Null);
    // Nothing more than that, such as the password's hash or device names.
    let mut fields: Vec<&str> = items[1]
        .as_object()
        .unwrap()
        .keys()
        .map(String::as_str)
        .collect();
    fields.sort_unstable();
    assert_eq!(
        fields,
        [
            "created_at",
            "devices",
            "disabled",
            "id",
            "is_admin",
            "last_seen_at",
            "username"
        ]
    );
}

#[tokio::test]
async fn a_role_changes_at_once_on_devices_already_signed_in() {
    let h = Harness::new().await;
    let (_, admin) = h.account("ann", true).await;
    let (sam, sam_token) = h.account("sam", false).await;

    let (status, account) = h.change(sam, &admin, json!({ "is_admin": true })).await;
    assert_eq!(status, StatusCode::OK, "{account}");
    assert_eq!(account["is_admin"], true);
    assert_eq!(account["disabled"], false);
    let (status, _) = h.get("/api/v1/admin/status", &sam_token).await;
    assert_eq!(status, StatusCode::OK);
    let (_, me) = h.get("/api/v1/auth/me", &sam_token).await;
    assert_eq!(me["is_admin"], true);

    let (status, account) = h.change(sam, &admin, json!({ "is_admin": false })).await;
    assert_eq!(status, StatusCode::OK, "{account}");
    assert_eq!(account["is_admin"], false);
    let (status, _) = h.get("/api/v1/admin/status", &sam_token).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    // Still signed in, as someone like anyone else.
    let (status, _) = h.get("/api/v1/favorites", &sam_token).await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn nobody_changes_resets_or_empties_their_own_account() {
    let h = Harness::new().await;
    let (ann, admin) = h.account("ann", true).await;
    let (sam, _) = h.account("sam", false).await;

    for body in [json!({ "is_admin": false }), json!({ "disabled": true })] {
        let (status, refused) = h.change(ann, &admin, body).await;
        assert_eq!(status, StatusCode::CONFLICT);
        assert_eq!(code(&refused), "cannot_change_self");
    }
    let (status, refused) = h.reset(ann, &admin, "long enough").await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(code(&refused), "cannot_reset_self");

    let (status, refused) = h.change(sam, &admin, json!({})).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(code(&refused), "bad_request");

    let unknown: Uuid = common::UNKNOWN.parse().unwrap();
    for (status, refused) in [
        h.change(unknown, &admin, json!({ "disabled": true })).await,
        h.reset(unknown, &admin, "long enough").await,
        h.call(
            Method::DELETE,
            &format!("/api/v1/users/{unknown}"),
            &admin,
            None,
        )
        .await,
    ] {
        assert_eq!(status, StatusCode::NOT_FOUND);
        assert_eq!(code(&refused), "not_found");
    }
}

#[tokio::test]
async fn a_disabled_account_is_signed_out_and_kept_until_enabled() {
    let h = Harness::new().await;
    let (_, admin) = h.account("ann", true).await;
    let (sam, sam_token) = h.account("sam", false).await;
    let hash = auth::password::hash(PASSWORD.to_owned()).await.unwrap();
    sqlx::query("UPDATE account SET password_hash = ? WHERE id = ?")
        .bind(hash)
        .bind(sam)
        .execute(&h.state.db)
        .await
        .unwrap();
    let liked = h.track("Airbag").await;
    modulo_server::collections::add_favorite(&h.state.db, sam, liked)
        .await
        .unwrap();
    let phone = Uuid::now_v7();
    let (_, mut channel) = h
        .state
        .devices
        .connect(sam, phone, "phone", None)
        .await
        .unwrap();

    let (status, account) = h.change(sam, &admin, json!({ "disabled": true })).await;
    assert_eq!(status, StatusCode::OK, "{account}");
    assert_eq!(account["disabled"], true);
    assert_eq!(account["devices"], 0);

    let (status, _) = h.get("/api/v1/auth/me", &sam_token).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    let mut told = false;
    while let Ok(message) = channel.try_recv() {
        told |= matches!(message, Outgoing::SignedOut);
    }
    assert!(told, "the device's open channel is closed");

    // A guesser learns nothing; whoever knows the password is told why.
    let (status, refused) = h.sign_in("sam", "not the password").await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(code(&refused), "invalid_credentials");
    let (status, refused) = h.sign_in("sam", PASSWORD).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(code(&refused), "account_disabled");

    // A session left over, as from a sign-in under way, is no way in.
    auth::store::create_session(&h.state.db, sam, &auth::hash_token("left over"), "old")
        .await
        .unwrap();
    let (status, _) = h.get("/api/v1/auth/me", "left over").await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);

    let (status, account) = h.change(sam, &admin, json!({ "disabled": false })).await;
    assert_eq!(status, StatusCode::OK, "{account}");
    let (status, signed_in) = h.sign_in("sam", PASSWORD).await;
    assert_eq!(status, StatusCode::OK, "{signed_in}");
    let token = signed_in["token"].as_str().unwrap();
    let (_, favorites) = h.get("/api/v1/favorites", token).await;
    assert_eq!(favorites["items"].as_array().unwrap().len(), 1);
}

#[tokio::test]
async fn a_reset_password_replaces_the_old_and_signs_out_everywhere() {
    let h = Harness::new().await;
    let (_, admin) = h.account("ann", true).await;
    let (sam, sam_token) = h.account("sam", false).await;
    let old = auth::password::hash(PASSWORD.to_owned()).await.unwrap();
    sqlx::query("UPDATE account SET password_hash = ? WHERE id = ?")
        .bind(&old)
        .bind(sam)
        .execute(&h.state.db)
        .await
        .unwrap();

    let (status, refused) = h.reset(sam, &admin, "short").await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{refused}");
    let (status, _) = h.get("/api/v1/auth/me", &sam_token).await;
    assert_eq!(status, StatusCode::OK, "a refused reset changes nothing");

    let (_, mut channel) = h
        .state
        .devices
        .connect(sam, Uuid::now_v7(), "phone", None)
        .await
        .unwrap();

    let (status, _) = h.reset(sam, &admin, "quite another password").await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let mut told = false;
    while let Ok(message) = channel.try_recv() {
        told |= matches!(message, Outgoing::SignedOut);
    }
    assert!(told, "its open channel is closed");

    let (status, _) = h.get("/api/v1/auth/me", &sam_token).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    let (status, _) = h.sign_in("sam", PASSWORD).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    let (status, _) = h.sign_in("sam", "quite another password").await;
    assert_eq!(status, StatusCode::OK);
    let (status, _) = h.get("/api/v1/auth/me", &admin).await;
    assert_eq!(status, StatusCode::OK, "whoever reset it stays signed in");
}

#[tokio::test]
async fn a_password_checked_before_a_reset_is_no_good_after_it() {
    let h = Harness::new().await;
    let (ann, _) = h.account("ann", true).await;
    let (sam, _) = h.account("sam", false).await;
    let db = &h.state.db;
    let outcome = auth::store::reset_password(db, ann, sam, "new hash")
        .await
        .unwrap();
    assert_eq!(outcome, auth::store::Outcome::Done);

    // "!" was the hash when the password was checked.
    let hash = auth::hash_token("late");
    let started = auth::store::start_session(db, sam, "!", &hash, "late")
        .await
        .unwrap();
    assert!(!started);
    let changed = auth::store::set_password(db, sam, "!", "their own", Uuid::now_v7())
        .await
        .unwrap();
    assert!(!changed);
}

#[tokio::test]
async fn status_tells_how_the_server_is() {
    let h = Harness::new().await;
    let (_, admin) = h.account("ann", true).await;
    let measured = h.track("Measured").await;
    let silent = h.track("Silent").await;
    let waiting = h.track("Waiting").await;
    h.track("No audio").await;
    let measured_file = h.rendition(measured, "a.flac", 10).await;
    let silent_file = h.rendition(silent, "b.flac", 10).await;
    h.rendition(waiting, "c.flac", 10).await;
    for (file, data, error) in [
        (measured_file, Some(vec![1u8, 2, 3]), None),
        (silent_file, None, Some("The audio is silent.")),
    ] {
        sqlx::query(
            "INSERT INTO rendition_levels
                 (rendition_id, version, frame_ms, bands, error, measured_at, data)
             VALUES (?, 2, 20, 3, ?, 1, ?)",
        )
        .bind(file)
        .bind(error)
        .bind(data)
        .execute(&h.state.db)
        .await
        .unwrap();
    }

    let (status, body) = h.get("/api/v1/admin/status", &admin).await;

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["server_version"], env!("CARGO_PKG_VERSION"));
    assert!(body["core_version"].is_string());
    assert!(body["uptime_seconds"].as_u64().unwrap() < 60);
    assert_eq!(
        body["library"],
        json!({ "albums": 0, "tracks": 4, "tracks_with_audio": 3 })
    );
    assert_eq!(body["scan"], Value::Null, "there is no music folder");
    assert_eq!(body["loudness"]["waiting"], 3);
    assert_eq!(
        body["loudness"]["levels"],
        json!({ "measured": 1, "waiting": 1, "failed": 1 })
    );
    assert_eq!(
        body["youtube_music"],
        json!({ "enabled": true, "streams": null, "searches": null })
    );

    sqlx::query("INSERT INTO source_setting (key, enabled, position) VALUES ('youtube', 0, 0)")
        .execute(&h.state.db)
        .await
        .unwrap();
    let (_, body) = h.get("/api/v1/admin/status", &admin).await;
    assert_eq!(body["youtube_music"]["enabled"], false);
}

#[tokio::test]
async fn status_has_the_last_scan_and_what_it_could_not_read() {
    let server = MockServer::start().await;
    let folder = MusicFolder::new();
    folder.write("Someone/broken.flac", b"this is not audio");
    let state = common::state_with_music(&server, &folder).await;
    state.local.as_ref().unwrap().scan().await.unwrap();
    let h = Harness::serving(state, server);

    let (status, body) = h.get("/api/v1/admin/status", common::ADMIN_TOKEN).await;

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["scan"]["running"], false);
    assert_eq!(body["scan"]["last_scan"]["failed"], 1);
    assert_eq!(
        body["scan"]["last_scan"]["failures"][0]["path"],
        "Someone/broken.flac"
    );
}

#[tokio::test]
async fn the_queues_are_counted_and_their_songs_not_named() {
    let h = Harness::new().await;
    let (ann, admin) = h.account("ann", true).await;
    let playing = h.track("Playing right now").await;
    let next = h.track("Playing next").await;
    let better = h.track("Wanted better").await;
    h.job(Job {
        state: "running",
        ..Job::waiting(playing)
    })
    .await;
    h.job(Job::waiting(next)).await;
    h.job(Job {
        kind: "upgrade",
        asked_by: Some(ann),
        ..Job::waiting(better)
    })
    .await;
    h.job(Job {
        state: "done",
        ..Job::waiting(better)
    })
    .await;

    let (_, body) = h.get("/api/v1/admin/status", &admin).await;

    assert_eq!(
        body["queues"],
        json!({
            "fill": { "waiting": 1, "running": 1 },
            "upgrade": { "waiting": 1, "running": 0 },
        })
    );
    let (_, failures) = h.get("/api/v1/admin/failures", &admin).await;
    for told in [body.to_string(), failures.to_string()] {
        for title in ["Playing right now", "Playing next", "Wanted better"] {
            assert!(!told.contains(title), "{title} in {told}");
        }
    }
}

/// A source that can stream, so that a favorite is fetched, and fails
/// saying what it was given to say.
struct Failing(&'static str);

impl Source for Failing {
    fn key(&self) -> &'static str {
        "youtube"
    }

    fn name(&self) -> &'static str {
        "YouTube Music"
    }

    fn can_stream(&self) -> bool {
        true
    }

    fn find<'a>(
        &'a self,
        _wanted: &'a Wanted,
    ) -> BoxFuture<'a, Result<Vec<Candidate>, SourceError>> {
        Box::pin(async move { Err(SourceError(self.0.to_owned())) })
    }

    fn fetch<'a>(
        &'a self,
        _candidate: &'a Candidate,
        _into: &'a std::path::Path,
    ) -> BoxFuture<'a, Result<std::path::PathBuf, SourceError>> {
        Box::pin(async { Err(SourceError("never asked".to_owned())) })
    }
}

#[tokio::test]
async fn failures_name_their_songs_whatever_asked_for_them_and_never_who() {
    let server = MockServer::start().await;
    let mut state = common::state_without_accounts(&server).await;
    let fetcher = Arc::new(Fetcher::new(
        state.db.clone(),
        Arc::clone(&state.audio),
        vec![Arc::new(Failing("yt-dlp said: Video unavailable")) as Arc<dyn Source>],
    ));
    state.streams = Arc::new(StreamResolver::new(Some(Arc::clone(&fetcher))));
    let h = Harness::serving(state, server);
    let (_, admin) = h.account("ann", true).await;
    let (person, person_token) = h.account("private-person", false).await;

    // A favorite, as the app makes one, fetched and failing as they do.
    let favorite = h.track("A favorite").await;
    let uri = format!("/api/v1/favorites/{favorite}");
    let (status, _) = h.call(Method::PUT, &uri, &person_token, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert!(fetcher.run_next().await.unwrap());
    sqlx::query("UPDATE fetch_job SET finished_at = 500")
        .execute(&h.state.db)
        .await
        .unwrap();

    let chosen = r#"{"source":"youtube","candidate":{"id":"dQw4w9WgXcQ"}}"#;
    for (title, kind, asked_by, chosen, at) in [
        // Streamed: nobody is recorded as asking, and the match is.
        ("A streamed song", "fill", None, Some(chosen), 400),
        ("An album's song", "fill", Some(person), None, 300),
        (
            "A song from a link",
            "fill",
            Some(person),
            Some(chosen),
            200,
        ),
        ("An upgrade", "upgrade", Some(person), None, 100),
    ] {
        let track = h.track(title).await;
        h.job(Job {
            kind,
            state: "failed",
            error: Some("[youtube] dQw4w9WgXcQ: Video unavailable"),
            asked_by,
            finished_at: Some(at),
            chosen,
            ..Job::waiting(track)
        })
        .await;
    }
    let artist = Uuid::now_v7();
    sqlx::query("INSERT INTO artist (id, name, sort_name) VALUES (?, 'Radiohead', 'Radiohead')")
        .bind(artist)
        .execute(&h.state.db)
        .await
        .unwrap();
    sqlx::query(
        "INSERT INTO track_artist (track_id, position, artist_id, credited_name, join_phrase)
         SELECT id, 0, ?, 'Radiohead', ' & friends' FROM track",
    )
    .bind(artist)
    .execute(&h.state.db)
    .await
    .unwrap();

    let (status, body) = h.get("/api/v1/admin/failures", &admin).await;

    assert_eq!(status, StatusCode::OK, "{body}");
    let named = |kind: &str, title: &str, error: &str, at: i64| {
        json!({
            "kind": kind,
            "title": title,
            "artist": "Radiohead & friends",
            "error": error,
            "failed_at": at,
        })
    };
    let said = "[youtube] dQw4w9WgXcQ: Video unavailable";
    let favorite_said = "YouTube Music: yt-dlp said: Video unavailable";
    assert_eq!(
        body["items"],
        json!([
            named("fill", "A favorite", favorite_said, 500),
            named("fill", "A streamed song", said, 400),
            named("fill", "An album's song", said, 300),
            named("fill", "A song from a link", said, 200),
            named("upgrade", "An upgrade", said, 100),
        ])
    );
    let told = body.to_string();
    for who in ["private-person", &person.to_string(), "requested_by"] {
        assert!(!told.contains(who), "{who} in {told}");
    }
}

#[tokio::test]
async fn failures_never_carry_a_sources_secrets() {
    let server = MockServer::start().await;
    let state = common::state(&server).await;
    let admin: Uuid = sqlx::query_scalar("SELECT id FROM account WHERE is_admin")
        .fetch_one(&state.db)
        .await
        .unwrap();
    for (key, settings) in [
        (
            "soulseek",
            json!({ "url": "http://127.0.0.1:9", "api_key": "test-only-slskd-key" }),
        ),
        (
            "torrent",
            json!({
                "prowlarr_api_key": "test-only-prowlarr-key",
                "qbittorrent_password": "test only pass&word",
            }),
        ),
    ] {
        state
            .sources
            .update(admin, key, None, settings.as_object())
            .await
            .unwrap();
    }
    let fetcher = Fetcher::new(
        state.db.clone(),
        Arc::clone(&state.audio),
        vec![Arc::new(Failing(
            "refused test-only-slskd-key, test-only-prowlarr-key and test only pass&word",
        )) as Arc<dyn Source>],
    );
    let h = Harness::serving(state, server);

    let track = h.track("Through a real fetch").await;
    fetcher.request_track(track, None, None).await.unwrap();
    assert!(fetcher.run_next().await.unwrap());
    let recorded: String = sqlx::query_scalar("SELECT error FROM fetch_job")
        .fetch_one(&h.state.db)
        .await
        .unwrap();
    assert!(recorded.contains("test-only-slskd-key"), "{recorded}");

    for error in [
        "Prowlarr: refused test+only+pass%26word",
        "Prowlarr: sent apikey=test-only-rotated-key",
        "Prowlarr: no answer from http://user:test-only-rotated-pass@nas.local",
    ] {
        let track = h.track("Recorded before").await;
        h.job(Job {
            kind: "upgrade",
            state: "failed",
            error: Some(error),
            finished_at: Some(1),
            ..Job::waiting(track)
        })
        .await;
    }

    let (status, body) = h.get("/api/v1/admin/failures", common::ADMIN_TOKEN).await;

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["items"].as_array().unwrap().len(), 4);
    let told = body.to_string();
    for secret in [
        "test-only",
        "test only pass",
        "test+only",
        "pass%26word",
        "user:",
    ] {
        assert!(!told.contains(secret), "{secret} in {told}");
    }
    assert!(told.contains("Through a real fetch"), "{told}");
    assert!(told.contains("YouTube Music: refused"), "{told}");
}

#[tokio::test]
async fn what_worked_since_is_no_failure() {
    let h = Harness::new().await;
    let (ann, admin) = h.account("ann", true).await;
    let failed = |track, at| Job {
        state: "failed",
        error: Some("It did not work."),
        asked_by: Some(ann),
        finished_at: Some(at),
        ..Job::waiting(track)
    };

    let retried = h.track("Tried again").await;
    h.job(failed(retried, 1)).await;
    h.job(Job::waiting(retried)).await;
    let arrived = h.track("Arrived since").await;
    h.job(failed(arrived, 2)).await;
    h.rendition(arrived, "arrived.flac", 1).await;
    let (_, body) = h.get("/api/v1/admin/failures", &admin).await;
    assert_eq!(body["items"], json!([]));

    for number in 0..25 {
        let track = h.track(&format!("Failed {number}")).await;
        h.job(failed(track, 10 + number)).await;
    }
    let (_, body) = h.get("/api/v1/admin/failures", &admin).await;
    let items = body["items"].as_array().unwrap();
    assert_eq!(items.len(), 20);
    assert_eq!(items[0]["title"], "Failed 24");
}

#[tokio::test]
async fn youtube_music_is_reported_as_streams_and_searches_each_find_it() {
    let server = MockServer::start().await;
    let refusing = MockServer::start().await;
    Mock::given(method("POST"))
        .respond_with(ResponseTemplate::new(403))
        .mount(&refusing)
        .await;
    let direct = || {
        let url = reqwest::Url::parse(&refusing.uri()).unwrap();
        Direct::with_hosts(url.clone(), url)
    };
    let mut state = common::state(&server).await;
    state.links = Arc::new(Links::with(
        Some(Box::new(Program("no such yt-dlp".into()))),
        Some(direct()),
    ));
    let ytdlp = YtDlp::new("no such yt-dlp".into()).with_direct(direct());
    state.fetcher = Some(Arc::new(Fetcher::new(
        state.db.clone(),
        Arc::clone(&state.audio),
        vec![Arc::new(ytdlp) as Arc<dyn Source>],
    )));
    let h = Harness::serving(state, server);
    let reported = || async {
        let (status, body) = h.get("/api/v1/admin/status", common::ADMIN_TOKEN).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["youtube_music"].clone()
    };
    let untried = json!({ "state": "untried", "resting_seconds": null });
    assert_eq!(reported().await["searches"], untried);

    let searches = h.state.links.direct().unwrap();
    assert!(searches.search_videos("anything").await.is_err());
    assert_eq!(reported().await["searches"]["state"], "refusing");

    for _ in 0..2 {
        assert!(searches.search_videos("anything").await.is_err());
    }
    let now = reported().await;
    assert_eq!(now["searches"]["state"], "resting");
    let left = now["searches"]["resting_seconds"].as_u64().unwrap();
    assert!((540..=600).contains(&left), "{left}");
    // The other keeps its own count.
    assert_eq!(now["streams"], untried);
}

#[tokio::test]
async fn youtube_music_answering_is_said_to_be() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
        .mount(&server)
        .await;
    let url = reqwest::Url::parse(&server.uri()).unwrap();
    let direct = Direct::with_hosts(url.clone(), url);

    direct.search_videos("anything").await.unwrap();

    assert_eq!(direct.status().state, DirectState::Answering);
}

#[tokio::test]
async fn programs_that_are_not_there_are_said_not_to_be() {
    let server = MockServer::start().await;
    for (ytdlp, expected) in [
        (None, "not_set"),
        (Some("modulo-test-no-such-yt-dlp".into()), "not_found"),
    ] {
        let mut state = common::state(&server).await;
        state.overview = Arc::new(Overview::new(
            Places::default(),
            ytdlp,
            "modulo-test-no-such-ffmpeg".into(),
        ));
        let app = api::router(state);

        let (status, body) = common::get(&app, "/api/v1/admin/tools").await;

        assert_eq!(status, StatusCode::OK, "{body}");
        assert_eq!(body["ytdlp"], json!({ "state": expected, "version": null }));
        assert_eq!(body["ffmpeg"]["state"], "not_found");
        assert!(body["checked_at"].as_i64().unwrap() > 0);
    }
}

#[tokio::test]
async fn storage_adds_up_what_the_server_keeps() {
    let server = MockServer::start().await;
    let folder = tempfile::tempdir().unwrap();
    let at = |path: &str| folder.path().join(path);
    let write = |path: &str, bytes: usize| {
        std::fs::create_dir_all(at(path).parent().unwrap()).unwrap();
        std::fs::write(at(path), vec![0u8; bytes]).unwrap();
    };
    write("modulo.db", 100);
    write("modulo.db-wal", 20);
    write("modulo.db-shm", 3);
    write("audio/youtube/a.opus", 4000);
    write("audio/.incoming/job/b.part", 500);
    write("art/albums/c.jpg", 70);
    std::fs::create_dir_all(at("music")).unwrap();

    let mut state = common::state(&server).await;
    state.overview = Arc::new(Overview::new(
        Places {
            data: folder.path().to_owned(),
            database: at("modulo.db"),
            audio: at("audio"),
            pictures: at("art"),
            // Not made yet, as before anything has streamed.
            streaming: at("streaming"),
            music: Some(at("music")),
        },
        None,
        "ffmpeg".into(),
    ));
    let h = Harness::serving(state, server);
    let track = h.track("In the music folder").await;
    h.rendition(track, "song.flac", 9000).await;

    let (status, body) = h.get("/api/v1/admin/storage", common::ADMIN_TOKEN).await;

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["database_bytes"], 123);
    assert_eq!(body["fetched_bytes"], 4500);
    assert_eq!(body["pictures_bytes"], 70);
    assert_eq!(body["streaming_bytes"], 0);
    assert_eq!(body["music_bytes"], 9000);
    let disks = body["disks"].as_array().unwrap();
    assert_eq!(disks.len(), 2);
    assert_eq!(disks[0]["holds"], "data");
    assert_eq!(disks[1]["holds"], "music");
    let free = disks[0]["free_bytes"].as_u64().unwrap();
    assert!(free <= disks[0]["total_bytes"].as_u64().unwrap());
    assert_eq!(disks[0]["low"], free < modulo_server::admin::LOW_SPACE);

    // What was counted stands for a while, unless a fresh count is asked for.
    write("streaming/d.part", 8);
    let (_, kept) = h.get("/api/v1/admin/storage", common::ADMIN_TOKEN).await;
    assert_eq!(kept["streaming_bytes"], 0);
    let uri = "/api/v1/admin/storage?refresh=true";
    let (_, fresh) = h.get(uri, common::ADMIN_TOKEN).await;
    assert_eq!(fresh["streaming_bytes"], 8);
}
