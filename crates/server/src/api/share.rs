//! Share links over HTTP: making, listing, changing and taking back one's
//! links, for the signed in; and, for anyone with a link, its page, the
//! small player for other sites, its pictures and audio, and oEmbed.
//! See [`crate::share`].

use std::net::IpAddr;
use std::time::Duration;

use axum::Json;
use axum::body::Body;
use axum::extract::{Path, Query, Request, State};
use axum::http::header::{
    CACHE_CONTROL, CONTENT_DISPOSITION, CONTENT_SECURITY_POLICY, CONTENT_TYPE, HOST, ORIGIN,
    REFERRER_POLICY, RETRY_AFTER, USER_AGENT, X_CONTENT_TYPE_OPTIONS,
};
use axum::http::{HeaderMap, HeaderName, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::{Extension, Router, middleware};
use serde::Deserialize;
use serde_json::json;
use uuid::Uuid;

use super::Items;
use super::auth::{Admin, ClientAddress, refusal};
use super::error::ApiError;
use super::library::{Keeping, stream_by_id};
use crate::AppState;
use crate::auth::CurrentSession;
use crate::catalog::store;
use crate::share::address::{AddressError, AddressView};
use crate::share::download::{Format, Tags};
use crate::share::page::{self, Context};
use crate::share::{
    self, Cover, Kind, Lasts, Link, LinkView, Picture, ShareError, Shared, SharedTrack,
};
use crate::storage::rendition_file;
use crate::time::unix_secs;
use crate::transcode::HIGH_KBPS;

const X_ROBOTS_TAG: HeaderName = HeaderName::from_static("x-robots-tag");
const RENDITION_HEADER: HeaderName = HeaderName::from_static("x-modulo-rendition");
const KBPS_HEADER: HeaderName = HeaderName::from_static("x-modulo-kbps");

impl From<ShareError> for ApiError {
    fn from(error: ShareError) -> Self {
        match error {
            ShareError::NotFound(what) => Self::NotFound(what),
            ShareError::NotAllowed(why) => Self::NotAllowed(why),
            ShareError::Database(error) => error.into(),
            ShareError::Random(why) => Self::Internal(why),
        }
    }
}

impl From<AddressError> for ApiError {
    fn from(error: AddressError) -> Self {
        match error {
            AddressError::Invalid(why) => Self::BadRequest(why),
            AddressError::Refused(outcome) => refusal(outcome),
            AddressError::Database(error) => error.into(),
        }
    }
}

/// Where the world reaches the server, for links and what other sites are
/// told: the public address where one is set, else the address this
/// request was made to. A browser says it in `Origin`; anyone else's host
/// is taken from `Host`, behind a proxy that says it served HTTPS as such.
pub(super) fn base_url(state: &AppState, headers: &HeaderMap) -> String {
    if let Some(address) = state.shares.address.get() {
        return address;
    }
    if let Some(origin) = headers
        .get(ORIGIN)
        .and_then(|value| value.to_str().ok())
        .and_then(|origin| share::address::tidy(origin).ok().flatten())
    {
        return origin;
    }
    let host = headers
        .get(HOST)
        .and_then(|value| value.to_str().ok())
        .filter(|host| {
            !host.is_empty()
                && host.len() <= 253
                && host
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"-.:[]".contains(&b))
        })
        .unwrap_or("localhost");
    let https = headers
        .get("x-forwarded-proto")
        .and_then(|value| value.to_str().ok())
        .is_some_and(|proto| proto.trim().eq_ignore_ascii_case("https"));
    format!("{}://{host}", if https { "https" } else { "http" })
}

// --- For the signed in ---------------------------------------------------

#[derive(Debug, Deserialize)]
pub struct NewLink {
    kind: Kind,
    id: Uuid,
    #[serde(default)]
    lasts: Lasts,
}

/// Makes a link and answers with it, the only time it is said.
pub async fn create(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    headers: HeaderMap,
    Json(new): Json<NewLink>,
) -> Result<Json<LinkView>, ApiError> {
    let now = unix_secs();
    let (link, token) =
        share::create(&state.db, &session.user, new.kind, new.id, new.lasts, now).await?;
    let mut view = share::view(&state.db, &link).await?;
    view.url = Some(format!("{}/s/{token}", base_url(&state, &headers)));
    prepare(state, link);
    Ok(Json(view))
}

