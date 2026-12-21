//! Changes to what people keep, told over the devices channel: to each
//! device of every account that can see the change but the one that made
//! it, and to a device back from away, what it missed.

use std::net::SocketAddr;
use std::time::Duration;

use futures_util::{SinkExt, StreamExt};
use modulo_server::{AppState, api};
use serde_json::{Value, json};
use tokio::net::TcpStream;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::{MaybeTlsStream, WebSocketStream};
use uuid::Uuid;
use wiremock::MockServer;

use crate::support::{ADMIN_TOKEN, ADMIN_USERNAME, ALBUM, TestApp, mount_album};

type Socket = WebSocketStream<MaybeTlsStream<TcpStream>>;

/// The administrator's second device.
const PHONE: &str = "phone-token";
/// Someone else's only device, as `TestApp::signed_in` makes it.
const SAM: &str = "sam";
/// A third person's.
const KIM: &str = "kim";

struct Harness {
    address: SocketAddr,
    state: AppState,
    _musicbrainz: MockServer,
}

impl Harness {
    async fn start() -> Self {
        let musicbrainz = MockServer::start().await;
        mount_album(&musicbrainz).await;
        let app = TestApp::on(&musicbrainz)
            .admin()
            .signed_in(SAM)
            .signed_in(KIM)
            .build()
            .await;
        crate::support::sign_in(&app.state.db, app.id(ADMIN_USERNAME), PHONE, "Phone").await;
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let router =
            api::router(app.state.clone()).into_make_service_with_connect_info::<SocketAddr>();
        tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
        Self {
            address,
            state: app.state,
            _musicbrainz: musicbrainz,
        }
    }

    /// Connects as the holder of `token`, saying it was up to `since`, and
    /// returns the socket and the welcome.
    async fn connect_since(&self, token: &str, since: Option<&str>) -> (Socket, Value) {
        let mut request = format!("ws://{}/api/v1/devices/connect", self.address)
            .into_client_request()
            .unwrap();
        request
            .headers_mut()
            .insert("Authorization", format!("Bearer {token}").parse().unwrap());
        let (mut socket, _) = tokio_tungstenite::connect_async(request).await.unwrap();
        let mut hello = json!({"type": "hello", "platform": "windows", "version": 1});
        if let Some(since) = since {
            hello["changes_since"] = json!(since);
        }
        socket.send(Message::text(hello.to_string())).await.unwrap();
        let welcome = next(&mut socket).await;
        assert_eq!(welcome["type"], "welcome", "{welcome}");
        (socket, welcome)
    }

    async fn connect(&self, token: &str) -> Socket {
        self.connect_since(token, None).await.0
    }

    async fn call(
        &self,
        method: reqwest::Method,
        path: &str,
        token: &str,
        body: Option<Value>,
    ) -> Value {
        let mut request = reqwest::Client::new()
            .request(
                method.clone(),
                format!("http://{}/api/v1{path}", self.address),
            )
            .bearer_auth(token);
        if let Some(body) = body {
            request = request.json(&body);
        }
        let response = request.send().await.unwrap();
        let status = response.status();
        let text = response.text().await.unwrap();
        assert!(status.is_success(), "{method} {path}: {status} {text}");
        serde_json::from_str(&text).unwrap_or(Value::Null)
    }

    async fn put(&self, path: &str, token: &str, body: Value) -> Value {
        self.call(reqwest::Method::PUT, path, token, Some(body))
            .await
    }

    async fn post(&self, path: &str, token: &str, body: Value) -> Value {
        self.call(reqwest::Method::POST, path, token, Some(body))
            .await
    }

    async fn patch(&self, path: &str, token: &str, body: Value) -> Value {
        self.call(reqwest::Method::PATCH, path, token, Some(body))
            .await
    }

    async fn delete(&self, path: &str, token: &str) {
        self.call(reqwest::Method::DELETE, path, token, None).await;
    }

    async fn track(&self, title: &str) -> Uuid {
        let id = Uuid::now_v7();
        sqlx::query("INSERT INTO track (id, title) VALUES (?, ?)")
            .bind(id)
            .bind(title)
            .execute(&self.state.db)
            .await
            .unwrap();
        id
    }

