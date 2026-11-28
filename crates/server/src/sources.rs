//! The sources of audio the administrator can set up: which there are, what
//! each needs to know, which are enabled and in what order.
//!
//! Settings that let a source reach another service (addresses, API keys,
//! folders) are kept in the database and changed through the API. What the
//! server runs as a program (yt-dlp, ffmpeg) is only ever set by environment
//! variable: an administrator's token that fell into the wrong hands must not
//! be enough to make the server run something else.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::Arc;

use serde::Serialize;
use serde_json::{Map, Value};
use sqlx::SqlitePool;
use tokio::sync::Mutex;
use uuid::Uuid;

use crate::auth::store::{Outcome, why_not};
use crate::fetch::prowlarr::{self, Prowlarr};
use crate::fetch::slskd::{self, Slskd};
use crate::fetch::youtube_music::Direct;
use crate::fetch::ytdlp::{self, YtDlp};
use crate::fetch::{Fetcher, Lane, Source};

/// How a setting is entered and checked.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum FieldKind {
    /// An `http` or `https` address.
    Url,
    Text,
    /// A folder on the server, as the server sees it.
    Folder,
    /// A whole number of minutes, at least one.
    Minutes,
    /// One of the field's `choices`.
    Choice,
    /// A whole number, at least one.
    Count,
}

/// One thing a source needs to know.
#[derive(Debug, Clone, Copy)]
pub struct FieldSpec {
    pub key: &'static str,
    pub label: &'static str,
    pub help: &'static str,
    pub kind: FieldKind,
    /// What a [`FieldKind::Choice`] may be; empty for any other kind.
    pub choices: &'static [&'static str],
    /// Never given back once set, only said to be set.
    pub secret: bool,
    pub required: bool,
}

/// A kind of source the server knows how to use.
#[derive(Debug, Clone, Copy)]
pub struct SourceSpec {
    pub key: &'static str,
    pub name: &'static str,
    pub about: &'static str,
    pub lane: Lane,
    /// Enabled until the administrator says otherwise, if it can be.
    pub enabled_by_default: bool,
    pub fields: &'static [FieldSpec],
}

