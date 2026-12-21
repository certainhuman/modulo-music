//! What changes in what people keep: their favorites, library, playlists,
//! collections and pins.
//!
//! Each change is told at once, in a `changed` frame, to every connected
//! device of each account that can see it, but the device that made it,
//! which knows. Devices then ask again for what they show of it. A device
//! away when it was told (one that lost its connection, or a phone at rest)
//! says where it was up to as it connects again, and its welcome says what
//! it missed. The server keeps the last [`KEPT`] changes, in memory only:
//! a device further behind, or connecting to a server started since, is
//! told to ask again for everything.

use std::collections::{HashSet, VecDeque};

use serde_json::{Value, json};
use uuid::Uuid;

use crate::time::unix_ms;

/// How many changes are kept for devices that were away.
const KEPT: usize = 1000;

/// The most changes a welcome lists. A device that missed more is told to
/// ask again for everything, which is as quick.
const MOST_MISSED: usize = 50;

/// Something someone keeps that changed.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Change {
    /// The account's favorite songs.
    Favorites,
    /// The albums in the account's library, and so its songs, and the
    /// artists it follows.
    Library,
    /// What the account pinned to the sidebar.
    Pins,
    /// A playlist: its name, its tracks, whom it is shared with, or that it
    /// was made or deleted.
    Playlist(Uuid),
    /// A collection, in the same ways.
    Collection(Uuid),
}

impl Change {
    /// How a frame names it: `what`, and `id` for a playlist or collection.
    fn view(self) -> Value {
        match self {
            Self::Favorites => json!({ "what": "favorites" }),
            Self::Library => json!({ "what": "library" }),
            Self::Pins => json!({ "what": "pins" }),
            Self::Playlist(id) => json!({ "what": "playlist", "id": id }),
            Self::Collection(id) => json!({ "what": "collection", "id": id }),
        }
    }
}

/// A change kept for devices that were away.
struct Kept {
    number: u64,
    /// The accounts that can see it.
    accounts: Vec<Uuid>,
    /// The device that made it, which is not told.
    from: Option<Uuid>,
    change: Change,
}

/// The changes, numbered as they come.
pub(super) struct Changes {
    /// Tells this run of the server from others: numbers start again with
    /// each.
    run: String,
    /// The number of the last change.
    last: u64,
    kept: VecDeque<Kept>,
}

/// What a device that connects is told of the changes: where they are up
/// to, and what it missed since where it said it was up to, if it said.
pub struct Caught {
    at: String,
    missed: Option<Missed>,
}

enum Missed {
    These(Vec<Change>),
    Everything,
}

impl Caught {
    /// The welcome's `changes`.
    pub fn view(&self) -> Value {
        let mut view = json!({ "at": self.at });
        match &self.missed {
            None => {}
            Some(Missed::These(changes)) => {
                view["missed"] = changes.iter().map(|change| change.view()).collect();
            }
            Some(Missed::Everything) => view["everything"] = json!(true),
        }
        view
    }
}

impl Default for Changes {
    fn default() -> Self {
        Self::new()
    }
}

impl Changes {
    pub(super) fn new() -> Self {
        Self {
            run: format!("{:x}", unix_ms()),
            last: 0,
            kept: VecDeque::new(),
        }
    }

    /// Where the changes are up to, as devices are told and give back.
    fn at(&self, number: u64) -> String {
        format!("{}.{number}", self.run)
    }

    /// Numbers and keeps `change`, seen by `accounts` and made by the
    /// device `from`, and gives the frame telling of it.
    pub(super) fn add(
        &mut self,
        accounts: Vec<Uuid>,
        from: Option<Uuid>,
        change: Change,
    ) -> String {
        self.last += 1;
        if self.kept.len() == KEPT {
            self.kept.pop_front();
        }
        self.kept.push_back(Kept {
            number: self.last,
            accounts,
            from,
            change,
        });
        let mut frame = change.view();
        frame["type"] = json!("changed");
        frame["at"] = json!(self.at(self.last));
        frame.to_string()
    }

    /// What `session` of `account`, up to `since` as it says, missed: the
    /// changes it can see since then, each once, other than its own.
    pub(super) fn caught(&self, account: Uuid, session: Uuid, since: Option<&str>) -> Caught {
        Caught {
            at: self.at(self.last),
            missed: since.map(|since| self.missed(account, session, since)),
        }
    }

