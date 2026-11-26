//! The services the server asks for metadata, pictures and lyrics, as the
//! administrator has set them up on the Administration page: where each
//! answers, and whether those the server can do without are asked at all.
//! Pointing one at a mirror of your own is the way past a public service's
//! limits, above all MusicBrainz's one request a second.
//!
//! Each is kept in `server_setting` under `metadata.<key>`, as JSON such as
//! `{"enabled": true, "values": {"url": "http://mb.lan:5000"}}`. Where the
//! Administration page has said nothing, a service is as the environment
//! variables say (`MODULO_MUSICBRAINZ_URL`, `MODULO_LISTENBRAINZ_URL`,
//! `MODULO_LISTENBRAINZ_API_URL`, `MODULO_LRCLIB_URL`), or else as the
//! server has it built in. A change is used from the next request on,
//! without restarting the server.

use std::sync::Arc;
use std::time::{Duration, Instant};

use reqwest::Url;
use reqwest::header::USER_AGENT;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use sqlx::SqlitePool;
use tokio::sync::Mutex;
use uuid::Uuid;

use crate::art::Art;
use crate::auth::store::why_not;
use crate::config::Config;
use crate::contact::UserAgent;
use crate::discover::Discovery;
use crate::listenbrainz::{ListenBrainz, ListenBrainzApi};
use crate::lyrics::Lyrics;
use crate::musicbrainz::MusicBrainz;
use crate::radio::Radio;
use crate::sources::{
    CheckResult, FieldKind, FieldSpec, FieldView, SettingsError, setting, validate,
};

pub const MUSICBRAINZ: &str = "musicbrainz";
pub const COVER_ART_ARCHIVE: &str = "cover_art_archive";
pub const WIKIMEDIA: &str = "wikimedia";
pub const LISTENBRAINZ_LABS: &str = "listenbrainz_labs";
pub const LISTENBRAINZ: &str = "listenbrainz";
pub const LRCLIB: &str = "lrclib";

/// The setting that says where a service answers.
const URL: &str = "url";
/// MusicBrainz's: how many requests it is sent a second.
const PER_SECOND: &str = "per_second";

/// Where the rows are kept in `server_setting`: this, then the key.
const ROW_PREFIX: &str = "metadata.";

/// Radiohead, whom every service knows, to check one with.
const CHECK_ARTIST: Uuid = Uuid::from_u128(0xa74b1b7f_71a5_4011_9441_d0b5e4122711);
/// "OK Computer", Radiohead's, as a release group.
const CHECK_ALBUM: Uuid = Uuid::from_u128(0xb1392450_e666_3926_a536_22c65f834433);
/// A recording MusicBrainz and ListenBrainz know: a cover of "Paranoid
/// Android".
const CHECK_RECORDING: Uuid = Uuid::from_u128(0x86f9b2ba_a847_4af2_9f72_9bb785b8fa62);
const CHECK_TIMEOUT: Duration = Duration::from_secs(20);

/// A service the server asks.
#[derive(Debug, Clone, Copy)]
pub struct ServiceSpec {
    pub key: &'static str,
    pub name: &'static str,
    /// What it gives, in a few words.
    pub purpose: &'static str,
    pub about: &'static str,
    /// Whether it can be turned off. MusicBrainz cannot: it is the catalog.
    pub optional: bool,
    pub fields: &'static [FieldSpec],
}

const fn address(help: &'static str) -> FieldSpec {
    FieldSpec {
        key: URL,
        label: "Address",
        help,
        kind: FieldKind::Url,
        choices: &[],
        secret: false,
        required: false,
    }
}

