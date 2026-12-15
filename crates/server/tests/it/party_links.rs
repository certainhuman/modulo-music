//! A listen party's link: given by its host, opened by anyone, playing in
//! step with the host, over a real listening server.

use std::net::SocketAddr;
use std::time::Duration;

use crate::support::{ADMIN_TOKEN, ADMIN_USERNAME, MusicFolder, Song};
use futures_util::{SinkExt, StreamExt};
use modulo_server::{AppState, api};
use serde_json::{Value, json};
use tokio::net::TcpStream;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::{MaybeTlsStream, WebSocketStream};
use uuid::Uuid;
use wiremock::MockServer;

type Socket = WebSocketStream<MaybeTlsStream<TcpStream>>;

const SAM_TOKEN: &str = "sam-token";

struct Harness {
    address: SocketAddr,
    state: AppState,
    /// The music folder's songs, in order.
    tracks: Vec<Uuid>,
    _folder: MusicFolder,
    _musicbrainz: MockServer,
}

impl Harness {
    async fn start() -> Self {
        let folder = MusicFolder::new();
        for (n, title) in ["One", "Two", "Three", "Four"].into_iter().enumerate() {
            folder.write_song(
                &format!("Mara Vell/Low Orbit/{:02} {title}.wav", n + 1),
                Song {
                    title: Some(title),
                    artist: Some("Mara Vell"),
                    album: Some("Low Orbit"),
                    album_artist: Some("Mara Vell"),
                    track: Some(n as u32 + 1),
                    ..Song::default()
                },
            );
        }
        folder.write(
            "Mara Vell/Low Orbit/02 Two.lrc",
            b"[00:00.50]Two, as sung\n[00:01.20]and once more\n",
        );
        let musicbrainz = MockServer::start().await;
        let state = crate::support::TestApp::on(&musicbrainz)
            .admin()
            .music(&folder)
            .state()
            .await;
        state.local.as_ref().unwrap().scan().await.unwrap();
        let tracks: Vec<Uuid> = sqlx::query_scalar(
            "SELECT at.track_id FROM album_track at JOIN album a ON a.id = at.album_id
             WHERE a.title = 'Low Orbit' ORDER BY at.position",
        )
        .fetch_all(&state.db)
        .await
        .unwrap();
        let sam = crate::support::account(&state.db, "sam", false).await;
        crate::support::sign_in(&state.db, sam, SAM_TOKEN, "Sam's").await;
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let app = api::router(state.clone()).into_make_service_with_connect_info::<SocketAddr>();
        tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
        Self {
            address,
            state,
            tracks,
            _folder: folder,
            _musicbrainz: musicbrainz,
        }
    }

    /// A device of whoever holds `token`, connected and welcomed.
    async fn device(&self, token: &str) -> Socket {
        let mut request = format!("ws://{}/api/v1/devices/connect", self.address)
            .into_client_request()
            .unwrap();
        request
            .headers_mut()
            .insert("Authorization", format!("Bearer {token}").parse().unwrap());
        let (mut socket, _) = tokio_tungstenite::connect_async(request).await.unwrap();
        send(&mut socket, json!({"type": "hello", "platform": "web"})).await;
        assert_eq!(receive(&mut socket).await["type"], "welcome");
        socket
    }

    /// The host's device, with a party started and shared; and the link.
    async fn sharing(&self) -> (Socket, String) {
        let mut host = self.device(ADMIN_TOKEN).await;
        send(&mut host, json!({"type": "party_start", "mode": "host"})).await;
        receive_a(&mut host, "party").await;
        send(&mut host, json!({"type": "party_share"})).await;
        let party = link_frame(&mut host).await;
        let url = party["party"]["link"]["url"].as_str().unwrap().to_owned();
        (host, url)
    }

    /// Someone listening by the link: their connection and key.
    async fn guest(&self, url: &str) -> (Socket, String) {
        let live = format!("{}/live", url.replacen("http://", "ws://", 1));
        let (mut socket, _) = tokio_tungstenite::connect_async(live).await.unwrap();
        let hello = receive(&mut socket).await;
        assert_eq!(hello["type"], "hello", "{hello}");
        let key = hello["key"].as_str().unwrap().to_owned();
        assert_eq!(receive(&mut socket).await["type"], "live");
        (socket, key)
    }