    fn missed(&self, account: Uuid, session: Uuid, since: &str) -> Missed {
        let Some(since) = since
            .split_once('.')
            .filter(|(run, _)| *run == self.run)
            .and_then(|(_, number)| number.parse::<u64>().ok())
            .filter(|since| *since <= self.last)
        else {
            // Of another run of the server, or not what it was told.
            return Missed::Everything;
        };
        // The changes after `since` are no longer all kept.
        if self
            .kept
            .front()
            .is_some_and(|oldest| oldest.number > since + 1)
        {
            return Missed::Everything;
        }
        let mut seen = HashSet::new();
        let mut missed = Vec::new();
        for kept in self.kept.iter().filter(|kept| kept.number > since) {
            if kept.from == Some(session) || !kept.accounts.contains(&account) {
                continue;
            }
            if seen.insert(kept.change) {
                missed.push(kept.change);
                if missed.len() > MOST_MISSED {
                    return Missed::Everything;
                }
            }
        }
        Missed::These(missed)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn missed(changes: &Changes, account: Uuid, session: Uuid, since: &str) -> Value {
        changes.caught(account, session, Some(since)).view()
    }

    #[test]
    fn a_device_is_told_what_it_missed_that_it_can_see() {
        let mut changes = Changes::new();
        let (me, other) = (Uuid::now_v7(), Uuid::now_v7());
        let (phone, laptop) = (Uuid::now_v7(), Uuid::now_v7());
        let playlist = Uuid::now_v7();
        let start = changes.caught(me, phone, None).view()["at"]
            .as_str()
            .unwrap()
            .to_owned();
        changes.add(vec![me], Some(laptop), Change::Favorites);
        changes.add(vec![other], None, Change::Library);
        changes.add(vec![me, other], Some(phone), Change::Playlist(playlist));
        changes.add(vec![me], Some(laptop), Change::Favorites);

        let caught = missed(&changes, me, phone, &start);
        assert_eq!(caught["missed"], json!([{ "what": "favorites" }]));
        assert!(caught["at"].as_str().unwrap().ends_with(".4"));
        // Made on the laptop, which knows; another account's are not told.
        let caught = missed(&changes, me, laptop, &start);
        assert_eq!(
            caught["missed"],
            json!([{ "what": "playlist", "id": playlist }])
        );
        // Up to date, nothing.
        let at = caught["at"].as_str().unwrap().to_owned();
        assert_eq!(missed(&changes, me, laptop, &at)["missed"], json!([]));
        // Without saying, nothing is listed.
        assert!(
            changes
                .caught(me, phone, None)
                .view()
                .get("missed")
                .is_none()
        );
    }

    #[test]
    fn a_device_too_far_behind_asks_again_for_everything() {
        let mut changes = Changes::new();
        let me = Uuid::now_v7();
        let phone = Uuid::now_v7();
        let start = changes.caught(me, phone, None).view()["at"]
            .as_str()
            .unwrap()
            .to_owned();
        // Another run's, or nonsense.
        for since in ["0.0", "nonsense", &format!("{}.99", changes.run)] {
            assert_eq!(
                missed(&changes, me, phone, since)["everything"],
                json!(true)
            );
        }
        for _ in 0..=KEPT {
            changes.add(vec![me], None, Change::Library);
        }
        assert_eq!(
            missed(&changes, me, phone, &start)["everything"],
            json!(true)
        );

        // More than are listed.
        let mut changes = Changes::new();
        let start = changes.at(0);
        for _ in 0..=MOST_MISSED {
            changes.add(vec![me], None, Change::Playlist(Uuid::now_v7()));
        }
        assert_eq!(
            missed(&changes, me, phone, &start)["everything"],
            json!(true)
        );
    }

    #[test]
    fn a_change_is_framed_with_where_it_is_up_to() {
        let mut changes = Changes::new();
        let id = Uuid::now_v7();
        let frame: Value =
            serde_json::from_str(&changes.add(vec![], None, Change::Collection(id))).unwrap();
        assert_eq!(frame["type"], "changed");
        assert_eq!(frame["what"], "collection");
        assert_eq!(frame["id"], json!(id));
        assert_eq!(frame["at"], json!(changes.at(1)));
    }
}
