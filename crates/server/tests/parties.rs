//! Listen parties: one device's music heard in step by other accounts'
//! devices, joined with the party's code, over the devices channel of a
//! real listening server.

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
use wiremock::MockServer;

use common::{ADMIN_TOKEN, ADMIN_USERNAME};

type Socket = WebSocketStream<MaybeTlsStream<TcpStream>>;

/// The host's second device.
const PHONE_TOKEN: &str = "phone-token";
/// Sam's two devices.
const SAM_TOKEN: &str = "sam-token";
const SAM_PHONE_TOKEN: &str = "sam-phone-token";
/// Alex, a third account.
const ALEX_TOKEN: &str = "alex-token";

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

/// The usernames of those listening to `party`.
fn listening(party: &Value) -> Vec<&str> {
    party["people"]
        .as_array()
        .unwrap()
        .iter()
        .map(|person| person["username"].as_str().unwrap())
        .collect()
}

/// The host's PC hosting a party with `mode`, and Sam's laptop listening,
/// having joined with its code. Returns the PC's socket and ID, the
/// party's ID and code, and Sam's laptop's socket and ID.
async fn party_with_sam(
    h: &Harness,
    mode: &str,
) -> (Socket, String, String, String, Socket, String) {
    let (mut pc, pc_id, _) = h.connect(ADMIN_TOKEN).await;
    let (mut sam, sam_id, _) = h.connect(SAM_TOKEN).await;
    send(&mut pc, json!({"type": "party_start", "mode": mode})).await;
    let started = receive_a(&mut pc, "party").await;
    let party = started["party"]["id"].as_str().unwrap().to_owned();
    let code = started["party"]["code"].as_str().unwrap().to_owned();
    send(&mut sam, json!({"type": "party_join", "code": code})).await;
    receive_a(&mut sam, "party").await;
    receive_a(&mut pc, "party").await; // listening
    (pc, pc_id, party, code, sam, sam_id)
}

#[tokio::test]
async fn a_party_is_started_and_joined_with_its_code() {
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
    // A code of six that can't be taken for one another.
    let code = started["party"]["code"].as_str().unwrap().to_owned();
    assert_eq!(code.len(), 6, "{code}");
    assert!(
        code.chars()
            .all(|c| c.is_ascii_uppercase() || c.is_ascii_digit())
            && !code.contains(['I', 'L', 'O', '0', '1']),
        "{code}"
    );
    // Nobody else hears of it.
    none_of(&mut sam, "party").await;

    // Joined with its code, however it is typed, the device is told what
    // the host plays, queue and all; the account's other devices are not
    // in it.
    let typed = format!("{}-{}", &code[..3], &code[3..]).to_lowercase();
    send(&mut sam, json!({"type": "party_join", "code": typed})).await;
    let joined = receive_a(&mut sam, "party").await;
    assert_eq!(joined["party"]["id"], party.as_str());
    assert_eq!(joined["party"]["code"], code.as_str());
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
    none_of(&mut sam_phone, "party").await;
    let told = receive_a(&mut pc, "party").await;
    assert_eq!(listening(&told["party"]), ["sam"]);
    assert_eq!(person(&told["party"], "sam")["online"], true);

    // Anyone on the server may join with it.
    let (mut alex, _, _) = h.connect(ALEX_TOKEN).await;
    send(&mut alex, json!({"type": "party_join", "code": code})).await;
    receive_a(&mut alex, "party").await;
    let told = receive_a(&mut pc, "party").await;
    assert_eq!(listening(&told["party"]), ["alex", "sam"]);
}

