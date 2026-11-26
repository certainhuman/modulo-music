//! How often anyone may ask for shared things, by the address they ask from.
//!
//! Everything a share link opens is open to anyone with the link, so each
//! address gets an allowance that refills over time: plenty for a person
//! listening, including the many byte ranges a player asks for, but not
//! for someone pulling the server down. Asking with a token that opens
//! nothing draws on a much smaller allowance of its own, so links cannot be
//! guessed by trying.

use std::collections::HashMap;
use std::net::IpAddr;
use std::sync::Mutex;
use std::time::Duration;

use tokio::time::Instant;

/// Requests an address may make at once, and how many come back a second.
const REQUESTS: Allowance = Allowance {
    burst: 300.0,
    per_second: 5.0,
};
/// Tokens that open nothing an address may try at once, and how many it may
/// try again a second: one every half minute.
const MISSES: Allowance = Allowance {
    burst: 20.0,
    per_second: 1.0 / 30.0,
};
/// Addresses remembered at most. Past this, those whose allowance has come
/// back whole are forgotten first, as they owe nothing.
const MOST_ADDRESSES: usize = 20_000;

#[derive(Debug, Clone, Copy)]
struct Allowance {
    burst: f64,
    per_second: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
enum Pool {
    Requests,
    Misses,
}

impl Pool {
    fn allowance(self) -> Allowance {
        match self {
            Self::Requests => REQUESTS,
            Self::Misses => MISSES,
        }
    }
}

#[derive(Debug, Clone, Copy)]
struct Bucket {
    left: f64,
    at: Instant,
}

impl Bucket {
    /// What is left as of `now`.
    fn refilled(self, allowance: Allowance, now: Instant) -> f64 {
        let seconds = now.saturating_duration_since(self.at).as_secs_f64();
        (self.left + seconds * allowance.per_second).min(allowance.burst)
    }
}

/// Every address's allowances.
#[derive(Default)]
pub struct ShareLimiter {
    buckets: Mutex<HashMap<(IpAddr, Pool), Bucket>>,
}

impl ShareLimiter {
    pub fn new() -> Self {
        Self::default()
    }

    /// Takes one request from `address`'s allowance; when it has none
    /// left, says how long until it has.
    pub fn request(&self, address: IpAddr) -> Result<(), Duration> {
        self.take(address, Pool::Requests)
    }

    /// Whether `address` may still try a token: when it has tried too many
    /// that opened nothing, says how long until it may.
    pub fn may_try(&self, address: IpAddr) -> Result<(), Duration> {
        let now = Instant::now();
        let buckets = self.lock();
        match buckets.get(&(address, Pool::Misses)) {
            Some(bucket) => wait_for(bucket.refilled(MISSES, now), MISSES),
            None => Ok(()),
        }
    }

    /// Counts a token from `address` that opened nothing.
    pub fn missed(&self, address: IpAddr) {
        let _ = self.take(address, Pool::Misses);
    }

    fn take(&self, address: IpAddr, pool: Pool) -> Result<(), Duration> {
        let allowance = pool.allowance();
        let now = Instant::now();
        let mut buckets = self.lock();
        if buckets.len() >= MOST_ADDRESSES && !buckets.contains_key(&(address, pool)) {
            buckets.retain(|(_, pool), bucket| {
                bucket.refilled(pool.allowance(), now) < pool.allowance().burst
            });
            if buckets.len() >= MOST_ADDRESSES {
                // Still full of addresses that owe: the newest goes unlimited
                // rather than one that owes being forgiven.
                return Ok(());
            }
        }
        let bucket = buckets.entry((address, pool)).or_insert(Bucket {
            left: allowance.burst,
            at: now,
        });
        let left = bucket.refilled(allowance, now);
        if left < 1.0 {
            return wait_for(left, allowance);
        }
        *bucket = Bucket {
            left: left - 1.0,
            at: now,
        };
        Ok(())
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<(IpAddr, Pool), Bucket>> {
        self.buckets
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

/// Ok with at least one left, or how long until one is.
fn wait_for(left: f64, allowance: Allowance) -> Result<(), Duration> {
    if left >= 1.0 {
        return Ok(());
    }
    Err(Duration::from_secs_f64(
        ((1.0 - left) / allowance.per_second).ceil().max(1.0),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ip(text: &str) -> IpAddr {
        text.parse().unwrap()
    }

    #[tokio::test(start_paused = true)]
    async fn a_listener_has_plenty_and_it_comes_back() {
        let limiter = ShareLimiter::new();
        let here = ip("203.0.113.7");
        for _ in 0..300 {
            limiter.request(here).unwrap();
        }
        let wait = limiter.request(here).unwrap_err();
        assert_eq!(wait, Duration::from_secs(1));
        // Another address is not held to this one's.
        limiter.request(ip("203.0.113.8")).unwrap();
        tokio::time::advance(Duration::from_secs(1)).await;
        limiter.request(here).unwrap();
    }

    #[tokio::test(start_paused = true)]
    async fn guessing_tokens_is_slowed_to_a_crawl() {
        let limiter = ShareLimiter::new();
        let here = ip("2001:db8::1");
        for _ in 0..20 {
            limiter.may_try(here).unwrap();
            limiter.missed(here);
        }
        assert_eq!(limiter.may_try(here).unwrap_err(), Duration::from_secs(30));
        tokio::time::advance(Duration::from_secs(31)).await;
        limiter.may_try(here).unwrap();
        limiter.missed(here);
        assert!(limiter.may_try(here).is_err());
    }
}
