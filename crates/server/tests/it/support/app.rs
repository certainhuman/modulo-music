//! A server for a test, made as the real one is, by
//! `modulo_server::state::Builder`, and asking the stand-ins in
//! [`super::musicbrainz`] for what it would ask the world.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use axum::Router;
use modulo_server::config::Config;
use modulo_server::fetch::Source;
use modulo_server::limits::Settings;
use modulo_server::links::Links;
use modulo_server::metadata_sources::Defaults;
use modulo_server::proxy::TrustedProxies;
use modulo_server::{AppState, api, auth, db, state};
use sqlx::SqlitePool;
use uuid::Uuid;
use wiremock::MockServer;

use super::musicbrainz::{art_services, metadata_defaults, quick};

/// The bearer token of the administrator that [`Builder::admin`] signs in.
/// The HTTP helpers send it unless a request brings its own.
pub const ADMIN_TOKEN: &str = "test-admin-token";
pub const ADMIN_USERNAME: &str = "admin";

/// A server with the accounts its builder was asked for.
pub struct TestApp {
    pub state: AppState,
    /// The HTTP API, over [`Self::state`].
    pub router: Router,
    accounts: HashMap<String, Uuid>,
}

impl TestApp {
    /// A server asking `musicbrainz` for metadata, with no accounts: as it
    /// is when first started.
    pub fn on(musicbrainz: &MockServer) -> Builder<'_> {
        let uri = musicbrainz.uri();
        Builder {
            musicbrainz,
            config: Config {
                bind: "127.0.0.1:0".parse().unwrap(),
                // Made only if something is kept there.
                data_dir: std::env::temp_dir().join(format!("modulo-test-{}", Uuid::now_v7())),
                music_dir: None,
                save_to_music_dir: false,
                musicbrainz_url: uri.clone(),
                contact: None,
                ytdlp: None,
                ffmpeg: "ffmpeg".into(),
                trusted_proxies: TrustedProxies::default(),
                listenbrainz_url: Some(format!("{uri}/labs")),
                listenbrainz_api_url: Some(format!("{uri}/listenbrainz")),
                youtube_direct: false,
                lrclib_url: Some(format!("{uri}/lrclib/")),
                web_dir: None,
                public_url: None,
            },
            db: None,
            admin: false,
            signed_in: Vec::new(),
            defaults: None,
            limits: None,
            links: None,
            fetch_from: Vec::new(),
            read_idle: None,
        }
    }

    /// The ID of the account named `name`, made by the builder.
    pub fn id(&self, name: &str) -> Uuid {
        *self
            .accounts
            .get(name)
            .unwrap_or_else(|| panic!("no account named {name}"))
    }
}

/// What a [`TestApp`] is to be.
#[must_use]
pub struct Builder<'a> {
    musicbrainz: &'a MockServer,
    config: Config,
    db: Option<SqlitePool>,
    admin: bool,
    signed_in: Vec<String>,
    defaults: Option<Defaults>,
    limits: Option<Settings>,
    links: Option<Links>,
    fetch_from: Vec<Arc<dyn Source>>,
    read_idle: Option<Duration>,
}

