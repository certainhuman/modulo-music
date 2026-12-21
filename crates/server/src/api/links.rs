//! Adding music from a link: `POST /links/preview` says what a page has,
//! `POST /links` adds it as an album, and `POST /links/playlist` brings in
//! a playlist's songs each as itself, to play or to save as a playlist.
//! See [`crate::links`].
//!
//! A link to one of this server's own shared pages (`/s/{token}`, see
//! [`crate::share`]) is to what the catalog has already: it is not read
//! but looked up, and adding it puts the album in the person's library, or
//! the playlist among theirs, to follow as its owner changes it.

use axum::extract::State;
use axum::http::HeaderMap;
use axum::http::header::{HOST, ORIGIN};
use axum::{Extension, Json};
use reqwest::Url;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::changed;
use super::error::ApiError;
use crate::AppState;
use crate::auth::CurrentSession;
use crate::catalog::store;
use crate::collections::{self, Added as AddedToPlaylist, AlbumRef, Cover, ListedTrack, Playlist};
use crate::devices::Change;
use crate::fetch::upgrade::Offer;
use crate::fetch::ytdlp;
use crate::library;
use crate::links::{self, LinkError, LinkPreview, LinkTrack};
use crate::share::{self, Kind};
use crate::time::unix_secs;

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
            LinkError::NotAllowed
            | LinkError::Empty
            | LinkError::NotOnPage
            | LinkError::ShareKind(_) => Self::BadRequest(error.to_string()),
            LinkError::ShareEnded => Self::Conflict {
                code: "share_link_ended",
                message: "This link has ended.",
            },
            LinkError::ShareElsewhere => Self::Conflict {
                code: "share_link_elsewhere",
                message: "That link is from another Modulo server.",
            },
            LinkError::ShareParty => Self::Conflict {
                code: "share_link_party",
                message: "That link is to a listen party: open it in a browser to listen along.",
            },
            LinkError::NoYtDlp => Self::Conflict {
                code: "links_unavailable",
                message: "Adding from links needs yt-dlp on the server (set MODULO_YTDLP).",
            },
            LinkError::Unreadable(why) => Self::LinkUnreadable(why),
            LinkError::Database(error) => Self::Database(error),
        }
    }
}

/// What the page at a link has on it, and, for one of this server's
/// shared pages, what in the catalog it is.
#[derive(Debug, Serialize)]
pub struct Preview {
    #[serde(flatten)]
    page: LinkPreview,
    #[serde(skip_serializing_if = "Option::is_none")]
    shared: Option<SharedPreview>,
}

/// What a link to one of this server's shared pages is to.
#[derive(Debug, Serialize)]
pub struct SharedPreview {
    kind: Kind,
    /// The song's, album's or playlist's ID.
    id: Uuid,
    /// The album shared, or the song's, if it is on one: what adding it to
    /// the library adds.
    album_id: Option<Uuid>,
    /// What it is pictured by: an album's cover, a song's album's, or a
    /// playlist's first few.
    covers: Vec<Cover>,
    /// Its songs, as lists show them.
    tracks: Vec<ListedTrack>,
}

/// What the page at the link has on it, as it would be added.
pub async fn preview(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(request): Json<LinkRequest>,
) -> Result<Json<Preview>, ApiError> {
    if let Some(found) = shared_link(&state, &headers, &request.url).await? {
        return Ok(Json(found.preview(&request.url)));
    }
    Ok(Json(Preview {
        page: state.links.recent_preview(&request.url).await?,
        shared: None,
    }))
}

