//! SQL for accounts and sessions.

use serde::Serialize;
use sqlx::{SqliteConnection, SqlitePool};
use uuid::Uuid;

use super::{CurrentSession, User};
use crate::time::unix_secs;

#[derive(Debug, thiserror::Error)]
pub enum CreateUserError {
    #[error("that username is already taken")]
    UsernameTaken,
    /// Whoever asked is no longer one who may; says how so.
    #[error("only an administrator can add an account")]
    Refused(Outcome),
    #[error(transparent)]
    Database(sqlx::Error),
}

impl From<sqlx::Error> for CreateUserError {
    fn from(error: sqlx::Error) -> Self {
        if is_duplicate(&error) {
            Self::UsernameTaken
        } else {
            Self::Database(error)
        }
    }
}

#[derive(Debug, thiserror::Error)]
pub enum RenameError {
    #[error("that username is already taken")]
    UsernameTaken,
    #[error(transparent)]
    Database(sqlx::Error),
}

impl From<sqlx::Error> for RenameError {
    fn from(error: sqlx::Error) -> Self {
        if is_duplicate(&error) {
            Self::UsernameTaken
        } else {
            Self::Database(error)
        }
    }
}

/// Whether `error` is another account having the username already.
fn is_duplicate(error: &sqlx::Error) -> bool {
    error
        .as_database_error()
        .is_some_and(|database| database.is_unique_violation())
}

pub async fn has_users(db: &SqlitePool) -> sqlx::Result<bool> {
    sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM account)")
        .fetch_one(db)
        .await
}

/// Adds an account without asking who wants it, as for setting a server up
/// in a test. A request adds one with [`create_user_as`].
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
    .bind(unix_secs())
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
    .bind(unix_secs())
    .execute(db)
    .await?
    .rows_affected();
    Ok((created == 1).then(|| User {
        id,
        username: username.to_owned(),
        is_admin: true,
    }))
}

/// The columns of a [`User`].
#[derive(Debug, Serialize, sqlx::FromRow)]
struct UserColumns {
    id: Uuid,
    username: String,
    is_admin: bool,
}

/// An account as administrators see it: whose it is and whether it is in
/// use, and nothing of what it plays or keeps.
#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct Account {
    #[serde(flatten)]
    #[sqlx(flatten)]
    user: UserColumns,
    disabled: bool,
    /// Unix seconds.
    created_at: i64,
    /// When one of the devices signed in to it last asked the server for
    /// something, to within [`TOUCH_INTERVAL_SECONDS`]. `None` while no
    /// device is signed in to it.
    last_seen_at: Option<i64>,
    /// How many devices are signed in to it.
    devices: i64,
}

/// Every account, by username, or with `only`, that one.
async fn accounts(db: &SqlitePool, only: Option<Uuid>) -> sqlx::Result<Vec<Account>> {
    sqlx::query_as(
        "SELECT a.id, a.username, a.is_admin, a.disabled, a.created_at,
                MAX(s.last_used_at) AS last_seen_at, COUNT(s.id) AS devices
         FROM account a LEFT JOIN session s ON s.account_id = a.id
         WHERE ?1 IS NULL OR a.id = ?1
         GROUP BY a.id
         ORDER BY a.username, a.id",
    )
    .bind(only)
    .fetch_all(db)
    .await
}

pub async fn list_accounts(db: &SqlitePool) -> sqlx::Result<Vec<Account>> {
    accounts(db, None).await
}

pub async fn find_account(db: &SqlitePool, id: Uuid) -> sqlx::Result<Option<Account>> {
    Ok(accounts(db, Some(id)).await?.pop())
}

/// What signing in needs to know of an account.
pub struct ForSignIn {
    pub user: User,
    pub password_hash: String,
    pub disabled: bool,
}

/// The account with this username, with its stored password hash.
pub async fn find_for_sign_in(db: &SqlitePool, username: &str) -> sqlx::Result<Option<ForSignIn>> {
    let row: Option<(Uuid, String, bool, String, bool)> = sqlx::query_as(
        "SELECT id, username, is_admin, password_hash, disabled FROM account WHERE username = ?",
    )
    .bind(username)
    .fetch_optional(db)
    .await?;
    Ok(row.map(
        |(id, username, is_admin, password_hash, disabled)| ForSignIn {
            user: User {
                id,
                username,
                is_admin,
            },
            password_hash,
            disabled,
        },
    ))
}

pub async fn password_hash(db: &SqlitePool, user_id: Uuid) -> sqlx::Result<Option<String>> {
    sqlx::query_scalar("SELECT password_hash FROM account WHERE id = ?")
        .bind(user_id)
        .fetch_optional(db)
        .await
}

