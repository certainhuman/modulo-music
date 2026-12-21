//! The server's parts, made and joined in one place, for the server itself
//! and for its tests alike.

use std::error::Error;
use std::sync::Arc;

use sqlx::SqlitePool;

use crate::AppState;
use crate::admin::{Overview, Places};
use crate::art::{Art, Services};
use crate::artists::ArtistPages;
use crate::auth::limit::SignInLimiter;
use crate::config::Config;
use crate::contact::Contact;
use crate::devices::Devices;
use crate::discover::Discovery;
use crate::fetch::{Fetcher, Streamed};
use crate::housekeeping::Housekeeping;
use crate::imports::Importer;
use crate::limits::Limits;
use crate::links::Links;
use crate::listen::ListenCache;
use crate::listenbrainz::{ListenBrainz, ListenBrainzApi};
use crate::local::LocalLibrary;
use crate::loudness::{Analyzer, LoudnessWorker};
use crate::lyrics::Lyrics;
use crate::metadata_sources::{Clients, Defaults, MetadataSources};
use crate::musicbrainz::{MusicBrainz, Pacing};
use crate::radio::Radio;
use crate::share::Shares;
use crate::share::address::PublicAddress;
use crate::source_fetch::SourceFetches;
use crate::sources::{Environment, SourceManager};
use crate::storage::AudioStore;
use crate::stream::StreamResolver;
use crate::transcode::Transcodes;

/// Makes the server's [`AppState`] from its configuration and its open
/// database.
pub struct Builder {
    config: Config,
    db: SqlitePool,
    pacing: Pacing,
    defaults: Defaults,
    art_services: Services,
    limits: Option<crate::limits::Settings>,
    links: Option<Links>,
    #[cfg(feature = "test-support")]
    stream_read_idle: Option<std::time::Duration>,
}

/// A server made, with nothing running in the background yet.
pub struct Server {
    pub state: AppState,
    discovery: Arc<Discovery>,
}

impl Builder {
    pub fn new(config: Config, db: SqlitePool) -> Self {
        Self {
            defaults: Defaults::from_config(&config),
            config,
            db,
            pacing: Pacing::default(),
            art_services: Services::default(),
            limits: None,
            links: None,
            #[cfg(feature = "test-support")]
            stream_read_idle: None,
        }
    }

    /// Spaces requests to MusicBrainz out by `pacing`, rather than once a
    /// second.
    #[cfg(feature = "test-support")]
    pub fn pacing(mut self, pacing: Pacing) -> Self {
        self.pacing = pacing;
        self
    }

    /// Takes what each metadata service is while the Administration page
    /// has not said from `defaults`, rather than from the configuration.
    #[cfg(feature = "test-support")]
    pub fn metadata_defaults(mut self, defaults: Defaults) -> Self {
        self.defaults = defaults;
        self
    }

    /// Asks `services` for pictures, rather than the real ones.
    #[cfg(feature = "test-support")]
    pub fn art_services(mut self, services: Services) -> Self {
        self.art_services = services;
        self
    }

    /// Keeps to `settings`, rather than to those stored.
    #[cfg(feature = "test-support")]
    pub fn limits(mut self, settings: crate::limits::Settings) -> Self {
        self.limits = Some(settings);
        self
    }

    /// Reads links with `links`, rather than with the configured yt-dlp.
    #[cfg(feature = "test-support")]
    pub fn links(mut self, links: Links) -> Self {
        self.links = Some(links);
        self
    }

    /// Takes a source streamed from to have stalled after `idle` without a
    /// byte, rather than after [`crate::stream::READ_IDLE`].
    #[cfg(feature = "test-support")]
    pub fn stream_read_idle(mut self, idle: std::time::Duration) -> Self {
        self.stream_read_idle = Some(idle);
        self
    }