/// Every service, in the order they are shown.
pub const SERVICES: &[ServiceSpec] = &[
    ServiceSpec {
        key: MUSICBRAINZ,
        name: "MusicBrainz",
        purpose: "Albums, songs and artists",
        about: "The catalog, and what searches find. musicbrainz.org takes one \
                request a second from each server, and a search takes several, \
                so a mirror of your own answers far sooner.",
        optional: false,
        fields: &[
            address(
                "musicbrainz.org, or a mirror of it, such as \
                 http://localhost:5000.",
            ),
            FieldSpec {
                key: PER_SECOND,
                label: "Requests a second",
                help: "As many as a mirror of your own can take. musicbrainz.org \
                       is never asked more than once a second, whatever is set.",
                kind: FieldKind::Count,
                choices: &[],
                secret: false,
                required: false,
            },
        ],
    },
    ServiceSpec {
        key: COVER_ART_ARCHIVE,
        name: "Cover Art Archive",
        purpose: "Album covers",
        about: "Covers of the albums MusicBrainz knows. Off, only covers already \
                kept and those in the music folder are shown.",
        optional: true,
        fields: &[address("coverartarchive.org, or a mirror of it.")],
    },
    ServiceSpec {
        key: WIKIMEDIA,
        name: "Wikimedia",
        purpose: "Artist photos",
        about: "Photos of artists, from Wikidata and Wikimedia Commons, with \
                credit to whoever took them. Off, only photos already kept are \
                shown.",
        optional: true,
        fields: &[],
    },
    ServiceSpec {
        key: LISTENBRAINZ_LABS,
        name: "ListenBrainz Labs",
        purpose: "Similar artists",
        about: "Artists like those played here, for suggestions on Home.",
        optional: true,
        fields: &[address("labs.api.listenbrainz.org, or a mirror of it.")],
    },
    ServiceSpec {
        key: LISTENBRAINZ,
        name: "ListenBrainz",
        purpose: "Radio",
        about: "Songs for radio, by an artist and by artists like them. Off, \
                radio plays from the library alone.",
        optional: true,
        fields: &[address("api.listenbrainz.org, or a mirror of it.")],
    },
    ServiceSpec {
        key: LRCLIB,
        name: "LRCLIB",
        purpose: "Lyrics",
        about: "Synced lyrics. Off, only lyrics in the music folder are shown.",
        optional: true,
        fields: &[address("lrclib.net, or a server of your own.")],
    },
];

/// Where a service answers when the Administration page has not said, and
/// whether it is asked.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Fallback {
    pub address: String,
    pub on: bool,
}

impl Fallback {
    fn on(address: &str) -> Self {
        Self {
            address: address.to_owned(),
            on: true,
        }
    }

    /// As an environment variable says: an address, or `None` for off, in
    /// which case `built_in` is where it answers once turned on.
    fn from_environment(set: Option<&str>, built_in: &str) -> Self {
        Self {
            address: set.unwrap_or(built_in).to_owned(),
            on: set.is_some(),
        }
    }
}

/// What each service is when the Administration page has not said.
#[derive(Debug, Clone)]
pub struct Defaults {
    pub musicbrainz: String,
    /// The spacing between requests to MusicBrainz while no rate is set.
    pub musicbrainz_every: Duration,
    pub cover_art_archive: String,
    pub listenbrainz_labs: Fallback,
    pub listenbrainz: Fallback,
    pub lrclib: Fallback,
}

impl Defaults {
    pub fn from_config(config: &Config) -> Self {
        Self {
            musicbrainz: config.musicbrainz_url.clone(),
            musicbrainz_every: Duration::from_secs(1),
            cover_art_archive: crate::art::COVER_ART_ARCHIVE.to_owned(),
            listenbrainz_labs: Fallback::from_environment(
                config.listenbrainz_url.as_deref(),
                crate::listenbrainz::DEFAULT_URL,
            ),
            listenbrainz: Fallback::from_environment(
                config.listenbrainz_api_url.as_deref(),
                crate::listenbrainz::DEFAULT_API_URL,
            ),
            lrclib: Fallback::from_environment(
                config.lrclib_url.as_deref(),
                crate::config::DEFAULT_LRCLIB_URL,
            ),
        }
    }

    fn of(&self, key: &str) -> Option<Fallback> {
        match key {
            MUSICBRAINZ => Some(Fallback::on(&self.musicbrainz)),
            COVER_ART_ARCHIVE => Some(Fallback::on(&self.cover_art_archive)),
            LISTENBRAINZ_LABS => Some(self.listenbrainz_labs.clone()),
            LISTENBRAINZ => Some(self.listenbrainz.clone()),
            LRCLIB => Some(self.lrclib.clone()),
            _ => None,
        }
    }
}

/// What the services are changed in.
pub struct Clients {
    pub musicbrainz: Arc<MusicBrainz>,
    pub art: Arc<Art>,
    /// Not in tests that leave background work out.
    pub discovery: Option<Arc<Discovery>>,
    pub radio: Arc<Radio>,
    pub lyrics: Arc<Lyrics>,
    pub user_agent: UserAgent,
}

/// One service as the API shows it.
#[derive(Debug, Clone, Serialize)]
pub struct ServiceView {
    pub key: &'static str,
    pub name: &'static str,
    pub purpose: &'static str,
    pub about: &'static str,
    pub optional: bool,
    pub enabled: bool,
    /// Where it is asked, for those whose address can be set.
    pub address: Option<String>,
    pub fields: Vec<FieldView>,
}