    async fn account(&self, username: &str) -> Uuid {
        sqlx::query_scalar("SELECT id FROM account WHERE username = ?")
            .bind(username)
            .fetch_one(&self.state.db)
            .await
            .unwrap()
    }
}

/// The next text frame, failing the test if none comes soon.
async fn next(socket: &mut Socket) -> Value {
    loop {
        let message = tokio::time::timeout(Duration::from_secs(5), socket.next())
            .await
            .expect("a frame within 5 seconds")
            .expect("the connection to stay open")
            .unwrap();
        match message {
            Message::Text(text) => return serde_json::from_str(&text).unwrap(),
            Message::Close(frame) => panic!("closed: {frame:?}"),
            _ => {}
        }
    }
}

/// The next `changed` frame, passing over what devices say.
async fn changed(socket: &mut Socket) -> Value {
    loop {
        let frame = next(socket).await;
        if frame["type"] == "changed" {
            return frame;
        }
    }
}

/// Fails if a `changed` frame arrives within a short while.
async fn told_nothing(socket: &mut Socket) {
    let quiet = tokio::time::timeout(Duration::from_millis(300), async {
        loop {
            match socket.next().await {
                Some(Ok(Message::Text(text))) => {
                    let frame: Value = serde_json::from_str(&text).unwrap();
                    if frame["type"] == "changed" {
                        return frame;
                    }
                }
                Some(Ok(_)) => {}
                _ => std::future::pending::<()>().await,
            }
        }
    })
    .await;
    if let Ok(frame) = quiet {
        panic!("expected no change, got {frame}");
    }
}

/// `what`, and the ID of what, as a `changed` frame or a welcome names it.
fn change(frame: &Value) -> Value {
    let mut change = json!({ "what": frame["what"] });
    if !frame["id"].is_null() {
        change["id"] = frame["id"].clone();
    }
    change
}

#[tokio::test]
async fn the_server_says_it_tells_of_changes() {
    let h = Harness::start().await;
    let capabilities = h
        .call(reqwest::Method::GET, "/capabilities", SAM, None)
        .await;
    assert_eq!(capabilities["changes"], true);
}

#[tokio::test]
async fn favorites_library_and_pins_are_told_to_the_accounts_other_devices_alone() {
    let h = Harness::start().await;
    let mut pc = h.connect(ADMIN_TOKEN).await;
    let mut phone = h.connect(PHONE).await;
    let mut sam = h.connect(SAM).await;
    let song = h.track("Airbag").await;

    h.put(&format!("/favorites/{song}"), ADMIN_TOKEN, json!({}))
        .await;
    let frame = changed(&mut phone).await;
    assert_eq!(change(&frame), json!({ "what": "favorites" }));
    assert!(frame["at"].is_string(), "{frame}");
    // The device that made it knows; someone else's are not told.
    told_nothing(&mut pc).await;
    told_nothing(&mut sam).await;

    // Made on the phone, the computer is told.
    h.delete(&format!("/favorites/{song}"), PHONE).await;
    assert_eq!(
        change(&changed(&mut pc).await),
        json!({ "what": "favorites" })
    );
    told_nothing(&mut phone).await;

    let album = h
        .post(
            "/catalog/albums",
            ADMIN_TOKEN,
            json!({ "musicbrainz_id": ALBUM }),
        )
        .await;
    assert_eq!(
        change(&changed(&mut phone).await),
        json!({ "what": "library" })
    );
    let album = album["id"].as_str().unwrap();
    h.delete(&format!("/me/albums/{album}"), ADMIN_TOKEN).await;
    assert_eq!(
        change(&changed(&mut phone).await),
        json!({ "what": "library" })
    );
    h.put(&format!("/me/albums/{album}"), PHONE, json!({}))
        .await;
    assert_eq!(
        change(&changed(&mut pc).await),
        json!({ "what": "library" })
    );

    h.put("/me/pins", ADMIN_TOKEN, json!({ "items": [] })).await;
    assert_eq!(
        change(&changed(&mut phone).await),
        json!({ "what": "pins" })
    );
    told_nothing(&mut sam).await;
    told_nothing(&mut pc).await;
}