/// Every source the server knows, in their default order.
pub const SOURCES: &[SourceSpec] = &[
    SourceSpec {
        key: ytdlp::PROVIDER,
        name: "YouTube Music",
        about: "Searches YouTube Music with yt-dlp and fetches its audio as it is, \
                usually Opus at about 130 kbps. Quick, but rarely the best quality. \
                The yt-dlp program is set with MODULO_YTDLP.",
        lane: Lane::Fill,
        enabled_by_default: true,
        fields: &[],
    },
    SourceSpec {
        key: slskd::PROVIDER,
        name: "Soulseek",
        about: "Searches Soulseek through slskd, a Soulseek client that runs \
                separately with its own account, and downloads the best file \
                people share, lossless when there is one. It can take minutes \
                or hours. slskd keeps its copy, and goes on sharing it.",
        lane: Lane::Upgrade,
        enabled_by_default: false,
        fields: &[
            FieldSpec {
                key: "url",
                label: "slskd address",
                help: "Where slskd answers, such as http://localhost:5030.",
                kind: FieldKind::Url,
                choices: &[],
                secret: false,
                required: true,
            },
            FieldSpec {
                key: "api_key",
                label: "API key",
                help: "A key from slskd's settings, under web, authentication, \
                       api_keys. The role ReadWrite is enough.",
                kind: FieldKind::Text,
                choices: &[],
                secret: true,
                required: true,
            },
            FieldSpec {
                key: "downloads_folder",
                label: "slskd's downloads folder",
                help: "Where slskd puts finished downloads, as this server sees \
                       that folder.",
                kind: FieldKind::Folder,
                choices: &[],
                secret: false,
                required: true,
            },
            FieldSpec {
                key: "time_limit",
                label: "Longest wait, in minutes",
                help: "How long a download may go with nothing arriving from \
                       whoever shares it before it is given up. 60 if left empty.",
                kind: FieldKind::Minutes,
                choices: &[],
                secret: false,
                required: false,
            },
            FieldSpec {
                key: "downloads_at_once",
                label: "People downloaded from at once",
                help: "Each person sends one file at a time, so an album comes \
                       sooner from several who share it. At most 10. 4 if left empty.",
                kind: FieldKind::Count,
                choices: &[],
                secret: false,
                required: false,
            },
            FieldSpec {
                key: "queue_at_once",
                label: "Files asked for at once",
                help: "How many files the server asks slskd for at the same \
                       moment. slskd takes two such requests at a time from everyone \
                       using it and turns away more, so 1 leaves room for its own \
                       page; 2 gets past someone slow to answer. 1 if left empty.",
                kind: FieldKind::Choice,
                choices: &["1", "2"],
                secret: false,
                required: false,
            },
        ],
    },
    SourceSpec {
        key: prowlarr::PROVIDER,
        name: "Prowlarr",
        about: "Searches the torrent indexers Prowlarr is set up with for the \
                album, and has qBittorrent download just the track's file, \
                lossless when there is one. The torrent stays in qBittorrent, \
                under the category modulo, to seed under its own rules.",
        lane: Lane::Upgrade,
        enabled_by_default: false,
        fields: &[
            FieldSpec {
                key: "prowlarr_url",
                label: "Prowlarr address",
                help: "Where Prowlarr answers, such as http://localhost:9696.",
                kind: FieldKind::Url,
                choices: &[],
                secret: false,
                required: true,
            },
            FieldSpec {
                key: "prowlarr_api_key",
                label: "Prowlarr API key",
                help: "From Prowlarr's Settings, General, Security.",
                kind: FieldKind::Text,
                choices: &[],
                secret: true,
                required: true,
            },
            FieldSpec {
                key: "qbittorrent_url",
                label: "qBittorrent address",
                help: "Where qBittorrent's Web UI answers, such as http://localhost:8080.",
                kind: FieldKind::Url,
                choices: &[],
                secret: false,
                required: true,
            },
            FieldSpec {
                key: "qbittorrent_username",
                label: "qBittorrent username",
                help: "The Web UI's username.",
                kind: FieldKind::Text,
                choices: &[],
                secret: false,
                required: true,
            },
            FieldSpec {
                key: "qbittorrent_password",
                label: "qBittorrent password",
                help: "The Web UI's password.",
                kind: FieldKind::Text,
                choices: &[],
                secret: true,
                required: true,
            },
            FieldSpec {
                key: "downloads_folder",
                label: "qBittorrent's downloads folder",
                help: "Where qBittorrent saves torrents, as this server sees that \
                       folder.",
                kind: FieldKind::Folder,
                choices: &[],
                secret: false,
                required: true,
            },
            FieldSpec {
                key: "time_limit",
                label: "Longest wait, in minutes",
                help: "How long a torrent may go with nothing of it arriving \
                       before it is given up. 180 if left empty.",
                kind: FieldKind::Minutes,
                choices: &[],
                secret: false,
                required: false,
            },
            FieldSpec {
                key: "downloads_at_once",
                label: "Torrents at once",
                help: "How many torrents download at the same time. The songs \
                       wanted from one torrent download together. At most 10. 2 if \
                       left empty.",
                kind: FieldKind::Count,
                choices: &[],
                secret: false,
                required: false,
            },
        ],
    },
];

/// What only environment variables decide.
#[derive(Debug, Clone, Default)]
pub struct Environment {
    /// `MODULO_YTDLP`.
    pub ytdlp: Option<PathBuf>,
    /// `MODULO_YOUTUBE_DIRECT`.
    pub youtube_direct: bool,
}