    /// The host plays its queue of the music folder's songs from `index`.
    async fn plays(&self, host: &mut Socket, index: usize) {
        let queue: Vec<Value> = self
            .tracks
            .iter()
            .zip(["One", "Two", "Three", "Four"])
            .map(|(id, title)| {
                json!({
                    "track": {
                        "id": id,
                        "title": title,
                        "duration_ms": 1000,
                        "artists": [{"artist_id": Uuid::now_v7(), "name": "Mara Vell", "join_phrase": ""}],
                    },
                    "album_title": "Low Orbit",
                })
            })
            .collect();
        send(
            host,
            json!({"type": "state", "state": {
                "queue": queue, "queue_version": 1, "index": index,
                "position_ms": 300, "duration_ms": 1000, "playing": true,
            }}),
        )
        .await;
    }
}

async fn send(socket: &mut Socket, frame: Value) {
    socket_text(socket, &frame.to_string()).await;
}

async fn socket_text(socket: &mut Socket, text: &str) {
    socket.send(Message::text(text)).await.unwrap();
}

/// The next text frame, or `null` once the connection closes.
async fn receive(socket: &mut Socket) -> Value {
    loop {
        let message = tokio::time::timeout(Duration::from_secs(5), socket.next())
            .await
            .expect("a frame within 5 seconds");
        match message {
            Some(Ok(Message::Text(text))) => return serde_json::from_str(&text).unwrap(),
            Some(Ok(Message::Close(_))) | None | Some(Err(_)) => return Value::Null,
            _ => {}
        }
    }
}

/// How the connection closes: its code, past any frames before.
async fn closed_with(socket: &mut Socket) -> Option<u16> {
    loop {
        let message = tokio::time::timeout(Duration::from_secs(5), socket.next())
            .await
            .expect("a frame within 5 seconds");
        match message {
            Some(Ok(Message::Close(frame))) => return frame.map(|frame| frame.code.into()),
            None | Some(Err(_)) => return None,
            _ => {}
        }
    }
}

async fn receive_a(socket: &mut Socket, kind: &str) -> Value {
    loop {
        let frame = receive(socket).await;
        assert!(!frame.is_null(), "closed while waiting for {kind}");
        if frame["type"] == kind {
            return frame;
        }
    }
}

/// The next party frame that tells of a link.
async fn link_frame(host: &mut Socket) -> Value {
    loop {
        let party = receive_a(host, "party").await;
        if !party["party"]["link"].is_null() {
            return party;
        }
    }
}

async fn get(url: &str, range: Option<&str>) -> (u16, String) {
    let client = reqwest::Client::new();
    let mut request = client.get(url);
    if let Some(range) = range {
        request = request.header("Range", range);
    }
    let response = request.send().await.unwrap();
    let status = response.status().as_u16();
    let body = response.bytes().await.unwrap();
    (status, String::from_utf8_lossy(&body).into_owned())
}

