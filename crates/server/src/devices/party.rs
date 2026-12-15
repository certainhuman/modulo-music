//! Listen parties: devices of accounts on the server listening together to
//! what one device plays.
//!
//! The host's device plays as it always does, and its party has a code:
//! any device signed in to the server joins with it. Each member's device
//! is told what the host plays, as it reports it, and plays the same
//! itself, in step; what members may change is up to the host. The server
//! keeps parties only in memory: they end with it, as connections do.

use std::collections::HashMap;

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::sync::mpsc;
use uuid::Uuid;

use super::{Hub, Outgoing, ago};
use crate::time::unix_ms;

/// The most accounts that may listen to one party.
pub const MAX_LISTENING: usize = 50;

/// The most people who may listen to one party by its link, without an
/// account, at once: each streams from the server.
pub const MAX_GUESTS: usize = 20;

/// Songs a guest is told of: the one playing and those after it.
pub const GUEST_SONGS: usize = 6;

/// What a party's code is made of: letters and digits that can't be taken
/// for one another when read out or copied by hand.
const CODE_LETTERS: &[u8] = b"ABCDEFGHJKMNPQRSTUVWXYZ23456789";

/// How long a party's code is.
const CODE_LENGTH: usize = 6;

/// Who may change what a party plays, besides its host.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum PartyMode {
    /// Only the host.
    #[default]
    Host,
    /// Members may add songs to the queue.
    Add,
    /// Members may do anything the host can but set the host's volume.
    Everyone,
}

impl PartyMode {
    /// Whether a member may send the host's device `action`.
    pub fn allows(self, action: &str) -> bool {
        match self {
            Self::Host => false,
            Self::Add => action == "enqueue",
            Self::Everyone => action != "volume",
        }
    }
}

/// Why something asked of a party could not be done.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refused {
    /// There is no such party, or no longer.
    Ended,
    /// No party has the code given.
    NoParty,
    /// Only the host may do that.
    NotHost,
    /// A device hosting a party cannot join another.
    Hosting,
    /// As many listen as may.
    Full,
}

impl Refused {
    pub fn code(self) -> &'static str {
        match self {
            Self::Ended => "ended",
            Self::NoParty => "no_party",
            Self::NotHost => "not_host",
            Self::Hosting => "hosting",
            Self::Full => "full",
        }
    }

    /// The frame saying so.
    pub fn frame(self) -> String {
        json!({ "type": "party_refused", "reason": self.code() }).to_string()
    }
}

/// A party's code as typed: in either case, with or without the spaces or
/// dashes it may be written with.
fn plain_code(typed: &str) -> String {
    typed
        .chars()
        .filter(char::is_ascii_alphanumeric)
        .map(|c| c.to_ascii_uppercase())
        .collect()
}

pub(super) struct Party {
    pub(super) host_account: Uuid,
    pub(super) host_device: Uuid,
    pub(super) mode: PartyMode,
    /// What those joining it give.
    pub(super) code: String,
    /// The username of the host and of each account listening.
    pub(super) names: HashMap<Uuid, String>,
    /// The device each account listening listens on.
    pub(super) members: HashMap<Uuid, Uuid>,
    /// Since when the host's device has been offline, while it is.
    pub(super) host_gone_since: Option<i64>,
    /// The link anyone may listen in by, while the host shares one.
    pub(super) link: Option<PartyLink>,
}

/// A party's link: like a share link (see `crate::share`), but kept in
/// memory with its party and ending with it.
pub(super) struct PartyLink {
    pub(super) hash: [u8; 32],
    /// The whole link, for the host to copy again.
    pub(super) url: String,
    /// Those listening by it, each by the key its audio is asked for with.
    pub(super) guests: HashMap<String, mpsc::Sender<Outgoing>>,
}

/// Why someone with a party's link cannot listen.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GuestRefused {
    /// No party shares that link, or no longer.
    Ended,
    /// As many listen by the link as may.
    Full,
}

impl Hub {
    /// Whether `session` of `account` is connected.
    fn online(&self, account: Uuid, session: Uuid) -> bool {
        self.accounts
            .get(&account)
            .and_then(|found| found.devices.get(&session))
            .is_some_and(|device| device.connection.is_some())
    }

    /// Sends `frame` to one device, if it is connected.
    pub(super) fn send_to(&mut self, account: Uuid, session: Uuid, frame: &str) {
        let Some(device) = self
            .accounts
            .get_mut(&account)
            .and_then(|found| found.devices.get_mut(&session))
        else {
            return;
        };
        if let Some(connection) = &device.connection
            && connection
                .sender
                .try_send(Outgoing::Text(frame.to_owned()))
                .is_err()
        {
            device.connection = None;
        }
    }

