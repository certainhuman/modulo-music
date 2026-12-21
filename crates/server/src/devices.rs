//! Which of each account's devices are online, what each is playing, and
//! the commands they send each other.
//!
//! A device is one signed-in app: one session. While it runs it keeps a
//! WebSocket open (see `api::devices`), over which it says what it plays
//! and hears what the account's other devices play. The server only keeps
//! and passes on what the devices say; it decides nothing about playback.
//!
//! Each device's latest player state is also written to the database, so
//! another device can carry on from it after the device has gone, or the
//! server has restarted. Who is online is not: every connection ends with
//! the server.
//!
//! Devices of other accounts hear from one another only in a listen party
//! (see `party`), and of changes to what they can both see, as a playlist
//! shared (see `changes`).

mod changes;
mod party;

use std::collections::HashMap;
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sqlx::SqlitePool;
use tokio::sync::mpsc;
use uuid::Uuid;

use crate::locks::lock;
use crate::time::unix_ms;

pub use changes::{Caught, Change};
pub use party::{GUEST_SONGS, GuestRefused, MAX_GUESTS, PartyMode, Refused};

/// The most entries a queue may have.
pub const MAX_QUEUE: usize = 2000;

/// The most characters of why a device could not play.
pub const MAX_ERROR: usize = 1000;

/// The most frames waiting to be sent to one connection. A device that
/// falls this far behind is disconnected; it connects again and is given
/// everything afresh.
const OUTBOX: usize = 256;

/// A session and what the database remembers of it: its ID, name,
/// platform, saved state, queue and when the state came (Unix
/// milliseconds), and when it was last used (Unix seconds).
type SavedDevice = (
    Uuid,
    String,
    Option<String>,
    Option<String>,
    Option<String>,
    Option<i64>,
    i64,
);

/// What happens at the end of a track.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Repeat {
    #[default]
    Off,
    All,
    One,
}

/// What a device is playing, as it said. The queue's entries are the
/// app's own business: the server keeps them as they came.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct PlayerState {
    /// Left out by a device whose queue has not changed since it last sent
    /// it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub queue: Option<Vec<Value>>,
    /// The device's own count of changes to its queue.
    #[serde(default)]
    pub queue_version: u64,
    #[serde(default)]
    pub index: u64,
    #[serde(default, deserialize_with = "milliseconds")]
    pub position_ms: u64,
    /// When the device was at `position_ms`, by the server's clock (Unix
    /// milliseconds), as near as the device can tell it: what members of a
    /// party it hosts keep in step by.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub position_at: Option<i64>,
    /// The same to the microsecond, from an app that can tell it so
    /// closely: what devices playing together line up by. `position_at`
    /// is kept for apps from before.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub position_at_us: Option<i64>,
    #[serde(default, deserialize_with = "milliseconds")]
    pub duration_ms: u64,
    #[serde(default)]
    pub playing: bool,
    #[serde(default)]
    pub repeat: Repeat,
    #[serde(default)]
    pub shuffled: bool,
    /// From 0 to 1, where the device has a volume of its own.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub volume: Option<f64>,
    /// The radio station keeping the queue going, if any.
    #[serde(default)]
    pub radio: Option<Value>,
    /// Why the device could not play, while that is what it shows.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

/// A time in milliseconds, where less than none is none: as a song begins,
/// an app's audio engine can say it is a moment before its start. Refusing
/// the whole state for that kept the others from hearing of the song.
fn milliseconds<'de, D: serde::Deserializer<'de>>(deserializer: D) -> Result<u64, D::Error> {
    Ok(u64::try_from(i64::deserialize(deserializer)?).unwrap_or(0))
}

impl PlayerState {
    /// Checks what a device sent.
    pub fn check(&self) -> Result<(), String> {
        if let Some(queue) = &self.queue {
            if queue.len() > MAX_QUEUE {
                return Err(format!("a queue may hold at most {MAX_QUEUE} tracks"));
            }
            if !queue.iter().all(Value::is_object) {
                return Err("every entry of the queue must be an object".to_owned());
            }
        }
        if let Some(volume) = self.volume
            && !(0.0..=1.0).contains(&volume)
        {
            return Err("the volume must be between 0 and 1".to_owned());
        }
        if self.radio.as_ref().is_some_and(|radio| !radio.is_object()) {
            return Err("the radio station must be an object".to_owned());
        }
        if self
            .error
            .as_ref()
            .is_some_and(|error| error.chars().count() > MAX_ERROR)
        {
            return Err(format!("an error may be at most {MAX_ERROR} characters"));
        }
        Ok(())
    }

