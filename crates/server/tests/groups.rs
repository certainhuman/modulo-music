//! Collections: groups of albums and playlists, shared with others on the
//! server.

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
    /// The album every collection here can hold.
    album: String,
    /// The administrator's playlist "Mix", holding the album's first track.
    mix: String,
    ids: HashMap<&'static str, Uuid>,
    _musicbrainz: MockServer,
}

/// The administrator, and sam, kim and lee, each signed in with their name
/// as token.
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
    let app = api::router(state);
    let mut setup = Setup {
        app,
        album: String::new(),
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
    let first = album["tracks"][0]["id"].as_str().unwrap().to_owned();
    setup.mix = setup.playlist(ADMIN_TOKEN, "Mix").await;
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

    async fn playlist(&self, token: &str, name: &str) -> String {
        let (status, made) = self
            .call(
                token,
                Method::POST,
                "/api/v1/playlists",
                Some(json!({ "name": name })),
            )
            .await;
        assert!(status.is_success(), "{made}");
        made["id"].as_str().unwrap().to_owned()
    }

    /// Makes a collection; returns its ID.
    async fn collection(&self, token: &str, name: &str) -> String {
        let (status, made) = self
            .call(
                token,
                Method::POST,
                "/api/v1/collections",
                Some(json!({ "name": name })),
            )
            .await;
        assert_eq!(status, StatusCode::OK, "{made}");
        made["id"].as_str().unwrap().to_owned()
    }

    async fn add(&self, token: &str, collection: &str, item: Value) -> (StatusCode, Value) {
        self.call(
            token,
            Method::POST,
            &format!("/api/v1/collections/{collection}/items"),
            Some(item),
        )
        .await
    }

    async fn everyone(&self, collection: &str, level: &str) {
        let (status, body) = self
            .call(
                ADMIN_TOKEN,
                Method::PATCH,
                &format!("/api/v1/collections/{collection}"),
                Some(json!({ "everyone": level })),
            )
            .await;
        assert_eq!(status, StatusCode::OK, "{body}");
    }

    async fn share(&self, token: &str, collection: &str, with: &str, level: &str) -> StatusCode {
        self.call(
            token,
            Method::PUT,
            &format!("/api/v1/collections/{collection}/shares/{}", self.ids[with]),
            Some(json!({ "level": level })),
        )
        .await
        .0
    }

    async fn get(&self, token: &str, collection: &str) -> (StatusCode, Value) {
        self.call(
            token,
            Method::GET,
            &format!("/api/v1/collections/{collection}"),
            None,
        )
        .await
    }

    async fn names(&self, token: &str) -> Vec<String> {
        let (status, body) = self
            .call(token, Method::GET, "/api/v1/collections", None)
            .await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["items"]
            .as_array()
            .unwrap()
            .iter()
            .map(|group| group["name"].as_str().unwrap().to_owned())
            .collect()
    }
}

fn code(body: &Value) -> &str {
    body["error"]["code"].as_str().unwrap_or("<none>")
}

