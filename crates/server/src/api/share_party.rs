//! A listen party's link, for anyone who has it: the party's page, a live
//! connection telling what the host plays and where, and the audio and
//! covers of the song playing and the next few. See [`crate::devices`] for
//! the party and its link, and [`super::share`] for links to songs, albums
//! and playlists, whose rules these follow.

use std::net::IpAddr;
use std::time::Duration;

use axum::body::Body;
use axum::extract::ws::{CloseFrame, Message, WebSocket, WebSocketUpgrade};
use axum::extract::{Path, Query, Request, State};
use axum::http::header::{CACHE_CONTROL, CONTENT_SECURITY_POLICY, CONTENT_TYPE};
use axum::http::{HeaderMap, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Json, Response};
use serde::Deserialize;
use serde_json::{Value, json};
use tokio::time::{MissedTickBehavior, interval};
use uuid::Uuid;

use super::auth::ClientAddress;
use super::error::ApiError;
use super::library::{Keeping, stream_by_id};
use super::share::{Refused, allow, base_url, nonce, policy};
use crate::AppState;
use crate::collections;
use crate::devices::{GUEST_SONGS, GuestRefused, Outgoing, SharedParty};
use crate::share::art::Colors;
use crate::share::page::{self, PartyContext, PartySong};
use crate::share::{Cover, Picture};

/// How the live connection closes when the party or its link has ended:
/// the page says so, and does not try again.
const CLOSED_ENDED: u16 = 4000;
/// How it closes for someone who fell behind: they connect again.
const CLOSED_AGAIN: u16 = 4001;
/// How it closes when as many listen as may.
const CLOSED_FULL: u16 = 4002;

/// How often the live connection is pinged, so that nothing between ends it
/// for being quiet: Cloudflare gives up on one silent for 100 seconds.
const PING_EVERY: Duration = Duration::from_secs(25);

/// The party a link opens, if it is a party's, for a request from
/// `address`. Taken from the address's allowance either way.
pub(super) fn find(
    state: &AppState,
    address: IpAddr,
    token: &str,
) -> Result<Option<SharedParty>, Refused> {
    allow(state, address)?;
    Ok(state.devices.shared_party(token))
}

/// The songs someone listening is told of: the one playing first.
fn songs(party: &SharedParty) -> Vec<PartySong> {
    let frame: Value = serde_json::from_str(&party.frame).unwrap_or(Value::Null);
    frame["tracks"]
        .as_array()
        .map(|tracks| {
            tracks
                .iter()
                .map(|track| PartySong {
                    id: track["id"].as_str().unwrap_or_default().to_owned(),
                    title: track["title"].as_str().unwrap_or_default().to_owned(),
                    artist: track["artist"].as_str().unwrap_or_default().to_owned(),
                    album: track["album"].as_str().unwrap_or_default().to_owned(),
                    duration_ms: track["duration_ms"].as_i64(),
                })
                .collect()
        })
        .unwrap_or_default()
}

/// The host's queue and the place in it playing now.
fn queue(party: &SharedParty) -> (usize, &[Value]) {
    let Some(state) = &party.state else {
        return (0, &[]);
    };
    let index = usize::try_from(state.index).unwrap_or(0);
    (index, state.queue.as_deref().unwrap_or_default())
}

/// How far past the song playing someone listening may have audio: the
/// next two, so that what plays next is ready.
const AUDIO_AHEAD: usize = 2;
/// How far past it they may have covers: as far as they are told of.
const COVERS_AHEAD: usize = GUEST_SONGS - 1;

/// The entry of the host's queue with track ID `id`, if it is the one
/// playing, the one before (still being read by whoever has not caught up),
/// or one of the `ahead` after it; or, without an ID, the one playing.
fn entry<'a>(party: &'a SharedParty, id: Option<&str>, ahead: usize) -> Option<&'a Value> {
    let (index, queue) = queue(party);
    let Some(id) = id else {
        return queue.get(index);
    };
    (index.saturating_sub(1)..=index + ahead)
        .filter_map(|n| queue.get(n))
        .find(|entry| entry["track"]["id"].as_str() == Some(id))
}

