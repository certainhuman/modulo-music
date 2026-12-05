//! The devices channel: who is online, what each device plays, and commands
//! between them, over real WebSockets to a real listening server.

mod common;

use std::net::SocketAddr;
use std::time::Duration;

use futures_util::{SinkExt, StreamExt};
use modulo_server::devices::Devices;
use modulo_server::{AppState, api, auth};
use serde_json::{Value, json};
use tokio::net::TcpStream;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::{MaybeTlsStream, WebSocketStream};
use uuid::Uuid;
use wiremock::MockServer;

use common::{ADMIN_TOKEN, ADMIN_USERNAME};

type Socket = WebSocketStream<MaybeTlsStream<TcpStream>>;

/// The administrator's second device.
const PHONE_TOKEN: &str = "phone-token";
/// Someone else's only device.
const OTHER_TOKEN: &str = "other-token";

struct Harness {
    address: SocketAddr,
    state: AppState,
    _musicbrainz: MockServer,
}

impl Harness {
    async fn start() -> Self {
        let musicbrainz = MockServer::start().await;
        let state = common::state(&musicbrainz).await;
        let admin = auth::store::find_for_sign_in(&state.db, ADMIN_USERNAME)
            .await
            .unwrap()
            .unwrap()
            .user;
        auth::store::create_session(
            &state.db,
            admin.id,
            &auth::hash_token(PHONE_TOKEN),
            "Galaxy phone",
        )
        .await
        .unwrap();
        let other = auth::store::create_user(&state.db, "sam", "!", false)
            .await
            .unwrap();
        auth::store::create_session(&state.db, other.id, &auth::hash_token(OTHER_TOKEN), "Sam's")
            .await
            .unwrap();
        Self::serve(state, musicbrainz).await
    }

    async fn serve(state: AppState, musicbrainz: MockServer) -> Self {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let app = api::router(state.clone()).into_make_service_with_connect_info::<SocketAddr>();
        tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
        Self {
            address,
            state,
            _musicbrainz: musicbrainz,
        }
    }

    fn url(&self, path: &str) -> String {
        format!("http://{}/api/v1{path}", self.address)
    }

    /// Opens the channel as the holder of `token`, without saying hello.
    async fn open(&self, token: &str) -> Socket {
        let mut request = format!("ws://{}/api/v1/devices/connect", self.address)
            .into_client_request()
            .unwrap();
        request
            .headers_mut()
            .insert("Authorization", format!("Bearer {token}").parse().unwrap());
        let (socket, _) = tokio_tungstenite::connect_async(request).await.unwrap();
        socket
    }

    /// Connects as the holder of `token` on a `platform`, returning the
    /// socket and the welcome.
    async fn connect(&self, token: &str, platform: &str) -> (Socket, Value) {
        let mut socket = self.open(token).await;
        send(
            &mut socket,
            json!({"type": "hello", "platform": platform, "version": 1}),
        )
        .await;
        let welcome = receive(&mut socket).await;
        assert_eq!(welcome["type"], "welcome", "{welcome}");
        (socket, welcome)
    }

    async fn http(
        &self,
        method: reqwest::Method,
        path: &str,
        token: &str,
        body: Option<Value>,
    ) -> (u16, Value) {
        let mut request = reqwest::Client::new()
            .request(method, self.url(path))
            .bearer_auth(token);
        if let Some(body) = body {
            request = request.json(&body);
        }
        let response = request.send().await.unwrap();
        let status = response.status().as_u16();
        let text = response.text().await.unwrap();
        (
            status,
            serde_json::from_str(&text).unwrap_or(Value::String(text)),
        )
    }
}

async fn send(socket: &mut Socket, frame: Value) {
    socket.send(Message::text(frame.to_string())).await.unwrap();
}