/// Readies what other sites will ask for as soon as the link is shared:
/// the cover, as large as they take it and as a song's card shows it, and
/// its colors. A site gives a page only a few seconds to show all of it.
fn prepare(state: AppState, link: Link) {
    tokio::spawn(async move {
        let Ok(Some(shared)) = share::contents(&state.db, &link).await else {
            return;
        };
        let _ = state.shares.colors(&state.art, &shared.cover).await;
        let _ = state
            .shares
            .picture(&state.art, &shared.cover, Picture::Large)
            .await;
        if shared.kind == Kind::Song {
            let _ = state
                .shares
                .picture(&state.art, &shared.cover, Picture::Card)
                .await;
        }
    });
}

#[derive(Debug, Deserialize)]
pub struct ListQuery {
    #[serde(default)]
    everyone: bool,
}

/// The caller's links that work, newest first; everyone's, with whose each
/// is, for an administrator who asks.
pub async fn list(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Query(query): Query<ListQuery>,
) -> Result<Json<Items<LinkView>>, ApiError> {
    let owner = if query.everyone {
        if !session.user.is_admin {
            return Err(ApiError::Forbidden);
        }
        None
    } else {
        Some(session.user.id)
    };
    Ok(Json(Items {
        items: share::list(&state.db, owner, unix_secs()).await?,
    }))
}

#[derive(Debug, Deserialize)]
pub struct Change {
    lasts: Lasts,
}

/// Makes a link last a new length, from now.
pub async fn change(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
    Json(change): Json<Change>,
) -> Result<Json<LinkView>, ApiError> {
    Ok(Json(
        share::change(&state.db, &session.user, id, change.lasts, unix_secs()).await?,
    ))
}

/// Takes a link back: it stops working at once.
pub async fn revoke(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    share::revoke(&state.db, &session.user, id).await?;
    Ok(StatusCode::NO_CONTENT)
}

pub async fn show_address(State(state): State<AppState>, _: Admin) -> Json<AddressView> {
    Json(state.shares.address.show())
}

#[derive(Debug, Deserialize)]
pub struct AddressChange {
    /// The new address, or `null` or empty text to clear it.
    address: Option<String>,
}

pub async fn update_address(
    State(state): State<AppState>,
    Admin(session): Admin,
    Json(change): Json<AddressChange>,
) -> Result<Json<AddressView>, ApiError> {
    Ok(Json(
        state
            .shares
            .address
            .update(session.user.id, change.address.as_deref())
            .await?,
    ))
}

// --- For anyone with a link ------------------------------------------------

/// Why a shared thing was not given.
pub(super) enum Refused {
    /// Too many requests from here: how long to wait.
    Busy(Duration),
    /// The link does not work, or what it asks for is not part of it.
    Ended,
    Failed(ApiError),
}

impl From<ApiError> for Refused {
    fn from(error: ApiError) -> Self {
        Self::Failed(error)
    }
}

impl From<sqlx::Error> for Refused {
    fn from(error: sqlx::Error) -> Self {
        Self::Failed(error.into())
    }
}

impl From<getrandom::Error> for Refused {
    fn from(error: getrandom::Error) -> Self {
        Self::Failed(ApiError::Internal(error.to_string()))
    }
}

impl IntoResponse for Refused {
    fn into_response(self) -> Response {
        match self {
            Self::Busy(wait) => {
                let mut response = (
                    StatusCode::TOO_MANY_REQUESTS,
                    "too many requests; try again soon",
                )
                    .into_response();
                response
                    .headers_mut()
                    .insert(RETRY_AFTER, HeaderValue::from(wait.as_secs().max(1)));
                response
            }
            Self::Ended => {
                let mut response = (StatusCode::NOT_FOUND, page::ended()).into_response();
                response.headers_mut().insert(
                    CONTENT_TYPE,
                    HeaderValue::from_static("text/html; charset=utf-8"),
                );
                response.headers_mut().insert(
                    CONTENT_SECURITY_POLICY,
                    HeaderValue::from_static(
                        "default-src 'none'; style-src 'self'; font-src 'self'; frame-ancestors 'none'",
                    ),
                );
                response
            }
            Self::Failed(error) => error.into_response(),
        }
    }
}