/// The cover of a queue entry: its album's, else its album's in
/// MusicBrainz, else as the catalog has it for the song.
async fn cover_of(state: &AppState, entry: &Value) -> Cover {
    let id = |key: &str| {
        entry[key]
            .as_str()
            .and_then(|text| Uuid::parse_str(text).ok())
    };
    if let Some(album) = id("album_id") {
        return Cover::Album(album);
    }
    if let Some(group) = id("album_musicbrainz_id") {
        return Cover::ReleaseGroup(group);
    }
    if let Some(track) = entry["track"]["id"]
        .as_str()
        .and_then(|text| Uuid::parse_str(text).ok())
        && let Ok(listed) = collections::listed(&state.db, &[track]).await
        && let Some(listed) = listed.get(&track)
    {
        return match (&listed.album, &listed.release_group) {
            (Some(album), _) => Cover::Album(album.id),
            (None, Some(group)) => Cover::ReleaseGroup(group.musicbrainz_id),
            (None, None) => Cover::None,
        };
    }
    Cover::None
}

/// The colors of what the party plays now, and whether it has a cover.
async fn colors(state: &AppState, party: &SharedParty) -> (Colors, bool) {
    let cover = match entry(party, None, 0) {
        Some(entry) => cover_of(state, entry).await,
        None => Cover::None,
    };
    match state.shares.colors(&state.art, &cover).await {
        Some(colors) => (colors, true),
        None => (Colors::plain(), false),
    }
}

/// The party's oEmbed answer, for the link `token` of it.
pub(super) async fn oembed_of(
    state: &AppState,
    token: &str,
    party: SharedParty,
    base: &str,
) -> Response {
    let (colors, has_cover) = colors(state, &party).await;
    Json(page::party_oembed(&PartyContext {
        base,
        token,
        colors: &colors,
        cover: has_cover,
        songs: &songs(&party),
        nonce: "",
    }))
    .into_response()
}

/// The party's page, as its link opens it.
pub(super) async fn page_of(
    state: &AppState,
    token: &str,
    party: SharedParty,
    headers: &HeaderMap,
) -> Result<Response, Refused> {
    let songs = songs(&party);
    let (colors, has_cover) = colors(state, &party).await;
    let base = base_url(state, headers);
    let nonce = nonce();
    let html = page::party_page(&PartyContext {
        base: &base,
        token,
        colors: &colors,
        cover: has_cover,
        songs: &songs,
        nonce: &nonce,
    });
    Ok((
        [
            (
                CONTENT_TYPE,
                HeaderValue::from_static("text/html; charset=utf-8"),
            ),
            (CONTENT_SECURITY_POLICY, policy(&nonce, false)),
        ],
        html,
    )
        .into_response())
}

/// The live connection: what the host plays and where, each time it
/// changes, until the party or its link ends. The first frame gives the
/// key the audio is asked for with.
pub(super) async fn live(
    State(state): State<AppState>,
    ClientAddress(address): ClientAddress,
    Path(token): Path<String>,
    upgrade: WebSocketUpgrade,
) -> Result<Response, Refused> {
    if find(&state, address, &token)?.is_none() {
        state.shares.limiter.missed(address);
        return Err(Refused::Ended);
    }
    Ok(upgrade
        .max_message_size(4096)
        .on_upgrade(move |socket| listen(state, token, socket))
        .into_response())
}

