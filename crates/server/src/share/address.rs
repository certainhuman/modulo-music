//! The address the world reaches the server at, such as
//! `https://music.example.org`, which share links and what other sites are
//! told of them are made with. The server cannot know it by itself: behind a
//! tunnel or a reverse proxy it is reached at an address it never sees.
//!
//! An administrator sets it on the Administration page; where they have not,
//! `MODULO_PUBLIC_URL` is used, and failing that, the address each request
//! was made to.

use std::sync::RwLock;

use serde::Serialize;
use sqlx::SqlitePool;
use tokio::sync::Mutex;
use uuid::Uuid;

use crate::auth::store::{Outcome, why_not};

/// The key of the address in `server_setting`.
const KEY: &str = "public_url";
/// The longest address taken, in characters.
const MAX_LENGTH: usize = 200;

/// Checks an address and returns it as an origin, without a trailing slash:
/// `None` when it is empty. Why it is refused is said to follow "it".
pub fn tidy(text: &str) -> Result<Option<String>, String> {
    let text = text.trim();
    if text.is_empty() {
        return Ok(None);
    }
    if text.len() > MAX_LENGTH {
        return Err(format!("is longer than {MAX_LENGTH} characters"));
    }
    let url = reqwest::Url::parse(text).map_err(|_| "is not a web address".to_owned())?;
    if !matches!(url.scheme(), "http" | "https") {
        return Err("does not start with https:// or http://".to_owned());
    }
    if url.host_str().is_none_or(str::is_empty) {
        return Err("has no host name".to_owned());
    }
    if !url.username().is_empty() || url.password().is_some() {
        return Err("has a user name or password in it".to_owned());
    }
    if url.path() != "/" || url.query().is_some() || url.fragment().is_some() {
        return Err("has more than a host name: the server is reached at its root".to_owned());
    }
    Ok(Some(url.origin().ascii_serialization()))
}

/// Where the address in use was set.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum AddressFrom {
    Administration,
    Environment,
}

/// The address as the API shows it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct AddressView {
    /// What the Administration page has set, if anything.
    pub value: Option<String>,
    /// What `MODULO_PUBLIC_URL` says, if it is set.
    pub environment: Option<String>,
    pub in_use: Option<String>,
    pub from: Option<AddressFrom>,
}

#[derive(Debug, thiserror::Error)]
pub enum AddressError {
    #[error("{0}")]
    Invalid(String),
    #[error("the change was refused")]
    Refused(Outcome),
    #[error(transparent)]
    Database(#[from] sqlx::Error),
}

/// Keeps the address, as set where it is set.
pub struct PublicAddress {
    db: SqlitePool,
    environment: Option<String>,
    stored: RwLock<Option<String>>,
    changing: Mutex<()>,
}

impl PublicAddress {
    /// Reads the address the Administration page set, if any, and falls
    /// back on `environment`, which is `MODULO_PUBLIC_URL` as [`tidy`] made
    /// it.
    pub async fn load(db: SqlitePool, environment: Option<String>) -> sqlx::Result<Self> {
        let stored: Option<String> =
            sqlx::query_scalar("SELECT value FROM server_setting WHERE key = ?")
                .bind(KEY)
                .fetch_optional(&db)
                .await?;
        Ok(Self {
            db,
            environment,
            stored: RwLock::new(stored.filter(|value| !value.is_empty())),
            changing: Mutex::new(()),
        })
    }

    /// The address in use, if one is set anywhere.
    pub fn get(&self) -> Option<String> {
        self.stored
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone()
            .or_else(|| self.environment.clone())
    }

    pub fn show(&self) -> AddressView {
        let stored = self
            .stored
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone();
        let from = match (&stored, &self.environment) {
            (Some(_), _) => Some(AddressFrom::Administration),
            (None, Some(_)) => Some(AddressFrom::Environment),
            (None, None) => None,
        };
        AddressView {
            in_use: stored.clone().or_else(|| self.environment.clone()),
            value: stored,
            environment: self.environment.clone(),
            from,
        }
    }

    /// Sets the address as `caller`, who must still be an administrator,
    /// asks: `None` or empty text clears it, and `MODULO_PUBLIC_URL` is used
    /// again.
    pub async fn update(
        &self,
        caller: Uuid,
        address: Option<&str>,
    ) -> Result<AddressView, AddressError> {
        let address = match address {
            Some(text) => tidy(text)
                .map_err(|why| AddressError::Invalid(format!("the public address {why}")))?,
            None => None,
        };
        let _changing = self.changing.lock().await;
        let mut tx = self.db.begin().await?;
        let changed = sqlx::query(
            "INSERT INTO server_setting (key, value)
             SELECT ?1, ?2
             WHERE EXISTS (SELECT 1 FROM account WHERE id = ?3 AND is_admin AND NOT disabled)
             ON CONFLICT (key) DO UPDATE SET value = excluded.value",
        )
        .bind(KEY)
        .bind(address.as_deref().unwrap_or_default())
        .bind(caller)
        .execute(&mut *tx)
        .await?
        .rows_affected();
        if changed == 0 {
            return Err(AddressError::Refused(why_not(&mut tx, caller).await?));
        }
        tx.commit().await?;
        *self
            .stored
            .write()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = address;
        Ok(self.show())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses_become_origins() {
        assert_eq!(tidy("  ").unwrap(), None);
        assert_eq!(
            tidy("https://Music.Example.org/").unwrap().as_deref(),
            Some("https://music.example.org")
        );
        assert_eq!(
            tidy("http://10.0.0.5:4650").unwrap().as_deref(),
            Some("http://10.0.0.5:4650")
        );
    }

    #[test]
    fn anything_but_an_origin_is_refused() {
        for bad in [
            "music.example.org",
            "ftp://music.example.org",
            "https://music.example.org/modulo",
            "https://music.example.org/?a=b",
            "https://user:pass@music.example.org",
            "javascript:alert(1)",
        ] {
            assert!(tidy(bad).is_err(), "{bad} was taken");
        }
    }
}