/// The next text frame, failing the test if none comes soon.
async fn receive(socket: &mut Socket) -> Value {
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

/// Waits for the connection to be closed, returning the close code.
async fn closed(socket: &mut Socket) -> Option<u16> {
    loop {
        match tokio::time::timeout(Duration::from_secs(5), socket.next())
            .await
            .expect("the connection to close within 5 seconds")
        {
            Some(Ok(Message::Close(frame))) => return frame.map(|frame| frame.code.into()),
            Some(Ok(_)) => {}
            Some(Err(_)) | None => return None,
        }
    }
}

/// Fails if a text frame arrives within a short while.
async fn quiet(socket: &mut Socket) {
    if let Ok(Some(Ok(Message::Text(text)))) =
        tokio::time::timeout(Duration::from_millis(200), socket.next()).await
    {
        panic!("expected nothing, got {text}");
    }
}

fn queue_entry(title: &str) -> Value {
    json!({"track": {"id": format!("track-{title}"), "title": title}, "album_title": "Album"})
}

fn device<'a>(list: &'a Value, id: &str) -> &'a Value {
    list.as_array()
        .unwrap()
        .iter()
        .find(|device| device["id"] == id)
        .unwrap_or_else(|| panic!("no device {id} in {list}"))
}

#[tokio::test]
async fn devices_of_one_account_see_each_other_come_and_go() {
    let h = Harness::start().await;
    let (mut pc, welcome) = h.connect(ADMIN_TOKEN, "windows").await;
    let pc_id = welcome["device_id"].as_str().unwrap().to_owned();
    let devices = &welcome["devices"];
    assert_eq!(devices.as_array().unwrap().len(), 1, "{devices}");
    assert_eq!(device(devices, &pc_id)["name"], "test harness");
    assert_eq!(device(devices, &pc_id)["online"], true);
    assert_eq!(device(devices, &pc_id)["platform"], "windows");

    let (mut phone, welcome) = h.connect(PHONE_TOKEN, "android").await;
    let phone_id = welcome["device_id"].as_str().unwrap().to_owned();
    assert_eq!(welcome["devices"].as_array().unwrap().len(), 2);
    assert_eq!(device(&welcome["devices"], &pc_id)["online"], true);

    let came = receive(&mut pc).await;
    assert_eq!(came["type"], "device");
    assert_eq!(came["device"]["id"], phone_id.as_str());
    assert_eq!(came["device"]["name"], "Galaxy phone");
    assert_eq!(came["device"]["online"], true);

    phone.close(None).await.unwrap();
    let went = receive(&mut pc).await;
    assert_eq!(went["device"]["id"], phone_id.as_str());
    assert_eq!(went["device"]["online"], false);

    // Someone else's device sees none of them, and is not seen.
    let (_sam, welcome) = h.connect(OTHER_TOKEN, "web").await;
    assert_eq!(welcome["devices"].as_array().unwrap().len(), 1);
    quiet(&mut pc).await;
}

