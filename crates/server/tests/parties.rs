//! Listen parties: one device's music heard by other accounts' devices in
//! step, over the devices channel of a real listening server.

mod common;

use std::net::SocketAddr;
use std::time::Duration;

use futures_util::{SinkExt, StreamExt};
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

/// The host's second device.
const PHONE_TOKEN: &str = "phone-token";
/// Sam's two devices.
const SAM_TOKEN: &str = "sam-token";
const SAM_PHONE_TOKEN: &str = "sam-phone-token";
/// Alex, who is not invited.
const ALEX_TOKEN: &str = "alex-token";

struct Harness {
    address: SocketAddr,
    state: AppState,
    sam: Uuid,
    alex: Uuid,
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
        auth::store::create_session(&state.db, admin.id, &auth::hash_token(PHONE_TOKEN), "Phone")
            .await
            .unwrap();
        let sam = auth::store::create_user(&state.db, "sam", "!", false)
            .await
            .unwrap();
        for (token, name) in [
            (SAM_TOKEN, "Sam's laptop"),
            (SAM_PHONE_TOKEN, "Sam's phone"),
        ] {
            auth::store::create_session(&state.db, sam.id, &auth::hash_token(token), name)
                .await
                .unwrap();
        }
        let alex = auth::store::create_user(&state.db, "alex", "!", false)
            .await
            .unwrap();
        auth::store::create_session(&state.db, alex.id, &auth::hash_token(ALEX_TOKEN), "Alex's")
            .await
            .unwrap();

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let app = api::router(state.clone()).into_make_service_with_connect_info::<SocketAddr>();
        tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
        Self {
            address,
            state,
            sam: sam.id,
            alex: alex.id,
            _musicbrainz: musicbrainz,
        }
    }

    /// Connects as the holder of `token`, returning the socket, the
    /// device's ID and the welcome.
    async fn connect(&self, token: &str) -> (Socket, String, Value) {
        let mut request = format!("ws://{}/api/v1/devices/connect", self.address)
            .into_client_request()
            .unwrap();
        request
            .headers_mut()
            .insert("Authorization", format!("Bearer {token}").parse().unwrap());
        let (mut socket, _) = tokio_tungstenite::connect_async(request).await.unwrap();
        send(
            &mut socket,
            json!({"type": "hello", "platform": "web", "version": 1}),
        )
        .await;
        let welcome = receive(&mut socket).await;
        assert_eq!(welcome["type"], "welcome", "{welcome}");
        let id = welcome["device_id"].as_str().unwrap().to_owned();
        (socket, id, welcome)
    }

    async fn accounts(&self, token: &str) -> Value {
        reqwest::Client::new()
            .get(format!("http://{}/api/v1/accounts", self.address))
            .bearer_auth(token)
            .send()
            .await
            .unwrap()
            .json()
            .await
            .unwrap()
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

/// The next frame of `kind`, passing over any other.
async fn receive_a(socket: &mut Socket, kind: &str) -> Value {
    loop {
        let frame = receive(socket).await;
        if frame["type"] == kind {
            return frame;
        }
    }
}

/// Fails if a text frame of `kind` arrives within a short while.
async fn none_of(socket: &mut Socket, kind: &str) {
    let deadline = tokio::time::Instant::now() + Duration::from_millis(300);
    while let Ok(Some(Ok(message))) = tokio::time::timeout_at(deadline, socket.next()).await {
        if let Message::Text(text) = message {
            let frame: Value = serde_json::from_str(&text).unwrap();
            assert_ne!(frame["type"], kind, "expected no {kind}, got {frame}");
        }
    }
}

fn queue_entry(title: &str) -> Value {
    json!({"track": {"id": format!("track-{title}"), "title": title}})
}

fn person<'a>(party: &'a Value, username: &str) -> &'a Value {
    party["people"]
        .as_array()
        .unwrap()
        .iter()
        .find(|person| person["username"] == username)
        .unwrap_or_else(|| panic!("no {username} in {party}"))
}

