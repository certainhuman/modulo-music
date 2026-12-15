//! What each person pins to the sidebar: their favorite songs until they
//! choose, then what they choose, in their order, the same on every device.

use crate::support::{ADMIN_TOKEN, ALBUM, TestApp, mount_album};
use axum::Router;
use axum::http::{Method, StatusCode};
use serde_json::{Value, json};
use wiremock::MockServer;

/// The token of the second person, sam, who is not an administrator: their
/// name, as `TestApp::signed_in` gives it.
const SAM: &str = "sam";

struct Setup {
    app: Router,
    _musicbrainz: MockServer,
}

impl Setup {
    async fn new() -> Self {
        let musicbrainz = MockServer::start().await;
        mount_album(&musicbrainz).await;
        let app = TestApp::on(&musicbrainz)
            .admin()
            .signed_in(SAM)
            .build()
            .await;
        Self {
            app: app.router,
            _musicbrainz: musicbrainz,
        }
    }

    async fn call(
        &self,
        method: Method,
        path: &str,
        token: &str,
        body: Option<Value>,
    ) -> (StatusCode, Value) {
        crate::support::call(
            &self.app,
            Some(token),
            method,
            &format!("/api/v1{path}"),
            body,
        )
        .await
    }

    async fn pins(&self, token: &str) -> Value {
        let (status, body) = self.call(Method::GET, "/me/pins", token, None).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["items"].clone()
    }

    async fn pin(&self, token: &str, pins: Value) -> (StatusCode, Value) {
        self.call(
            Method::PUT,
            "/me/pins",
            token,
            Some(json!({ "items": pins })),
        )
        .await
    }

    /// OK Computer, added from MusicBrainz: its ID and its artist's.
    async fn album(&self) -> (String, String) {
        let (status, album) = self
            .call(
                Method::POST,
                "/catalog/albums",
                ADMIN_TOKEN,
                Some(json!({ "musicbrainz_id": ALBUM })),
            )
            .await;
        assert_eq!(status, StatusCode::OK, "{album}");
        (
            album["id"].as_str().unwrap().to_owned(),
            album["artists"][0]["artist_id"]
                .as_str()
                .unwrap()
                .to_owned(),
        )
    }

    async fn playlist(&self, name: &str) -> String {
        let (status, body) = self
            .call(
                Method::POST,
                "/playlists",
                ADMIN_TOKEN,
                Some(json!({ "name": name })),
            )
            .await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["id"].as_str().unwrap().to_owned()
    }
}

#[tokio::test]
async fn the_favorite_songs_are_pinned_until_someone_chooses() {
    let setup = Setup::new().await;
    assert_eq!(
        setup.pins(ADMIN_TOKEN).await,
        json!([{ "kind": "favorites" }])
    );

    // Unpinning them too leaves nothing, not the favorites again.
    let (status, body) = setup.pin(ADMIN_TOKEN, json!([])).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
    assert_eq!(setup.pins(ADMIN_TOKEN).await, json!([]));
    // Each person's own.
    assert_eq!(setup.pins(SAM).await, json!([{ "kind": "favorites" }]));
}

#[tokio::test]
async fn pins_are_kept_in_the_order_sent_and_the_same_one_once() {
    let setup = Setup::new().await;
    let (album, artist) = setup.album().await;
    let playlist = setup.playlist("Running").await;
    let pins = json!([
        { "kind": "playlist", "id": playlist },
        { "kind": "favorites" },
        { "kind": "album", "id": album },
        { "kind": "artist", "id": artist },
    ]);

    let (status, body) = setup
        .pin(
            ADMIN_TOKEN,
            json!([
                { "kind": "playlist", "id": playlist },
                { "kind": "favorites" },
                { "kind": "album", "id": album },
                { "kind": "playlist", "id": playlist },
                { "kind": "artist", "id": artist },
            ]),
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
    assert_eq!(setup.pins(ADMIN_TOKEN).await, pins);

    // Moved: the whole order is sent again.
    let moved = json!([
        { "kind": "album", "id": album },
        { "kind": "playlist", "id": playlist },
        { "kind": "favorites" },
        { "kind": "artist", "id": artist },
    ]);
    setup.pin(ADMIN_TOKEN, moved.clone()).await;
    assert_eq!(setup.pins(ADMIN_TOKEN).await, moved);
}

#[tokio::test]
async fn what_is_not_on_the_server_cannot_be_pinned() {
    let setup = Setup::new().await;
    let (status, body) = setup
        .pin(
            ADMIN_TOKEN,
            json!([{ "kind": "album", "id": "01a1e33e-0000-7000-8000-000000000000" }]),
        )
        .await;
    assert_eq!(status, StatusCode::NOT_FOUND, "{body}");
    assert_eq!(body["error"]["message"], "no such album");
    // Nothing changed.
    assert_eq!(
        setup.pins(ADMIN_TOKEN).await,
        json!([{ "kind": "favorites" }])
    );

    let (status, _) = setup
        .pin(ADMIN_TOKEN, json!([{ "kind": "shelf", "id": "x" }]))
        .await;
    assert!(status.is_client_error(), "{status}");
}

#[tokio::test]
async fn a_pin_goes_with_what_it_is_of() {
    let setup = Setup::new().await;
    let playlist = setup.playlist("Running").await;
    setup
        .pin(
            ADMIN_TOKEN,
            json!([{ "kind": "favorites" }, { "kind": "playlist", "id": playlist }]),
        )
        .await;

    let (status, body) = setup
        .call(
            Method::DELETE,
            &format!("/playlists/{playlist}"),
            ADMIN_TOKEN,
            None,
        )
        .await;
    assert!(status.is_success(), "{body}");
    assert_eq!(
        setup.pins(ADMIN_TOKEN).await,
        json!([{ "kind": "favorites" }])
    );
}

#[tokio::test]
async fn the_same_one_sent_many_times_is_one_pin() {
    let setup = Setup::new().await;
    let playlist = setup.playlist("Running").await;
    let (status, _) = setup
        .pin(
            ADMIN_TOKEN,
            json!([{ "kind": "favorites" }, { "kind": "playlist", "id": playlist }]),
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    // The same one again and again is one pin.
    let many: Vec<Value> = (0..600)
        .map(|_| json!({ "kind": "playlist", "id": playlist }))
        .collect();
    let (status, _) = setup.pin(ADMIN_TOKEN, json!(many)).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(
        setup.pins(ADMIN_TOKEN).await,
        json!([{ "kind": "playlist", "id": playlist }])
    );
}