    /// A copy of all but the queue, which can be large.
    fn without_queue(&self) -> Self {
        Self {
            queue: None,
            radio: self.radio.clone(),
            error: self.error.clone(),
            ..*self
        }
    }
}

/// A device as other devices are told of it.
#[derive(Debug, Clone, Serialize)]
pub struct DeviceView {
    pub id: Uuid,
    pub name: String,
    pub platform: Option<String>,
    pub online: bool,
    pub state: Option<PlayerState>,
    /// How old `state` is, in milliseconds, as the server sends this. A
    /// playing device has played that much further since.
    pub updated_ms_ago: Option<u64>,
    /// How long ago the device was last connected; zero while it is.
    pub seen_ms_ago: u64,
    /// The device is online but out of sight where nothing keeps it awake,
    /// as a phone's browser in the background is, so music sent to it can't
    /// start until it is opened again. Left out while it is not.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub asleep: bool,
}

/// A frame for one connection, or word that it must end.
#[derive(Debug, Clone)]
pub enum Outgoing {
    Text(String),
    /// A newer connection of the same device took over.
    Replaced,
    /// The device was signed out.
    SignedOut,
}

struct Connection {
    id: u64,
    sender: mpsc::Sender<Outgoing>,
}

struct Device {
    name: String,
    platform: Option<String>,
    connection: Option<Connection>,
    state: Option<PlayerState>,
    /// Unix milliseconds when `state` came.
    updated_at: Option<i64>,
    /// Unix milliseconds when the device was last connected.
    seen_at: i64,
    /// As the device last said, on this connection: see [`DeviceView`].
    asleep: bool,
}

impl Device {
    fn view(&self, id: Uuid, now: i64, with_queue: bool) -> DeviceView {
        let state = self.state.as_ref().map(|state| {
            if with_queue {
                state.clone()
            } else {
                state.without_queue()
            }
        });
        let online = self.connection.is_some();
        DeviceView {
            id,
            name: self.name.clone(),
            platform: self.platform.clone(),
            online,
            state,
            updated_ms_ago: self.updated_at.map(|at| ago(now, at)),
            seen_ms_ago: if online { 0 } else { ago(now, self.seen_at) },
            asleep: online && self.asleep,
        }
    }
}

#[derive(Default)]
struct Account {
    devices: HashMap<Uuid, Device>,
}

impl Account {
    /// Sends `frame` to every connected device but `except`. A connection
    /// too far behind to take it is dropped.
    fn broadcast(&mut self, frame: &str, except: Option<Uuid>) {
        for (id, device) in &mut self.devices {
            if Some(*id) == except {
                continue;
            }
            if let Some(connection) = &device.connection
                && connection
                    .sender
                    .try_send(Outgoing::Text(frame.to_owned()))
                    .is_err()
            {
                device.connection = None;
            }
        }
    }
}

/// The connection a device was given, to tell later calls apart from those
/// of a connection that has since been replaced.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ConnectionId(u64);

/// Every account's devices, the listen parties under way and the changes
/// devices that were away may have missed, under one lock.
#[derive(Default)]
struct Hub {
    accounts: HashMap<Uuid, Account>,
    parties: HashMap<Uuid, party::Party>,
    changes: changes::Changes,
}

/// Every account's devices, as far as the server knows.
pub struct Devices {
    db: SqlitePool,
    hub: Mutex<Hub>,
    next_connection: AtomicU64,
    /// How long a party waits for its host's device to come back, in
    /// milliseconds.
    party_grace_ms: AtomicU64,
}

/// A party as someone with its link sees it.
#[derive(Debug, Clone)]
pub struct SharedParty {
    /// What the host's device last said it plays.
    pub state: Option<PlayerState>,
    /// The frame those listening by the link are sent, as of now.
    pub frame: String,
}

/// Why a command could not be passed on.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Undelivered {
    /// No device of the account has that ID, nor of a party it is in.
    UnknownDevice,
    /// The device is not connected.
    Offline,
    /// The device is in a party, whose host has not let its members do
    /// that.
    NotAllowed,
}

/// What came of taking a device off its account's list.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Forgot {
    Done,
    /// The account has no device with that ID.
    Unknown,
    /// The device is connected, and would only come straight back.
    Online,
}

impl Undelivered {
    pub fn code(self) -> &'static str {
        match self {
            Self::UnknownDevice => "unknown_device",
            Self::Offline => "offline",
            Self::NotAllowed => "not_allowed",
        }
    }
}

