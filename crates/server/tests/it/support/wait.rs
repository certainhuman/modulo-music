//! Waiting for what happens in the background, rather than sleeping for a
//! time that is too long or, on a busy machine, too short.

use std::future::Future;
use std::time::Duration;

/// How long [`until`] waits before it gives up: long enough for a busy
/// machine, and only ever reached when the test is failing.
pub const PATIENCE: Duration = Duration::from_secs(10);

/// Asks `check` again every few milliseconds until it says yes, and panics
/// with `what` if it has not after [`PATIENCE`].
pub async fn until<F, Fut>(what: &str, mut check: F)
where
    F: FnMut() -> Fut,
    Fut: Future<Output = bool>,
{
    let deadline = tokio::time::Instant::now() + PATIENCE;
    while !check().await {
        assert!(
            tokio::time::Instant::now() < deadline,
            "waited {PATIENCE:?} for {what}"
        );
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
}
