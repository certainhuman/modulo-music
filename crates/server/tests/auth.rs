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

// --- Web browsers, signed in by cookie --------------------------------------

/// What the web app sends with every request.
const CLIENT: (&str, &str) = ("x-modulo-client", "web");

/// Sends a request as a browser would: with the given headers, and a JSON
/// body if there is one.
async fn browser(
    h: &Harness,
    method: Method,
    uri: &str,
    headers: &[(&str, &str)],
    body: Option<Value>,
) -> (StatusCode, axum::http::HeaderMap, Value) {
    let mut request = Request::builder().method(method).uri(uri);
    for (name, value) in headers {
        request = request.header(*name, *value);
    }
    let request = match body {
        Some(body) => request
            .header(header::CONTENT_TYPE, "application/json")
            .body(Body::from(body.to_string())),
        None => request.body(Body::empty()),
    }
    .unwrap();
    let (status, headers, bytes) = send_raw_as_is(&h.app, request).await;
    let body = serde_json::from_slice(&bytes).unwrap_or(Value::Null);
    (status, headers, body)
}

/// The `Set-Cookie` the server answered with, which must be the only one.
fn set_cookie(headers: &axum::http::HeaderMap) -> &str {
    let mut all = headers.get_all(header::SET_COOKIE).iter();
    let cookie = all.next().expect("a Set-Cookie header").to_str().unwrap();
    assert!(all.next().is_none(), "more than one Set-Cookie");
    cookie
}

/// The `Cookie` header a browser sends back after being given `set_cookie`.
fn cookie_from(set_cookie: &str) -> String {
    set_cookie.split(';').next().unwrap().to_owned()
}