impl Devices {
    pub fn new(db: SqlitePool) -> Self {
        Self {
            db,
            hub: Mutex::new(Hub::default()),
            next_connection: AtomicU64::new(1),
            party_grace_ms: AtomicU64::new(60_000),
        }
    }

    /// How long a party waits for its host's device to come back before
    /// it ends.
    pub fn party_grace(&self) -> Duration {
        Duration::from_millis(self.party_grace_ms.load(Ordering::Relaxed))
    }

    /// Sets [`Self::party_grace`], as tests do.
    #[cfg(any(test, feature = "test-support"))]
    pub fn set_party_grace(&self, grace: Duration) {
        let millis = u64::try_from(grace.as_millis()).unwrap_or(u64::MAX);
        self.party_grace_ms.store(millis, Ordering::Relaxed);
    }

    /// Reads what the database remembers of `account`'s devices, the first
    /// time the account is asked about since the server started.
    async fn load(&self, account: Uuid) -> sqlx::Result<()> {
        if lock(&self.hub).accounts.contains_key(&account) {
            return Ok(());
        }
        let rows: Vec<SavedDevice> = sqlx::query_as(
            "SELECT s.id, s.device_name, p.platform, p.state, q.queue, p.updated_at,
                    s.last_used_at
                 FROM session s
                 LEFT JOIN playback_state p ON p.session_id = s.id
                 LEFT JOIN playback_queue q ON q.session_id = s.id
                 WHERE s.account_id = ?",
        )
        .bind(account)
        .fetch_all(&self.db)
        .await?;
        let mut hub = lock(&self.hub);
        let accounts = &mut hub.accounts;
        // Another request may have loaded it meanwhile; what it has is newer.
        if accounts.contains_key(&account) {
            return Ok(());
        }
        let mut loaded = Account::default();
        for (id, name, platform, state, queue, updated_at, last_used_at) in rows {
            let state = state
                .and_then(|state| serde_json::from_str::<PlayerState>(&state).ok())
                .map(|state| PlayerState {
                    queue: queue.and_then(|queue| serde_json::from_str(&queue).ok()),
                    ..state
                });
            loaded.devices.insert(
                id,
                Device {
                    name,
                    platform,
                    connection: None,
                    state,
                    updated_at,
                    seen_at: updated_at.unwrap_or(last_used_at.saturating_mul(1000)),
                    asleep: false,
                },
            );
        }
        accounts.insert(account, loaded);
        Ok(())
    }

    /// The account's devices that are online or have something to carry on
    /// from: online ones first, then the most recently heard from.
    pub async fn list(&self, account: Uuid) -> sqlx::Result<Vec<DeviceView>> {
        self.load(account).await?;
        let now = unix_ms();
        let hub = lock(&self.hub);
        let Some(found) = hub.accounts.get(&account) else {
            return Ok(Vec::new());
        };
        let mut devices: Vec<(i64, DeviceView)> = found
            .devices
            .iter()
            .filter(|(_, device)| {
                device.connection.is_some()
                    || device
                        .state
                        .as_ref()
                        .is_some_and(|state| state.queue.as_ref().is_some_and(|q| !q.is_empty()))
            })
            .map(|(id, device)| (device.seen_at, device.view(*id, now, true)))
            .collect();
        devices.sort_by(|(a_seen, a), (b_seen, b)| {
            b.online
                .cmp(&a.online)
                .then(b_seen.cmp(a_seen))
                .then(a.name.cmp(&b.name))
        });
        Ok(devices.into_iter().map(|(_, view)| view).collect())
    }

    /// Takes a device's new connection, which replaces any it had. Returns
    /// the connection's ID and what to receive its frames from.
    pub async fn connect(
        &self,
        account: Uuid,
        session: Uuid,
        name: &str,
        platform: Option<String>,
    ) -> sqlx::Result<(ConnectionId, mpsc::Receiver<Outgoing>)> {
        let (id, receiver, _) = self
            .connect_since(account, session, name, platform, None)
            .await?;
        Ok((id, receiver))
    }