/// Takes a request from `address`'s allowance.
pub(super) fn allow(state: &AppState, address: IpAddr) -> Result<(), Refused> {
    state.shares.limiter.request(address).map_err(Refused::Busy)
}

/// The link `token` opens and what it shares, for a request from
/// `address`, or why not.
async fn open(state: &AppState, address: IpAddr, token: &str) -> Result<(Link, Shared), Refused> {
    allow(state, address)?;
    state
        .shares
        .limiter
        .may_try(address)
        .map_err(Refused::Busy)?;
    let link = share::find_live(&state.db, token, unix_secs()).await?;
    let Some(link) = link else {
        state.shares.limiter.missed(address);
        return Err(Refused::Ended);
    };
    match share::contents(&state.db, &link).await? {
        Some(shared) => Ok((link, shared)),
        None => Err(Refused::Ended),
    }
}

/// The headers every answer to someone with a link carries: nothing of it
/// is kept by a cache in between, as a link that ends must stop working, nor
/// indexed, nor sent on as a referrer.
async fn shared_headers(request: Request, next: middleware::Next) -> Response {
    let mut response = next.run(request).await;
    let headers = response.headers_mut();
    if !headers.contains_key(CACHE_CONTROL) {
        headers.insert(CACHE_CONTROL, HeaderValue::from_static("private, no-store"));
    }
    headers.insert(X_ROBOTS_TAG, HeaderValue::from_static("noindex, nofollow"));
    headers.insert(REFERRER_POLICY, HeaderValue::from_static("no-referrer"));
    headers.insert(X_CONTENT_TYPE_OPTIONS, HeaderValue::from_static("nosniff"));
    headers.remove(RENDITION_HEADER);
    headers.remove(KBPS_HEADER);
    response
}

/// The routes anyone may use, without signing in.
pub fn public_routes() -> Router<AppState> {
    use axum::routing::get;
    Router::new()
        .route("/s/_/{file}", get(asset))
        .route("/s/{token}", get(page_of))
        .route("/s/{token}/embed", get(embed_of))
        // A listen party's link: what plays, live, and its audio.
        .route("/s/{token}/live", get(super::share_party::live))
        .route("/s/{token}/now/audio", get(super::share_party::audio))
        .route("/s/{token}/now/cover.jpg", get(super::share_party::cover))
        .route("/s/{token}/now/lyrics", get(super::share_party::lyrics))
        .route("/s/{token}/cover.jpg", get(cover))
        .route("/s/{token}/tracks/{track}/cover.jpg", get(track_cover))
        .route("/s/{token}/tracks/{track}/audio", get(audio))
        .route("/s/{token}/tracks/{track}/lyrics", get(lyrics))
        .route("/s/{token}/tracks/{track}/download", get(download_info))
        .route("/oembed", get(oembed))
        .layer(middleware::from_fn(shared_headers))
}

/// A page's own stylesheet, script, typeface and spacer.
async fn asset(Path(file): Path<String>) -> Response {
    let (body, kind): (&'static [u8], &str) = match file.as_str() {
        "share.css" => (page::STYLESHEET.as_bytes(), "text/css; charset=utf-8"),
        "share.js" => (page::SCRIPT.as_bytes(), "text/javascript; charset=utf-8"),
        "figtree.ttf" => (page::TYPEFACE, "font/ttf"),
        "spacer.png" => (page::SPACER, "image/png"),
        "party.js" => (
            page::PARTY_SCRIPT.as_bytes(),
            "text/javascript; charset=utf-8",
        ),
        "lyrics.js" => (
            page::LYRICS_SCRIPT.as_bytes(),
            "text/javascript; charset=utf-8",
        ),
        "icon.svg" => (page::ICON_SVG, "image/svg+xml"),
        "icon.png" => (page::ICON_PNG, "image/png"),
        "touch-icon.png" => (page::TOUCH_ICON, "image/png"),
        _ => return StatusCode::NOT_FOUND.into_response(),
    };
    (
        [
            (CONTENT_TYPE, HeaderValue::from_static(kind)),
            // The same for every link, and harmless: kept a while.
            (
                CACHE_CONTROL,
                HeaderValue::from_static("public, max-age=3600"),
            ),
        ],
        body,
    )
        .into_response()
}

