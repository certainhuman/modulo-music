//! Sharing playlists between people on the server.

mod common;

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
    tracks: Vec<String>,
    /// The playlist "Mix", the administrator's, holding the album's first
    /// track.
    mix: String,
    ids: std::collections::HashMap<&'static str, Uuid>,
    _musicbrainz: MockServer,
}

/// The administrator owns "Mix"; sam, kim and lee are three others.
async fn setup() -> Setup {
    let musicbrainz = MockServer::start().await;
    mount_album(&musicbrainz).await;
    let state: AppState = common::state(&musicbrainz).await;
    let mut ids = std::collections::HashMap::new();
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
    let app = api::router(state);
    let mut setup = Setup {
        app,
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

    async fn share(&self, with: &str, can_edit: bool) -> StatusCode {
        let uri = format!("/api/v1/playlists/{}/shares/{}", self.mix, self.ids[with]);
        self.call(
            ADMIN_TOKEN,
            Method::PUT,
            &uri,
            Some(json!({ "can_edit": can_edit })),
        )
        .await
        .0
    }

    async fn playlists(&self, token: &str) -> Vec<Value> {
        let (status, body) = self
            .call(token, Method::GET, "/api/v1/playlists", None)
            .await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["items"].as_array().unwrap().clone()
    }

    fn mix(&self, suffix: &str) -> String {
        format!("/api/v1/playlists/{}{suffix}", self.mix)
    }
}

fn code(body: &Value) -> &str {
    body["error"]["code"].as_str().unwrap_or("<none>")
}

#[tokio::test]
async fn a_shared_playlist_is_seen_by_those_it_is_shared_with_only() {
    let setup = setup().await;
    assert_eq!(setup.share("sam", false).await, StatusCode::NO_CONTENT);

    let sams = setup.playlists("sam").await;
    assert_eq!(sams.len(), 1);
    assert_eq!(sams[0]["name"], "Mix");
    assert_eq!(sams[0]["owner"], "admin");
    assert_eq!(sams[0]["is_owner"], false);
    assert_eq!(sams[0]["can_edit"], false);
    let (status, detail) = setup.call("sam", Method::GET, &setup.mix(""), None).await;
    assert_eq!(status, StatusCode::OK, "{detail}");
    assert_eq!(detail["tracks"].as_array().unwrap().len(), 1);

    assert!(setup.playlists("lee").await.is_empty());
    let (status, _) = setup.call("lee", Method::GET, &setup.mix(""), None).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn who_may_do_what() {
    let setup = setup().await;
    setup.share("sam", false).await;
    setup.share("kim", true).await;
    let track = json!({ "track_id": setup.tracks[1] });

    // Adding tracks: the owner and editors; listeners are told why not;
    // strangers find nothing.
    for (who, expected) in [
        (ADMIN_TOKEN, StatusCode::OK),
        ("kim", StatusCode::OK),
        ("sam", StatusCode::FORBIDDEN),
        ("lee", StatusCode::NOT_FOUND),
    ] {
        let (status, body) = setup
            .call(
                who,
                Method::POST,
                &setup.mix("/tracks"),
                Some(track.clone()),
            )
            .await;
        assert_eq!(status, expected, "{who}: {body}");
        if status == StatusCode::FORBIDDEN {
            assert_eq!(code(&body), "not_allowed");
            assert_eq!(
                body["error"]["message"],
                "this playlist is shared with you to listen to, not to change"
            );
        }
    }

    let (_, detail) = setup.call("kim", Method::GET, &setup.mix(""), None).await;
    let entry = detail["tracks"][2]["entry_id"].as_str().unwrap().to_owned();
    let (status, _) = setup
        .call(
            "sam",
            Method::DELETE,
            &setup.mix(&format!("/tracks/{entry}")),
            None,
        )
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let (status, _) = setup
        .call(
            "kim",
            Method::POST,
            &setup.mix(&format!("/tracks/{entry}/move")),
            Some(json!({ "position": 0 })),
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let (status, _) = setup
        .call(
            "kim",
            Method::DELETE,
            &setup.mix(&format!("/tracks/{entry}")),
            None,
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);

    // Renaming, deleting and sharing: the owner only.
    for who in ["kim", "sam"] {
        let (status, body) = setup
            .call(
                who,
                Method::PATCH,
                &setup.mix(""),
                Some(json!({ "name": "Theirs" })),
            )
            .await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{who}: {body}");
        assert_eq!(
            body["error"]["message"],
            "only the playlist's owner can do that"
        );
        let (status, _) = setup.call(who, Method::DELETE, &setup.mix(""), None).await;
        assert_eq!(status, StatusCode::FORBIDDEN);
        let (status, _) = setup
            .call(who, Method::GET, &setup.mix("/shares"), None)
            .await;
        assert_eq!(status, StatusCode::FORBIDDEN);
        let uri = setup.mix(&format!("/shares/{}", setup.ids["lee"]));
        let (status, _) = setup
            .call(who, Method::PUT, &uri, Some(json!({ "can_edit": true })))
            .await;
        assert_eq!(status, StatusCode::FORBIDDEN);
    }

    let (status, shares) = setup
        .call(ADMIN_TOKEN, Method::GET, &setup.mix("/shares"), None)
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        shares["items"],
        json!([
            { "account_id": setup.ids["kim"], "username": "kim", "can_edit": true },
            { "account_id": setup.ids["sam"], "username": "sam", "can_edit": false },
        ])
    );
}

#[tokio::test]
async fn administrators_are_no_exception() {
    let setup = setup().await;
    let (_, theirs) = setup
        .call(
            "sam",
            Method::POST,
            "/api/v1/playlists",
            Some(json!({ "name": "Sam's" })),
        )
        .await;
    let uri = format!("/api/v1/playlists/{}", theirs["id"].as_str().unwrap());

    let (status, _) = setup.call(ADMIN_TOKEN, Method::GET, &uri, None).await;

    assert_eq!(status, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn sharing_can_be_changed_stopped_or_left() {
    let setup = setup().await;
    setup.share("sam", false).await;
    setup.share("sam", true).await;
    assert_eq!(setup.playlists("sam").await[0]["can_edit"], true);

    // Sam no longer wants to see it.
    let leave = setup.mix(&format!("/shares/{}", setup.ids["sam"]));
    let (status, _) = setup.call("sam", Method::DELETE, &leave, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert!(setup.playlists("sam").await.is_empty());

    // Nor can kim stop it for someone else.
    setup.share("sam", false).await;
    setup.share("kim", true).await;
    let (status, _) = setup.call("kim", Method::DELETE, &leave, None).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let (status, _) = setup.call(ADMIN_TOKEN, Method::DELETE, &leave, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert!(setup.playlists("sam").await.is_empty());
}

#[tokio::test]
async fn sharing_needs_someone_else_who_exists() {
    let setup = setup().await;
    assert_eq!(setup.share("admin", true).await, StatusCode::FORBIDDEN);
    let uri = setup.mix(&format!("/shares/{}", Uuid::now_v7()));
    let (status, body) = setup
        .call(
            ADMIN_TOKEN,
            Method::PUT,
            &uri,
            Some(json!({ "can_edit": false })),
        )
        .await;
    assert_eq!(status, StatusCode::NOT_FOUND, "{body}");
    assert_eq!(body["error"]["message"], "no such account");
}

#[tokio::test]
async fn a_shared_playlist_can_be_copied_to_keep() {
    let setup = setup().await;
    setup.share("sam", false).await;

    let (status, copy) = setup
        .call("sam", Method::POST, &setup.mix("/copy"), Some(json!({})))
        .await;
    assert_eq!(status, StatusCode::OK, "{copy}");
    assert_eq!(copy["name"], "Mix");
    assert_eq!(copy["is_owner"], true);
    assert_eq!(copy["owner"], "sam");
    assert_eq!(copy["track_count"], 1);

    // Again, a name of its own is needed.
    let (status, body) = setup
        .call("sam", Method::POST, &setup.mix("/copy"), Some(json!({})))
        .await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(code(&body), "playlist_exists");
    let (status, _) = setup
        .call(
            "sam",
            Method::POST,
            &setup.mix("/copy"),
            Some(json!({ "name": "Mix 2" })),
        )
        .await;
    assert_eq!(status, StatusCode::OK);

    // Sam's own come first, then what is shared with sam.
    let names: Vec<(String, bool)> = setup
        .playlists("sam")
        .await
        .iter()
        .map(|p| {
            (
                p["name"].as_str().unwrap().to_owned(),
                p["is_owner"].as_bool().unwrap(),
            )
        })
        .collect();
    assert_eq!(
        names,
        [
            ("Mix".into(), true),
            ("Mix 2".into(), true),
            ("Mix".into(), false)
        ]
    );
}

#[tokio::test]
async fn everyone_else_can_be_listed_to_share_with() {
    let setup = setup().await;

    let (status, body) = setup
        .call("sam", Method::GET, "/api/v1/accounts", None)
        .await;

    assert_eq!(status, StatusCode::OK);
    let names: Vec<&str> = body["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|person| person["username"].as_str().unwrap())
        .collect();
    assert_eq!(names, ["admin", "kim", "lee"]);

    // Those who can't sign in are not.
    let (status, _) = setup
        .call(
            ADMIN_TOKEN,
            Method::PATCH,
            &format!("/api/v1/users/{}", setup.ids["kim"]),
            Some(json!({ "disabled": true })),
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    let (_, body) = setup
        .call("sam", Method::GET, "/api/v1/accounts", None)
        .await;
    let names: Vec<&str> = body["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|person| person["username"].as_str().unwrap())
        .collect();
    assert_eq!(names, ["admin", "lee"]);
}