    /// As [`Self::connect`], for a device that says where it was up to with
    /// the changes to what the account keeps (`since`, as it was told):
    /// also returns what it missed, for its welcome. Every later change is
    /// told over the connection.
    pub async fn connect_since(
        &self,
        account: Uuid,
        session: Uuid,
        name: &str,
        platform: Option<String>,
        since: Option<&str>,
    ) -> sqlx::Result<(ConnectionId, mpsc::Receiver<Outgoing>, Caught)> {
        self.load(account).await?;
        let (sender, receiver) = mpsc::channel(OUTBOX);
        let id = self.next_connection.fetch_add(1, Ordering::Relaxed);
        let now = unix_ms();
        let mut hub = lock(&self.hub);
        let found = hub.accounts.entry(account).or_default();
        let device = found.devices.entry(session).or_insert_with(|| Device {
            name: name.to_owned(),
            platform: None,
            connection: None,
            state: None,
            updated_at: None,
            seen_at: now,
            asleep: false,
        });
        if let Some(old) = device.connection.take() {
            let _ = old.sender.try_send(Outgoing::Replaced);
        }
        device.connection = Some(Connection { id, sender });
        // Awake, until it says otherwise.
        device.asleep = false;
        device.name = name.to_owned();
        if platform.is_some() {
            device.platform = platform;
        }
        device.seen_at = now;
        let frame = device_frame(&device.view(session, now, true));
        found.broadcast(&frame, Some(session));
        // Back in a party it hosts, or listens to.
        if let Some(id) = hub.hosted_by(session) {
            if let Some(party) = hub.parties.get_mut(&id) {
                party.host_gone_since = None;
            }
            hub.tell_party(id);
        } else if let Some((id, on)) = hub.joined_by(account)
            && on == session
        {
            hub.tell_party(id);
        }
        // Under the same lock as the connection is taken: what changes from
        // now on is told over it.
        let caught = hub.changes.caught(account, session, since);
        Ok((ConnectionId(id), receiver, caught))
    }

    /// The `welcome` frame for a device just connected: its own ID, every
    /// device of the account, queues and all, the server's time (Unix
    /// milliseconds), which commands are dated by, the party it is in, if
    /// any, and where the changes to what the account keeps are up to, with
    /// what it missed of them (see [`Self::connect_since`]).
    pub async fn welcome(
        &self,
        account: Uuid,
        session: Uuid,
        caught: &Caught,
    ) -> sqlx::Result<String> {
        let devices = self.list(account).await?;
        let party = lock(&self.hub).party_for(account, session);
        Ok(json!({
            "type": "welcome",
            "device_id": session,
            "devices": devices,
            "now": unix_ms(),
            "party": party,
            "changes": caught.view(),
        })
        .to_string())
    }

    /// Tells the connected devices of `accounts`, those that can see it,
    /// of `change`, but the device `from` that made it; and keeps it for
    /// those away, to be told as they connect again.
    pub fn changed(
        &self,
        accounts: impl IntoIterator<Item = Uuid>,
        from: Option<Uuid>,
        change: Change,
    ) {
        let mut accounts: Vec<Uuid> = accounts.into_iter().collect();
        accounts.sort_unstable();
        accounts.dedup();
        let mut hub = lock(&self.hub);
        let frame = hub.changes.add(accounts.clone(), from, change);
        for account in accounts {
            if let Some(found) = hub.accounts.get_mut(&account) {
                found.broadcast(&frame, from);
            }
        }
    }

    /// Notes that a connection has ended, unless it was replaced already.
    /// Gives the party the device hosts, if any, and since when it has been
    /// gone, for [`Self::end_party_if_host_gone`] once
    /// [`Self::party_grace`] has passed.
    pub fn disconnect(
        &self,
        account: Uuid,
        session: Uuid,
        connection: ConnectionId,
    ) -> Option<(Uuid, i64)> {
        let now = unix_ms();
        let mut hub = lock(&self.hub);
        let found = hub.accounts.get_mut(&account)?;
        let device = found.devices.get_mut(&session)?;
        if device
            .connection
            .as_ref()
            .is_none_or(|current| current.id != connection.0)
        {
            return None;
        }
        device.connection = None;
        device.asleep = false;
        device.seen_at = now;
        let frame = device_frame(&device.view(session, now, false));
        found.broadcast(&frame, Some(session));
        if let Some(id) = hub.hosted_by(session) {
            if let Some(party) = hub.parties.get_mut(&id) {
                party.host_gone_since = Some(now);
            }
            hub.tell_party(id);
            return Some((id, now));
        }
        if let Some((id, on)) = hub.joined_by(account)
            && on == session
        {
            hub.tell_party(id);
        }
        None
    }

    /// Ends party `id` if its host's device has been gone since `since`,
    /// and has not come back meanwhile.
    pub fn end_party_if_host_gone(&self, id: Uuid, since: i64) {
        let mut hub = lock(&self.hub);
        if hub
            .parties
            .get(&id)
            .is_some_and(|party| party.host_gone_since == Some(since))
        {
            hub.end_party(id, "host_gone");
        }
    }

