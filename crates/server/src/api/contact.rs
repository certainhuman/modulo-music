//! Who outside services are told to contact about the server.
//! Administrators only.

use axum::Json;
use axum::extract::State;
use serde::{Deserialize, Deserializer};

use super::auth::{Admin, refusal};
use super::error::ApiError;
use crate::AppState;
use crate::contact::{ContactError, ContactView};

impl From<ContactError> for ApiError {
    fn from(error: ContactError) -> Self {
        match error {
            ContactError::Invalid(why) => Self::BadRequest(why),
            ContactError::Refused(outcome) => refusal(outcome),
            ContactError::Database(error) => error.into(),
        }
    }
}

pub async fn show(State(state): State<AppState>, _: Admin) -> Result<Json<ContactView>, ApiError> {
    Ok(Json(state.contact.show().await?))
}

#[derive(Debug, Deserialize)]
pub struct Change {
    /// The new contact, or `null` or empty text to clear it, and so use
    /// `MODULO_CONTACT` again. It must be given: a body that leaves it out
    /// is refused rather than taken to clear it.
    #[serde(deserialize_with = "given")]
    contact: Option<String>,
}

/// Reads an `Option` as itself. Given its own way of being read, a field
/// that is missing is an error rather than `None`.
fn given<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Option<String>, D::Error> {
    Option::deserialize(deserializer)
}

pub async fn update(
    State(state): State<AppState>,
    Admin(session): Admin,
    Json(change): Json<Change>,
) -> Result<Json<ContactView>, ApiError> {
    Ok(Json(
        state
            .contact
            .update(session.user.id, change.contact.as_deref())
            .await?,
    ))
}
