//! Share links: a link anyone may open, without an account, to listen to a
//! song, an album or a playlist and download its songs.
//!
//! A link is a capability: a long random token in its address, of which the
//! server keeps only a hash, as it does of sign-in tokens. It grants that
//! one item's page, pictures and audio, and nothing else; it works only
//! while it lasts, while its owner's account is enabled, and, for a
//! playlist, while its owner can still see it. Every way a link can stop
//! working answers alike, so nobody learns from a link why it stopped.
//!
//! The page itself, the card Discord draws from it and the oEmbed answer
//! are in [`page`]; the address links are made with in [`address`]; and
//! how often anyone may ask in [`limit`].

pub mod address;
pub mod art;
pub mod download;
pub mod limit;
pub mod page;

use std::collections::HashMap;
use std::fmt::Write as _;
use std::sync::{Arc, Mutex};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use sqlx::{SqliteConnection, SqlitePool};
use uuid::Uuid;

use crate::auth::User;
use crate::catalog::{ArtistCredit, store};
use crate::collections;

/// What serving share links keeps between requests.
pub struct Shares {
    pub limiter: limit::ShareLimiter,
    pub address: address::PublicAddress,
    pub colors: art::ColorCache,
    /// Shared songs converted for download.
    pub downloads: download::Downloads,
    /// Covers lately made into JPEGs, by cover and size.
    pictures: Mutex<HashMap<(Cover, Picture), Arc<Vec<u8>>>>,
}

/// How large a cover is made into a JPEG.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Picture {
    /// A row's, 300 pixels square.
    Small,
    /// A song's in a Discord card: as wide as the card, so it fills it.
    Card,
    /// The page's, and what other sites show: 1200 pixels square.
    Large,
}

impl Picture {
    /// The size `?size=` asks for: `small`, `card`, or else large.
    pub fn asked(size: Option<&str>) -> Self {
        match size {
            Some("small") => Self::Small,
            Some("card") => Self::Card,
            _ => Self::Large,
        }
    }

    fn pixels(self) -> u32 {
        match self {
            Self::Small => 300,
            Self::Card => page::CARD_WIDTH,
            Self::Large => 1200,
        }
    }

    /// The size of the art it is made from.
    fn art(self) -> crate::art::Size {
        match self {
            Self::Small => crate::art::Size::Small,
            Self::Card => crate::art::Size::Medium,
            Self::Large => crate::art::Size::Large,
        }
    }
}

/// Covers kept made into JPEGs at most.
const MOST_PICTURES: usize = 64;

impl Shares {
    pub fn new(address: address::PublicAddress) -> Self {
        Self {
            limiter: limit::ShareLimiter::new(),
            address,
            colors: art::ColorCache::default(),
            downloads: download::Downloads::new(),
            pictures: Mutex::new(HashMap::new()),
        }
    }

    /// `cover` as a JPEG of `size`, as lately made or made now.
    pub async fn picture(
        &self,
        art: &crate::art::Art,
        cover: &Cover,
        size: Picture,
    ) -> Option<Arc<Vec<u8>>> {
        let key = (cover.clone(), size);
        if let Some(bytes) = self.lock_pictures().get(&key) {
            return Some(Arc::clone(bytes));
        }
        let image = art::load(art, cover, size.art()).await?;
        let pixels = size.pixels();
        let bytes = Arc::new(
            tokio::task::spawn_blocking(move || art::jpeg(&image, pixels))
                .await
                .ok()?,
        );
        let mut pictures = self.lock_pictures();
        if pictures.len() >= MOST_PICTURES {
            pictures.clear();
        }
        pictures.insert(key, Arc::clone(&bytes));
        Some(bytes)
    }

    /// The colors of `cover`, as worked out before or now; `None` when it
    /// has no picture.
    pub async fn colors(&self, art: &crate::art::Art, cover: &Cover) -> Option<art::Colors> {
        if let Some(colors) = self.colors.get(cover) {
            return colors;
        }
        let colors = match art::load(art, cover, crate::art::Size::Small).await {
            Some(image) => tokio::task::spawn_blocking(move || art::colors_of(&image))
                .await
                .ok(),
            None => None,
        };
        self.colors.put(cover.clone(), colors.clone());
        colors
    }