    /// Starts a listen party hosted by `session` of `account`, whose
    /// username is `username`, or changes the mode of the one it hosts.
    pub fn party_start(&self, account: Uuid, session: Uuid, username: &str, mode: PartyMode) {
        lock(&self.hub).start_party(account, session, username, mode);
    }

    /// Changes who may change what the party `session` hosts plays.
    pub fn party_mode(&self, session: Uuid, mode: PartyMode) -> Result<(), Refused> {
        let mut hub = lock(&self.hub);
        let id = hub.hosted_here(session)?;
        if let Some(party) = hub.parties.get_mut(&id) {
            party.mode = mode;
        }
        hub.tell_party(id);
        Ok(())
    }

    /// Ends the party `session` hosts.
    pub fn party_end(&self, session: Uuid) -> Result<(), Refused> {
        let mut hub = lock(&self.hub);
        let id = hub.hosted_here(session)?;
        hub.end_party(id, "ended");
        Ok(())
    }

    /// Has `session` of `account`, whose username is `username`, listen to
    /// the party whose code is `code`.
    pub fn party_join(
        &self,
        account: Uuid,
        session: Uuid,
        username: &str,
        code: &str,
    ) -> Result<(), Refused> {
        lock(&self.hub).join(account, session, username, code)
    }

    /// Gives the party `session` hosts a link anyone may listen in by, made
    /// with `base`, the address the world reaches the server at; one it
    /// has already stays as it is. The host's device is told of it.
    pub fn party_share(&self, session: Uuid, base: &str) -> Result<(), Refused> {
        let mut hub = lock(&self.hub);
        let id = hub.hosted_here(session)?;
        if let Some(party) = hub.parties.get_mut(&id)
            && party.link.is_none()
        {
            // Without the system's randomness there is no link to give.
            let Ok((token, hash)) = crate::share::new_token() else {
                return Err(Refused::Ended);
            };
            party.link = Some(party::PartyLink {
                hash,
                url: format!("{base}/s/{token}"),
                guests: HashMap::new(),
            });
        }
        hub.tell_party(id);
        Ok(())
    }

    /// Stops the link of the party `session` hosts: it opens nothing from
    /// now on, and those listening by it are let go.
    pub fn party_unshare(&self, session: Uuid) -> Result<(), Refused> {
        let mut hub = lock(&self.hub);
        let id = hub.hosted_here(session)?;
        hub.end_link(id);
        hub.tell_party(id);
        Ok(())
    }

    /// The party a link opens, if it is the link of one under way, and
    /// what someone listening by it is told of it now.
    pub fn shared_party(&self, token: &str) -> Option<SharedParty> {
        if !crate::share::looks_like_token(token) {
            return None;
        }
        let hub = lock(&self.hub);
        let id = hub.shared_by_link(&crate::share::token_hash(token))?;
        let party = hub.parties.get(&id)?;
        let state = hub
            .accounts
            .get(&party.host_account)
            .and_then(|found| found.devices.get(&party.host_device))
            .and_then(|device| device.state.clone());
        Some(SharedParty {
            state,
            frame: hub.guest_frame(id).unwrap_or_default(),
        })
    }

    /// Lets someone listen by a party's link: gives the key their audio is
    /// asked for with, and what to receive what plays from.
    pub fn guest_join(
        &self,
        token: &str,
    ) -> Result<(String, mpsc::Receiver<Outgoing>), GuestRefused> {
        if !crate::share::looks_like_token(token) {
            return Err(GuestRefused::Ended);
        }
        let mut key = [0u8; 16];
        getrandom::fill(&mut key).map_err(|_| GuestRefused::Ended)?;
        let key: String = key.iter().map(|byte| format!("{byte:02x}")).collect();
        let (sender, receiver) = mpsc::channel(OUTBOX);
        let mut hub = lock(&self.hub);
        let id = hub
            .shared_by_link(&crate::share::token_hash(token))
            .ok_or(GuestRefused::Ended)?;
        let link = hub
            .parties
            .get_mut(&id)
            .and_then(|party| party.link.as_mut())
            .ok_or(GuestRefused::Ended)?;
        if link.guests.len() >= MAX_GUESTS {
            return Err(GuestRefused::Full);
        }
        link.guests.insert(key.clone(), sender);
        hub.tell_host_of_guests(id);
        hub.tell_guests(id);
        Ok((key, receiver))
    }

    /// Lets go of whoever listened by a party's link with `key`.
    pub fn guest_leave(&self, token: &str, key: &str) {
        let mut hub = lock(&self.hub);
        let Some(id) = hub.shared_by_link(&crate::share::token_hash(token)) else {
            return;
        };
        let left = hub
            .parties
            .get_mut(&id)
            .and_then(|party| party.link.as_mut())
            .is_some_and(|link| link.guests.remove(key).is_some());
        if left {
            hub.tell_host_of_guests(id);
        }
    }

