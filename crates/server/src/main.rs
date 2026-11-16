use std::sync::Arc;

use modulo_server::config::Config;
use modulo_server::fetch::ytdlp::YtDlp;
use modulo_server::fetch::{Fetcher, Source};
use modulo_server::local::LocalLibrary;
use modulo_server::musicbrainz::{MusicBrainz, Pacing};
use modulo_server::storage::AudioStore;
use modulo_server::{AppState, api, db};

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    tracing_subscriber::fmt::init();

    let config = Config::from_env()?;
    if config.contact.is_none() {
        tracing::warn!(
            "MODULO_CONTACT is not set. MusicBrainz asks every API client to name a contact \
             (a URL or email address) and may throttle clients that do not."
        );
    }

    tokio::fs::create_dir_all(&config.data_dir).await?;
    let db = db::open(&config.database_path()).await?;
    let musicbrainz = MusicBrainz::new(
        &config.musicbrainz_url,
        &config.user_agent(),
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
            let library = Arc::new(LocalLibrary::new(music_dir.clone(), db.clone()));
            library.start_scan();
            Some(library)
        }
        None => {
            tracing::info!("MODULO_MUSIC_DIR is not set, so no local files are served");
            None
        }
    };

    let audio = Arc::new(AudioStore::new(config.audio_dir()));
    let mut sources: Vec<Arc<dyn Source>> = Vec::new();
    match &config.ytdlp {
        Some(program) => {
            tracing::info!(program = %program.display(), "fetching audio from YouTube Music with yt-dlp");
            sources.push(Arc::new(YtDlp::new(program.clone())));
        }
        None => tracing::info!("MODULO_YTDLP is not set, so no audio is fetched"),
    }
    let fetcher = (!sources.is_empty()).then(|| {
        let fetcher = Arc::new(Fetcher::new(db.clone(), Arc::clone(&audio), sources));
        fetcher.start();
        fetcher
    });

    let state = AppState {
        db,
        musicbrainz: Arc::new(musicbrainz),
        local,
        audio,
        fetcher,
    };

    let listener = tokio::net::TcpListener::bind(config.bind).await?;
    tracing::info!(addr = %config.bind, data_dir = %config.data_dir.display(), "modulo-server listening");

    axum::serve(listener, api::router(state))
        .with_graceful_shutdown(shutdown_signal())
        .await?;
    Ok(())
}

async fn shutdown_signal() {
    if let Err(error) = tokio::signal::ctrl_c().await {
        tracing::error!(%error, "could not listen for the shutdown signal");
    }
}