    fn lock_pictures(&self) -> std::sync::MutexGuard<'_, HashMap<(Cover, Picture), Arc<Vec<u8>>>> {
        self.pictures
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

/// Random bytes in a token: 144 bits, 24 characters of an address.
const TOKEN_BYTES: usize = 18;
/// Characters in a token.
pub const TOKEN_LENGTH: usize = TOKEN_BYTES * 4 / 3;

/// Whether `id` names a song, an album or a playlist.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Kind {
    Song,
    Album,
    Playlist,
}

/// How long a link lasts from when it is made or changed.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum Lasts {
    #[serde(rename = "1d")]
    Day,
    #[default]
    #[serde(rename = "7d")]
    Week,
    #[serde(rename = "30d")]
    Month,
    /// Until it is taken back. Only an administrator may make one.
    #[serde(rename = "forever")]
    Forever,
}

impl Lasts {
    /// Seconds it lasts, or `None` for ever.
    pub fn seconds(self) -> Option<i64> {
        const DAY: i64 = 24 * 60 * 60;
        match self {
            Self::Day => Some(DAY),
            Self::Week => Some(7 * DAY),
            Self::Month => Some(30 * DAY),
            Self::Forever => None,
        }
    }
}

/// Why a link could not be made, changed or taken back.
#[derive(Debug, thiserror::Error)]
pub enum ShareError {
    #[error("no such {0}")]
    NotFound(&'static str),
    #[error("{0}")]
    NotAllowed(&'static str),
    #[error(transparent)]
    Database(#[from] sqlx::Error),
    #[error("no randomness for a token: {0}")]
    Random(String),
}

const FOREVER_ADMINS_ONLY: &str = "only an administrator can make a link that does not end";
const NOT_YOURS: &str = "only whoever made a link, or an administrator, can change it";

/// A link as it is kept.
#[derive(Debug, Clone, PartialEq, Eq, sqlx::FromRow)]
pub struct Link {
    pub id: Uuid,
    pub account_id: Uuid,
    pub track_id: Option<Uuid>,
    pub album_id: Option<Uuid>,
    pub playlist_id: Option<Uuid>,
    pub created_at: i64,
    pub expires_at: Option<i64>,
    pub opened_count: i64,
    pub last_opened_at: Option<i64>,
}

impl Link {
    pub fn kind(&self) -> Kind {
        match (self.track_id, self.album_id) {
            (Some(_), _) => Kind::Song,
            (None, Some(_)) => Kind::Album,
            (None, None) => Kind::Playlist,
        }
    }

    /// What it is to.
    pub fn item_id(&self) -> Uuid {
        self.track_id
            .or(self.album_id)
            .or(self.playlist_id)
            .unwrap_or_default()
    }
}

/// A link as the app lists it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct LinkView {
    pub id: Uuid,
    pub kind: Kind,
    /// The song's, album's or playlist's ID.
    pub item_id: Uuid,
    pub title: String,
    /// Who the song or album is by; `None` for a playlist.
    pub artist: Option<String>,
    /// For the picture shown beside it: the album, or for a song on none,
    /// its MusicBrainz release group.
    pub album_id: Option<Uuid>,
    pub release_group_id: Option<Uuid>,
    /// Unix seconds.
    pub created_at: i64,
    /// Unix seconds; `None` for a link that does not end.
    pub expires_at: Option<i64>,
    pub opened_count: i64,
    pub last_opened_at: Option<i64>,
    /// Whose it is, in a list of everyone's.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub owner: Option<String>,
    /// The link itself: given once, when it is made, as only its hash is
    /// kept.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
}

/// A fresh token and the hash kept of it.
pub fn new_token() -> Result<(String, [u8; 32]), ShareError> {
    let mut bytes = [0u8; TOKEN_BYTES];
    getrandom::fill(&mut bytes).map_err(|error| ShareError::Random(error.to_string()))?;
    let token = base64url(&bytes);
    let hash = token_hash(&token);
    Ok((token, hash))
}

pub fn token_hash(token: &str) -> [u8; 32] {
    Sha256::digest(token.as_bytes()).into()
}

/// Whether `text` could be a token at all, so that anything else is turned
/// away without asking the database.
pub fn looks_like_token(text: &str) -> bool {
    text.len() == TOKEN_LENGTH
        && text
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-' || byte == b'_')
}

/// `bytes` in URL-safe Base64 without padding; for whole groups of three.
fn base64url(bytes: &[u8]) -> String {
    const ALPHABET: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    let mut out = String::with_capacity(bytes.len() * 4 / 3);
    for group in bytes.chunks(3) {
        let n = group
            .iter()
            .enumerate()
            .fold(0u32, |n, (i, byte)| n | u32::from(*byte) << (16 - 8 * i));
        for i in 0..=group.len() {
            out.push(char::from(ALPHABET[(n >> (18 - 6 * i) & 63) as usize]));
        }
    }
    out
}

/// An artist credit as one line: "A feat. B".
pub fn credit_text(credits: &[ArtistCredit]) -> String {
    let mut text = String::new();
    for credit in credits {
        let _ = write!(text, "{}{}", credit.name, credit.join_phrase);
    }
    text.trim().to_owned()
}

/// What makes a link work, beyond its hash, for a link `l` of account `a`
/// (see the module's documentation). `?2` is now, in Unix seconds.
macro_rules! live {
    () => {
        concat!(
            "NOT a.disabled
             AND (l.expires_at > ?2 OR (l.expires_at IS NULL AND a.is_admin))
             AND (l.playlist_id IS NULL OR EXISTS (
                 SELECT 1 FROM playlist p
                 LEFT JOIN playlist_share s ON s.playlist_id = p.id AND s.account_id = l.account_id
                 WHERE p.id = l.playlist_id
                   AND (p.account_id = l.account_id OR s.account_id IS NOT NULL))
               OR ",
            crate::groups::through_a_collection!("l.account_id", "l.playlist_id"),
            ")"
        )
    };
}

/// Makes a link to `item` for `owner`, lasting `lasts` from `now`. Returns
/// it with its token, which is not kept.
pub async fn create(
    db: &SqlitePool,
    owner: &User,
    kind: Kind,
    item: Uuid,
    lasts: Lasts,
    now: i64,
) -> Result<(Link, String), ShareError> {
    if lasts == Lasts::Forever && !owner.is_admin {
        return Err(ShareError::NotAllowed(FOREVER_ADMINS_ONLY));
    }
    match kind {
        Kind::Song if !store::track_exists(db, item).await? => {
            return Err(ShareError::NotFound("song"));
        }
        Kind::Album if !store::album_exists(db, item).await? => {
            return Err(ShareError::NotFound("album"));
        }
        Kind::Playlist if !collections::can_see(db, owner.id, item).await? => {
            return Err(ShareError::NotFound("playlist"));
        }
        _ => {}
    }
    let (token, hash) = new_token()?;
    let link = Link {
        id: Uuid::now_v7(),
        account_id: owner.id,
        track_id: (kind == Kind::Song).then_some(item),
        album_id: (kind == Kind::Album).then_some(item),
        playlist_id: (kind == Kind::Playlist).then_some(item),
        created_at: now,
        expires_at: lasts.seconds().map(|seconds| now + seconds),
        opened_count: 0,
        last_opened_at: None,
    };
    sqlx::query(
        "INSERT INTO share_link
             (id, token_hash, account_id, track_id, album_id, playlist_id, created_at, expires_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
    )
    .bind(link.id)
    .bind(hash.as_slice())
    .bind(link.account_id)
    .bind(link.track_id)
    .bind(link.album_id)
    .bind(link.playlist_id)
    .bind(link.created_at)
    .bind(link.expires_at)
    .execute(db)
    .await?;
    Ok((link, token))
}

/// The link `token` opens, if it is one that works as of `now`.
pub async fn find_live(db: &SqlitePool, token: &str, now: i64) -> sqlx::Result<Option<Link>> {
    if !looks_like_token(token) {
        return Ok(None);
    }
    sqlx::query_as(concat!(
        "SELECT l.id, l.account_id, l.track_id, l.album_id, l.playlist_id, l.created_at,
                l.expires_at, l.opened_count, l.last_opened_at
         FROM share_link l JOIN account a ON a.id = l.account_id
         WHERE l.token_hash = ?1 AND ",
        live!()
    ))
    .bind(token_hash(token).as_slice())
    .bind(now)
    .fetch_optional(db)
    .await
}

/// Counts an opening of the link's page by a person.
pub async fn opened(db: &SqlitePool, id: Uuid, now: i64) -> sqlx::Result<()> {
    sqlx::query(
        "UPDATE share_link SET opened_count = opened_count + 1, last_opened_at = ? WHERE id = ?",
    )
    .bind(now)
    .bind(id)
    .execute(db)
    .await?;
    Ok(())
}

/// The links that work as of `now`: `owner`'s, or everyone's for `None`,
/// newest first, with whose each is when they are everyone's.
pub async fn list(db: &SqlitePool, owner: Option<Uuid>, now: i64) -> sqlx::Result<Vec<LinkView>> {
    let rows: Vec<(
        Uuid,
        Uuid,
        Option<Uuid>,
        Option<Uuid>,
        Option<Uuid>,
        i64,
        Option<i64>,
        i64,
        Option<i64>,
        String,
    )> = sqlx::query_as(concat!(
        "SELECT l.id, l.account_id, l.track_id, l.album_id, l.playlist_id, l.created_at,
                    l.expires_at, l.opened_count, l.last_opened_at, a.username
             FROM share_link l JOIN account a ON a.id = l.account_id
             WHERE (?1 IS NULL OR l.account_id = ?1) AND ",
        live!(),
        " ORDER BY l.created_at DESC, l.id DESC"
    ))
    .bind(owner)
    .bind(now)
    .fetch_all(db)
    .await?;
    let mut views = Vec::with_capacity(rows.len());
    for (
        id,
        account_id,
        track_id,
        album_id,
        playlist_id,
        created_at,
        expires_at,
        opened_count,
        last_opened_at,
        username,
    ) in rows
    {
        let link = Link {
            id,
            account_id,
            track_id,
            album_id,
            playlist_id,
            created_at,
            expires_at,
            opened_count,
            last_opened_at,
        };
        let mut view = view(db, &link).await?;
        if owner.is_none() {
            view.owner = Some(username);
        }
        views.push(view);
    }
    Ok(views)
}

/// `link` as the app lists it: what it is to, named.
pub async fn view(db: &SqlitePool, link: &Link) -> sqlx::Result<LinkView> {
    let (title, artist, album_id, release_group_id) = match link.kind() {
        Kind::Song => {
            let id = link.item_id();
            let listed = collections::listed(db, &[id]).await?;
            match listed.get(&id) {
                Some(listed) => (
                    listed.track.title.clone(),
                    Some(credit_text(&listed.track.artists)),
                    listed.album.as_ref().map(|album| album.id),
                    listed
                        .release_group
                        .as_ref()
                        .map(|group| group.musicbrainz_id),
                ),
                None => (String::new(), None, None, None),
            }
        }
        Kind::Album => {
            let id = link.item_id();
            let albums = store::albums_by_id(db, &[id]).await?;
            match albums.get(&id) {
                Some(album) => (
                    album.title.clone(),
                    Some(credit_text(&album.artists)),
                    Some(id),
                    None,
                ),
                None => (String::new(), None, None, None),
            }
        }
        Kind::Playlist => {
            let name: Option<String> = sqlx::query_scalar("SELECT name FROM playlist WHERE id = ?")
                .bind(link.item_id())
                .fetch_optional(db)
                .await?;
            (name.unwrap_or_default(), None, None, None)
        }
    };
    Ok(LinkView {
        id: link.id,
        kind: link.kind(),
        item_id: link.item_id(),
        title,
        artist,
        album_id,
        release_group_id,
        created_at: link.created_at,
        expires_at: link.expires_at,
        opened_count: link.opened_count,
        last_opened_at: link.last_opened_at,
        owner: None,
        url: None,
    })
}

/// The link `id`, if `caller` may change it: their own, or any if they are
/// an administrator.
async fn mine(db: &SqlitePool, caller: &User, id: Uuid) -> Result<Link, ShareError> {
    let link: Option<Link> = sqlx::query_as(
        "SELECT id, account_id, track_id, album_id, playlist_id, created_at, expires_at,
                opened_count, last_opened_at
         FROM share_link WHERE id = ?",
    )
    .bind(id)
    .fetch_optional(db)
    .await?;
    let link = link.ok_or(ShareError::NotFound("link"))?;
    if link.account_id != caller.id && !caller.is_admin {
        // Someone else's link is not even there, to anyone but its owner
        // and administrators.
        return Err(ShareError::NotFound("link"));
    }
    Ok(link)
}

/// Makes link `id` last `lasts` from `now`, as `caller` asks.
pub async fn change(
    db: &SqlitePool,
    caller: &User,
    id: Uuid,
    lasts: Lasts,
    now: i64,
) -> Result<LinkView, ShareError> {
    let mut link = mine(db, caller, id).await?;
    if lasts == Lasts::Forever && !caller.is_admin {
        return Err(ShareError::NotAllowed(FOREVER_ADMINS_ONLY));
    }
    link.expires_at = lasts.seconds().map(|seconds| now + seconds);
    sqlx::query("UPDATE share_link SET expires_at = ? WHERE id = ?")
        .bind(link.expires_at)
        .bind(id)
        .execute(db)
        .await?;
    Ok(view(db, &link).await?)
}

/// Takes link `id` back, as `caller` asks: it stops working at once.
pub async fn revoke(db: &SqlitePool, caller: &User, id: Uuid) -> Result<(), ShareError> {
    let link = mine(db, caller, id).await?;
    if link.account_id != caller.id && !caller.is_admin {
        return Err(ShareError::NotAllowed(NOT_YOURS));
    }
    sqlx::query("DELETE FROM share_link WHERE id = ?")
        .bind(id)
        .execute(db)
        .await?;
    Ok(())
}

/// Takes back every link of `account`, as when it is disabled.
pub async fn forget_account(conn: &mut SqliteConnection, account: Uuid) -> sqlx::Result<u64> {
    Ok(sqlx::query("DELETE FROM share_link WHERE account_id = ?")
        .bind(account)
        .execute(conn)
        .await?
        .rows_affected())
}

/// Deletes links that ended before `now`. Links that stopped working for
/// another reason go with what made them stop.
pub async fn forget_ended(db: &SqlitePool, now: i64) -> sqlx::Result<u64> {
    Ok(sqlx::query("DELETE FROM share_link WHERE expires_at <= ?")
        .bind(now)
        .execute(db)
        .await?
        .rows_affected())
}

/// A song on a shared page.
#[derive(Debug, Clone, PartialEq)]
pub struct SharedTrack {
    pub id: Uuid,
    pub title: String,
    pub artist: String,
    /// The album it is from, by name.
    pub album: Option<String>,
    pub duration_ms: Option<i64>,
    /// Its own cover.
    pub cover: Cover,
}

/// A picture of something shared.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub enum Cover {
    Album(Uuid),
    ReleaseGroup(Uuid),
    /// A playlist's: the covers of its first albums, four to a square.
    Mosaic(Vec<Cover>),
    None,
}

/// What a link's page shows.
#[derive(Debug, Clone, PartialEq)]
pub struct Shared {
    pub kind: Kind,
    pub title: String,
    /// Who the song or album is by; `None` for a playlist.
    pub artist: Option<String>,
    /// The album's year, or the song's album's name.
    pub year: Option<String>,
    pub album: Option<String>,
    pub tracks: Vec<SharedTrack>,
    pub cover: Cover,
}

impl Shared {
    pub fn track(&self, id: Uuid) -> Option<&SharedTrack> {
        self.tracks.iter().find(|track| track.id == id)
    }

    pub fn total_ms(&self) -> i64 {
        self.tracks
            .iter()
            .filter_map(|track| track.duration_ms)
            .sum()
    }
}

fn cover_of(listed: &collections::ListedTrack) -> Cover {
    match (&listed.album, &listed.release_group) {
        (Some(album), _) => Cover::Album(album.id),
        (None, Some(group)) => Cover::ReleaseGroup(group.musicbrainz_id),
        (None, None) => Cover::None,
    }
}

fn shared_track(listed: &collections::ListedTrack) -> SharedTrack {
    SharedTrack {
        id: listed.track.id,
        title: listed.track.title.clone(),
        artist: credit_text(&listed.track.artists),
        album: listed
            .album
            .as_ref()
            .map(|album| album.title.clone())
            .or_else(|| {
                listed
                    .release_group
                    .as_ref()
                    .map(|group| group.title.clone())
            }),
        duration_ms: listed.track.duration_ms,
        cover: cover_of(listed),
    }
}

/// What `link` shares, as it stands now: a playlist's songs as they are
/// today, not as they were when the link was made.
pub async fn contents(db: &SqlitePool, link: &Link) -> sqlx::Result<Option<Shared>> {
    match link.kind() {
        Kind::Song => {
            let id = link.item_id();
            let listed = collections::listed(db, &[id]).await?;
            let Some(listed) = listed.get(&id) else {
                return Ok(None);
            };
            let track = shared_track(listed);
            Ok(Some(Shared {
                kind: Kind::Song,
                title: track.title.clone(),
                artist: Some(track.artist.clone()),
                year: None,
                album: track.album.clone(),
                cover: track.cover.clone(),
                tracks: vec![track],
            }))
        }
        Kind::Album => {
            let Some(detail) = store::get_album(db, link.item_id()).await? else {
                return Ok(None);
            };
            let artist = credit_text(&detail.album.artists);
            let cover = Cover::Album(detail.album.id);
            let tracks = detail
                .tracks
                .iter()
                .map(|place| SharedTrack {
                    id: place.track.id,
                    title: place.track.title.clone(),
                    artist: credit_text(&place.track.artists),
                    album: Some(detail.album.title.clone()),
                    duration_ms: place.track.duration_ms,
                    cover: cover.clone(),
                })
                .collect();
            Ok(Some(Shared {
                kind: Kind::Album,
                title: detail.album.title.clone(),
                artist: Some(artist),
                year: detail
                    .album
                    .first_release_date
                    .as_deref()
                    .and_then(|date| date.get(..4))
                    .map(str::to_owned),
                album: None,
                tracks,
                cover,
            }))
        }
        Kind::Playlist => {
            let Some(detail) = collections::playlist(db, link.account_id, link.item_id()).await?
            else {
                return Ok(None);
            };
            let playlist = collections::with_covers(db, detail.playlist).await?;
            let covers = playlist
                .covers
                .iter()
                .map(|cover| match cover {
                    collections::Cover::Album(id) => Cover::Album(*id),
                    collections::Cover::ReleaseGroup(id) => Cover::ReleaseGroup(*id),
                })
                .collect::<Vec<_>>();
            Ok(Some(Shared {
                kind: Kind::Playlist,
                title: playlist.name,
                artist: None,
                year: None,
                album: None,
                tracks: detail
                    .tracks
                    .iter()
                    .map(|entry| shared_track(&entry.track))
                    .collect(),
                cover: match covers.len() {
                    0 => Cover::None,
                    1 => covers[0].clone(),
                    _ => Cover::Mosaic(covers),
                },
            }))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tokens_are_long_random_and_url_safe() {
        let (a, hash) = new_token().unwrap();
        let (b, _) = new_token().unwrap();
        assert_ne!(a, b);
        assert_eq!(a.len(), TOKEN_LENGTH);
        assert!(looks_like_token(&a));
        assert_eq!(hash, token_hash(&a));
    }

    #[test]
    fn base64url_matches_the_standard() {
        // RFC 4648's test vectors, with - and _ for + and /.
        assert_eq!(base64url(b"foobar"), "Zm9vYmFy");
        assert_eq!(base64url(&[0xfb, 0xff, 0xbf]), "-_-_");
    }

    #[test]
    fn only_token_shaped_text_is_looked_up() {
        assert!(!looks_like_token(""));
        assert!(!looks_like_token("short"));
        assert!(!looks_like_token(&"a".repeat(TOKEN_LENGTH + 1)));
        assert!(!looks_like_token(&format!(
            "{}/",
            "a".repeat(TOKEN_LENGTH - 1)
        )));
        assert!(looks_like_token(&"a-_Z".repeat(TOKEN_LENGTH / 4)));
    }

    #[test]
    fn lengths_are_days_and_forever_is_none() {
        assert_eq!(Lasts::default(), Lasts::Week);
        assert_eq!(Lasts::Day.seconds(), Some(86_400));
        assert_eq!(Lasts::Month.seconds(), Some(30 * 86_400));
        assert_eq!(Lasts::Forever.seconds(), None);
    }
}