    /// Whether `key` is of someone listening by the party link `token` now.
    pub fn is_guest(&self, token: &str, key: &str) -> bool {
        if !crate::share::looks_like_token(token) {
            return false;
        }
        let hub = lock(&self.hub);
        hub.shared_by_link(&crate::share::token_hash(token))
            .and_then(|id| hub.parties.get(&id))
            .and_then(|party| party.link.as_ref())
            .is_some_and(|link| link.guests.contains_key(key))
    }

    /// Has `account` stop listening to its party, if it listens on
    /// `session`.
    pub fn party_leave(&self, account: Uuid, session: Uuid) {
        let mut hub = lock(&self.hub);
        if hub.joined_by(account).is_some_and(|(_, on)| on == session) {
            hub.leave_party(account, Some("left"));
        }
    }

    /// Takes what a device says of whether it is asleep (see
    /// [`DeviceView`]), and tells the account's other devices if that has
    /// changed.
    pub fn set_asleep(&self, account: Uuid, session: Uuid, connection: ConnectionId, asleep: bool) {
        let now = unix_ms();
        let mut hub = lock(&self.hub);
        let Some(found) = hub.accounts.get_mut(&account) else {
            return;
        };
        let Some(device) = found.devices.get_mut(&session) else {
            return;
        };
        if device
            .connection
            .as_ref()
            .is_none_or(|current| current.id != connection.0)
            || device.asleep == asleep
        {
            return;
        }
        device.asleep = asleep;
        let frame = device_frame(&device.view(session, now, false));
        found.broadcast(&frame, Some(session));
    }

    /// Takes what a device says it plays now, tells the account's other
    /// devices, and writes it down. A queue left out is the one it had, and
    /// is not written again.
    pub async fn update(
        &self,
        account: Uuid,
        session: Uuid,
        connection: ConnectionId,
        mut state: PlayerState,
    ) -> sqlx::Result<()> {
        let now = unix_ms();
        // Before taking the lock every account's devices share.
        let queue = state
            .queue
            .as_ref()
            .map(|queue| serde_json::to_string(queue).unwrap_or_default());
        let (saved, platform) = {
            let mut hub = lock(&self.hub);
            let Some(found) = hub.accounts.get_mut(&account) else {
                return Ok(());
            };
            let Some(device) = found.devices.get_mut(&session) else {
                return Ok(());
            };
            if device
                .connection
                .as_ref()
                .is_none_or(|current| current.id != connection.0)
            {
                return Ok(());
            }
            let sent_queue = queue.is_some();
            if !sent_queue {
                state.queue = device.state.take().and_then(|old| old.queue);
            }
            let saved = serde_json::to_string(&state.without_queue()).unwrap_or_default();
            device.state = Some(state);
            device.updated_at = Some(now);
            device.seen_at = now;
            let view = device.view(session, now, sent_queue);
            let frame = device_frame(&view);
            let platform = device.platform.clone();
            found.broadcast(&frame, Some(session));
            // Those listening along hear it too.
            if let Some(id) = hub.hosted_by(session) {
                let frame = json!({
                    "type": "party_state",
                    "party": id,
                    "state": view.state,
                    "updated_ms_ago": 0,
                })
                .to_string();
                let members: Vec<(Uuid, Uuid)> = hub
                    .parties
                    .get(&id)
                    .map(|party| party.members.iter().map(|(a, s)| (*a, *s)).collect())
                    .unwrap_or_default();
                for (member, on) in members {
                    hub.send_to(member, on, &frame);
                }
                hub.tell_guests(id);
            }
            (saved, platform)
        };
        match self.save(session, platform, saved, queue, now).await {
            Ok(_) => Ok(()),
            // Signed out meanwhile: there is nothing to keep it for.
            Err(error)
                if error
                    .as_database_error()
                    .is_some_and(|database| database.is_foreign_key_violation()) =>
            {
                Ok(())
            }
            Err(error) => Err(error),
        }
    }

