//! Sending songs, albums and playlists to others on the server.

mod common;

use std::collections::HashMap;

use axum::Router;
use axum::body::Body;
use axum::http::{Method, Request, StatusCode, header};
use common::{ADMIN_TOKEN, ALBUM, mount_album, send};
use modulo_server::{AppState, api, auth};
use serde_json::{Value, json};
use uuid::Uuid;
use wiremock::MockServer;

struct Setup {
    app: Router,
    state: AppState,
    album: String,
    tracks: Vec<String>,
    /// The administrator's playlist "Mix", holding the album's first track.
    mix: String,
    ids: HashMap<&'static str, Uuid>,
    _musicbrainz: MockServer,
}

/// The administrator, with an album in the catalog and a playlist; sam,
/// kim and lee are three others, each signed in with their name as token.
async fn setup() -> Setup {
    let musicbrainz = MockServer::start().await;
    mount_album(&musicbrainz).await;
    let state: AppState = common::state(&musicbrainz).await;
    let mut ids = HashMap::new();
    for name in ["sam", "kim", "lee"] {
        let user = auth::store::create_user(&state.db, name, "!", false)
            .await
            .unwrap();
        auth::store::create_session(&state.db, user.id, &auth::hash_token(name), "x")
            .await
            .unwrap();
        ids.insert(name, user.id);
    }
    let admin: Uuid = sqlx::query_scalar("SELECT id FROM account WHERE username = 'admin'")
        .fetch_one(&state.db)
        .await
        .unwrap();
    ids.insert("admin", admin);
    let mut setup = Setup {
        app: api::router(state.clone()),
        state,
        album: String::new(),
        tracks: Vec::new(),
        mix: String::new(),
        ids,
        _musicbrainz: musicbrainz,
    };
    let (_, album) = setup
        .call(
            ADMIN_TOKEN,
            Method::POST,
            "/api/v1/catalog/albums",
            Some(json!({ "musicbrainz_id": ALBUM })),
        )
        .await;
    setup.album = album["id"].as_str().unwrap().to_owned();
    setup.tracks = album["tracks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|track| track["id"].as_str().unwrap().to_owned())
        .collect();
    let (_, mix) = setup
        .call(
            ADMIN_TOKEN,
            Method::POST,
            "/api/v1/playlists",
            Some(json!({ "name": "Mix" })),
        )
        .await;
    setup.mix = mix["id"].as_str().unwrap().to_owned();
    let first = setup.tracks[0].clone();
    setup
        .call(
            ADMIN_TOKEN,
            Method::POST,
            &format!("/api/v1/playlists/{}/tracks", setup.mix),
            Some(json!({ "track_id": first })),
        )
        .await;
    setup
}

impl Setup {
    async fn call(
        &self,
        token: &str,
        method: Method,
        uri: &str,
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
        send(&self.app, request).await
    }

    /// Sends the `kind` with `id`, as the holder of `token`, to `to`.
    async fn send(&self, token: &str, to: &[&str], kind: &str, id: &str) -> (StatusCode, Value) {
        let to: Vec<Value> = to
            .iter()
            .map(|name| {
                self.ids
                    .get(name)
                    .map_or_else(|| json!(Uuid::now_v7()), |id| json!(id))
            })
            .collect();
        self.call(
            token,
            Method::POST,
            "/api/v1/sends",
            Some(json!({ "to": to, "kind": kind, "id": id })),
        )
        .await
    }

    async fn received(&self, token: &str) -> Vec<Value> {
        let (status, body) = self.call(token, Method::GET, "/api/v1/sends", None).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["items"].as_array().unwrap().clone()
    }
}

#[tokio::test]
async fn songs_albums_and_playlists_reach_whom_they_are_sent_to() {
    let s = setup().await;
    let track = s.tracks[1].clone();
    assert_eq!(
        s.send(ADMIN_TOKEN, &["sam"], "track", &track).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.send(ADMIN_TOKEN, &["sam", "kim"], "album", &s.album)
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.send(ADMIN_TOKEN, &["sam"], "playlist", &s.mix).await.0,
        StatusCode::NO_CONTENT
    );

    // The newest first, each saying who sent it and what it is.
    let sent = s.received("sam").await;
    let kinds: Vec<&str> = sent
        .iter()
        .map(|send| send["kind"].as_str().unwrap())
        .collect();
    assert_eq!(kinds, ["playlist", "album", "track"]);
    for send in &sent {
        assert_eq!(send["from"]["username"], "admin");
        assert_eq!(send["seen"], false);
        assert!(send["sent_at"].as_i64().unwrap() > 0);
    }
    assert_eq!(sent[0]["playlist"]["name"], "Mix");
    assert_eq!(sent[0]["playlist"]["owner"], "admin");
    assert_eq!(sent[1]["album"]["id"], s.album.as_str());
    assert!(sent[1]["album"]["title"].is_string());
    assert_eq!(sent[2]["track"]["id"], track.as_str());
    assert_eq!(sent[2]["track"]["album"]["id"], s.album.as_str());

    assert_eq!(s.received("kim").await.len(), 1);
    assert!(s.received("lee").await.is_empty());
    assert!(s.received(ADMIN_TOKEN).await.is_empty());
}

#[tokio::test]
async fn a_playlist_sent_is_shared_and_one_shared_to_change_stays_so() {
    let s = setup().await;
    let (status, _) = s
        .call(
            ADMIN_TOKEN,
            Method::PUT,
            &format!("/api/v1/playlists/{}/shares/{}", s.mix, s.ids["kim"]),
            Some(json!({ "can_edit": true })),
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    s.send(ADMIN_TOKEN, &["sam", "kim"], "playlist", &s.mix)
        .await;

    let (_, sams) = s.call("sam", Method::GET, "/api/v1/playlists", None).await;
    let mix = &sams["items"][0];
    assert_eq!(mix["name"], "Mix");
    assert_eq!(mix["can_edit"], false);
    let (_, kims) = s.call("kim", Method::GET, "/api/v1/playlists", None).await;
    assert_eq!(kims["items"][0]["can_edit"], true);

    // No longer shared, it is no longer shown.
    s.call(
        ADMIN_TOKEN,
        Method::DELETE,
        &format!("/api/v1/playlists/{}/shares/{}", s.mix, s.ids["sam"]),
        None,
    )
    .await;
    assert!(s.received("sam").await.is_empty());
}

#[tokio::test]
async fn what_cannot_be_sent_is_refused() {
    let s = setup().await;
    let album = s.album.clone();
    assert_eq!(
        s.send(ADMIN_TOKEN, &[], "album", &album).await.0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        s.send(ADMIN_TOKEN, &["admin"], "album", &album).await.0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        s.send(ADMIN_TOKEN, &["nobody"], "album", &album).await.0,
        StatusCode::NOT_FOUND
    );
    sqlx::query("UPDATE account SET disabled = 1 WHERE username = 'lee'")
        .execute(&s.state.db)
        .await
        .unwrap();
    assert_eq!(
        s.send(ADMIN_TOKEN, &["lee"], "album", &album).await.0,
        StatusCode::NOT_FOUND
    );
    let nothing = Uuid::now_v7().to_string();
    for kind in ["track", "album", "playlist"] {
        assert_eq!(
            s.send(ADMIN_TOKEN, &["sam"], kind, &nothing).await.0,
            StatusCode::NOT_FOUND,
            "{kind}"
        );
    }
    assert_eq!(
        s.send(ADMIN_TOKEN, &["sam"], "film", &album).await.0,
        StatusCode::UNPROCESSABLE_ENTITY
    );
    // Only its owner sends a playlist.
    s.send(ADMIN_TOKEN, &["sam"], "playlist", &s.mix).await;
    let (status, _) = s.send("sam", &["kim"], "playlist", &s.mix).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    // Nothing went anywhere.
    assert!(s.received("kim").await.is_empty());
}

#[tokio::test]
async fn only_the_recipient_opens_or_puts_away_what_was_sent() {
    let s = setup().await;
    s.send(ADMIN_TOKEN, &["sam"], "album", &s.album).await;
    let id = s.received("sam").await[0]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let seen = format!("/api/v1/sends/{id}/seen");
    let one = format!("/api/v1/sends/{id}");

    assert_eq!(
        s.call("kim", Method::POST, &seen, None).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        s.call(ADMIN_TOKEN, Method::DELETE, &one, None).await.0,
        StatusCode::NOT_FOUND
    );

    assert_eq!(
        s.call("sam", Method::POST, &seen, None).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(s.received("sam").await[0]["seen"], true);
    assert_eq!(
        s.call("sam", Method::DELETE, &one, None).await.0,
        StatusCode::NO_CONTENT
    );
    assert!(s.received("sam").await.is_empty());
    assert_eq!(
        s.call("sam", Method::DELETE, &one, None).await.0,
        StatusCode::NOT_FOUND
    );
}
