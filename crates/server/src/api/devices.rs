//! The account's devices: who is online, what each plays, and passing
//! commands between them, over a WebSocket each app keeps open.

use std::time::Duration;

use axum::extract::ws::{CloseFrame, Message, WebSocket, WebSocketUpgrade};
use axum::extract::{Path, State};
use axum::http::header::{HOST, ORIGIN};
use axum::http::{HeaderMap, HeaderName, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::{Extension, Json};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::time::{Instant, MissedTickBehavior, interval, timeout};
use uuid::Uuid;

use super::auth::SignedInByCookie;
use super::error::ApiError;
use crate::AppState;
use crate::auth::{self, CurrentSession};
use crate::devices::{
    Caught, ConnectionId, DeviceView, Forgot, Outgoing, PartyMode, PlayerState, Refused,
};

/// The largest frame a device may send: a long queue, with room to spare.
const MAX_FRAME: usize = 1 << 20;

/// How long a new connection has to say hello.
const HELLO_WAIT: Duration = Duration::from_secs(10);

/// How often the server pings. Cloudflare's tunnel drops a connection that
/// has been quiet for 100 seconds.
const PING_EVERY: Duration = Duration::from_secs(25);

/// A connection that has sent nothing, not even a pong, for this long is
/// taken to be gone.
const SILENCE_LIMIT: Duration = Duration::from_secs(60);

/// How often a connection checks that its session is still signed in.
const SESSION_CHECK_EVERY: Duration = Duration::from_secs(30);

/// Close codes, in the range left for applications.
const CLOSE_REPLACED: u16 = 4000;
const CLOSE_SIGNED_OUT: u16 = 4001;
const CLOSE_PROTOCOL: u16 = 4002;

const X_FORWARDED_HOST: HeaderName = HeaderName::from_static("x-forwarded-host");

#[derive(Debug, Serialize)]
pub struct DeviceList {
    /// The device asking.
    this_device: Uuid,
    items: Vec<DeviceView>,
}

/// The account's devices that are online or have something to carry on
/// from.
pub async fn list(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
) -> Result<Json<DeviceList>, ApiError> {
    let items = state.devices.list(session.user.id).await?;
    Ok(Json(DeviceList {
        this_device: session.id,
        items,
    }))
}

#[derive(Debug, Deserialize)]
pub struct Rename {
    name: String,
}

#[derive(Debug, Serialize)]
pub struct Renamed {
    id: Uuid,
    name: String,
}

/// Renames the device asking, for as long as it stays signed in.
pub async fn rename(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Json(request): Json<Rename>,
) -> Result<Json<Renamed>, ApiError> {
    if request.name.trim().is_empty() {
        return Err(ApiError::BadRequest(
            "the device's name must not be empty".to_owned(),
        ));
    }
    let name = auth::device_name(Some(&request.name));
    state
        .devices
        .rename(session.user.id, session.id, &name)
        .await?;
    Ok(Json(Renamed {
        id: session.id,
        name,
    }))
}

/// Takes one of the account's devices off its list until it connects
/// again: what it last played is forgotten, and it stays signed in. Only
/// for a device that is offline, as one online would come straight back.
pub async fn remove(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    let forgot = if id == session.id {
        Forgot::Online
    } else {
        state.devices.forget(session.user.id, id).await?
    };
    match forgot {
        Forgot::Done => Ok(StatusCode::NO_CONTENT),
        Forgot::Unknown => Err(ApiError::NotFound("device")),
        Forgot::Online => Err(ApiError::Conflict {
            code: "device_online",
            message: "the device is online, so it would come straight back",
        }),
    }
}

/// Opens the WebSocket a device keeps open while it runs.
///
/// A web browser signed in by cookie must be on a page of this server: a
/// browser sends its cookie with a WebSocket opened by any page of the same
/// site, a sibling subdomain's included, but it always says which page.
pub async fn connect(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    cookie: Option<Extension<SignedInByCookie>>,
    headers: HeaderMap,
    upgrade: WebSocketUpgrade,
) -> Result<Response, ApiError> {
    if cookie.is_some() && !from_this_server(&headers) {
        return Err(ApiError::NotAllowed(
            "a browser may only connect from a page of this server",
        ));
    }
    // What a party's link is made with, should its host share one.
    let base = super::share::base_url(&state, &headers);
    Ok(upgrade
        .max_message_size(MAX_FRAME)
        .max_frame_size(MAX_FRAME)
        .on_upgrade(move |socket| run(state, session, socket, base))
        .into_response())
}

/// Whether the page that opened the connection, as the browser gives it in
/// `Origin`, is on the host the request was sent to.
fn from_this_server(headers: &HeaderMap) -> bool {
    let Some(origin) = headers.get(ORIGIN).and_then(|value| value.to_str().ok()) else {
        return false;
    };
    let Some((_, origin_host)) = origin.split_once("://") else {
        return false;
    };
    [HOST, X_FORWARDED_HOST]
        .iter()
        .filter_map(|name| headers.get(name)?.to_str().ok())
        .any(|host| {
            host.trim()
                .eq_ignore_ascii_case(origin_host.trim_end_matches('/'))
        })
}

#[derive(Debug, Deserialize)]
struct Hello {
    #[serde(rename = "type")]
    kind: String,
    platform: Option<String>,
    /// Where the device was up to with the changes to what the account
    /// keeps, as its last connection was told: what it missed since is in
    /// the welcome.
    changes_since: Option<String>,
}

#[derive(Debug, Deserialize)]
struct StateFrame {
    state: PlayerState,
}

/// Serves one device's connection until it ends.
async fn run(state: AppState, session: CurrentSession, mut socket: WebSocket, base: String) {
    let account = session.user.id;
    let device = session.id;

    let hello = match timeout(HELLO_WAIT, next_text(&mut socket)).await {
        Ok(Some(text)) => serde_json::from_str::<Hello>(&text).ok(),
        _ => None,
    };
    let Some(hello) = hello.filter(|hello| hello.kind == "hello") else {
        close(&mut socket, CLOSE_PROTOCOL, "say hello first").await;
        return;
    };
    let platform = hello
        .platform
        .map(|platform| platform.chars().take(20).collect::<String>());

    let name = match device_name(&state, device).await {
        Ok(Some(name)) => name,
        Ok(None) => {
            close(&mut socket, CLOSE_SIGNED_OUT, "signed out").await;
            return;
        }
        Err(error) => {
            tracing::warn!(%error, "could not look up a device's name");
            return;
        }
    };
    let (connection, mut outbox, caught) = match state
        .devices
        .connect_since(
            account,
            device,
            &name,
            platform,
            hello.changes_since.as_deref(),
        )
        .await
    {
        Ok(connected) => connected,
        Err(error) => {
            tracing::warn!(%error, "could not load the account's devices");
            return;
        }
    };
    tracing::debug!(%device, "device connected");

    let ended = serve(
        &state,
        &session,
        connection,
        &caught,
        &base,
        &mut socket,
        &mut outbox,
    )
    .await;
    if let Some((party, since)) = state.devices.disconnect(account, device, connection) {
        // A party whose host has gone waits a while for it to come back.
        let hub = state.devices.clone();
        tokio::spawn(async move {
            tokio::time::sleep(hub.party_grace()).await;
            hub.end_party_if_host_gone(party, since);
        });
    }
    match ended {
        Ended::Replaced => close(&mut socket, CLOSE_REPLACED, "replaced").await,
        Ended::SignedOut => close(&mut socket, CLOSE_SIGNED_OUT, "signed out").await,
        Ended::Closed => {}
    }
    tracing::debug!(%device, "device disconnected");
}

enum Ended {
    Closed,
    Replaced,
    SignedOut,
}

async fn serve(
    state: &AppState,
    session: &CurrentSession,
    connection: ConnectionId,
    caught: &Caught,
    base: &str,
    socket: &mut WebSocket,
    outbox: &mut tokio::sync::mpsc::Receiver<Outgoing>,
) -> Ended {
    let account = session.user.id;
    let device = session.id;
    match state.devices.welcome(account, device, caught).await {
        Ok(welcome) => {
            if socket.send(Message::Text(welcome.into())).await.is_err() {
                return Ended::Closed;
            }
        }
        Err(error) => {
            tracing::warn!(%error, "could not list the account's devices");
            return Ended::Closed;
        }
    }

    let mut pings = interval(PING_EVERY);
    pings.set_missed_tick_behavior(MissedTickBehavior::Delay);
    let mut session_checks = interval(SESSION_CHECK_EVERY);
    session_checks.set_missed_tick_behavior(MissedTickBehavior::Delay);
    // Both fire at once; the first of each is not needed.
    pings.tick().await;
    session_checks.tick().await;
    let mut heard = Instant::now();

    loop {
        tokio::select! {
            incoming = socket.recv() => {
                let Some(Ok(message)) = incoming else { return Ended::Closed };
                heard = Instant::now();
                match message {
                    Message::Text(text) => {
                        let reply = handle(state, session, connection, base, &text).await;
                        if let Some(reply) = reply
                            && socket.send(Message::Text(reply.into())).await.is_err()
                        {
                            return Ended::Closed;
                        }
                    }
                    Message::Close(_) => return Ended::Closed,
                    Message::Binary(_) | Message::Ping(_) | Message::Pong(_) => {}
                }
            }
            outgoing = outbox.recv() => match outgoing {
                Some(Outgoing::Text(frame)) => {
                    if socket.send(Message::Text(frame.into())).await.is_err() {
                        return Ended::Closed;
                    }
                }
                Some(Outgoing::Replaced) => {
                    let replaced = json!({ "type": "replaced" }).to_string();
                    let _ = socket.send(Message::Text(replaced.into())).await;
                    return Ended::Replaced;
                }
                Some(Outgoing::SignedOut) => return Ended::SignedOut,
                // Dropped by the hub for falling behind.
                None => return Ended::Closed,
            },
            _ = pings.tick() => {
                if heard.elapsed() > SILENCE_LIMIT {
                    return Ended::Closed;
                }
                if socket.send(Message::Ping(Vec::new().into())).await.is_err() {
                    return Ended::Closed;
                }
            }
            _ = session_checks.tick() => {
                if let Ok(None) = device_name(state, device).await {
                    return Ended::SignedOut;
                }
            }
        }
    }
}

/// Acts on one frame from a device, returning what to answer, if anything.
async fn handle(
    state: &AppState,
    session: &CurrentSession,
    connection: ConnectionId,
    base: &str,
    text: &str,
) -> Option<String> {
    let account = session.user.id;
    let device = session.id;
    let Ok(Value::Object(frame)) = serde_json::from_str::<Value>(text) else {
        return Some(error_frame("frames must be JSON objects"));
    };
    let mode = || -> Result<PartyMode, String> {
        serde_json::from_value(frame.get("mode").cloned().unwrap_or(json!("host")))
            .map_err(|_| "a party's `mode` is host, add or everyone".to_owned())
    };
    match frame.get("type").and_then(Value::as_str) {
        // For the device to tell how far the server's clock is from its
        // own: `t` is its own time as it sent this, given back as it came.
        // `now_us` is `now` to the microsecond, for an app that can tell.
        Some("clock") => {
            let now_us = crate::time::unix_us();
            Some(
                json!({
                    "type": "clock",
                    "t": frame.get("t").cloned().unwrap_or(Value::Null),
                    "now": now_us.div_euclid(1000),
                    "now_us": now_us,
                })
                .to_string(),
            )
        }
        Some("party_start") => match mode() {
            Ok(mode) => {
                state
                    .devices
                    .party_start(account, device, &session.user.username, mode);
                None
            }
            Err(message) => Some(error_frame(&message)),
        },
        Some("party_mode") => match mode() {
            Ok(mode) => refused(state.devices.party_mode(device, mode)),
            Err(message) => Some(error_frame(&message)),
        },
        Some("party_end") => refused(state.devices.party_end(device)),
        // A link anyone may listen in by, and taking it back: the host's.
        Some("party_share") => refused(state.devices.party_share(device, base)),
        Some("party_unshare") => refused(state.devices.party_unshare(device)),
        Some("party_join") => match frame.get("code").and_then(Value::as_str) {
            Some(code) => refused(state.devices.party_join(
                account,
                device,
                &session.user.username,
                code,
            )),
            None => Some(error_frame("the party's code goes in `code`")),
        },
        Some("party_leave") => {
            state.devices.party_leave(account, device);
            None
        }
        // Out of sight where music sent to it can't start, or back.
        Some("asleep") => {
            let asleep = frame.get("asleep").and_then(Value::as_bool).unwrap_or(false);
            state
                .devices
                .set_asleep(account, device, connection, asleep);
            None
        }
        Some("state") => {
            let parsed = match serde_json::from_value::<StateFrame>(Value::Object(frame)) {
                Ok(parsed) => parsed.state,
                Err(error) => return Some(error_frame(&format!("bad state: {error}"))),
            };
            if let Err(message) = parsed.check() {
                return Some(error_frame(&message));
            }
            if let Err(error) = state
                .devices
                .update(account, device, connection, parsed)
                .await
            {
                tracing::warn!(%error, "could not save what a device plays");
            }
            None
        }
        Some("command") => {
            let id = frame.get("id").cloned().unwrap_or(Value::Null);
            let Some(to) = frame
                .get("to")
                .and_then(Value::as_str)
                .and_then(|to| Uuid::parse_str(to).ok())
            else {
                return Some(error_frame("a command needs a device to go `to`"));
            };
            if !frame.get("action").is_some_and(Value::is_string) {
                return Some(error_frame("a command needs an `action`"));
            }
            match state.devices.command(account, device, to, frame) {
                Ok(()) => None,
                Err(undelivered) => Some(
                    json!({ "type": "command_failed", "id": id, "reason": undelivered.code() })
                        .to_string(),
                ),
            }
        }
        // Something a newer app knows of; nothing to do.
        _ => None,
    }
}

/// The answer to something asked of a party: nothing if it was done.
fn refused(result: Result<(), Refused>) -> Option<String> {
    result.err().map(Refused::frame)
}

fn error_frame(message: &str) -> String {
    json!({ "type": "error", "message": message }).to_string()
}

/// The next text frame, or `None` once the connection ends.
async fn next_text(socket: &mut WebSocket) -> Option<String> {
    loop {
        match socket.recv().await? {
            Ok(Message::Text(text)) => return Some(text.to_string()),
            Ok(Message::Close(_)) | Err(_) => return None,
            Ok(_) => {}
        }
    }
}

async fn close(socket: &mut WebSocket, code: u16, reason: &'static str) {
    let frame = CloseFrame {
        code,
        reason: reason.into(),
    };
    let _ = socket.send(Message::Close(Some(frame))).await;
}

/// The device's name, or `None` once it has been signed out.
async fn device_name(state: &AppState, session: Uuid) -> sqlx::Result<Option<String>> {
    sqlx::query_scalar("SELECT device_name FROM session WHERE id = ?")
        .bind(session)
        .fetch_optional(&state.db)
        .await
}