#[tokio::test]
async fn only_the_host_gives_a_party_link_and_only_the_host_is_told_it() {
    let h = Harness::start().await;
    let mut host = h.device(ADMIN_TOKEN).await;
    send(&mut host, json!({"type": "party_start", "mode": "host"})).await;
    let started = receive_a(&mut host, "party").await;
    let code = started["party"]["code"].as_str().unwrap().to_owned();
    assert!(started["party"]["link"].is_null());
    let mut sam = h.device(SAM_TOKEN).await;
    send(&mut sam, json!({"type": "party_join", "code": code})).await;
    receive_a(&mut sam, "party").await;

    send(&mut sam, json!({"type": "party_share"})).await;
    assert_eq!(
        receive_a(&mut sam, "party_refused").await["reason"],
        "not_host"
    );

    send(&mut host, json!({"type": "party_share"})).await;
    let shared = link_frame(&mut host).await;
    let url = shared["party"]["link"]["url"].as_str().unwrap();
    assert!(
        url.starts_with(&format!("http://{}/s/", h.address)),
        "{url}"
    );
    assert_eq!(shared["party"]["link"]["guests"], 0);
    let told = receive_a(&mut sam, "party").await;
    assert!(
        told["party"]["link"].is_null(),
        "a member is not told the link"
    );

    let (status, html) = get(url, None).await;
    assert_eq!(status, 200);
    assert!(html.contains("Listen party"));
    assert!(html.contains(r#"id="discord:component-embed""#));
    // Nobody in the party is named.
    for name in [ADMIN_USERNAME, "sam"] {
        assert!(
            !html.replace(url, "").contains(name),
            "{name} is on the page"
        );
    }

    // Shared again, it is the same link.
    send(&mut host, json!({"type": "party_share"})).await;
    let again = link_frame(&mut host).await;
    assert_eq!(again["party"]["link"]["url"], url);

    send(&mut host, json!({"type": "party_unshare"})).await;
    let unshared = receive_a(&mut host, "party").await;
    assert!(unshared["party"]["link"].is_null());
    let (status, html) = get(url, None).await;
    assert_eq!(status, 404);
    assert!(html.contains("This link has ended."));
}

#[tokio::test]
async fn guests_hear_what_plays_and_where_and_nothing_of_who_is_there() {
    let h = Harness::start().await;
    let (mut host, url) = h.sharing().await;
    h.plays(&mut host, 0).await;
    let (mut guest, _) = h.guest(&url).await;
    // The host hears there is someone listening.
    let told = receive_a(&mut host, "party").await;
    assert_eq!(told["party"]["link"]["guests"], 1);

    h.plays(&mut host, 1).await;
    let live = receive_a(&mut guest, "live").await;
    assert_eq!(live["playing"], true);
    assert_eq!(live["host_online"], true);
    assert_eq!(live["position_ms"], 300);
    assert!(live["now"].as_i64().unwrap() > 0);
    let tracks = live["tracks"].as_array().unwrap();
    assert_eq!(tracks.len(), 3, "the one playing and those after it");
    assert_eq!(tracks[0]["title"], "Two");
    assert_eq!(tracks[0]["artist"], "Mara Vell");
    assert_eq!(tracks[0]["album"], "Low Orbit");
    assert_eq!(tracks[0]["id"], h.tracks[1].to_string());
    let text = live.to_string();
    for secret in [ADMIN_USERNAME, "account_id", "device_id", "code"] {
        assert!(!text.contains(secret), "{secret} reached a guest: {text}");
    }

    // The page and its oEmbed say what plays, and not who hosts.
    let (status, page) = get(&url, None).await;
    assert_eq!(status, 200);
    assert!(page.contains("Two · Mara Vell"), "{page}");
    assert!(page.contains("json+oembed"));
    let (status, oembed) = get(&format!("http://{}/oembed?url={url}", h.address), None).await;
    assert_eq!(status, 200, "{oembed}");
    let oembed: Value = serde_json::from_str(&oembed).unwrap();
    assert_eq!(oembed["type"], "link");
    assert_eq!(oembed["title"], "Listen party");
    for text in [&page, &oembed.to_string()] {
        assert!(!text.contains(ADMIN_USERNAME), "the host is named: {text}");
    }

    drop(guest);
    // Gone, they are no longer counted.
    loop {
        let told = receive_a(&mut host, "party").await;
        if told["party"]["link"]["guests"] == 0 {
            break;
        }
    }
}

#[tokio::test]
async fn guests_are_told_the_time_and_nothing_else() {
    let h = Harness::start().await;
    let (mut host, url) = h.sharing().await;
    h.plays(&mut host, 0).await;
    let (mut guest, _) = h.guest(&url).await;
    // The page's own time comes back as it went, fractions and all, with
    // the server's to the microsecond: how far apart their clocks are.
    let before = modulo_server::time::unix_us();
    send(&mut guest, json!({"type": "clock", "t": 1234.5625})).await;
    let clock = receive_a(&mut guest, "clock").await;
    let after = modulo_server::time::unix_us();
    assert_eq!(clock["t"], 1234.5625);
    let exact = clock["now_us"].as_i64().unwrap();
    assert!(
        before <= exact && exact <= after,
        "{exact} not in {before}..{after}"
    );
    assert_eq!(clock["now"].as_i64().unwrap(), exact.div_euclid(1000));

    // Anything else is not answered, and the connection carries on.
    send(&mut guest, json!({"type": "party_end"})).await;
    socket_text(&mut guest, "not json").await;
    send(&mut guest, json!({"type": "clock"})).await;
    let clock = receive_a(&mut guest, "clock").await;
    assert!(clock["t"].is_null());
    h.plays(&mut host, 1).await;
    let live = receive_a(&mut guest, "live").await;
    assert_eq!(live["playing"], true, "the party goes on: {live}");
}

#[tokio::test]
async fn guests_stream_the_song_playing_and_the_next_two_and_nothing_else() {
    let h = Harness::start().await;
    let (mut host, url) = h.sharing().await;
    h.plays(&mut host, 0).await;
    let (_guest, key) = h.guest(&url).await;
    let audio = |id: Uuid, key: &str| format!("{url}/now/audio?id={id}&g={key}");

    let (status, _) = get(&audio(h.tracks[0], "nobody"), Some("bytes=0-9")).await;
    assert_eq!(status, 403, "only someone listening along");
    for n in 0..3 {
        let (status, body) = get(&audio(h.tracks[n], &key), Some("bytes=0-9")).await;
        assert_eq!(status, 206, "song {n}: {body}");
    }
    let (status, _) = get(&audio(h.tracks[3], &key), Some("bytes=0-9")).await;
    assert_eq!(status, 404, "too far ahead");
    let (status, _) = get(&audio(Uuid::now_v7(), &key), None).await;
    assert_eq!(status, 404);

    // As the host moves on, so does what may be streamed.
    h.plays(&mut host, 2).await;
    crate::support::until("the fourth song to be streamable", || async {
        get(&audio(h.tracks[3], &key), Some("bytes=0-9")).await.0 == 206
    })
    .await;
    let (status, _) = get(&audio(h.tracks[0], &key), Some("bytes=0-9")).await;
    assert_eq!(status, 404, "long past");
}

#[tokio::test]
async fn the_link_ends_with_the_party_and_those_listening_are_told() {
    let h = Harness::start().await;
    let (mut host, url) = h.sharing().await;
    let (mut guest, key) = h.guest(&url).await;
    send(&mut host, json!({"type": "party_end"})).await;
    assert_eq!(receive_a(&mut guest, "ended").await["type"], "ended");
    // And it closes as ended, which says so again should that be lost.
    assert_eq!(closed_with(&mut guest).await, Some(4000));
    let (status, _) = get(&url, None).await;
    assert_eq!(status, 404);
    let (status, _) = get(&format!("{url}/now/audio?g={key}"), None).await;
    assert_eq!(status, 404);
}

#[tokio::test]
async fn guests_read_the_lyrics_of_what_plays() {
    let h = Harness::start().await;
    let (mut host, url) = h.sharing().await;
    h.plays(&mut host, 1).await;
    let (_guest, key) = h.guest(&url).await;
    let lyrics = |id: Uuid, key: &str| format!("{url}/now/lyrics?id={id}&g={key}");

    let (status, _) = get(&lyrics(h.tracks[1], "nobody"), None).await;
    assert_eq!(status, 403, "only with the page open");
    let (status, body) = get(&lyrics(h.tracks[1], &key), None).await;
    assert_eq!(status, 200, "{body}");
    let found: Value = serde_json::from_str(&body).unwrap();
    assert_eq!(
        found["lines"][0],
        json!({ "time_ms": 500, "text": "Two, as sung" })
    );
    assert!(
        found.get("source").is_none(),
        "where they came from is not said"
    );
    // A song without, and one the party does not play.
    assert_eq!(get(&lyrics(h.tracks[0], &key), None).await.0, 404);
    assert_eq!(get(&lyrics(Uuid::now_v7(), &key), None).await.0, 404);

    // One the server has not added: not known yet, which the page asks
    // after again, rather than none.
    let unknown = Uuid::now_v7();
    send(
        &mut host,
        json!({"type": "state", "state": {
            "queue": [{
                "track": { "id": unknown, "title": "New", "duration_ms": 1000, "artists": [] },
                "album_title": "",
            }],
            "queue_version": 2, "index": 0, "position_ms": 0, "duration_ms": 1000, "playing": true,
        }}),
    )
    .await;
    let mut status = 404;
    for _ in 0..40 {
        status = get(&lyrics(unknown, &key), None).await.0;
        if status != 404 {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert_eq!(status, 503);
}

#[tokio::test]
async fn the_link_ends_when_its_host_is_gone_too_long() {
    let h = Harness::start().await;
    h.state.devices.set_party_grace(Duration::from_millis(100));
    let (host, url) = h.sharing().await;
    let (mut guest, _) = h.guest(&url).await;
    drop(host);
    // Told the host is away first.
    while receive_a(&mut guest, "live").await["host_online"] != false {}
    assert_eq!(receive_a(&mut guest, "ended").await["type"], "ended");
    assert_eq!(get(&url, None).await.0, 404);
}

#[tokio::test]
async fn twenty_listen_by_a_link_at_once() {
    let h = Harness::start().await;
    let (_host, url) = h.sharing().await;
    let mut guests = Vec::new();
    for _ in 0..modulo_server::devices::MAX_GUESTS {
        guests.push(h.guest(&url).await);
    }
    let live = format!("{}/live", url.replacen("http://", "ws://", 1));
    let (mut late, _) = tokio_tungstenite::connect_async(live).await.unwrap();
    assert_eq!(receive(&mut late).await["type"], "full");
    // One leaving makes room, once the server has seen them go.
    let (leaving, key) = guests.pop().unwrap();
    drop(leaving);
    let token = url.rsplit('/').next().unwrap();
    crate::support::until("the guest who left to be gone", || async {
        !h.state.devices.is_guest(token, &key)
    })
    .await;
    h.guest(&url).await;
}