/// The host's PC hosting a party with `mode`, Sam invited, and Sam's laptop
/// listening. Returns the PC's socket and ID, the party's ID, and Sam's
/// laptop's socket and ID.
async fn party_with_sam(h: &Harness, mode: &str) -> (Socket, String, String, Socket, String) {
    let (mut pc, pc_id, _) = h.connect(ADMIN_TOKEN).await;
    let (mut sam, sam_id, _) = h.connect(SAM_TOKEN).await;
    send(&mut pc, json!({"type": "party_start", "mode": mode})).await;
    let started = receive_a(&mut pc, "party").await;
    let party = started["party"]["id"].as_str().unwrap().to_owned();
    send(
        &mut pc,
        json!({"type": "party_invite", "accounts": [h.sam]}),
    )
    .await;
    receive_a(&mut sam, "party_invited").await;
    send(&mut sam, json!({"type": "party_join", "party": party})).await;
    receive_a(&mut sam, "party").await;
    receive_a(&mut pc, "party").await; // invited
    receive_a(&mut pc, "party").await; // listening
    (pc, pc_id, party, sam, sam_id)
}

#[tokio::test]
async fn a_party_is_started_and_those_invited_join_it() {
    let h = Harness::start().await;
    let (mut pc, pc_id, _) = h.connect(ADMIN_TOKEN).await;
    let (mut sam, _, _) = h.connect(SAM_TOKEN).await;
    let (mut sam_phone, _, _) = h.connect(SAM_PHONE_TOKEN).await;
    send(
        &mut pc,
        json!({"type": "state", "state": {
            "queue": [queue_entry("Airbag"), queue_entry("Lucky")],
            "queue_version": 2, "index": 1, "position_ms": 30_000,
            "position_at": 1_700_000_000_000_i64, "playing": true,
        }}),
    )
    .await;

    send(&mut pc, json!({"type": "party_start", "mode": "add"})).await;
    let started = receive_a(&mut pc, "party").await;
    let party = started["party"]["id"].as_str().unwrap().to_owned();
    assert_eq!(started["party"]["host"]["username"], ADMIN_USERNAME);
    assert_eq!(started["party"]["host"]["device_id"], pc_id.as_str());
    assert_eq!(started["party"]["mode"], "add");
    assert_eq!(started["party"]["people"], json!([]));

    // Every device of each account invited hears of it.
    send(
        &mut pc,
        json!({"type": "party_invite", "accounts": [h.sam]}),
    )
    .await;
    for socket in [&mut sam, &mut sam_phone] {
        let invited = receive_a(socket, "party_invited").await;
        assert_eq!(invited["party"]["id"], party.as_str());
        assert_eq!(invited["party"]["host"]["username"], ADMIN_USERNAME);
        // What the host plays is for those listening.
        assert!(invited["party"].get("state").is_none(), "{invited}");
    }
    let told = receive_a(&mut pc, "party").await;
    assert_eq!(person(&told["party"], "sam")["listening"], false);

    // Joined, the device is told what the host plays, queue and all.
    send(&mut sam, json!({"type": "party_join", "party": party})).await;
    let joined = receive_a(&mut sam, "party").await;
    assert_eq!(joined["party"]["id"], party.as_str());
    assert_eq!(joined["party"]["state"]["index"], 1);
    assert_eq!(
        joined["party"]["state"]["queue"][1]["track"]["title"],
        "Lucky"
    );
    assert_eq!(
        joined["party"]["state"]["position_at"],
        1_700_000_000_000_i64
    );
    assert!(joined["party"]["updated_ms_ago"].as_u64().unwrap() < 5000);
    let told = receive_a(&mut pc, "party").await;
    assert_eq!(person(&told["party"], "sam")["listening"], true);
    assert_eq!(person(&told["party"], "sam")["online"], true);
}