/// Replaces a password, if it is still the one whose hash is `current`, and
/// signs the account out everywhere except `keep_session`, so a stolen
/// session does not survive a password change. Returns whether it did: not
/// if an administrator reset it meanwhile.
pub async fn set_password(
    db: &SqlitePool,
    user_id: Uuid,
    current: &str,
    password_hash: &str,
    keep_session: Uuid,
) -> sqlx::Result<bool> {
    let mut tx = db.begin().await?;
    let changed = sqlx::query(
        "UPDATE account SET password_hash = ? WHERE id = ? AND password_hash = ? AND NOT disabled",
    )
    .bind(password_hash)
    .bind(user_id)
    .bind(current)
    .execute(&mut *tx)
    .await?
    .rows_affected();
    if changed == 0 {
        return Ok(false);
    }
    sqlx::query("DELETE FROM session WHERE account_id = ? AND id <> ?")
        .bind(user_id)
        .bind(keep_session)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(true)
}

// What an administrator does to accounts, adding one among it, happens in
// one statement with the check that the one asking is, at that moment, an
// administrator who can sign in, and, for a change, is not that account.
// The check made as the request arrived is not enough: of two
// administrators deleting each other at once, both would pass it and the
// server would be left with none, and one just removed could finish making
// themselves another account. So there is always an administrator: whoever
// made the last change. Changes to the sources of audio have the same
// check (`SourceManager`), as a source's address is where its key is sent.

/// What became of an administrator's change to another account.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Outcome {
    Done,
    /// The one asking has been deleted or disabled meanwhile.
    CallerGone,
    /// The one asking is no longer an administrator.
    CallerNotAdmin,
    NoSuchAccount,
}

/// Why a change of `caller`'s changed nothing.
pub(crate) async fn why_not(conn: &mut SqliteConnection, caller: Uuid) -> sqlx::Result<Outcome> {
    let found: Option<(bool, bool)> =
        sqlx::query_as("SELECT is_admin, disabled FROM account WHERE id = ?")
            .bind(caller)
            .fetch_optional(conn)
            .await?;
    Ok(match found {
        None | Some((_, true)) => Outcome::CallerGone,
        Some((false, false)) => Outcome::CallerNotAdmin,
        Some((true, false)) => Outcome::NoSuchAccount,
    })
}

/// Adds an account, as `caller` asks. Hashing its password takes long
/// enough for `caller` to have been removed meanwhile, who could otherwise
/// make themselves a new administrator's account and so undo that.
pub async fn create_user_as(
    db: &SqlitePool,
    caller: Uuid,
    username: &str,
    password_hash: &str,
    is_admin: bool,
) -> Result<User, CreateUserError> {
    let id = Uuid::now_v7();
    let mut tx = db.begin().await?;
    let created = sqlx::query(
        "INSERT INTO account (id, username, password_hash, is_admin, created_at)
         SELECT ?1, ?2, ?3, ?4, ?5
         WHERE EXISTS (SELECT 1 FROM account WHERE id = ?6 AND is_admin AND NOT disabled)",
    )
    .bind(id)
    .bind(username)
    .bind(password_hash)
    .bind(is_admin)
    .bind(unix_secs())
    .bind(caller)
    .execute(&mut *tx)
    .await?
    .rows_affected();
    if created == 0 {
        return Err(CreateUserError::Refused(why_not(&mut tx, caller).await?));
    }
    tx.commit().await?;
    Ok(User {
        id,
        username: username.to_owned(),
        is_admin,
    })
}

/// Deletes `target` and, with it, its sessions, as `caller` asks.
pub async fn delete_user(db: &SqlitePool, caller: Uuid, target: Uuid) -> sqlx::Result<Outcome> {
    let mut tx = db.begin().await?;
    let deleted = sqlx::query(
        "DELETE FROM account
         WHERE id = ?1 AND id <> ?2
           AND EXISTS (SELECT 1 FROM account WHERE id = ?2 AND is_admin AND NOT disabled)",
    )
    .bind(target)
    .bind(caller)
    .execute(&mut *tx)
    .await?
    .rows_affected();
    if deleted == 0 {
        return why_not(&mut tx, caller).await;
    }
    tx.commit().await?;
    Ok(Outcome::Done)
}