impl Builder<'_> {
    /// With an administrator, [`ADMIN_USERNAME`], signed in under
    /// [`ADMIN_TOKEN`].
    pub fn admin(mut self) -> Self {
        self.admin = true;
        self
    }

    /// With an ordinary account named `name`, signed in on one device with
    /// `name` as its token.
    pub fn signed_in(mut self, name: &str) -> Self {
        self.signed_in.push(name.to_owned());
        self
    }

    /// Serving the songs in `folder`, as `MODULO_MUSIC_DIR` does.
    pub fn music(mut self, folder: impl AsRef<Path>) -> Self {
        self.config.music_dir = Some(folder.as_ref().to_owned());
        self
    }

    /// Saving what it fetches into its music folder, as
    /// `MODULO_SAVE_TO_MUSIC_DIR` does.
    pub fn saving_to_music(mut self) -> Self {
        self.config.save_to_music_dir = true;
        self
    }

    /// Keeping its fetched audio, pictures and the rest in `folder`, as
    /// `MODULO_DATA_DIR` does. The database stays in memory.
    pub fn data_in(mut self, folder: &Path) -> Self {
        self.config.data_dir = folder.to_owned();
        self
    }

    /// Running `program` as ffmpeg.
    pub fn ffmpeg(mut self, program: &str) -> Self {
        self.config.ffmpeg = program.into();
        self
    }

    /// Running `program` as yt-dlp.
    pub fn ytdlp(mut self, program: Option<PathBuf>) -> Self {
        self.config.ytdlp = program;
        self
    }

    /// With `MODULO_CONTACT` set to `contact`.
    pub fn contact(mut self, contact: Option<&str>) -> Self {
        self.config.contact = contact.map(str::to_owned);
        self
    }

    /// Believing `proxies` about who a request comes from.
    pub fn trusting(mut self, proxies: TrustedProxies) -> Self {
        self.config.trusted_proxies = proxies;
        self
    }

    /// Keeping its records in `db`, rather than in a database of its own in
    /// memory.
    pub fn database(mut self, db: SqlitePool) -> Self {
        self.db = Some(db);
        self
    }

    /// With `defaults` for its metadata services, rather than the
    /// stand-ins'.
    pub fn metadata_defaults(mut self, defaults: Defaults) -> Self {
        self.defaults = Some(defaults);
        self
    }

    /// Keeping to `settings`, rather than to the limits stored.
    pub fn limits(mut self, settings: Settings) -> Self {
        self.limits = Some(settings);
        self
    }

    /// Reading links with `links`, rather than with no yt-dlp.
    pub fn links(mut self, links: Links) -> Self {
        self.links = Some(links);
        self
    }

    /// Taking a source it streams from to have stalled after `idle` without
    /// a byte.
    pub fn read_idle(mut self, idle: Duration) -> Self {
        self.read_idle = Some(idle);
        self
    }

    /// Fetching audio from `sources`. The fetcher works through nothing
    /// unless the test says so.
    pub fn fetch_from(mut self, sources: Vec<Arc<dyn Source>>) -> Self {
        self.fetch_from = sources;
        self
    }

    pub async fn build(self) -> TestApp {
        let db = match self.db {
            Some(db) => db,
            None => db::open_in_memory().await.unwrap(),
        };
        let mut builder = state::Builder::new(self.config, db)
            .pacing(quick())
            .art_services(art_services(self.musicbrainz))
            .metadata_defaults(
                self.defaults
                    .unwrap_or_else(|| metadata_defaults(self.musicbrainz)),
            );
        if let Some(settings) = self.limits {
            builder = builder.limits(settings);
        }
        if let Some(links) = self.links {
            builder = builder.links(links);
        }
        if let Some(idle) = self.read_idle {
            builder = builder.stream_read_idle(idle);
        }
        let state = builder.build().await.unwrap().state;
        if !self.fetch_from.is_empty() {
            state.fetcher.set_sources(self.fetch_from);
        }

        let mut accounts = HashMap::new();
        if self.admin {
            let id = account(&state.db, ADMIN_USERNAME, true).await;
            sign_in(&state.db, id, ADMIN_TOKEN, "test harness").await;
            accounts.insert(ADMIN_USERNAME.to_owned(), id);
        }
        for name in self.signed_in {
            let id = signed_in(&state.db, &name, false, &name).await;
            accounts.insert(name, id);
        }
        TestApp {
            router: api::router(state.clone()),
            state,
            accounts,
        }
    }

    /// The server alone, for a test that needs neither its router nor its
    /// accounts' IDs.
    pub async fn state(self) -> AppState {
        self.build().await.state
    }
}

/// A server with one administrator, signed in under [`ADMIN_TOKEN`].
pub async fn state(musicbrainz: &MockServer) -> AppState {
    TestApp::on(musicbrainz).admin().state().await
}

/// Makes an account named `name`, signed in on one device with `token`,
/// and returns its ID. Tests sign in by token, so the account needs no
/// password: its hash matches none.
pub async fn signed_in(db: &SqlitePool, name: &str, is_admin: bool, token: &str) -> Uuid {
    let id = account(db, name, is_admin).await;
    sign_in(db, id, token, &format!("{name}'s device")).await;
    id
}

/// Makes an account named `name`, with no password and signed in nowhere.
pub async fn account(db: &SqlitePool, name: &str, is_admin: bool) -> Uuid {
    auth::store::create_user(db, name, "!", is_admin)
        .await
        .unwrap()
        .id
}

/// Signs `account` in on a device named `device`, with `token`, and returns
/// the session's ID.
pub async fn sign_in(db: &SqlitePool, account: Uuid, token: &str, device: &str) -> Uuid {
    auth::store::create_session(db, account, &auth::hash_token(token), device)
        .await
        .unwrap()
}