#[tokio::test]
async fn what_the_host_plays_reaches_those_listening() {
    let h = Harness::start().await;
    let (mut pc, _, party, mut sam, _) = party_with_sam(&h, "host").await;
    let (mut phone, _, _) = h.connect(PHONE_TOKEN).await;

    send(
        &mut pc,
        json!({"type": "state", "state": {
            "queue": [queue_entry("Airbag")], "queue_version": 1,
            "position_ms": 1000, "position_at": 5, "playing": true,
        }}),
    )
    .await;
    let heard = receive_a(&mut sam, "party_state").await;
    assert_eq!(heard["party"], party.as_str());
    assert_eq!(heard["state"]["queue"][0]["track"]["title"], "Airbag");
    assert_eq!(heard["state"]["position_at"], 5);
    assert_eq!(heard["updated_ms_ago"], 0);

    // Without its queue when the host sent none.
    send(
        &mut pc,
        json!({"type": "state", "state": {"queue_version": 1, "position_ms": 9000, "playing": false}}),
    )
    .await;
    let heard = receive_a(&mut sam, "party_state").await;
    assert_eq!(heard["state"]["playing"], false);
    assert!(heard["state"].get("queue").is_none(), "{heard}");

    // The host's own other devices hear of it as always, and only so.
    receive_a(&mut phone, "device").await;
    none_of(&mut phone, "party_state").await;
    // Nor does what a member plays go back to the host.
    send(
        &mut sam,
        json!({"type": "state", "state": {"queue_version": 1, "playing": true}}),
    )
    .await;
    none_of(&mut pc, "party_state").await;
}

#[tokio::test]
async fn only_those_invited_join_and_only_parties_that_are_on() {
    let h = Harness::start().await;
    let (_pc, _, party, _sam, _) = party_with_sam(&h, "host").await;
    let (mut alex, _, _) = h.connect(ALEX_TOKEN).await;
    send(&mut alex, json!({"type": "party_join", "party": party})).await;
    let refused = receive_a(&mut alex, "party_refused").await;
    assert_eq!(refused["reason"], "not_invited");

    send(
        &mut alex,
        json!({"type": "party_join", "party": Uuid::now_v7()}),
    )
    .await;
    assert_eq!(
        receive_a(&mut alex, "party_refused").await["reason"],
        "ended"
    );

    // Only the host changes the party.
    send(&mut alex, json!({"type": "party_mode", "mode": "everyone"})).await;
    assert_eq!(
        receive_a(&mut alex, "party_refused").await["reason"],
        "not_host"
    );
    send(&mut alex, json!({"type": "party_start", "mode": "dance"})).await;
    assert_eq!(receive_a(&mut alex, "error").await["type"], "error");
}

#[tokio::test]
async fn what_members_may_do_is_up_to_the_host() {
    let h = Harness::start().await;
    let (mut pc, pc_id, party, mut sam, sam_id) = party_with_sam(&h, "host").await;
    let command = |id: u32, action: &str| json!({"type": "command", "to": pc_id, "id": id, "action": action, "items": []});

    // Only the host: nothing.
    send(&mut sam, command(1, "pause")).await;
    let failed = receive_a(&mut sam, "command_failed").await;
    assert_eq!(failed["reason"], "not_allowed");
    assert_eq!(failed["id"], 1);

    // Adding songs, and only that.
    send(&mut pc, json!({"type": "party_mode", "mode": "add"})).await;
    let told = receive_a(&mut sam, "party").await;
    assert_eq!(told["party"]["mode"], "add");
    send(&mut sam, command(2, "enqueue")).await;
    let came = receive_a(&mut pc, "command").await;
    assert_eq!(came["action"], "enqueue");
    assert_eq!(came["from"], sam_id.as_str());
    assert_eq!(came["from_name"], "sam");
    assert_eq!(came["party"], party.as_str());
    send(&mut sam, command(3, "next")).await;
    assert_eq!(
        receive_a(&mut sam, "command_failed").await["reason"],
        "not_allowed"
    );

    // Everyone: all but the host's volume.
    send(&mut pc, json!({"type": "party_mode", "mode": "everyone"})).await;
    send(&mut sam, command(4, "pause")).await;
    assert_eq!(receive_a(&mut pc, "command").await["action"], "pause");
    send(&mut sam, command(5, "volume")).await;
    assert_eq!(
        receive_a(&mut sam, "command_failed").await["reason"],
        "not_allowed"
    );

    // The host's device answers; it commands nothing of a member's.
    send(
        &mut pc,
        json!({"type": "command", "to": sam_id, "id": 9, "action": "answer", "re": 4}),
    )
    .await;
    let answer = receive_a(&mut sam, "command").await;
    assert_eq!(answer["action"], "answer");
    assert_eq!(answer["re"], 4);
    send(
        &mut pc,
        json!({"type": "command", "to": sam_id, "id": 10, "action": "pause"}),
    )
    .await;
    assert_eq!(
        receive_a(&mut pc, "command_failed").await["reason"],
        "not_allowed"
    );

    // Someone not in it reaches nobody.
    let (mut alex, _, _) = h.connect(ALEX_TOKEN).await;
    send(&mut alex, command(11, "enqueue")).await;
    assert_eq!(
        receive_a(&mut alex, "command_failed").await["reason"],
        "unknown_device"
    );
}