    pub async fn build(self) -> Result<Server, Box<dyn Error>> {
        let Self {
            config,
            db,
            pacing,
            defaults,
            art_services,
            limits,
            links,
            #[cfg(feature = "test-support")]
            stream_read_idle,
        } = self;

        // Set on the Administration page, or failing that with
        // MODULO_CONTACT. Every client below sends it, and a change, from
        // the next request on.
        let contact = Arc::new(Contact::load(db.clone(), config.contact.clone()).await?);
        let user_agent = contact.user_agent();
        let musicbrainz = Arc::new(MusicBrainz::new(
            &config.musicbrainz_url,
            user_agent.clone(),
            pacing,
        )?);
        let local = match &config.music_dir {
            Some(music_dir) => {
                if !music_dir.is_dir() {
                    return Err(format!(
                        "MODULO_MUSIC_DIR is not a folder that exists: {}",
                        music_dir.display()
                    )
                    .into());
                }
                Some(Arc::new(LocalLibrary::new(music_dir.clone(), db.clone())))
            }
            None => None,
        };

        let audio = Arc::new(AudioStore::new(config.audio_dir()));
        let fetcher = Arc::new(
            Fetcher::new(db.clone(), Arc::clone(&audio), Vec::new())
                .with_music_folder(local.clone()),
        );
        let sources = Arc::new(SourceManager::new(
            db.clone(),
            Environment {
                ytdlp: config.ytdlp.clone(),
                youtube_direct: config.youtube_direct,
            },
            Some(Arc::clone(&fetcher)),
        ));
        // A song streamed from a source is downloaded once, and the copy
        // kept of it is made from that download.
        let source_fetches = Arc::new(SourceFetches::new(
            config.streaming_dir(),
            config.ffmpeg.clone(),
        ));
        fetcher.take_streams_from(Arc::clone(&source_fetches) as Arc<dyn Streamed>);
        let streams = StreamResolver::new(Some(Arc::clone(&fetcher)));
        #[cfg(feature = "test-support")]
        let streams = match stream_read_idle {
            Some(idle) => streams.with_read_idle(idle),
            None => streams,
        };
        let streams = Arc::new(streams);

        // Measured as songs are found in the music folder or fetched.
        let loudness = Arc::new(LoudnessWorker::new(
            db.clone(),
            local.clone(),
            Arc::clone(&audio),
            Analyzer::new(config.ffmpeg.clone()),
        ));
        if let Some(library) = &local {
            library.notify_changes(loudness.waker());
        }
        fetcher.notify_fetched(loudness.waker());

        // What the environment variables say; the Administration page can
        // change any of it, as `Server::start` applies.
        let listenbrainz = match &config.listenbrainz_url {
            Some(url) => Some(ListenBrainz::new(url, user_agent.clone())?),
            None => None,
        };
        let listenbrainz_api = match &config.listenbrainz_api_url {
            Some(url) => Some(ListenBrainzApi::new(url, user_agent.clone())?),
            None => None,
        };
        let lrclib = match &config.lrclib_url {
            Some(url) => Some(
                reqwest::Url::parse(url)
                    .map_err(|error| format!("MODULO_LRCLIB_URL is not a URL ({url}): {error}"))?,
            ),
            None => None,
        };
        let lyrics = Arc::new(Lyrics::new(
            db.clone(),
            lrclib,
            user_agent.clone(),
            local.clone(),
        ));
        let art = Arc::new(Art::new(
            db.clone(),
            config.art_dir(),
            user_agent.clone(),
            Arc::clone(&musicbrainz),
            local.clone(),
            art_services,
        ));
        let discovery = Arc::new(Discovery::new(
            db.clone(),
            Arc::clone(&musicbrainz),
            listenbrainz,
        ));
        let radio = Arc::new(Radio::new(listenbrainz_api));
        // Where metadata, pictures and lyrics come from, as the
        // Administration page says, where it says anything.
        let metadata = Arc::new(MetadataSources::new(
            db.clone(),
            defaults,
            Clients {
                musicbrainz: Arc::clone(&musicbrainz),
                art: Arc::clone(&art),
                discovery: Some(Arc::clone(&discovery)),
                radio: Arc::clone(&radio),
                lyrics: Arc::clone(&lyrics),
                user_agent,
            },
        ));

        // What is cached, and for how long, as the Administration page says.
        let limits = Arc::new(match limits {
            Some(settings) => Limits::with(db.clone(), settings),
            None => Limits::load(db.clone()).await?,
        });
        // Share links: the address they are made with.
        let shares = Arc::new(Shares::new(
            PublicAddress::load(db.clone(), config.public_url.clone()).await?,
        ));
        let transcodes = Arc::new(Transcodes::new(
            config.transcode_dir(),
            config.ffmpeg.clone(),
        ));
        let housekeeping = Arc::new(
            Housekeeping::new(
                db.clone(),
                Arc::clone(&audio),
                Arc::clone(&art),
                Arc::clone(&limits),
            )
            .with_transcodes(Arc::clone(&transcodes)),
        );

        let overview = Arc::new(Overview::new(
            Places {
                data: config.data_dir.clone(),
                database: config.database_path(),
                audio: config.audio_dir(),
                pictures: config.art_dir(),
                streaming: config.streaming_dir(),
                music: config.music_dir.clone(),
            },
            config.ytdlp.clone(),
            config.ffmpeg.clone(),
        ));
        let links = Arc::new(
            links.unwrap_or_else(|| Links::new(config.ytdlp.clone(), config.youtube_direct)),
        );
        // What people brought in from other services, at half
        // MusicBrainz's pace.
        let imports = Arc::new(Importer::new(
            db.clone(),
            Arc::clone(&musicbrainz),
            Arc::clone(&links),
        ));

        // Each account's devices, told of what imports and scans make.
        let devices = Arc::new(Devices::new(db.clone()));
        imports.tell(Arc::clone(&devices));
        if let Some(library) = &local {
            library.tell(Arc::clone(&devices));
        }

        let state = AppState {
            devices,
            db,
            musicbrainz,
            local,
            audio,
            fetcher,
            sources,
            metadata,
            streams,
            source_fetches,
            listening: Arc::new(ListenCache::new()),
            art,
            artists: Arc::new(ArtistPages::new()),
            radio,
            links,
            lyrics,
            loudness,
            sign_in_limiter: Arc::new(SignInLimiter::new()),
            trusted_proxies: Arc::new(config.trusted_proxies.clone()),
            overview,
            contact,
            limits,
            housekeeping,
            shares,
            transcodes,
            imports,
        };
        Ok(Server { state, discovery })
    }
}