async fn listen(state: AppState, token: String, mut socket: WebSocket) {
    let (key, mut outbox) = match state.devices.guest_join(&token) {
        Ok(joined) => joined,
        Err(refused) => {
            let (kind, code) = match refused {
                GuestRefused::Full => ("full", CLOSED_FULL),
                GuestRefused::Ended => ("ended", CLOSED_ENDED),
            };
            let _ = socket
                .send(Message::Text(json!({ "type": kind }).to_string().into()))
                .await;
            let _ = socket
                .send(Message::Close(Some(CloseFrame {
                    code,
                    reason: kind.into(),
                })))
                .await;
            return;
        }
    };
    // What plays comes next: joining told every guest, this one too.
    let hello = json!({ "type": "hello", "key": key }).to_string();
    if socket.send(Message::Text(hello.into())).await.is_ok() {
        let mut pings = interval(PING_EVERY);
        pings.set_missed_tick_behavior(MissedTickBehavior::Delay);
        pings.tick().await;
        loop {
            tokio::select! {
                incoming = socket.recv() => match incoming {
                    Some(Ok(Message::Close(_))) | Some(Err(_)) | None => break,
                    // A guest only asks the time, to play in step.
                    Some(Ok(Message::Text(text))) => {
                        if let Some(answer) = clock_answer(&text)
                            && socket.send(Message::Text(answer.into())).await.is_err()
                        {
                            break;
                        }
                    }
                    Some(Ok(_)) => {}
                },
                outgoing = outbox.recv() => match outgoing {
                    Some(Outgoing::Text(frame)) => {
                        if socket.send(Message::Text(frame.into())).await.is_err() {
                            break;
                        }
                    }
                    // The party or its link ended, after saying so; or this
                    // guest fell too far behind to be told more, and is let
                    // go to connect again. The close says which, should the
                    // saying have been lost.
                    _ => {
                        let (code, reason) = if state.devices.shared_party(&token).is_some() {
                            (CLOSED_AGAIN, "again")
                        } else {
                            (CLOSED_ENDED, "ended")
                        };
                        let _ = socket
                            .send(Message::Close(Some(CloseFrame { code, reason: reason.into() })))
                            .await;
                        break;
                    }
                },
                _ = pings.tick() => {
                    if socket.send(Message::Ping(Vec::new().into())).await.is_err() {
                        break;
                    }
                }
            }
        }
    }
    state.devices.guest_leave(&token, &key);
}

