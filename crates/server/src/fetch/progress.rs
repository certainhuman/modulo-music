//! Where an upgrade has got to while the server works on it: searching,
//! waiting on a source, downloading and how far, checking what arrived.
//!
//! This is held in memory only. An upgrade cut short by a restart is
//! searched or downloaded again from where its source left it, so nothing
//! here needs to outlive the server.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use tokio::time::Instant;
use uuid::Uuid;

use super::Quality;

/// Where a source says a download stands.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum Transfer {
    /// Asked for; the source has not started it yet.
    Starting,
    /// Waiting its turn: in the queue of whoever shares it (`remote`), as
    /// on Soulseek, or in the source's own queue, as in qBittorrent's.
    Queued {
        /// Its place in that queue, where the source says.
        place: Option<u32>,
        remote: bool,
    },
    /// A torrent added by its magnet link: finding out what it holds.
    Metadata,
    /// Nobody sharing it can be reached right now.
    Stalled {
        done_bytes: Option<u64>,
        total_bytes: Option<u64>,
    },
    Downloading {
        done_bytes: u64,
        total_bytes: Option<u64>,
        bytes_per_second: Option<u64>,
        /// How many are sharing it, where the source says.
        peers: Option<u32>,
    },
}

/// How a source tells the server where a download stands, and when it
/// will give up on it. Cheap to clone and to call often.
#[derive(Clone, Default)]
pub struct Report {
    transfer: Option<Arc<dyn Fn(Transfer) + Send + Sync>>,
    gives_up_at: Option<Arc<dyn Fn(i64) + Send + Sync>>,
}

impl Report {
    /// A report nobody reads.
    pub fn none() -> Self {
        Self::default()
    }

    pub fn new(to: impl Fn(Transfer) + Send + Sync + 'static) -> Self {
        Self {
            transfer: Some(Arc::new(to)),
            gives_up_at: None,
        }
    }

    /// Tells `to`, too, when the source will give up, in Unix seconds, each
    /// time that moves.
    #[must_use]
    pub fn and_gives_up(mut self, to: impl Fn(i64) + Send + Sync + 'static) -> Self {
        self.gives_up_at = Some(Arc::new(to));
        self
    }

    pub fn say(&self, transfer: Transfer) {
        if let Some(to) = &self.transfer {
            to(transfer);
        }
    }

    pub fn gives_up_at(&self, at: i64) {
        if let Some(to) = &self.gives_up_at {
            to(at);
        }
    }
}

impl std::fmt::Debug for Report {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("Report")
    }
}

/// How long a download may go with nothing arriving before it is given up.
/// The wait starts again whenever more has arrived of it, or of what it is
/// fetched together with: a song waiting in a Soulseek queue behind
/// another the same person is sending this server, or a file of a torrent
/// whose other files are arriving, is not stuck.
#[derive(Debug)]
pub struct Patience {
    limit: Duration,
    since: Instant,
    /// How much has arrived of each part, as last seen.
    seen: HashMap<String, u64>,
}

impl Patience {
    pub fn new(limit: Duration) -> Self {
        Self {
            limit,
            since: Instant::now(),
            seen: HashMap::new(),
        }
    }

    /// Notes that `bytes` of `part` have arrived, and returns whether that
    /// is more than before, which starts the wait again.
    pub fn arrived(&mut self, part: &str, bytes: u64) -> bool {
        let before = self.seen.insert(part.to_owned(), bytes);
        let more = before.map_or(bytes > 0, |before| bytes > before);
        if more {
            self.since = Instant::now();
        }
        more
    }

    /// Whether nothing has arrived for as long as it may.
    pub fn run_out(&self) -> bool {
        self.since.elapsed() >= self.limit
    }

    /// When it runs out, in Unix seconds, unless more arrives first.
    pub fn gives_up_at(&self) -> i64 {
        let left = self.limit.saturating_sub(self.since.elapsed());
        unix_now().saturating_add(i64::try_from(left.as_secs()).unwrap_or(i64::MAX))
    }
}

/// A copy the server fetched, or tried to, as people see it: never the
/// source's own ID, which can hold secrets.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CopyView {
    pub source: String,
    pub title: String,
    pub quality: Option<Quality>,
    pub size_bytes: Option<u64>,
    pub detail: Option<String>,
}

/// A copy given up on, and why.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Tried {
    #[serde(flatten)]
    pub copy: CopyView,
    /// In words fit to show a person.
    pub reason: String,
}

/// What the server is doing for an upgrade it has taken on.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Step {
    /// Asking the sources what they have.
    Searching,
    /// Having a source download a copy.
    Fetching,
    /// Reading what arrived, and putting it in place of the old audio.
    Checking,
}

/// Where an upgrade under way has got to.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Live {
    pub step: Step,
    /// Unix seconds the step began.
    pub since: i64,
    /// The copy being fetched or checked, which of how many the server
    /// will try, and when the source gives up on it.
    pub copy: Option<CopyView>,
    pub try_number: u32,
    pub tries_planned: u32,
    pub gives_up_at: Option<i64>,
    pub transfer: Option<Transfer>,
    /// Copies given up on so far.
    pub tried: Vec<Tried>,
}

impl Live {
    pub fn searching() -> Self {
        Self {
            step: Step::Searching,
            since: unix_now(),
            copy: None,
            try_number: 0,
            tries_planned: 0,
            gives_up_at: None,
            transfer: None,
            tried: Vec::new(),
        }
    }
}

pub(crate) fn unix_now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|since| i64::try_from(since.as_secs()).unwrap_or(i64::MAX))
        .unwrap_or(0)
}

/// Where each upgrade under way has got to, by request.
#[derive(Debug, Default)]
pub struct Board(Mutex<HashMap<Uuid, Live>>);

impl Board {
    pub fn get(&self, job: Uuid) -> Option<Live> {
        self.lock().get(&job).cloned()
    }

    pub fn set(&self, job: Uuid, live: Live) {
        self.lock().insert(job, live);
    }

    pub fn change(&self, job: Uuid, change: impl FnOnce(&mut Live)) {
        if let Some(live) = self.lock().get_mut(&job) {
            change(live);
        }
    }

    pub fn remove(&self, job: Uuid) -> Option<Live> {
        self.lock().remove(&job)
    }

    /// Which requests are being searched for now.
    pub fn searching(&self) -> Vec<Uuid> {
        self.lock()
            .iter()
            .filter(|(_, live)| live.step == Step::Searching)
            .map(|(job, _)| *job)
            .collect()
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<Uuid, Live>> {
        self.0
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}
