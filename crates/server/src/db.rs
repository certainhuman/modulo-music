//! Opening the server's SQLite database and bringing its schema up to date.

use std::path::Path;

use sqlx::SqlitePool;
use sqlx::migrate::Migrator;
use sqlx::sqlite::{SqliteConnectOptions, SqliteJournalMode, SqlitePoolOptions};

static MIGRATOR: Migrator = sqlx::migrate!();

#[derive(Debug, thiserror::Error)]
pub enum DbError {
    #[error("could not open the database: {0}")]
    Open(#[from] sqlx::Error),
    #[error("could not migrate the database: {0}")]
    Migrate(#[from] sqlx::migrate::MigrateError),
}

/// How many times opening the database is tried, each for the pool's 30
/// seconds, before giving up. A disk busy writing other things, as a NAS's
/// is just after a build or a large copy, can hold up the first write that
/// long. Only opening is given longer: once open, a request that cannot
/// have a connection in 30 seconds still fails.
const OPENING_TRIES: u32 = 4;

/// Opens the database at `path`, creating it if needed, and applies any
/// pending migrations.
pub async fn open(path: &Path) -> Result<SqlitePool, DbError> {
    let options = SqliteConnectOptions::new()
        .filename(path)
        .create_if_missing(true)
        .journal_mode(SqliteJournalMode::Wal)
        .foreign_keys(true);
    let mut tries = 1;
    let pool = loop {
        match SqlitePoolOptions::new().connect_with(options.clone()).await {
            Ok(pool) => break pool,
            Err(sqlx::Error::PoolTimedOut) if tries < OPENING_TRIES => {
                tracing::warn!(
                    path = %path.display(),
                    tries,
                    "the database is slow to open, as on a busy disk; trying again"
                );
                tries += 1;
            }
            Err(error) => return Err(error.into()),
        }
    };
    MIGRATOR.run(&pool).await?;
    Ok(pool)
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
