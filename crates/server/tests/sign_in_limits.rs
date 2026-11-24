//! Slowing down password guessing, end to end over HTTP.

mod common;

use std::sync::Arc;
use std::time::Duration;

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use common::send_raw_as_is;
use modulo_server::auth::limit::FREE_PER_ACCOUNT;
use modulo_server::proxy::TrustedProxies;
use modulo_server::{AppState, api};
use serde_json::{Value, json};
use wiremock::MockServer;

const PASSWORD: &str = "correct horse battery";

struct Server {
    app: Router,
    _musicbrainz: MockServer,
}

/// A server with an administrator, "admin", whose password is [`PASSWORD`].
/// Tests hand requests straight to it, so every request seems to come from
/// the same unknown address unless `trust` lets `X-Forwarded-For` say
/// otherwise.
async fn server(trust: Option<&str>) -> (Server, String) {
    let musicbrainz = MockServer::start().await;
    let mut state: AppState = common::state_without_accounts(&musicbrainz).await;
    if let Some(trust) = trust {
        state.trusted_proxies = Arc::new(TrustedProxies::parse(trust).unwrap());
    }
    let server = Server {
        app: api::router(state),
        _musicbrainz: musicbrainz,
    };
    let (status, body) = server
        .post(
            "/api/v1/setup",
            None,
            None,
            json!({ "username": "admin", "password": PASSWORD }),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let token = body["token"].as_str().unwrap().to_owned();
    (server, token)
}

impl Server {
    /// Returns the status, the `Retry-After` header and the body.
    async fn send(
        &self,
        uri: &str,
        token: Option<&str>,
        forwarded_for: Option<&str>,
        body: Value,
    ) -> (StatusCode, Option<String>, Value) {
        let mut request = Request::post(uri).header(header::CONTENT_TYPE, "application/json");
        if let Some(token) = token {
            request = request.header(header::AUTHORIZATION, format!("Bearer {token}"));
        }
        if let Some(forwarded_for) = forwarded_for {
            request = request.header("x-forwarded-for", forwarded_for);
        }
        let request = request.body(Body::from(body.to_string())).unwrap();
        let (status, headers, bytes) = send_raw_as_is(&self.app, request).await;
        let retry_after = headers
            .get(header::RETRY_AFTER)
            .map(|value| value.to_str().unwrap().to_owned());
        (
            status,
            retry_after,
            serde_json::from_slice(&bytes).unwrap_or(Value::Null),
        )
    }

    async fn post(
        &self,
        uri: &str,
        token: Option<&str>,
        forwarded_for: Option<&str>,
        body: Value,
    ) -> (StatusCode, Value) {
        let (status, _, body) = self.send(uri, token, forwarded_for, body).await;
        (status, body)
    }

    async fn sign_in(
        &self,
        password: &str,
        from: Option<&str>,
    ) -> (StatusCode, Option<String>, Value) {
        self.send(
            "/api/v1/auth/sign-in",
            None,
            from,
            json!({ "username": "admin", "password": password }),
        )
        .await
    }
}

fn code(body: &Value) -> &str {
    body["error"]["code"].as_str().unwrap_or("<none>")
}

#[tokio::test]
async fn after_a_few_wrong_passwords_even_the_right_one_must_wait() {
    let (server, _) = server(None).await;
    for _ in 0..FREE_PER_ACCOUNT {
        let (status, _, body) = server.sign_in("wrong password", None).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{body}");
    }

    let (status, retry_after, body) = server.sign_in(PASSWORD, None).await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS, "{body}");
    assert_eq!(code(&body), "too_many_attempts");
    assert_eq!(retry_after.as_deref(), Some("1"));
    assert_eq!(
        body["error"]["message"],
        "too many attempts; try again in 1 second"
    );

    tokio::time::sleep(Duration::from_millis(1100)).await;
    let (status, _, body) = server.sign_in(PASSWORD, None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn wrong_passwords_sent_all_at_once_are_not_all_checked() {
    let (server, _) = server(None).await;
    let server = Arc::new(server);
    let guesses = (0..40).map(|n| {
        let server = Arc::clone(&server);
        tokio::spawn(async move { server.sign_in(&format!("guess number {n}"), None).await.0 })
    });

    let mut checked = 0;
    for guess in guesses {
        match guess.await.unwrap() {
            StatusCode::UNAUTHORIZED => checked += 1,
            status => assert_eq!(status, StatusCode::TOO_MANY_REQUESTS),
        }
    }

    assert_eq!(checked, FREE_PER_ACCOUNT);
}

#[tokio::test]
async fn unknown_usernames_count_too() {
    let (server, _) = server(None).await;
    for _ in 0..FREE_PER_ACCOUNT {
        server
            .send(
                "/api/v1/auth/sign-in",
                None,
                None,
                json!({ "username": "nobody", "password": "whatever1" }),
            )
            .await;
    }
    let (status, _, _) = server
        .send(
            "/api/v1/auth/sign-in",
            None,
            None,
            json!({ "username": "nobody", "password": "whatever1" }),
        )
        .await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS);
}

#[tokio::test]
async fn behind_a_trusted_proxy_each_client_is_counted_apart() {
    // In these tests the connection seems to come from "::".
    let (server, _) = server(Some("::")).await;
    for _ in 0..FREE_PER_ACCOUNT {
        server.sign_in("wrong password", Some("198.51.100.1")).await;
    }
    let (status, _, _) = server.sign_in(PASSWORD, Some("198.51.100.1")).await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS);

    let (status, _, body) = server.sign_in(PASSWORD, Some("198.51.100.2")).await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

#[tokio::test]
async fn without_a_trusted_proxy_the_header_changes_nothing() {
    let (server, _) = server(None).await;
    for n in 0..FREE_PER_ACCOUNT {
        let forged = format!("198.51.100.{n}");
        server.sign_in("wrong password", Some(&forged)).await;
    }
    let (status, _, _) = server.sign_in(PASSWORD, Some("198.51.100.200")).await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS);
}