impl Server {
    /// Sets going what the server does in the background: fetching,
    /// measuring, scanning the music folder, discovery, housekeeping and
    /// imports, each from where it was left.
    pub async fn start(&self) -> sqlx::Result<()> {
        let state = &self.state;
        // Which sources are enabled is the administrator's to change.
        state.sources.apply().await?;
        state.source_fetches.start();
        state.fetcher.start();
        if let Some(library) = &state.local {
            library.start_scan();
        }
        state.loudness.start();
        state.metadata.apply().await?;
        Arc::clone(&self.discovery).start();

        // Lyrics kept from LRCLIB before the way they are chosen last
        // changed are asked for again, one at a time, while the server
        // serves.
        {
            let lyrics = Arc::clone(&state.lyrics);
            tokio::spawn(async move {
                match lyrics.ask_again(std::time::Duration::from_secs(2)).await {
                    Ok(0) => {}
                    Ok(changed) => {
                        tracing::info!(changed, "lyrics kept from LRCLIB put right");
                    }
                    Err(error) => {
                        tracing::info!(%error, "could not ask LRCLIB again for lyrics kept");
                    }
                }
            });
        }

        // Songs added on their own before their albums were remembered
        // learn them now, at MusicBrainz's pace, while the server serves.
        {
            let db = state.db.clone();
            let musicbrainz = Arc::clone(&state.musicbrainz);
            tokio::spawn(async move {
                let filling = crate::catalog::import::fill_in_lone_albums(&db, &musicbrainz);
                match crate::musicbrainz::in_background(filling).await {
                    Ok(0) => {}
                    Ok(found) => {
                        tracing::info!(found, "found the albums of songs added on their own");
                    }
                    Err(error) => {
                        tracing::warn!(%error, "could not find the albums of songs added on their own");
                    }
                }
            });
        }

        // What need not be kept is cleared away every hour.
        state.housekeeping.start();
        // What people brought in from other services is gone on with from
        // where it was left.
        state.imports.start();
        Ok(())
    }
}