/// Adds what the page at the link has on it to the catalog, and, unless
/// asked not to, to the person's library, with its audio fetched from the
/// page itself.
///
/// For a link to one of this server's shared pages, adds the album shared,
/// or the song's album, to the library.
pub async fn add(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    headers: HeaderMap,
    Json(request): Json<LinkRequest>,
) -> Result<Json<Added>, ApiError> {
    if let Some(found) = shared_link(&state, &headers, &request.url).await? {
        let album_id = match (found.kind, found.album_id) {
            (Kind::Playlist, _) => {
                return Err(LinkError::ShareKind(
                    "That link is to a playlist: add it to your playlists instead.",
                )
                .into());
            }
            (_, Some(album)) => album,
            (_, None) => {
                return Err(LinkError::ShareKind(
                    "That song is on no album here: make it a favorite or put it in a playlist instead.",
                )
                .into());
            }
        };
        if request.library {
            library::add_album(&state.db, session.user.id, album_id).await?;
            changed::own(&state, &session, Change::Library);
        }
        return Ok(Json(Added {
            album_id,
            tracks: found.added_tracks(),
        }));
    }
    let preview = state.links.recent_preview(&request.url).await?;
    let (album_id, track_ids) = links::add_to_catalog(&state.db, &preview, None).await?;
    if request.library {
        library::add_album(&state.db, session.user.id, album_id).await?;
        changed::own(&state, &session, Change::Library);
        for (track_id, track) in track_ids.iter().zip(&preview.tracks) {
            if store::best_rendition(&state.db, *track_id).await?.is_some() {
                continue;
            }
            let offer = Offer {
                source: ytdlp::PROVIDER.to_owned(),
                candidate: links::exact_candidate(&track.source, &track.title, track.duration_ms),
            };
            state
                .fetcher
                .request_track(*track_id, Some(session.user.id), Some(&offer))
                .await?;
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
///
/// For a link to one of this server's shared playlists, puts that playlist
/// among the person's, to follow as its owner changes it, rather than a
/// copy (see [`collections::follow`]).
pub async fn add_playlist(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    headers: HeaderMap,
    Json(request): Json<PlaylistRequest>,
) -> Result<Json<AddedPlaylist>, ApiError> {
    if let Some(found) = shared_link(&state, &headers, &request.url).await? {
        if found.kind != Kind::Playlist {
            return Err(LinkError::ShareKind(match found.kind {
                Kind::Album => "That link is to an album: add it to your library instead.",
                _ => "That link is to a song, not a playlist.",
            })
            .into());
        }
        let mut playlist = None;
        if request.save {
            let followed = collections::follow(&state.db, session.user.id, found.id)
                .await?
                .ok_or(LinkError::ShareEnded)?;
            // Its owner sees whom it is shared with.
            changed::playlist(&state, &session, followed.id, Vec::new()).await;
            playlist = Some(collections::with_covers(&state.db, followed).await?);
        }
        return Ok(Json(AddedPlaylist {
            playlist,
            tracks: found.added_tracks(),
        }));
    }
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
        changed::own(&state, &session, Change::Playlist(made.id));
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

// --- This server's own share links -------------------------------------------

/// What a link to one of this server's shared pages is to, as it is now.
struct SharedItem {
    kind: Kind,
    id: Uuid,
    title: String,
    /// Who the album or song is by, or whose the playlist is.
    by: String,
    year: Option<String>,
    album_id: Option<Uuid>,
    covers: Vec<Cover>,
    tracks: Vec<ListedTrack>,
}

impl SharedItem {
    fn preview(self, url: &str) -> Preview {
        let page = LinkPreview {
            url: url.trim().to_owned(),
            title: self.title,
            artist: self.by,
            kind: match self.kind {
                Kind::Song => "Song",
                Kind::Album => "Album",
                Kind::Playlist => "Playlist",
            }
            .to_owned(),
            year: self.year,
            picture: None,
            tracks: self
                .tracks
                .iter()
                .zip(1..)
                .map(|(listed, position)| LinkTrack {
                    position,
                    title: listed.track.title.clone(),
                    artist: share::credit_text(&listed.track.artists),
                    duration_ms: listed.track.duration_ms,
                    // Already in the catalog: nothing to read or stream it
                    // from but this server.
                    source: String::new(),
                    picture: None,
                })
                .collect(),
            is_list: self.kind != Kind::Song,
        };
        Preview {
            page,
            shared: Some(SharedPreview {
                kind: self.kind,
                id: self.id,
                album_id: self.album_id,
                covers: self.covers,
                tracks: self.tracks,
            }),
        }
    }

    /// Its songs as adding a link answers them, with nowhere they came
    /// from but the catalog.
    fn added_tracks(self) -> Vec<AddedTrack> {
        self.tracks
            .into_iter()
            .map(|listed| AddedTrack {
                listed,
                source: String::new(),
            })
            .collect()
    }
}

/// What `url` shares, if it is a link to a shared page (`…/s/{token}`); or
/// why it cannot be added, if it is one but not a working link of this
/// server's. `None` for any other link.
async fn shared_link(
    state: &AppState,
    headers: &HeaderMap,
    url: &str,
) -> Result<Option<SharedItem>, LinkError> {
    let Some((host, token)) = links::share_link(url) else {
        return Ok(None);
    };
    if state.devices.shared_party(&token).is_some() {
        return Err(LinkError::ShareParty);
    }
    let Some(link) = share::find_live(&state.db, &token, unix_secs()).await? else {
        // A token none of this server's links has: one that ended here, or
        // another server's.
        return Err(if is_ours(state, headers, &host) {
            LinkError::ShareEnded
        } else {
            LinkError::ShareElsewhere
        });
    };
    shared_item(state, &link)
        .await?
        .map(Some)
        .ok_or(LinkError::ShareEnded)
}

/// What `link` shares, as the catalog has it now; `None` if it is gone.
async fn shared_item(state: &AppState, link: &share::Link) -> sqlx::Result<Option<SharedItem>> {
    let db = &state.db;
    let id = link.item_id();
    Ok(Some(match link.kind() {
        Kind::Song => {
            let Some(listed) = collections::listed(db, &[id]).await?.remove(&id) else {
                return Ok(None);
            };
            SharedItem {
                kind: Kind::Song,
                id,
                title: listed.track.title.clone(),
                by: share::credit_text(&listed.track.artists),
                year: None,
                album_id: listed.album.as_ref().map(|album| album.id),
                covers: cover_of(&listed).into_iter().collect(),
                tracks: vec![listed],
            }
        }
        Kind::Album => {
            let Some(detail) = store::get_album(db, id).await? else {
                return Ok(None);
            };
            let ids: Vec<Uuid> = detail.tracks.iter().map(|place| place.track.id).collect();
            let mut listed = collections::listed(db, &ids).await?;
            let here = AlbumRef {
                id,
                title: detail.album.title.clone(),
            };
            let tracks = ids
                .iter()
                .filter_map(|track| listed.remove(track))
                .map(|mut track| {
                    // On this album, whichever else it is on too.
                    track.album = Some(here.clone());
                    track.release_group = None;
                    track
                })
                .collect();
            SharedItem {
                kind: Kind::Album,
                id,
                title: detail.album.title.clone(),
                by: share::credit_text(&detail.album.artists),
                year: detail
                    .album
                    .first_release_date
                    .as_deref()
                    .and_then(|date| date.get(..4))
                    .map(str::to_owned),
                album_id: Some(id),
                covers: vec![Cover::Album(id)],
                tracks,
            }
        }
        Kind::Playlist => {
            // As whoever shared it sees it, as its page shows it.
            let Some(detail) = collections::playlist(db, link.account_id, id).await? else {
                return Ok(None);
            };
            let playlist = collections::with_covers(db, detail.playlist).await?;
            SharedItem {
                kind: Kind::Playlist,
                id,
                title: playlist.name,
                by: playlist.owner,
                year: None,
                album_id: None,
                covers: playlist.covers,
                tracks: detail.tracks.into_iter().map(|entry| entry.track).collect(),
            }
        }
    }))
}

fn cover_of(listed: &ListedTrack) -> Option<Cover> {
    match (&listed.album, &listed.release_group) {
        (Some(album), _) => Some(Cover::Album(album.id)),
        (None, Some(group)) => Some(Cover::ReleaseGroup(group.musicbrainz_id)),
        (None, None) => None,
    }
}

/// Whether `host` is this server's: at its public address, or where this
/// request was made to. Only says which refusal a link that works nowhere
/// here gets: a link that works is this server's wherever it says it is.
fn is_ours(state: &AppState, headers: &HeaderMap, host: &str) -> bool {
    let host_of = |address: &str| {
        Url::parse(address)
            .ok()
            .and_then(|url| url.host_str().map(str::to_ascii_lowercase))
    };
    let header = |name| headers.get(name).and_then(|value| value.to_str().ok());
    [
        state.shares.address.get().as_deref().and_then(host_of),
        header(ORIGIN).and_then(host_of),
        header(HOST).and_then(|host| host_of(&format!("http://{host}"))),
    ]
    .into_iter()
    .flatten()
    .any(|ours| ours == host)
}
