//! Password hashing with Argon2id.
//!
//! Hashing is deliberately slow, tens of milliseconds of CPU, so it runs on
//! the blocking thread pool rather than stalling other requests.

use std::sync::OnceLock;

use argon2::Argon2;
use argon2::password_hash::phc::PasswordHash;
use argon2::password_hash::{PasswordHasher, PasswordVerifier};

#[derive(Debug, thiserror::Error)]
#[error("could not hash the password: {0}")]
pub struct HashError(String);

/// Hashes `password` with a fresh random salt, as a PHC string.
pub async fn hash(password: String) -> Result<String, HashError> {
    tokio::task::spawn_blocking(move || hash_blocking(&password))
        .await
        .map_err(|error| HashError(error.to_string()))?
}

fn hash_blocking(password: &str) -> Result<String, HashError> {
    Argon2::default()
        .hash_password(password.as_bytes())
        .map(|hash| hash.to_string())
        .map_err(|error| HashError(error.to_string()))
}

/// Whether `password` is the one `stored_hash` was made from. A stored hash
/// that cannot be parsed matches nothing.
pub async fn verify(password: String, stored_hash: String) -> bool {
    tokio::task::spawn_blocking(move || verify_blocking(&password, &stored_hash))
        .await
        .unwrap_or(false)
}

fn verify_blocking(password: &str, stored_hash: &str) -> bool {
    PasswordHash::new(stored_hash).is_ok_and(|hash| {
        Argon2::default()
            .verify_password(password.as_bytes(), &hash)
            .is_ok()
    })
}

/// Does the work of a verification that fails.
///
/// Used when someone signs in with a username that does not exist. Without
/// it the quick refusal would reveal, by its timing, which usernames do.
pub async fn verify_nothing(password: String) {
    static DECOY: OnceLock<String> = OnceLock::new();
    let _ = tokio::task::spawn_blocking(move || {
        let decoy =
            DECOY.get_or_init(|| hash_blocking("no account has this hash").unwrap_or_default());
        verify_blocking(&password, decoy)
    })
    .await;
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn a_password_verifies_against_its_own_hash_only() {
        let stored = hash("correct horse battery".to_owned()).await.unwrap();

        assert!(stored.starts_with("$argon2id$"));
        assert!(!stored.contains("correct horse"));
        assert!(verify("correct horse battery".to_owned(), stored.clone()).await);
        assert!(!verify("correct horse batterz".to_owned(), stored.clone()).await);
        assert!(!verify(String::new(), stored).await);
    }

    #[tokio::test]
    async fn the_same_password_hashes_differently_each_time() {
        let first = hash("same password".to_owned()).await.unwrap();
        let second = hash("same password".to_owned()).await.unwrap();

        assert_ne!(first, second);
    }

    #[tokio::test]
    async fn a_malformed_stored_hash_matches_nothing() {
        assert!(!verify("anything".to_owned(), "not a hash".to_owned()).await);
        assert!(!verify("anything".to_owned(), String::new()).await);
    }
}
