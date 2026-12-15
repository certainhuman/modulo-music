//! The Modulo server: the library and its catalog, metadata, fetching and
//! streaming audio, devices and parties, and share links.

pub mod admin;
pub mod api;
pub mod art;
pub mod artists;
pub mod auth;
pub mod catalog;
pub mod collections;
pub mod config;
pub mod contact;
pub mod db;
pub mod devices;
pub mod discover;
pub mod fetch;
pub(crate) mod filing;
pub(crate) mod groups;
pub mod housekeeping;
pub mod imports;
pub mod library;
pub mod limits;
pub mod links;
pub mod listen;
pub mod listenbrainz;
pub(crate) mod listening;
pub mod local;
pub(crate) mod locks;
pub mod loudness;
pub mod lyrics;
pub mod metadata_sources;
pub(crate) mod music_search;
pub mod musicbrainz;
pub(crate) mod names;
pub(crate) mod pins;
pub mod plays;
pub mod proxy;
pub mod radio;
pub mod share;
pub mod source_fetch;
pub(crate) mod source_levels;
pub mod sources;
pub mod storage;
pub mod stream;
pub mod time;
pub mod transcode;
pub mod web;

use std::sync::Arc;

use sqlx::SqlitePool;

use admin::Overview;
use art::Art;
use artists::ArtistPages;
use auth::limit::SignInLimiter;
use contact::Contact;
use devices::Devices;
use fetch::Fetcher;
use listen::ListenCache;
use local::LocalLibrary;
use loudness::LoudnessWorker;
use lyrics::Lyrics;
use metadata_sources::MetadataSources;
use musicbrainz::MusicBrainz;
use proxy::TrustedProxies;
use radio::Radio;
use source_fetch::SourceFetches;
use sources::SourceManager;
use storage::AudioStore;
use stream::StreamResolver;

/// Shared by every request handler.
#[derive(Clone)]
pub struct AppState {
    pub db: SqlitePool,
    pub musicbrainz: Arc<MusicBrainz>,
    /// The music folder, when one is configured.
    pub local: Option<Arc<LocalLibrary>>,
    /// The server's own folder of fetched audio.
    pub audio: Arc<AudioStore>,
    /// Fetches audio. The server always has one, though it may have no
    /// sources enabled; tests can leave it out.
    pub fetcher: Option<Arc<Fetcher>>,
    /// Which sources are set up, and how.
    pub sources: Arc<SourceManager>,
    /// Where metadata, pictures and lyrics come from.
    pub metadata: Arc<MetadataSources>,
    /// Streams tracks the server has no audio for.
    pub streams: Arc<StreamResolver>,
    /// Songs streamed from a source lately, each downloaded once: relayed,
    /// decoded for their levels and kept from that one download.
    pub source_fetches: Arc<SourceFetches>,
    /// Songs searches found, to play without asking MusicBrainz again.
    pub listening: Arc<ListenCache>,
    /// Pictures of albums and artists.
    pub art: Arc<Art>,
    /// Artists' pages, as MusicBrainz lately said.
    pub artists: Arc<ArtistPages>,
    /// Stations of songs like a song, an album, an artist or a playlist.
    pub radio: Arc<Radio>,
    /// Reading links, and asking YouTube Music for searches.
    pub links: Arc<links::Links>,
    /// Tracks' lyrics.
    pub lyrics: Arc<Lyrics>,
    /// Measures how loud each rendition is.
    pub loudness: Arc<LoudnessWorker>,
    /// Slows down password guessing.
    pub sign_in_limiter: Arc<SignInLimiter>,
    /// Reverse proxies believed about who a request comes from.
    pub trusted_proxies: Arc<TrustedProxies>,
    /// Each account's devices: who is online and what each plays.
    pub devices: Arc<Devices>,
    /// What the Administration page tells of the server itself.
    pub overview: Arc<Overview>,
    /// Who outside services are told to contact about the server.
    pub contact: Arc<Contact>,
    /// How much room what the server caches may take, and for how long.
    pub limits: Arc<limits::Limits>,
    /// Clears away what the server need not keep.
    pub housekeeping: Arc<housekeeping::Housekeeping>,
    /// Share links: who may ask how often, the address links are made
    /// with, and what their pages need.
    pub shares: Arc<share::Shares>,
    /// Songs converted to lower bitrates, for connections that cannot
    /// carry them as they are.
    pub transcodes: Arc<transcode::Transcodes>,
    /// Finds what people's imports from other services name.
    pub imports: Arc<imports::Importer>,
}