#[tokio::test]
async fn a_shared_playlists_changes_reach_everyone_it_is_shared_with() {
    let h = Harness::start().await;
    let mut pc = h.connect(ADMIN_TOKEN).await;
    let mut phone = h.connect(PHONE).await;
    let mut sam = h.connect(SAM).await;
    let mut kim = h.connect(KIM).await;
    let sam_id = h.account("sam").await;
    let song = h.track("Lucky").await;

    let playlist = h
        .post("/playlists", ADMIN_TOKEN, json!({ "name": "Road trip" }))
        .await;
    let id = playlist["id"].as_str().unwrap().to_owned();
    let made = json!({ "what": "playlist", "id": id });
    assert_eq!(change(&changed(&mut phone).await), made);
    told_nothing(&mut sam).await;

    h.put(
        &format!("/playlists/{id}/shares/{sam_id}"),
        ADMIN_TOKEN,
        json!({ "can_edit": true }),
    )
    .await;
    assert_eq!(change(&changed(&mut sam).await), made);
    assert_eq!(change(&changed(&mut phone).await), made);

    // Changed by whoever it is shared with, its owner's devices are told.
    h.post(
        &format!("/playlists/{id}/tracks"),
        SAM,
        json!({ "track_id": song }),
    )
    .await;
    assert_eq!(change(&changed(&mut pc).await), made);
    assert_eq!(change(&changed(&mut phone).await), made);
    told_nothing(&mut sam).await;
    told_nothing(&mut kim).await;

    h.patch(
        &format!("/playlists/{id}"),
        ADMIN_TOKEN,
        json!({ "name": "Long drive" }),
    )
    .await;
    assert_eq!(change(&changed(&mut sam).await), made);

    // No longer shared, it is told once more, of its going.
    h.delete(&format!("/playlists/{id}/shares/{sam_id}"), ADMIN_TOKEN)
        .await;
    assert_eq!(change(&changed(&mut sam).await), made);
    h.patch(
        &format!("/playlists/{id}"),
        ADMIN_TOKEN,
        json!({ "name": "Drive" }),
    )
    .await;
    assert_eq!(change(&changed(&mut phone).await), made);
    told_nothing(&mut sam).await;

    // Deleted, those who saw it are told.
    h.put(
        &format!("/playlists/{id}/shares/{sam_id}"),
        ADMIN_TOKEN,
        json!({ "can_edit": false }),
    )
    .await;
    assert_eq!(change(&changed(&mut sam).await), made);
    h.delete(&format!("/playlists/{id}"), ADMIN_TOKEN).await;
    assert_eq!(change(&changed(&mut sam).await), made);
    assert_eq!(change(&changed(&mut phone).await), made);
    told_nothing(&mut kim).await;
}

