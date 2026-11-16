//! SQL for accounts and sessions.

use sqlx::SqlitePool;
use uuid::Uuid;

use super::{CurrentSession, User, unix_now};

#[derive(Debug, thiserror::Error)]
pub enum CreateUserError {
    #[error("that username is already taken")]
    UsernameTaken,
    #[error(transparent)]
    Database(sqlx::Error),
}

impl From<sqlx::Error> for CreateUserError {
    fn from(error: sqlx::Error) -> Self {
        let duplicate = error
            .as_database_error()
            .is_some_and(|database| database.is_unique_violation());
        if duplicate {
            Self::UsernameTaken
        } else {
            Self::Database(error)
        }
    }
}

pub async fn has_users(db: &SqlitePool) -> sqlx::Result<bool> {
    sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM account)")
        .fetch_one(db)
        .await
}

pub async fn create_user(
    db: &SqlitePool,
    username: &str,
    password_hash: &str,
    is_admin: bool,
) -> Result<User, CreateUserError> {
    let id = Uuid::now_v7();
    sqlx::query(
        "INSERT INTO account (id, username, password_hash, is_admin, created_at)
         VALUES (?, ?, ?, ?, ?)",
    )
    .bind(id)
    .bind(username)
    .bind(password_hash)
    .bind(is_admin)
    .bind(unix_now())
    .execute(db)
    .await?;
    Ok(User {
        id,
        username: username.to_owned(),
        is_admin,
    })
}

/// Creates the very first account, as an administrator. Returns `None`, and
/// creates nothing, if any account already exists.
///
/// The check and the insert are one statement, so two people racing through
/// first-time setup cannot both become the administrator.
pub async fn create_first_user(
    db: &SqlitePool,
    username: &str,
    password_hash: &str,
) -> sqlx::Result<Option<User>> {
    let id = Uuid::now_v7();
    let created = sqlx::query(
        "INSERT INTO account (id, username, password_hash, is_admin, created_at)
         SELECT ?, ?, ?, 1, ?
         WHERE NOT EXISTS (SELECT 1 FROM account)",
    )
    .bind(id)
    .bind(username)
    .bind(password_hash)
    .bind(unix_now())
    .execute(db)
    .await?
    .rows_affected();
    Ok((created == 1).then(|| User {
        id,
        username: username.to_owned(),
        is_admin: true,
    }))
}

#[derive(sqlx::FromRow)]
struct UserRow {
    id: Uuid,
    username: String,
    is_admin: bool,
}

impl From<UserRow> for User {
    fn from(row: UserRow) -> Self {
        Self {
            id: row.id,
            username: row.username,
            is_admin: row.is_admin,
        }
    }
}

pub async fn list_users(db: &SqlitePool) -> sqlx::Result<Vec<User>> {
    let rows: Vec<UserRow> =
        sqlx::query_as("SELECT id, username, is_admin FROM account ORDER BY username, id")
            .fetch_all(db)
            .await?;
    Ok(rows.into_iter().map(User::from).collect())
}

/// The account with this username, with its stored password hash.
pub async fn find_for_sign_in(
    db: &SqlitePool,
    username: &str,
) -> sqlx::Result<Option<(User, String)>> {
    let row: Option<(Uuid, String, bool, String)> = sqlx::query_as(
        "SELECT id, username, is_admin, password_hash FROM account WHERE username = ?",
    )
    .bind(username)
    .fetch_optional(db)
    .await?;
    Ok(row.map(|(id, username, is_admin, password_hash)| {
        (
            User {
                id,
                username,
                is_admin,
            },
            password_hash,
        )
    }))
}

pub async fn password_hash(db: &SqlitePool, user_id: Uuid) -> sqlx::Result<Option<String>> {
    sqlx::query_scalar("SELECT password_hash FROM account WHERE id = ?")
        .bind(user_id)
        .fetch_optional(db)
        .await
}

/// Replaces a password and signs the account out everywhere except
/// `keep_session`, so a stolen session does not survive a password change.
pub async fn set_password(
    db: &SqlitePool,
    user_id: Uuid,
    password_hash: &str,
    keep_session: Uuid,
) -> sqlx::Result<()> {
    let mut tx = db.begin().await?;
    sqlx::query("UPDATE account SET password_hash = ? WHERE id = ?")
        .bind(password_hash)
        .bind(user_id)
        .execute(&mut *tx)
        .await?;
    sqlx::query("DELETE FROM session WHERE account_id = ? AND id <> ?")
        .bind(user_id)
        .bind(keep_session)
        .execute(&mut *tx)
        .await?;
    tx.commit().await
}

/// Deletes an account and, with it, its sessions. Returns whether it existed.
pub async fn delete_user(db: &SqlitePool, user_id: Uuid) -> sqlx::Result<bool> {
    let deleted = sqlx::query("DELETE FROM account WHERE id = ?")
        .bind(user_id)
        .execute(db)
        .await?
        .rows_affected();
    Ok(deleted == 1)
}

pub async fn create_session(
    db: &SqlitePool,
    user_id: Uuid,
    token_hash: &[u8; 32],
    device_name: &str,
) -> sqlx::Result<Uuid> {
    let id = Uuid::now_v7();
    let now = unix_now();
    sqlx::query(
        "INSERT INTO session (id, account_id, token_hash, device_name, created_at, last_used_at)
         VALUES (?, ?, ?, ?, ?, ?)",
    )
    .bind(id)
    .bind(user_id)
    .bind(token_hash.as_slice())
    .bind(device_name)
    .bind(now)
    .bind(now)
    .execute(db)
    .await?;
    Ok(id)
}

/// How stale `last_used_at` may get before it is refreshed. Refreshing on
/// every request would turn every read into a database write.
const TOUCH_INTERVAL_SECONDS: i64 = 300;

/// The session a token belongs to, if it is still signed in. Also keeps the
/// session's "last used" time roughly current.
pub async fn find_session(
    db: &SqlitePool,
    token_hash: &[u8; 32],
) -> sqlx::Result<Option<CurrentSession>> {
    let row: Option<(Uuid, i64, Uuid, String, bool)> = sqlx::query_as(
        "SELECT s.id, s.last_used_at, a.id, a.username, a.is_admin
         FROM session s
         JOIN account a ON a.id = s.account_id
         WHERE s.token_hash = ?",
    )
    .bind(token_hash.as_slice())
    .fetch_optional(db)
    .await?;
    let Some((session_id, last_used_at, user_id, username, is_admin)) = row else {
        return Ok(None);
    };

    let now = unix_now();
    if now - last_used_at >= TOUCH_INTERVAL_SECONDS {
        sqlx::query("UPDATE session SET last_used_at = ? WHERE id = ?")
            .bind(now)
            .bind(session_id)
            .execute(db)
            .await?;
    }
    Ok(Some(CurrentSession {
        id: session_id,
        user: User {
            id: user_id,
            username,
            is_admin,
        },
    }))
}

pub async fn delete_session(db: &SqlitePool, session_id: Uuid) -> sqlx::Result<()> {
    sqlx::query("DELETE FROM session WHERE id = ?")
        .bind(session_id)
        .execute(db)
        .await?;
    Ok(())
}