    /// The party `session` hosts, if it hosts one.
    pub(super) fn hosted_by(&self, session: Uuid) -> Option<Uuid> {
        self.parties
            .iter()
            .find(|(_, party)| party.host_device == session)
            .map(|(id, _)| *id)
    }

    /// The party `account` hosts, from any of its devices.
    fn hosted_by_account(&self, account: Uuid) -> Option<Uuid> {
        self.parties
            .iter()
            .find(|(_, party)| party.host_account == account)
            .map(|(id, _)| *id)
    }

    /// The party `account` listens to, and on which device.
    pub(super) fn joined_by(&self, account: Uuid) -> Option<(Uuid, Uuid)> {
        self.parties
            .iter()
            .find_map(|(id, party)| party.members.get(&account).map(|session| (*id, *session)))
    }

    /// A code no party has, made up anew.
    fn new_code(&self) -> String {
        loop {
            let mut bytes = [0_u8; CODE_LENGTH];
            if getrandom::fill(&mut bytes).is_err() {
                // Without the system's randomness, the random end of a UUID.
                bytes.copy_from_slice(&Uuid::now_v7().as_bytes()[10..]);
            }
            let code: String = bytes
                .iter()
                .map(|byte| char::from(CODE_LETTERS[usize::from(*byte) % CODE_LETTERS.len()]))
                .collect();
            if !self.parties.values().any(|party| party.code == code) {
                return code;
            }
        }
    }

    /// The party as those in it are told of it, with what the host plays
    /// when `with_state`.
    pub(super) fn party_view(&self, id: Uuid, with_state: bool) -> Value {
        let Some(party) = self.parties.get(&id) else {
            return Value::Null;
        };
        let name = |account: &Uuid| party.names.get(account).cloned().unwrap_or_default();
        let mut listening: Vec<(&Uuid, &Uuid)> = party.members.iter().collect();
        listening.sort_by_key(|(account, _)| name(account));
        let people: Vec<Value> = listening
            .into_iter()
            .map(|(account, session)| {
                json!({
                    "account_id": account,
                    "username": name(account),
                    "online": self.online(*account, *session),
                })
            })
            .collect();
        let mut view = json!({
            "id": id,
            "code": party.code,
            "host": {
                "account_id": party.host_account,
                "username": name(&party.host_account),
                "device_id": party.host_device,
                "online": party.host_gone_since.is_none(),
            },
            "mode": party.mode,
            "people": people,
        });
        if with_state
            && let Some(host) = self
                .accounts
                .get(&party.host_account)
                .and_then(|found| found.devices.get(&party.host_device))
        {
            let now = unix_ms();
            view["state"] = json!(host.state);
            view["updated_ms_ago"] = json!(host.updated_at.map(|at| ago(now, at)));
        }
        view
    }

    /// Tells the host's device and each member's what the party is now,
    /// and anyone listening by its link what plays. Only the host is told
    /// of the link.
    pub(super) fn tell_party(&mut self, id: Uuid) {
        let Some(party) = self.parties.get(&id) else {
            return;
        };
        let host = (party.host_account, party.host_device);
        let members: Vec<(Uuid, Uuid)> = party.members.iter().map(|(a, s)| (*a, *s)).collect();
        let link = link_view(party);
        let view = self.party_view(id, true);
        let frame = json!({ "type": "party", "party": view }).to_string();
        let mut hosts = view;
        hosts["link"] = link;
        let host_frame = json!({ "type": "party", "party": hosts }).to_string();
        self.send_to(host.0, host.1, &host_frame);
        for (account, session) in members {
            self.send_to(account, session, &frame);
        }
        self.tell_guests(id);
    }

    /// What someone listening by a party's link is told: what plays now and
    /// next, and where it is, as the host's device last said; nothing of
    /// who is in the party.
    pub(super) fn guest_frame(&self, id: Uuid) -> Option<String> {
        let party = self.parties.get(&id)?;
        let host = self
            .accounts
            .get(&party.host_account)
            .and_then(|found| found.devices.get(&party.host_device));
        let state = host.and_then(|device| device.state.as_ref());
        let now = unix_ms();
        let index = usize::try_from(state.map_or(0, |state| state.index)).unwrap_or(0);
        let tracks: Vec<Value> = state
            .and_then(|state| state.queue.as_ref())
            .map(|queue| {
                queue
                    .iter()
                    .enumerate()
                    .skip(index)
                    .take(GUEST_SONGS)
                    .map(|(n, entry)| guest_song(n, entry))
                    .collect()
            })
            .unwrap_or_default();
        let here = party.host_gone_since.is_none();
        Some(
            json!({
                "type": "live",
                "now": now,
                "host_online": here,
                "playing": here && state.is_some_and(|state| state.playing),
                "index": index,
                "position_ms": state.map_or(0, |state| state.position_ms),
                "position_at": state.and_then(|state| state.position_at),
                "position_at_us": state.and_then(|state| state.position_at_us),
                "updated_ms_ago": host.and_then(|device| device.updated_at).map(|at| ago(now, at)),
                "tracks": tracks,
            })
            .to_string(),
        )
    }