#[tokio::test]
async fn members_leave_are_removed_and_the_host_ends_it() {
    let h = Harness::start().await;
    let (mut pc, _, party, mut sam, _) = party_with_sam(&h, "host").await;
    let (mut sam_phone, _, _) = h.connect(SAM_PHONE_TOKEN).await;

    send(&mut sam, json!({"type": "party_leave"})).await;
    let ended = receive_a(&mut sam, "party_ended").await;
    assert_eq!(ended["reason"], "left");
    let told = receive_a(&mut pc, "party").await;
    assert_eq!(person(&told["party"], "sam")["listening"], false);

    // Joining from another device of the account moves it there.
    send(&mut sam, json!({"type": "party_join", "party": party})).await;
    receive_a(&mut sam, "party").await;
    send(
        &mut sam_phone,
        json!({"type": "party_join", "party": party}),
    )
    .await;
    assert_eq!(receive_a(&mut sam, "party_ended").await["reason"], "moved");
    receive_a(&mut sam_phone, "party").await;

    // Removed, every device of the account hears so.
    send(&mut pc, json!({"type": "party_remove", "account": h.sam})).await;
    assert_eq!(
        receive_a(&mut sam_phone, "party_ended").await["reason"],
        "removed"
    );
    assert_eq!(
        receive_a(&mut sam, "party_ended").await["reason"],
        "removed"
    );
    // The host hears of it, after what came before.
    loop {
        let told = receive_a(&mut pc, "party").await;
        if told["party"]["people"] == json!([]) {
            break;
        }
    }

    // Ended, it is gone for everyone invited.
    send(
        &mut pc,
        json!({"type": "party_invite", "accounts": [h.sam, h.alex]}),
    )
    .await;
    receive_a(&mut sam, "party_invited").await;
    send(&mut pc, json!({"type": "party_end"})).await;
    assert_eq!(receive_a(&mut pc, "party_ended").await["reason"], "ended");
    assert_eq!(receive_a(&mut sam, "party_ended").await["reason"], "ended");
    send(&mut pc, json!({"type": "party_mode", "mode": "add"})).await;
    assert_eq!(
        receive_a(&mut pc, "party_refused").await["reason"],
        "not_host"
    );
}

#[tokio::test]
async fn a_party_waits_a_while_for_its_host_and_then_ends() {
    let h = Harness::start().await;
    h.state.devices.set_party_grace(Duration::from_millis(1500));
    let (pc, _, _, mut sam, _) = party_with_sam(&h, "host").await;

    // Back in time: it goes on.
    drop(pc);
    let told = receive_a(&mut sam, "party").await;
    assert_eq!(told["party"]["host"]["online"], false);
    let (_pc, _, welcome) = h.connect(ADMIN_TOKEN).await;
    assert_eq!(welcome["party"]["host"]["online"], true);
    let told = receive_a(&mut sam, "party").await;
    assert_eq!(told["party"]["host"]["online"], true);
    none_of(&mut sam, "party_ended").await;
    tokio::time::sleep(Duration::from_millis(1600)).await;
    none_of(&mut sam, "party_ended").await;

    // Gone for good.
    h.state.devices.set_party_grace(Duration::from_millis(200));
    drop(_pc);
    receive_a(&mut sam, "party").await;
    let ended = receive_a(&mut sam, "party_ended").await;
    assert_eq!(ended["reason"], "host_gone");
}

