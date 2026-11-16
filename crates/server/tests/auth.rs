//! Accounts and sign-in, end to end over HTTP with real password hashing.

mod common;

use axum::Router;
use axum::body::Body;
use axum::http::{Method, Request, StatusCode, header};
use common::{MusicFolder, Song, send_raw_as_is};
use modulo_server::{AppState, api};
use serde_json::{Value, json};
use wiremock::MockServer;

const PASSWORD: &str = "correct horse battery";

struct Harness {
    app: Router,
    state: AppState,
    _server: MockServer,
}

impl Harness {
    /// A server as first started, with no accounts.
    async fn new() -> Self {
        let server = MockServer::start().await;
        let state = common::state_without_accounts(&server).await;
        Self {
            app: api::router(state.clone()),
            state,
            _server: server,
        }
    }

    /// Sends a request with exactly the given token, or none.
    async fn call(
        &self,
        method: Method,
        uri: &str,
        token: Option<&str>,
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
        let (status, _, bytes) = send_raw_as_is(&self.app, request).await;
        (
            status,
            serde_json::from_slice(&bytes).unwrap_or(Value::Null),
        )
    }

    async fn get(&self, uri: &str, token: Option<&str>) -> (StatusCode, Value) {
        self.call(Method::GET, uri, token, None).await
    }

    async fn post(&self, uri: &str, token: Option<&str>, body: Value) -> (StatusCode, Value) {
        self.call(Method::POST, uri, token, Some(body)).await
    }

    /// Runs first-time setup and returns the administrator's token.
    async fn set_up(&self) -> String {
        let body = json!({ "username": "admin", "password": PASSWORD });
        let (status, body) = self.post("/api/v1/setup", None, body).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["token"].as_str().unwrap().to_owned()
    }

    async fn sign_in(&self, username: &str, password: &str) -> (StatusCode, Value) {
        let body = json!({ "username": username, "password": password });
        self.post("/api/v1/auth/sign-in", None, body).await
    }

    /// Creates a regular user as the administrator and signs them in.
    async fn add_user(&self, admin: &str, username: &str) -> (String, String) {
        let body = json!({ "username": username, "password": PASSWORD });
        let (status, user) = self.post("/api/v1/users", Some(admin), body).await;
        assert_eq!(status, StatusCode::OK, "{user}");
        let (status, signed_in) = self.sign_in(username, PASSWORD).await;
        assert_eq!(status, StatusCode::OK, "{signed_in}");
        (
            user["id"].as_str().unwrap().to_owned(),
            signed_in["token"].as_str().unwrap().to_owned(),
        )
    }
}

fn code(body: &Value) -> &str {
    body["error"]["code"].as_str().unwrap_or("<none>")
}

