//! The time as the database and clients keep it: since the Unix epoch.
//!
//! A clock set before 1970 reads as the epoch itself.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

/// How long it has been since the epoch.
pub fn since_epoch() -> Duration {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
}

/// Now, in seconds since the epoch.
pub fn unix_secs() -> i64 {
    secs_of(SystemTime::now())
}

/// Now, in milliseconds since the epoch.
pub fn unix_ms() -> i64 {
    ms_of(SystemTime::now())
}

/// Now, in microseconds since the epoch, for devices to line up their
/// clocks by.
pub fn unix_us() -> i64 {
    saturating(since_epoch().as_micros())
}

/// `at`, in seconds since the epoch.
pub fn secs_of(at: SystemTime) -> i64 {
    at.duration_since(UNIX_EPOCH)
        .map_or(0, |since| saturating(since.as_secs().into()))
}

/// `at`, in milliseconds since the epoch.
pub fn ms_of(at: SystemTime) -> i64 {
    at.duration_since(UNIX_EPOCH)
        .map_or(0, |since| saturating(since.as_millis()))
}

fn saturating(count: u128) -> i64 {
    i64::try_from(count).unwrap_or(i64::MAX)
}