#[tokio::test]
async fn what_a_device_plays_reaches_the_others_and_is_kept() {
    let h = Harness::start().await;
    let (mut pc, _) = h.connect(ADMIN_TOKEN, "windows").await;
    let (mut phone, welcome) = h.connect(PHONE_TOKEN, "android").await;
    let phone_id = welcome["device_id"].as_str().unwrap().to_owned();
    receive(&mut pc).await; // the phone came

    let state = json!({
        "queue": [queue_entry("One"), queue_entry("Two")],
        "queue_version": 3,
        "index": 1,
        "position_ms": 61_000,
        "duration_ms": 200_000,
        "playing": true,
        "repeat": "all",
        "shuffled": false,
        "volume": 0.5,
        "radio": null,
    });
    send(&mut phone, json!({"type": "state", "state": state})).await;
    let told = receive(&mut pc).await;
    assert_eq!(told["device"]["id"], phone_id.as_str());
    assert_eq!(told["device"]["state"]["index"], 1);
    assert_eq!(told["device"]["state"]["queue"][1]["track"]["title"], "Two");
    assert_eq!(told["device"]["state"]["repeat"], "all");
    assert!(told["device"]["updated_ms_ago"].as_u64().unwrap() < 1000);

    // Without a queue: the others are told without one, and the queue
    // already sent is kept.
    send(
        &mut phone,
        json!({"type": "state", "state": {"queue_version": 3, "index": 1, "position_ms": 90_000, "playing": false}}),
    )
    .await;
    let told = receive(&mut pc).await;
    assert_eq!(told["device"]["state"]["playing"], false);
    assert!(told["device"]["state"].get("queue").is_none(), "{told}");
    let (status, list) = h
        .http(reqwest::Method::GET, "/devices", ADMIN_TOKEN, None)
        .await;
    assert_eq!(status, 200);
    let phone_now = device(&list["items"], &phone_id);
    assert_eq!(phone_now["state"]["position_ms"], 90_000);
    assert_eq!(phone_now["state"]["queue"].as_array().unwrap().len(), 2);

    // A device is not told of its own state.
    quiet(&mut phone).await;

    // Gone, it is still listed with what it played, to carry on from.
    phone.close(None).await.unwrap();
    receive(&mut pc).await;
    let (_, list) = h
        .http(reqwest::Method::GET, "/devices", ADMIN_TOKEN, None)
        .await;
    let phone_then = device(&list["items"], &phone_id);
    assert_eq!(phone_then["online"], false);
    assert_eq!(phone_then["state"]["position_ms"], 90_000);
    assert_eq!(
        list["this_device"],
        device(&list["items"], list["this_device"].as_str().unwrap())["id"]
    );

    // And so it is after the server restarts.
    let restarted = AppState {
        devices: std::sync::Arc::new(Devices::new(h.state.db.clone())),
        ..h.state.clone()
    };
    let h2 = Harness::serve(restarted, MockServer::start().await).await;
    let (_, list) = h2
        .http(reqwest::Method::GET, "/devices", ADMIN_TOKEN, None)
        .await;
    let phone_later = device(&list["items"], &phone_id);
    assert_eq!(phone_later["online"], false);
    assert_eq!(phone_later["name"], "Galaxy phone");
    assert_eq!(phone_later["platform"], "android");
    assert_eq!(phone_later["state"]["queue"][0]["track"]["title"], "One");
    assert_eq!(phone_later["state"]["position_ms"], 90_000);

    // The queue is kept apart from the rest, which is written each time.
    let (state, queue): (String, String) = sqlx::query_as(
        "SELECT p.state, q.queue
         FROM playback_state p JOIN playback_queue q USING (session_id)",
    )
    .fetch_one(&h.state.db)
    .await
    .unwrap();
    let state: Value = serde_json::from_str(&state).unwrap();
    assert!(state.get("queue").is_none(), "{state}");
    assert_eq!(state["position_ms"], 90_000);
    let queue: Value = serde_json::from_str(&queue).unwrap();
    assert_eq!(queue.as_array().unwrap().len(), 2);
}

#[tokio::test]
async fn a_song_just_begun_reaches_the_others_at_once() {
    // As a song begins, the app's audio engine can say it is a moment
    // before its start. Refused, the others would hear of the song only
    // when the device next said where it was, up to half a minute later.
    let h = Harness::start().await;
    let (mut pc, _) = h.connect(ADMIN_TOKEN, "windows").await;
    let (mut phone, _) = h.connect(PHONE_TOKEN, "android").await;
    receive(&mut pc).await; // the phone came

    let queue = [queue_entry("One"), queue_entry("Two")];
    send(
        &mut phone,
        json!({"type": "state", "state": {
            "queue": queue, "queue_version": 1, "index": 0,
            "position_ms": 239_000, "duration_ms": 240_000, "playing": true,
        }}),
    )
    .await;
    assert_eq!(receive(&mut pc).await["device"]["state"]["index"], 0);

    let began = std::time::Instant::now();
    send(
        &mut phone,
        json!({"type": "state", "state": {
            "queue_version": 1, "index": 1,
            "position_ms": -19, "duration_ms": 0, "playing": true,
        }}),
    )
    .await;
    let told = receive(&mut pc).await;
    assert!(
        began.elapsed() < Duration::from_secs(1),
        "{:?}",
        began.elapsed()
    );
    assert_eq!(told["device"]["state"]["index"], 1, "{told}");
    assert_eq!(told["device"]["state"]["position_ms"], 0, "{told}");
    // Taken, not refused.
    quiet(&mut phone).await;
}

