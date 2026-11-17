//! Slowing down password guessing.
//!
//! Failed password checks are counted per address and per username at an
//! address. A few failures cost nothing. Beyond that, each further attempt
//! has to wait twice as long as the one before, up to a quarter of an hour,
//! and is refused until then without its password being checked.
//!
//! Accounts are never locked outright: someone guessing at one address
//! cannot stop the account's owner signing in from another. Failures are
//! forgotten an hour after the last one, and when the server restarts.

use std::collections::HashMap;
use std::net::IpAddr;
use std::sync::Mutex;
use std::time::Duration;

use tokio::time::Instant;

/// Failures for one username at one address before attempts are slowed.
pub const FREE_PER_ACCOUNT: u32 = 5;
/// Failures for any usernames at one address before attempts are slowed.
pub const FREE_PER_ADDRESS: u32 = 20;
/// The longest an attempt is made to wait.
pub const LONGEST_WAIT: Duration = Duration::from_secs(15 * 60);
/// How long after the last failure the count is forgotten.
pub const FORGET_AFTER: Duration = Duration::from_secs(60 * 60);
/// Past this many entries, forgotten ones are cleared out on the next
/// failure, so a flood of addresses cannot fill memory.
const TIDY_ABOVE: usize = 10_000;

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
enum Key {
    Address(IpAddr),
    Account(IpAddr, String),
}

#[derive(Debug, Clone, Copy)]
struct Failures {
    count: u32,
    last: Instant,
}

#[derive(Default)]
pub struct SignInLimiter {
    failures: Mutex<HashMap<Key, Failures>>,
}

impl SignInLimiter {
    pub fn new() -> Self {
        Self::default()
    }

    /// Whether a password may be checked for `username` from `address` now.
    /// If not, how long until it may.
    pub fn check(&self, address: IpAddr, username: &str) -> Result<(), Duration> {
        let now = Instant::now();
        let failures = self.lock();
        let wait = [
            (Key::Address(address), FREE_PER_ADDRESS),
            (
                Key::Account(address, normalised(username)),
                FREE_PER_ACCOUNT,
            ),
        ]
        .into_iter()
        .filter_map(|(key, free)| {
            let entry = failures.get(&key)?;
            let until = entry.last + wait_after(entry.count, free);
            (until > now && now.duration_since(entry.last) < FORGET_AFTER).then(|| until - now)
        })
        .max();
        match wait {
            Some(wait) => Err(wait),
            None => Ok(()),
        }
    }

    /// Counts a wrong password for `username` from `address`.
    pub fn failed(&self, address: IpAddr, username: &str) {
        let now = Instant::now();
        let mut failures = self.lock();
        if failures.len() > TIDY_ABOVE {
            failures.retain(|_, entry| now.duration_since(entry.last) < FORGET_AFTER);
        }
        for key in [
            Key::Address(address),
            Key::Account(address, normalised(username)),
        ] {
            let entry = failures.entry(key).or_insert(Failures {
                count: 0,
                last: now,
            });
            if now.duration_since(entry.last) >= FORGET_AFTER {
                entry.count = 0;
            }
            entry.count += 1;
            entry.last = now;
        }
    }