/// Signs a browser in by cookie and returns the `Cookie` it sends back.
async fn browser_sign_in(h: &Harness) -> String {
    let body = json!({ "username": "admin", "password": PASSWORD, "cookie": true });
    let (status, headers, body) = browser(
        h,
        Method::POST,
        "/api/v1/auth/sign-in",
        &[CLIENT],
        Some(body),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    cookie_from(set_cookie(&headers))
}

/// A fresh token for the administrator, signed in as an app would.
async fn app_token(h: &Harness) -> String {
    let (status, signed_in) = h.sign_in("admin", PASSWORD).await;
    assert_eq!(status, StatusCode::OK, "{signed_in}");
    signed_in["token"].as_str().unwrap().to_owned()
}

#[tokio::test]
async fn a_browser_is_signed_in_with_a_cookie_its_pages_cannot_read() {
    let h = Harness::new().await;
    h.set_up().await;

    let body = json!({ "username": "admin", "password": PASSWORD, "cookie": true });
    let (status, headers, signed_in) = browser(
        &h,
        Method::POST,
        "/api/v1/auth/sign-in",
        &[CLIENT, ("origin", "http://192.168.1.10:4650")],
        Some(body),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{signed_in}");
    assert_eq!(signed_in["user"]["username"], "admin");
    // The token is in the cookie alone, out of reach of the page's scripts.
    assert!(signed_in.get("token").is_none(), "{signed_in}");

    let cookie = set_cookie(&headers);
    let (value, attributes) = cookie.split_once(';').unwrap();
    let token = value.strip_prefix("modulo_session=").unwrap();
    assert_eq!(token.len(), 64, "{cookie}");
    let attributes: Vec<&str> = attributes.split(';').map(str::trim).collect();
    for wanted in ["Path=/", "HttpOnly", "SameSite=Strict", "Max-Age=34560000"] {
        assert!(attributes.contains(&wanted), "{wanted} in {cookie}");
    }
    // The page was not served over HTTPS, so neither is the cookie.
    assert!(!attributes.contains(&"Secure"), "{cookie}");

    // The cookie signs in whatever the browser asks for.
    let sent = [("cookie", value)];
    let (status, _, me) = browser(&h, Method::GET, "/api/v1/auth/me", &sent, None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(me, signed_in["user"]);
    let (status, _, _) = browser(&h, Method::GET, "/api/v1/catalog/albums", &sent, None).await;
    assert_eq!(status, StatusCode::OK);

    // Its token is an ordinary session's.
    assert_eq!(
        h.get("/api/v1/auth/me", Some(token)).await.0,
        StatusCode::OK
    );
}

#[tokio::test]
async fn the_cookie_is_renewed_each_time_the_web_app_starts() {
    let h = Harness::new().await;
    h.set_up().await;
    let cookie = browser_sign_in(&h).await;

    let sent = [
        ("cookie", cookie.as_str()),
        ("referer", "http://music.lan/"),
    ];
    let (status, headers, _) = browser(&h, Method::GET, "/api/v1/auth/me", &sent, None).await;
    assert_eq!(status, StatusCode::OK);
    let renewed = set_cookie(&headers);
    assert_eq!(cookie_from(renewed), cookie);
    assert!(renewed.contains("Max-Age=34560000"), "{renewed}");
    assert!(!renewed.contains("Secure"), "{renewed}");

    // Apps signed in by token have no cookie to renew.
    let bearer = format!("Bearer {}", app_token(&h).await);
    let (status, headers, _) = browser(
        &h,
        Method::GET,
        "/api/v1/auth/me",
        &[("authorization", &bearer)],
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert!(!headers.contains_key(header::SET_COOKIE));
}

#[tokio::test]
async fn pages_served_over_https_get_a_cookie_kept_to_https() {
    let h = Harness::new().await;
    h.set_up().await;
    let body = json!({ "username": "admin", "password": PASSWORD, "cookie": true });
    let (status, headers, _) = browser(
        &h,
        Method::POST,
        "/api/v1/auth/sign-in",
        &[CLIENT, ("origin", "https://music.example.org")],
        Some(body),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let cookie = set_cookie(&headers);
    assert!(cookie.ends_with("; Secure"), "{cookie}");

    // Reading from the same site carries no Origin, but it names the page.
    let sent = cookie_from(cookie);
    let (_, headers, _) = browser(
        &h,
        Method::GET,
        "/api/v1/auth/me",
        &[("cookie", &sent), ("referer", "https://music.example.org/")],
        None,
    )
    .await;
    let renewed = set_cookie(&headers);
    assert!(renewed.ends_with("; Secure"), "{renewed}");
}

#[tokio::test]
async fn setting_up_can_sign_the_browser_in() {
    let h = Harness::new().await;
    let body = json!({ "username": "admin", "password": PASSWORD, "cookie": true });
    let (status, headers, signed_in) =
        browser(&h, Method::POST, "/api/v1/setup", &[CLIENT], Some(body)).await;
    assert_eq!(status, StatusCode::OK, "{signed_in}");
    assert!(signed_in.get("token").is_none(), "{signed_in}");
    assert_eq!(signed_in["user"]["is_admin"], true);
    let cookie = cookie_from(set_cookie(&headers));
    let sent = [("cookie", cookie.as_str())];
    let (status, _, _) = browser(&h, Method::GET, "/api/v1/users", &sent, None).await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn only_the_web_app_itself_gets_or_uses_a_cookie_for_changes() {
    let h = Harness::new().await;
    h.set_up().await;

    // Another site's page cannot add the header, so it cannot sign a
    // visitor's browser in...
    let body = json!({ "username": "admin", "password": PASSWORD, "cookie": true });
    let (status, headers, refused) = browser(
        &h,
        Method::POST,
        "/api/v1/auth/sign-in",
        &[],
        Some(body.clone()),
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(code(&refused), "client_header_required");
    assert!(!headers.contains_key(header::SET_COOKIE));

    // ...nor change anything with the cookie a browser already has.
    let cookie = browser_sign_in(&h).await;
    let playlist = json!({ "name": "Planted" });
    let (status, _, refused) = browser(
        &h,
        Method::POST,
        "/api/v1/playlists",
        &[("cookie", &cookie)],
        Some(playlist.clone()),
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(code(&refused), "client_header_required");
    let (status, _, _) = browser(
        &h,
        Method::POST,
        "/api/v1/auth/sign-out",
        &[("cookie", &cookie)],
        None,
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN);

    let (status, _, made) = browser(
        &h,
        Method::POST,
        "/api/v1/playlists",
        &[("cookie", &cookie), CLIENT],
        Some(playlist),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{made}");
    assert_eq!(made["name"], "Planted");

    // Apps signed in by token need no such header.
    let token = app_token(&h).await;
    let (status, _) = h
        .post("/api/v1/playlists", Some(&token), json!({ "name": "Mine" }))
        .await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn setting_up_a_browser_needs_the_web_app_s_header_too() {
    let h = Harness::new().await;
    let body = json!({ "username": "admin", "password": PASSWORD, "cookie": true });
    let (status, _, refused) = browser(&h, Method::POST, "/api/v1/setup", &[], Some(body)).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(code(&refused), "client_header_required");
    // Nothing was set up.
    let (_, setup) = h.get("/api/v1/setup", None).await;
    assert_eq!(setup, json!({ "needs_setup": true }));
}

#[tokio::test]
async fn signing_a_browser_out_has_it_forget_the_cookie() {
    let h = Harness::new().await;
    h.set_up().await;
    let cookie = browser_sign_in(&h).await;
    let sent = [("cookie", cookie.as_str()), CLIENT];

    let (status, headers, _) =
        browser(&h, Method::POST, "/api/v1/auth/sign-out", &sent, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let forget = set_cookie(&headers);
    assert!(forget.starts_with("modulo_session=;"), "{forget}");
    assert!(forget.contains("Max-Age=0"), "{forget}");

    // The session is over, cookie or no cookie.
    let (status, _, _) = browser(&h, Method::GET, "/api/v1/auth/me", &sent, None).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);

    // Apps signing out by token are not sent a cookie.
    let token = app_token(&h).await;
    let bearer = format!("Bearer {token}");
    let (status, headers, _) = browser(
        &h,
        Method::POST,
        "/api/v1/auth/sign-out",
        &[("authorization", &bearer)],
        None,
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert!(!headers.contains_key(header::SET_COOKIE));
}

#[tokio::test]
async fn only_a_live_session_s_cookie_signs_in() {
    let h = Harness::new().await;
    let token = h.set_up().await;
    let cookie = browser_sign_in(&h).await;

    for sent in [
        "modulo_session=nonsense".to_owned(),
        "modulo_session=".to_owned(),
        format!("other_session={token}"),
        format!("modulo_session={}", &token[..63]),
    ] {
        let (status, _, body) = browser(
            &h,
            Method::GET,
            "/api/v1/auth/me",
            &[("cookie", &sent)],
            None,
        )
        .await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{sent}");
        assert_eq!(code(&body), "unauthorized", "{sent}");
    }

    // Among other cookies, it is found.
    let among = format!("theme=dark; {cookie}; lang=en");
    let (status, _, _) = browser(
        &h,
        Method::GET,
        "/api/v1/auth/me",
        &[("cookie", &among)],
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK);

    // A bearer token is taken over the cookie, even a token that is wrong.
    let (status, _, _) = browser(
        &h,
        Method::GET,
        "/api/v1/auth/me",
        &[("cookie", &cookie), ("authorization", "Bearer nonsense")],
        None,
    )
    .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn audio_streams_to_a_browser_signed_in_by_cookie() {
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

    // An audio element sends the cookie and, to seek, a range, but never a
    // header of the app's own.
    let cookie = format!("modulo_session={}", common::ADMIN_TOKEN);
    let request = Request::get(&stream)
        .header(header::COOKIE, cookie)
        .header(header::RANGE, "bytes=0-3")
        .body(Body::empty())
        .unwrap();
    let (status, headers, body) = send_raw_as_is(&app, request).await;
    assert_eq!(status, StatusCode::PARTIAL_CONTENT);
    assert_eq!(&body[..], b"RIFF");
    let range = headers[header::CONTENT_RANGE].to_str().unwrap();
    assert!(range.starts_with("bytes 0-3/"), "{range}");
}