    /// Writes down a device's state, and its queue if that changed.
    async fn save(
        &self,
        session: Uuid,
        platform: Option<String>,
        state: String,
        queue: Option<String>,
        now: i64,
    ) -> sqlx::Result<()> {
        let mut tx = self.db.begin().await?;
        sqlx::query(
            "INSERT INTO playback_state (session_id, platform, state, updated_at)
             VALUES (?, ?, ?, ?)
             ON CONFLICT (session_id) DO UPDATE
             SET platform = excluded.platform, state = excluded.state,
                 updated_at = excluded.updated_at",
        )
        .bind(session)
        .bind(platform)
        .bind(state)
        .bind(now)
        .execute(&mut *tx)
        .await?;
        if let Some(queue) = queue {
            sqlx::query(
                "INSERT INTO playback_queue (session_id, queue) VALUES (?, ?)
                 ON CONFLICT (session_id) DO UPDATE SET queue = excluded.queue",
            )
            .bind(session)
            .bind(queue)
            .execute(&mut *tx)
            .await?;
        }
        tx.commit().await
    }

    /// Passes a command from `from` to the device `to` of the same account,
    /// or between a party's members and its host as the party allows.
    /// `command` is the frame as sent, which is given the sender's ID and
    /// name (a member's username), the party it came through if any, and
    /// when the server passed it on: a device that was asleep gets what was
    /// sent meanwhile all at once as it wakes, and can tell by that what is
    /// too old to do.
    pub fn command(
        &self,
        account: Uuid,
        from: Uuid,
        to: Uuid,
        mut command: serde_json::Map<String, Value>,
    ) -> Result<(), Undelivered> {
        let action = command
            .get("action")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_owned();
        let mut hub = lock(&self.hub);
        let own = hub.accounts.get(&account).and_then(|found| {
            found.devices.contains_key(&to).then(|| {
                found
                    .devices
                    .get(&from)
                    .map(|device| device.name.clone())
                    .unwrap_or_default()
            })
        });
        let (target_account, from_name) = match own {
            Some(name) => (account, name),
            None => {
                let (target, name, party) = hub.party_route(account, from, to, &action)?;
                command.insert("party".to_owned(), json!(party));
                (target, name)
            }
        };
        let target = hub
            .accounts
            .get_mut(&target_account)
            .and_then(|found| found.devices.get_mut(&to))
            .ok_or(Undelivered::UnknownDevice)?;
        let connection = target.connection.as_ref().ok_or(Undelivered::Offline)?;
        command.insert("type".to_owned(), json!("command"));
        command.insert("from".to_owned(), json!(from));
        command.insert("from_name".to_owned(), json!(from_name));
        command.insert("sent_at".to_owned(), json!(unix_ms()));
        command.remove("to");
        let frame = Value::Object(command).to_string();
        if connection.sender.try_send(Outgoing::Text(frame)).is_err() {
            target.connection = None;
            return Err(Undelivered::Offline);
        }
        Ok(())
    }

    /// Renames a device, and tells the others.
    pub async fn rename(&self, account: Uuid, session: Uuid, name: &str) -> sqlx::Result<()> {
        sqlx::query("UPDATE session SET device_name = ? WHERE id = ?")
            .bind(name)
            .bind(session)
            .execute(&self.db)
            .await?;
        self.load(account).await?;
        let now = unix_ms();
        let mut hub = lock(&self.hub);
        let Some(found) = hub.accounts.get_mut(&account) else {
            return Ok(());
        };
        let device = found.devices.entry(session).or_insert_with(|| Device {
            name: name.to_owned(),
            platform: None,
            connection: None,
            state: None,
            updated_at: None,
            seen_at: now,
            asleep: false,
        });
        device.name = name.to_owned();
        let frame = device_frame(&device.view(session, now, false));
        found.broadcast(&frame, Some(session));
        Ok(())
    }

    /// Forgets a session that has been signed out, closing its connection
    /// and telling the account's other devices.
    pub fn signed_out(&self, account: Uuid, session: Uuid) {
        let mut hub = lock(&self.hub);
        let Some(found) = hub.accounts.get_mut(&account) else {
            return;
        };
        let Some(device) = found.devices.remove(&session) else {
            return;
        };
        if let Some(connection) = device.connection {
            let _ = connection.sender.try_send(Outgoing::SignedOut);
        }
        let frame = json!({ "type": "device_removed", "id": session }).to_string();
        found.broadcast(&frame, None);
        // A party it hosted ends; one it listened to goes on without it.
        if let Some(id) = hub.hosted_by(session) {
            hub.end_party(id, "ended");
        }
        if hub.joined_by(account).is_some_and(|(_, on)| on == session) {
            hub.leave_party(account, None);
        }
    }

