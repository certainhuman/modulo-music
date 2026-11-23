//! Who to contact about this server: a web or email address sent, in the
//! User-Agent, to the services the server asks for metadata, pictures and
//! lyrics (MusicBrainz, the Cover Art Archive, Wikidata, Wikimedia Commons,
//! Wikipedia, ListenBrainz and LRCLIB). They ask every client for one, so
//! that they can reach whoever runs a server that misbehaves rather than
//! block it, and MusicBrainz may slow down clients that name none.
//!
//! An administrator sets it on the Administration page. Where they have
//! not, `MODULO_CONTACT` is used. A change is sent from the next request
//! on, without restarting the server.

use std::sync::{Arc, RwLock};

use reqwest::header::HeaderValue;
use serde::Serialize;
use sqlx::SqlitePool;
use tokio::sync::Mutex;
use uuid::Uuid;

use crate::auth::store::{Outcome, why_not};

/// The longest contact taken, in characters.
pub const MAX_LENGTH: usize = 200;

/// How the server names itself to other services.
const NAME: &str = concat!("modulo-server/", env!("CARGO_PKG_VERSION"));

/// The key of the contact in `server_setting`.
const KEY: &str = "contact";

/// The User-Agent that names the server and `contact`.
pub fn user_agent_for(contact: Option<&str>) -> String {
    match contact {
        Some(contact) => format!("{NAME} ( {contact} )"),
        None => NAME.to_owned(),
    }
}

/// Checks a contact and returns it trimmed: `None` when it is empty. Why it
/// is refused is said to follow "it" or the contact's name.
pub fn tidy(text: &str) -> Result<Option<String>, String> {
    let text = text.trim();
    if text.is_empty() {
        return Ok(None);
    }
    if text.chars().any(char::is_control) {
        return Err("cannot hold control characters".to_owned());
    }
    if text.chars().count() > MAX_LENGTH {
        return Err(format!("is longer than {MAX_LENGTH} characters"));
    }
    Ok(Some(text.to_owned()))
}

/// The User-Agent sent to outside services. Clones share one, so a new
/// contact reaches every client that has one at once.
#[derive(Debug, Clone)]
pub struct UserAgent(Arc<RwLock<HeaderValue>>);

impl UserAgent {
    pub fn new(contact: Option<&str>) -> Self {
        Self(Arc::new(RwLock::new(header_for(contact))))
    }

    /// The header to send with a request.
    pub fn header(&self) -> HeaderValue {
        self.0
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone()
    }

    fn set(&self, contact: Option<&str>) {
        *self
            .0
            .write()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = header_for(contact);
    }
}

impl From<&'static str> for UserAgent {
    /// One that never changes, as tests use.
    fn from(value: &'static str) -> Self {
        Self(Arc::new(RwLock::new(HeaderValue::from_static(value))))
    }
}

/// A contact that has been through [`tidy`] always makes a header: text
/// other than control characters may be sent, as UTF-8.
fn header_for(contact: Option<&str>) -> HeaderValue {
    HeaderValue::from_bytes(user_agent_for(contact).as_bytes()).unwrap_or_else(|_| {
        tracing::warn!("the contact cannot be sent in a User-Agent, so none is");
        HeaderValue::from_static(NAME)
    })
}

/// Where the contact in use was set.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum ContactFrom {
    /// On the Administration page.
    Administration,
    /// With `MODULO_CONTACT`.
    Environment,
}

/// The contact as the API shows it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ContactView {
    /// What the Administration page has set, if anything.
    pub value: Option<String>,
    /// What `MODULO_CONTACT` says, if it is set.
    pub environment: Option<String>,
    /// The contact sent, if any: [`Self::value`] when it is set, and
    /// [`Self::environment`] otherwise.
    pub in_use: Option<String>,
    pub from: Option<ContactFrom>,
    /// The whole User-Agent sent.
    pub user_agent: String,
}

#[derive(Debug, thiserror::Error)]
pub enum ContactError {
    #[error("{0}")]
    Invalid(String),
    /// The one asking may no longer change it.
    #[error("the change was refused")]
    Refused(Outcome),
    #[error(transparent)]
    Database(#[from] sqlx::Error),
}

/// Keeps the contact, and the User-Agent that carries it, in step.
pub struct Contact {
    db: SqlitePool,
    /// `MODULO_CONTACT`.
    environment: Option<String>,
    user_agent: UserAgent,
    /// One change at a time, so the User-Agent ends up as the last one
    /// written.
    changing: Mutex<()>,
}

impl Contact {
    /// Reads the contact the Administration page set, if any, and falls
    /// back on `environment`, which is `MODULO_CONTACT`.
    pub async fn load(db: SqlitePool, environment: Option<String>) -> sqlx::Result<Self> {
        let contact = Self {
            db,
            environment,
            user_agent: UserAgent::new(None),
            changing: Mutex::new(()),
        };
        let stored = contact.stored().await?;
        contact.user_agent.set(contact.in_use(&stored));
        Ok(contact)
    }

