//! The web app, served from the same address as the API.

use crate::support::send_raw_as_is;
use axum::Router;
use axum::body::{Body, Bytes};
use axum::http::{HeaderMap, Method, Request, StatusCode, header};
use modulo_server::{api, web};
use serde_json::Value;
use wiremock::MockServer;

const INDEX: &str = "<!DOCTYPE html><title>Modulo</title>";
const MAIN: &str = "main();";
const MAIN_GZIPPED: &[u8] = b"\x1f\x8b pretend this is gzip";
const SECRET: &str = "not for the web";

struct Harness {
    app: Router,
    _folder: tempfile::TempDir,
    _server: MockServer,
}

impl Harness {
    /// The API with a web app beside it, in a folder that has a file next to
    /// it that must stay out of reach.
    async fn new() -> Self {
        let server = MockServer::start().await;
        let folder = tempfile::tempdir().unwrap();
        std::fs::write(folder.path().join("secret.txt"), SECRET).unwrap();
        let dir = folder.path().join("web");
        std::fs::create_dir_all(dir.join("canvaskit")).unwrap();
        std::fs::create_dir_all(dir.join("assets")).unwrap();
        std::fs::write(dir.join("index.html"), INDEX).unwrap();
        std::fs::write(dir.join("main.dart.js"), MAIN).unwrap();
        std::fs::write(dir.join("main.dart.js.gz"), MAIN_GZIPPED).unwrap();
        std::fs::write(dir.join("canvaskit/canvaskit.wasm"), b"\0asm").unwrap();
        std::fs::write(dir.join("assets/FontManifest.json"), "[]").unwrap();

        let state = crate::support::state(&server).await;
        Self {
            app: web::serve_app(api::router(state), &dir),
            _folder: folder,
            _server: server,
        }
    }

    async fn request(
        &self,
        method: Method,
        uri: &str,
        headers: &[(header::HeaderName, &str)],
    ) -> (StatusCode, HeaderMap, Bytes) {
        let mut request = Request::builder().method(method).uri(uri);
        for (name, value) in headers {
            request = request.header(name, *value);
        }
        send_raw_as_is(&self.app, request.body(Body::empty()).unwrap()).await
    }

    async fn get(&self, uri: &str) -> (StatusCode, HeaderMap, Bytes) {
        self.request(Method::GET, uri, &[]).await
    }
}

fn error_code(body: &Bytes) -> String {
    let body: Value = serde_json::from_slice(body).unwrap_or(Value::Null);
    body["error"]["code"]
        .as_str()
        .unwrap_or("<none>")
        .to_owned()
}

#[tokio::test]
async fn the_app_is_served_at_the_root() {
    let h = Harness::new().await;
    let (status, headers, body) = h.get("/").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body, INDEX);
    assert!(
        headers[header::CONTENT_TYPE]
            .to_str()
            .unwrap()
            .starts_with("text/html")
    );

    // Its files keep their names from one build to the next, so browsers
    // must check for a newer one each time.
    assert_eq!(headers[header::CACHE_CONTROL], "no-cache");
    assert_eq!(headers[header::X_CONTENT_TYPE_OPTIONS], "nosniff");
    assert_eq!(headers[header::REFERRER_POLICY], "same-origin");
    let policy = headers[header::CONTENT_SECURITY_POLICY].to_str().unwrap();
    assert!(policy.contains("frame-ancestors 'none'"), "{policy}");
    assert!(policy.contains("'wasm-unsafe-eval'"), "{policy}");
}

#[tokio::test]
async fn files_are_served_as_what_they_are() {
    let h = Harness::new().await;
    for (uri, kind) in [
        ("/main.dart.js", "javascript"),
        ("/canvaskit/canvaskit.wasm", "application/wasm"),
        ("/assets/FontManifest.json", "application/json"),
    ] {
        let (status, headers, _) = h.get(uri).await;
        assert_eq!(status, StatusCode::OK, "{uri}");
        let content_type = headers[header::CONTENT_TYPE].to_str().unwrap();
        assert!(content_type.contains(kind), "{uri}: {content_type}");
        assert_eq!(headers[header::CACHE_CONTROL], "no-cache", "{uri}");
    }
}

