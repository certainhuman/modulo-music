//! Password hashing with Argon2id.
//!
//! Hashing is deliberately slow, tens of milliseconds of CPU and about
//! 19 MiB of memory each time, so it runs on the blocking thread pool rather
//! than stalling other requests, and only a few at a time: a flood of
//! sign-ins waits its turn, or is told the server is busy, rather than
//! taking all the memory and every blocking thread.

use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, LazyLock, OnceLock};

use argon2::Argon2;
use argon2::password_hash::phc::PasswordHash;
use argon2::password_hash::{PasswordHasher, PasswordVerifier};
use tokio::sync::Semaphore;

/// How many passwords are hashed or checked at once.
pub const AT_ONCE: usize = 2;
/// How many more may wait their turn before the server says it is busy.
pub const WAITING: usize = 32;

#[derive(Debug, thiserror::Error)]
pub enum HashError {
    #[error("could not hash the password: {0}")]
    Failed(String),
    /// Too many passwords are being hashed or checked already.
    #[error("the server is checking too many passwords; try again in a moment")]
    Busy,
}

/// Hashes `password` with a fresh random salt, as a PHC string.
pub async fn hash(password: String) -> Result<String, HashError> {
    in_turn(move || hash_blocking(&password)).await?
}

fn hash_blocking(password: &str) -> Result<String, HashError> {
    Argon2::default()
        .hash_password(password.as_bytes())
        .map(|hash| hash.to_string())
        .map_err(|error| HashError::Failed(error.to_string()))
}

/// Whether `password` is the one `stored_hash` was made from. A stored hash
/// that cannot be parsed matches nothing.
pub async fn verify(password: String, stored_hash: String) -> Result<bool, HashError> {
    in_turn(move || verify_blocking(&password, &stored_hash)).await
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
pub async fn verify_nothing(password: String) -> Result<(), HashError> {
    static DECOY: OnceLock<String> = OnceLock::new();
    in_turn(move || {
        let decoy =
            DECOY.get_or_init(|| hash_blocking("no account has this hash").unwrap_or_default());
        verify_blocking(&password, decoy);
    })
    .await
}

/// Runs `work` on the blocking thread pool once it is its turn, or says the
/// server is busy if too many are waiting already.
async fn in_turn<T: Send + 'static>(
    work: impl FnOnce() -> T + Send + 'static,
) -> Result<T, HashError> {
    static TURNS: LazyLock<Turns> = LazyLock::new(|| Turns::new(AT_ONCE, WAITING));
    TURNS.take(work).await
}

/// Turns at slow work: so many at once, and so many more waiting.
struct Turns {
    running: Arc<Semaphore>,
    /// Those running or waiting.
    asked: AtomicUsize,
    most_asked: usize,
}

impl Turns {
    fn new(at_once: usize, waiting: usize) -> Self {
        Self {
            running: Arc::new(Semaphore::new(at_once)),
            asked: AtomicUsize::new(0),
            most_asked: at_once + waiting,
        }
    }

    /// Runs `work` once it is its turn, or says the server is busy.
    ///
    /// The work keeps its turn until it is done, even if what wanted it
    /// goes away first, so that requests given up on cannot run more at
    /// once.
    async fn take<T: Send + 'static>(
        &'static self,
        work: impl FnOnce() -> T + Send + 'static,
    ) -> Result<T, HashError> {
        /// One of those running or waiting, until it is dropped.
        struct Asking(&'static AtomicUsize);
        impl Drop for Asking {
            fn drop(&mut self) {
                self.0.fetch_sub(1, Ordering::SeqCst);
            }
        }

        let asking = Asking(&self.asked);
        if self.asked.fetch_add(1, Ordering::SeqCst) >= self.most_asked {
            return Err(HashError::Busy);
        }
        let turn = Arc::clone(&self.running)
            .acquire_owned()
            .await
            .map_err(|error| HashError::Failed(error.to_string()))?;
        tokio::task::spawn_blocking(move || {
            let _held = (asking, turn);
            work()
        })
        .await
        .map_err(|error| HashError::Failed(error.to_string()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn a_password_verifies_against_its_own_hash_only() {
        let stored = hash("correct horse battery".to_owned()).await.unwrap();

        assert!(stored.starts_with("$argon2id$"));
        assert!(!stored.contains("correct horse"));
        assert!(
            verify("correct horse battery".to_owned(), stored.clone())
                .await
                .unwrap()
        );
        assert!(
            !verify("correct horse batterz".to_owned(), stored.clone())
                .await
                .unwrap()
        );
        assert!(!verify(String::new(), stored).await.unwrap());
    }

    #[tokio::test]
    async fn the_same_password_hashes_differently_each_time() {
        let first = hash("same password".to_owned()).await.unwrap();
        let second = hash("same password".to_owned()).await.unwrap();

        assert_ne!(first, second);
    }

    #[tokio::test]
    async fn a_malformed_stored_hash_matches_nothing() {
        assert!(
            !verify("anything".to_owned(), "not a hash".to_owned())
                .await
                .unwrap()
        );
        assert!(!verify("anything".to_owned(), String::new()).await.unwrap());
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn only_a_few_run_at_once_and_too_many_waiting_are_turned_away() {
        static RUNNING: AtomicUsize = AtomicUsize::new(0);
        static MOST: AtomicUsize = AtomicUsize::new(0);
        // Its own turns, so that other tests hashing meanwhile are not
        // turned away.
        let turns: &'static Turns = Box::leak(Box::new(Turns::new(AT_ONCE, WAITING)));
        let asked = AT_ONCE + WAITING + 8;

        let outcomes = futures_util::future::join_all((0..asked).map(|_| {
            turns.take(|| {
                let now = RUNNING.fetch_add(1, Ordering::SeqCst) + 1;
                MOST.fetch_max(now, Ordering::SeqCst);
                std::thread::sleep(std::time::Duration::from_millis(10));
                RUNNING.fetch_sub(1, Ordering::SeqCst);
            })
        }))
        .await;

        let busy = outcomes
            .iter()
            .filter(|outcome| matches!(outcome, Err(HashError::Busy)))
            .count();
        assert_eq!(busy, 8);
        assert!(MOST.load(Ordering::SeqCst) <= AT_ONCE);
    }
}