    /// Forgets the failures for `username` from `address` after the right
    /// password. The address's own count stays: knowing one password must
    /// not buy more guesses at others.
    pub fn succeeded(&self, address: IpAddr, username: &str) {
        self.lock()
            .remove(&Key::Account(address, normalised(username)));
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<Key, Failures>> {
        self.failures
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

/// Usernames are matched without regard to case, as accounts are.
fn normalised(username: &str) -> String {
    username.trim().to_lowercase()
}

/// How long after the last of `count` failures the next attempt must wait,
/// when `free` failures cost nothing.
fn wait_after(count: u32, free: u32) -> Duration {
    if count < free {
        return Duration::ZERO;
    }
    let doublings = (count - free).min(20);
    Duration::from_secs(1u64 << doublings).min(LONGEST_WAIT)
}

#[cfg(test)]
mod tests {
    use super::*;

    const HOME: IpAddr = IpAddr::V4(std::net::Ipv4Addr::new(192, 168, 1, 20));
    const ELSEWHERE: IpAddr = IpAddr::V4(std::net::Ipv4Addr::new(203, 0, 113, 7));

    fn fail(limiter: &SignInLimiter, address: IpAddr, username: &str, times: u32) {
        for _ in 0..times {
            limiter.failed(address, username);
        }
    }

    #[tokio::test(start_paused = true)]
    async fn a_few_mistakes_cost_nothing() {
        let limiter = SignInLimiter::new();
        fail(&limiter, HOME, "alex", FREE_PER_ACCOUNT - 1);
        assert_eq!(limiter.check(HOME, "alex"), Ok(()));
    }

    #[tokio::test(start_paused = true)]
    async fn each_failure_beyond_them_doubles_the_wait() {
        let limiter = SignInLimiter::new();
        fail(&limiter, HOME, "alex", FREE_PER_ACCOUNT);
        assert_eq!(limiter.check(HOME, "alex"), Err(Duration::from_secs(1)));

        tokio::time::advance(Duration::from_secs(1)).await;
        assert_eq!(limiter.check(HOME, "alex"), Ok(()));
        fail(&limiter, HOME, "alex", 1);
        assert_eq!(limiter.check(HOME, "alex"), Err(Duration::from_secs(2)));

        fail(&limiter, HOME, "alex", 30);
        assert_eq!(limiter.check(HOME, "alex"), Err(LONGEST_WAIT));
    }

    #[tokio::test(start_paused = true)]
    async fn usernames_are_counted_without_regard_to_case() {
        let limiter = SignInLimiter::new();
        fail(&limiter, HOME, "Alex", FREE_PER_ACCOUNT);
        assert!(limiter.check(HOME, " alex ").is_err());
    }

    #[tokio::test(start_paused = true)]
    async fn guessing_elsewhere_does_not_lock_the_owner_out() {
        let limiter = SignInLimiter::new();
        fail(&limiter, ELSEWHERE, "alex", 50);
        assert!(limiter.check(ELSEWHERE, "alex").is_err());
        assert_eq!(limiter.check(HOME, "alex"), Ok(()));
    }

    #[tokio::test(start_paused = true)]
    async fn trying_many_usernames_from_one_address_is_slowed_too() {
        let limiter = SignInLimiter::new();
        for n in 0..FREE_PER_ADDRESS {
            limiter.failed(ELSEWHERE, &format!("user{n}"));
        }
        assert!(limiter.check(ELSEWHERE, "someone-new").is_err());
        assert_eq!(limiter.check(HOME, "someone-new"), Ok(()));
    }

    #[tokio::test(start_paused = true)]
    async fn the_right_password_clears_that_account_but_not_the_address() {
        let limiter = SignInLimiter::new();
        for n in 0..FREE_PER_ADDRESS - 1 {
            limiter.failed(ELSEWHERE, &format!("user{n}"));
        }
        fail(&limiter, ELSEWHERE, "alex", 1);
        limiter.succeeded(ELSEWHERE, "alex");
        // Twenty failures from this address all the same.
        assert!(limiter.check(ELSEWHERE, "alex").is_err());
    }

    #[tokio::test(start_paused = true)]
    async fn failures_are_forgotten_after_an_hour() {
        let limiter = SignInLimiter::new();
        fail(&limiter, HOME, "alex", 40);
        tokio::time::advance(FORGET_AFTER).await;
        assert_eq!(limiter.check(HOME, "alex"), Ok(()));
        // And counting starts again from nothing.
        fail(&limiter, HOME, "alex", 1);
        assert_eq!(limiter.check(HOME, "alex"), Ok(()));
    }
}
