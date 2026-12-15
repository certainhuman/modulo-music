//! Requests to the router, as the apps send them.

use axum::Router;
use axum::body::{Body, Bytes};
use axum::http::{HeaderMap, Method, Request, StatusCode, header};
use http_body_util::BodyExt;
use serde_json::Value;
use tower::ServiceExt;

use super::app::ADMIN_TOKEN;

/// A request from whoever holds `token` (nobody, with `None`), with `body`
/// as JSON if there is one.
pub fn request(
    method: Method,
    uri: &str,
    token: Option<&str>,
    body: Option<Value>,
) -> Request<Body> {
    let mut request = Request::builder().method(method).uri(uri);
    if let Some(token) = token {
        request = request.header(header::AUTHORIZATION, format!("Bearer {token}"));
    }
    match body {
        Some(body) => request
            .header(header::CONTENT_TYPE, "application/json")
            .body(Body::from(body.to_string())),
        None => request.body(Body::empty()),
    }
    .unwrap()
}

/// Sends a request from whoever holds `token` (nobody, with `None`), and
/// reads the answer as [`send`] does.
pub async fn call(
    app: &Router,
    token: Option<&str>,
    method: Method,
    uri: &str,
    body: Option<Value>,
) -> (StatusCode, Value) {
    let (status, _, bytes) = send_raw_as_is(app, request(method, uri, token, body)).await;
    (status, json_or_text(&bytes))
}

/// Sends a request as the administrator from [`super::state`], unless the
/// request already says who it is from.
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

/// Sends a request as [`send_raw`] does, and reads the answer as JSON, or
/// as a string if it is not.
pub async fn send(app: &Router, request: Request<Body>) -> (StatusCode, Value) {
    let (status, _, bytes) = send_raw(app, request).await;
    (status, json_or_text(&bytes))
}

fn json_or_text(bytes: &[u8]) -> Value {
    serde_json::from_slice(bytes)
        .unwrap_or_else(|_| Value::String(String::from_utf8_lossy(bytes).into_owned()))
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

/// The code of an error the API answered with.
pub fn code(body: &Value) -> &str {
    body["error"]["code"].as_str().unwrap_or("<none>")
}