#[tokio::test]
async fn a_collection_is_made_renamed_and_deleted_by_its_owner() {
    let s = setup().await;
    let trip = s.collection(ADMIN_TOKEN, "  Road trip ").await;
    s.collection(ADMIN_TOKEN, "Christmas").await;
    assert_eq!(s.names(ADMIN_TOKEN).await, ["Christmas", "Road trip"]);

    let (status, body) = s
        .call(
            ADMIN_TOKEN,
            Method::POST,
            "/api/v1/collections",
            Some(json!({ "name": "road TRIP" })),
        )
        .await;
    assert_eq!(
        (status, code(&body)),
        (StatusCode::CONFLICT, "collection_exists")
    );
    let (status, _) = s
        .call(
            ADMIN_TOKEN,
            Method::POST,
            "/api/v1/collections",
            Some(json!({ "name": " " })),
        )
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);

    let (status, renamed) = s
        .call(
            ADMIN_TOKEN,
            Method::PATCH,
            &format!("/api/v1/collections/{trip}"),
            Some(json!({ "name": "Long drive" })),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{renamed}");
    assert_eq!(renamed["name"], "Long drive");
    assert_eq!(renamed["is_owner"], true);
    assert_eq!(renamed["can_edit"], true);
    assert_eq!(renamed["everyone"], "none");

    // Shared to change, others still cannot rename or delete it.
    s.everyone(&trip, "change").await;
    let (status, _) = s
        .call(
            "sam",
            Method::PATCH,
            &format!("/api/v1/collections/{trip}"),
            Some(json!({ "name": "Mine now" })),
        )
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let (status, _) = s
        .call(
            "sam",
            Method::DELETE,
            &format!("/api/v1/collections/{trip}"),
            None,
        )
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN);

    let (status, _) = s
        .call(
            ADMIN_TOKEN,
            Method::DELETE,
            &format!("/api/v1/collections/{trip}"),
            None,
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(s.names(ADMIN_TOKEN).await, ["Christmas"]);
    // What was in it is as it was.
    let (status, _) = s
        .call(
            ADMIN_TOKEN,
            Method::GET,
            &format!("/api/v1/playlists/{}", s.mix),
            None,
        )
        .await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn albums_and_playlists_go_in_once_each_in_their_order() {
    let s = setup().await;
    let trip = s.collection(ADMIN_TOKEN, "Road trip").await;
    let other = s.playlist(ADMIN_TOKEN, "Other").await;

    let (status, mix) = s
        .add(ADMIN_TOKEN, &trip, json!({ "playlist_id": s.mix }))
        .await;
    assert_eq!(status, StatusCode::OK, "{mix}");
    let (_, album) = s
        .add(ADMIN_TOKEN, &trip, json!({ "album_id": s.album }))
        .await;
    let (_, other_item) = s
        .add(ADMIN_TOKEN, &trip, json!({ "playlist_id": other }))
        .await;
    // Again: it stays where it was.
    let (status, again) = s
        .add(ADMIN_TOKEN, &trip, json!({ "album_id": s.album }))
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(again["id"], album["id"]);

    let (status, body) = s.add(ADMIN_TOKEN, &trip, json!({})).await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    let (status, _) = s
        .add(ADMIN_TOKEN, &trip, json!({ "album_id": Uuid::now_v7() }))
        .await;
    assert_eq!(status, StatusCode::NOT_FOUND);

    let (status, detail) = s.get(ADMIN_TOKEN, &trip).await;
    assert_eq!(status, StatusCode::OK, "{detail}");
    let items = detail["items"].as_array().unwrap();
    assert_eq!(items.len(), 3);
    assert_eq!(items[0]["playlist"]["name"], "Mix");
    assert_eq!(items[1]["album"]["id"], s.album.as_str());
    assert!(items[1]["album"]["title"].is_string());
    assert!(items[1]["album"]["track_count"].as_u64().unwrap() > 0);
    assert_eq!(items[2]["playlist"]["name"], "Other");
    assert_eq!(
        (
            detail["album_count"].as_u64(),
            detail["playlist_count"].as_u64()
        ),
        (Some(1), Some(2))
    );
    // What is in it, by ID, in the list of collections too.
    let (_, listed) = s
        .call(ADMIN_TOKEN, Method::GET, "/api/v1/collections", None)
        .await;
    assert_eq!(listed["items"][0]["album_ids"], json!([s.album]));
    assert_eq!(listed["items"][0]["playlist_ids"], json!([s.mix, other]));
    // The covers: the album's, once, from the playlist's first and itself.
    assert_eq!(detail["covers"], json!([{ "album": s.album }]));

    let (status, _) = s
        .call(
            ADMIN_TOKEN,
            Method::POST,
            &format!(
                "/api/v1/collections/{trip}/items/{}/move",
                other_item["id"].as_str().unwrap()
            ),
            Some(json!({ "index": 0 })),
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let (status, _) = s
        .call(
            ADMIN_TOKEN,
            Method::DELETE,
            &format!(
                "/api/v1/collections/{trip}/items/{}",
                mix["id"].as_str().unwrap()
            ),
            None,
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let (_, detail) = s.get(ADMIN_TOKEN, &trip).await;
    let order: Vec<&str> = detail["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|item| item["playlist"]["name"].as_str().unwrap_or("album"))
        .collect();
    assert_eq!(order, ["Other", "album"]);
}

#[tokio::test]
async fn everyone_and_each_person_have_a_level() {
    let s = setup().await;
    let trip = s.collection(ADMIN_TOKEN, "Road trip").await;
    s.add(ADMIN_TOKEN, &trip, json!({ "album_id": s.album }))
        .await;

    // Not shared: nobody else knows it is there.
    let (status, _) = s.get("sam", &trip).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    assert!(s.names("sam").await.is_empty());

    // Everyone may listen: they see it, and cannot change it.
    s.everyone(&trip, "listen").await;
    let (status, seen) = s.get("sam", &trip).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(seen["owner"], "admin");
    assert_eq!(
        (seen["is_owner"].as_bool(), seen["can_edit"].as_bool()),
        (Some(false), Some(false))
    );
    assert_eq!(seen["items"].as_array().unwrap().len(), 1);
    let other = s.playlist("sam", "Sam's").await;
    let (status, body) = s.add("sam", &trip, json!({ "playlist_id": other })).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");

    // kim may change it; lee is kept out; the others go by everyone's.
    assert_eq!(
        s.share(ADMIN_TOKEN, &trip, "kim", "change").await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.share(ADMIN_TOKEN, &trip, "lee", "none").await,
        StatusCode::NO_CONTENT
    );
    let (status, _) = s.get("lee", &trip).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    let kims = s.playlist("kim", "Kim's").await;
    let (status, body) = s.add("kim", &trip, json!({ "playlist_id": kims })).await;
    assert_eq!(status, StatusCode::OK, "{body}");

    let (status, shares) = s
        .call(
            ADMIN_TOKEN,
            Method::GET,
            &format!("/api/v1/collections/{trip}/shares"),
            None,
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(shares["everyone"], "listen");
    assert_eq!(
        shares["people"],
        json!([
            { "account_id": s.ids["kim"], "username": "kim", "level": "change" },
            { "account_id": s.ids["lee"], "username": "lee", "level": "none" },
        ])
    );
    let (_, summary) = s.get(ADMIN_TOKEN, &trip).await;
    assert_eq!(summary["people"], 1);

    // Only the owner says who may do what; others may only leave.
    assert_eq!(
        s.share("kim", &trip, "sam", "change").await,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        s.share("sam", &trip, "sam", "change").await,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        s.share("sam", &trip, "sam", "none").await,
        StatusCode::NO_CONTENT
    );
    assert!(s.names("sam").await.is_empty());

    // Back to everyone's.
    let (status, _) = s
        .call(
            ADMIN_TOKEN,
            Method::DELETE,
            &format!("/api/v1/collections/{trip}/shares/{}", s.ids["lee"]),
            None,
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(s.names("lee").await, ["Road trip"]);
}

#[tokio::test]
async fn a_playlist_its_owner_puts_in_is_heard_by_whoever_sees_the_collection() {
    let s = setup().await;
    let trip = s.collection(ADMIN_TOKEN, "Road trip").await;
    s.everyone(&trip, "listen").await;
    s.add(ADMIN_TOKEN, &trip, json!({ "playlist_id": s.mix }))
        .await;

    let (_, seen) = s.get("sam", &trip).await;
    assert_eq!(seen["playlist_count"], 1);
    let listed = &seen["items"][0]["playlist"];
    assert_eq!(listed["name"], "Mix");
    assert_eq!(listed["through_collection"], true);
    assert_eq!(listed["can_edit"], false);

    // sam may listen to it, not change it, and it is not among theirs.
    let mix = format!("/api/v1/playlists/{}", s.mix);
    let (status, playlist) = s.call("sam", Method::GET, &mix, None).await;
    assert_eq!(status, StatusCode::OK, "{playlist}");
    assert_eq!(playlist["tracks"].as_array().unwrap().len(), 1);
    let (_, theirs) = s.call("sam", Method::GET, "/api/v1/playlists", None).await;
    assert!(theirs["items"].as_array().unwrap().is_empty());
    let (status, _) = s
        .call(
            "sam",
            Method::POST,
            &format!("{mix}/tracks"),
            Some(json!({ "track_id": playlist["tracks"][0]["id"] })),
        )
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let (status, copy) = s
        .call("sam", Method::POST, &format!("{mix}/copy"), Some(json!({})))
        .await;
    assert!(status.is_success(), "{copy}");

    // Out of the collection, it is the admin's own again.
    let item = seen["items"][0]["id"].as_str().unwrap();
    s.call(
        ADMIN_TOKEN,
        Method::DELETE,
        &format!("/api/v1/collections/{trip}/items/{item}"),
        None,
    )
    .await;
    let (status, _) = s.call("sam", Method::GET, &mix, None).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn someone_elses_playlist_is_heard_only_by_those_it_is_shared_with() {
    let s = setup().await;
    // The admin shares Mix with kim, who puts it in her collection for
    // everyone.
    s.call(
        ADMIN_TOKEN,
        Method::PUT,
        &format!("/api/v1/playlists/{}/shares/{}", s.mix, s.ids["kim"]),
        Some(json!({ "can_edit": false })),
    )
    .await;
    let kims = s.collection("kim", "Kim's").await;
    s.call(
        "kim",
        Method::PATCH,
        &format!("/api/v1/collections/{kims}"),
        Some(json!({ "everyone": "listen" })),
    )
    .await;
    let (status, body) = s.add("kim", &kims, json!({ "playlist_id": s.mix })).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let (_, theirs) = s.get("kim", &kims).await;
    assert_eq!(theirs["playlist_count"], 1);

    // sam sees the collection but not the playlist.
    let (_, seen) = s.get("sam", &kims).await;
    assert_eq!(seen["playlist_count"], 0);
    assert!(seen["items"].as_array().unwrap().is_empty());
    assert_eq!(seen["playlist_ids"], json!([]));
    let (status, _) = s
        .call(
            "sam",
            Method::GET,
            &format!("/api/v1/playlists/{}", s.mix),
            None,
        )
        .await;
    assert_eq!(status, StatusCode::NOT_FOUND);

    // Someone cannot put in a playlist they cannot see.
    let lees = s.playlist("lee", "Lee's").await;
    let (status, _) = s.add("kim", &kims, json!({ "playlist_id": lees })).await;
    assert_eq!(status, StatusCode::NOT_FOUND);

    // The admin, its owner, may put it in their own collection for everyone.
    let admins = s.collection(ADMIN_TOKEN, "Admin's").await;
    s.everyone(&admins, "listen").await;
    s.add(ADMIN_TOKEN, &admins, json!({ "playlist_id": s.mix }))
        .await;
    let (status, _) = s
        .call(
            "sam",
            Method::GET,
            &format!("/api/v1/playlists/{}", s.mix),
            None,
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    // And sam now sees it in kim's too, as one they may listen to.
    let (_, seen) = s.get("sam", &kims).await;
    assert_eq!(seen["playlist_count"], 1);
}