#[tokio::test]
async fn a_signed_in_device_cannot_guess_its_own_password_quickly_either() {
    let (server, token) = server(None).await;
    let change = |current: &'static str| json!({ "current_password": current, "new_password": "something else entirely" });
    for _ in 0..FREE_PER_ACCOUNT {
        let (status, body) = server
            .post(
                "/api/v1/auth/password",
                Some(&token),
                None,
                change("wrong password"),
            )
            .await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{body}");
        assert_eq!(code(&body), "invalid_credentials");
    }

    let (status, body) = server
        .post(
            "/api/v1/auth/password",
            Some(&token),
            None,
            change(PASSWORD),
        )
        .await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS, "{body}");
    // The same count stands in the way of signing in.
    let (status, _, _) = server.sign_in(PASSWORD, None).await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS);
}

#[tokio::test]
async fn over_a_real_connection_the_connecting_address_is_known() {
    // Only a connection from 127.0.0.1 is believed about whom it passes on,
    // so this passes only if the server sees where connections come from.
    let musicbrainz = MockServer::start().await;
    let mut state: AppState = common::state_without_accounts(&musicbrainz).await;
    state.trusted_proxies = Arc::new(TrustedProxies::parse("127.0.0.1").unwrap());
    let app = api::router(state).into_make_service_with_connect_info::<std::net::SocketAddr>();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });

    let client = reqwest::Client::new();
    let base = format!("http://{address}/api/v1");
    let credentials = |password: &str| json!({ "username": "admin", "password": password });
    let response = client
        .post(format!("{base}/setup"))
        .json(&credentials(PASSWORD))
        .send()
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);

    let sign_in = |password: &'static str, from: &'static str| {
        client
            .post(format!("{base}/auth/sign-in"))
            .header("x-forwarded-for", from)
            .json(&credentials(password))
            .send()
    };
    for _ in 0..FREE_PER_ACCOUNT {
        sign_in("wrong password", "198.51.100.1").await.unwrap();
    }
    let limited = sign_in(PASSWORD, "198.51.100.1").await.unwrap();
    assert_eq!(limited.status(), StatusCode::TOO_MANY_REQUESTS);
    let elsewhere = sign_in(PASSWORD, "198.51.100.2").await.unwrap();
    assert_eq!(elsewhere.status(), StatusCode::OK);
}