    /// Takes `session`, a device of `account` that is offline, off the
    /// account's list: what it last played is forgotten, and the account's
    /// other devices are told it has gone. It stays signed in, so it comes
    /// back as usual if it connects again. A party it hosted ends, and one
    /// the account listened to on it goes on without it.
    pub async fn forget(&self, account: Uuid, session: Uuid) -> sqlx::Result<Forgot> {
        let known: Option<Uuid> =
            sqlx::query_scalar("SELECT id FROM session WHERE id = ? AND account_id = ?")
                .bind(session)
                .bind(account)
                .fetch_optional(&self.db)
                .await?;
        if known.is_none() {
            return Ok(Forgot::Unknown);
        }
        self.load(account).await?;
        {
            let mut hub = lock(&self.hub);
            let found = hub.accounts.entry(account).or_default();
            if found
                .devices
                .get(&session)
                .is_some_and(|device| device.connection.is_some())
            {
                return Ok(Forgot::Online);
            }
            if found.devices.remove(&session).is_some() {
                let frame = json!({ "type": "device_removed", "id": session, "reason": "removed" })
                    .to_string();
                found.broadcast(&frame, None);
            }
            if let Some(id) = hub.hosted_by(session) {
                hub.end_party(id, "host_gone");
            }
            if hub.joined_by(account).is_some_and(|(_, on)| on == session) {
                hub.leave_party(account, None);
            }
        }
        let mut tx = self.db.begin().await?;
        for forget in [
            "DELETE FROM playback_queue WHERE session_id = ?",
            "DELETE FROM playback_state WHERE session_id = ?",
        ] {
            sqlx::query(forget)
                .bind(session)
                .execute(&mut *tx)
                .await?;
        }
        tx.commit().await?;
        Ok(Forgot::Done)
    }

    /// Forgets every session of `account` but `keep`, as after a password
    /// change; with `None`, the whole account, as after deleting it.
    pub fn signed_out_everywhere(&self, account: Uuid, keep: Option<Uuid>) {
        let sessions: Vec<Uuid> = {
            let hub = lock(&self.hub);
            let Some(found) = hub.accounts.get(&account) else {
                return;
            };
            found
                .devices
                .keys()
                .copied()
                .filter(|id| Some(*id) != keep)
                .collect()
        };
        for session in sessions {
            self.signed_out(account, session);
        }
        if keep.is_none() {
            lock(&self.hub).accounts.remove(&account);
        }
    }
}

/// The `device` frame telling of one device.
fn device_frame(view: &DeviceView) -> String {
    json!({ "type": "device", "device": view }).to_string()
}

fn ago(now: i64, then: i64) -> u64 {
    u64::try_from(now.saturating_sub(then)).unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn player_states_are_checked() {
        let mut state = PlayerState::default();
        assert!(state.check().is_ok());

        state.queue = Some(vec![json!({"track": {}}); MAX_QUEUE + 1]);
        assert!(state.check().is_err());
        state.queue = Some(vec![json!("not an object")]);
        assert!(state.check().is_err());
        state.queue = Some(vec![json!({"track": {}})]);
        assert!(state.check().is_ok());

        state.volume = Some(1.5);
        assert!(state.check().is_err());
        state.volume = Some(0.5);
        state.radio = Some(json!(3));
        assert!(state.check().is_err());
        state.radio = None;
        state.error = Some("é".repeat(MAX_ERROR));
        assert!(state.check().is_ok());
        state.error = Some("é".repeat(MAX_ERROR + 1));
        assert!(state.check().is_err());
    }

    #[test]
    fn a_player_state_reads_with_defaults_and_refuses_wrong_types() {
        let state: PlayerState = serde_json::from_str(r#"{"playing": true}"#).unwrap();
        assert!(state.playing);
        assert_eq!(state.repeat, Repeat::Off);
        assert!(state.queue.is_none());

        assert!(serde_json::from_str::<PlayerState>(r#"{"playing": "yes"}"#).is_err());
        assert!(serde_json::from_str::<PlayerState>(r#"{"repeat": "twice"}"#).is_err());
        assert!(serde_json::from_str::<PlayerState>(r#"{"index": -1}"#).is_err());
        assert!(serde_json::from_str::<PlayerState>(r#"{"position_ms": "soon"}"#).is_err());
    }

    #[test]
    fn a_time_before_a_songs_start_reads_as_its_start() {
        let state: PlayerState =
            serde_json::from_str(r#"{"index": 1, "position_ms": -19, "duration_ms": -1}"#).unwrap();
        assert_eq!(state.index, 1);
        assert_eq!(state.position_ms, 0);
        assert_eq!(state.duration_ms, 0);
        let state: PlayerState =
            serde_json::from_str(r#"{"position_ms": 61000, "duration_ms": 200000}"#).unwrap();
        assert_eq!((state.position_ms, state.duration_ms), (61_000, 200_000));
    }
}
