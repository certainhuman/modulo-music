//! How much room what the server caches may take, and for how long: the
//! audio of songs streamed but not saved, and pictures nothing saved needs
//! (see docs/persistence.md). An administrator sets them on the
//! Administration page; they are kept in `server_setting` and take effect
//! at the next housekeeping.

use std::sync::RwLock;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use sqlx::SqlitePool;
use tokio::sync::Mutex;
use uuid::Uuid;

use crate::auth::store::{Outcome, why_not};

/// How many plays in [`POPULAR_WITHIN`] make a song often played, keeping
/// its streamed audio for [`Settings::popular_keep_days`].
pub const POPULAR_PLAYS: i64 = 3;
pub const POPULAR_WITHIN: Duration = Duration::from_secs(30 * 24 * 60 * 60);

const GIB: u64 = 1024 * 1024 * 1024;

/// The limits, as set or by default.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Settings {
    /// Hours the audio of a song streamed and not saved is kept after it
    /// last played.
    pub stream_keep_hours: u32,
    /// Days it is kept instead for a song played often.
    pub popular_keep_days: u32,
    /// Gigabytes such audio may take in all.
    pub stream_budget_gb: u32,
    /// Gigabytes pictures nothing saved needs may take.
    pub picture_budget_gb: u32,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            stream_keep_hours: 6,
            popular_keep_days: 30,
            stream_budget_gb: 20,
            picture_budget_gb: 2,
        }
    }
}

impl Settings {
    pub fn stream_keep(&self) -> Duration {
        Duration::from_secs(u64::from(self.stream_keep_hours) * 60 * 60)
    }

    pub fn popular_keep(&self) -> Duration {
        Duration::from_secs(u64::from(self.popular_keep_days) * 24 * 60 * 60)
    }

    pub fn stream_budget_bytes(&self) -> u64 {
        u64::from(self.stream_budget_gb) * GIB
    }

    pub fn picture_budget_bytes(&self) -> u64 {
        u64::from(self.picture_budget_gb) * GIB
    }

    /// Why these cannot be the limits, if they cannot.
    fn check(&self) -> Result<(), String> {
        let in_range = |value: u32, low: u32, high: u32, what: &str| {
            if (low..=high).contains(&value) {
                Ok(())
            } else {
                Err(format!("{what} must be from {low} to {high}"))
            }
        };
        in_range(
            self.stream_keep_hours,
            1,
            168,
            "Hours streamed audio is kept",
        )?;
        in_range(
            self.popular_keep_days,
            1,
            365,
            "Days often played audio is kept",
        )?;
        in_range(self.stream_budget_gb, 1, 2000, "Room for streamed audio")?;
        in_range(self.picture_budget_gb, 1, 2000, "Room for pictures")?;
        Ok(())
    }
}

const KEYS: [&str; 4] = [
    "limits.stream_keep_hours",
    "limits.popular_keep_days",
    "limits.stream_budget_gb",
    "limits.picture_budget_gb",
];

#[derive(Debug, thiserror::Error)]
pub enum LimitsError {
    #[error("{0}")]
    Invalid(String),
    #[error("not allowed")]
    Refused(Outcome),
    #[error(transparent)]
    Database(#[from] sqlx::Error),
}

/// The limits in force, read once and kept up to date as they change.
pub struct Limits {
    db: SqlitePool,
    current: RwLock<Settings>,
    changing: Mutex<()>,
}

impl Limits {
    pub async fn load(db: SqlitePool) -> sqlx::Result<Self> {
        let rows: Vec<(String, String)> =
            sqlx::query_as("SELECT key, value FROM server_setting WHERE key LIKE 'limits.%'")
                .fetch_all(&db)
                .await?;
        let mut settings = Settings::default();
        for (key, value) in rows {
            let Ok(value) = value.parse::<u32>() else {
                continue;
            };
            match key.as_str() {
                "limits.stream_keep_hours" => settings.stream_keep_hours = value,
                "limits.popular_keep_days" => settings.popular_keep_days = value,
                "limits.stream_budget_gb" => settings.stream_budget_gb = value,
                "limits.picture_budget_gb" => settings.picture_budget_gb = value,
                _ => {}
            }
        }
        if settings.check().is_err() {
            settings = Settings::default();
        }
        Ok(Self {
            db,
            current: RwLock::new(settings),
            changing: Mutex::new(()),
        })
    }

    /// Limits as they would be with no settings stored, for tests.
    pub fn with(db: SqlitePool, settings: Settings) -> Self {
        Self {
            db,
            current: RwLock::new(settings),
            changing: Mutex::new(()),
        }
    }

    pub fn get(&self) -> Settings {
        *self
            .current
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Sets the limits as `caller` asks. The statements that write check
    /// that `caller` is still an administrator who can sign in.
    pub async fn update(&self, caller: Uuid, settings: Settings) -> Result<Settings, LimitsError> {
        settings.check().map_err(LimitsError::Invalid)?;
        let _changing = self.changing.lock().await;
        let mut tx = self.db.begin().await?;
        let values = [
            settings.stream_keep_hours,
            settings.popular_keep_days,
            settings.stream_budget_gb,
            settings.picture_budget_gb,
        ];
        for (key, value) in KEYS.into_iter().zip(values) {
            let changed = sqlx::query(
                "INSERT INTO server_setting (key, value)
                 SELECT ?1, ?2
                 WHERE EXISTS (SELECT 1 FROM account WHERE id = ?3 AND is_admin AND NOT disabled)
                 ON CONFLICT (key) DO UPDATE SET value = excluded.value",
            )
            .bind(key)
            .bind(value.to_string())
            .bind(caller)
            .execute(&mut *tx)
            .await?
            .rows_affected();
            if changed == 0 {
                return Err(LimitsError::Refused(why_not(&mut tx, caller).await?));
            }
        }
        tx.commit().await?;
        *self
            .current
            .write()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = settings;
        tracing::info!(?settings, "the limits on what is cached changed");
        Ok(settings)
    }
}