/// One setting as the API shows it.
#[derive(Debug, Clone, Serialize)]
pub struct FieldView {
    pub key: &'static str,
    pub label: &'static str,
    pub help: &'static str,
    pub kind: FieldKind,
    pub choices: &'static [&'static str],
    pub secret: bool,
    pub required: bool,
    /// The value, unless it is a secret or not set.
    pub value: Option<String>,
    pub is_set: bool,
    /// What is used while it is not set, where that is worth showing.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fallback: Option<String>,
}

/// One source as the API shows it.
#[derive(Debug, Clone, Serialize)]
pub struct SourceView {
    pub key: &'static str,
    pub name: &'static str,
    pub about: &'static str,
    pub lane: Lane,
    pub enabled: bool,
    pub position: i64,
    /// Whether it is set up enough to be used.
    pub available: bool,
    /// If not, why not.
    pub unavailable_reason: Option<String>,
    pub fields: Vec<FieldView>,
}

#[derive(Debug, Clone, Serialize)]
pub struct CheckResult {
    pub ok: bool,
    pub message: String,
}

#[derive(Debug, thiserror::Error)]
pub enum SettingsError {
    #[error("no such source")]
    UnknownSource,
    #[error("{0}")]
    Invalid(String),
    /// The one asking may no longer change the sources.
    #[error("the change was refused")]
    Refused(Outcome),
    #[error(transparent)]
    Database(#[from] sqlx::Error),
}

/// A source's stored settings.
#[derive(Debug, Clone, Default)]
struct Stored {
    enabled: Option<bool>,
    position: Option<i64>,
    values: Map<String, Value>,
}

/// Keeps the sources' settings and the fetcher's sources in step.
pub struct SourceManager {
    db: SqlitePool,
    environment: Environment,
    fetcher: Option<Arc<Fetcher>>,
    /// One change at a time, so two cannot interleave their writes.
    changing: Mutex<()>,
}

impl SourceManager {
    pub fn new(db: SqlitePool, environment: Environment, fetcher: Option<Arc<Fetcher>>) -> Self {
        Self {
            db,
            environment,
            fetcher,
            changing: Mutex::new(()),
        }
    }

    fn spec(key: &str) -> Result<&'static SourceSpec, SettingsError> {
        SOURCES
            .iter()
            .find(|spec| spec.key == key)
            .ok_or(SettingsError::UnknownSource)
    }

    async fn stored(&self) -> sqlx::Result<HashMap<String, Stored>> {
        let rows: Vec<(String, bool, i64, String)> =
            sqlx::query_as("SELECT key, enabled, position, settings FROM source_setting")
                .fetch_all(&self.db)
                .await?;
        Ok(rows
            .into_iter()
            .map(|(key, enabled, position, settings)| {
                let values = serde_json::from_str(&settings).unwrap_or_default();
                (
                    key,
                    Stored {
                        enabled: Some(enabled),
                        position: Some(position),
                        values,
                    },
                )
            })
            .collect())
    }

    /// Every source, in the order they are asked.
    pub async fn list(&self) -> sqlx::Result<Vec<SourceView>> {
        let stored = self.stored().await?;
        let mut views: Vec<SourceView> = SOURCES
            .iter()
            .enumerate()
            .map(|(index, spec)| {
                let stored = stored.get(spec.key).cloned().unwrap_or_default();
                self.view(spec, index as i64, &stored)
            })
            .collect();
        views.sort_by_key(|view| view.position);
        Ok(views)
    }

    /// The values of every source's secret settings, to keep out of what is
    /// shown.
    pub async fn secrets(&self) -> sqlx::Result<Vec<String>> {
        let stored = self.stored().await?;
        Ok(SOURCES
            .iter()
            .filter_map(|spec| stored.get(spec.key).map(|stored| (spec, stored)))
            .flat_map(|(spec, stored)| {
                spec.fields
                    .iter()
                    .filter(|field| field.secret)
                    .filter_map(|field| setting(&stored.values, field.key).map(str::to_owned))
            })
            .collect())
    }

