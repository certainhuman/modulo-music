//! Listen parties: accounts on the server listening together to what one
//! device plays.
//!
//! The host's device plays as it always does. Each member's device is told
//! what it plays, as it reports it, and plays the same itself, in step;
//! what members may change is up to the host. The server keeps parties only
//! in memory: they end with it, as connections do.

use std::collections::HashMap;

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use uuid::Uuid;

use super::{Hub, Outgoing, ago, now_ms};

/// The most accounts one party may invite.
pub const MAX_INVITED: usize = 50;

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
    /// Only the host may do that.
    NotHost,
    /// Only those invited may join.
    NotInvited,
    /// A device hosting a party cannot join another.
    Hosting,
    /// Too many invited already.
    Full,
}

impl Refused {
    pub fn code(self) -> &'static str {
        match self {
            Self::Ended => "ended",
            Self::NotHost => "not_host",
            Self::NotInvited => "not_invited",
            Self::Hosting => "hosting",
            Self::Full => "full",
        }
    }

    /// The frame saying so.
    pub fn frame(self) -> String {
        json!({ "type": "party_refused", "reason": self.code() }).to_string()
    }
}

pub(super) struct Party {
    pub(super) host_account: Uuid,
    pub(super) host_device: Uuid,
    pub(super) mode: PartyMode,
    /// The username of the host and of each account invited.
    pub(super) names: HashMap<Uuid, String>,
    /// The accounts invited, in the order they were.
    pub(super) invited: Vec<Uuid>,
    /// The device each account listening listens on.
    pub(super) members: HashMap<Uuid, Uuid>,
    /// Since when the host's device has been offline, while it is.
    pub(super) host_gone_since: Option<i64>,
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

    /// Sends `frame` to every connected device of `account`.
    pub(super) fn send_to_account(&mut self, account: Uuid, frame: &str) {
        if let Some(found) = self.accounts.get_mut(&account) {
            found.broadcast(frame, None);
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

    /// The party as those in it are told of it, with what the host plays
    /// when `with_state`.
    pub(super) fn party_view(&self, id: Uuid, with_state: bool) -> Value {
        let Some(party) = self.parties.get(&id) else {
            return Value::Null;
        };
        let name = |account: &Uuid| party.names.get(account).cloned().unwrap_or_default();
        let people: Vec<Value> = party
            .invited
            .iter()
            .map(|account| {
                let device = party.members.get(account);
                json!({
                    "account_id": account,
                    "username": name(account),
                    "listening": device.is_some(),
                    "online": device.is_some_and(|session| self.online(*account, *session)),
                })
            })
            .collect();
        let mut view = json!({
            "id": id,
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
            let now = now_ms();
            view["state"] = json!(host.state);
            view["updated_ms_ago"] = json!(host.updated_at.map(|at| ago(now, at)));
        }
        view
    }

    /// Tells the host's device and each member's what the party is now.
    pub(super) fn tell_party(&mut self, id: Uuid) {
        let Some(party) = self.parties.get(&id) else {
            return;
        };
        let host = (party.host_account, party.host_device);
        let members: Vec<(Uuid, Uuid)> = party.members.iter().map(|(a, s)| (*a, *s)).collect();
        let frame = json!({ "type": "party", "party": self.party_view(id, true) }).to_string();
        self.send_to(host.0, host.1, &frame);
        for (account, session) in members {
            self.send_to(account, session, &frame);
        }
    }

    /// Ends a party, telling its host's device, and every device of each
    /// account invited, whose invitation goes with it.
    pub(super) fn end_party(&mut self, id: Uuid, reason: &str) {
        let Some(party) = self.parties.remove(&id) else {
            return;
        };
        let frame = json!({ "type": "party_ended", "party": id, "reason": reason }).to_string();
        self.send_to(party.host_account, party.host_device, &frame);
        for account in party.invited {
            self.send_to_account(account, &frame);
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
        }
        if let Some(reason) = reason {
            let frame = json!({ "type": "party_ended", "party": id, "reason": reason }).to_string();
            self.send_to(account, session, &frame);
        }
        self.tell_party(id);
    }

    /// Starts a party hosted by `session`, or changes the mode of the one
    /// it hosts. One that another device of the account hosts ends, as
    /// does listening to another party.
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
        self.parties.insert(
            id,
            Party {
                host_account: account,
                host_device: session,
                mode,
                names: HashMap::from([(account, username.to_owned())]),
                invited: Vec::new(),
                members: HashMap::new(),
                host_gone_since: None,
            },
        );
        self.tell_party(id);
        id
    }

    /// The party `session` hosts, or why it cannot be changed from there.
    pub(super) fn hosted_here(&self, session: Uuid) -> Result<Uuid, Refused> {
        self.hosted_by(session).ok_or(Refused::NotHost)
    }

    /// Invites `people` (each account and its username) to the party
    /// `session` hosts, telling every device of each.
    pub(super) fn invite(
        &mut self,
        session: Uuid,
        people: &[(Uuid, String)],
    ) -> Result<(), Refused> {
        let id = self.hosted_here(session)?;
        let Some(party) = self.parties.get_mut(&id) else {
            return Err(Refused::Ended);
        };
        let new: Vec<(Uuid, String)> = people
            .iter()
            .filter(|(account, _)| {
                *account != party.host_account && !party.invited.contains(account)
            })
            .cloned()
            .collect();
        if party.invited.len() + new.len() > MAX_INVITED {
            return Err(Refused::Full);
        }
        for (account, username) in &new {
            party.invited.push(*account);
            party.names.insert(*account, username.clone());
        }
        let frame =
            json!({ "type": "party_invited", "party": self.party_view(id, false) }).to_string();
        for (account, _) in &new {
            self.send_to_account(*account, &frame);
        }
        self.tell_party(id);
        Ok(())
    }

    /// Takes `who` out of the party `session` hosts, invitation and all.
    pub(super) fn remove_from_party(&mut self, session: Uuid, who: Uuid) -> Result<(), Refused> {
        let id = self.hosted_here(session)?;
        let Some(party) = self.parties.get_mut(&id) else {
            return Err(Refused::Ended);
        };
        party.invited.retain(|account| *account != who);
        party.members.remove(&who);
        let frame = json!({ "type": "party_ended", "party": id, "reason": "removed" }).to_string();
        self.send_to_account(who, &frame);
        self.tell_party(id);
        Ok(())
    }

    /// Has `session` of `account` listen to party `id`, from wherever the
    /// account listened before.
    pub(super) fn join(&mut self, account: Uuid, session: Uuid, id: Uuid) -> Result<(), Refused> {
        let Some(party) = self.parties.get(&id) else {
            return Err(Refused::Ended);
        };
        if !party.invited.contains(&account) {
            return Err(Refused::NotInvited);
        }
        if self.hosted_by_account(account).is_some() {
            return Err(Refused::Hosting);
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
        }
        self.tell_party(id);
        Ok(())
    }

    /// The party a device is in, as its host or listening, and the
    /// invitations waiting for its account, for its welcome.
    pub(super) fn parties_for(&self, account: Uuid, session: Uuid) -> (Value, Vec<Value>) {
        let mine = self.hosted_by(session).or_else(|| {
            self.joined_by(account)
                .filter(|(_, on)| *on == session)
                .map(|(id, _)| id)
        });
        let party = mine.map_or(Value::Null, |id| self.party_view(id, true));
        let invites = self
            .parties
            .iter()
            .filter(|(_, party)| {
                party.invited.contains(&account) && !party.members.contains_key(&account)
            })
            .map(|(id, _)| self.party_view(*id, false))
            .collect();
        (party, invites)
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