#[tokio::test]
async fn the_app_shows_its_own_pages() {
    let h = Harness::new().await;
    for uri in ["/library", "/albums/42", "/settings/"] {
        let (status, _, body) = h.get(uri).await;
        assert_eq!(status, StatusCode::OK, "{uri}");
        assert_eq!(body, INDEX, "{uri}");
    }
}

#[tokio::test]
async fn a_missing_file_is_not_found_rather_than_the_page() {
    let h = Harness::new().await;
    for uri in ["/missing.js", "/canvaskit/skwasm.wasm", "/favicon.png"] {
        let (status, _, body) = h.get(uri).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{uri}");
        assert_ne!(body, INDEX, "{uri}");
    }
}

#[tokio::test]
async fn the_api_answers_as_the_api() {
    let h = Harness::new().await;
    for uri in ["/api", "/api/", "/api/v1/nothing-here", "/api/v2/albums"] {
        let (status, headers, body) = h.get(uri).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{uri}");
        assert_eq!(headers[header::CONTENT_TYPE], "application/json", "{uri}");
        assert_eq!(error_code(&body), "not_found", "{uri}");
    }

    let (status, _, body) = h.get("/health").await;
    assert_eq!(status, StatusCode::OK);
    let health: Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(health["status"], "ok");

    // The API is no less guarded for the web app being there.
    let (status, _, body) = h.get("/api/v1/auth/me").await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(error_code(&body), "unauthorized");
}

#[tokio::test]
async fn compressed_copies_go_to_browsers_that_take_them() {
    let h = Harness::new().await;
    let gzip = [(header::ACCEPT_ENCODING, "gzip, deflate, br")];
    let (status, headers, body) = h.request(Method::GET, "/main.dart.js", &gzip).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(headers[header::CONTENT_ENCODING], "gzip");
    assert_eq!(body, MAIN_GZIPPED);
    let content_type = headers[header::CONTENT_TYPE].to_str().unwrap();
    assert!(content_type.contains("javascript"), "{content_type}");

    let (status, headers, body) = h.get("/main.dart.js").await;
    assert_eq!(status, StatusCode::OK);
    assert!(!headers.contains_key(header::CONTENT_ENCODING));
    assert_eq!(body, MAIN);
}

#[tokio::test]
async fn files_beside_the_app_are_out_of_reach() {
    let h = Harness::new().await;
    for uri in [
        "/../secret.txt",
        "/%2e%2e/secret.txt",
        "/assets/../../secret.txt",
        "/..%2fsecret.txt",
        "/..",
    ] {
        let (status, _, body) = h.get(uri).await;
        assert_ne!(body, SECRET, "{uri}");
        assert_ne!(status, StatusCode::INTERNAL_SERVER_ERROR, "{uri}");
    }
}

#[tokio::test]
async fn the_app_can_only_be_read() {
    let h = Harness::new().await;
    for method in [Method::POST, Method::PUT, Method::DELETE] {
        let (status, _, _) = h.request(method.clone(), "/", &[]).await;
        assert_eq!(status, StatusCode::METHOD_NOT_ALLOWED, "{method}");
    }
    let (status, _, body) = h.request(Method::HEAD, "/", &[]).await;
    assert_eq!(status, StatusCode::OK);
    assert!(body.is_empty());
}

#[tokio::test]
async fn an_unchanged_file_is_not_sent_again() {
    let h = Harness::new().await;
    let (_, headers, _) = h.get("/main.dart.js").await;
    let modified = headers[header::LAST_MODIFIED].to_str().unwrap().to_owned();
    let (status, _, body) = h
        .request(
            Method::GET,
            "/main.dart.js",
            &[(header::IF_MODIFIED_SINCE, &modified)],
        )
        .await;
    assert_eq!(status, StatusCode::NOT_MODIFIED);
    assert!(body.is_empty());
}

#[tokio::test]
async fn without_the_web_app_only_the_api_answers() {
    let server = MockServer::start().await;
    let app = api::router(crate::support::state(&server).await);
    for uri in ["/", "/index.html", "/api/v1/nothing-here"] {
        let request = Request::get(uri).body(Body::empty()).unwrap();
        let (status, headers, body) = send_raw_as_is(&app, request).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{uri}");
        assert_eq!(headers[header::CONTENT_TYPE], "application/json", "{uri}");
        assert_eq!(error_code(&body), "not_found", "{uri}");
    }
}