#[tokio::test]
async fn a_new_server_asks_to_be_set_up_and_serves_nothing_else() {
    let h = Harness::new().await;

    let (status, body) = h.get("/api/v1/setup", None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body, json!({ "needs_setup": true }));

    let (status, body) = h.get("/api/v1/catalog/albums", None).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(code(&body), "unauthorized");

    // The health check stays open: it is how a client finds the server.
    let (status, _) = h.get("/health", None).await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn setup_creates_one_administrator_and_then_closes() {
    let h = Harness::new().await;

    let body = json!({ "username": "  Admin ", "password": PASSWORD, "device_name": "laptop" });
    let (status, signed_in) = h.post("/api/v1/setup", None, body).await;
    assert_eq!(status, StatusCode::OK, "{signed_in}");
    assert_eq!(signed_in["user"]["username"], "Admin");
    assert_eq!(signed_in["user"]["is_admin"], true);
    let token = signed_in["token"].as_str().unwrap();

    // The token works straight away.
    let (status, me) = h.get("/api/v1/auth/me", Some(token)).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(me, signed_in["user"]);

    // Nobody can run setup a second time and take the server over.
    let (_, status_body) = h.get("/api/v1/setup", None).await;
    assert_eq!(status_body, json!({ "needs_setup": false }));
    let body = json!({ "username": "intruder", "password": PASSWORD });
    let (status, body) = h.post("/api/v1/setup", None, body).await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(code(&body), "already_set_up");
    let (_, users) = h.get("/api/v1/users", Some(token)).await;
    assert_eq!(users["items"].as_array().unwrap().len(), 1);
}

#[tokio::test]
async fn signing_in_needs_the_right_password() {
    let h = Harness::new().await;
    h.set_up().await;

    let (status, signed_in) = h.sign_in("admin", PASSWORD).await;
    assert_eq!(status, StatusCode::OK, "{signed_in}");
    let token = signed_in["token"].as_str().unwrap();
    let (status, _) = h.get("/api/v1/catalog/albums", Some(token)).await;
    assert_eq!(status, StatusCode::OK);

    // Usernames are not case-sensitive, and stray spaces are forgiven.
    let (status, _) = h.sign_in(" ADMIN ", PASSWORD).await;
    assert_eq!(status, StatusCode::OK);

    // A wrong password and an unknown username get the very same answer, so
    // the reply does not reveal which usernames exist.
    let wrong_password = h.sign_in("admin", "correct horse batterz").await;
    let unknown_user = h.sign_in("nobody", PASSWORD).await;
    assert_eq!(wrong_password.0, StatusCode::UNAUTHORIZED);
    assert_eq!(code(&wrong_password.1), "invalid_credentials");
    assert_eq!(wrong_password, unknown_user);
}

#[tokio::test]
async fn requests_need_a_token_that_is_signed_in() {
    let h = Harness::new().await;
    let token = h.set_up().await;

    let missing = Request::get("/api/v1/auth/me").body(Body::empty()).unwrap();
    let (status, headers, _) = send_raw_as_is(&h.app, missing).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(headers[header::WWW_AUTHENTICATE], "Bearer");

    for bad in ["", "nonsense", &token[..63], &format!("{token}0")] {
        let (status, body) = h.get("/api/v1/auth/me", Some(bad)).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{bad:?}");
        assert_eq!(code(&body), "unauthorized");
    }

    // Other ways of presenting the same token are not accepted.
    let basic = Request::get("/api/v1/auth/me")
        .header(header::AUTHORIZATION, format!("Basic {token}"))
        .body(Body::empty())
        .unwrap();
    assert_eq!(
        send_raw_as_is(&h.app, basic).await.0,
        StatusCode::UNAUTHORIZED
    );
    let (status, _) = h.get(&format!("/api/v1/auth/me?token={token}"), None).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn signing_out_ends_that_session_only() {
    let h = Harness::new().await;
    let laptop = h.set_up().await;
    let (_, phone) = h.sign_in("admin", PASSWORD).await;
    let phone = phone["token"].as_str().unwrap();

    let (status, _) = h
        .call(Method::POST, "/api/v1/auth/sign-out", Some(phone), None)
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);

    assert_eq!(
        h.get("/api/v1/auth/me", Some(phone)).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        h.get("/api/v1/auth/me", Some(&laptop)).await.0,
        StatusCode::OK
    );
}

#[tokio::test]
async fn only_administrators_manage_accounts_and_scans() {
    let h = Harness::new().await;
    let admin = h.set_up().await;
    let (_, sam) = h.add_user(&admin, "sam").await;

    // A regular user can use the catalog.
    assert_eq!(
        h.get("/api/v1/catalog/albums", Some(&sam)).await.0,
        StatusCode::OK
    );
    let (_, me) = h.get("/api/v1/auth/me", Some(&sam)).await;
    assert_eq!(me["is_admin"], false);

    // But not manage accounts, or start a scan of the music folder.
    let new_user = json!({ "username": "eve", "password": PASSWORD, "is_admin": true });
    for (method, uri, body) in [
        (Method::GET, "/api/v1/users", None),
        (Method::POST, "/api/v1/users", Some(new_user)),
        (Method::POST, "/api/v1/library/scan", None),
    ] {
        let (status, body) = h.call(method.clone(), uri, Some(&sam), body).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{method} {uri}");
        assert_eq!(code(&body), "forbidden");
    }
    let (_, users) = h.get("/api/v1/users", Some(&admin)).await;
    let names: Vec<&str> = users["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|user| user["username"].as_str().unwrap())
        .collect();
    assert_eq!(names, ["admin", "sam"]);
}

#[tokio::test]
async fn usernames_are_unique_whatever_their_case() {
    let h = Harness::new().await;
    let admin = h.set_up().await;
    h.add_user(&admin, "Sam").await;

    let body = json!({ "username": "sam", "password": PASSWORD });
    let (status, body) = h.post("/api/v1/users", Some(&admin), body).await;

    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(code(&body), "username_taken");
}

#[tokio::test]
async fn weak_or_malformed_credentials_are_refused() {
    let h = Harness::new().await;

    for (username, password) in [("admin", "short"), ("   ", PASSWORD), ("a\nb", PASSWORD)] {
        let body = json!({ "username": username, "password": password });
        let (status, body) = h.post("/api/v1/setup", None, body).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{username:?} {password:?}");
        assert_eq!(code(&body), "bad_request");
    }
    // Nothing was created by the refused attempts.
    let (_, body) = h.get("/api/v1/setup", None).await;
    assert_eq!(body["needs_setup"], true);
}

#[tokio::test]
async fn deleting_an_account_signs_it_out_and_cannot_remove_yourself() {
    let h = Harness::new().await;
    let admin = h.set_up().await;
    let (sam_id, sam) = h.add_user(&admin, "sam").await;
    let (_, me) = h.get("/api/v1/auth/me", Some(&admin)).await;
    let admin_id = me["id"].as_str().unwrap();

    let delete = |id: &str| format!("/api/v1/users/{id}");
    let (status, body) = h
        .call(Method::DELETE, &delete(admin_id), Some(&admin), None)
        .await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(code(&body), "cannot_delete_self");

    let (status, _) = h
        .call(Method::DELETE, &delete(&sam_id), Some(&admin), None)
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(
        h.get("/api/v1/auth/me", Some(&sam)).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(h.sign_in("sam", PASSWORD).await.0, StatusCode::UNAUTHORIZED);

    let (status, _) = h
        .call(Method::DELETE, &delete(&sam_id), Some(&admin), None)
        .await;
    assert_eq!(status, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn changing_a_password_signs_out_every_other_device() {
    let h = Harness::new().await;
    let laptop = h.set_up().await;
    let (_, phone) = h.sign_in("admin", PASSWORD).await;
    let phone = phone["token"].as_str().unwrap();
    let new_password = "a much better password";

    let wrong = json!({ "current_password": "not it at all", "new_password": new_password });
    let (status, body) = h.post("/api/v1/auth/password", Some(&laptop), wrong).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(code(&body), "invalid_credentials");

    let weak = json!({ "current_password": PASSWORD, "new_password": "short" });
    let (status, _) = h.post("/api/v1/auth/password", Some(&laptop), weak).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);

    let change = json!({ "current_password": PASSWORD, "new_password": new_password });
    let (status, _) = h.post("/api/v1/auth/password", Some(&laptop), change).await;
    assert_eq!(status, StatusCode::NO_CONTENT);

    assert_eq!(
        h.get("/api/v1/auth/me", Some(&laptop)).await.0,
        StatusCode::OK
    );
    assert_eq!(
        h.get("/api/v1/auth/me", Some(phone)).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        h.sign_in("admin", PASSWORD).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(h.sign_in("admin", new_password).await.0, StatusCode::OK);
}

#[tokio::test]
async fn neither_passwords_nor_tokens_are_stored_readably() {
    let h = Harness::new().await;
    let token = h.set_up().await;

    let stored_password: String = sqlx::query_scalar("SELECT password_hash FROM account")
        .fetch_one(&h.state.db)
        .await
        .unwrap();
    assert!(
        stored_password.starts_with("$argon2id$"),
        "{stored_password}"
    );
    assert!(!stored_password.contains(PASSWORD));

    let stored_token: Vec<u8> = sqlx::query_scalar("SELECT token_hash FROM session")
        .fetch_one(&h.state.db)
        .await
        .unwrap();
    assert_eq!(stored_token.len(), 32);
    assert_ne!(stored_token, token.as_bytes());
    assert!(!String::from_utf8_lossy(&stored_token).contains(&token));
}

#[tokio::test]
async fn audio_is_only_streamed_to_signed_in_users() {
    let server = MockServer::start().await;
    let folder = MusicFolder::new();
    folder.write_song(
        "song.wav",
        Song {
            title: Some("Song"),
            artist: Some("Someone"),
            album: Some("Record"),
            track: Some(1),
            ..Song::default()
        },
    );
    let state = common::state_with_music(&server, &folder).await;
    state.local.as_ref().unwrap().scan().await.unwrap();
    let app = api::router(state);
    let (_, albums) = common::get(&app, "/api/v1/catalog/albums").await;
    let album_id = albums["items"][0]["id"].as_str().unwrap();
    let (_, album) = common::get(&app, &format!("/api/v1/catalog/albums/{album_id}")).await;
    let stream = format!(
        "/api/v1/catalog/tracks/{}/stream",
        album["tracks"][0]["id"].as_str().unwrap()
    );

    let anonymous = Request::get(&stream).body(Body::empty()).unwrap();
    let (status, _, body) = send_raw_as_is(&app, anonymous).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert!(!body.starts_with(b"RIFF"));

    let signed_in = Request::get(&stream).body(Body::empty()).unwrap();
    let (status, _, body) = common::send_raw(&app, signed_in).await;
    assert_eq!(status, StatusCode::OK);
    assert!(body.starts_with(b"RIFF"));
}