#[tokio::test]
async fn a_device_connecting_again_is_told_its_party_and_invitations() {
    let h = Harness::start().await;
    let (mut pc, _, party, sam, _) = party_with_sam(&h, "everyone").await;
    drop(sam);
    receive_a(&mut pc, "party").await; // sam away
    let (_sam, _, welcome) = h.connect(SAM_TOKEN).await;
    assert_eq!(welcome["party"]["id"], party.as_str());
    assert_eq!(welcome["party"]["mode"], "everyone");
    assert_eq!(welcome["invites"], json!([]));
    // The host hears the member is back.
    let told = receive_a(&mut pc, "party").await;
    assert_eq!(person(&told["party"], "sam")["online"], true);

    // Another device of the account is not in it, but may join there.
    let (_phone, _, welcome) = h.connect(SAM_PHONE_TOKEN).await;
    assert_eq!(welcome["party"], Value::Null);
    assert_eq!(welcome["invites"], json!([]));

    send(
        &mut pc,
        json!({"type": "party_invite", "accounts": [h.alex]}),
    )
    .await;
    receive_a(&mut pc, "party").await;
    let (_alex, _, welcome) = h.connect(ALEX_TOKEN).await;
    assert_eq!(welcome["invites"][0]["id"], party.as_str());
    assert_eq!(welcome["party"], Value::Null);
}

#[tokio::test]
async fn what_is_sent_reaches_every_device_of_whom_it_is_sent_to() {
    let h = Harness::start().await;
    common::mount_album(&h._musicbrainz).await;
    let client = reqwest::Client::new();
    let url = |path: &str| format!("http://{}/api/v1{path}", h.address);
    let album: Value = client
        .post(url("/catalog/albums"))
        .bearer_auth(ADMIN_TOKEN)
        .json(&json!({ "musicbrainz_id": common::ALBUM }))
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    let (mut sam, _, _) = h.connect(SAM_TOKEN).await;
    let (mut sam_phone, _, _) = h.connect(SAM_PHONE_TOKEN).await;
    let (mut pc, _, _) = h.connect(ADMIN_TOKEN).await;

    let status = client
        .post(url("/sends"))
        .bearer_auth(ADMIN_TOKEN)
        .json(&json!({ "to": [h.sam], "kind": "album", "id": album["id"] }))
        .send()
        .await
        .unwrap()
        .status();
    assert_eq!(status, 204);
    for socket in [&mut sam, &mut sam_phone] {
        let sent = receive_a(socket, "sent").await;
        assert_eq!(sent["send"]["kind"], "album");
        assert_eq!(sent["send"]["from"]["username"], ADMIN_USERNAME);
        assert_eq!(sent["send"]["album"]["id"], album["id"]);
    }
    none_of(&mut pc, "sent").await;
}

#[tokio::test]
async fn the_clock_says_the_servers_time() {
    let h = Harness::start().await;
    let (mut pc, _, _) = h.connect(ADMIN_TOKEN).await;
    send(&mut pc, json!({"type": "clock", "t": 123})).await;
    let clock = receive_a(&mut pc, "clock").await;
    assert_eq!(clock["t"], 123);
    let now = modulo_server::devices::now_ms();
    let said = clock["now"].as_i64().unwrap();
    assert!((now - said).abs() < 5000, "{said} against {now}");
}

#[tokio::test]
async fn disabled_accounts_are_neither_listed_nor_invited() {
    let h = Harness::start().await;
    sqlx::query("UPDATE account SET disabled = 1 WHERE id = ?")
        .bind(h.alex)
        .execute(&h.state.db)
        .await
        .unwrap();
    let accounts = h.accounts(ADMIN_TOKEN).await;
    let names: Vec<&str> = accounts
        .as_array()
        .or_else(|| accounts["items"].as_array())
        .unwrap()
        .iter()
        .map(|person| person["username"].as_str().unwrap())
        .collect();
    assert_eq!(names, ["sam"]);

    let (mut pc, _, _) = h.connect(ADMIN_TOKEN).await;
    send(&mut pc, json!({"type": "party_start"})).await;
    receive_a(&mut pc, "party").await;
    send(
        &mut pc,
        json!({"type": "party_invite", "accounts": [h.alex, h.sam]}),
    )
    .await;
    let told = receive_a(&mut pc, "party").await;
    let people = told["party"]["people"].as_array().unwrap();
    assert_eq!(people.len(), 1, "{told}");
    assert_eq!(people[0]["username"], "sam");
}
