use std::net::SocketAddr;
use std::sync::Arc;

use modulo_server::admin::{Overview, Places};
use modulo_server::art::{Art, Services};
use modulo_server::artists::ArtistPages;
use modulo_server::auth::limit::SignInLimiter;
use modulo_server::config::Config;
use modulo_server::contact::Contact;
use modulo_server::devices::Devices;
use modulo_server::discover::Discovery;
use modulo_server::fetch::Fetcher;
use modulo_server::listen::ListenCache;
use modulo_server::listenbrainz::{ListenBrainz, ListenBrainzApi};
use modulo_server::local::LocalLibrary;
use modulo_server::loudness::{Analyzer, LoudnessWorker};
use modulo_server::lyrics::Lyrics;
use modulo_server::metadata_sources::{Clients, Defaults, MetadataSources};
use modulo_server::musicbrainz::{MusicBrainz, Pacing};
use modulo_server::radio::Radio;
use modulo_server::sources::{Environment, SourceManager};
use modulo_server::storage::AudioStore;
use modulo_server::stream::StreamResolver;
use modulo_server::{AppState, api, db, web};

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    tracing_subscriber::fmt::init();

    let config = Config::from_env()?;

    tokio::fs::create_dir_all(&config.data_dir).await?;
    let db = db::open(&config.database_path()).await?;
    // Set on the Administration page, or failing that with MODULO_CONTACT.
    // Every client below sends it, and a change, from the next request on.
    let contact = Arc::new(Contact::load(db.clone(), config.contact.clone()).await?);
    if contact.show().await?.in_use.is_none() {
        tracing::warn!(
            "No contact is set. MusicBrainz asks every API client to name one (a web or \
             email address) and may throttle clients that do not. An administrator can set \
             it on the Administration page, or set MODULO_CONTACT."
        );
    }
    let user_agent = contact.user_agent();
    let musicbrainz = MusicBrainz::new(
        &config.musicbrainz_url,
        user_agent.clone(),
        Pacing::default(),
    )?;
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
        None => {
            tracing::info!("MODULO_MUSIC_DIR is not set, so no local files are served");
            None
        }
    };

    let audio = Arc::new(AudioStore::new(config.audio_dir()));
    let fetcher = Arc::new(
        Fetcher::new(db.clone(), Arc::clone(&audio), Vec::new())
            .with_music_folder(local.clone(), config.save_to_music_dir),
    );
    if config.save_to_music_dir {
        tracing::info!("fetched audio is saved into the music folder");
    }
    let sources = Arc::new(SourceManager::new(
        db.clone(),
        Environment {
            ytdlp: config.ytdlp.clone(),
            youtube_direct: config.youtube_direct,
        },
        Some(Arc::clone(&fetcher)),
    ));
    // Which sources are enabled is the administrator's to change, but
    // yt-dlp can only be used if MODULO_YTDLP says where it is.
    if config.ytdlp.is_none() {
        tracing::info!("MODULO_YTDLP is not set, so nothing is fetched from YouTube Music");
    } else if !config.youtube_direct {
        tracing::info!(
            "MODULO_YOUTUBE_DIRECT is off, so YouTube Music is only asked through yt-dlp"
        );
    }
    sources.apply().await?;
    // A song streamed from a source is downloaded once, and the copy kept
    // of it is made from that download.
    let source_fetches = Arc::new(modulo_server::source_fetch::SourceFetches::new(
        config.streaming_dir(),
        config.ffmpeg.clone(),
    ));
    source_fetches.start();
    fetcher
        .take_streams_from(Arc::clone(&source_fetches) as Arc<dyn modulo_server::fetch::Streamed>);
    fetcher.start();
    let streams = Arc::new(StreamResolver::new(Some(Arc::clone(&fetcher))));
    let fetcher = Some(fetcher);

    let loudness = Arc::new(LoudnessWorker::new(
        db.clone(),
        local.clone(),
        Arc::clone(&audio),
        Analyzer::new(config.ffmpeg.clone()),
    ));
    if let Some(library) = &local {
        library.notify_changes(loudness.waker());
        library.start_scan();
    }
    if let Some(fetcher) = &fetcher {
        fetcher.notify_fetched(loudness.waker());
    }
    loudness.start();

    // What the environment variables say; the Administration page can
    // change any of it, as below.
    let listenbrainz = match &config.listenbrainz_url {
        Some(url) => Some(ListenBrainz::new(url, user_agent.clone())?),
        None => None,
    };
    let listenbrainz_api = match &config.listenbrainz_api_url {
        Some(url) => Some(ListenBrainzApi::new(url, user_agent.clone())?),
        None => None,
    };
    let musicbrainz = Arc::new(musicbrainz);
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
        Services::default(),
    ));
    let discovery = Arc::new(Discovery::new(
        db.clone(),
        Arc::clone(&musicbrainz),
        listenbrainz,
    ));
    let radio = Arc::new(Radio::new(listenbrainz_api));
    // Where metadata, pictures and lyrics come from, as the Administration
    // page says, where it says anything.
    let metadata = Arc::new(MetadataSources::new(
        db.clone(),
        Defaults::from_config(&config),
        Clients {
            musicbrainz: Arc::clone(&musicbrainz),
            art: Arc::clone(&art),
            discovery: Some(Arc::clone(&discovery)),
            radio: Arc::clone(&radio),
            lyrics: Arc::clone(&lyrics),
            user_agent,
        },
    ));
    metadata.apply().await?;
    discovery.start();

    // Lyrics kept from LRCLIB before word times were are asked for again,
    // one at a time, while the server serves.
    {
        let lyrics = Arc::clone(&lyrics);
        tokio::spawn(async move {
            match lyrics
                .ask_again_for_words(std::time::Duration::from_secs(2))
                .await
            {
                Ok(0) => {}
                Ok(gained) => tracing::info!(gained, "found when each word is sung in lyrics kept"),
                Err(error) => tracing::info!(%error, "could not ask LRCLIB again for word times"),
            }
        });
    }

    // Songs added on their own before their albums were remembered learn
    // them now, at MusicBrainz's pace, while the server serves.
    {
        let db = db.clone();
        let musicbrainz = Arc::clone(&musicbrainz);
        tokio::spawn(async move {
            match modulo_server::catalog::import::fill_in_lone_albums(&db, &musicbrainz).await {
                Ok(0) => {}
                Ok(found) => tracing::info!(found, "found the albums of songs added on their own"),
                Err(error) => {
                    tracing::warn!(%error, "could not find the albums of songs added on their own");
                }
            }
        });
    }

    // What is cached, and for how long, as the Administration page says;
    // what need not be kept is cleared away every hour.
    let limits = Arc::new(modulo_server::limits::Limits::load(db.clone()).await?);
    // Share links: the address they are made with.
    let shares = Arc::new(modulo_server::share::Shares::new(
        modulo_server::share::address::PublicAddress::load(db.clone(), config.public_url.clone())
            .await?,
    ));
    // Shared songs' cards once played videos; those made then are let go.
    let _ = tokio::fs::remove_dir_all(config.share_video_dir()).await;
    let transcodes = Arc::new(modulo_server::transcode::Transcodes::new(
        config.transcode_dir(),
        config.ffmpeg.clone(),
    ));
    let housekeeping = Arc::new(
        modulo_server::housekeeping::Housekeeping::new(
            db.clone(),
            Arc::clone(&audio),
            Arc::clone(&art),
            Arc::clone(&limits),
        )
        .with_transcodes(Arc::clone(&transcodes)),
    );
    housekeeping.start();

    let devices = Arc::new(Devices::new(db.clone()));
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
    let links = Arc::new(modulo_server::links::Links::new(
        config.ytdlp.clone(),
        config.youtube_direct,
    ));
    // What people brought in from other services is gone on with from
    // where it was left, at half MusicBrainz's pace.
    let imports = Arc::new(modulo_server::imports::Importer::new(
        db.clone(),
        Arc::clone(&musicbrainz),
        Arc::clone(&links),
    ));
    imports.start();
    let state = AppState {
        db,
        musicbrainz,
        local,
        audio,
        fetcher,
        loudness,
        sources,
        metadata,
        streams,
        source_fetches: Arc::clone(&source_fetches),
        listening: Arc::new(ListenCache::new()),
        art,
        artists: Arc::new(ArtistPages::new()),
        radio,
        links,
        lyrics,
        sign_in_limiter: Arc::new(SignInLimiter::new()),
        trusted_proxies: Arc::new(config.trusted_proxies.clone()),
        devices,
        overview,
        contact,
        limits,
        housekeeping,
        shares,
        transcodes,
        imports,
    };

    let listener = tokio::net::TcpListener::bind(config.bind).await?;
    tracing::info!(addr = %config.bind, data_dir = %config.data_dir.display(), "modulo-server listening");

    let mut app = api::router(state);
    match &config.web_dir {
        Some(web_dir) => {
            if !web_dir.join("index.html").is_file() {
                return Err(format!(
                    "MODULO_WEB_DIR is not a folder with the web app's index.html in it: {}",
                    web_dir.display()
                )
                .into());
            }
            tracing::info!(web_dir = %web_dir.display(), "serving the web app at /");
            app = web::serve_app(app, web_dir);
        }
        None => tracing::info!("MODULO_WEB_DIR is not set, so the web app is not served"),
    }

    // With the connecting address, which sign-in limits go by.
    let app = app.into_make_service_with_connect_info::<SocketAddr>();
    axum::serve(listener, app)
        .with_graceful_shutdown(shutdown_signal())
        .await?;
    Ok(())
}

async fn shutdown_signal() {
    if let Err(error) = tokio::signal::ctrl_c().await {
        tracing::error!(%error, "could not listen for the shutdown signal");
    }
}