    /// Whether the source is turned on, without setting it up to find out
    /// whether it can be used, as [`Self::list`] does.
    pub async fn is_enabled(&self, key: &str) -> sqlx::Result<bool> {
        let stored = self.stored().await?;
        Ok(stored
            .get(key)
            .and_then(|stored| stored.enabled)
            .unwrap_or_else(|| {
                SOURCES
                    .iter()
                    .any(|spec| spec.key == key && spec.enabled_by_default)
            }))
    }

    fn view(&self, spec: &'static SourceSpec, index: i64, stored: &Stored) -> SourceView {
        let unavailable_reason = self.build(spec, &stored.values).err();
        SourceView {
            key: spec.key,
            name: spec.name,
            about: spec.about,
            lane: spec.lane,
            enabled: stored.enabled.unwrap_or(spec.enabled_by_default),
            position: stored.position.unwrap_or(index),
            available: unavailable_reason.is_none(),
            unavailable_reason,
            fields: spec
                .fields
                .iter()
                .map(|field| {
                    let value = stored
                        .values
                        .get(field.key)
                        .and_then(Value::as_str)
                        .filter(|value| !value.is_empty());
                    FieldView {
                        key: field.key,
                        label: field.label,
                        help: field.help,
                        kind: field.kind,
                        choices: field.choices,
                        secret: field.secret,
                        required: field.required,
                        value: value.filter(|_| !field.secret).map(str::to_owned),
                        is_set: value.is_some(),
                        fallback: None,
                    }
                })
                .collect(),
        }
    }

    /// Makes the source from its settings, or says why it cannot be made.
    fn build(
        &self,
        spec: &SourceSpec,
        values: &Map<String, Value>,
    ) -> Result<Arc<dyn Source>, String> {
        for field in spec.fields.iter().filter(|field| field.required) {
            let set = values
                .get(field.key)
                .and_then(Value::as_str)
                .is_some_and(|value| !value.is_empty());
            if !set {
                return Err(format!("{} is not set.", field.label));
            }
        }
        match spec.key {
            ytdlp::PROVIDER => match &self.environment.ytdlp {
                Some(program) => {
                    let source = YtDlp::new(program.clone());
                    Ok(Arc::new(if self.environment.youtube_direct {
                        source.with_direct(Direct::new())
                    } else {
                        source
                    }))
                }
                None => Err("MODULO_YTDLP is not set on the server.".to_owned()),
            },
            slskd::PROVIDER => {
                let required = |key| setting(values, key).unwrap_or_default();
                let source = Slskd::new(
                    required("url"),
                    required("api_key"),
                    PathBuf::from(required("downloads_folder")),
                    minutes(values, "time_limit"),
                )?
                .queuing_at_once(
                    setting(values, "queue_at_once")
                        .and_then(|at_once| at_once.parse().ok())
                        .unwrap_or(1),
                )
                .downloading_at_once(
                    count(values, "downloads_at_once").unwrap_or(slskd::DEFAULT_DOWNLOADS_AT_ONCE),
                );
                Ok(Arc::new(source))
            }
            prowlarr::PROVIDER => {
                let required = |key| setting(values, key).unwrap_or_default();
                let source = Prowlarr::new(prowlarr::Settings {
                    prowlarr_url: required("prowlarr_url"),
                    prowlarr_api_key: required("prowlarr_api_key"),
                    qbittorrent_url: required("qbittorrent_url"),
                    qbittorrent_username: required("qbittorrent_username"),
                    qbittorrent_password: required("qbittorrent_password"),
                    downloads: PathBuf::from(required("downloads_folder")),
                    time_limit: minutes(values, "time_limit"),
                })?
                .downloading_at_once(
                    count(values, "downloads_at_once")
                        .unwrap_or(prowlarr::DEFAULT_DOWNLOADS_AT_ONCE),
                );
                Ok(Arc::new(source))
            }
            _ => Err("This server cannot use it.".to_owned()),
        }
    }