/// A service's row.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct Stored {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    enabled: Option<bool>,
    #[serde(default)]
    values: Map<String, Value>,
}

/// A service as it is to be asked.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Resolved {
    on: bool,
    address: Option<String>,
    every: Option<Duration>,
}

/// Keeps the services' settings and the clients that ask them in step.
pub struct MetadataSources {
    db: SqlitePool,
    defaults: Defaults,
    clients: Clients,
    http: reqwest::Client,
    /// One change at a time, so two cannot interleave their writes.
    changing: Mutex<()>,
}

impl MetadataSources {
    pub fn new(db: SqlitePool, defaults: Defaults, clients: Clients) -> Self {
        Self {
            db,
            defaults,
            clients,
            http: reqwest::Client::builder()
                .timeout(CHECK_TIMEOUT)
                .build()
                .expect("a plain client can be built"),
            changing: Mutex::new(()),
        }
    }

    fn spec(key: &str) -> Result<&'static ServiceSpec, SettingsError> {
        SERVICES
            .iter()
            .find(|spec| spec.key == key)
            .ok_or(SettingsError::UnknownSource)
    }

    async fn stored(&self, key: &str) -> sqlx::Result<Stored> {
        let value: Option<String> =
            sqlx::query_scalar("SELECT value FROM server_setting WHERE key = ?")
                .bind(format!("{ROW_PREFIX}{key}"))
                .fetch_optional(&self.db)
                .await?;
        Ok(value
            .and_then(|value| serde_json::from_str(&value).ok())
            .unwrap_or_default())
    }

    fn resolve(&self, spec: &ServiceSpec, stored: &Stored) -> Resolved {
        let fallback = self.defaults.of(spec.key);
        let on = !spec.optional
            || stored
                .enabled
                .unwrap_or_else(|| fallback.as_ref().is_none_or(|fallback| fallback.on));
        let address = fallback
            .map(|fallback| setting(&stored.values, URL).map_or(fallback.address, str::to_owned));
        let every = (spec.key == MUSICBRAINZ).then(|| {
            setting(&stored.values, PER_SECOND)
                .and_then(|per_second| per_second.parse::<u32>().ok())
                .filter(|per_second| *per_second > 0)
                .map_or(self.defaults.musicbrainz_every, |per_second| {
                    Duration::from_secs(1) / per_second
                })
        });
        Resolved { on, address, every }
    }

    fn view(&self, spec: &'static ServiceSpec, stored: &Stored) -> ServiceView {
        let resolved = self.resolve(spec, stored);
        let fallback = self.defaults.of(spec.key);
        ServiceView {
            key: spec.key,
            name: spec.name,
            purpose: spec.purpose,
            about: spec.about,
            optional: spec.optional,
            enabled: resolved.on,
            address: resolved.address,
            fields: spec
                .fields
                .iter()
                .map(|field| {
                    let value = setting(&stored.values, field.key);
                    FieldView {
                        key: field.key,
                        label: field.label,
                        help: field.help,
                        kind: field.kind,
                        choices: field.choices,
                        secret: field.secret,
                        required: field.required,
                        value: value.map(str::to_owned),
                        is_set: value.is_some(),
                        fallback: match field.key {
                            URL => fallback.as_ref().map(|fallback| fallback.address.clone()),
                            PER_SECOND => per_second(self.defaults.musicbrainz_every),
                            _ => None,
                        },
                    }
                })
                .collect(),
        }
    }

    /// Every service, in the order they are shown.
    pub async fn list(&self) -> sqlx::Result<Vec<ServiceView>> {
        let mut views = Vec::with_capacity(SERVICES.len());
        for spec in SERVICES {
            views.push(self.view(spec, &self.stored(spec.key).await?));
        }
        Ok(views)
    }

    /// Changes whether a service is asked, and its settings, as `caller`
    /// asks. In `changes`, a string sets a setting and `null` clears it;
    /// settings not mentioned stay as they are.
    ///
    /// The statement that writes checks that `caller` is still an
    /// administrator who can sign in: they were let in before the request's
    /// body arrived, and where a service is, is where the server's requests
    /// go.
    pub async fn update(
        &self,
        caller: Uuid,
        key: &str,
        enabled: Option<bool>,
        changes: Option<&Map<String, Value>>,
    ) -> Result<ServiceView, SettingsError> {
        let spec = Self::spec(key)?;
        if enabled == Some(false) && !spec.optional {
            return Err(SettingsError::Invalid(format!(
                "{} cannot be turned off",
                spec.name
            )));
        }
        let _changing = self.changing.lock().await;
        let mut stored = self.stored(key).await?;
        for (name, value) in changes.into_iter().flatten() {
            let field = spec
                .fields
                .iter()
                .find(|field| field.key == name)
                .ok_or_else(|| {
                    SettingsError::Invalid(format!("{} has no setting {name}", spec.name))
                })?;
            match value {
                Value::Null => {
                    stored.values.remove(name);
                }
                Value::String(text) => {
                    let text = validate(field, text)?;
                    if text.is_empty() {
                        stored.values.remove(name);
                    } else {
                        stored.values.insert(name.clone(), Value::String(text));
                    }
                }
                _ => {
                    return Err(SettingsError::Invalid(format!(
                        "{} must be text or null",
                        field.label
                    )));
                }
            }
        }
        if spec.optional && enabled.is_some() {
            stored.enabled = enabled;
        }
        let mut tx = self.db.begin().await?;
        let changed = sqlx::query(
            "INSERT INTO server_setting (key, value)
             SELECT ?1, ?2
             WHERE EXISTS (SELECT 1 FROM account WHERE id = ?3 AND is_admin AND NOT disabled)
             ON CONFLICT (key) DO UPDATE SET value = excluded.value",
        )
        .bind(format!("{ROW_PREFIX}{key}"))
        .bind(serde_json::to_string(&stored).expect("settings serialise"))
        .bind(caller)
        .execute(&mut *tx)
        .await?
        .rows_affected();
        if changed == 0 {
            return Err(SettingsError::Refused(why_not(&mut tx, caller).await?));
        }
        tx.commit().await?;
        self.use_service(spec, &self.resolve(spec, &stored));
        Ok(self.view(spec, &stored))
    }

    /// Sets every client up as the settings say: at startup.
    pub async fn apply(&self) -> sqlx::Result<()> {
        for spec in SERVICES {
            let stored = self.stored(spec.key).await?;
            self.use_service(spec, &self.resolve(spec, &stored));
        }
        Ok(())
    }

    /// Has the clients ask `spec` as `resolved` says.
    fn use_service(&self, spec: &ServiceSpec, resolved: &Resolved) {
        let clients = &self.clients;
        let user_agent = || clients.user_agent.clone();
        let address = resolved.address.as_deref().filter(|_| resolved.on);
        let failed = |error: String| {
            tracing::warn!(service = spec.name, %error, "a metadata service cannot be used");
        };
        match spec.key {
            MUSICBRAINZ => {
                let address = resolved.address.as_deref().unwrap_or_default();
                let every = resolved.every.unwrap_or(self.defaults.musicbrainz_every);
                if let Err(error) = clients.musicbrainz.reconfigure(address, every) {
                    failed(error.to_string());
                }
            }
            COVER_ART_ARCHIVE => clients
                .art
                .use_cover_art_archive(address.and_then(|address| root(address, &failed))),
            WIKIMEDIA => clients.art.use_wikimedia(resolved.on),
            LISTENBRAINZ_LABS => {
                if let Some(discovery) = &clients.discovery {
                    discovery.set_listenbrainz(address.and_then(|address| {
                        ListenBrainz::new(address, user_agent())
                            .map_err(&failed)
                            .ok()
                    }));
                }
            }
            LISTENBRAINZ => clients.radio.set_api(address.and_then(|address| {
                ListenBrainzApi::new(address, user_agent())
                    .map_err(&failed)
                    .ok()
            })),
            LRCLIB => clients
                .lyrics
                .use_lrclib(address.and_then(|address| root(address, &failed))),
            _ => {}
        }
        match (resolved.on, &resolved.address) {
            (false, _) => tracing::info!(service = spec.name, "a metadata service is off"),
            (true, Some(address)) => {
                tracing::info!(service = spec.name, %address, "a metadata service is asked at");
            }
            (true, None) => tracing::info!(service = spec.name, "a metadata service is on"),
        }
    }

    /// Tries a service where it is set to answer, whether or not it is on.
    pub async fn check(&self, key: &str) -> Result<CheckResult, SettingsError> {
        let spec = Self::spec(key)?;
        let resolved = self.resolve(spec, &self.stored(key).await?);
        let address = resolved.address.unwrap_or_default();
        let started = Instant::now();
        let outcome = match spec.key {
            // The client in use, so the check waits its turn as any request.
            MUSICBRAINZ => self
                .clients
                .musicbrainz
                .search_artists("Radiohead", 1)
                .await
                .map(|_| ())
                .map_err(|error| error.to_string()),
            COVER_ART_ARCHIVE => {
                self.probe(&address, &format!("release-group/{CHECK_ALBUM}"), &[])
                    .await
            }
            WIKIMEDIA => self.clients.art.check_wikimedia().await,
            LISTENBRAINZ_LABS => match ListenBrainz::new(&address, self.clients.user_agent.clone())
            {
                Ok(client) => client
                    .similar_artists(CHECK_ARTIST)
                    .await
                    .map(|_| ())
                    .map_err(|error| error.to_string()),
                Err(error) => Err(error),
            },
            LISTENBRAINZ => match ListenBrainzApi::new(&address, self.clients.user_agent.clone()) {
                Ok(client) => client
                    .recording_metadata(&[CHECK_RECORDING])
                    .await
                    .map(|_| ())
                    .map_err(|error| error.to_string()),
                Err(error) => Err(error),
            },
            LRCLIB => {
                self.probe(
                    &address,
                    "api/search",
                    &[("track_name", "Creep"), ("artist_name", "Radiohead")],
                )
                .await
            }
            _ => Err("This server cannot ask it.".to_owned()),
        };
        Ok(match outcome {
            Ok(()) => CheckResult {
                ok: true,
                message: format!(
                    "{} answered in {:.1} s.",
                    spec.name,
                    started.elapsed().as_secs_f64()
                ),
            },
            Err(message) => CheckResult { ok: false, message },
        })
    }

    /// Asks `path` under `address`, and says whether it answered well.
    async fn probe(&self, address: &str, path: &str, query: &[(&str, &str)]) -> Result<(), String> {
        let url = root(address, &|_| {})
            .and_then(|root| root.join(path).ok())
            .ok_or_else(|| format!("{address} is not an address."))?;
        let response = self
            .http
            .get(url)
            .header(USER_AGENT, self.clients.user_agent.header())
            .query(query)
            .send()
            .await
            .map_err(|error| format!("Could not be reached: {error}"))?;
        if response.status().is_success() {
            Ok(())
        } else {
            Err(format!(
                "It answered with HTTP {}.",
                response.status().as_u16()
            ))
        }
    }
}