/// Changes whether `target` is an administrator and whether it is disabled,
/// as `caller` asks; `None` leaves either as it is. Disabling signs it out
/// everywhere and takes back its share links.
pub async fn change_account(
    db: &SqlitePool,
    caller: Uuid,
    target: Uuid,
    is_admin: Option<bool>,
    disabled: Option<bool>,
) -> sqlx::Result<Outcome> {
    let mut tx = db.begin().await?;
    let changed = sqlx::query(
        "UPDATE account
         SET is_admin = COALESCE(?3, is_admin), disabled = COALESCE(?4, disabled)
         WHERE id = ?1 AND id <> ?2
           AND EXISTS (SELECT 1 FROM account WHERE id = ?2 AND is_admin AND NOT disabled)",
    )
    .bind(target)
    .bind(caller)
    .bind(is_admin)
    .bind(disabled)
    .execute(&mut *tx)
    .await?
    .rows_affected();
    if changed == 0 {
        return why_not(&mut tx, caller).await;
    }
    if disabled == Some(true) {
        sqlx::query("DELETE FROM session WHERE account_id = ?")
            .bind(target)
            .execute(&mut *tx)
            .await?;
        // Its share links stop for good, as its sessions do: enabling it
        // again does not bring them back.
        crate::share::forget_account(&mut tx, target).await?;
    }
    tx.commit().await?;
    Ok(Outcome::Done)
}

/// Gives `target` another username, as `caller` asks, who may be `target`.
/// It stays signed in everywhere and keeps all it has, which follow its ID.
pub async fn rename_account(
    db: &SqlitePool,
    caller: Uuid,
    target: Uuid,
    username: &str,
) -> Result<Outcome, RenameError> {
    let mut tx = db.begin().await?;
    let changed = sqlx::query(
        "UPDATE account SET username = ?3
         WHERE id = ?1
           AND EXISTS (SELECT 1 FROM account WHERE id = ?2 AND is_admin AND NOT disabled)",
    )
    .bind(target)
    .bind(caller)
    .bind(username)
    .execute(&mut *tx)
    .await?
    .rows_affected();
    if changed == 0 {
        return Ok(why_not(&mut tx, caller).await?);
    }
    tx.commit().await?;
    Ok(Outcome::Done)
}

/// Gives `target` a new password, as `caller` asks, and signs it out
/// everywhere.
pub async fn reset_password(
    db: &SqlitePool,
    caller: Uuid,
    target: Uuid,
    password_hash: &str,
) -> sqlx::Result<Outcome> {
    let mut tx = db.begin().await?;
    let changed = sqlx::query(
        "UPDATE account SET password_hash = ?3
         WHERE id = ?1 AND id <> ?2
           AND EXISTS (SELECT 1 FROM account WHERE id = ?2 AND is_admin AND NOT disabled)",
    )
    .bind(target)
    .bind(caller)
    .bind(password_hash)
    .execute(&mut *tx)
    .await?
    .rows_affected();
    if changed == 0 {
        return why_not(&mut tx, caller).await;
    }
    sqlx::query("DELETE FROM session WHERE account_id = ?")
        .bind(target)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(Outcome::Done)
}

/// Signs `user_id` in with a token whose hash is `token_hash`, as
/// [`start_session`] does after a password, for tests.
#[cfg(any(test, feature = "test-support"))]
pub async fn create_session(
    db: &SqlitePool,
    user_id: Uuid,
    token_hash: &[u8; 32],
    device_name: &str,
) -> sqlx::Result<Uuid> {
    let id = Uuid::now_v7();
    let now = unix_secs();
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

/// Signs a device in to the account, if its password is still the one whose
/// hash is `checked` and it is not disabled. Returns whether it did. Checking
/// a password takes long enough for an administrator to have reset it or
/// disabled the account meanwhile.
pub async fn start_session(
    db: &SqlitePool,
    user_id: Uuid,
    checked: &str,
    token_hash: &[u8; 32],
    device_name: &str,
) -> sqlx::Result<bool> {
    let now = unix_secs();
    let started = sqlx::query(
        "INSERT INTO session (id, account_id, token_hash, device_name, created_at, last_used_at)
         SELECT ?, id, ?, ?, ?, ?
         FROM account WHERE id = ? AND password_hash = ? AND NOT disabled",
    )
    .bind(Uuid::now_v7())
    .bind(token_hash.as_slice())
    .bind(device_name)
    .bind(now)
    .bind(now)
    .bind(user_id)
    .bind(checked)
    .execute(db)
    .await?
    .rows_affected();
    Ok(started == 1)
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
         WHERE s.token_hash = ? AND NOT a.disabled",
    )
    .bind(token_hash.as_slice())
    .fetch_optional(db)
    .await?;
    let Some((session_id, last_used_at, user_id, username, is_admin)) = row else {
        return Ok(None);
    };

    let now = unix_secs();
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
