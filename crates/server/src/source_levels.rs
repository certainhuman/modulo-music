//! Levels of songs streamed from a source before the server has a file of
//! its own, so that bars move with them from their first play.
//!
//! The download a stream is relayed from (see [`crate::source_fetch`]) is
//! decoded once it has arrived, and its levels are kept here, in memory, for
//! the songs streamed lately, under the source's own name for the audio,
//! such as `youtube:<video ID>`. A rendition the server keeps of the song
//! says where it came from, so the kept file has them too until its own are
//! worked out (see [`SourceLevels::key_of_rendition`]). Songs played from
//! radio, which the server does not keep, have them all the same.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use modulo_core::levels::Levels;

use crate::stream::Found;

/// How many songs' levels are kept: about 12 MB.
const KEPT: usize = 32;
/// How long a failure is remembered before trying again.
const REMEMBER_FAILURES_FOR: Duration = Duration::from_secs(2 * 60);

/// What is known of a stream's levels.
#[derive(Debug, Clone)]
pub enum SourceLevelsState {
    Ready(Arc<Levels>),
    /// Being worked out now.
    Working,
    /// They could not be worked out, lately.
    Failed,
    /// Nothing has been tried.
    Unknown,
}

enum Entry {
    Working,
    Ready(Arc<Levels>),
    Failed(Instant),
}

/// The levels of streams played lately.
#[derive(Default)]
pub struct SourceLevels {
    entries: Mutex<HashMap<String, (Entry, u64)>>,
    clock: Mutex<u64>,
}

impl SourceLevels {
    pub fn new() -> Self {
        Self::default()
    }

    /// The name of what `found` streams: its source and the source's own
    /// name for it.
    pub fn key_of(found: &Found) -> String {
        format!("{}:{}", found.source, found.candidate.id)
    }

    /// The name of the stream a rendition was kept from, by its provider and
    /// origin. A copy in the server's own folder has the source as its
    /// provider and the source's name for it as its origin; one saved into
    /// the music folder has both in its origin.
    pub fn key_of_rendition(provider: &str, origin: &str) -> String {
        if origin.contains(':') {
            origin.to_owned()
        } else {
            format!("{provider}:{origin}")
        }
    }

    pub fn get(&self, key: &str) -> SourceLevelsState {
        let tick = self.tick();
        let mut entries = self.entries();
        match entries.get_mut(key) {
            Some((Entry::Ready(levels), used)) => {
                *used = tick;
                SourceLevelsState::Ready(Arc::clone(levels))
            }
            Some((Entry::Working, _)) => SourceLevelsState::Working,
            Some((Entry::Failed(at), _)) if at.elapsed() < REMEMBER_FAILURES_FOR => {
                SourceLevelsState::Failed
            }
            _ => SourceLevelsState::Unknown,
        }
    }

    /// Says that the levels of `key` are being worked out, unless they are
    /// known already.
    pub fn working(&self, key: &str) {
        let tick = self.tick();
        let mut entries = self.entries();
        if !matches!(entries.get(key), Some((Entry::Ready(_), _))) {
            entries.insert(key.to_owned(), (Entry::Working, tick));
        }
    }

    pub fn ready(&self, key: &str, levels: Arc<Levels>) {
        self.put(key, Entry::Ready(levels));
    }

    pub fn failed(&self, key: &str) {
        self.put(key, Entry::Failed(Instant::now()));
    }

    fn put(&self, key: &str, entry: Entry) {
        let tick = self.tick();
        let mut entries = self.entries();
        entries.insert(key.to_owned(), (entry, tick));
        // The songs played longest ago go, never one being worked out.
        while entries.len() > KEPT {
            let oldest = entries
                .iter()
                .filter(|(_, (entry, _))| !matches!(entry, Entry::Working))
                .min_by_key(|(_, (_, used))| *used)
                .map(|(key, _)| key.clone());
            let Some(oldest) = oldest else { break };
            entries.remove(&oldest);
        }
    }

    fn tick(&self) -> u64 {
        let mut clock = self
            .clock
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        *clock += 1;
        *clock
    }

    fn entries(&self) -> std::sync::MutexGuard<'_, HashMap<String, (Entry, u64)>> {
        self.entries
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}