/// `address` as a root that paths are joined onto.
fn root(address: &str, failed: &dyn Fn(String)) -> Option<Url> {
    Url::parse(&format!("{}/", address.trim_end_matches('/')))
        .map_err(|error| failed(format!("{address} is not an address: {error}")))
        .ok()
}

/// The requests a second that a spacing makes, where it makes whole ones.
fn per_second(every: Duration) -> Option<String> {
    if every.is_zero() {
        return None;
    }
    let per_second = 1.0 / every.as_secs_f64();
    (per_second >= 1.0).then(|| format!("{}", per_second.round()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_check_ids_are_the_ones_meant() {
        assert_eq!(
            CHECK_ARTIST.to_string(),
            "a74b1b7f-71a5-4011-9441-d0b5e4122711"
        );
        assert_eq!(
            CHECK_ALBUM.to_string(),
            "b1392450-e666-3926-a536-22c65f834433"
        );
        assert_eq!(
            CHECK_RECORDING.to_string(),
            "86f9b2ba-a847-4af2-9f72-9bb785b8fa62"
        );
    }

    #[test]
    fn an_environment_variable_set_to_off_turns_a_service_off_until_turned_on() {
        assert_eq!(
            Fallback::from_environment(None, "https://lrclib.net/"),
            Fallback {
                address: "https://lrclib.net/".to_owned(),
                on: false
            }
        );
        assert_eq!(
            Fallback::from_environment(Some("http://lrclib.lan"), "https://lrclib.net/"),
            Fallback {
                address: "http://lrclib.lan".to_owned(),
                on: true
            }
        );
    }

    #[test]
    fn spacings_are_shown_as_requests_a_second() {
        assert_eq!(per_second(Duration::from_secs(1)).as_deref(), Some("1"));
        assert_eq!(
            per_second(Duration::from_millis(100)).as_deref(),
            Some("10")
        );
        assert_eq!(per_second(Duration::ZERO), None);
        assert_eq!(per_second(Duration::from_secs(2)), None);
    }

    #[test]
    fn addresses_become_roots_that_paths_join_onto() {
        let quiet = |_| {};
        assert_eq!(
            root("http://host/lrclib", &quiet)
                .unwrap()
                .join("api/get")
                .unwrap()
                .as_str(),
            "http://host/lrclib/api/get"
        );
        assert_eq!(
            root("https://coverartarchive.org/", &quiet)
                .unwrap()
                .as_str(),
            "https://coverartarchive.org/"
        );
        assert!(root("not an address", &quiet).is_none());
    }
}
