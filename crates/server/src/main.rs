use std::net::SocketAddr;

use modulo_server::config::Config;
use modulo_server::state::Builder;
use modulo_server::{api, db, web};

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    tracing_subscriber::fmt::init();

    let config = Config::from_env()?;

    tokio::fs::create_dir_all(&config.data_dir).await?;
    let db = db::open(&config.database_path()).await?;
    if config.music_dir.is_none() {
        tracing::info!("MODULO_MUSIC_DIR is not set, so no local files are served");
    }
    if config.save_to_music_dir {
        tracing::info!("fetched audio is saved into the music folder");
    }
    // Which sources are enabled is the administrator's to change, but
    // yt-dlp can only be used if MODULO_YTDLP says where it is.
    if config.ytdlp.is_none() {
        tracing::info!("MODULO_YTDLP is not set, so nothing is fetched from YouTube Music");
    } else if !config.youtube_direct {
        tracing::info!(
            "MODULO_YOUTUBE_DIRECT is off, so YouTube Music is only asked through yt-dlp"
        );
    }
    let server = Builder::new(config.clone(), db).build().await?;
    if server.state.contact.show().await?.in_use.is_none() {
        tracing::warn!(
            "No contact is set. MusicBrainz asks every API client to name one (a web or \
             email address) and may throttle clients that do not. An administrator can set \
             it on the Administration page, or set MODULO_CONTACT."
        );
    }
    server.start().await?;
    let state = server.state;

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