#[tokio::test]
async fn bad_states_are_refused_and_change_nothing() {
    let h = Harness::start().await;
    let (mut pc, _) = h.connect(ADMIN_TOKEN, "windows").await;
    let (mut phone, _) = h.connect(PHONE_TOKEN, "android").await;
    receive(&mut pc).await;

    for state in [
        json!({"playing": "yes"}),
        json!({"volume": 2.0}),
        json!({"queue": ["not an entry"]}),
        json!({"queue": vec![queue_entry("x"); 2001]}),
    ] {
        send(&mut phone, json!({"type": "state", "state": state})).await;
        let answer = receive(&mut phone).await;
        assert_eq!(answer["type"], "error", "{answer}");
    }
    send(&mut phone, json!("not an object")).await;
    assert_eq!(receive(&mut phone).await["type"], "error");
    quiet(&mut pc).await;
}

#[tokio::test]
async fn commands_go_to_the_device_named_and_only_within_the_account() {
    let h = Harness::start().await;
    let (mut pc, welcome) = h.connect(ADMIN_TOKEN, "windows").await;
    let pc_id = welcome["device_id"].as_str().unwrap().to_owned();
    let (mut phone, welcome) = h.connect(PHONE_TOKEN, "android").await;
    let phone_id = welcome["device_id"].as_str().unwrap().to_owned();
    receive(&mut pc).await;

    send(
        &mut phone,
        json!({"type": "command", "to": pc_id, "id": "c1", "action": "seek", "position_ms": 5000}),
    )
    .await;
    let command = receive(&mut pc).await;
    assert_eq!(command["type"], "command");
    assert_eq!(command["action"], "seek");
    assert_eq!(command["position_ms"], 5000);
    assert_eq!(command["id"], "c1");
    assert_eq!(command["from"], phone_id.as_str());
    assert_eq!(command["from_name"], "Galaxy phone");
    assert!(command.get("to").is_none());

    // To a device that is not there, or not the account's.
    let nowhere = Uuid::now_v7().to_string();
    send(
        &mut phone,
        json!({"type": "command", "to": nowhere, "id": 2, "action": "pause"}),
    )
    .await;
    let failed = receive(&mut phone).await;
    assert_eq!(failed["type"], "command_failed");
    assert_eq!(failed["id"], 2);
    assert_eq!(failed["reason"], "unknown_device");

    let (mut sam, _) = h.connect(OTHER_TOKEN, "web").await;
    send(
        &mut sam,
        json!({"type": "command", "to": pc_id, "id": 3, "action": "pause"}),
    )
    .await;
    assert_eq!(receive(&mut sam).await["reason"], "unknown_device");
    quiet(&mut pc).await;

    // To one of the account's devices that has gone.
    phone.close(None).await.unwrap();
    receive(&mut pc).await;
    send(
        &mut pc,
        json!({"type": "command", "to": phone_id, "id": 4, "action": "pause"}),
    )
    .await;
    let failed = receive(&mut pc).await;
    assert_eq!(failed["type"], "command_failed");
    assert_eq!(failed["reason"], "offline");

    // A command must say what to do.
    send(&mut pc, json!({"type": "command", "to": phone_id, "id": 5})).await;
    assert_eq!(receive(&mut pc).await["type"], "error");
}

