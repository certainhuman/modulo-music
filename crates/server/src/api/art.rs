//! Pictures of albums and artists, kept on the server (see `crate::art`).

use axum::extract::{Path, Query, Request, State};
use axum::http::header::CACHE_CONTROL;
use axum::http::{HeaderName, HeaderValue};
use axum::response::{IntoResponse, Response};
use serde::Deserialize;
use tower::ServiceExt;
use tower_http::services::ServeFile;
use uuid::Uuid;

use super::error::ApiError;
use crate::AppState;
use crate::art::{Picture, Size};

#[derive(Debug, Deserialize)]
pub struct SizeQuery {
    /// The width wanted, in pixels; the smallest size at least as wide is
    /// sent.
    size: Option<u32>,
}

/// Names whoever to thank for a picture, percent-encoded UTF-8.
const CREDIT: HeaderName = HeaderName::from_static("x-modulo-credit");
/// Pictures change rarely; the app keeps its own copies besides.
const KEEP_FOR: HeaderValue = HeaderValue::from_static("private, max-age=604800");

/// The cover of a MusicBrainz release group, as the Cover Art Archive has
/// it.
pub async fn release_group(
    State(state): State<AppState>,
    Path(mbid): Path<Uuid>,
    Query(query): Query<SizeQuery>,
    request: Request,
) -> Result<Response, ApiError> {
    let picture = state
        .art
        .release_group(mbid, Size::at_least(query.size))
        .await
        .map_err(ApiError::ArtUnavailable)?;
    serve(picture, request).await
}

/// The cover of a catalog album, from the Cover Art Archive or the music
/// folder.
pub async fn album(
    State(state): State<AppState>,
    Path(id): Path<Uuid>,
    Query(query): Query<SizeQuery>,
    request: Request,
) -> Result<Response, ApiError> {
    let picture = state
        .art
        .album(id, Size::at_least(query.size))
        .await
        .map_err(ApiError::ArtUnavailable)?;
    serve(picture, request).await
}

/// A photo of an artist, by their MusicBrainz ID or, for one MusicBrainz
/// does not know, their ID in the catalog: the one MusicBrainz leads to on
/// Wikimedia Commons, with its credit in `X-Modulo-Credit`; failing that,
/// for an artist some of whose songs came from YouTube Music, the picture
/// at the top of their page there.
pub async fn artist(
    State(state): State<AppState>,
    Path(id): Path<Uuid>,
    Query(query): Query<SizeQuery>,
    request: Request,
) -> Result<Response, ApiError> {
    let catalog: Option<(Uuid, Option<Uuid>)> =
        sqlx::query_as("SELECT id, mb_artist_id FROM artist WHERE mb_artist_id = ?1 OR id = ?1")
            .bind(id)
            .fetch_optional(&state.db)
            .await?;
    let mbid = match catalog {
        Some((_, mbid)) => mbid,
        None => Some(id),
    };
    let mut why_not = None;
    if let Some(mbid) = mbid {
        match state.art.artist(mbid, Size::at_least(query.size)).await {
            Ok(Some(picture)) => return serve(Some(picture), request).await,
            Ok(None) => {}
            Err(why) => why_not = Some(why),
        }
    }
    if let Some((artist, _)) = catalog
        && let Some(direct) = super::metadata::youtube_music(&state)
    {
        match state
            .artists
            .youtube_music_picture(&state.db, direct, artist)
            .await
        {
            Ok(Some(address)) => {
                if let Ok(Some((data, mime_type))) = state.art.remote(&address).await {
                    return Ok(picture_response(data, &mime_type, KEEP_FOR));
                }
            }
            Ok(None) => {}
            Err(error) => {
                tracing::info!(%error, "could not ask YouTube Music for an artist's picture");
            }
        }
    }
    match why_not {
        Some(why) => Err(ApiError::ArtUnavailable(why)),
        None => serve(None, request).await,
    }
}

/// A picture as it came, to be kept as long as `keep`.
fn picture_response(data: Vec<u8>, mime_type: &str, keep: HeaderValue) -> Response {
    let mut response = data.into_response();
    let headers = response.headers_mut();
    if let Ok(value) = HeaderValue::from_str(mime_type) {
        headers.insert(axum::http::header::CONTENT_TYPE, value);
    }
    headers.insert(CACHE_CONTROL, keep);
    response
}

#[derive(Deserialize)]
pub struct RemoteQuery {
    url: String,
}

/// A picture from one of the music sites links lead to, by its address, as
/// YouTube Music's search results show: through the server, so that pages
/// ask only it.
pub async fn remote(
    State(state): State<AppState>,
    Query(query): Query<RemoteQuery>,
) -> Result<Response, ApiError> {
    let (data, mime_type) = state
        .art
        .remote(&query.url)
        .await
        .map_err(ApiError::ArtUnavailable)?
        .ok_or(ApiError::NoArt)?;
    let mut response = data.into_response();
    let headers = response.headers_mut();
    if let Ok(value) = HeaderValue::from_str(&mime_type) {
        headers.insert(axum::http::header::CONTENT_TYPE, value);
    }
    headers.insert(
        CACHE_CONTROL,
        HeaderValue::from_static("private, max-age=86400"),
    );
    Ok(response)
}

async fn serve(picture: Option<Picture>, request: Request) -> Result<Response, ApiError> {
    let picture = picture.ok_or(ApiError::NoArt)?;
    let mime = picture.mime_type.parse().unwrap_or(mime::IMAGE_JPEG);
    let mut response = ServeFile::new_with_mime(&picture.path, &mime)
        .oneshot(request)
        .await
        .map_err(|error| ApiError::Internal(error.to_string()))?
        .into_response();
    let headers = response.headers_mut();
    headers.insert(CACHE_CONTROL, KEEP_FOR);
    if let Some(credit) = picture.credit
        && let Ok(value) = HeaderValue::from_str(&percent_encode(&credit))
    {
        headers.insert(CREDIT, value);
    }
    Ok(response)
}

/// `text` with everything but unreserved ASCII percent-encoded, so any
/// name survives a header.
fn percent_encode(text: &str) -> String {
    let mut encoded = String::with_capacity(text.len());
    for byte in text.bytes() {
        if byte.is_ascii_alphanumeric() || b"-_.~ ,:()".contains(&byte) {
            encoded.push(byte as char);
        } else {
            encoded.push_str(&format!("%{byte:02X}"));
        }
    }
    encoded
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn credits_survive_a_header() {
        assert_eq!(
            percent_encode("Photo: Raph_PH, CC BY 4.0"),
            "Photo: Raph_PH, CC BY 4.0"
        );
        assert_eq!(percent_encode("Björk & co"), "Bj%C3%B6rk %26 co");
    }
}