    /// Tells everyone listening by party `id`'s link what plays.
    pub(super) fn tell_guests(&mut self, id: Uuid) {
        let Some(frame) = self.guest_frame(id) else {
            return;
        };
        let Some(link) = self
            .parties
            .get_mut(&id)
            .and_then(|party| party.link.as_mut())
        else {
            return;
        };
        let before = link.guests.len();
        // One too far behind to take it is let go: it connects again.
        link.guests
            .retain(|_, sender| sender.try_send(Outgoing::Text(frame.clone())).is_ok());
        if link.guests.len() != before {
            self.tell_host_of_guests(id);
        }
    }

    /// Tells the host's device how many listen by the link, as it changes.
    pub(super) fn tell_host_of_guests(&mut self, id: Uuid) {
        let Some(party) = self.parties.get(&id) else {
            return;
        };
        let host = (party.host_account, party.host_device);
        let link = link_view(party);
        let mut view = self.party_view(id, true);
        view["link"] = link;
        let frame = json!({ "type": "party", "party": view }).to_string();
        self.send_to(host.0, host.1, &frame);
    }

    /// Lets everyone listening by party `id`'s link go, telling them why.
    pub(super) fn end_link(&mut self, id: Uuid) {
        let Some(link) = self
            .parties
            .get_mut(&id)
            .and_then(|party| party.link.take())
        else {
            return;
        };
        let frame = json!({ "type": "ended" }).to_string();
        for sender in link.guests.values() {
            let _ = sender.try_send(Outgoing::Text(frame.clone()));
        }
    }

    /// The party whose link hashes to `hash`, if any shares one.
    pub(super) fn shared_by_link(&self, hash: &[u8; 32]) -> Option<Uuid> {
        self.parties
            .iter()
            .find(|(_, party)| party.link.as_ref().is_some_and(|link| &link.hash == hash))
            .map(|(id, _)| *id)
    }

    /// Ends a party, telling its host's device, each member's, and anyone
    /// listening by its link.
    pub(super) fn end_party(&mut self, id: Uuid, reason: &str) {
        self.end_link(id);
        let Some(party) = self.parties.remove(&id) else {
            return;
        };
        let frame = json!({ "type": "party_ended", "party": id, "reason": reason }).to_string();
        self.send_to(party.host_account, party.host_device, &frame);
        for (account, session) in party.members {
            self.send_to(account, session, &frame);
        }
    }

    /// Takes `account` out of the party it listens to, if any, telling
    /// those left. The device it listened on is told `reason`, unless
    /// `None`.
    pub(super) fn leave_party(&mut self, account: Uuid, reason: Option<&str>) {
        let Some((id, session)) = self.joined_by(account) else {
            return;
        };
        if let Some(party) = self.parties.get_mut(&id) {
            party.members.remove(&account);
            party.names.remove(&account);
        }
        if let Some(reason) = reason {
            let frame = json!({ "type": "party_ended", "party": id, "reason": reason }).to_string();
            self.send_to(account, session, &frame);
        }
        self.tell_party(id);
    }

    /// Starts a party hosted by `session`, with a code of its own, or
    /// changes the mode of the one it hosts. One that another device of the
    /// account hosts ends, as does listening to another party.
    pub(super) fn start_party(
        &mut self,
        account: Uuid,
        session: Uuid,
        username: &str,
        mode: PartyMode,
    ) -> Uuid {
        if let Some(id) = self.hosted_by(session) {
            if let Some(party) = self.parties.get_mut(&id) {
                party.mode = mode;
            }
            self.tell_party(id);
            return id;
        }
        if let Some(other) = self.hosted_by_account(account) {
            self.end_party(other, "ended");
        }
        self.leave_party(account, Some("left"));
        let id = Uuid::now_v7();
        let code = self.new_code();
        self.parties.insert(
            id,
            Party {
                host_account: account,
                host_device: session,
                mode,
                code,
                names: HashMap::from([(account, username.to_owned())]),
                members: HashMap::new(),
                host_gone_since: None,
                link: None,
            },
        );
        self.tell_party(id);
        id
    }