#[tokio::test]
async fn commands_are_dated_by_the_server_whose_time_the_welcome_gives() {
    let h = Harness::start().await;
    let (mut pc, welcome) = h.connect(ADMIN_TOKEN, "windows").await;
    let pc_id = welcome["device_id"].as_str().unwrap().to_owned();
    let welcomed_at = welcome["now"].as_i64().expect("the server's time");
    let (mut phone, _) = h.connect(PHONE_TOKEN, "android").await;
    receive(&mut pc).await;

    // What the sender claims is not believed: an old command must not pass
    // for a new one, nor a new one for an old.
    send(
        &mut phone,
        json!({"type": "command", "to": pc_id, "id": "c1", "action": "resume", "sent_at": 5}),
    )
    .await;
    let command = receive(&mut pc).await;
    let sent_at = command["sent_at"].as_i64().expect("when it was sent");
    assert!(
        (welcomed_at..welcomed_at + 60_000).contains(&sent_at),
        "{command}"
    );
}

#[tokio::test]
async fn an_answer_to_a_command_is_passed_back_like_any_command() {
    let h = Harness::start().await;
    let (mut pc, welcome) = h.connect(ADMIN_TOKEN, "windows").await;
    let pc_id = welcome["device_id"].as_str().unwrap().to_owned();
    let (mut phone, welcome) = h.connect(PHONE_TOKEN, "android").await;
    let phone_id = welcome["device_id"].as_str().unwrap().to_owned();
    receive(&mut pc).await;

    send(
        &mut phone,
        json!({"type": "command", "to": pc_id, "id": "c1", "action": "play", "answers": true}),
    )
    .await;
    let command = receive(&mut pc).await;
    assert_eq!(command["answers"], true);

    send(
        &mut pc,
        json!({"type": "command", "to": phone_id, "id": "a1", "action": "answer", "re": "c1", "problem": "Asleep."}),
    )
    .await;
    let answer = receive(&mut phone).await;
    assert_eq!(answer["action"], "answer");
    assert_eq!(answer["re"], "c1");
    assert_eq!(answer["problem"], "Asleep.");
    assert_eq!(answer["from"], pc_id.as_str());
}

#[tokio::test]
async fn why_a_device_could_not_play_reaches_the_others_until_it_can() {
    let h = Harness::start().await;
    let (mut pc, _) = h.connect(ADMIN_TOKEN, "windows").await;
    let (mut phone, _) = h.connect(PHONE_TOKEN, "android").await;
    receive(&mut pc).await;

    send(
        &mut phone,
        json!({"type": "state", "state": {"queue": [queue_entry("One")], "error": "No audio."}}),
    )
    .await;
    assert_eq!(receive(&mut pc).await["device"]["state"]["error"], "No audio.");

    // Left out, as a device from before errors were told always does, it is
    // over.
    send(
        &mut phone,
        json!({"type": "state", "state": {"playing": true}}),
    )
    .await;
    let told = receive(&mut pc).await;
    assert!(told["device"]["state"].get("error").is_none(), "{told}");

    send(
        &mut phone,
        json!({"type": "state", "state": {"error": "x".repeat(1001)}}),
    )
    .await;
    assert_eq!(receive(&mut phone).await["type"], "error");
    quiet(&mut pc).await;
}

#[tokio::test]
async fn a_second_connection_of_a_device_replaces_the_first() {
    let h = Harness::start().await;
    let (mut first, _) = h.connect(ADMIN_TOKEN, "windows").await;
    let (mut phone, _) = h.connect(PHONE_TOKEN, "android").await;
    receive(&mut first).await;

    let (_second, welcome) = h.connect(ADMIN_TOKEN, "windows").await;
    assert_eq!(receive(&mut first).await["type"], "replaced");
    assert_eq!(closed(&mut first).await, Some(4000));
    // The device stays online throughout.
    let pc_id = welcome["device_id"].as_str().unwrap();
    let told = receive(&mut phone).await;
    assert_eq!(told["device"]["id"], pc_id);
    assert_eq!(told["device"]["online"], true);
    quiet(&mut phone).await;
}