    /// The User-Agent to give every client that asks outside services, so
    /// that each follows changes.
    pub fn user_agent(&self) -> UserAgent {
        self.user_agent.clone()
    }

    async fn stored(&self) -> sqlx::Result<Option<String>> {
        let value: Option<String> =
            sqlx::query_scalar("SELECT value FROM server_setting WHERE key = ?")
                .bind(KEY)
                .fetch_optional(&self.db)
                .await?;
        Ok(value.filter(|value| !value.is_empty()))
    }

    fn in_use<'a>(&'a self, stored: &'a Option<String>) -> Option<&'a str> {
        stored.as_deref().or(self.environment.as_deref())
    }

    fn view(&self, stored: Option<String>) -> ContactView {
        let in_use = self.in_use(&stored).map(str::to_owned);
        let from = match (&stored, &in_use) {
            (Some(_), _) => Some(ContactFrom::Administration),
            (None, Some(_)) => Some(ContactFrom::Environment),
            (None, None) => None,
        };
        ContactView {
            user_agent: user_agent_for(in_use.as_deref()),
            value: stored,
            environment: self.environment.clone(),
            in_use,
            from,
        }
    }

    pub async fn show(&self) -> sqlx::Result<ContactView> {
        Ok(self.view(self.stored().await?))
    }

    /// Sets the contact as `caller` asks: `None` or empty text clears it,
    /// and `MODULO_CONTACT` is used again.
    ///
    /// The statement that writes checks that `caller` is still an
    /// administrator who can sign in: they were let in before the request's
    /// body arrived, and the contact goes out to other services in the
    /// server's name.
    pub async fn update(
        &self,
        caller: Uuid,
        contact: Option<&str>,
    ) -> Result<ContactView, ContactError> {
        let contact = match contact {
            Some(text) => {
                tidy(text).map_err(|why| ContactError::Invalid(format!("the contact {why}")))?
            }
            None => None,
        };
        let _changing = self.changing.lock().await;
        let mut tx = self.db.begin().await?;
        // Cleared, it is kept empty: written all the same, so that the same
        // statement says whether the caller may.
        let changed = sqlx::query(
            "INSERT INTO server_setting (key, value)
             SELECT ?1, ?2
             WHERE EXISTS (SELECT 1 FROM account WHERE id = ?3 AND is_admin AND NOT disabled)
             ON CONFLICT (key) DO UPDATE SET value = excluded.value",
        )
        .bind(KEY)
        .bind(contact.as_deref().unwrap_or_default())
        .bind(caller)
        .execute(&mut *tx)
        .await?
        .rows_affected();
        if changed == 0 {
            return Err(ContactError::Refused(why_not(&mut tx, caller).await?));
        }
        tx.commit().await?;
        self.user_agent.set(self.in_use(&contact));
        if let Some(in_use) = self.in_use(&contact) {
            tracing::info!(contact = in_use, "outside services are told to contact");
        } else {
            tracing::info!("outside services are told of no contact");
        }
        Ok(self.view(contact))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_user_agent_names_the_contact_when_there_is_one() {
        let version = env!("CARGO_PKG_VERSION");
        assert_eq!(user_agent_for(None), format!("modulo-server/{version}"));
        assert_eq!(
            user_agent_for(Some("https://example.org/modulo")),
            format!("modulo-server/{version} ( https://example.org/modulo )"),
        );
    }

    #[test]
    fn contacts_are_trimmed_and_checked() {
        assert_eq!(
            tidy("  ops@example.org \t"),
            Ok(Some("ops@example.org".to_owned()))
        );
        assert_eq!(tidy("   "), Ok(None));
        assert_eq!(
            tidy("ops@example.org\r\nX-Other: 1"),
            Err("cannot hold control characters".to_owned())
        );
        assert!(tidy(&"a".repeat(MAX_LENGTH)).is_ok());
        assert_eq!(
            tidy(&"a".repeat(MAX_LENGTH + 1)),
            Err(format!("is longer than {MAX_LENGTH} characters"))
        );
    }

    #[test]
    fn a_change_reaches_every_clone_of_the_user_agent() {
        let first = UserAgent::new(None);
        let second = first.clone();
        first.set(Some("José <ops@example.org>"));
        assert_eq!(
            second.header().as_bytes(),
            user_agent_for(Some("José <ops@example.org>")).as_bytes()
        );
    }
}
