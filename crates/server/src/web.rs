//! The web app: the Flutter app built for browsers, served from the same
//! address as the API. Signing in there needs no server address, and the
//! browser sends its session cookie with every request, the audio element's
//! included.

use std::convert::Infallible;
use std::path::Path;
use std::sync::Arc;

use axum::Router;
use axum::extract::Request;
use axum::http::HeaderValue;
use axum::http::header::{
    CACHE_CONTROL, CONTENT_SECURITY_POLICY, REFERRER_POLICY, X_CONTENT_TYPE_OPTIONS,
};
use axum::response::{IntoResponse, Response};
use tower::ServiceExt;
use tower_http::services::{ServeDir, ServeFile};

use crate::api;

/// What the app's page may load and from where. Flutter draws with
/// CanvasKit, which is WebAssembly, and sets inline styles. Covers shown to
/// the operating system are `blob:` addresses. Characters outside the app's
/// own font come from Google Fonts, where Flutter looks for them by itself.
const CONTENT_SECURITY_POLICY_VALUE: &str = "default-src 'self'; \
     script-src 'self' 'wasm-unsafe-eval'; \
     style-src 'self' 'unsafe-inline'; \
     img-src 'self' blob: data:; \
     media-src 'self' blob:; \
     font-src 'self' https://fonts.gstatic.com; \
     connect-src 'self' https://fonts.gstatic.com; \
     worker-src 'self' blob:; \
     object-src 'none'; \
     base-uri 'self'; \
     frame-ancestors 'none'";

/// The built web app in `dir`, as `flutter build web` leaves it.
struct WebApp {
    /// Its files, as they are.
    files: ServeDir,
    /// Its pages: any address without a file name extension is one of the
    /// app's own, which only `index.html` knows how to show.
    pages: ServeDir<ServeFile>,
}

/// Serves the web app in `dir` at every address `router` does not answer,
/// apart from the API's own.
///
/// Files are served compressed where a `.br` or `.gz` copy sits beside
/// them. Flutter's file names stay the same from one build to the next, so
/// browsers are told to check each time whether a file has changed, which
/// costs a `304 Not Modified` when it has not.
pub fn serve_app(router: Router, dir: &Path) -> Router {
    let index = ServeFile::new(dir.join("index.html"))
        .precompressed_br()
        .precompressed_gzip();
    let app = Arc::new(WebApp {
        files: ServeDir::new(dir).precompressed_br().precompressed_gzip(),
        pages: ServeDir::new(dir)
            .precompressed_br()
            .precompressed_gzip()
            .fallback(index),
    });
    router.fallback(move |request: Request| {
        let app = Arc::clone(&app);
        async move { app.serve(request).await }
    })
}

impl WebApp {
    async fn serve(&self, request: Request) -> Response {
        let path = request.uri().path();
        if path == "/api" || path.starts_with("/api/") {
            return api::not_found().await.into_response();
        }
        let mut response = if is_page(path) {
            unfailing(self.pages.clone().oneshot(request).await).into_response()
        } else {
            unfailing(self.files.clone().oneshot(request).await).into_response()
        };
        let headers = response.headers_mut();
        headers.insert(CACHE_CONTROL, HeaderValue::from_static("no-cache"));
        headers.insert(X_CONTENT_TYPE_OPTIONS, HeaderValue::from_static("nosniff"));
        headers.insert(REFERRER_POLICY, HeaderValue::from_static("same-origin"));
        headers.insert(
            CONTENT_SECURITY_POLICY,
            HeaderValue::from_static(CONTENT_SECURITY_POLICY_VALUE),
        );
        response
    }
}

/// Whether `path` is one of the app's pages rather than a file: its last
/// part has no extension, as `/` and `/library` have none and
/// `/main.dart.js` has one.
fn is_page(path: &str) -> bool {
    let name = path.rsplit('/').next().unwrap_or_default();
    !name.contains('.')
}

fn unfailing<T>(result: Result<T, Infallible>) -> T {
    match result {
        Ok(value) => value,
        Err(never) => match never {},
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses_without_an_extension_are_pages() {
        assert!(is_page("/"));
        assert!(is_page("/library"));
        assert!(is_page("/albums/2024"));
        assert!(!is_page("/main.dart.js"));
        assert!(!is_page("/canvaskit/canvaskit.wasm"));
        assert!(!is_page("/assets/FontManifest.json"));
    }
}