#[tokio::test]
async fn signing_out_closes_the_connection_and_tells_the_others() {
    let h = Harness::start().await;
    let (mut pc, _) = h.connect(ADMIN_TOKEN, "windows").await;
    let (mut phone, welcome) = h.connect(PHONE_TOKEN, "android").await;
    let phone_id = welcome["device_id"].as_str().unwrap().to_owned();
    receive(&mut pc).await;
    send(
        &mut phone,
        json!({"type": "state", "state": {"queue": [queue_entry("One")], "playing": true}}),
    )
    .await;
    receive(&mut pc).await;

    let (status, _) = h
        .http(reqwest::Method::POST, "/auth/sign-out", PHONE_TOKEN, None)
        .await;
    assert_eq!(status, 204);
    assert_eq!(closed(&mut phone).await, Some(4001));
    let removed = receive(&mut pc).await;
    assert_eq!(removed["type"], "device_removed");
    assert_eq!(removed["id"], phone_id.as_str());
    let (_, list) = h
        .http(reqwest::Method::GET, "/devices", ADMIN_TOKEN, None)
        .await;
    assert_eq!(list["items"].as_array().unwrap().len(), 1, "{list}");

    // Its saved state went with the session.
    let saved: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM playback_state")
        .fetch_one(&h.state.db)
        .await
        .unwrap();
    assert_eq!(saved, 0);
}

#[tokio::test]
async fn an_offline_device_can_be_removed_until_it_connects_again() {
    let h = Harness::start().await;
    let (mut pc, _) = h.connect(ADMIN_TOKEN, "windows").await;
    let (mut phone, welcome) = h.connect(PHONE_TOKEN, "android").await;
    let phone_id = welcome["device_id"].as_str().unwrap().to_owned();
    receive(&mut pc).await;
    send(
        &mut phone,
        json!({"type": "state", "state": {"queue": [queue_entry("One")], "playing": true}}),
    )
    .await;
    receive(&mut pc).await;
    phone.close(None).await.unwrap();
    assert_eq!(receive(&mut pc).await["device"]["online"], false);

    let (status, body) = h
        .http(
            reqwest::Method::DELETE,
            &format!("/devices/{phone_id}"),
            ADMIN_TOKEN,
            None,
        )
        .await;
    assert_eq!(status, 204, "{body}");
    let removed = receive(&mut pc).await;
    assert_eq!(removed["type"], "device_removed");
    assert_eq!(removed["id"], phone_id.as_str());
    assert_eq!(removed["reason"], "removed");
    let (_, list) = h
        .http(reqwest::Method::GET, "/devices", ADMIN_TOKEN, None)
        .await;
    assert_eq!(list["items"].as_array().unwrap().len(), 1, "{list}");

    // What it played is forgotten, so it stays off the list after a
    // restart; but it is still signed in.
    let saved: (i64, i64) = sqlx::query_as(
        "SELECT (SELECT COUNT(*) FROM playback_state), (SELECT COUNT(*) FROM playback_queue)",
    )
    .fetch_one(&h.state.db)
    .await
    .unwrap();
    assert_eq!(saved, (0, 0));
    let restarted = AppState {
        devices: std::sync::Arc::new(Devices::new(h.state.db.clone())),
        ..h.state.clone()
    };
    let h2 = Harness::serve(restarted, MockServer::start().await).await;
    let (_, list) = h2
        .http(reqwest::Method::GET, "/devices", ADMIN_TOKEN, None)
        .await;
    assert_eq!(list["items"].as_array().unwrap().len(), 0, "{list}");
    let (status, _) = h
        .http(reqwest::Method::GET, "/auth/me", PHONE_TOKEN, None)
        .await;
    assert_eq!(status, 200);

    // Connecting again, it is back as usual.
    let (mut phone, _) = h.connect(PHONE_TOKEN, "android").await;
    let back = receive(&mut pc).await;
    assert_eq!(back["type"], "device");
    assert_eq!(back["device"]["id"], phone_id.as_str());
    assert_eq!(back["device"]["online"], true);
    send(
        &mut phone,
        json!({"type": "state", "state": {"queue": [queue_entry("Two")], "playing": false}}),
    )
    .await;
    receive(&mut pc).await;
    let (_, list) = h
        .http(reqwest::Method::GET, "/devices", ADMIN_TOKEN, None)
        .await;
    let phone_now = device(&list["items"], &phone_id);
    assert_eq!(phone_now["state"]["queue"][0]["track"]["title"], "Two");
}