/// The answer to a guest's `clock` frame, as a device's is answered: `t`,
/// its own time as it sent it, given back as it came, and the server's
/// time, so that the page can tell how far its clock is from the server's
/// by the round trip. Anything else a guest sends is not answered.
fn clock_answer(text: &str) -> Option<String> {
    let frame: Value = serde_json::from_str(text).ok()?;
    if frame.get("type").and_then(Value::as_str) != Some("clock") {
        return None;
    }
    let now_us = crate::devices::now_us();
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

#[derive(Debug, Deserialize)]
pub(super) struct NowQuery {
    /// The song's track ID in the host's queue; the one playing without.
    id: Option<String>,
    /// The key the live connection gave.
    g: Option<String>,
    size: Option<String>,
}

/// The audio of a song the party plays now or next, for someone listening
/// by its link: in parts as asked, as any song's.
pub(super) async fn audio(
    State(state): State<AppState>,
    ClientAddress(address): ClientAddress,
    Path(token): Path<String>,
    Query(query): Query<NowQuery>,
    request: Request,
) -> Result<Response, Refused> {
    let Some(party) = find(&state, address, &token)? else {
        state.shares.limiter.missed(address);
        return Err(Refused::Ended);
    };
    // Only for someone listening: there are only so many places.
    if !query
        .g
        .as_deref()
        .is_some_and(|key| state.devices.is_guest(&token, key))
    {
        return Ok((StatusCode::FORBIDDEN, "listen along first").into_response());
    }
    let Some(entry) = entry(&party, query.id.as_deref(), AUDIO_AHEAD) else {
        return Ok((StatusCode::NOT_FOUND, "not playing now").into_response());
    };
    let id = super::listen::track_of_entry(&state, entry).await?;
    // At most High, whatever is asked, as every shared song is played.
    let ceiling = Some(crate::transcode::HIGH_KBPS);
    Ok(stream_by_id(&state, id, None, Keeping::IfWanted, ceiling, request).await?)
}

/// The lyrics of a song the party plays now or next, for someone with the
/// page open: what the live connection told them of.
pub(super) async fn lyrics(
    State(state): State<AppState>,
    ClientAddress(address): ClientAddress,
    Path(token): Path<String>,
    Query(query): Query<NowQuery>,
) -> Result<Response, Refused> {
    let Some(party) = find(&state, address, &token)? else {
        state.shares.limiter.missed(address);
        return Err(Refused::Ended);
    };
    if !query
        .g
        .as_deref()
        .is_some_and(|key| state.devices.is_guest(&token, key))
    {
        return Ok((StatusCode::FORBIDDEN, "listen along first").into_response());
    }
    let Some(entry) = entry(&party, query.id.as_deref(), COVERS_AHEAD) else {
        return Ok((StatusCode::NOT_FOUND, "not playing now").into_response());
    };
    // A song not yet added may be in a moment: the page asks again.
    match super::listen::track_of_entry(&state, entry).await {
        Ok(id) => Ok(super::share::lyrics_of(&state, id).await),
        Err(error) => {
            tracing::debug!(?error, "a party song's lyrics could not be had");
            Ok((StatusCode::SERVICE_UNAVAILABLE, "lyrics not known yet").into_response())
        }
    }
}

/// The cover of a song the party plays now or next.
pub(super) async fn cover(
    State(state): State<AppState>,
    ClientAddress(address): ClientAddress,
    Path(token): Path<String>,
    Query(query): Query<NowQuery>,
) -> Result<Response, Refused> {
    let Some(party) = find(&state, address, &token)? else {
        state.shares.limiter.missed(address);
        return Err(Refused::Ended);
    };
    current_cover(
        &state,
        &party,
        query.id.as_deref(),
        Picture::asked(query.size.as_deref()),
    )
    .await
}

/// The cover of the song with track ID `id` in the party's queue, or of the
/// one playing.
pub(super) async fn current_cover(
    state: &AppState,
    party: &SharedParty,
    id: Option<&str>,
    size: Picture,
) -> Result<Response, Refused> {
    let Some(entry) = entry(party, id, COVERS_AHEAD) else {
        return Err(Refused::Failed(ApiError::NoArt));
    };
    let cover = cover_of(state, entry).await;
    if let Some(bytes) = state.shares.picture(&state.art, &cover, size).await {
        return Ok(jpeg(bytes.as_ref().clone()));
    }
    // A song from a link has the picture its page had.
    if let Some(address) = entry["picture"].as_str()
        && let Ok(Some((bytes, kind))) = state.art.remote(address).await
    {
        return Ok((
            [
                (
                    CONTENT_TYPE,
                    HeaderValue::from_str(&kind).unwrap_or(HeaderValue::from_static("image/jpeg")),
                ),
                (CACHE_CONTROL, HeaderValue::from_static("private, no-cache")),
            ],
            Body::from(bytes),
        )
            .into_response());
    }
    Err(Refused::Failed(ApiError::NoArt))
}

fn jpeg(bytes: Vec<u8>) -> Response {
    (
        [
            (CONTENT_TYPE, HeaderValue::from_static("image/jpeg")),
            (CACHE_CONTROL, HeaderValue::from_static("private, no-cache")),
        ],
        Body::from(bytes),
    )
        .into_response()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::devices::PlayerState;

    fn playing(index: u64) -> SharedParty {
        SharedParty {
            id: Uuid::nil(),
            state: Some(PlayerState {
                queue: Some(
                    (0..10)
                        .map(|n| json!({ "track": { "id": format!("t{n}") } }))
                        .collect(),
                ),
                index,
                ..PlayerState::default()
            }),
            host_online: true,
            frame: String::new(),
        }
    }

    #[test]
    fn audio_is_for_what_plays_next_and_covers_for_all_that_is_shown() {
        let party = playing(2);
        let has = |id: &str, ahead: usize| entry(&party, Some(id), ahead).is_some();
        for (id, audio, cover) in [
            ("t0", false, false),
            ("t1", true, true),
            ("t2", true, true),
            ("t4", true, true),
            ("t5", false, true),
            ("t7", false, true),
            ("t8", false, false),
        ] {
            assert_eq!(has(id, AUDIO_AHEAD), audio, "audio of {id}");
            assert_eq!(has(id, COVERS_AHEAD), cover, "cover of {id}");
        }
        assert_eq!(entry(&party, None, 0).unwrap()["track"]["id"], "t2");
    }
}