    /// Changes whether a source is enabled, and its settings, as `caller`
    /// asks. In `changes`, a string sets a setting and `null` clears it;
    /// settings not mentioned stay as they are.
    ///
    /// The statement that writes checks that `caller` is still an
    /// administrator who can sign in: they were let in before the request's
    /// body arrived, and where a source is, is where its key is sent.
    pub async fn update(
        &self,
        caller: Uuid,
        key: &str,
        enabled: Option<bool>,
        changes: Option<&Map<String, Value>>,
    ) -> Result<SourceView, SettingsError> {
        let spec = Self::spec(key)?;
        let _changing = self.changing.lock().await;
        let mut stored = self.stored().await?.remove(key).unwrap_or_default();
        let index = SOURCES
            .iter()
            .position(|other| other.key == key)
            .unwrap_or(0) as i64;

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
                    stored.values.insert(name.clone(), Value::String(text));
                }
                _ => {
                    return Err(SettingsError::Invalid(format!(
                        "{} must be text or null",
                        field.label
                    )));
                }
            }
        }
        let enabled = enabled
            .or(stored.enabled)
            .unwrap_or(spec.enabled_by_default);
        let position = stored.position.unwrap_or(index);
        let mut tx = self.db.begin().await?;
        let changed = sqlx::query(
            "INSERT INTO source_setting (key, enabled, position, settings)
             SELECT ?1, ?2, ?3, ?4
             WHERE EXISTS (SELECT 1 FROM account WHERE id = ?5 AND is_admin AND NOT disabled)
             ON CONFLICT (key) DO UPDATE SET
                 enabled = excluded.enabled, settings = excluded.settings",
        )
        .bind(key)
        .bind(enabled)
        .bind(position)
        .bind(Value::Object(stored.values.clone()).to_string())
        .bind(caller)
        .execute(&mut *tx)
        .await?
        .rows_affected();
        if changed == 0 {
            return Err(SettingsError::Refused(why_not(&mut tx, caller).await?));
        }
        tx.commit().await?;
        stored.enabled = Some(enabled);
        stored.position = Some(position);
        self.apply().await?;
        Ok(self.view(spec, index, &stored))
    }

    /// Puts the sources in the order given, as `caller` asks, with the same
    /// check as [`Self::update`]. Every source must be named once.
    pub async fn reorder(&self, caller: Uuid, keys: &[String]) -> Result<(), SettingsError> {
        let mut named: Vec<&str> = keys.iter().map(String::as_str).collect();
        named.sort_unstable();
        let mut known: Vec<&str> = SOURCES.iter().map(|spec| spec.key).collect();
        known.sort_unstable();
        if named != known {
            return Err(SettingsError::Invalid(format!(
                "name every source once: {}",
                known.join(", ")
            )));
        }
        let _changing = self.changing.lock().await;
        let mut tx = self.db.begin().await?;
        for (position, key) in keys.iter().enumerate() {
            let spec = Self::spec(key)?;
            let changed = sqlx::query(
                "INSERT INTO source_setting (key, enabled, position)
                 SELECT ?1, ?2, ?3
                 WHERE EXISTS (SELECT 1 FROM account WHERE id = ?4 AND is_admin AND NOT disabled)
                 ON CONFLICT (key) DO UPDATE SET position = excluded.position",
            )
            .bind(key)
            .bind(spec.enabled_by_default)
            .bind(position as i64)
            .bind(caller)
            .execute(&mut *tx)
            .await?
            .rows_affected();
            if changed == 0 {
                return Err(SettingsError::Refused(why_not(&mut tx, caller).await?));
            }
        }
        tx.commit().await?;
        self.apply().await?;
        Ok(())
    }

    /// Tries a source as it is set up, whether or not it is enabled.
    pub async fn check(&self, key: &str) -> Result<CheckResult, SettingsError> {
        let spec = Self::spec(key)?;
        let stored = self.stored().await?.remove(key).unwrap_or_default();
        Ok(match self.build(spec, &stored.values) {
            Err(reason) => CheckResult {
                ok: false,
                message: reason,
            },
            Ok(source) => match source.check().await {
                Ok(message) => CheckResult { ok: true, message },
                Err(error) => CheckResult {
                    ok: false,
                    message: error.0,
                },
            },
        })
    }

    /// Gives the fetcher the enabled sources that can be used, in order.
    pub async fn apply(&self) -> sqlx::Result<()> {
        let Some(fetcher) = &self.fetcher else {
            return Ok(());
        };
        let stored = self.stored().await?;
        let mut enabled: Vec<(i64, Arc<dyn Source>)> = Vec::new();
        for (index, spec) in SOURCES.iter().enumerate() {
            let stored = stored.get(spec.key).cloned().unwrap_or_default();
            if !stored.enabled.unwrap_or(spec.enabled_by_default) {
                continue;
            }
            match self.build(spec, &stored.values) {
                Ok(source) => enabled.push((stored.position.unwrap_or(index as i64), source)),
                Err(reason) => {
                    tracing::info!(source = spec.key, %reason, "a source is enabled but cannot be used");
                }
            }
        }
        enabled.sort_by_key(|(position, _)| *position);
        let names: Vec<&str> = enabled.iter().map(|(_, source)| source.name()).collect();
        tracing::info!(sources = ?names, "fetching audio from");
        fetcher.set_sources(enabled.into_iter().map(|(_, source)| source).collect());
        Ok(())
    }
}