#[tokio::test]
async fn only_an_offline_device_of_ones_own_can_be_removed() {
    let h = Harness::start().await;
    let (_pc, welcome) = h.connect(ADMIN_TOKEN, "windows").await;
    let pc_id = welcome["device_id"].as_str().unwrap().to_owned();
    let (phone, welcome) = h.connect(PHONE_TOKEN, "android").await;
    let phone_id = welcome["device_id"].as_str().unwrap().to_owned();
    let delete = |token: &'static str, id: String| {
        let h = &h;
        async move {
            h.http(
                reqwest::Method::DELETE,
                &format!("/devices/{id}"),
                token,
                None,
            )
            .await
        }
    };

    // Online, it would come straight back; so would the device asking.
    for id in [&phone_id, &pc_id] {
        let (status, body) = delete(ADMIN_TOKEN, id.clone()).await;
        assert_eq!(status, 409, "{body}");
        assert_eq!(body["error"]["code"], "device_online");
    }
    drop(phone);

    // Someone else's device is not there to remove, online or not.
    let (mut sam, welcome) = h.connect(OTHER_TOKEN, "web").await;
    let sam_id = welcome["device_id"].as_str().unwrap().to_owned();
    send(
        &mut sam,
        json!({"type": "state", "state": {"queue": [queue_entry("One")], "playing": true}}),
    )
    .await;
    quiet(&mut sam).await;
    sam.close(None).await.unwrap();
    let (status, body) = delete(ADMIN_TOKEN, sam_id.clone()).await;
    assert_eq!(status, 404, "{body}");
    let (status, body) = delete(ADMIN_TOKEN, Uuid::nil().to_string()).await;
    assert_eq!(status, 404, "{body}");
    let (_, list) = h
        .http(reqwest::Method::GET, "/devices", OTHER_TOKEN, None)
        .await;
    assert_eq!(device(&list["items"], &sam_id)["state"]["queue"][0]["track"]["title"], "One");

    // Signed out, nothing is removed.
    let response = reqwest::Client::new()
        .delete(h.url(&format!("/devices/{phone_id}")))
        .send()
        .await
        .unwrap();
    assert_eq!(response.status().as_u16(), 401);
    let (status, _) = delete("not-a-token", phone_id.clone()).await;
    assert_eq!(status, 401);
    let (status, _) = delete(ADMIN_TOKEN, phone_id).await;
    assert_eq!(status, 204);
}

#[tokio::test]
async fn a_device_out_of_sight_says_it_is_asleep_until_it_is_back() {
    let h = Harness::start().await;
    let (mut pc, _) = h.connect(ADMIN_TOKEN, "windows").await;
    let (mut phone, welcome) = h.connect(PHONE_TOKEN, "web").await;
    let phone_id = welcome["device_id"].as_str().unwrap().to_owned();
    // Awake, it says nothing of it.
    let came = receive(&mut pc).await;
    assert!(came["device"].get("asleep").is_none(), "{came}");

    send(&mut phone, json!({"type": "asleep", "asleep": true})).await;
    let told = receive(&mut pc).await;
    assert_eq!(told["device"]["id"], phone_id.as_str());
    assert_eq!(told["device"]["asleep"], true);
    assert_eq!(told["device"]["online"], true);
    let (_, list) = h
        .http(reqwest::Method::GET, "/devices", ADMIN_TOKEN, None)
        .await;
    assert_eq!(device(&list["items"], &phone_id)["asleep"], true);
    // Said again, it is no news.
    send(&mut phone, json!({"type": "asleep", "asleep": true})).await;
    quiet(&mut pc).await;
    quiet(&mut phone).await;

    send(&mut phone, json!({"type": "asleep", "asleep": false})).await;
    let told = receive(&mut pc).await;
    assert!(told["device"].get("asleep").is_none(), "{told}");

    // A new connection starts out awake, and one gone is not asleep.
    send(&mut phone, json!({"type": "asleep", "asleep": true})).await;
    receive(&mut pc).await;
    let (_phone, _) = h.connect(PHONE_TOKEN, "web").await;
    let back = receive(&mut pc).await;
    assert_eq!(back["device"]["online"], true);
    assert!(back["device"].get("asleep").is_none(), "{back}");
    let (_, welcome) = h.connect(ADMIN_TOKEN, "windows").await;
    assert!(device(&welcome["devices"], &phone_id).get("asleep").is_none());
}