#[tokio::test]
async fn what_the_host_plays_reaches_those_listening() {
    let h = Harness::start().await;
    let (mut pc, _, party, _, mut sam, _) = party_with_sam(&h, "host").await;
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
async fn only_a_partys_code_joins_it_and_only_while_it_is_on() {
    let h = Harness::start().await;
    let (mut pc, _, _, code, _sam, _) = party_with_sam(&h, "host").await;
    let (mut alex, _, _) = h.connect(ALEX_TOKEN).await;
    // No code has an I in it.
    send(&mut alex, json!({"type": "party_join", "code": "IIIIII"})).await;
    assert_eq!(
        receive_a(&mut alex, "party_refused").await["reason"],
        "no_party"
    );

    // The host's account doesn't listen to its own party.
    let (mut phone, _, _) = h.connect(PHONE_TOKEN).await;
    send(&mut phone, json!({"type": "party_join", "code": code})).await;
    assert_eq!(
        receive_a(&mut phone, "party_refused").await["reason"],
        "hosting"
    );

    // Only the host changes the party.
    send(&mut alex, json!({"type": "party_mode", "mode": "everyone"})).await;
    assert_eq!(
        receive_a(&mut alex, "party_refused").await["reason"],
        "not_host"
    );
    send(&mut alex, json!({"type": "party_start", "mode": "dance"})).await;
    assert_eq!(receive_a(&mut alex, "error").await["type"], "error");
    send(&mut alex, json!({"type": "party_join"})).await;
    assert_eq!(receive_a(&mut alex, "error").await["type"], "error");

    // Ended, its code is no one's.
    send(&mut pc, json!({"type": "party_end"})).await;
    receive_a(&mut pc, "party_ended").await;
    send(&mut alex, json!({"type": "party_join", "code": code})).await;
    assert_eq!(
        receive_a(&mut alex, "party_refused").await["reason"],
        "no_party"
    );
}

#[tokio::test]
async fn what_members_may_do_is_up_to_the_host() {
    let h = Harness::start().await;
    let (mut pc, pc_id, party, _, mut sam, sam_id) = party_with_sam(&h, "host").await;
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
async fn members_leave_move_between_devices_and_the_host_ends_it() {
    let h = Harness::start().await;
    let (mut pc, _, _, code, mut sam, _) = party_with_sam(&h, "host").await;
    let (mut sam_phone, _, _) = h.connect(SAM_PHONE_TOKEN).await;

    send(&mut sam, json!({"type": "party_leave"})).await;
    let ended = receive_a(&mut sam, "party_ended").await;
    assert_eq!(ended["reason"], "left");
    let told = receive_a(&mut pc, "party").await;
    assert_eq!(told["party"]["people"], json!([]));

    // Joining from another device of the account moves it there.
    send(&mut sam, json!({"type": "party_join", "code": code})).await;
    receive_a(&mut sam, "party").await;
    send(&mut sam_phone, json!({"type": "party_join", "code": code})).await;
    assert_eq!(receive_a(&mut sam, "party_ended").await["reason"], "moved");
    receive_a(&mut sam_phone, "party").await;

    // Ended, it is gone for everyone in it.
    send(&mut pc, json!({"type": "party_end"})).await;
    assert_eq!(receive_a(&mut pc, "party_ended").await["reason"], "ended");
    assert_eq!(
        receive_a(&mut sam_phone, "party_ended").await["reason"],
        "ended"
    );
    none_of(&mut sam, "party_ended").await;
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
    let (pc, _, _, _, mut sam, _) = party_with_sam(&h, "host").await;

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
async fn removing_a_hosts_device_ends_its_party_at_once() {
    let h = Harness::start().await;
    let (pc, pc_id, _, _, mut sam, _) = party_with_sam(&h, "host").await;
    drop(pc);
    receive_a(&mut sam, "party").await; // the host away
    let (_phone, _, _) = h.connect(PHONE_TOKEN).await;
    let response = reqwest::Client::new()
        .delete(format!("http://{}/api/v1/devices/{pc_id}", h.address))
        .bearer_auth(PHONE_TOKEN)
        .send()
        .await
        .unwrap();
    assert_eq!(response.status().as_u16(), 204);
    let ended = receive_a(&mut sam, "party_ended").await;
    assert_eq!(ended["reason"], "host_gone");
}

#[tokio::test]
async fn a_device_connecting_again_is_told_its_party() {
    let h = Harness::start().await;
    let (mut pc, _, party, code, sam, _) = party_with_sam(&h, "everyone").await;
    drop(sam);
    receive_a(&mut pc, "party").await; // sam away
    let (_sam, _, welcome) = h.connect(SAM_TOKEN).await;
    assert_eq!(welcome["party"]["id"], party.as_str());
    assert_eq!(welcome["party"]["code"], code.as_str());
    assert_eq!(welcome["party"]["mode"], "everyone");
    // The host hears the member is back.
    let told = receive_a(&mut pc, "party").await;
    assert_eq!(person(&told["party"], "sam")["online"], true);

    // Another device of the account is not in it.
    let (_phone, _, welcome) = h.connect(SAM_PHONE_TOKEN).await;
    assert_eq!(welcome["party"], Value::Null);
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
    // To the microsecond too, for devices lining up their sound; the same
    // moment as `now`.
    let exact = clock["now_us"].as_i64().unwrap();
    assert_eq!(exact.div_euclid(1000), said);
    let now = modulo_server::devices::now_us();
    assert!(
        exact <= now && now - exact < 5_000_000,
        "{exact} against {now}"
    );
}

#[tokio::test]
async fn the_moment_to_the_microsecond_reaches_everyone_listening() {
    let h = Harness::start().await;
    let (mut pc, _, _, _, mut sam, _) = party_with_sam(&h, "host").await;
    let (mut phone, _, _) = h.connect(PHONE_TOKEN).await;
    send(&mut pc, json!({"type": "party_share"})).await;
    let shared = receive_a(&mut pc, "party").await;
    let url = shared["party"]["link"]["url"].as_str().unwrap().to_owned();
    let token = url.rsplit('/').next().unwrap().to_owned();

    send(
        &mut pc,
        json!({"type": "state", "state": {
            "queue": [queue_entry("Airbag")], "queue_version": 1,
            "position_ms": 61000, "position_at": 1_765_000_000_123_i64,
            "position_at_us": 1_765_000_000_123_456_i64, "playing": true,
        }}),
    )
    .await;
    // Those in the party, the host's own other devices, and those
    // listening by its link.
    let heard = receive_a(&mut sam, "party_state").await;
    assert_eq!(heard["state"]["position_at_us"], 1_765_000_000_123_456_i64);
    assert_eq!(heard["state"]["position_at"], 1_765_000_000_123_i64);
    let told = receive_a(&mut phone, "device").await;
    assert_eq!(
        told["device"]["state"]["position_at_us"],
        1_765_000_000_123_456_i64
    );
    let live: Value =
        serde_json::from_str(&h.state.devices.shared_party(&token).unwrap().frame).unwrap();
    assert_eq!(live["position_at_us"], 1_765_000_000_123_456_i64);

    // An app from before sends none, and none is made up.
    send(
        &mut pc,
        json!({"type": "state", "state": {"queue_version": 1, "position_ms": 9000, "playing": true}}),
    )
    .await;
    let heard = receive_a(&mut sam, "party_state").await;
    assert!(heard["state"].get("position_at_us").is_none(), "{heard}");
}