#[tokio::test]
async fn a_collection_reaches_those_who_can_see_it_and_its_owners_playlists_in_it() {
    let h = Harness::start().await;
    let _pc = h.connect(ADMIN_TOKEN).await;
    let mut phone = h.connect(PHONE).await;
    let mut sam = h.connect(SAM).await;
    let mut kim = h.connect(KIM).await;
    let kim_id = h.account("kim").await;

    let collection = h
        .post("/collections", ADMIN_TOKEN, json!({ "name": "Summer" }))
        .await;
    let id = collection["id"].as_str().unwrap().to_owned();
    let made = json!({ "what": "collection", "id": id });
    assert_eq!(change(&changed(&mut phone).await), made);
    told_nothing(&mut sam).await;

    // Shared with everyone, everyone is told.
    h.patch(
        &format!("/collections/{id}"),
        ADMIN_TOKEN,
        json!({ "everyone": "listen" }),
    )
    .await;
    assert_eq!(change(&changed(&mut sam).await), made);
    assert_eq!(change(&changed(&mut kim).await), made);

    // A playlist its owner puts in is seen by them too.
    let playlist = h
        .post("/playlists", ADMIN_TOKEN, json!({ "name": "Beach" }))
        .await;
    let playlist = playlist["id"].as_str().unwrap().to_owned();
    told_nothing(&mut sam).await;
    h.post(
        &format!("/collections/{id}/items"),
        ADMIN_TOKEN,
        json!({ "playlist_id": playlist }),
    )
    .await;
    assert_eq!(change(&changed(&mut sam).await), made);
    assert_eq!(change(&changed(&mut kim).await), made);
    h.patch(
        &format!("/playlists/{playlist}"),
        ADMIN_TOKEN,
        json!({ "name": "Shore" }),
    )
    .await;
    let renamed = json!({ "what": "playlist", "id": playlist });
    assert_eq!(change(&changed(&mut sam).await), renamed);
    assert_eq!(change(&changed(&mut kim).await), renamed);

    // Kept from kim, kim is told of its going, and then of nothing.
    h.put(
        &format!("/collections/{id}/shares/{kim_id}"),
        ADMIN_TOKEN,
        json!({ "level": "none" }),
    )
    .await;
    assert_eq!(change(&changed(&mut kim).await), made);
    // Who may see it is told to those who still can, too.
    assert_eq!(change(&changed(&mut sam).await), made);
    h.patch(
        &format!("/collections/{id}"),
        ADMIN_TOKEN,
        json!({ "name": "Winter" }),
    )
    .await;
    assert_eq!(change(&changed(&mut sam).await), made);
    told_nothing(&mut kim).await;

    // Shared with no one again, those who saw it are told.
    h.patch(
        &format!("/collections/{id}"),
        ADMIN_TOKEN,
        json!({ "everyone": "none" }),
    )
    .await;
    assert_eq!(change(&changed(&mut sam).await), made);
    h.patch(
        &format!("/collections/{id}"),
        ADMIN_TOKEN,
        json!({ "name": "Spring" }),
    )
    .await;
    told_nothing(&mut sam).await;
}

#[tokio::test]
async fn a_device_back_from_away_is_told_what_it_missed() {
    let h = Harness::start().await;
    let (phone, welcome) = h.connect_since(PHONE, None).await;
    // Without saying where it was up to, it is told only where things are.
    let at = welcome["changes"]["at"].as_str().unwrap().to_owned();
    assert!(welcome["changes"].get("missed").is_none(), "{welcome}");
    drop(phone);

    let song = h.track("Nude").await;
    h.put(&format!("/favorites/{song}"), ADMIN_TOKEN, json!({}))
        .await;
    h.put(&format!("/favorites/{song}"), ADMIN_TOKEN, json!({}))
        .await;
    let playlist = h
        .post("/playlists", ADMIN_TOKEN, json!({ "name": "Rainy" }))
        .await;
    // Someone else's, and the phone's own, are not its to catch up on.
    h.post("/playlists", SAM, json!({ "name": "Sam's" })).await;
    h.put("/me/pins", PHONE, json!({ "items": [] })).await;

    let (_phone, welcome) = h.connect_since(PHONE, Some(&at)).await;
    let missed: Vec<Value> = welcome["changes"]["missed"]
        .as_array()
        .unwrap()
        .iter()
        .map(change)
        .collect();
    assert_eq!(
        missed,
        vec![
            json!({ "what": "favorites" }),
            json!({ "what": "playlist", "id": playlist["id"] }),
        ]
    );
    let now = welcome["changes"]["at"].as_str().unwrap().to_owned();
    assert_ne!(now, at);

    // Up to date, it missed nothing.
    let (_phone, welcome) = h.connect_since(PHONE, Some(&now)).await;
    assert_eq!(welcome["changes"]["missed"], json!([]));

    // From another run of the server, it can't be told: everything.
    let (mut phone, welcome) = h.connect_since(PHONE, Some("0.1")).await;
    assert_eq!(welcome["changes"]["everything"], true);
    assert!(welcome["changes"].get("missed").is_none(), "{welcome}");

    // Once connected, what changes is told over the connection.
    h.delete(&format!("/favorites/{song}"), ADMIN_TOKEN).await;
    let frame = changed(&mut phone).await;
    assert_eq!(change(&frame), json!({ "what": "favorites" }));
    assert_ne!(frame["at"], welcome["changes"]["at"]);
}