#[tokio::test]
async fn a_device_can_be_renamed() {
    let h = Harness::start().await;
    let (mut pc, _) = h.connect(ADMIN_TOKEN, "windows").await;
    let (_phone, welcome) = h.connect(PHONE_TOKEN, "android").await;
    let phone_id = welcome["device_id"].as_str().unwrap().to_owned();
    receive(&mut pc).await;

    let (status, renamed) = h
        .http(
            reqwest::Method::PUT,
            "/devices/this",
            PHONE_TOKEN,
            Some(json!({"name": "  Kitchen  "})),
        )
        .await;
    assert_eq!(status, 200, "{renamed}");
    assert_eq!(renamed["name"], "Kitchen");
    assert_eq!(renamed["id"], phone_id.as_str());
    let told = receive(&mut pc).await;
    assert_eq!(told["device"]["name"], "Kitchen");

    let (status, _) = h
        .http(
            reqwest::Method::PUT,
            "/devices/this",
            PHONE_TOKEN,
            Some(json!({"name": "  "})),
        )
        .await;
    assert_eq!(status, 400);
}

#[tokio::test]
async fn the_channel_needs_a_sign_in_and_a_hello() {
    let h = Harness::start().await;
    let request = format!("ws://{}/api/v1/devices/connect", h.address)
        .into_client_request()
        .unwrap();
    let refused = tokio_tungstenite::connect_async(request).await.unwrap_err();
    assert!(refused.to_string().contains("401"), "{refused}");

    let mut socket = h.open(ADMIN_TOKEN).await;
    send(&mut socket, json!({"type": "state", "state": {}})).await;
    assert_eq!(closed(&mut socket).await, Some(4002));
}

#[tokio::test]
async fn a_browser_may_connect_only_from_a_page_of_the_server() {
    let h = Harness::start().await;
    let open = |origin: Option<String>| {
        let mut request = format!("ws://{}/api/v1/devices/connect", h.address)
            .into_client_request()
            .unwrap();
        let headers = request.headers_mut();
        headers.insert(
            "Cookie",
            format!("modulo_session={ADMIN_TOKEN}").parse().unwrap(),
        );
        if let Some(origin) = origin {
            headers.insert("Origin", origin.parse().unwrap());
        }
        tokio_tungstenite::connect_async(request)
    };

    let refused = open(Some("https://evil.example".to_owned()))
        .await
        .unwrap_err();
    assert!(refused.to_string().contains("403"), "{refused}");
    let refused = open(None).await.unwrap_err();
    assert!(refused.to_string().contains("403"), "{refused}");

    let (mut socket, _) = open(Some(format!("http://{}", h.address))).await.unwrap();
    send(&mut socket, json!({"type": "hello", "platform": "web"})).await;
    assert_eq!(receive(&mut socket).await["type"], "welcome");
}

#[tokio::test]
async fn deleting_an_account_closes_its_devices_connections() {
    let h = Harness::start().await;
    let (mut sam, _) = h.connect(OTHER_TOKEN, "web").await;
    let (_, users) = h
        .http(reqwest::Method::GET, "/users", ADMIN_TOKEN, None)
        .await;
    let sam_id = users["items"]
        .as_array()
        .unwrap()
        .iter()
        .find(|user| user["username"] == "sam")
        .unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let (status, _) = h
        .http(
            reqwest::Method::DELETE,
            &format!("/users/{sam_id}"),
            ADMIN_TOKEN,
            None,
        )
        .await;
    assert_eq!(status, 204);
    assert_eq!(closed(&mut sam).await, Some(4001));
}