/// A per-answer value for the page's `<style>`, which its policy lets run:
/// 128 bits of operating-system randomness.
pub(super) fn nonce() -> Result<String, getrandom::Error> {
    let mut bytes = [0u8; 16];
    getrandom::fill(&mut bytes)?;
    Ok(bytes.iter().map(|byte| format!("{byte:02x}")).collect())
}

pub(super) fn policy(nonce: &str, framed_by_anyone: bool) -> HeaderValue {
    let ancestors = if framed_by_anyone { "*" } else { "'none'" };
    HeaderValue::from_str(&format!(
        "default-src 'none'; script-src 'self'; style-src 'self' 'nonce-{nonce}'; \
         img-src 'self'; media-src 'self'; font-src 'self'; connect-src 'self'; \
         base-uri 'none'; form-action 'none'; frame-ancestors {ancestors}"
    ))
    .unwrap_or_else(|_| HeaderValue::from_static("default-src 'none'"))
}

/// Whether a request is from a person rather than a service reading the
/// page for a preview, so that only people count as opening a link.
fn by_a_person(headers: &HeaderMap) -> bool {
    let agent = headers
        .get(USER_AGENT)
        .and_then(|value| value.to_str().ok())
        .unwrap_or_default()
        .to_ascii_lowercase();
    ![
        "bot",
        "crawler",
        "spider",
        "preview",
        "facebookexternalhit",
        "whatsapp",
        "mastodon",
        "iframely",
        "embedly",
        "curl",
        "wget",
    ]
    .iter()
    .any(|word| agent.contains(word))
}

/// The colors of what is shared, and whether it has a picture at all.
async fn colors(state: &AppState, shared: &Shared) -> (share::art::Colors, bool) {
    match state.shares.colors(&state.art, &shared.cover).await {
        Some(colors) => (colors, true),
        None => (share::art::Colors::plain(), false),
    }
}