    /// The party `session` hosts, or why it cannot be changed from there.
    pub(super) fn hosted_here(&self, session: Uuid) -> Result<Uuid, Refused> {
        self.hosted_by(session).ok_or(Refused::NotHost)
    }

    /// Has `session` of `account`, whose username is `username`, listen to
    /// the party whose code is `code`, from wherever the account listened
    /// before.
    pub(super) fn join(
        &mut self,
        account: Uuid,
        session: Uuid,
        username: &str,
        code: &str,
    ) -> Result<(), Refused> {
        let code = plain_code(code);
        let Some((id, party)) = self.parties.iter().find(|(_, party)| party.code == code) else {
            return Err(Refused::NoParty);
        };
        let id = *id;
        if party.host_account == account || self.hosted_by_account(account).is_some() {
            return Err(Refused::Hosting);
        }
        if !party.members.contains_key(&account) && party.members.len() >= MAX_LISTENING {
            return Err(Refused::Full);
        }
        match self.joined_by(account) {
            Some((joined, on)) if joined == id && on == session => {}
            Some((joined, _)) if joined == id => {
                self.leave_party(account, Some("moved"));
            }
            Some(_) => self.leave_party(account, Some("left")),
            None => {}
        }
        if let Some(party) = self.parties.get_mut(&id) {
            party.members.insert(account, session);
            party.names.insert(account, username.to_owned());
        }
        self.tell_party(id);
        Ok(())
    }

    /// The party a device is in, as its host or listening, for its
    /// welcome.
    pub(super) fn party_for(&self, account: Uuid, session: Uuid) -> Value {
        let mine = self.hosted_by(session).or_else(|| {
            self.joined_by(account)
                .filter(|(_, on)| *on == session)
                .map(|(id, _)| id)
        });
        mine.map_or(Value::Null, |id| self.party_view(id, true))
    }

    /// Where a command from `from`, of `account`, to `to` goes when `to`
    /// is not one of the account's own devices: from a member's device to
    /// the host's, as far as the party's mode allows `action`, or the
    /// host's answers back. Gives the account it goes to, the name to say
    /// it is from, and the party.
    pub(super) fn party_route(
        &self,
        account: Uuid,
        from: Uuid,
        to: Uuid,
        action: &str,
    ) -> Result<(Uuid, String, Uuid), super::Undelivered> {
        for (id, party) in &self.parties {
            let name = |account: &Uuid| party.names.get(account).cloned().unwrap_or_default();
            if party.host_device == to && party.members.get(&account) == Some(&from) {
                return if party.mode.allows(action) {
                    Ok((party.host_account, name(&account), *id))
                } else {
                    Err(super::Undelivered::NotAllowed)
                };
            }
            if party.host_device == from
                && party.host_account == account
                && let Some((member, _)) = party.members.iter().find(|(_, on)| **on == to)
            {
                return if action == "answer" {
                    Ok((*member, name(&account), *id))
                } else {
                    Err(super::Undelivered::NotAllowed)
                };
            }
        }
        Err(super::Undelivered::UnknownDevice)
    }
}

/// The link as its host is told of it: the link itself, and how many
/// listen by it.
fn link_view(party: &Party) -> Value {
    party.link.as_ref().map_or(
        Value::Null,
        |link| json!({ "url": link.url, "guests": link.guests.len() }),
    )
}

/// A song as someone listening by a party's link is told of it: its place
/// in the queue, its ID there, what it is called, by whom, from what, and
/// how long, from the entry the host's device gave.
fn guest_song(n: usize, entry: &Value) -> Value {
    let track = &entry["track"];
    let artist: String = track["artists"]
        .as_array()
        .map(|credits| {
            credits
                .iter()
                .map(|credit| {
                    format!(
                        "{}{}",
                        credit["name"].as_str().unwrap_or_default(),
                        credit["join_phrase"].as_str().unwrap_or_default()
                    )
                })
                .collect()
        })
        .unwrap_or_default();
    json!({
        "n": n,
        "id": track["id"].as_str().unwrap_or_default(),
        "title": track["title"].as_str().unwrap_or_default(),
        "artist": artist.trim(),
        "album": entry["album_title"].as_str().unwrap_or_default(),
        "duration_ms": track["duration_ms"].as_u64(),
    })
}

#[cfg(test)]
mod tests {
    use super::plain_code;

    #[test]
    fn a_code_is_read_whatever_its_case_and_however_it_is_split() {
        assert_eq!(plain_code("k7q-4md"), "K7Q4MD");
        assert_eq!(plain_code(" K7Q 4MD "), "K7Q4MD");
    }
}