/// Checks a value for a setting, and returns it tidied.
pub(crate) fn validate(field: &FieldSpec, text: &str) -> Result<String, SettingsError> {
    let text = text.trim();
    let invalid = |why: &str| SettingsError::Invalid(format!("{} {why}", field.label));
    if text.is_empty() {
        return Ok(String::new());
    }
    match field.kind {
        FieldKind::Url => {
            let url = reqwest::Url::parse(text).map_err(|_| invalid("is not an address"))?;
            if !matches!(url.scheme(), "http" | "https") || url.host().is_none() {
                return Err(invalid("must be an http:// or https:// address"));
            }
            Ok(text.trim_end_matches('/').to_owned())
        }
        FieldKind::Minutes => match text.parse::<u32>() {
            Ok(minutes) if minutes > 0 => Ok(minutes.to_string()),
            _ => Err(invalid("must be a whole number of minutes")),
        },
        FieldKind::Count => match text.parse::<u32>() {
            Ok(count) if count > 0 => Ok(count.to_string()),
            _ => Err(invalid("must be a whole number, at least 1")),
        },
        FieldKind::Choice => match field.choices.iter().find(|choice| **choice == text) {
            Some(choice) => Ok((*choice).to_owned()),
            None => Err(invalid(&format!(
                "must be one of {}",
                field.choices.join(", ")
            ))),
        },
        FieldKind::Folder | FieldKind::Text => {
            if text.chars().any(char::is_control) {
                return Err(invalid("cannot hold control characters"));
            }
            Ok(text.to_owned())
        }
    }
}

/// A setting given in minutes, if set.
fn minutes(values: &Map<String, Value>, key: &str) -> Option<std::time::Duration> {
    let minutes: u64 = setting(values, key)?.parse().ok()?;
    Some(std::time::Duration::from_secs(minutes * 60))
}

/// A setting given as a whole number, if set.
fn count(values: &Map<String, Value>, key: &str) -> Option<usize> {
    setting(values, key)?.parse().ok()
}

/// A setting's value, if set.
pub fn setting<'a>(values: &'a Map<String, Value>, key: &str) -> Option<&'a str> {
    values
        .get(key)
        .and_then(Value::as_str)
        .filter(|value| !value.is_empty())
}
