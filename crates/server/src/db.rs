//! Opening the server's SQLite database and bringing its schema up to
//! date, and the server's own settings kept in it.

use std::path::Path;
use std::time::{Duration, Instant};

use sqlx::migrate::Migrator;
use sqlx::sqlite::{SqliteConnectOptions, SqliteJournalMode, SqlitePoolOptions};
use sqlx::{SqliteConnection, SqlitePool};
use uuid::Uuid;

static MIGRATOR: Migrator = sqlx::migrate!();

#[derive(Debug, thiserror::Error)]
pub enum DbError {
    #[error("could not open the database: {0}")]
    Open(#[from] sqlx::Error),
    #[error("could not migrate the database: {0}")]
    Migrate(#[from] sqlx::migrate::MigrateError),
}

/// How long opening the database is tried for before giving up, a try at a
/// time. A disk busy writing other things, as after a large copy, can hold
/// up the first write for longer than a try's 30 seconds. Only opening is given longer: once open, a request that cannot
/// have a connection in 30 seconds still fails.
const OPENING_TIME: Duration = Duration::from_secs(120);

/// How long to wait between tries: finding the database locked is said at
/// once.
const OPENING_PAUSE: Duration = Duration::from_millis(500);

/// Opens the database at `path`, creating it if needed, and applies any
/// pending migrations.
pub async fn open(path: &Path) -> Result<SqlitePool, DbError> {
    let options = SqliteConnectOptions::new()
        .filename(path)
        .create_if_missing(true)
        .journal_mode(SqliteJournalMode::Wal)
        .foreign_keys(true);
    let started = Instant::now();
    let mut tries = 1;
    let pool = loop {
        match SqlitePoolOptions::new().connect_with(options.clone()).await {
            Ok(pool) => break pool,
            Err(error) if slow_to_open(&error) && started.elapsed() < OPENING_TIME => {
                tracing::warn!(
                    path = %path.display(),
                    tries,
                    %error,
                    "the database is slow to open, as on a busy disk; trying again"
                );
                tries += 1;
                tokio::time::sleep(OPENING_PAUSE).await;
            }
            Err(error) => return Err(error.into()),
        }
    };
    MIGRATOR.run(&pool).await?;
    Ok(pool)
}

/// Whether a try at opening the database failed only for being slow: it
/// timed out, or found the database locked. A try that timed out goes on
/// in the background, holding a lock while it waits on the disk, and
/// turning a new database's journal to WAL cannot wait for a lock, so the
/// next try finds it locked at once until that one is done.
fn slow_to_open(error: &sqlx::Error) -> bool {
    matches!(error, sqlx::Error::PoolTimedOut) || is_busy(error)
}

/// Whether SQLite could not obtain a lock, including extended SQLITE_BUSY
/// codes that have the same low byte.
pub(crate) fn is_busy(error: &sqlx::Error) -> bool {
    let sqlx::Error::Database(error) = error else {
        return false;
    };
    error
        .code()
        .and_then(|code| code.parse::<i32>().ok())
        .is_some_and(|code| code & 0xff == 5)
}

/// Opens a private in-memory database with the full schema, for tests.
pub async fn open_in_memory() -> Result<SqlitePool, DbError> {
    let options = SqliteConnectOptions::new()
        .in_memory(true)
        .foreign_keys(true);
    // Every connection to an in-memory database gets its own empty database,
    // so the pool must hold exactly one and never recycle it.
    let pool = SqlitePoolOptions::new()
        .min_connections(1)
        .max_connections(1)
        .idle_timeout(None)
        .max_lifetime(None)
        .connect_with(options)
        .await?;
    MIGRATOR.run(&pool).await?;
    Ok(pool)
}

/// One of the server's own settings, as the Administration page last set
/// it, if it ever did.
pub(crate) async fn server_setting(db: &SqlitePool, key: &str) -> sqlx::Result<Option<String>> {
    sqlx::query_scalar("SELECT value FROM server_setting WHERE key = ?")
        .bind(key)
        .fetch_optional(db)
        .await
}

/// Sets one of the server's own settings, if `caller` is an administrator
/// whose account is still enabled: whether they were, and so whether it is
/// set.
pub(crate) async fn set_server_setting_as(
    conn: &mut SqliteConnection,
    caller: Uuid,
    key: &str,
    value: &str,
) -> sqlx::Result<bool> {
    let changed = sqlx::query(
        "INSERT INTO server_setting (key, value)
         SELECT ?1, ?2
         WHERE EXISTS (SELECT 1 FROM account WHERE id = ?3 AND is_admin AND NOT disabled)
         ON CONFLICT (key) DO UPDATE SET value = excluded.value",
    )
    .bind(key)
    .bind(value)
    .bind(caller)
    .execute(conn)
    .await?
    .rows_affected();
    Ok(changed > 0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn a_database_file_is_created_and_can_be_reopened() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("modulo.db");

        let pool = open(&path).await.unwrap();
        sqlx::query("INSERT INTO track (id, title) VALUES (x'01', 'Song')")
            .execute(&pool)
            .await
            .unwrap();
        pool.close().await;

        // Reopening must not fail on, or re-run, migrations already applied.
        let pool = open(&path).await.unwrap();
        let title: String = sqlx::query_scalar("SELECT title FROM track")
            .fetch_one(&pool)
            .await
            .unwrap();
        assert_eq!(title, "Song");
        pool.close().await;
    }

    /// An error from SQLite with the given extended result code.
    #[derive(Debug)]
    struct Sqlite(i32);

    impl std::fmt::Display for Sqlite {
        fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            write!(f, "SQLite error {}", self.0)
        }
    }

    impl std::error::Error for Sqlite {}

    impl sqlx::error::DatabaseError for Sqlite {
        fn message(&self) -> &str {
            "database is locked"
        }

        fn code(&self) -> Option<std::borrow::Cow<'_, str>> {
            Some(self.0.to_string().into())
        }

        fn as_error(&self) -> &(dyn std::error::Error + Send + Sync + 'static) {
            self
        }

        fn as_error_mut(&mut self) -> &mut (dyn std::error::Error + Send + Sync + 'static) {
            self
        }

        fn into_error(self: Box<Self>) -> Box<dyn std::error::Error + Send + Sync + 'static> {
            self
        }

        fn kind(&self) -> sqlx::error::ErrorKind {
            sqlx::error::ErrorKind::Other
        }
    }

    #[test]
    fn a_slow_or_locked_database_is_tried_again_and_nothing_else() {
        let sqlite = |code| sqlx::Error::Database(Box::new(Sqlite(code)));
        // Timed out, as on a busy disk.
        assert!(slow_to_open(&sqlx::Error::PoolTimedOut));
        // Locked, as by a try that timed out and goes on: SQLITE_BUSY, and
        // SQLITE_BUSY_SNAPSHOT, one of its extended codes.
        assert!(slow_to_open(&sqlite(5)));
        assert!(slow_to_open(&sqlite(517)));
        // Anything else is not for waiting out: SQLITE_CANTOPEN, SQLITE_CORRUPT.
        assert!(!slow_to_open(&sqlite(14)));
        assert!(!slow_to_open(&sqlite(11)));
        assert!(!slow_to_open(&sqlx::Error::RowNotFound));
    }

    #[tokio::test]
    async fn foreign_keys_are_enforced() {
        let pool = open_in_memory().await.unwrap();

        let result = sqlx::query(
            "INSERT INTO album_track (album_id, disc, position, track_id)
             VALUES (x'01', 1, 1, x'02')",
        )
        .execute(&pool)
        .await;

        assert!(result.is_err());
    }
}
