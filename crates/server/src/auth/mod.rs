//! Accounts, passwords and sign-in sessions.
//!
//! A client signs in with a username and password and receives a bearer
//! token, which it sends with every later request. The server keeps only a
//! hash of the token and an Argon2id hash of the password.

pub mod limit;
pub mod password;
pub mod store;

use std::fmt::Write as _;
use std::time::{SystemTime, UNIX_EPOCH};

use serde::Serialize;
use sha2::{Digest, Sha256};
use uuid::Uuid;

pub const MIN_PASSWORD_LENGTH: usize = 8;
/// Hashing cost grows with length, so absurdly long passwords are refused
/// rather than hashed.
pub const MAX_PASSWORD_LENGTH: usize = 1024;
pub const MAX_USERNAME_LENGTH: usize = 64;
pub const MAX_DEVICE_NAME_LENGTH: usize = 100;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct User {
    pub id: Uuid,
    pub username: String,
    pub is_admin: bool,
}

/// The session a request was made under.
#[derive(Debug, Clone)]
pub struct CurrentSession {
    pub id: Uuid,
    pub user: User,
}

/// A freshly made bearer token and the hash to store for it.
pub struct NewToken {
    /// Given to the client once and never stored.
    pub token: String,
    pub hash: [u8; 32],
}

/// Makes a token from 256 bits of operating-system randomness.
pub fn new_token() -> Result<NewToken, getrandom::Error> {
    let mut bytes = [0u8; 32];
    getrandom::fill(&mut bytes)?;
    let mut token = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        let _ = write!(token, "{byte:02x}");
    }
    let hash = hash_token(&token);
    Ok(NewToken { token, hash })
}

/// The form in which a token is stored and looked up.
///
/// A fast hash is enough here, unlike for passwords: tokens are long and
/// random, so they cannot be guessed from their hash.
pub fn hash_token(token: &str) -> [u8; 32] {
    Sha256::digest(token.as_bytes()).into()
}

/// Checks a username and returns it trimmed.
pub fn validate_username(username: &str) -> Result<&str, String> {
    let username = username.trim();
    if username.is_empty() {
        return Err("the username must not be empty".to_owned());
    }
    if username.chars().count() > MAX_USERNAME_LENGTH {
        return Err(format!(
            "the username must be at most {MAX_USERNAME_LENGTH} characters"
        ));
    }
    if username.chars().any(char::is_control) {
        return Err("the username must not contain control characters".to_owned());
    }
    Ok(username)
}

pub fn validate_password(password: &str) -> Result<(), String> {
    let length = password.chars().count();
    if length < MIN_PASSWORD_LENGTH {
        return Err(format!(
            "the password must be at least {MIN_PASSWORD_LENGTH} characters"
        ));
    }
    if password.len() > MAX_PASSWORD_LENGTH {
        return Err(format!(
            "the password must be at most {MAX_PASSWORD_LENGTH} bytes"
        ));
    }
    Ok(())
}

/// Tidies the name a client gives its device, falling back to a placeholder.
pub fn device_name(given: Option<&str>) -> String {
    let name: String = given
        .unwrap_or_default()
        .trim()
        .chars()
        .filter(|character| !character.is_control())
        .take(MAX_DEVICE_NAME_LENGTH)
        .collect();
    if name.is_empty() {
        "Unknown device".to_owned()
    } else {
        name
    }
}

pub(crate) fn unix_now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|since| i64::try_from(since.as_secs()).unwrap_or(i64::MAX))
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tokens_are_long_random_and_hash_consistently() {
        let first = new_token().unwrap();
        let second = new_token().unwrap();

        assert_eq!(first.token.len(), 64);
        assert!(first.token.chars().all(|c| c.is_ascii_hexdigit()));
        assert_ne!(first.token, second.token);
        assert_eq!(first.hash, hash_token(&first.token));
        assert_ne!(first.hash, second.hash);
    }

    #[test]
    fn usernames_are_trimmed_and_bounded() {
        assert_eq!(validate_username("  sam  "), Ok("sam"));
        assert!(validate_username("   ").is_err());
        assert!(validate_username(&"x".repeat(MAX_USERNAME_LENGTH + 1)).is_err());
        assert!(validate_username("sam\nadmin").is_err());
        assert!(validate_username(&"é".repeat(MAX_USERNAME_LENGTH)).is_ok());
    }

    #[test]
    fn passwords_have_a_minimum_and_a_maximum_length() {
        assert!(validate_password("1234567").is_err());
        assert!(validate_password("12345678").is_ok());
        assert!(validate_password(&"x".repeat(MAX_PASSWORD_LENGTH)).is_ok());
        assert!(validate_password(&"x".repeat(MAX_PASSWORD_LENGTH + 1)).is_err());
    }

    #[test]
    fn device_names_are_cleaned_up() {
        assert_eq!(device_name(Some("  Kitchen tablet ")), "Kitchen tablet");
        assert_eq!(device_name(Some("")), "Unknown device");
        assert_eq!(device_name(None), "Unknown device");
        assert_eq!(device_name(Some("a\u{7}b")), "ab");
        let long = device_name(Some(&"x".repeat(500)));
        assert_eq!(long.len(), MAX_DEVICE_NAME_LENGTH);
    }
}