async fn page_of(
    State(state): State<AppState>,
    ClientAddress(address): ClientAddress,
    Path(token): Path<String>,
    headers: HeaderMap,
) -> Result<Response, Refused> {
    // A listen party's link, while it is shared.
    if let Some(party) = state.devices.shared_party(&token) {
        allow(&state, address)?;
        return super::share_party::page_of(&state, &token, party, &headers).await;
    }
    let (link, shared) = open(&state, address, &token).await?;
    if by_a_person(&headers) {
        share::opened(&state.db, link.id, unix_secs()).await?;
    }
    let (colors, cover) = colors(&state, &shared).await;
    let downloads = state
        .shares
        .downloads
        .formats(state.transcodes.ffmpeg())
        .await;
    let base = base_url(&state, &headers);
    let nonce = nonce()?;
    let html = page::page(&Context {
        base: &base,
        token: &token,
        shared: &shared,
        colors: &colors,
        cover,
        expires_at: link.expires_at,
        nonce: &nonce,
        downloads: &downloads,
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

async fn embed_of(
    State(state): State<AppState>,
    ClientAddress(address): ClientAddress,
    Path(token): Path<String>,
    headers: HeaderMap,
) -> Result<Response, Refused> {
    let (link, shared) = open(&state, address, &token).await?;
    let (colors, cover) = colors(&state, &shared).await;
    let base = base_url(&state, &headers);
    let nonce = nonce()?;
    let html = page::embed(&Context {
        base: &base,
        token: &token,
        shared: &shared,
        colors: &colors,
        cover,
        expires_at: link.expires_at,
        nonce: &nonce,
        downloads: &[],
    });
    Ok((
        [
            (
                CONTENT_TYPE,
                HeaderValue::from_static("text/html; charset=utf-8"),
            ),
            (CONTENT_SECURITY_POLICY, policy(&nonce, true)),
        ],
        html,
    )
        .into_response())
}

#[derive(Debug, Deserialize)]
pub struct CoverQuery {
    pub(super) size: Option<String>,
}

async fn picture(state: &AppState, cover: &Cover, query: &CoverQuery) -> Result<Response, Refused> {
    let bytes = state
        .shares
        .picture(&state.art, cover, Picture::asked(query.size.as_deref()))
        .await
        .ok_or(Refused::Failed(ApiError::NoArt))?;
    Ok((
        [
            (CONTENT_TYPE, HeaderValue::from_static("image/jpeg")),
            // Looked at again each time, so a link taken back takes its
            // pictures with it.
            (CACHE_CONTROL, HeaderValue::from_static("private, no-cache")),
        ],
        Body::from(bytes.as_ref().clone()),
    )
        .into_response())
}

async fn cover(
    State(state): State<AppState>,
    ClientAddress(address): ClientAddress,
    Path(token): Path<String>,
    Query(query): Query<CoverQuery>,
) -> Result<Response, Refused> {
    // A listen party's: what it plays now.
    if let Some(party) = state.devices.shared_party(&token) {
        allow(&state, address)?;
        let size = Picture::asked(query.size.as_deref());
        return super::share_party::current_cover(&state, &party, None, size).await;
    }
    let (_, shared) = open(&state, address, &token).await?;
    picture(&state, &shared.cover, &query).await
}

async fn track_cover(
    State(state): State<AppState>,
    ClientAddress(address): ClientAddress,
    Path((token, track)): Path<(String, Uuid)>,
    Query(query): Query<CoverQuery>,
) -> Result<Response, Refused> {
    let (_, shared) = open(&state, address, &token).await?;
    let track = shared.track(track).ok_or(Refused::Ended)?;
    picture(&state, &track.cover, &query).await
}

#[derive(Debug, Deserialize)]
pub struct AudioQuery {
    #[serde(default)]
    download: Option<String>,
    /// With `download`: `mp3` or `opus`, converted as it is sent, rather
    /// than the file as it is.
    #[serde(default)]
    format: Option<String>,
}

/// What a download is called: "Artist - Title.flac".
fn file_name(artist: &str, title: &str, content_type: Option<&str>) -> String {
    let extension = match content_type
        .unwrap_or_default()
        .split(';')
        .next()
        .unwrap_or_default()
    {
        "audio/flac" | "audio/x-flac" => "flac",
        "audio/mpeg" => "mp3",
        "audio/ogg" | "audio/opus" => "opus",
        "audio/mp4" | "audio/aac" | "audio/x-m4a" => "m4a",
        "audio/wav" | "audio/x-wav" | "audio/wave" => "wav",
        "audio/webm" => "webm",
        _ => "audio",
    };
    let name = if artist.is_empty() {
        title.to_owned()
    } else {
        format!("{artist} - {title}")
    };
    // Nothing a file system or a header would take amiss.
    let name: String = name
        .chars()
        .map(|c| {
            if c.is_control() || r#"\/:*?"<>|"#.contains(c) {
                '_'
            } else {
                c
            }
        })
        .collect();
    format!("{}.{extension}", name.trim())
}

/// `name` for `Content-Disposition`: plain where ASCII will do, and in full
/// as UTF-8.
fn disposition(name: &str) -> HeaderValue {
    let ascii: String = name
        .chars()
        .map(|c| {
            if c.is_ascii() && c != '"' && c != '\\' {
                c
            } else {
                '_'
            }
        })
        .collect();
    let mut encoded = String::new();
    for byte in name.bytes() {
        if byte.is_ascii_alphanumeric() || b"-._~".contains(&byte) {
            encoded.push(char::from(byte));
        } else {
            encoded.push_str(&format!("%{byte:02X}"));
        }
    }
    HeaderValue::from_str(&format!(
        "attachment; filename=\"{ascii}\"; filename*=UTF-8''{encoded}"
    ))
    .unwrap_or_else(|_| HeaderValue::from_static("attachment"))
}

/// A shared song's lyrics, for its page to show in place of the cover.
async fn lyrics(
    State(state): State<AppState>,
    ClientAddress(address): ClientAddress,
    Path((token, track)): Path<(String, Uuid)>,
) -> Result<Response, Refused> {
    let (_, shared) = open(&state, address, &token).await?;
    let track = shared.track(track).ok_or(Refused::Ended)?;
    Ok(lyrics_of(&state, track.id).await)
}

/// A song's lyrics as a page takes them: each line with its time when they
/// are timed, the words alone, or that it has none. 404 for a song without;
/// 503 while they cannot be looked up, so the page asks again later.
pub(super) async fn lyrics_of(state: &AppState, id: Uuid) -> Response {
    match state.lyrics.for_track(id).await {
        Ok(Some(found)) => Json(json!({
            "lines": found.lines,
            "plain": found.plain,
            "instrumental": found.instrumental,
        }))
        .into_response(),
        Ok(None) => (StatusCode::NOT_FOUND, "no lyrics").into_response(),
        // Not known yet (LRCLIB could not be asked, say): the page asks
        // again later, as it does not after a 404.
        Err(error) => {
            tracing::debug!(?error, "a shared song's lyrics could not be had");
            (StatusCode::SERVICE_UNAVAILABLE, "lyrics not known yet").into_response()
        }
    }
}

/// A shared song's audio, in parts as asked: at most at High, converted to
/// Opus over it, whatever asks; or with `?download`, as it is, to save.
async fn audio(
    State(state): State<AppState>,
    ClientAddress(address): ClientAddress,
    Path((token, track)): Path<(String, Uuid)>,
    Query(query): Query<AudioQuery>,
    request: Request,
) -> Result<Response, Refused> {
    let (_, shared) = open(&state, address, &token).await?;
    let track = shared.track(track).ok_or(Refused::Ended)?.clone();
    if query.download.is_some()
        && let Some(format) = query.format.as_deref().and_then(Format::asked)
    {
        return converted(&state, &track, format).await;
    }
    let ceiling = query.download.is_none().then_some(HIGH_KBPS);
    let mut response =
        stream_by_id(&state, track.id, None, Keeping::IfWanted, ceiling, request).await?;
    if query.download.is_some() && response.status().is_success() {
        let kind = response
            .headers()
            .get(CONTENT_TYPE)
            .and_then(|value| value.to_str().ok())
            .map(str::to_owned);
        let name = file_name(&track.artist, &track.title, kind.as_deref());
        response
            .headers_mut()
            .insert(CONTENT_DISPOSITION, disposition(&name));
    }
    Ok(response)
}

/// A shared song converted to `format` as it is sent, named for it.
async fn converted(
    state: &AppState,
    track: &SharedTrack,
    format: Format,
) -> Result<Response, Refused> {
    let ffmpeg = state.transcodes.ffmpeg();
    if !state
        .shares
        .downloads
        .formats(ffmpeg)
        .await
        .contains(&format)
    {
        return Ok((StatusCode::NOT_FOUND, "the server cannot make that format").into_response());
    }
    let Some(file) = song_file(state, track.id).await? else {
        return Ok((
            StatusCode::SERVICE_UNAVAILABLE,
            "its file is not on the server yet: download the original",
        )
            .into_response());
    };
    let cover = state
        .shares
        .picture(&state.art, &track.cover, Picture::Large)
        .await;
    let tags = Tags {
        title: &track.title,
        artist: &track.artist,
        album: track.album.as_deref(),
    };
    let body = state
        .shares
        .downloads
        .convert(ffmpeg, format, &file, &tags, cover)
        .await
        .map_err(|error| Refused::Failed(ApiError::Internal(error)))?;
    let name = file_name(&track.artist, &track.title, Some(format.content_type()));
    Ok((
        [
            (
                CONTENT_TYPE,
                HeaderValue::from_static(format.content_type()),
            ),
            (CONTENT_DISPOSITION, disposition(&name)),
            (CACHE_CONTROL, HeaderValue::from_static("private, no-store")),
        ],
        body,
    )
        .into_response())
}

/// The file of a song's best audio, if it is on the server.
async fn song_file(state: &AppState, id: Uuid) -> Result<Option<std::path::PathBuf>, ApiError> {
    Ok(store::best_rendition(&state.db, id)
        .await?
        .and_then(|(_, source)| {
            rendition_file(
                state.local.as_deref(),
                &state.audio,
                &source.provider,
                &source.provider_ref,
            )
        }))
}

/// What a shared song can be downloaded as, for Download's menu: its own
/// file's format and size, and the smaller files the server can make of
/// it (none while its file is not on the server), about how large each is.
async fn download_info(
    State(state): State<AppState>,
    ClientAddress(address): ClientAddress,
    Path((token, track)): Path<(String, Uuid)>,
) -> Result<Response, Refused> {
    let (_, shared) = open(&state, address, &token).await?;
    let track = shared.track(track).ok_or(Refused::Ended)?;
    let best = store::best_rendition(&state.db, track.id)
        .await
        .map_err(ApiError::from)?;
    let ms = best
        .as_ref()
        .and_then(|(rendition, _)| rendition.duration_ms)
        .or(track.duration_ms)
        .filter(|ms| *ms > 0);
    let original = best.as_ref().map(|(rendition, _)| {
        json!({ "format": codec_label(&rendition.codec), "size_bytes": rendition.size_bytes })
    });
    let formats: Vec<serde_json::Value> = if song_file(&state, track.id).await?.is_some() {
        state
            .shares
            .downloads
            .formats(state.transcodes.ffmpeg())
            .await
            .into_iter()
            .map(|format| {
                json!({
                    "format": format.name(),
                    "label": format.label(),
                    "kbps": format.kbps(),
                    "size_bytes": ms.map(|ms| ms * i64::from(format.kbps()) / 8),
                })
            })
            .collect()
    } else {
        Vec::new()
    };
    Ok(Json(json!({ "original": original, "formats": formats })).into_response())
}

/// A codec as a person names it: FLAC, MP3, Opus.
fn codec_label(codec: &str) -> String {
    match codec {
        "opus" => "Opus".to_owned(),
        "vorbis" => "Vorbis".to_owned(),
        other if other.starts_with("pcm") => "WAV".to_owned(),
        other => other.to_uppercase(),
    }
}

#[derive(Debug, Deserialize)]
pub struct OembedQuery {
    url: String,
    format: Option<String>,
    maxwidth: Option<u32>,
    maxheight: Option<u32>,
}

/// oEmbed's answer for a share link: the small player, in a frame.
async fn oembed(
    State(state): State<AppState>,
    ClientAddress(address): ClientAddress,
    Query(query): Query<OembedQuery>,
    headers: HeaderMap,
) -> Result<Response, Refused> {
    allow(&state, address)?;
    if query
        .format
        .as_deref()
        .is_some_and(|format| format != "json")
    {
        return Ok((StatusCode::NOT_IMPLEMENTED, "only JSON is answered").into_response());
    }
    let base = base_url(&state, &headers);
    let token = query
        .url
        .strip_prefix(&base)
        .and_then(|rest| rest.strip_prefix("/s/"))
        .map(|rest| rest.split(['?', '#', '/']).next().unwrap_or_default());
    let Some(token) = token else {
        return Ok((StatusCode::NOT_FOUND, "not a link of this server").into_response());
    };
    if let Some(party) = state.devices.shared_party(token) {
        return Ok(super::share_party::oembed_of(&state, token, party, &base).await);
    }
    let (link, shared) = match open(&state, address, token).await {
        Ok(found) => found,
        Err(Refused::Ended) => return Ok((StatusCode::NOT_FOUND, "no such link").into_response()),
        Err(other) => return Err(other),
    };
    let (colors, cover) = colors(&state, &shared).await;
    let now = unix_secs();
    let cache_age = link.expires_at.map_or(3600, |at| (at - now).clamp(0, 3600));
    let answer = page::oembed(
        &Context {
            base: &base,
            token,
            shared: &shared,
            colors: &colors,
            cover,
            expires_at: link.expires_at,
            nonce: "",
            downloads: &[],
        },
        query.maxwidth,
        query.maxheight,
        cache_age,
    );
    Ok(Json(answer).into_response())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn downloads_are_named_for_what_they_are() {
        assert_eq!(
            file_name("Mara Vell", "Halflight", Some("audio/flac")),
            "Mara Vell - Halflight.flac"
        );
        assert_eq!(file_name("", "A/B: C?", Some("audio/mpeg")), "A_B_ C_.mp3");
        let value = disposition("Sigur Rós - Hoppípolla.flac");
        let text = value.to_str().unwrap();
        assert!(text.starts_with("attachment; filename=\"Sigur R_s - Hopp_polla.flac\""));
        assert!(text.contains("filename*=UTF-8''Sigur%20R%C3%B3s%20-%20Hopp%C3%ADpolla.flac"));
    }

    #[test]
    fn preview_readers_are_not_people() {
        let mut headers = HeaderMap::new();
        headers.insert(
            USER_AGENT,
            HeaderValue::from_static(
                "Mozilla/5.0 (compatible; Discordbot/2.0; +https://discordapp.com)",
            ),
        );
        assert!(!by_a_person(&headers));
        headers.insert(
            USER_AGENT,
            HeaderValue::from_static("Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/131.0"),
        );
        assert!(by_a_person(&headers));
    }
}
