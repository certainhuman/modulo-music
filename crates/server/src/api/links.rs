//! Adding music from a link: `POST /links/preview` says what a page has,
//! `POST /links` adds it as an album, and `POST /links/playlist` brings in
//! a playlist's songs each as itself, to play or to save as a playlist.
//! See [`crate::links`].

use axum::extract::State;
use axum::{Extension, Json};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::catalog::store;
use crate::collections::{self, Added as AddedToPlaylist, ListedTrack, Playlist};
use crate::fetch::upgrade::Offer;
use crate::fetch::ytdlp;
use crate::library;
use crate::links::{self, LinkError, LinkPreview};

#[derive(Debug, Deserialize)]
pub struct LinkRequest {
    url: String,
    /// Whether to put it in the person's library, and have the server keep
    /// its audio: false for a song only to be played, as from a search.
    #[serde(default = "yes")]
    library: bool,
}

fn yes() -> bool {
    true
}

#[derive(Debug, Deserialize)]
pub struct PlaylistRequest {
    url: String,
    /// Whether to save it as one of the person's playlists: false for one
    /// only to be played.
    #[serde(default = "yes")]
    save: bool,
}

/// A playlist's songs, as they came in, and the playlist they were saved
/// as.
#[derive(Debug, Serialize)]
pub struct AddedPlaylist {
    /// The person's new playlist, if it was saved.
    playlist: Option<Playlist>,
    tracks: Vec<AddedTrack>,
}

/// What was added: the album, and its songs as lists show them.
#[derive(Debug, Serialize)]
pub struct Added {
    album_id: Uuid,
    tracks: Vec<AddedTrack>,
}

/// A song added, with the page (or YouTube video) it came from: which song
/// of an album is the one a search found.
#[derive(Debug, Serialize)]
pub struct AddedTrack {
    #[serde(flatten)]
    listed: ListedTrack,
    source: String,
}

impl From<LinkError> for ApiError {
    fn from(error: LinkError) -> Self {
        match error {
            LinkError::NotAllowed | LinkError::Empty | LinkError::NotOnPage => {
                Self::BadRequest(error.to_string())
            }
            LinkError::NoYtDlp => Self::Conflict {
                code: "links_unavailable",
                message: "Adding from links needs yt-dlp on the server (set MODULO_YTDLP).",
            },
            LinkError::Unreadable(why) => Self::LinkUnreadable(why),
            LinkError::Database(error) => Self::Database(error),
        }
    }
}

/// What the page at the link has on it, as it would be added.
pub async fn preview(
    State(state): State<AppState>,
    Json(request): Json<LinkRequest>,
) -> Result<Json<LinkPreview>, ApiError> {
    Ok(Json(state.links.recent_preview(&request.url).await?))
}

/// Adds what the page at the link has on it to the catalog, and, unless
/// asked not to, to the person's library, with its audio fetched from the
/// page itself.
pub async fn add(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Json(request): Json<LinkRequest>,
) -> Result<Json<Added>, ApiError> {
    let preview = state.links.recent_preview(&request.url).await?;
    let (album_id, track_ids) = links::add_to_catalog(&state.db, &preview, None).await?;
    if request.library {
        library::add_album(&state.db, session.user.id, album_id).await?;
        if let Some(fetcher) = &state.fetcher {
            for (track_id, track) in track_ids.iter().zip(&preview.tracks) {
                if store::best_rendition(&state.db, *track_id).await?.is_some() {
                    continue;
                }
                let offer = Offer {
                    source: ytdlp::PROVIDER.to_owned(),
                    candidate: links::exact_candidate(
                        &track.source,
                        &track.title,
                        track.duration_ms,
                    ),
                };
                fetcher
                    .request_track(*track_id, Some(session.user.id), Some(&offer))
                    .await?;
            }
        }
    }
    Ok(Json(Added {
        album_id,
        tracks: added_tracks(&state, &track_ids, &preview).await?,
    }))
}

/// Brings the songs of a playlist at the link into the catalog, each as
/// itself rather than as an album of the playlist, and, unless asked not
/// to, saves them as a new playlist of the person's, named as the page
/// names it. Their audio comes from their own pages, as they play.
pub async fn add_playlist(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    Json(request): Json<PlaylistRequest>,
) -> Result<Json<AddedPlaylist>, ApiError> {
    let preview = state.links.recent_preview(&request.url).await?;
    let track_ids = links::add_songs(&state.db, &preview).await?;
    let mut playlist = None;
    if request.save {
        let made =
            collections::create_playlist_named_after(&state.db, session.user.id, &preview.title)
                .await?;
        let id = made.id;
        playlist = Some(made);
        for track in &track_ids {
            if let AddedToPlaylist::Yes(now) =
                collections::add_to_playlist(&state.db, session.user.id, id, *track).await?
            {
                playlist = Some(now);
            }
        }
    }
    // Pictured once all its songs are in.
    if let Some(made) = playlist {
        playlist = Some(collections::with_covers(&state.db, made).await?);
    }
    Ok(Json(AddedPlaylist {
        playlist,
        tracks: added_tracks(&state, &track_ids, &preview).await?,
    }))
}

/// The songs added from a page, as lists show them, each with where it came
/// from.
async fn added_tracks(
    state: &AppState,
    track_ids: &[Uuid],
    preview: &LinkPreview,
) -> Result<Vec<AddedTrack>, ApiError> {
    let listed = collections::listed(&state.db, track_ids).await?;
    Ok(track_ids
        .iter()
        .zip(&preview.tracks)
        .filter_map(|(id, track)| {
            Some(AddedTrack {
                listed: listed.get(id)?.clone(),
                source: track.source.clone(),
            })
        })
        .collect())
}
